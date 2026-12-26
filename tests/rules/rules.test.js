const test = require('node:test');
const fs = require('node:fs');
const path = require('node:path');
const {
  initializeTestEnvironment,
  assertFails,
  assertSucceeds,
} = require('@firebase/rules-unit-testing');

const projectId = 'demo-smarteat-rules';
const [emulatorHost, emulatorPort] = (
  process.env.FIRESTORE_EMULATOR_HOST || '127.0.0.1:8085'
).split(':');
const rules = fs.readFileSync(
  path.join(__dirname, '..', '..', 'firestore.rules'),
  'utf8',
);

let env;

test.before(async () => {
  env = await initializeTestEnvironment({
    projectId,
    firestore: {
      rules,
      host: emulatorHost,
      port: Number(emulatorPort),
    },
  });
});

test.after(async () => {
  if (env) await env.cleanup();
});

test.beforeEach(async () => {
  await env.clearFirestore();
});

async function seed(builder) {
  await env.withSecurityRulesDisabled(async (context) => {
    await builder(context.firestore());
  });
}

function user(eateryId, role, approved) {
  return {
    eateryId,
    role,
    isAdmin: role === 'admin',
    approved,
    firstName: 'Seed',
    email: `${role}@example.com`,
    createdAt: new Date(),
    updatedAt: new Date(),
  };
}

const joinMetadata = (eateryId, ownerUid, name) => ({
  eateryId,
  ownerUid,
  name,
  createdAt: new Date(),
  updatedAt: new Date(),
});

async function seedBase() {
  await seed(async (db) => {
    await db.doc('eateries/E1').set(joinMetadata('E1', 'admin', 'Main'));
    await db.doc('eateries/E2').set(joinMetadata('E2', 'other', 'Other'));
    await db.doc('users/admin').set(user('E1', 'admin', true));
    await db.doc('users/staff').set(user('E1', 'staff', true));
    await db.doc('users/pending').set(user('E1', 'staff', false));
    await db.doc('users/other').set(user('E2', 'admin', true));
    await db.doc('users/other_staff').set(user('E2', 'staff', false));
  });
}

const db = (uid) => env.authenticatedContext(uid).firestore();

const notification = (eateryId, overrides = {}) => ({
  eateryId,
  title: 'Notice',
  body: 'Something happened',
  type: 'info',
  source: 'system',
  audience: 'all',
  allowedRoles: ['staff', 'admin', 'manager', 'all'],
  targetUids: [],
  dedupeKey: 'notice_1',
  data: {},
  active: true,
  ...overrides,
});

test('users: role and admin escalation is denied', async () => {
  await seedBase();
  const admin = db('admin');
  const staff = db('staff');

  await assertFails(staff.doc('users/staff').update({ role: 'admin' }));
  await assertFails(staff.doc('users/staff').update({ isAdmin: true }));
  await assertFails(admin.doc('users/staff').update({ role: 'admin' }));
  await assertFails(admin.doc('users/staff').update({ isAdmin: true }));
  await assertFails(admin.doc('users/staff').update({ eateryId: 'E2' }));
  await assertSucceeds(staff.doc('users/staff').update({ firstName: 'Edited' }));
});

test('payables: staff writes are denied and amounts are validated', async () => {
  await seedBase();
  const admin = db('admin');
  const staff = db('staff');
  const ref = 'eateries/E1/payables/p1';

  await assertFails(
    staff.doc(ref).set({ eateryId: 'E1', name: 'Rent', amount: 1000 }),
  );
  await assertSucceeds(
    admin.doc(ref).set({ eateryId: 'E1', name: 'Rent', amount: 1000, status: 'unpaid' }),
  );
  await assertFails(admin.doc(ref).update({ amount: -100 }));
  await assertFails(admin.doc(ref).update({ amount: '1000' }));
  await assertSucceeds(admin.doc(ref).update({ status: 'paid' }));
});

