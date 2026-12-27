const ACTIVE_ORDER_STATUSES = ['preparing', 'pending', 'cooking'];
const DEFAULT_AUTO_VOID_HOURS = 24;
const DEFAULT_WARNING_MINUTES = 60;
const MAX_AUTO_VOID_HOURS = 168;
const MAX_WARNING_MINUTES = 10080;

function boundedInteger(value, fallback, maximum) {
  if (value == null || String(value).trim() === '') return fallback;
  const parsed = Number(value);
  if (!Number.isFinite(parsed)) return fallback;
  return Math.max(1, Math.min(maximum, Math.trunc(parsed)));
}

function normalizeAutoVoidSettings(settings = {}) {
  const orderAutoVoidAfterHours = boundedInteger(
    settings.orderAutoVoidAfterHours,
    DEFAULT_AUTO_VOID_HOURS,
    MAX_AUTO_VOID_HOURS
  );
  return {
    orderAutoVoidAfterHours,
    orderAutoVoidWarningMinutes: Math.min(
      boundedInteger(
        settings.orderAutoVoidWarningMinutes,
        DEFAULT_WARNING_MINUTES,
        MAX_WARNING_MINUTES
      ),
      orderAutoVoidAfterHours * 60
    ),
  };
}

function toDate(value) {
  if (value && typeof value.toDate === 'function') return value.toDate();
  if (value instanceof Date) return value;
  if (typeof value === 'string' || typeof value === 'number') {
    const parsed = new Date(value);
    return Number.isNaN(parsed.getTime()) ? null : parsed;
  }
  return null;
}

function autoVoidAt(createdAt, hours) {
  const created = toDate(createdAt);
  if (!created) return null;
  return new Date(
    created.getTime() +
      boundedInteger(hours, DEFAULT_AUTO_VOID_HOURS, MAX_AUTO_VOID_HOURS) *
        60 *
        60 *
        1000
  );
}

function isAutoVoidDue(createdAt, now, hours) {
  const deadline = autoVoidAt(createdAt, hours);
  const current = toDate(now);
  return deadline != null && current != null && deadline <= current;
}

function asNumber(value) {
  const number = Number(value);
  return Number.isFinite(number) ? number : 0;
}

function normalizeTableNumber(value) {
  const number = Number(value);
  return Number.isInteger(number) && number > 0 ? number : null;
}

function mapEntries(value) {
  return value && typeof value === 'object' && !Array.isArray(value)
    ? Object.entries(value)
    : [];
}

