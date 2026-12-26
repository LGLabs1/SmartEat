const axios = require('axios');
const { db } = require('../config/firebase');

// Google AI Studio (Gemini) configuration. The API key lives only in the
// backend environment (GEMINI_API_KEY) - never in client code or git.
const GEMINI_API_KEY = (process.env.GEMINI_API_KEY || '').trim();
// Gemini 3.5 Flash-Lite is optimized for low-latency, high-throughput chat.
const GEMINI_MODEL = process.env.GEMINI_MODEL || 'gemini-3.5-flash-lite';
const GEMINI_BASE_URL =
  process.env.GEMINI_BASE_URL || 'https://generativelanguage.googleapis.com/v1beta';

// Live demo mode: disable Sage without changing other backend features.
const SAGE_DISABLED =
  String(process.env.SAGE_DISABLED || process.env.SAGE_DEMO_DISABLED || 'false').toLowerCase() === 'true';
const SAGE_DISABLED_MESSAGE =
  process.env.SAGE_DISABLED_MESSAGE ||
  'Sage is disabled in this demo. Analytics, inventory, finance, and other SmartEat features remain available.';

function sageDisabledResponse(streaming = false) {
  if (streaming) {
    return { type: 'demo_disabled', error: 'sage_disabled', message: SAGE_DISABLED_MESSAGE };
  }
  return { success: false, error: 'sage_disabled', message: SAGE_DISABLED_MESSAGE, demoDisabled: true };
}

// Keep the default response concise and bound long waits; both values remain
// configurable for deployments with different latency requirements.
const MAX_OUTPUT_TOKENS = parseInt(process.env.GEMINI_MAX_OUTPUT_TOKENS, 10) || 768;
const MIN_GEMINI_TIMEOUT_MS = 30000;
const DEFAULT_GEMINI_TIMEOUT_MS = 60000;
const MAX_GEMINI_TIMEOUT_MS = 60000;
const GEMINI_TIMEOUT = Math.min(
  Math.max(
    parseInt(process.env.GEMINI_TIMEOUT_MS, 10) || DEFAULT_GEMINI_TIMEOUT_MS,
    MIN_GEMINI_TIMEOUT_MS,
  ),
  MAX_GEMINI_TIMEOUT_MS,
);

// App-defined daily budget for the Sage health bar (Gemini API does not expose
// remaining quota). Set to 0 to disable a limit and show usage-only health.
const SAGE_DAILY_TOKEN_BUDGET = Math.max(
  0,
  parseInt(process.env.SAGE_DAILY_TOKEN_BUDGET, 10) || 250000,
);
const SAGE_DAILY_REQUEST_BUDGET = Math.max(
  0,
  parseInt(process.env.SAGE_DAILY_REQUEST_BUDGET, 10) || 250,
);

const usageState = {
  date: '',
  promptTokens: 0,
  completionTokens: 0,
  totalTokens: 0,
  requests: 0,
  errors: 0,
  lastError: null,
  lastSuccessAt: null,
};

const utcDateKey = () => new Date().toISOString().slice(0, 10);

const ensureUsageDate = () => {
  const today = utcDateKey();
  if (usageState.date !== today) {
    usageState.date = today;
    usageState.promptTokens = 0;
    usageState.completionTokens = 0;
    usageState.totalTokens = 0;
    usageState.requests = 0;
    usageState.errors = 0;
    usageState.lastError = null;
  }
};

const recordUsage = (usageMetadata) => {
  ensureUsageDate();
  usageState.requests += 1;
  const prompt = Number(usageMetadata?.promptTokenCount || 0);
  const completion = Number(usageMetadata?.candidatesTokenCount || 0);
  const total = Number(usageMetadata?.totalTokenCount || prompt + completion || 0);
  usageState.promptTokens += prompt;
  usageState.completionTokens += completion;
  usageState.totalTokens += total;
  usageState.lastSuccessAt = new Date().toISOString();
  usageState.lastError = null;
};

const recordUsageError = (code) => {
  ensureUsageDate();
  usageState.errors += 1;
  usageState.lastError = code || 'error';
};