test('tenant isolation: cross-eatery admin writes are denied', async () => {
  await seedBase();
  await seed(async (firestore) => {
    await firestore.doc('eateries/E1/payables/p1').set({
      eateryId: 'E1',
      name: 'Rent',
      amount: 100,
    });
    await firestore.doc('eateries/E1/settings/pos').set({ eateryId: 'E1' });
  });

  const otherAdmin = db('other');
  await assertFails(
    otherAdmin.doc('eateries/E1/payables/p1').update({ amount: 1 }),
  );
  await assertFails(
    otherAdmin.doc('eateries/E1/settings/pos').update({ receiptFooter: 'x' }),
  );
});

test('expenses: forged inventory purchase posts are denied', async () => {
  await seedBase();
  await seed(async (firestore) => {
    await firestore.doc('eateries/E1/purchase_receipts/R1').set({
      eateryId: 'E1',
      receiptNumber: 'PL-1',
      status: 'received',
      items: [
        {
          itemId: 'i1',
          qtyBase: 1,
          qtyPurchased: 1,
          conversionFactor: 1,
          unitCostPerBase: 10,
        },
      ],
      receivedAt: new Date(),
    });
  });

  const staff = db('staff');
  const admin = db('admin');

  await assertFails(
    staff.doc('eateries/E1/expenses/forged').set({
      eateryId: 'E1',
      name: 'Fake purchase',
      amount: 999999,
      source: 'inventory_purchase',
      linkedPurchaseId: 'R1',
    }),
  );
  await assertFails(
    staff.doc('eateries/E1/purchase_receipts/R2').set({
      eateryId: 'E1',
      receiptNumber: 'PL-2',
      status: 'received',
      items: [{ itemId: 'i1', qtyBase: 1, qtyPurchased: 1, unitCostPerBase: 1 }],
      receivedAt: new Date(),
    }),
  );
  await assertSucceeds(
    admin.doc('eateries/E1/expenses/valid').set({
      eateryId: 'E1',
      name: 'Inventory purchase - PL-1',
      amount: 10,
      source: 'inventory_purchase',
      linkedPurchaseId: 'R1',
    }),
  );
});

test('orders: forged totals are denied and legitimate POS flows still work', async () => {
  await seedBase();
  const staff = db('staff');
  const order = {
    eateryId: 'E1',
    createdBy: 'staff',
    createdByName: 'Seed Staff',
    status: 'preparing',
    items: [{ menuItemId: 'm1', quantity: 2, price: 10, servedQty: 0 }],
    totalAmount: 20,
  };

  await assertSucceeds(staff.doc('eateries/E1/orders/o1').set(order));
  await assertFails(
    staff.doc('eateries/E1/orders/negative').set({ ...order, totalAmount: -50 }),
  );
  await assertFails(
    staff.doc('eateries/E1/orders/huge').set({ ...order, totalAmount: 1e12 }),
  );
  await assertFails(
    staff.doc('eateries/E1/orders/spoofed').set({ ...order, createdBy: 'admin' }),
  );

  const o1 = staff.doc('eateries/E1/orders/o1');
  await assertSucceeds(
    o1.update({
      status: 'completed',
      completedAt: new Date(),
      updatedAt: new Date(),
    }),
  );
  await assertFails(o1.update({ status: 'preparing', totalAmount: -1 }));
  await assertFails(o1.update({ eateryId: 'E2' }));

  await assertSucceeds(
    staff.doc('eateries/E1/orders/o2').set(order),
  );
  await assertSucceeds(
    staff.doc('eateries/E1/orders/o2').update({
      items: [{ menuItemId: 'm1', quantity: 3, price: 10, servedQty: 0 }],
      totalAmount: 30,
      updatedAt: new Date(),
    }),
  );
  await assertSucceeds(
    staff.doc('eateries/E1/orders/o2').update({
      items: [{ menuItemId: 'm1', quantity: 3, price: 10, servedQty: 3 }],
      updatedAt: new Date(),
    }),
  );
});