async function voidExpiredOrder({
  firestore,
  FieldValue,
  orderRef,
  eateryRef,
  orderId,
  now,
  autoVoidAfterHours,
  createdBefore,
  voidReason,
}) {
  return firestore.runTransaction(async (transaction) => {
    const orderSnapshot = await transaction.get(orderRef);
    if (!orderSnapshot.exists) return false;

    const order = orderSnapshot.data() || {};
    const status = String(order.status || '').trim().toLowerCase();
    if (!ACTIVE_ORDER_STATUSES.includes(status)) return false;
    const createdAt = toDate(order.createdAt);
    if (
      createdBefore
        ? createdAt == null || createdAt >= createdBefore
        : !isAutoVoidDue(createdAt, now, autoVoidAfterHours)
    ) {
      return false;
    }

    const tableNumber = normalizeTableNumber(order.tableNumber);
    const tableLockRef = tableNumber == null
      ? null
      : eateryRef.collection('table_locks').doc(String(tableNumber));
    const tableLockSnapshot = tableLockRef
      ? await transaction.get(tableLockRef)
      : null;

    const snapshot = Array.isArray(order.inventoryDeductions)
      ? order.inventoryDeductions.filter(
          (line) =>
            line &&
            typeof line === 'object' &&
            String(line.inventoryItemId || '').trim()
        )
      : [];
    const shouldRestore = snapshot.length > 0 || order.inventoryDeducted !== false;
    const restoreByInventoryId = new Map();
    const perServingByMenuId = mapEntries(order.inventoryPerServing);
    const directLines = snapshot.filter((line) => line.source === 'direct');
    const affectedMenuIds = new Set(
      perServingByMenuId.map(([menuItemId]) => String(menuItemId))
    );

    for (const line of snapshot) {
      const inventoryItemId = String(line.inventoryItemId || '').trim();
      const quantity = asNumber(line.quantityBase);
      if (quantity > 0) {
        restoreByInventoryId.set(
          inventoryItemId,
          (restoreByInventoryId.get(inventoryItemId) || 0) + quantity
        );
      }
      if (line.source === 'direct' && String(line.menuItemId || '').trim()) {
        affectedMenuIds.add(String(line.menuItemId).trim());
      }
    }

    const rawItems = Array.isArray(order.items) ? order.items : [];
    const legacyQuantityByMenuId = new Map();
    if (shouldRestore && snapshot.length === 0) {
      for (const item of rawItems) {
        const menuItemId = String(item?.menuItemId || '').trim();
        const quantity = Math.trunc(asNumber(item?.quantity));
        if (menuItemId && quantity > 0) {
          legacyQuantityByMenuId.set(
            menuItemId,
            (legacyQuantityByMenuId.get(menuItemId) || 0) + quantity
          );
          affectedMenuIds.add(menuItemId);
        }
      }
    }

    const menuRefs = new Map(
      [...affectedMenuIds].map((id) => [
        id,
        eateryRef.collection('menu').doc(id),
      ])
    );
    const menuSnapshots = new Map(
      await Promise.all(
        [...menuRefs].map(async ([id, ref]) => [
          id,
          await transaction.get(ref),
        ])
      )
    );

    const legacyMenuInventoryById = new Map();
    if (shouldRestore && snapshot.length === 0) {
      for (const [menuItemId, menuSnapshot] of menuSnapshots) {
        if (!menuSnapshot.exists) continue;
        const inventoryItemId = String(
          menuSnapshot.data()?.inventoryItemId || ''
        ).trim();
        if (!inventoryItemId) continue;
        legacyMenuInventoryById.set(menuItemId, inventoryItemId);
        restoreByInventoryId.set(
          inventoryItemId,
          (restoreByInventoryId.get(inventoryItemId) || 0) +
            (legacyQuantityByMenuId.get(menuItemId) || 0)
        );
      }
    }

    const inventoryRefs = new Map(
      [...restoreByInventoryId.keys()].map((id) => [
        id,
        eateryRef.collection('inventory').doc(id),
      ])
    );
    const inventorySnapshots = new Map(
      await Promise.all(
        [...inventoryRefs].map(async ([id, ref]) => [
          id,
          await transaction.get(ref),
        ])
      )
    );
    const nextStockById = new Map();
    for (const [id, inventorySnapshot] of inventorySnapshots) {
      if (!inventorySnapshot.exists) continue;
      const nextStock =
        asNumber(inventorySnapshot.data()?.currentStock) +
        (restoreByInventoryId.get(id) || 0);
      nextStockById.set(id, nextStock);
      transaction.update(inventoryRefs.get(id), {
        currentStock: nextStock,
        updatedAt: FieldValue.serverTimestamp(),
      });
    }

    if (snapshot.length > 0) {
      for (const [menuItemId, requirements] of perServingByMenuId) {
        const menuRef = menuRefs.get(String(menuItemId));
        if (!menuRef || !menuSnapshots.get(String(menuItemId))?.exists) continue;
        let limitingServings = null;
        for (const [inventoryItemId, rawQuantity] of mapEntries(requirements)) {
          const quantity = asNumber(rawQuantity);
          if (quantity <= 0) continue;
          const servings = (nextStockById.get(String(inventoryItemId)) || 0) /
            quantity;
          limitingServings =
            limitingServings == null
              ? servings
              : Math.min(limitingServings, servings);
        }
        if (limitingServings != null) {
          transaction.update(menuRef, {
            availableServings: Math.max(0, Math.floor(limitingServings)),
            updatedAt: FieldValue.serverTimestamp(),
          });
        }
      }

      for (const menuItemId of new Set(
        directLines.map((line) => String(line.menuItemId || '').trim()).filter(Boolean)
      )) {
        const line = directLines.find(
          (entry) => String(entry.menuItemId || '').trim() === menuItemId
        );
        const inventoryItemId = String(line.inventoryItemId || '').trim();
        const menuSnapshot = menuSnapshots.get(menuItemId);
        const menuRef = menuRefs.get(menuItemId);
        if (!inventoryItemId || !menuSnapshot?.exists || !menuRef) continue;
        const nextStock = nextStockById.get(inventoryItemId) || 0;
        const manuallyAvailable = menuSnapshot.data()?.isAvailable !== false;
        transaction.update(menuRef, {
          availableServings: nextStock,
          isAvailable: manuallyAvailable && nextStock > 0,
          updatedAt: FieldValue.serverTimestamp(),
        });
      }
    } else if (shouldRestore) {
      for (const [menuItemId, inventoryItemId] of legacyMenuInventoryById) {
        const menuRef = menuRefs.get(menuItemId);
        const menuSnapshot = menuSnapshots.get(menuItemId);
        if (!menuRef || !menuSnapshot?.exists) continue;
        const nextStock = nextStockById.get(inventoryItemId) || 0;
        const manuallyAvailable = menuSnapshot.data()?.isAvailable !== false;
        transaction.update(menuRef, {
          availableServings: nextStock,
          isAvailable: manuallyAvailable && nextStock > 0,
          updatedAt: FieldValue.serverTimestamp(),
        });
      }
    }

    const nowTimestamp = FieldValue.serverTimestamp();
    transaction.set(
      orderRef,
      {
        status: 'voided',
        voidReason:
          voidReason || `Automatically voided after ${autoVoidAfterHours} hours.`,
        voidedAt: nowTimestamp,
        voidedBy: 'system:auto-void',
        inventoryDeducted: false,
        inventoryDeductions: [],
        inventoryPerServing: {},
        updatedAt: nowTimestamp,
      },
      { merge: true }
    );

    if (tableLockRef && tableLockSnapshot?.exists) {
      const lock = tableLockSnapshot.data() || {};
      const activeOrderIds = new Set(
        (Array.isArray(lock.activeOrderIds) ? lock.activeOrderIds : [])
          .map((id) => String(id || '').trim())
          .filter(Boolean)
      );
      const activeOrderId = String(lock.activeOrderId || '').trim();
      if (activeOrderId) activeOrderIds.add(activeOrderId);
      activeOrderIds.delete(orderId);
      const nextActiveOrderIds = [...activeOrderIds];
      const nextActiveOrderId = nextActiveOrderIds.length
        ? nextActiveOrderIds[nextActiveOrderIds.length - 1]
        : '';
      transaction.set(
        tableLockRef,
        {
          eateryId: eateryRef.id,
          tableNumber,
          status: nextActiveOrderId ? 'occupied' : 'awaiting_clear',
          activeOrderId: nextActiveOrderId,
          activeOrderIds: nextActiveOrderIds,
          currentOrderId: orderId,
          orderIds: FieldValue.arrayUnion(orderId),
          lastOrderStatus: 'voided',
          updatedBy: 'system:auto-void',
          updatedAt: nowTimestamp,
        },
        { merge: true }
      );
    }

    return true;
  });
}