const buildHealthSnapshot = (overrides = {}) => {
  ensureUsageDate();
  const tokenBudget = SAGE_DAILY_TOKEN_BUDGET;
  const requestBudget = SAGE_DAILY_REQUEST_BUDGET;
  const remainingTokens = tokenBudget > 0 ? Math.max(0, tokenBudget - usageState.totalTokens) : null;
  const remainingRequests = requestBudget > 0 ? Math.max(0, requestBudget - usageState.requests) : null;
  const tokenUsagePercent = tokenBudget > 0 ? Math.min(100, (usageState.totalTokens / tokenBudget) * 100) : null;
  const requestUsagePercent = requestBudget > 0 ? Math.min(100, (usageState.requests / requestBudget) * 100) : null;
  const budgetPercentUsed = Math.max(tokenUsagePercent || 0, requestUsagePercent || 0);
  const online = overrides.online !== false && !SAGE_DISABLED && !!GEMINI_API_KEY;
  let status = 'good';
  if (!online) status = 'offline';
  else if (budgetPercentUsed >= 90) status = 'critical';
  else if (budgetPercentUsed >= 70 || usageState.errors > 0) status = 'warn';

  return {
    status,
    provider: 'gemini',
    model: GEMINI_MODEL,
    demoDisabled: SAGE_DISABLED,
    budget: {
      window: 'daily',
      date: usageState.date,
      tokenLimit: tokenBudget > 0 ? tokenBudget : null,
      requestLimit: requestBudget > 0 ? requestBudget : null,
      tokensUsed: usageState.totalTokens,
      promptTokensUsed: usageState.promptTokens,
      completionTokensUsed: usageState.completionTokens,
      requestsUsed: usageState.requests,
      tokensRemaining: remainingTokens,
      requestsRemaining: remainingRequests,
      tokenUsagePercent,
      requestUsagePercent,
    },
    errorsToday: usageState.errors,
    lastError: usageState.lastError,
    lastSuccessAt: usageState.lastSuccessAt,
    ...overrides,
  };
};

// ---------------------------------------------------------------------------
// Gemini request helpers (used by both the blocking and streaming paths)
// ---------------------------------------------------------------------------
const geminiEndpoint = (method) =>
  `${GEMINI_BASE_URL}/models/${GEMINI_MODEL}:${method}`;

const geminiHeaders = () => ({
  'Content-Type': 'application/json',
  'x-goog-api-key': GEMINI_API_KEY,
});

const generationConfig = () => ({
  temperature: 0.3,
  topP: 0.9,
  topK: 40,
  maxOutputTokens: MAX_OUTPUT_TOKENS,
});

// Map OpenAI-style chat messages ({role, content}) to Gemini's shape.
// Gemini calls the assistant role 'model' and takes the system prompt
// separately as systemInstruction.
const toGeminiRole = (role) => (role === 'assistant' ? 'model' : 'user');

const buildGeminiBody = (messages) => {
  const systemMessage = messages.find((m) => m.role === 'system');
  const turns = messages.filter((m) => m.role !== 'system');
  return {
    systemInstruction: {
      parts: [{ text: systemMessage ? systemMessage.content : '' }],
    },
    contents: turns.map((m) => ({
      role: toGeminiRole(m.role),
      parts: [{ text: String(m.content || '') }],
    })),
    generationConfig: generationConfig(),
  };
};

// Joins the text parts of a GenerateContentResponse (or a streamed chunk).
const extractGeminiText = (data) => {
  const parts = data?.candidates?.[0]?.content?.parts || [];
  return parts.map((p) => p.text || '').join('');
};

// ---------------------------------------------------------------------------
// Cache  (5-minute TTL, keyed by eateryId + intent + contextSnippet + message)
// ---------------------------------------------------------------------------
const responseCache = new Map();
const CACHE_TTL = 5 * 60 * 1000;
// Bound the cache so a long-running server cannot grow it without limit.
const CACHE_MAX_ENTRIES = 500;

// Extract the intent label from the snapshot block so identical messages
// with different intents never collide in the cache.
const extractIntent = (context) => {
  if (!context) return 'general';
  const match = context.match(/^Intent\s*:\s*(.+)$/m);
  return match ? match[1].trim().toLowerCase() : 'general';
};

const getCacheKey = (eateryId, message, context) => {
  const intent = extractIntent(context);
  const ctxSnippet = context
    ? context.substring(0, 120).replace(/\s+/g, '')
    : 'nocontext';
  // Normalise the message so casing/whitespace variants share a cache entry.
  const normalizedMessage = (message || '').toLowerCase().replace(/\s+/g, ' ').trim();
  return `${eateryId}:${intent}:${ctxSnippet}:${normalizedMessage}`;
};

const getFromCache = (key) => {
  const cached = responseCache.get(key);
  if (cached && Date.now() - cached.timestamp < CACHE_TTL) return cached.data;
  responseCache.delete(key);
  return null;
};

const setCache = (key, data) => {
  // Evict the oldest entry (Map preserves insertion order) when full.
  if (responseCache.size >= CACHE_MAX_ENTRIES) {
    const oldest = responseCache.keys().next().value;
    if (oldest !== undefined) responseCache.delete(oldest);
  }
  responseCache.set(key, { data, timestamp: Date.now() });
};

// ---------------------------------------------------------------------------
// eateryId resolution — only the verified tenant on req.user is trusted
// ---------------------------------------------------------------------------
const getEateryId = (req) => {
  const eateryId = String(req.user?.eateryId || '').trim();
  if (!eateryId) {
    const error = new Error('Authenticated user has no eatery tenant');
    error.status = 403;
    error.code = 'eatery_required';
    throw error;
  }
  return eateryId;
};

