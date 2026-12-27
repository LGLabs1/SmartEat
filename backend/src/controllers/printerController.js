const printerService = require('../services/printerService');

const RATE_WINDOW_MS = 60 * 1000;
const RATE_MAX_REQUESTS = 30;
const rateBuckets = new Map();

function consumeRateLimit(key) {
  const now = Date.now();
  for (const [bucketKey, bucket] of rateBuckets.entries()) {
    if (now - bucket.start >= RATE_WINDOW_MS) rateBuckets.delete(bucketKey);
  }
  const bucket = rateBuckets.get(key) || { start: now, count: 0 };
  bucket.count += 1;
  rateBuckets.set(key, bucket);
  return bucket.count <= RATE_MAX_REQUESTS;
}

function badRequest(res, code, message) {
  return res.status(400).json({ error: message, code });
}

function printerFailure(res, error) {
  const status = Number(error.status) || 503;
  const code = error.code || 'print_failed';
  if (status >= 500) {
    console.error('[Print]', code, error.message);
  }
  return res.status(status).json({ error: error.message, code });
}

function sanitizeReceiptPayload(body) {
  const orderId = String(body.orderId ?? body.transactionId ?? '').trim().slice(0, 128);
  const businessName = String(body.businessName ?? '').trim().slice(0, 120);
  const address = String(body.address ?? '').trim().slice(0, 240);
  const customerName = String(body.customerName ?? '').trim().slice(0, 120);
  const footer = body.footer == null ? undefined : String(body.footer).trim().slice(0, 160);
  const paymentMethod = String(body.paymentMethod ?? 'cash').trim().slice(0, 40);
  const paymentStatus = String(body.paymentStatus ?? 'paid').trim().slice(0, 40);
  const referenceNumber = String(body.referenceNumber ?? '').trim().slice(0, 80);
  const createdAt = body.createdAt;

  const rawItems = Array.isArray(body.items) ? body.items : [];
  if (rawItems.length > 200) {
    return { error: 'Receipt cannot contain more than 200 items' };
  }
  const items = rawItems.map((item) => {
    if (!item || typeof item !== 'object') {
      return { name: 'Item', quantity: 0, price: 0 };
    }
    return {
      name: String(item.name ?? 'Item').trim().slice(0, 120),
      quantity: Number(item.quantity ?? 0),
      price: Number(item.price ?? 0),
      subtotal: item.subtotal == null ? undefined : Number(item.subtotal),
    };
  });

  const totalAmount = Number(body.totalAmount ?? 0);
  const amountReceived =
    body.amountReceived == null ? undefined : Number(body.amountReceived);
  const change = body.change == null ? undefined : Number(body.change);

  if (
    !Number.isFinite(totalAmount) ||
    (amountReceived !== undefined && !Number.isFinite(amountReceived)) ||
    (change !== undefined && !Number.isFinite(change)) ||
    items.some(
      (item) =>
        !Number.isFinite(item.quantity) ||
        !Number.isFinite(item.price) ||
        (item.subtotal !== undefined && !Number.isFinite(item.subtotal))
    )
  ) {
    return { error: 'Invalid numeric receipt values' };
  }

  return {
    payload: {
      orderId,
      transactionId: orderId,
      businessName,
      address,
      customerName,
      footer,
      items,
      totalAmount,
      paymentMethod,
      paymentStatus,
      referenceNumber,
      amountReceived,
      change,
      createdAt,
    },
  };
}

async function printReceipt(req, res) {
  const body = req.body && typeof req.body === 'object' ? req.body : {};
  const rateKey = `${req.user?.uid || 'anon'}:${req.ip || 'unknown'}`;
  if (!consumeRateLimit(rateKey)) {
    return res.status(429).json({
      error: 'Too many print requests. Please wait a moment and try again.',
      code: 'print_rate_limited',
    });
  }

  const paperWidthMm =
    body.paperWidthMm === undefined ? undefined : Number(body.paperWidthMm);
  if (
    paperWidthMm !== undefined &&
    paperWidthMm !== 58 &&
    paperWidthMm !== 80
  ) {
    return badRequest(
      res,
      'invalid_paper_width',
      'Paper width must be 58 or 80 mm'
    );
  }
  const feedLines =
    body.feedLines === undefined ? undefined : Number(body.feedLines);
  if (
    feedLines !== undefined &&
    (!Number.isInteger(feedLines) || feedLines < 0 || feedLines > 30)
  ) {
    return badRequest(
      res,
      'invalid_feed_lines',
      'Feed lines must be a whole number between 0 and 30'
    );
  }

  const options = {
    printerName: String(body.printerName ?? '').trim() || undefined,
    printerNames: String(body.printerNames ?? '').trim() || undefined,
    paperWidthMm,
    feedLines,
    autoCut:
      body.autoCut === undefined
        ? undefined
        : body.autoCut === true || String(body.autoCut).toLowerCase() === 'true',
    force:
      body.force === true ||
      body.reprint === true ||
      String(body.force).toLowerCase() === 'true' ||
      String(body.reprint).toLowerCase() === 'true',
    idempotencyKey: String(
      req.headers['x-idempotency-key'] || body.idempotencyKey || body.requestId || ''
    ).trim(),
    receiptType: String(body.receiptType || 'receipt').trim().slice(0, 40),
  };

  if (body.data !== undefined) {
    const raw = String(body.data || '').trim();
    if (!raw || !/^[A-Za-z0-9+/=\s]+$/.test(raw) || raw.length > 2 * 1024 * 1024) {
      return badRequest(res, 'invalid_print_data', 'Invalid base64 print payload');
    }
    const parsed = sanitizeReceiptPayload(body);
    if (parsed.error) return badRequest(res, 'invalid_receipt', parsed.error);
    try {
      const result = await printerService.printReceipt(parsed.payload, {
        ...options,
        data: Buffer.from(raw.replace(/\s+/g, ''), 'base64'),
      });
      return res.status(200).json(result);
    } catch (error) {
      return printerFailure(res, error);
    }
  }

  const parsed = sanitizeReceiptPayload(body);
  if (parsed.error) return badRequest(res, 'invalid_receipt', parsed.error);
  if (!parsed.payload.orderId && parsed.payload.items.length === 0) {
    return badRequest(
      res,
      'invalid_receipt',
      'An orderId or at least one receipt item is required'
    );
  }

  try {
    const result = await printerService.printReceipt(parsed.payload, options);
    return res.status(200).json(result);
  } catch (error) {
    return printerFailure(res, error);
  }
}

function getStatus(req, res) {
  return res.status(200).json(
    printerService.getStatus({
      printerName: String(req.query.printerName || '').trim() || undefined,
      printerNames: String(req.query.printerNames || '').trim() || undefined,
    })
  );
}

function listPrinters(req, res) {
  try {
    return res.status(200).json({ printers: printerService.listPrinters() });
  } catch (error) {
    return printerFailure(res, error);
  }
}

module.exports = { printReceipt, getStatus, listPrinters };
