import { createHash, randomBytes } from 'node:crypto';

/** HTTP-facing errors contain a stable code only, never upstream text or credential material. */
export class BrokerError extends Error {
  constructor(status, code) {
    const safeCode = typeof code === 'string' && /^[a-z][a-z0-9_]{0,63}$/.test(code) ? code : 'internal_error';
    super(safeCode);
    this.name = 'BrokerError';
    this.status = Number.isInteger(status) && status >= 400 && status <= 599 ? status : 500;
    this.code = safeCode;
  }
}

const hash = value => createHash('sha256').update(value, 'utf8').digest('hex');
const base64url = (value, min, max) => typeof value === 'string' && value.length >= min && value.length <= max && /^[A-Za-z0-9_-]+$/.test(value);
const visibleASCII = (value, max) => typeof value === 'string' && value.length > 0 && value.length <= max && /^[\x21-\x7e]+$/.test(value);
const verifierValid = value => typeof value === 'string' && /^[A-Za-z0-9._~-]{43,128}$/.test(value);
const fail = (status, code) => { throw new BrokerError(status, code); };
const desktopCallback = 'figman://oauth/callback';

function exactBody(body, keys) {
  if (!body || typeof body !== 'object' || Array.isArray(body)) fail(400, 'invalid_request');
  const prototype = Object.getPrototypeOf(body);
  if (prototype !== Object.prototype && prototype !== null) fail(400, 'invalid_request');
  const actual = Reflect.ownKeys(body);
  if (actual.length !== keys.length || !keys.every(key => Object.hasOwn(body, key)) || actual.some(key => typeof key !== 'string')) {
    fail(400, 'invalid_request');
  }
  const values = Object.getOwnPropertyDescriptors(body);
  if (keys.some(key => !Object.hasOwn(values[key], 'value') || typeof values[key].value !== 'string')) fail(400, 'invalid_request');
}

/**
 * Memory-only, single-use broker operations. The upstream adapter owns the client secret and
 * validates token responses; this layer never reads secrets from config or persists tokens.
 */
export class Broker {
  #upstream;
  #clock;
  #randomTicket;
  #redirectURI;
  #maxTickets;
  #ticketTTLms;
  #maxUpstream;
  #tickets = new Map();
  #codeHashes = new Map();
  #refreshes = new Set();
  #upstreamCount = 0;

  constructor(config, {
    upstream,
    clock = () => performance.now(),
    randomTicket = () => randomBytes(32).toString('base64url'),
    maxTickets = 1024,
    ticketTTLms = 20_000,
    maxUpstream = 8,
  } = {}) {
    if (!config || !upstream || typeof upstream.exchangeCode !== 'function' || typeof upstream.refreshToken !== 'function'
      || typeof clock !== 'function' || typeof randomTicket !== 'function'
      || !Number.isInteger(maxTickets) || maxTickets < 1 || maxTickets > 65_536
      || !Number.isInteger(ticketTTLms) || ticketTTLms < 1 || ticketTTLms > 20_000
      || !Number.isInteger(maxUpstream) || maxUpstream < 1 || maxUpstream > 128) fail(500, 'invalid_configuration');
    let redirect;
    try { redirect = new URL(config.redirectURI); } catch { fail(500, 'invalid_configuration'); }
    if (redirect.protocol !== 'https:' || !redirect.hostname || redirect.username || redirect.password
      || redirect.search || redirect.hash || (redirect.port && redirect.port !== '443')) fail(500, 'invalid_configuration');
    this.#upstream = upstream;
    this.#clock = clock;
    this.#randomTicket = randomTicket;
    this.#redirectURI = String(config.redirectURI);
    this.#maxTickets = maxTickets;
    this.#ticketTTLms = ticketTTLms;
    this.#maxUpstream = maxUpstream;
  }