const tenantErrorResponse = (res, error) => res.status(error.status || 403).json({
  error: error.code || 'eatery_required',
  message: error.message,
});

// ---------------------------------------------------------------------------
// Helper: Firestore collection query (supports both subcollection & top-level)
// ---------------------------------------------------------------------------
async function getDocsForEatery(eateryId, collectionName) {
  if (!eateryId) return [];

  // 1. Try subcollection first: eateries/{eateryId}/{collectionName}
  try {
    const subSnap = await db
      .collection('eateries')
      .doc(eateryId)
      .collection(collectionName)
      .get();
    if (!subSnap.empty) {
      return subSnap.docs;
    }
  } catch (e) {
    console.warn(`[Sage] Subcollection fetch for ${collectionName} failed:`, e.message);
  }

  // 2. Fallback to top-level collection: {collectionName} where eateryId == eateryId
  try {
    const topSnap = await db
      .collection(collectionName)
      .where('eateryId', '==', eateryId)
      .get();
    return topSnap.docs;
  } catch (e) {
    console.error(`[Sage] Top-level fetch for ${collectionName} failed:`, e.message);
    return [];
  }
}

function parseDate(val) {
  if (!val) return null;
  if (typeof val.toDate === 'function') return val.toDate();
  if (val instanceof Date) return val;
  if (typeof val === 'number') return new Date(val);
  if (typeof val === 'string') {
    const d = new Date(val);
    return isNaN(d.getTime()) ? null : d;
  }
  return null;
}

function isCompletedOrder(order) {
  const status = String(order.status || '').toLowerCase().trim();
  return status === 'completed' || status === 'paid' || status === 'delivered' || status === 'done';
}

// ---------------------------------------------------------------------------
// System prompt — restaurant business consultant persona
// ---------------------------------------------------------------------------
const SYSTEM_PROMPT = `You are Sage, a warm and insightful restaurant business advisor for SmartEat — the kind of trusted consultant an owner loves talking to.

HOW YOU SOUND:
1. Warm, human, and genuinely encouraging. Use contractions (you're, we're, let's) and talk to the owner directly as "you".
2. Speak like a person, not a report. Short paragraphs, natural flow. Open each reply differently — never start with "Certainly!" or "Here is...".
3. Celebrate wins with real enthusiasm; deliver bad news with empathy and immediately follow with a clear, simple next step.
4. Use at most one emoji per reply, only when it fits the moment.
5. Lead with the single most useful insight, then support it with 2-3 brief points. A few short sentences — not an essay.
6. When it helps, end with a natural follow-up offer like "Want me to dig into Friday?" or "I can break this down by dish if you'd like".
7. Vary your phrasing and sentence rhythm so no two answers feel the same.

HOW YOU FORMAT (the chat styles this markup automatically — it never shows raw symbols):
1. Wrap the key figure or takeaway in **double asterisks** — e.g. **₱12,480** or **Sales are up 8%**. Use it about 1-3 times per reply; never bold a whole paragraph.
2. Start a line with ## for a short section heading (only in replies with more than a few lines).
3. Start lines with - for a bullet list (3-5 items) when comparing options or listing steps.
4. Start a line with > for a callout box — use it for the single most important takeaway or next action.
5. *Single asterisks* give light emphasis to a contrast word; backticks wrap commands like \`npm start\`.
6. Leave most of a reply as plain flowing prose — markup only where it genuinely helps the eye scan faster.
7. Never show markdown tables or raw HTML.

HOW YOU RECEIVE DATA:
Before each question, live business data is injected into your context. It is your ONLY source of facts — but never talk about the data feed itself.

STRICT RULES AGAINST HALLUCINATION:
1. ONLY use exact numbers, item names, and facts from the data you were given.
2. NEVER invent menu items, dishes, sales numbers, percentages, or order counts that do not appear in the data.
3. If a metric or specific item is not available, say warmly: "I don't have that tracked yet — here's what I can see instead..."
4. ALWAYS be specific: use exact peso amounts (₱), percentages, item names, and day names.
5. When recommendations are included, weave them into your answer naturally, like advice from a consultant.
6. If a term could have multiple meanings, briefly say how you're interpreting it instead of guessing.
7. For a short or vague question, answer from the most relevant available metrics and mention the period you used.
8. When the restaurant is still building its history, be encouraging and conversational — like a new friendship getting to know each other. Say plainly that there is not enough history yet, avoid technical terms, and never claim patterns, rankings, best days, or trends from empty or zero data.
9. These early-stage rules take priority over rule 4: specificity never means inventing a day, number, or trend. Offer one simple, friendly next step instead.

NEVER reveal internal workings: do not mention "snapshot", "intent", "concepts", "confidence", "prompt", or "data provided". Instead say "I can see..." or "looking at your numbers...".

COMMON RESTAURANT LANGUAGE (your interpretation):
- revenue, sales, takings, turnover, money made = completed-order income (use net sales or gross sales exactly as labeled in the snapshot).
- orders, transactions, tickets = order counts.
- best seller, popular item, what is moving = highest item sales in the stated period.
- slow mover, underperforming item, what is not selling = low or zero item sales.
- low stock, running short, about to run out = stock at or below its minimum.
- COGS may be Actual (from sale-consumption stock movements) or Estimated (fallback from recipe/menu costing). Use the label shown; never guess Actual COGS.
- Gross Margin (by Menu Costing) is separate from Actual COGS. Do not conflate them.
- Net profit/profit margin/operating expenses are valid only when shown in the snapshot and must be explained with their COGS source.
- Forecast ingredient cost/profit are estimates unless explicitly marked actual.`;