test('orders: table numbers are validated and immutable', async () => {
  await seedBase();
  const staff = db('staff');
  const order = {
    eateryId: 'E1',
    createdBy: 'staff',
    createdByName: 'Seed Staff',
    status: 'preparing',
    items: [{ menuItemId: 'm1', quantity: 1, price: 10, servedQty: 0 }],
    totalAmount: 10,
    tableNumber: 3,
  };
  const ref = 'eateries/E1/orders/t1';

  await assertSucceeds(staff.doc(ref).set(order));
  await assertFails(staff.doc('eateries/E1/orders/bad').set({ ...order, tableNumber: 0 }));
  await assertFails(
    staff.doc('eateries/E1/orders/bad').set({ ...order, tableNumber: 201 }),
  );
  await assertFails(
    staff.doc(ref).update({ tableNumber: 4, updatedAt: new Date() }),
  );
  await assertSucceeds(
    staff.doc(ref).update({
      status: 'completed',
      completedAt: new Date(),
      updatedAt: new Date(),
    }),
  );
});

test('table locks: staff reserves same-eatery tables with a matching lock id', async () => {
  await seedBase();
  const staff = db('staff');
  const lock = {
    eateryId: 'E1',
    tableNumber: 3,
    activeOrderId: 'o1',
    updatedBy: 'staff',
    updatedAt: new Date(),
  };

  await assertSucceeds(staff.doc('eateries/E1/table_locks/3').set(lock));
  await assertSucceeds(
    staff.doc('eateries/E1/table_locks/3').update({
      activeOrderId: 'o2',
      updatedAt: new Date(),
    }),
  );
  await assertFails(
    staff.doc('eateries/E1/table_locks/4').set({ ...lock, tableNumber: 3 }),
  );
  await assertFails(
    staff.doc('eateries/E1/table_locks/5').set({ ...lock, tableNumber: 201 }),
  );
  await assertFails(
    db('other')
      .doc('eateries/E1/table_locks/6')
      .set({ ...lock, tableNumber: 6 }),
  );
  await assertSucceeds(staff.doc('eateries/E1/table_locks/3').delete());
});

test('POS: staff stock deductions work on admin-created records', async () => {
  await seedBase();
  await seed(async (db) => {
    await db.doc('eateries/E1/inventory/i1').set({
      eateryId: 'E1',
      createdBy: 'admin',
      name: 'Rice',
      currentStock: 10,
      minStock: 2,
      unitCost: 10,
      sellingPrice: 20,
    });
    await db.doc('eateries/E1/menu/m1').set({
      eateryId: 'E1',
      createdBy: 'admin',
      name: 'Rice Bowl',
      price: 100,
      cost: 20,
      availableServings: 5,
      isAvailable: true,
      inventoryItemId: 'i1',
    });
  });

  const staff = db('staff');
  await assertSucceeds(
    staff.doc('eateries/E1/inventory/i1').update({
      currentStock: 9,
      updatedAt: new Date(),
    }),
  );
  await assertSucceeds(
    staff.doc('eateries/E1/menu/m1').update({
      availableServings: 9,
      isAvailable: true,
      updatedAt: new Date(),
    }),
  );
  await assertSucceeds(
    staff.doc('eateries/E1/stock_movements/sale-o1-i1').set({
      eateryId: 'E1',
      itemId: 'i1',
      type: 'saleConsumption',
    }),
  );
});

