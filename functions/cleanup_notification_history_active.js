/* eslint-disable no-console */

// One-off cleanup: deactivate legacy "Notification history is active" records.
//
// Usage (from repo root):
//   $env:FIREBASE_SERVICE_ACCOUNT_PATH="C:\path\service-account.json"
//   node functions/cleanup_notification_history_active.js
//
// Env:
//   CLEANUP_DRY_RUN=true   Only report what would change.

const admin = require('firebase-admin');
const fs = require('fs');

function initAdmin() {
  if (admin.apps.length) return;
  const path = String(process.env.FIREBASE_SERVICE_ACCOUNT_PATH || '').trim();
  if (path) {
    const raw = fs.readFileSync(path, 'utf8');
    admin.initializeApp({
      credential: admin.credential.cert(JSON.parse(raw)),
    });
    return;
  }
  admin.initializeApp({
    credential: admin.credential.applicationDefault(),
  });
}

async function main() {
  initAdmin();
  const db = admin.firestore();
  const dryRun = String(process.env.CLEANUP_DRY_RUN || '').toLowerCase() === 'true';

  const snapshot = await db
    .collection('notifications')
    .where('dedupeKey', '>=', 'notification_history_active_')
    .where('dedupeKey', '<', 'notification_history_active_~')
    .get();

  let matched = 0;
  let updated = 0;
  for (const doc of snapshot.docs) {
    const data = doc.data() || {};
    if (!String(data.dedupeKey || '').startsWith('notification_history_active_')) {
      continue;
    }
    matched += 1;
    if (dryRun) continue;
    await doc.ref.update({
      active: false,
      resolvedAt: admin.firestore.FieldValue.serverTimestamp(),
      updatedAt: admin.firestore.FieldValue.serverTimestamp(),
    });
    updated += 1;
  }

  console.log(`Matched: ${matched}`);
  console.log(dryRun ? 'Dry run: no changes written.' : `Deactivated: ${updated}`);
}

main().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});