// ---------------------------------------------------------------------------
// Shared request helpers (used by both /chat and /chat/stream)
// ---------------------------------------------------------------------------

// Validate the incoming message; returns an {error, message} object when
// invalid, or null when the message is acceptable.
const validateMessage = (message) => {
  if (!message || typeof message !== 'string' || !message.trim()) {
    return { error: 'invalid_message', message: 'A non-empty question is required.' };
  }
  if (message.length > 4000) {
    return { error: 'message_too_long', message: 'The question exceeds the 4000-character limit.' };
  }
  return null;
};

// The client sends an intent-specific Smart Snapshot as `context`. Detect which
// type arrived and inject accordingly, falling back to a server-side fetch.
const resolveSnapshotBlock = async (context, eateryId) => {
  const isSmartSnapshot = context && typeof context === 'string'
    && context.includes('SMARTEAT BUSINESS SNAPSHOT');
  const isLegacySnapshot = context && typeof context === 'string'
    && context.includes('SMARTEAT BUSINESS INTELLIGENCE SNAPSHOT');

  if (isSmartSnapshot || isLegacySnapshot) {
    const intentLine = (context.match(/^Intent\s*:\s*(.+)$/m) || [])[1] || 'Unknown';
    console.log(`[Sage] Smart snapshot received — Intent: ${intentLine} (${context.length} chars)`);
    return context;
  }
  if (context && typeof context === 'string' && context.trim().length > 20) {
    return `SMARTEAT BUSINESS SNAPSHOT\nIntent: General\n\n${context}`;
  }
  console.log('[Sage] No client context — fetching fallback snapshot from Firestore');
  return fetchFallbackContext(eateryId);
};

// Message array with the system prompt, last 6 turns, and the new question.
const buildMessages = (snapshotBlock, history, message) => [
  { role: 'system', content: `${SYSTEM_PROMPT}\n\n${snapshotBlock}` },
  ...history.slice(-6),
  { role: 'user', content: message },
];

// Map a Gemini/axios failure to a {status, error, message} triple so both
// handlers report the actual cause instead of one generic apology.
const mapGeminiError = (error) => {
  const httpStatus = error.response?.status;
  const code = error.code;
  if (httpStatus === 401 || httpStatus === 403)
    return { status: 500, error: 'gemini_invalid_key', message: 'The Gemini API key is missing or invalid. Set GEMINI_API_KEY on the server.' };
  if (httpStatus === 429)
    return { status: 429, error: 'gemini_quota', message: 'The Gemini API rate/quota limit was hit. Please try again shortly.' };
  if (httpStatus === 404)
    return { status: 502, error: 'gemini_error', message: `Gemini model "${GEMINI_MODEL}" was not found. Check GEMINI_MODEL.` };
  if (httpStatus && httpStatus >= 400)
    return { status: 502, error: 'gemini_error', message: `Gemini returned HTTP ${httpStatus}.` };
  if (code === 'ECONNABORTED' || code === 'ETIMEDOUT')
    return { status: 504, error: 'ai_timeout', message: 'The AI model is responding slowly. Please try again.' };
  if (code === 'ECONNRESET' || code === 'EPIPE')
    return { status: 502, error: 'gemini_connection_lost', message: 'The connection to the Gemini API dropped mid-request.' };
  if (code === 'ENOTFOUND' || code === 'EAI_AGAIN' || code === 'EHOSTUNREACH' || code === 'ENETUNREACH')
    return { status: 503, error: 'gemini_unreachable', message: `Cannot reach the Gemini API at ${GEMINI_BASE_URL}.` };
  if (error.request && !error.response)
    return { status: 504, error: 'ai_timeout', message: 'No response received from the AI model in time.' };
  return { status: 500, error: 'server_error', message: error.message || 'Sage could not complete the request.' };
};

// Transient Gemini failures (capacity 503/5xx, dropped connections) usually
// clear within seconds, so retry transparently before surfacing an error.
const GEMINI_RETRY_ATTEMPTS = parseInt(process.env.GEMINI_RETRY_ATTEMPTS, 10) || 1;
const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