async function runVoidOrdersCreatedBefore({
  firestore,
  FieldValue,
  createdBefore,
  now = new Date(),
  reason = 'Pre-existing incomplete order cleanup.',
}) {
  const cutoff = toDate(createdBefore);
  if (!cutoff) {
    throw new TypeError('createdBefore must be a valid date.');
  }

  const eateries = await firestore.collection('eateries').get();
  let scanned = 0;
  let voided = 0;
  let failures = 0;

  for (const eaterySnapshot of eateries.docs) {
    const eateryRef = eaterySnapshot.ref;
    const orders = await eateryRef
      .collection('orders')
      .where('status', 'in', ACTIVE_ORDER_STATUSES)
      .get();

    for (const orderSnapshot of orders.docs) {
      scanned++;
      const createdAt = toDate(orderSnapshot.data()?.createdAt);
      if (!createdAt || createdAt >= cutoff) continue;
      try {
        if (
          await voidExpiredOrder({
            firestore,
            FieldValue,
            orderRef: orderSnapshot.ref,
            eateryRef,
            orderId: orderSnapshot.id,
            now,
            createdBefore: cutoff,
            voidReason: reason,
          })
        ) {
          voided++;
        }
      } catch (error) {
        failures++;
        console.error(
          `[order-cleanup] Failed to void ${eaterySnapshot.id}/${orderSnapshot.id}:`,
          error
        );
      }
    }
  }

  return { scanned, voided, failures };
}

async function runAutoVoidExpiredOrders({
  firestore,
  FieldValue,
  now = new Date(),
}) {
  const eateries = await firestore.collection('eateries').get();
  let scanned = 0;
  let voided = 0;
  let failures = 0;

  for (const eaterySnapshot of eateries.docs) {
    const eateryRef = eaterySnapshot.ref;
    const settingsSnapshot = await eateryRef
      .collection('settings')
      .doc('pos')
      .get();
    const { orderAutoVoidAfterHours } = normalizeAutoVoidSettings(
      settingsSnapshot.data() || {}
    );
    const orders = await eateryRef
      .collection('orders')
      .where('status', 'in', ACTIVE_ORDER_STATUSES)
      .get();

    for (const orderSnapshot of orders.docs) {
      scanned++;
      if (
        !isAutoVoidDue(
          orderSnapshot.data()?.createdAt,
          now,
          orderAutoVoidAfterHours
        )
      ) {
        continue;
      }
      try {
        if (
          await voidExpiredOrder({
            firestore,
            FieldValue,
            orderRef: orderSnapshot.ref,
            eateryRef,
            orderId: orderSnapshot.id,
            now,
            autoVoidAfterHours: orderAutoVoidAfterHours,
          })
        ) {
          voided++;
        }
      } catch (error) {
        failures++;
        console.error(
          `[auto-void] Failed to void ${eaterySnapshot.id}/${orderSnapshot.id}:`,
          error
        );
      }
    }
  }

  return { scanned, voided, failures };
}

module.exports = {
  autoVoidAt,
  isAutoVoidDue,
  normalizeAutoVoidSettings,
  runVoidOrdersCreatedBefore,
  runAutoVoidExpiredOrders,
};
