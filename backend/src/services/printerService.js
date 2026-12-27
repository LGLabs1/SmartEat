const ESC = 0x1b;
const GS = 0x1d;
const PAPER_WIDTH = 48;
const NARROW_PAPER_WIDTH = 32;
const DEFAULT_DEDUPE_WINDOW_MS = 4 * 60 * 60 * 1000;
const DEFAULT_FEED_LINES = 14;

let printQueue = Promise.resolve();
const recentPrints = new Map();
let injectedDriver = null;

function printerError(message, code, status = 503) {
  const error = new Error(message);
  error.code = code;
  error.status = status;
  return error;
}

function loadDriver() {
  if (injectedDriver) return injectedDriver;
  try {
    return require('@lastapp/node-printer');
  } catch (err) {
    throw printerError(
      `USB printer driver unavailable: ${err.message}`,
      'printer_driver_unavailable',
      503
    );
  }
}

function setDriver(driver) {
  injectedDriver = driver;
  recentPrints.clear();
}

function asInt(value) {
  if (typeof value === 'number') return Math.trunc(value);
  const parsed = Number.parseInt(String(value ?? ''), 10);
  return Number.isFinite(parsed) ? parsed : 0;
}

function asDouble(value) {
  if (typeof value === 'number') return value;
  const parsed = Number.parseFloat(String(value ?? ''));
  return Number.isFinite(parsed) ? parsed : 0;
}

function escapeAscii(value) {
  const replacements = {
    '\u20b1': 'PHP ',
    '\u2013': '-',
    '\u2014': '-',
    '\u2022': '*',
    '\u201c': '"',
    '\u201d': '"',
    '\u2018': "'",
    '\u2019': "'",
    '\u2026': '...',
    '\u00f1': 'n',
    '\u00d1': 'N',
    '\u00e1': 'a',
    '\u00e0': 'a',
    '\u00e4': 'a',
    '\u00e2': 'a',
    '\u00e9': 'e',
    '\u00e8': 'e',
    '\u00eb': 'e',
    '\u00ea': 'e',
    '\u00ed': 'i',
    '\u00ec': 'i',
    '\u00ef': 'i',
    '\u00ee': 'i',
    '\u00f3': 'o',
    '\u00f2': 'o',
    '\u00f6': 'o',
    '\u00f4': 'o',
    '\u00fa': 'u',
    '\u00f9': 'u',
    '\u00fc': 'u',
    '\u00fb': 'u',
    '\u00c1': 'A',
    '\u00c0': 'A',
    '\u00c4': 'A',
    '\u00c2': 'A',
    '\u00c9': 'E',
    '\u00c8': 'E',
    '\u00cb': 'E',
    '\u00ca': 'E',
    '\u00cd': 'I',
    '\u00cc': 'I',
    '\u00cf': 'I',
    '\u00ce': 'I',
    '\u00d3': 'O',
    '\u00d2': 'O',
    '\u00d6': 'O',
    '\u00d4': 'O',
    '\u00da': 'U',
    '\u00d9': 'U',
    '\u00dc': 'U',
    '\u00db': 'U',
  };
  let out = '';
  for (const char of String(value ?? '')) {
    if (Object.prototype.hasOwnProperty.call(replacements, char)) {
      out += replacements[char];
    } else {
      const code = char.codePointAt(0);
      if (code >= 32 && code <= 126) out += char;
      else if (code === 10 || code === 13 || code === 9) out += ' ';
      else out += '?';
    }
  }
  return out;
}

function wrapAscii(value, width = PAPER_WIDTH) {
  const words = escapeAscii(value).split(/\s+/).filter(Boolean);
  const lines = [];
  let current = '';
  for (const word of words) {
    if (word.length > width) {
      if (current) {
        lines.push(current);
        current = '';
      }
      for (let i = 0; i < word.length; i += width) {
        lines.push(word.slice(i, i + width));
      }
      continue;
    }
    if (!current) current = word;
    else if (current.length + 1 + word.length <= width) current += ` ${word}`;
    else {
      lines.push(current);
      current = word;
    }
  }
  if (current) lines.push(current);
  return lines.length ? lines : [''];
}

function formatMoney(value) {
  return `PHP ${asDouble(value).toFixed(2)}`;
}

function formatDateTime(dateValue) {
  const date = dateValue instanceof Date ? dateValue : new Date(dateValue || Date.now());
  if (Number.isNaN(date.getTime())) return formatDateTime(Date.now());
  let hours = date.getHours();
  if (hours > 12) hours -= 12;
  else if (hours === 0) hours = 12;
  const minutes = String(date.getMinutes()).padStart(2, '0');
  const period = date.getHours() >= 12 ? 'PM' : 'AM';
  const month = String(date.getMonth() + 1).padStart(2, '0');
  const day = String(date.getDate()).padStart(2, '0');
  return `${month}/${day}/${date.getFullYear()} ${hours}:${minutes} ${period}`;
}