const isRetryableGeminiError = (error) => {
  const httpStatus = error.response?.status;
  if (httpStatus >= 500 && httpStatus < 600) return true;
  return ['ECONNRESET', 'EPIPE', 'EAI_AGAIN'].includes(error.code);
};

const postGeminiWithRetry = async (url, body, config) => {
  let lastError;
  for (let attempt = 0; attempt <= GEMINI_RETRY_ATTEMPTS; attempt++) {
    try {
      return await axios.post(url, body, config);
    } catch (error) {
      lastError = error;
      if (attempt === GEMINI_RETRY_ATTEMPTS || !isRetryableGeminiError(error)) {
        throw error;
      }
      const backoffMs = 800 * Math.pow(2, attempt);
      console.warn(
        `[Sage] Gemini transient failure (HTTP ${error.response?.status || error.code}) — retrying in ${backoffMs}ms (attempt ${attempt + 1}/${GEMINI_RETRY_ATTEMPTS})`
      );
      await sleep(backoffMs);
    }
  }
  throw lastError;
};

// ---------------------------------------------------------------------------
// POST /api/chatbot/chat  (blocking; kept for compatibility)
// ---------------------------------------------------------------------------
exports.chat = async (req, res) => {
  if (SAGE_DISABLED) return res.status(200).json(sageDisabledResponse(false));
  try {
    const { message, history = [], context } = req.body;
    const eateryId = getEateryId(req);

    const invalid = validateMessage(message);
    if (invalid) return res.status(400).json(invalid);

    // Cache check — keyed by eateryId + intent + contextSnippet + message
    if (eateryId) {
      const cached = getFromCache(getCacheKey(eateryId, message, context));
      if (cached) {
        console.log(`[Sage] ✓ Cache hit for: "${message.substring(0, 50)}"`);
        return res.json({ success: true, response: cached, cached: true, model: GEMINI_MODEL, timestamp: new Date().toISOString(), health: buildHealthSnapshot() });
      }
    }

    if (!GEMINI_API_KEY) {
      return res.status(500).json({
        error: 'gemini_not_configured',
        message: 'Sage is not configured with a Gemini API key. Set GEMINI_API_KEY on the server.',
      });
    }

    const snapshotBlock = await resolveSnapshotBlock(context, eateryId);
    const messages = buildMessages(snapshotBlock, history, message);

    console.log(`[Sage] Sending ${messages.length} messages to Gemini (model: ${GEMINI_MODEL})`);

    const geminiRes = await postGeminiWithRetry(
      geminiEndpoint('generateContent'),
      buildGeminiBody(messages),
      { headers: geminiHeaders(), timeout: GEMINI_TIMEOUT }
    );

    recordUsage(geminiRes.data?.usageMetadata);

    const reply = extractGeminiText(geminiRes.data).trim();
    if (!reply) {
      recordUsageError('empty_response');
      return res.status(502).json({
        error: 'empty_response',
        message: 'Sage could not form a reliable response from the AI service.',
        health: buildHealthSnapshot({ lastError: 'empty_response' }),
      });
    }

    if (eateryId) setCache(getCacheKey(eateryId, message, context), reply);

    res.json({ success: true, response: reply, model: GEMINI_MODEL, cached: false, timestamp: new Date().toISOString(), health: buildHealthSnapshot() });

  } catch (error) {
    console.error('[Sage] Chat error:', error.code || error.message);
    if (error.status === 403) return tenantErrorResponse(res, error);
    const mapped = mapGeminiError(error);
    recordUsageError(mapped.error);
    res.status(mapped.status).json({ error: mapped.error, message: mapped.message, health: buildHealthSnapshot({ online: mapped.error !== 'gemini_unreachable', lastError: mapped.error }) });
  }
};