test('menu: staff stock updates cannot change availability or inventory link', async () => {
  await seedBase();
  await seed(async (db) => {
    await db.doc('eateries/E1/menu/m1').set({
      eateryId: 'E1',
      createdBy: 'admin',
      name: 'Rice Bowl',
      price: 100,
      availableServings: 5,
      isAvailable: true,
      inventoryItemId: 'i1',
    });
  });

  const staff = db('staff');
  const admin = db('admin');
  const menu = staff.doc('eateries/E1/menu/m1');

  await assertSucceeds(
    menu.update({ availableServings: 4, updatedAt: new Date() }),
  );
  await assertFails(menu.update({ isAvailable: false, updatedAt: new Date() }));
  await assertFails(
    menu.update({ inventoryItemId: 'i2', updatedAt: new Date() }),
  );
  await assertSucceeds(
    menu.update({
      availableServings: 0,
      isAvailable: false,
      updatedAt: new Date(),
    }),
  );
  await assertFails(
    menu.update({
      availableServings: 1,
      isAvailable: true,
      updatedAt: new Date(),
    }),
  );
  await assertSucceeds(
    admin.doc('eateries/E1/menu/m1').update({
      isAvailable: true,
      updatedAt: new Date(),
    }),
  );
});

test('staff profiles: fullDayHours is validated and scoped to admins', async () => {
  await seedBase();
  const admin = db('admin');
  const staff = db('staff');
  const profile = admin.doc('eateries/E1/staff_profiles/staff');

  await assertSucceeds(
    profile.set({
      eateryId: 'E1',
      uid: 'staff',
      dailyRate: 500,
      fullDayHours: 7.5,
    }),
  );
  await assertSucceeds(profile.update({ fullDayHours: 6 }));
  await assertFails(profile.update({ fullDayHours: 0 }));
  await assertFails(
    staff.doc('eateries/E1/staff_profiles/staff').update({ fullDayHours: 4 }),
  );
});

test('payroll: daily payouts require period metadata and admin writes', async () => {
  await seedBase();
  const admin = db('admin');
  const staff = db('staff');
  const payout = admin.doc('eateries/E1/payroll_payouts/p1');
  const base = {
    eateryId: 'E1',
    uid: 'staff',
    weekStart: '2026-12-01',
    periodStart: '2026-12-01',
    periodEnd: '2026-12-03',
    paidDates: ['2026-12-01', '2026-12-02', '2026-12-03'],
    daysPaid: 3,
    dailyRate: 500,
    amount: 1500,
    type: 'daily',
    paidByUid: 'admin',
    paidAt: new Date(),
  };

  await assertSucceeds(payout.set(base));
  await assertFails(
    staff.doc('eateries/E1/payroll_payouts/p2').set({
      ...base,
      paidByUid: 'staff',
    }),
  );
  const {
    periodStart,
    periodEnd,
    paidDates,
    daysPaid,
    dailyRate,
    ...withoutPeriod
  } = base;
  await assertFails(
    admin.doc('eateries/E1/payroll_payouts/p3').set(withoutPeriod),
  );
});

test('settings: staff writes are denied and sensitive reads stay restricted', async () => {
  await seedBase();
  await seed(async (firestore) => {
    await firestore.doc('eateries/E1/settings/pos').set({ eateryId: 'E1' });
    await firestore.doc('eateries/E1/settings/sms').set({ eateryId: 'E1' });
  });

  const admin = db('admin');
  const staff = db('staff');
  const pos = staff.doc('eateries/E1/settings/pos');

  await assertFails(pos.update({ receiptFooter: 'spoof' }));
  await assertFails(
    staff.doc('eateries/E1/settings/new').set({ eateryId: 'E1' }),
  );
  await assertFails(staff.doc('eateries/E1/settings/sms').get());
  await assertSucceeds(pos.get());
  await assertSucceeds(
    admin.doc('eateries/E1/settings/pos').update({ receiptFooter: 'ok' }),
  );
});

test('user preferences: quiet hours are allowed and currency symbol is rejected', async () => {
  await seedBase();
  const admin = db('admin');
  const staff = db('staff');
  const pref = admin.doc('user_preferences/admin');

  await assertSucceeds(
    pref.set({
      quietHoursEnabled: true,
      quietHoursStart: '22:00',
      quietHoursEnd: '07:00',
    }),
  );
  await assertSucceeds(pref.update({ quietHoursStart: '23:00' }));
  await assertFails(pref.update({ currencySymbol: '₱' }));
  await assertFails(staff.doc('user_preferences/admin').get());
});

