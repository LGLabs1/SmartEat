const test = require('node:test');
const assert = require('node:assert/strict');

const printerService = require('../src/services/printerService');
const printerController = require('../src/controllers/printerController');

function makeDriver(printers = []) {
  const jobs = [];
  return {
    jobs,
    getPrinters: () => printers,
    getDefaultPrinterName: () => printers[0]?.name,
    printDirect: (options) => {
      jobs.push(options);
      if (options.success) options.success(jobs.length);
    },
  };
}

function makeRes() {
  const res = {
    statusCode: 200,
    body: null,
    status(code) {
      this.statusCode = code;
      return this;
    },
    json(payload) {
      this.body = payload;
      return this;
    },
  };
  return res;
}

const RP30A = {
  name: 'RP30A',
  driverName: 'Generic / Text Only',
  portName: 'USB003',
  datatype: 'RAW',
  status: [],
  statusNumber: 0,
  attributes: ['DO-COMPLETE-FIRST', 'LOCAL', 'SHARED'],
};

const OFFLINE_PRINTER = {
  ...RP30A,
  attributes: ['LOCAL', 'OFFLINE'],
};

const PDF_PRINTER = {
  name: 'Microsoft Print to PDF',
  driverName: 'Microsoft Print To PDF',
  portName: 'PORTPROMPT:',
  status: [],
  attributes: ['LOCAL'],
};

test.afterEach(() => {
  printerService.setDriver(null);
  printerService.resetDedupeCache();
  delete process.env.PRINTER_NAME;
  delete process.env.PRINTER_AUTO_CUT;
  delete process.env.PRINTER_DEDUPE_WINDOW_MS;
  delete process.env.PRINTER_FEED_LINES;
  delete process.env.PRINTER_NAMES;
  delete process.env.RECEIPT_PRINTER_NAMES;
});

test('auto-detects the RP30A-U printer and skips virtual printers', () => {
  const driver = makeDriver([PDF_PRINTER, RP30A]);
  printerService.setDriver(driver);
  assert.equal(printerService.detectPrinter().name, 'RP30A');
  assert.equal(printerService.getStatus().available, true);
  assert.equal(printerService.getStatus().autoCut, false);
});

test('reports offline printer status without sending a job', async () => {
  printerService.setDriver(makeDriver([OFFLINE_PRINTER]));
  const status = printerService.getStatus();
  assert.equal(status.available, false);
  await assert.rejects(
    () => printerService.printReceipt({ orderId: 'OFF1', items: [], totalAmount: 0 }),
    (err) => err.code === 'printer_offline' && err.status === 503
  );
});

test('respects PRINTER_NAME configuration and reports missing printers', () => {
  printerService.setDriver(makeDriver([RP30A]));
  process.env.PRINTER_NAME = 'RP30A';
  assert.equal(printerService.detectPrinter().name, 'RP30A');
  process.env.PRINTER_NAME = 'Missing Printer';
  assert.throws(
    () => printerService.detectPrinter(),
    (err) => err.code === 'printer_not_found'
  );
});