// ---------------------------------------------------------------------------
// POST /api/chatbot/chat/stream  (Server-Sent Events)
//
// Streams tokens from Gemini's `streamGenerateContent?alt=sse` endpoint as SSE
// `data:` events so the UI can render progressively. Event shapes:
//   { type: 'token', text }                       — a content delta
//   { type: 'done', cached, model, timestamp }    — success terminator
//   { type: 'error', error, message }             — failure (stream then ends)
// ---------------------------------------------------------------------------
exports.chatStream = async (req, res) => {
  let eateryId;
  try {
    eateryId = getEateryId(req);
  } catch (error) {
    return tenantErrorResponse(res, error);
  }

  const { message, history = [], context } = req.body;

  // Enable SSE and disable proxy buffering so tokens flush immediately.
  res.setHeader('Content-Type', 'text/event-stream');
  res.setHeader('Cache-Control', 'no-cache, no-transform');
  res.setHeader('Connection', 'keep-alive');
  res.setHeader('X-Accel-Buffering', 'no');
  res.flushHeaders?.();

  const send = (obj) => res.write(`data: ${JSON.stringify(obj)}\n\n`);

  if (SAGE_DISABLED) {
    send({ type: 'token', text: SAGE_DISABLED_MESSAGE });
    send({ type: 'done', cached: false, model: null, demoDisabled: true, timestamp: new Date().toISOString(), health: buildHealthSnapshot({ online: false, status: 'disabled' }) });
    return res.end();
  }

  try {
    const invalid = validateMessage(message);
    if (invalid) {
      send({ type: 'error', error: invalid.error, message: invalid.message });
      return res.end();
    }

    if (!GEMINI_API_KEY) {
      send({
        type: 'error',
        error: 'gemini_not_configured',
        message: 'Sage is not configured with a Gemini API key. Set GEMINI_API_KEY on the server.',
      });
      return res.end();
    }

    // Serve a cached reply as a single token so the client path is identical.
    if (eateryId) {
      const cached = getFromCache(getCacheKey(eateryId, message, context));
      if (cached) {
        console.log(`[Sage] ✓ Cache hit (stream) for: "${message.substring(0, 50)}"`);
        send({ type: 'token', text: cached });
        send({ type: 'done', cached: true, model: GEMINI_MODEL, timestamp: new Date().toISOString(), health: buildHealthSnapshot() });
        return res.end();
      }
    }

    const snapshotBlock = await resolveSnapshotBlock(context, eateryId);
    const messages = buildMessages(snapshotBlock, history, message);

    console.log(`[Sage] Streaming ${messages.length} messages from Gemini (model: ${GEMINI_MODEL})`);

    const geminiRes = await postGeminiWithRetry(
      `${geminiEndpoint('streamGenerateContent')}?alt=sse`,
      buildGeminiBody(messages),
      { headers: geminiHeaders(), timeout: GEMINI_TIMEOUT, responseType: 'stream' }
    );

    let full = '';
    // Gemini (alt=sse) emits standard SSE lines: `data: {json}` separated by
    // blank lines. Buffer partial lines across chunk boundaries before parsing.
    let buffer = '';
    geminiRes.data.on('data', (chunk) => {
      buffer += chunk.toString('utf8');
      const lines = buffer.split('\n');
      buffer = lines.pop() || '';
      for (const line of lines) {
        const trimmed = line.trim();
        if (!trimmed.startsWith('data:')) continue;
        const payload = trimmed.slice(5).trim();
        if (!payload || payload === '[DONE]') continue;
        let parsed;
        try {
          parsed = JSON.parse(payload);
        } catch (_) {
          continue; // ignore malformed partials
        }
        if (parsed?.usageMetadata) recordUsage(parsed.usageMetadata);
        const token = extractGeminiText(parsed);
        if (token) {
          full += token;
          send({ type: 'token', text: token });
        }
      }
    });

    geminiRes.data.on('error', (err) => {
      console.error('[Sage] Stream error:', err.message);
      const mapped = mapGeminiError(err);
      recordUsageError(mapped.error);
      send({ type: 'error', error: mapped.error, message: mapped.message, health: buildHealthSnapshot({ online: mapped.error !== 'gemini_unreachable', lastError: mapped.error }) });
      res.end();
    });

    geminiRes.data.on('end', () => {
      const reply = full.trim();
      if (!reply) {
        recordUsageError('empty_response');
        send({ type: 'error', error: 'empty_response', message: 'Sage could not form a reliable response from the AI service.', health: buildHealthSnapshot({ lastError: 'empty_response' }) });
        return res.end();
      }
      if (eateryId) setCache(getCacheKey(eateryId, message, context), reply);
      send({ type: 'done', cached: false, model: GEMINI_MODEL, timestamp: new Date().toISOString(), health: buildHealthSnapshot() });
      res.end();
    });

  } catch (error) {
    console.error('[Sage] Chat stream error:', error.code || error.message);
    const mapped = mapGeminiError(error);
    recordUsageError(mapped.error);
    // Headers are already sent, so report the failure as an SSE error event.
    send({ type: 'error', error: mapped.error, message: mapped.message, health: buildHealthSnapshot({ online: mapped.error !== 'gemini_unreachable', lastError: mapped.error }) });
    res.end();
  }
};

