const test = require('node:test');
const assert = require('node:assert/strict');

const {
  autoVoidAt,
  isAutoVoidDue,
  normalizeAutoVoidSettings,
  runVoidOrdersCreatedBefore,
  runAutoVoidExpiredOrders,
} = require('../order_auto_void');

function createMemoryFirestore(initialDocuments) {
  const documents = new Map(Object.entries(initialDocuments));

  class DocumentRef {
    constructor(path) {
      this.path = path;
      this.id = path.split('/').at(-1);
    }

    collection(name) {
      return new CollectionRef(`${this.path}/${name}`);
    }

    async get() {
      return snapshot(this);
    }
  }

  class CollectionRef {
    constructor(path) {
      this.path = path;
      this.statuses = null;
    }

    doc(id) {
      return new DocumentRef(`${this.path}/${id}`);
    }

    where(_field, _operator, statuses) {
      this.statuses = statuses;
      return this;
    }

    async get() {
      const prefix = `${this.path}/`;
      const docs = [...documents.keys()]
        .filter((path) => {
          if (!path.startsWith(prefix)) return false;
          const child = path.slice(prefix.length);
          return !child.includes('/');
        })
        .map((path) => snapshot(new DocumentRef(path)));
      return {
        docs: this.statuses
          ? docs.filter((entry) => this.statuses.includes(entry.data()?.status))
          : docs,
      };
    }
  }

  function snapshot(ref) {
    const data = documents.get(ref.path);
    return {
      id: ref.id,
      ref,
      exists: data !== undefined,
      data: () => data,
    };
  }

  return {
    collection: (name) => new CollectionRef(name),
    async runTransaction(callback) {
      return callback({
        get: (ref) => ref.get(),
        set(ref, value, options) {
          documents.set(
            ref.path,
            options?.merge
              ? { ...(documents.get(ref.path) || {}), ...value }
              : value
          );
        },
        update(ref, value) {
          documents.set(ref.path, { ...documents.get(ref.path), ...value });
        },
      });
    },
    data(path) {
      return documents.get(path);
    },
  };
}

test('auto-void settings default and clamp to supported ranges', () => {
  assert.deepEqual(normalizeAutoVoidSettings(), {
    orderAutoVoidAfterHours: 24,
    orderAutoVoidWarningMinutes: 60,
  });
  assert.deepEqual(
    normalizeAutoVoidSettings({
      orderAutoVoidAfterHours: 0,
      orderAutoVoidWarningMinutes: 20000,
    }),
    {
      orderAutoVoidAfterHours: 1,
      orderAutoVoidWarningMinutes: 60,
    }
  );
});

test('order deadline is based on its creation time and configured age', () => {
  const createdAt = new Date('2026-12-27T00:00:00.000Z');
  const deadline = autoVoidAt(createdAt, 12);

  assert.equal(deadline.toISOString(), '2026-12-27T12:00:00.000Z');
  assert.equal(
    isAutoVoidDue(createdAt, new Date('2026-12-27T11:59:59.999Z'), 12),
    false
  );
  assert.equal(
    isAutoVoidDue(createdAt, new Date('2026-12-27T12:00:00.000Z'), 12),
    true
  );
  assert.equal(autoVoidAt(null, 12), null);
});

test('scheduled task voids expired active orders with the saved age setting', async () => {
  const now = new Date('2026-12-27T12:00:00.000Z');
  const firestore = createMemoryFirestore({
    'eateries/eatery-1': {},
    'eateries/eatery-1/settings/pos': {
      orderAutoVoidAfterHours: 12,
      orderAutoVoidWarningMinutes: 30,
    },
    'eateries/eatery-1/orders/order-1': {
      status: 'preparing',
      createdAt: new Date('2026-12-27T00:00:00.000Z'),
      inventoryDeducted: false,
      inventoryDeductions: [],
      inventoryPerServing: {},
      items: [],
    },
  });
  const fieldValue = {
    serverTimestamp: () => now,
    arrayUnion: (...values) => values,
  };

  const result = await runAutoVoidExpiredOrders({
    firestore,
    FieldValue: fieldValue,
    now,
  });

  assert.deepEqual(result, { scanned: 1, voided: 1, failures: 0 });
  assert.equal(firestore.data('eateries/eatery-1/orders/order-1').status, 'voided');
});