test('notifications: spoofed creates are denied, read-state updates work', async () => {
  await seedBase();
  const staff = db('staff');
  const pending = db('pending');
  const admin = db('admin');

  await assertFails(
    pending.doc('notifications/E1_unapproved').set(notification('E1')),
  );
  await assertFails(
    staff.doc('notifications/E2_spoof').set(notification('E2')),
  );
  await assertFails(
    staff.doc('notifications/random_id').set(notification('E1')),
  );
  await assertSucceeds(
    staff.doc('notifications/E1_notice_1').set(notification('E1')),
  );

  const valid = staff.doc('notifications/E1_notice_1');
  await assertSucceeds(valid.update({ readBy: { staff: new Date() } }));
  await assertFails(valid.update({ title: 'Spoofed by staff' }));
  await assertSucceeds(admin.doc('notifications/E1_notice_1').delete());
});

test('notifications: targeted staff notices are readable by that staff member', async () => {
  await seedBase();
  await seed(async (firestore) => {
    await firestore.doc('users/staff2').set(user('E1', 'staff', true));
    await firestore.doc('notifications/E1_targeted_1').set(
      notification('E1', {
        type: 'attendance',
        audience: 'staff',
        allowedRoles: ['staff', 'admin', 'manager'],
        targetUids: ['staff'],
        dedupeKey: 'targeted_1',
      }),
    );
  });

  await assertSucceeds(db('staff').doc('notifications/E1_targeted_1').get());
  await assertFails(db('staff2').doc('notifications/E1_targeted_1').get());
  await assertSucceeds(db('admin').doc('notifications/E1_targeted_1').get());
});

test('eateries: join lookup works while non-metadata docs stay private', async () => {
  await seedBase();
  await seed(async (firestore) => {
    await firestore.doc('eateries/E2').update({ internalNote: 'private' });
  });

  const joiner = env.authenticatedContext('new-user').firestore();
  await assertSucceeds(joiner.doc('eateries/E1').get());
  await assertSucceeds(joiner.doc('eateries/NEW_ID').get());
  await assertFails(joiner.doc('eateries/E2').get());
  await assertFails(env.unauthenticatedContext().firestore().doc('eateries/E1').get());
  await assertSucceeds(db('other').doc('eateries/E2').get());
});

test('eateries: admins may update only their eatery name and address', async () => {
  await seedBase();
  const admin = db('admin');
  const staff = db('staff');
  const otherAdmin = db('other');
  const eatery = 'eateries/E1';

  await assertSucceeds(
    admin.doc(eatery).update({ name: 'Updated Eatery', updatedAt: new Date() }),
  );
  await assertSucceeds(
    admin.doc(eatery).update({
      address: '123 Main St, Davao City',
      updatedAt: new Date(),
    }),
  );
  await assertSucceeds(
    admin.doc(eatery).update({
      name: 'Updated Again',
      address: '',
      updatedAt: new Date(),
    }),
  );
  await assertFails(
    staff.doc(eatery).update({ name: 'Staff Edit', updatedAt: new Date() }),
  );
  await assertFails(
    staff.doc(eatery).update({ address: 'Staff Address', updatedAt: new Date() }),
  );
  await assertFails(
    otherAdmin.doc(eatery).update({ name: 'Cross Eatery', updatedAt: new Date() }),
  );
  await assertFails(
    admin.doc(eatery).update({
      name: 'Changed Owner',
      ownerUid: 'other',
      updatedAt: new Date(),
    }),
  );
  await assertFails(
    admin.doc(eatery).update({ name: '', updatedAt: new Date() }),
  );
  await assertFails(
    admin.doc(eatery).update({
      name: 'x'.repeat(101),
      updatedAt: new Date(),
    }),
  );
  await assertFails(
    admin.doc(eatery).update({
      address: 'x'.repeat(201),
      updatedAt: new Date(),
    }),
  );
});

