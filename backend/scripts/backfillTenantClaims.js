#!/usr/bin/env node
/**
 * Copy each user's eateryId/role from Firestore into Firebase Auth custom
 * claims. Once present, verifyToken can resolve the tenant without a Firestore
 * read on every authenticated request.
 *
 * Usage:
 *   npm run backfill:tenant-claims            # dry run
 *   npm run backfill:tenant-claims -- --apply # write claims
 */

const { admin, db } = require('../src/config/firebase');

const apply = process.argv.includes('--apply');

function claimsMatch(existing, desired) {
  return Object.keys(desired).every(
    (key) => String(existing[key] || '').trim() === desired[key],
  );
}

async function main() {
  const snapshot = await db.collection('users').get();
  let eligible = 0;
  let updated = 0;
  let skipped = 0;
  let failed = 0;

  for (const doc of snapshot.docs) {
    const data = doc.data() || {};
    const uid = doc.id;
    const eateryId = String(data.eateryId || '').trim();
    const role = String(data.role || 'staff').trim() || 'staff';

    if (!eateryId) {
      skipped += 1;
      continue;
    }
    eligible += 1;

    try {
      const user = await admin.auth().getUser(uid);
      const existing = user.customClaims || {};
      const desired = { ...existing, eateryId, role };

      if (claimsMatch(existing, { eateryId, role })) {
        continue;
      }

      if (apply) {
        await admin.auth().setCustomUserClaims(uid, desired);
        updated += 1;
      } else {
        updated += 1;
      }
    } catch (error) {
      failed += 1;
      if (error.code !== 'auth/user-not-found') {
        console.warn(`Could not update claims for ${uid}: ${error.message}`);
      }
    }
  }

  console.log(
    JSON.stringify(
      {
        mode: apply ? 'apply' : 'dry-run',
        scanned: snapshot.size,
        eligible,
        missingEateryId: skipped,
        claimsToUpdate: updated,
        failed,
      },
      null,
      2,
    ),
  );

  if (!apply && updated > 0) {
    console.log('\nRe-run with --apply to write these claims.');
  }
}

main().catch((error) => {
  console.error('Backfill failed:', error.message);
  process.exitCode = 1;
});