test('auto-void restores deducted stock and frees its table lock', async () => {
  const now = new Date('2026-12-27T12:00:00.000Z');
  const firestore = createMemoryFirestore({
    'eateries/eatery-1': {},
    'eateries/eatery-1/settings/pos': { orderAutoVoidAfterHours: 12 },
    'eateries/eatery-1/orders/order-2': {
      status: 'preparing',
      createdAt: new Date('2026-12-27T00:00:00.000Z'),
      tableNumber: 4,
      inventoryDeducted: true,
      inventoryDeductions: [
        {
          inventoryItemId: 'flour',
          quantityBase: 2,
          menuItemId: 'bread',
          source: 'recipe',
        },
      ],
      inventoryPerServing: { bread: { flour: 2 } },
      items: [{ menuItemId: 'bread', quantity: 1 }],
    },
    'eateries/eatery-1/inventory/flour': { currentStock: 3 },
    'eateries/eatery-1/menu/bread': { availableServings: 1, isAvailable: true },
    'eateries/eatery-1/table_locks/4': {
      status: 'occupied',
      activeOrderId: 'order-2',
      activeOrderIds: ['order-2'],
    },
  });
  const fieldValue = {
    serverTimestamp: () => now,
    arrayUnion: (...values) => values,
  };

  await runAutoVoidExpiredOrders({
    firestore,
    FieldValue: fieldValue,
    now,
  });

  assert.equal(
    firestore.data('eateries/eatery-1/inventory/flour').currentStock,
    5
  );
  assert.equal(
    firestore.data('eateries/eatery-1/menu/bread').availableServings,
    2
  );
  assert.equal(
    firestore.data('eateries/eatery-1/table_locks/4').status,
    'awaiting_clear'
  );
});

test('cleanup voids only pre-cutoff active orders across all eateries', async () => {
  const now = new Date('2026-12-27T01:00:00.000Z');
  const cutoff = new Date('2026-12-26T16:00:00.000Z');
  const firestore = createMemoryFirestore({
    'eateries/eatery-1': {},
    'eateries/eatery-1/orders/old-1': {
      status: 'preparing',
      createdAt: new Date('2026-12-25T23:00:00.000Z'),
      inventoryDeducted: false,
      inventoryDeductions: [],
      inventoryPerServing: {},
      items: [],
    },
    'eateries/eatery-1/orders/cutoff-order': {
      status: 'pending',
      createdAt: cutoff,
      inventoryDeducted: false,
      inventoryDeductions: [],
      inventoryPerServing: {},
      items: [],
    },
    'eateries/eatery-2': {},
    'eateries/eatery-2/orders/old-2': {
      status: 'cooking',
      createdAt: new Date('2026-12-25T12:00:00.000Z'),
      inventoryDeducted: false,
      inventoryDeductions: [],
      inventoryPerServing: {},
      items: [],
    },
  });
  const fieldValue = {
    serverTimestamp: () => now,
    arrayUnion: (...values) => values,
  };

  const result = await runVoidOrdersCreatedBefore({
    firestore,
    FieldValue: fieldValue,
    createdBefore: cutoff,
    now,
  });

  assert.deepEqual(result, { scanned: 3, voided: 2, failures: 0 });
  assert.equal(firestore.data('eateries/eatery-1/orders/old-1').status, 'voided');
  assert.equal(
    firestore.data('eateries/eatery-1/orders/cutoff-order').status,
    'pending'
  );
  assert.equal(firestore.data('eateries/eatery-2/orders/old-2').status, 'voided');
});