test('eateries: custom claims admin and legacy eatery docs can update name/address', async () => {
  await seed(async (firestore) => {
    await firestore.doc('eateries/E1').set({
      name: 'Legacy Eatery',
      ownerUid: 'legacy-owner',
      createdAt: new Date(),
      updatedAt: new Date(),
    });
  });

  const claimsAdmin = env
    .authenticatedContext('claims-admin', { role: 'admin', eateryId: 'E1' })
    .firestore();

  await assertSucceeds(
    claimsAdmin.doc('eateries/E1').update({
      name: 'Claims Updated',
      address: '456 Legacy Rd',
      updatedAt: new Date(),
    }),
  );
  await assertFails(
    claimsAdmin.doc('eateries/E1').update({
      ownerUid: 'attacker',
      updatedAt: new Date(),
    }),
  );
});

test('users: legitimate approval works and stays eatery-scoped', async () => {
  await seedBase();
  const admin = db('admin');

  await assertFails(
    db('pending').doc('users/pending').update({ approved: true }),
  );
  await assertSucceeds(
    admin.doc('users/pending').update({ approved: true, updatedAt: new Date() }),
  );
  await assertFails(
    admin.doc('users/other_staff').update({ approved: true }),
  );
  await assertFails(
    admin.doc('users/pending').update({ approved: false }),
  );
});

test('users: admin can remove and restore same-eatery staff', async () => {
  await seedBase();
  const admin = db('admin');
  const staff = db('staff');

  await assertFails(
    db('other').doc('users/staff').update({
      approved: false,
      removalMessage: 'Removed',
    }),
  );
  await assertSucceeds(
    admin.doc('users/staff').update({
      approved: false,
      removalMessage: 'Removed',
      removedAt: new Date(),
      removedByUid: 'admin',
      removedByName: 'Admin',
      removedFromEateryId: 'E1',
      removedFromEateryName: 'Main',
      updatedAt: new Date(),
    }),
  );
  await assertSucceeds(
    staff.doc('users/staff').update({
      removalMessage: '',
      updatedAt: new Date(),
    }),
  );
  await assertSucceeds(
    admin.doc('users/staff').update({
      approved: true,
      removalMessage: '',
      removedAt: null,
      removedByUid: null,
      removedByName: null,
      removedFromEateryId: null,
      removedFromEateryName: null,
      updatedAt: new Date(),
    }),
  );
  await assertSucceeds(
    admin.doc('users/staff').update({
      eateryId: '',
      eateryName: '',
      approved: false,
      removalMessage: 'Legacy removal',
      removedAt: new Date(),
      removedByUid: 'admin',
      removedByName: 'Admin',
      removedFromEateryId: 'E1',
      removedFromEateryName: 'Main',
      updatedAt: new Date(),
    }),
  );
  await assertFails(
    db('other').doc('users/other_staff').update({
      eateryId: 'E1',
      approved: false,
      removalMessage: 'Stolen',
    }),
  );
});

test('staff meals: completion may write inventory deduction metadata', async () => {
  await seedBase();
  const admin = db('admin');
  const staff = db('staff');
  const ref = 'eateries/E1/staff_meals/m1';
  const meal = {
    eateryId: 'E1',
    staffId: 'staff',
    staffName: 'Seed Staff',
    items: [
      {
        menuItemId: 'menu-1',
        menuId: 'menu-1',
        name: 'Adobo',
        quantity: 1,
        price: 45,
      },
    ],
    status: 'pending',
  };

  await assertSucceeds(staff.doc(ref).set(meal));
  await assertFails(staff.doc(ref).update({ status: 'completed' }));
  await assertSucceeds(
    admin.doc(ref).update({
      status: 'completed',
      completedAt: new Date(),
      inventoryDeducted: true,
      inventoryDeductions: [{ inventoryItemId: 'inv-1', quantityBase: 1 }],
      inventoryPerServing: {
        'menu-1': {'inv-1': 1},
      },
      updatedAt: new Date(),
    }),
  );
  await assertFails(admin.doc(ref).update({ inventoryDeducted: false }));
});
