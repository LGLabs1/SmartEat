const { admin, db } = require('../config/firebase');

// Avoid a Firestore read on every authenticated request. Tenant membership
// changes rarely, so a short cache is safe and keeps Sage working during
// brief database hiccups (including quota bursts).
const TENANT_CACHE_TTL_MS = 5 * 60 * 1000;
const TENANT_CACHE_MAX_ENTRIES = 1000;
const tenantCache = new Map();

function getCachedTenant(uid) {
  const entry = tenantCache.get(uid);
  if (!entry) return null;
  if (Date.now() >= entry.expiresAt) {
    tenantCache.delete(uid);
    return null;
  }
  return entry.user;
}

function setCachedTenant(uid, user) {
  if (tenantCache.size >= TENANT_CACHE_MAX_ENTRIES) {
    const oldest = tenantCache.keys().next().value;
    if (oldest !== undefined) tenantCache.delete(oldest);
  }
  tenantCache.set(uid, { user, expiresAt: Date.now() + TENANT_CACHE_TTL_MS });
}

function tenantLookupError(cause) {
  const error = new Error('Tenant lookup failed');
  error.code = 'tenant_lookup_failed';
  error.cause = cause;
  return error;
}

/**
 * Resolve the tenant from verified token claims, falling back to the
 * server-side user document. Client-supplied tenant headers are never trusted.
 */
async function resolveTrustedUser(decoded) {
  if (!decoded || !decoded.uid) return null;

  const cached = getCachedTenant(decoded.uid);
  if (cached) return cached;

  const claimEateryId = String(
    decoded.eateryId || decoded.eatery_id || ''
  ).trim();
  const claimRole = String(decoded.role || '').trim();
  let eateryId = claimEateryId;
  let role = claimRole || 'staff';

  // Only hit Firestore when the token cannot fully describe the tenant. Once
  // claims are backfilled (or cached), authenticated requests are DB-free.
  if (!eateryId || !claimRole) {
    try {
      const snapshot = await db.collection('users').doc(decoded.uid).get();
      if (snapshot.exists) {
        const data = snapshot.data() || {};
        eateryId = eateryId || String(data.eateryId || '').trim();
        role = String(data.role || role).trim() || 'staff';
      }
    } catch (error) {
      if (!eateryId) {
        console.error('Tenant lookup error:', error.message);
        throw tenantLookupError(error);
      }
      // A claim already gave us the tenant; continue without the role refresh.
      console.warn('Tenant role lookup failed, using token role:', error.message);
    }
  }

  if (!eateryId) return null;

  const user = {
    uid: decoded.uid,
    email: decoded.email,
    eateryId,
    role,
  };
  setCachedTenant(decoded.uid, user);
  return user;
}

/**
 * Verify Firebase ID token from Authorization header
 */
async function verifyToken(req, res, next) {
  try {
    const authHeader = req.headers.authorization || '';
    const token = authHeader.startsWith('Bearer ') ? authHeader.slice(7) : authHeader;

    if (!token) {
      return res.status(401).json({
        error: 'No token provided',
        code: 'no_token',
      });
    }

    const decoded = await admin.auth().verifyIdToken(token);
    const user = await resolveTrustedUser(decoded);

    if (!user) {
      return res.status(403).json({
        error: 'No trusted eatery tenant for this account',
        code: 'tenant_required',
      });
    }

    req.user = user;
    req.tenantId = user.eateryId;
    next();
  } catch (error) {
    if (error.code === 'tenant_lookup_failed') {
      return res.status(503).json({
        error: 'Account lookup is temporarily unavailable',
        code: 'tenant_lookup_failed',
      });
    }
    console.error('Auth error:', error.message);
    return res.status(401).json({
      error: 'Invalid token',
      code: 'invalid_token',
    });
  }
}

/**
 * Optional Auth: Parses a valid token if present, but never derives a tenant
 * from client input and never blocks when the token is missing/invalid.
 */
async function optionalAuth(req, res, next) {
  try {
    const authHeader = req.headers.authorization || '';
    const token = authHeader.startsWith('Bearer ') ? authHeader.slice(7) : authHeader;

    if (token && token !== 'null') {
      const decoded = await admin.auth().verifyIdToken(token);
      const user = await resolveTrustedUser(decoded);
      if (user) {
        req.user = user;
        req.tenantId = user.eateryId;
      } else {
        delete req.user;
        delete req.tenantId;
      }
    }
  } catch (error) {
    console.error('Optional Auth error (ignored):', error.message);
  }
  next();
}

/**
 * Tenant value set by verifyToken/optionalAuth after server-side resolution.
 */
function getRequestEateryId(req) {
  return String(req.tenantId || req.user?.eateryId || '').trim() || null;
}

function requireTenant(req, res) {
  const eateryId = getRequestEateryId(req);
  if (!eateryId) {
    res.status(403).json({
      error: 'Tenant context required',
      code: 'tenant_required',
    });
    return null;
  }
  return eateryId;
}

/**
 * Check user role
 */
function checkRole(allowedRoles) {
  return (req, res, next) => {
    if (!req.user) {
      return res.status(401).json({ error: 'Not authenticated' });
    }
    if (!allowedRoles.includes(req.user.role)) {
      return res.status(403).json({ error: 'Insufficient permissions' });
    }
    next();
  };
}

module.exports = {
  verifyToken,
  checkRole,
  optionalAuth,
  getRequestEateryId,
  requireTenant,
};