function paymentLabel(method) {
  switch (String(method ?? '').trim().toLowerCase()) {
    case 'gcash':
      return 'GCash';
    case 'other':
      return 'Other E-Wallet';
    default:
      return 'Cash';
  }
}

function isPrinterOffline(printer) {
  const status = Array.isArray(printer.status) ? printer.status : [];
  const attributes = Array.isArray(printer.attributes) ? printer.attributes : [];
  return (
    status.some((entry) => /offline|error|paper|jam/i.test(String(entry))) ||
    attributes.some((entry) => /offline|error/i.test(String(entry))) ||
    Number(printer.statusNumber || 0) > 0
  );
}

function isVirtualPrinter(printer) {
  return /print to pdf|onenote|fax|xps|pdf|virtual/i.test(
    `${printer.name || ''} ${printer.driverName || ''}`
  );
}

function parsePrinterNames(value) {
  if (Array.isArray(value)) {
    return value.map((name) => String(name || '').trim()).filter(Boolean);
  }
  return String(value || '')
    .split(/[,;\n]+/)
    .map((name) => name.trim())
    .filter(Boolean);
}

function configuredPrinterNames(options = {}) {
  return parsePrinterNames(
    options.printerNames ||
      options.printerName ||
      process.env.PRINTER_NAMES ||
      process.env.RECEIPT_PRINTER_NAMES ||
      process.env.PRINTER_NAME ||
      process.env.RECEIPT_PRINTER_NAME ||
      ''
  );
}

function detectPrinters(options = {}) {
  const driver = loadDriver();
  const printers = driver.getPrinters() || [];
  const requested = configuredPrinterNames(options);

  if (requested.length) {
    return requested.map((name) => {
      const match = printers.find(
        (printer) => String(printer.name || '').toLowerCase() === name.toLowerCase()
      );
      if (!match) {
        throw printerError(
          `Configured printer "${name}" is not installed on this computer.`,
          'printer_not_found'
        );
      }
      return match;
    });
  }

  const candidates = printers.filter((printer) => !isVirtualPrinter(printer));
  const matchesName = candidates.filter((printer) => /rp30a/i.test(printer.name || ''));
  const matchesDriver = candidates.filter((printer) =>
    /generic\s*\/\s*text\s*only/i.test(printer.driverName || '')
  );
  const pool = matchesName.length
    ? matchesName
    : matchesDriver.length
      ? matchesDriver
      : candidates;

  const online = pool.filter((printer) => !isPrinterOffline(printer));
  if (online.length) return online;
  if (pool.length) return pool;

  const defaultName = driver.getDefaultPrinterName
    ? driver.getDefaultPrinterName()
    : null;
  if (defaultName) {
    const fallback = printers.find(
      (printer) => String(printer.name || '').toLowerCase() === String(defaultName).toLowerCase()
    );
    if (fallback && !isVirtualPrinter(fallback)) return [fallback];
  }

  throw printerError(
    'No receipt printer found on this computer. Set PRINTER_NAMES in backend/.env.',
    'printer_not_found'
  );
}

function detectPrinter(configuredName) {
  const options =
    typeof configuredName === 'string'
      ? { printerName: configuredName }
      : configuredName || {};
  return detectPrinters(options)[0];
}

function autoCutEnabled() {
  return String(process.env.PRINTER_AUTO_CUT || '').trim().toLowerCase() === 'true';
}

function feedLines() {
  const configured = Number(process.env.PRINTER_FEED_LINES);
  if (!Number.isFinite(configured)) return DEFAULT_FEED_LINES;
  return Math.max(0, Math.min(30, Math.trunc(configured)));
}

function paperWidth(options = {}) {
  return Number(options.paperWidthMm) === 58
    ? NARROW_PAPER_WIDTH
    : PAPER_WIDTH;
}