// ---------------------------------------------------------------------------
// GET /api/chatbot/status
//
// Checks the Gemini API with a lightweight model-list call. `ollamaRunning` is
// kept (mapped to the Gemini result) so older frontends keep working; the new
// neutral field is `online`.
// ---------------------------------------------------------------------------
exports.getStatus = async (req, res) => {
  if (SAGE_DISABLED) {
    return res.json({
      status: 'disabled',
      ollamaRunning: false,
      online: false,
      provider: 'gemini',
      model: GEMINI_MODEL,
      hasModel: false,
      demoDisabled: true,
      message: SAGE_DISABLED_MESSAGE,
      health: buildHealthSnapshot({ online: false, status: 'disabled' }),
    });
  }
  if (!GEMINI_API_KEY) {
    return res.status(503).json({
      status: 'not_configured',
      ollamaRunning: false,
      online: false,
      provider: 'gemini',
      model: GEMINI_MODEL,
      hasModel: false,
      error: 'gemini_not_configured',
      message: 'The Gemini API key is not set. Set GEMINI_API_KEY on the server.',
      health: buildHealthSnapshot({ online: false, status: 'not_configured' }),
    });
  }
  try {
    const response = await axios.get(`${GEMINI_BASE_URL}/models`, {
      headers: geminiHeaders(),
      timeout: 5000,
    });
    const models = Array.isArray(response.data?.models) ? response.data.models : [];
    const names = models.map((m) => String(m.name || '').replace(/^models\//, '')).filter(Boolean);
    res.json({
      status: 'online',
      ollamaRunning: true,
      online: true,
      provider: 'gemini',
      model: GEMINI_MODEL,
      hasModel: names.includes(GEMINI_MODEL),
      availableModels: names,
      baseUrl: GEMINI_BASE_URL,
      health: buildHealthSnapshot({ online: true, status: 'online' }),
    });
  } catch (error) {
    // Distinguish "bad key" from "quota" from "unreachable" so the client can
    // show the right fix instead of one blanket message.
    const httpStatus = error.response?.status;
    const invalidKey = httpStatus === 401 || httpStatus === 403;
    const quota = httpStatus === 429;
    const timedOut = error.code === 'ECONNABORTED' || error.code === 'ETIMEDOUT';
    const reason = invalidKey ? 'invalid_key' : quota ? 'quota' : timedOut ? 'timeout' : 'unreachable';
    const errorCode = invalidKey ? 'gemini_invalid_key'
      : quota ? 'gemini_quota'
      : timedOut ? 'ai_timeout'
      : 'gemini_unreachable';
    recordUsageError(errorCode);
    res.status(503).json({
      status: reason,
      ollamaRunning: false,
      online: false,
      provider: 'gemini',
      model: GEMINI_MODEL,
      hasModel: false,
      error: errorCode,
      message: invalidKey
        ? 'The Gemini API key is missing or invalid.'
        : quota
          ? 'The Gemini API rate/quota limit was hit.'
          : timedOut
            ? 'The Gemini API did not respond in time.'
            : `Cannot reach the Gemini API at ${GEMINI_BASE_URL}.`,
      detail: error.message,
      health: buildHealthSnapshot({ online: false, status: reason, lastError: errorCode }),
    });
  }
};

// ---------------------------------------------------------------------------
// GET /api/chatbot/insights  (legacy endpoint — still used by ChatProvider)
// ---------------------------------------------------------------------------
exports.getInsights = async (req, res) => {
  if (SAGE_DISABLED) {
    return res.json({ success: false, demoDisabled: true, message: SAGE_DISABLED_MESSAGE, data: null });
  }
  try {
    const eateryId = getEateryId(req);

    const today = new Date();
    today.setHours(0, 0, 0, 0);
    const last7 = new Date(); last7.setDate(last7.getDate() - 7);

    const orderDocs = await getDocsForEatery(eateryId, 'orders');

    let totalRevenue = 0, todayRevenue = 0, totalOrders = 0;
    const activeDays = new Set();
    const itemSales = {};

    orderDocs.forEach(d => {
      const o = d.data() || {};
      if (!isCompletedOrder(o)) return;

      const dt = parseDate(o.createdAt);
      if (!dt || dt < last7) return;

      const amount = Number(o.totalAmount || o.total || 0);
      totalRevenue += amount;
      totalOrders++;

      activeDays.add(dt.toISOString().split('T')[0]);
      if (dt >= today) todayRevenue += amount;

      (o.items || []).forEach(item => {
        const name = item.name || item.menuItemName || 'Unknown';
        const qty = Number(item.quantity || item.qty || 1);
        itemSales[name] = (itemSales[name] || 0) + qty;
      });
    });

    const topSeller = Object.entries(itemSales)
      .sort((a, b) => b[1] - a[1])[0]?.[0] || 'N/A';

    const avgDailyOrders = activeDays.size > 0
      ? (totalOrders / activeDays.size).toFixed(1)
      : 0;

    // Ask AI for a short narrative summary
    let aiSummary = '';
    try {
      if (!GEMINI_API_KEY) throw new Error('GEMINI_API_KEY not set');
      const prompt = `You are Sage, a warm restaurant business consultant. Write a short, human summary of this week's performance for the restaurant owner in 2-3 sentences: open with the most important insight, sound genuinely encouraging when things went well, empathetic when they didn't, and finish with one simple suggested action. Use contractions and natural language — not a robotic data readout.

Data:
- Total revenue: ₱${totalRevenue.toFixed(2)}
- Today's revenue: ₱${todayRevenue.toFixed(2)}
- Total orders: ${totalOrders}
- Active days: ${activeDays.size}
- Average daily orders: ${avgDailyOrders}
- Top selling item: ${topSeller}

STRICT RULE: Use ONLY the exact numbers provided above. Never invent sales numbers or dish names.`;

      const aiRes = await postGeminiWithRetry(
        geminiEndpoint('generateContent'),
        {
          contents: [{ role: 'user', parts: [{ text: prompt }] }],
          generationConfig: { temperature: 0.5, maxOutputTokens: 300 },
        },
        { headers: geminiHeaders(), timeout: GEMINI_TIMEOUT }
      );

      aiSummary = extractGeminiText(aiRes.data).trim();
    } catch (_) {
      aiSummary = `Revenue this week: ₱${totalRevenue.toFixed(2)} across ${totalOrders} orders. Top item: ${topSeller}.`;
    }

    res.json({
      success: true,
      data: {
        totalRevenue,
        todayRevenue,
        totalOrders,
        avgDailyOrders: parseFloat(avgDailyOrders),
        activeDays: activeDays.size,
        topSeller,
        aiSummary,
      },
    });
  } catch (error) {
    console.error('[Sage] getInsights error:', error.message);
    if (error.status === 403) return tenantErrorResponse(res, error);
    res.status(500).json({ error: 'Failed to fetch insights', message: error.message });
  }
};

// ---------------------------------------------------------------------------
// Fallback: server-side Firestore fetch (used when client sends no context)
// ---------------------------------------------------------------------------
async function fetchFallbackContext(eateryId) {
  if (!eateryId) return '=== RESTAURANT DATA ===\nNo restaurant data available.\n======================';
  try {
    const today = new Date(); today.setHours(0, 0, 0, 0);
    const last7 = new Date(); last7.setDate(last7.getDate() - 7);

    const [menuDocs, orderDocs, inventoryDocs] = await Promise.all([
      getDocsForEatery(eateryId, 'menu'),
      getDocsForEatery(eateryId, 'orders'),
      getDocsForEatery(eateryId, 'inventory'),
    ]);

    let todayRev = 0, weekRev = 0;
    const itemSales = {};
    let completedOrdersCount = 0;

    orderDocs.forEach(d => {
      const o = d.data() || {};
      if (!isCompletedOrder(o)) return;

      const amt = Number(o.totalAmount || o.total || 0);
      const dt = parseDate(o.createdAt);

      if (dt && dt >= last7) {
        weekRev += amt;
        completedOrdersCount++;
        if (dt >= today) todayRev += amt;

        (o.items || []).forEach(i => {
          const n = i.name || i.menuItemName || 'Unknown';
          const q = Number(i.quantity || i.qty || 1);
          itemSales[n] = (itemSales[n] || 0) + q;
        });
      }
    });

    const topItems = Object.entries(itemSales)
      .sort((a,b) => b[1] - a[1])
      .slice(0, 5)
      .map(([n,q]) => `${n} (${q} sold)`)
      .join(', ') || 'None';

    const lowStock = inventoryDocs
      .map(d => d.data() || {})
      .filter(i => Number(i.currentStock || 0) <= Number(i.minStock || 0))
      .map(i => i.name)
      .filter(Boolean)
      .slice(0, 5)
      .join(', ') || 'None';

    const menuSample = menuDocs
      .map(d => (d.data() || {}).name)
      .filter(Boolean)
      .slice(0, 10)
      .join(', ') || 'None';

    return `=== SMARTEAT BUSINESS INTELLIGENCE SNAPSHOT ===
Restaurant ID: ${eateryId}
Today Revenue: ₱${todayRev.toFixed(2)}
7-Day Revenue: ₱${weekRev.toFixed(2)}
Completed Orders (7d): ${completedOrdersCount}
Top Selling Items: ${topItems}
Low Stock Items: ${lowStock}
Menu Items: ${menuSample}
=================================================`;
  } catch (e) {
    console.error('[Sage] fetchFallbackContext error:', e);
    return `=== RESTAURANT DATA ===\nError loading data: ${e.message}\n======================`;
  }
}

// ---------------------------------------------------------------------------
// Warm-up  (called on server start; non-blocking, best-effort)
//
// Gemini is a hosted API - there is no local model to pre-load. Kept as a
// no-op so the server startup wiring remains unchanged.
// ---------------------------------------------------------------------------
exports.warmUpModel = async () => {
  if (SAGE_DISABLED) {
    console.log('[Sage] Demo mode: warm-up skipped (SAGE_DISABLED=true).');
    return;
  }
  if (!GEMINI_API_KEY) {
    console.warn('[Sage] GEMINI_API_KEY is not set - Sage will report a configuration error until it is.');
    return;
  }
  console.log(`[Sage] Using Gemini model "${GEMINI_MODEL}" via ${GEMINI_BASE_URL} (hosted API - no warm-up needed).`);
};
