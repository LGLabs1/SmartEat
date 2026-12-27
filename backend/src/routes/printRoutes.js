const express = require('express');
const router = express.Router();
const { verifyToken, checkRole } = require('../middleware/auth');
const {
  printReceipt,
  getStatus,
  listPrinters,
} = require('../controllers/printerController');

router.post('/', verifyToken, printReceipt);
router.get('/status', verifyToken, getStatus);
router.get('/printers', verifyToken, checkRole(['admin', 'manager']), listPrinters);

module.exports = router;