function buildReceiptBytes(payload = {}, options = {}) {
  const width = paperWidth(options);
  const chunks = [];
  const add = (...bytes) => chunks.push(Buffer.from(bytes));
  const line = (value) => add(...Buffer.from(`${escapeAscii(value)}\n`, 'ascii'));
  const divider = () => line('-'.repeat(width));

  const twoColumn = (left, right) => {
    const leftText = escapeAscii(left);
    const rightText = escapeAscii(right);
    if (rightText.length >= width) {
      line(rightText);
      return;
    }
    if (leftText.length + rightText.length + 1 <= width) {
      line(`${leftText}${' '.repeat(width - leftText.length - rightText.length)}${rightText}`);
    } else {
      line(leftText);
      line(`${' '.repeat(width - rightText.length)}${rightText}`);
    }
  };

  add(ESC, 0x40);
  add(ESC, 0x74, 0x00);

  add(ESC, 0x61, 0x01);
  add(ESC, 0x45, 0x01);
  add(GS, 0x21, 0x11);
  const businessName = String(payload.businessName || 'SMARTEAT').trim();
  const header = businessName ? businessName.toUpperCase() : 'SMARTEAT';
  for (const part of wrapAscii(header, Math.floor(width / 2))) line(part);
  add(GS, 0x21, 0x00);
  add(ESC, 0x45, 0x00);

  const address = String(payload.address || '').trim();
  if (address) {
    for (const part of wrapAscii(address, width)) line(part);
  }
  line('SALES RECEIPT');
  line('');
  add(ESC, 0x61, 0x00);

  const orderId = String(payload.orderId || payload.transactionId || '').trim();
  const shortId = orderId.length <= 8 ? orderId : orderId.slice(0, 8);
  line(`Order #${shortId}`);
  line(`Date: ${formatDateTime(payload.createdAt)}`);
  const customerName = String(payload.customerName || '').trim();
  if (customerName) {
    for (const part of wrapAscii(`Customer: ${customerName}`, width)) line(part);
  }
  divider();

  const items = Array.isArray(payload.items) ? payload.items : [];
  for (const item of items) {
    if (!item || typeof item !== 'object') continue;
    const name = String(item.name || 'Item').trim();
    const qty = asInt(item.quantity);
    const price = asDouble(item.price);
    const subtotal = item.subtotal != null ? asDouble(item.subtotal) : price * qty;
    for (const part of wrapAscii(name || 'Item', width)) line(part);
    twoColumn(`  ${qty}x ${formatMoney(price)}`, formatMoney(subtotal));
  }

  divider();
  add(ESC, 0x45, 0x01);
  add(GS, 0x21, 0x01);
  twoColumn('TOTAL', formatMoney(payload.totalAmount));
  add(GS, 0x21, 0x00);
  add(ESC, 0x45, 0x00);

  line(`Payment: ${paymentLabel(payload.paymentMethod)}`);
  const paymentStatus = String(payload.paymentStatus || 'paid').trim().toLowerCase();
  if (paymentStatus !== 'paid') line(`Status: ${paymentStatus.toUpperCase()}`);
  if (payload.amountReceived != null) {
    twoColumn('Amount Received', formatMoney(payload.amountReceived));
  }
  if (payload.change != null) {
    twoColumn('Change', formatMoney(payload.change));
  }
  const reference = String(payload.referenceNumber || '').trim();
  if (reference) {
    for (const part of wrapAscii(`Ref: ${reference}`, width)) line(part);
  }

  line('');
  add(ESC, 0x61, 0x01);
  line('Thank you!');
  const footer = String(payload.footer || 'Powered by SmartEat').trim();
  if (footer) {
    for (const part of wrapAscii(footer, width)) line(part);
  }

  add(ESC, 0x64, Math.max(0, Math.min(30, asInt(options.feedLines ?? feedLines()))));
  if (options.autoCut === true || (options.autoCut == null && autoCutEnabled())) {
    add(GS, 0x56, 0x42, 0x00);
  }
  return Buffer.concat(chunks);
}

function dedupeWindowMs() {
  const configured = Number(process.env.PRINTER_DEDUPE_WINDOW_MS);
  return Number.isFinite(configured) && configured >= 0
    ? configured
    : DEFAULT_DEDUPE_WINDOW_MS;
}

function pruneDedupeCache(now) {
  const window = dedupeWindowMs();
  for (const [key, timestamp] of recentPrints.entries()) {
    if (now - timestamp >= window) recentPrints.delete(key);
  }
  while (recentPrints.size > 500) {
    const oldest = recentPrints.keys().next().value;
    if (oldest === undefined) break;
    recentPrints.delete(oldest);
  }
}

function resetDedupeCache() {
  recentPrints.clear();
}

function callPrintDirect(driver, options) {
  return new Promise((resolve, reject) => {
    let settled = false;
    const done = (err, jobId) => {
      if (settled) return;
      settled = true;
      if (err) reject(err);
      else resolve(jobId);
    };
    try {
      const result = driver.printDirect({
        ...options,
        success: (jobId) => done(null, jobId),
        error: (err) => done(err),
      });
      if (result && typeof result.then === 'function') {
        result.then((jobId) => done(null, jobId), (err) => done(err));
      }
    } catch (err) {
      done(err);
    }
  });
}