test('builds an aligned 80mm ESC/POS receipt in PHP with optional cut', () => {
  const receipt = {
    businessName: 'Smart Eat Cafe',
    address: 'Manila, Philippines',
    orderId: 'ORDER-123456789',
    customerName: 'Juan Dela Cruz',
    items: [
      { name: 'Chicken Adobo', quantity: 2, price: 120.5, subtotal: 241 },
      { name: 'Rice', quantity: 1, price: 35 },
    ],
    totalAmount: 276,
    paymentMethod: 'gcash',
    createdAt: '2026-12-26T13:30:00',
    footer: 'Salamat!',
  };

  const bytes = printerService.buildReceiptBytes(receipt);
  const text = bytes.toString('ascii');
  const dividerWidths = text
    .split('\n')
    .filter((line) => /^-+$/.test(line))
    .map((line) => line.length);

  assert.deepEqual([...bytes.subarray(0, 2)], [0x1b, 0x40]);
  assert.ok(dividerWidths.includes(48));
  assert.match(text, /SMART EAT CAFE/);
  assert.match(text, /Order #ORDER-12/);
  assert.match(text, /Customer: Juan Dela Cruz/);
  assert.match(text, /2x PHP 120\.50\s+PHP 241\.00/);
  assert.match(text, /1x PHP 35\.00\s+PHP 35\.00/);
  assert.match(text, /TOTAL\s+PHP 276\.00/);
  assert.match(text, /Payment: GCash/);
  assert.match(text, /Thank you!/);
  assert.match(text, /Salamat!/);
  assert.equal(bytes.includes(Buffer.from([0x1d, 0x56, 0x42, 0x00])), false);

  const cutBytes = printerService.buildReceiptBytes(receipt, { autoCut: true });
  assert.equal(cutBytes.includes(Buffer.from([0x1d, 0x56, 0x42, 0x00])), true);

  const narrowText = printerService
    .buildReceiptBytes(receipt, { paperWidthMm: 58 })
    .toString('ascii');
  const narrowDividerWidths = narrowText
    .split('\n')
    .filter((line) => /^-+$/.test(line))
    .map((line) => line.length);
  assert.ok(narrowDividerWidths.includes(32));
  assert.equal(narrowDividerWidths.includes(48), false);
});

test('printReceipt sends raw bytes once and suppresses duplicates', async () => {
  const driver = makeDriver([RP30A]);
  printerService.setDriver(driver);
  const receipt = {
    orderId: 'DUP-001',
    items: [{ name: 'Coffee', quantity: 1, price: 100 }],
    totalAmount: 100,
  };

  const first = await printerService.printReceipt(receipt);
  const second = await printerService.printReceipt(receipt);
  const manual = await printerService.printReceipt(receipt, { force: true });

  assert.equal(first.printed, true);
  assert.equal(first.printer, 'RP30A');
  assert.equal(second.duplicate, true);
  assert.equal(manual.printed, true);
  assert.equal(driver.jobs.length, 2);
  assert.equal(driver.jobs[0].type, 'RAW');
  assert.ok(Buffer.isBuffer(driver.jobs[0].data));
});

test('controller validates receipt payload and maps printer errors', async () => {
  printerService.setDriver(makeDriver([OFFLINE_PRINTER]));
  const res = makeRes();
  await printerController.printReceipt(
    {
      user: { uid: 'u1', eateryId: 'e1' },
      ip: '192.168.1.28',
      headers: {},
      body: {
        orderId: 'ERR-1',
        items: [{ name: 'Tea', quantity: 1, price: 50 }],
        totalAmount: 50,
      },
    },
    res
  );
  assert.equal(res.statusCode, 503);
  assert.equal(res.body.code, 'printer_offline');

  const badRes = makeRes();
  await printerController.printReceipt(
    {
      user: { uid: 'u1', eateryId: 'e1' },
      ip: '192.168.1.28',
      headers: {},
      body: { totalAmount: 'not-a-number' },
    },
    badRes
  );
  assert.equal(badRes.statusCode, 400);
  assert.equal(badRes.body.code, 'invalid_receipt');

  const badWidthRes = makeRes();
  await printerController.printReceipt(
    {
      user: { uid: 'u1', eateryId: 'e1' },
      ip: '192.168.1.28',
      headers: {},
      body: { paperWidthMm: 18 },
    },
    badWidthRes
  );
  assert.equal(badWidthRes.statusCode, 400);
  assert.equal(badWidthRes.body.code, 'invalid_paper_width');
});

test('feeds enough paper to show the last line and respects PRINTER_FEED_LINES', () => {
  const receipt = { orderId: 'FEED-1', items: [], totalAmount: 0 };
  const defaultBytes = printerService.buildReceiptBytes(receipt);
  assert.ok(defaultBytes.includes(Buffer.from([0x1b, 0x64, 0x0e])));

  process.env.PRINTER_FEED_LINES = '16';
  const customBytes = printerService.buildReceiptBytes(receipt);
  assert.ok(customBytes.includes(Buffer.from([0x1b, 0x64, 0x10])));
});

test('auto-detects both RP30A_1 and RP30A_2 and prints one receipt to each', async () => {
  const first = { ...RP30A, name: 'RP30A_1', portName: 'USB004' };
  const second = { ...RP30A, name: 'RP30A_2', portName: 'USB003' };
  const driver = makeDriver([first, second]);
  printerService.setDriver(driver);

  assert.deepEqual(
    printerService.getStatus().printers.map((entry) => entry.printer),
    ['RP30A_1', 'RP30A_2']
  );

  const result = await printerService.printReceipt({
    orderId: 'DUAL-1',
    items: [{ name: 'Adobo', quantity: 1, price: 100 }],
    totalAmount: 100,
  });

  assert.equal(result.printed, true);
  assert.deepEqual(result.printers, ['RP30A_1', 'RP30A_2']);
  assert.equal(driver.jobs.length, 2);
  assert.deepEqual(
    driver.jobs.map((job) => job.printer),
    ['RP30A_1', 'RP30A_2']
  );
  assert.equal(driver.jobs[0].data.equals(driver.jobs[1].data), true);

  const duplicate = await printerService.printReceipt({ orderId: 'DUAL-1', items: [], totalAmount: 100 });
  assert.equal(duplicate.duplicate, true);
  assert.equal(driver.jobs.length, 2);
});

test('routes a role-specific print to only the selected USB printer', async () => {
  const first = { ...RP30A, name: 'RP30A_1', portName: 'USB004' };
  const second = { ...RP30A, name: 'RP30A_2', portName: 'USB003' };
  const driver = makeDriver([first, second]);
  printerService.setDriver(driver);
  process.env.PRINTER_NAMES = 'RP30A_1,RP30A_2';

  const result = await printerService.printReceipt(
    { orderId: 'ROLE-1', items: [], totalAmount: 0 },
    { printerName: 'RP30A_2', receiptType: 'kitchen_ticket' }
  );

  assert.deepEqual(result.printers, ['RP30A_2']);
  assert.equal(driver.jobs.length, 1);
  assert.equal(driver.jobs[0].printer, 'RP30A_2');
  assert.equal(driver.jobs[0].docname, 'SmartEat Kitchen Ticket ROLE-1');
});