  callback(params) {
    if (!(params instanceof URLSearchParams)) fail(400, 'invalid_callback');
    const values = Object.create(null);
    let total = 0;
    for (const [key, value] of params) {
      total += key.length + value.length;
      if (Object.hasOwn(values, key) || !['code', 'state', 'error', 'error_description'].includes(key)
        || !value || value.length > 4096 || total > 8192 || /[\p{Cc}\p{Cf}]/u.test(value)) fail(400, 'invalid_callback');
      values[key] = value;
    }
    if (!base64url(values.state, 16, 128)) fail(400, 'invalid_state');
    const location = new URL(desktopCallback);
    if (Object.hasOwn(values, 'error')) {
      if (!visibleASCII(values.error, 128) || Object.hasOwn(values, 'code')
        || Object.keys(values).some(key => !['error', 'error_description', 'state'].includes(key))) fail(400, 'invalid_callback');
      // Neither upstream error names nor descriptions are reflected into the browser or logs.
      location.searchParams.set('error', 'authorization_denied');
      location.searchParams.set('state', values.state);
      return { location: location.href };
    }
    if (Object.keys(values).length !== 2 || !visibleASCII(values.code, 4096)) fail(400, 'invalid_callback');
    const now = this.#now();
    this.#cleanup(now);
    const codeHash = hash(values.code);
    if (this.#codeHashes.has(codeHash)) fail(409, 'code_replayed');
    // Replay hashes are independently bounded, never evicted early to make room.
    if (this.#tickets.size >= this.#maxTickets || this.#codeHashes.size >= this.#maxTickets * 2) fail(429, 'broker_busy');
    let ticket;
    for (let count = 0; count < 4; count++) {
      let candidate;
      try { candidate = this.#randomTicket(); } catch { fail(500, 'ticket_generation_failed'); }
      if (!base64url(candidate, 43, 128)) fail(500, 'ticket_generation_failed');
      if (!this.#tickets.has(candidate)) { ticket = candidate; break; }
    }
    if (!ticket) fail(500, 'ticket_generation_failed');
    this.#tickets.set(ticket, { code: values.code, state: values.state, redirectURI: this.#redirectURI, expiresAt: now + this.#ticketTTLms });
    this.#codeHashes.set(codeHash, now + 30_000);
    location.searchParams.set('ticket', ticket);
    location.searchParams.set('state', values.state);
    return { location: location.href };
  }

  async exchange(body) {
    exactBody(body, ['ticket', 'state', 'code_verifier', 'redirect_uri']);
    if (!base64url(body.ticket, 43, 128)) fail(400, 'invalid_ticket');
    if (!base64url(body.state, 16, 128)) fail(400, 'invalid_state');
    if (!verifierValid(body.code_verifier)) fail(400, 'invalid_verifier');
    if (body.redirect_uri !== this.#redirectURI) fail(400, 'redirect_mismatch');
    const now = this.#now(), pending = this.#tickets.get(body.ticket);
    this.#cleanup(now);
    if (pending && pending.expiresAt <= now) fail(410, 'ticket_expired');
    if (!pending) fail(409, 'ticket_unavailable');
    if (pending.state !== body.state) fail(400, 'state_mismatch');
    if (pending.redirectURI !== body.redirect_uri) fail(400, 'redirect_mismatch');
    // Atomic before the first await: even failures, cancellation or capacity rejection never
    // make this ticket reusable. A new browser authorization is required after uncertainty.
    this.#tickets.delete(body.ticket);
    this.#acquireUpstream();
    try {
      return await this.#upstream.exchangeCode({ code: pending.code, codeVerifier: body.code_verifier });
    } catch (error) {
      if (error instanceof BrokerError) throw error;
      throw new BrokerError(502, 'upstream_failed');
    } finally {
      this.#upstreamCount--;
    }
  }

  async refresh(body) {
    exactBody(body, ['refresh_token']);
    if (!visibleASCII(body.refresh_token, 4096)) fail(400, 'invalid_refresh_token');
    const digest = hash(body.refresh_token);
    if (this.#refreshes.has(digest)) fail(409, 'refresh_in_progress');
    this.#acquireUpstream();
    this.#refreshes.add(digest);
    try {
      return await this.#upstream.refreshToken(body.refresh_token);
    } catch (error) {
      if (error instanceof BrokerError) throw error;
      throw new BrokerError(502, 'upstream_failed');
    } finally {
      this.#refreshes.delete(digest);
      this.#upstreamCount--;
    }
  }

  #acquireUpstream() {
    if (this.#upstreamCount >= this.#maxUpstream) fail(429, 'upstream_busy');
    this.#upstreamCount++;
  }
  #now() {
    const now = this.#clock();
    if (!Number.isFinite(now) || now < 0) fail(500, 'invalid_clock');
    return now;
  }
  #cleanup(now) {
    for (const [ticket, entry] of this.#tickets) if (entry.expiresAt <= now) this.#tickets.delete(ticket);
    for (const [digest, expiresAt] of this.#codeHashes) if (expiresAt <= now) this.#codeHashes.delete(digest);
  }
}