function printReceipt(payload = {}, options = {}) {
  const orderId = String(payload.orderId || payload.transactionId || '').trim();
  const requestKey = String(options.idempotencyKey || options.requestId || '').trim();
  const dedupeKey = requestKey
    ? `key:${requestKey}`
    : orderId
      ? `order:${orderId}:${options.receiptType || 'receipt'}`
      : '';
  const force = Boolean(options.force);

  if (dedupeKey && !force) {
    const now = Date.now();
    pruneDedupeCache(now);
    if (recentPrints.has(dedupeKey)) {
      return Promise.resolve({ printed: false, duplicate: true, dedupeKey });
    }
  }

  const job = printQueue.then(async () => {
    loadDriver();
    const printers = detectPrinters(options);
    if (printers.every(isPrinterOffline)) {
      throw printerError(
        `Printer "${printers.map((printer) => printer.name).join(', ')}" is offline or has an error. Check the USB connection.`,
        'printer_offline'
      );
    }

    const data = options.data
      ? Buffer.isBuffer(options.data)
        ? options.data
        : Buffer.from(String(options.data), 'base64')
      : buildReceiptBytes(payload, options);

    const results = [];
    for (const printer of printers) {
      if (isPrinterOffline(printer)) {
        results.push({
          printer: printer.name,
          portName: printer.portName || null,
          printed: false,
          code: 'printer_offline',
          error: 'Printer is offline or has an error. Check the USB connection.',
        });
        continue;
      }
      try {
        const jobId = await callPrintDirect(loadDriver(), {
          data,
          printer: printer.name,
          type: 'RAW',
          docname: options.receiptType === 'kitchen_ticket'
            ? `SmartEat Kitchen Ticket${orderId ? ` ${orderId.slice(0, 8)}` : ''}`
            : orderId
              ? `SmartEat Receipt ${orderId.slice(0, 8)}`
              : 'SmartEat Receipt',
        });
        results.push({
          printer: printer.name,
          portName: printer.portName || null,
          printed: true,
          jobId,
        });
      } catch (err) {
        results.push({
          printer: printer.name,
          portName: printer.portName || null,
          printed: false,
          code: 'print_failed',
          error: err.message,
        });
      }
    }

    const successful = results.filter((result) => result.printed);
    if (!successful.length) {
      const failed = results
        .map((result) => `"${result.printer}": ${result.error}`)
        .join('; ');
      throw printerError(`Failed to send receipt: ${failed}`, 'print_failed', 500);
    }
    if (dedupeKey) {
      recentPrints.set(dedupeKey, Date.now());
    }
    return {
      printed: true,
      duplicate: false,
      jobId: successful[0].jobId,
      printer: successful[0].printer,
      printers: successful.map((result) => result.printer),
      results,
      portName: successful[0].portName,
      bytes: data.length,
      autoCut: options.autoCut == null ? autoCutEnabled() : Boolean(options.autoCut),
    };
  });

  printQueue = job.catch(() => {});
  return job;
}

function getStatus(options = {}) {
  const configured = configuredPrinterNames(options).length > 0;
  try {
    const printers = detectPrinters(options);
    const statuses = printers.map((printer) => ({
      printer: printer.name,
      driverName: printer.driverName || null,
      portName: printer.portName || null,
      offline: isPrinterOffline(printer),
      status: printer.status || [],
      attributes: printer.attributes || [],
    }));
    const primary = printers[0];
    const available = statuses.some((entry) => !entry.offline);
    return {
      available,
      configured,
      printer: primary ? primary.name : null,
      printers: statuses,
      driverName: primary ? primary.driverName || null : null,
      portName: primary ? primary.portName || null : null,
      status: primary ? primary.status || [] : [],
      attributes: primary ? primary.attributes || [] : [],
      autoCut: autoCutEnabled(),
      reason: available ? null : 'Printer is offline or reporting an error',
    };
  } catch (err) {
    return {
      available: false,
      configured,
      printer: null,
      printers: [],
      driverName: null,
      portName: null,
      status: [],
      attributes: [],
      autoCut: autoCutEnabled(),
      reason: err.message,
      code: err.code || 'printer_unavailable',
    };
  }
}

function listPrinters() {
  const driver = loadDriver();
  return (driver.getPrinters() || []).map((printer) => ({
    name: printer.name,
    driverName: printer.driverName || null,
    portName: printer.portName || null,
    offline: isPrinterOffline(printer),
    virtual: isVirtualPrinter(printer),
    status: printer.status || [],
    attributes: printer.attributes || [],
  }));
}

module.exports = {
  PAPER_WIDTH,
  escapeAscii,
  wrapAscii,
  formatMoney,
  formatDateTime,
  buildReceiptBytes,
  detectPrinter,
  detectPrinters,
  isPrinterOffline,
  isVirtualPrinter,
  getStatus,
  listPrinters,
  printReceipt,
  resetDedupeCache,
  setDriver,
};
