import test from 'node:test';
import assert from 'node:assert/strict';
import { Broker, BrokerError } from '../src/broker.mjs';

const state = 'S'.repeat(43);
const verifier = 'dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk';
const config = Object.freeze({ clientId: 'synthetic-client', publicBaseURL: 'https://broker.example.test',
  redirectURI: 'https://broker.example.test/figma/callback', appKind: 'public' });
const tokenResult = Object.freeze({ access_token: 'synthetic-access', refresh_token: 'synthetic-refresh', token_type: 'Bearer', expires_in: 3600 });
const errorIs = (status, code) => error => error instanceof BrokerError && error.status === status && error.code === code && error.message === code;
function deferred() {
  let resolve, reject;
  const promise = new Promise((yes, no) => { resolve = yes; reject = no; });
  return { promise, resolve, reject };
}
function harness(options = {}) {
  let now = 1000, sequence = 0;
  const calls = { exchange: [], refresh: [] };
  const supplied = options.upstream ?? {};
  const upstream = {
    exchangeCode: async args => { calls.exchange.push(args); return supplied.exchangeCode ? supplied.exchangeCode(args) : tokenResult; },
    refreshToken: async token => { calls.refresh.push(token); return supplied.refreshToken ? supplied.refreshToken(token) : tokenResult; },
  };
  const broker = new Broker(config, { clock: () => now, randomTicket: () => {
    const bytes = Buffer.alloc(32); bytes.writeUInt32BE(++sequence, 28); return bytes.toString('base64url');
  }, ...options, upstream });
  function issue(code = `synthetic-code-${++sequence}`, givenState = state) {
    const params = new URLSearchParams({ code, state: givenState });
    return new URL(broker.callback(params).location);
  }
  function body(location, overrides = {}) {
    return { ticket: location.searchParams.get('ticket'), state: location.searchParams.get('state'), code_verifier: verifier,
      redirect_uri: config.redirectURI, ...overrides };
  }
  return { broker, calls, issue, body, setNow: value => { now = value; } };
}

test('callback creates a 32-byte opaque ticket bound to state, and exchange keeps code out of browser URL', async () => {
  const h = harness();
  const location = h.issue('synthetic-code');
  assert.equal(location.protocol, 'figman:'); assert.equal(location.host, 'oauth'); assert.equal(location.pathname, '/callback');
  assert.deepEqual([...location.searchParams.keys()], ['ticket', 'state']);
  assert.equal(Buffer.from(location.searchParams.get('ticket'), 'base64url').length, 32);
  assert.equal(location.searchParams.get('state'), state); assert.equal(location.href.includes('synthetic-code'), false);
  assert.equal(await h.broker.exchange(h.body(location)), tokenResult);
  assert.deepEqual(h.calls.exchange, [{ code: 'synthetic-code', codeVerifier: verifier }]);
  assert.equal(JSON.stringify(h.broker), '{}');
});

test('callback rejects duplicate, unknown, empty, oversized, control and malformed parameters', () => {
  const h = harness();
  for (const params of [
    new URLSearchParams([['code', 'synthetic'], ['state', state], ['state', state]]),
    new URLSearchParams([['code', 'synthetic'], ['code', 'synthetic2'], ['state', state]]),
    new URLSearchParams({ code: 'synthetic', state, extra: 'unexpected' }),
    new URLSearchParams({ code: '', state }), new URLSearchParams({ code: 'x'.repeat(4097), state }),
    new URLSearchParams({ code: 'contains\ncontrol', state }), new URLSearchParams({ code: 'contains space', state }),
    new URLSearchParams({ code: 'synthetic', state: 'short' }), new URLSearchParams({ code: 'synthetic', state: 'S'.repeat(129) }),
    new URLSearchParams({ code: 'synthetic', state: state + '+' }), new URLSearchParams({ state }),
    new URLSearchParams({ code: 'synthetic', state, error_description: 'must accompany error' }),
  ]) assert.throws(() => h.broker.callback(params), error => error instanceof BrokerError && error.status === 400);
  assert.throws(() => h.broker.callback({ code: 'synthetic', state }), errorIs(400, 'invalid_callback'));
  assert.equal(h.calls.exchange.length, 0);
});

test('error callback preserves validated state but never reflects upstream descriptions or error names', () => {
  const h = harness();
  const location = new URL(h.broker.callback(new URLSearchParams({ error: 'sensitive_upstream_error', state,
    error_description: 'Untrusted account information must not leave broker' })).location);
  assert.equal(location.searchParams.get('error'), 'authorization_denied');
  assert.equal(location.searchParams.get('state'), state);
  assert.deepEqual([...location.searchParams.keys()], ['error', 'state']);
  assert.equal(location.href.includes('Untrusted'), false); assert.equal(location.href.includes('sensitive'), false);
  assert.throws(() => h.broker.callback(new URLSearchParams({ error: 'access_denied', code: 'synthetic', state })), errorIs(400, 'invalid_callback'));
  assert.throws(() => h.broker.callback(new URLSearchParams({ error: 'access_denied' })), errorIs(400, 'invalid_state'));
  assert.equal(h.calls.exchange.length, 0);
});

test('state and fixed redirect must match before exchange; mismatch does not consume legitimate ticket', async () => {
  const h = harness(), location = h.issue();
  await assert.rejects(h.broker.exchange(h.body(location, { state: 'B'.repeat(43) })), errorIs(400, 'state_mismatch'));
  await assert.rejects(h.broker.exchange(h.body(location, { redirect_uri: 'https://attacker.example/callback' })), errorIs(400, 'redirect_mismatch'));
  assert.equal(h.calls.exchange.length, 0);
  await h.broker.exchange(h.body(location)); assert.equal(h.calls.exchange.length, 1);
});

test('exchange strictly validates body keys, plain records and PKCE RFC7636 verifier', async () => {
  const h = harness(), location = h.issue(), valid = h.body(location);
  for (const body of [null, [], 'text', { ...valid, extra: 'data' }, { ticket: valid.ticket }, Object.create(valid)]) {
    await assert.rejects(h.broker.exchange(body), errorIs(400, 'invalid_request'));
  }
  for (const value of ['', 'x'.repeat(42), 'x'.repeat(129), 'x'.repeat(42) + '+', 'x'.repeat(42) + '/', 'x'.repeat(42) + '\n']) {
    await assert.rejects(h.broker.exchange({ ...valid, code_verifier: value }), errorIs(400, 'invalid_verifier'));
  }
  const maliciousGetter = { ...valid };
  Object.defineProperty(maliciousGetter, 'code_verifier', { get() { assert.fail('getter must never execute'); } });
  await assert.rejects(h.broker.exchange(maliciousGetter), errorIs(400, 'invalid_request'));
  await h.broker.exchange({ ...valid, code_verifier: 'x'.repeat(39) + '._~-' });
  assert.equal(h.calls.exchange.length, 1);
});

test('ticket is consumed synchronously before upstream awaits; concurrent and repeated exchanges reject', async () => {
  const pending = deferred(), h = harness({ upstream: { exchangeCode: () => pending.promise } });
  const body = h.body(h.issue());
  const first = h.broker.exchange(body);
  await assert.rejects(h.broker.exchange(body), errorIs(409, 'ticket_unavailable'));
  assert.equal(h.calls.exchange.length, 1);
  pending.resolve(tokenResult); assert.equal(await first, tokenResult);
  await assert.rejects(h.broker.exchange(body), errorIs(409, 'ticket_unavailable'));
});

test('upstream failure or cancellation cannot resurrect a consumed ticket and error text is sanitized', async () => {
  for (const original of [new Error('synthetic-secret-in-upstream-error'), new DOMException('synthetic-secret', 'AbortError')]) {
    const h = harness({ upstream: { exchangeCode: async () => { throw original; } } });
    const body = h.body(h.issue('one-code'));
    await assert.rejects(h.broker.exchange(body), errorIs(502, 'upstream_failed'));
    await assert.rejects(h.broker.exchange(body), errorIs(409, 'ticket_unavailable'));
    assert.throws(() => h.issue('one-code'), errorIs(409, 'code_replayed'));
  }
});

test('expired tickets never call upstream; replay hashes survive at least the Figma code lifetime', async () => {
  const h = harness(), body = h.body(h.issue('same-code'));
  h.setNow(21_000);
  await assert.rejects(h.broker.exchange(body), errorIs(410, 'ticket_expired'));
  assert.equal(h.calls.exchange.length, 0);
  assert.throws(() => h.issue('same-code'), errorIs(409, 'code_replayed'));
  h.setNow(30_999);
  assert.throws(() => h.issue('same-code'), errorIs(409, 'code_replayed'));
  h.setNow(31_000);
  assert.ok(h.issue('same-code').searchParams.get('ticket'));
});

test('duplicate authorization code is rejected before and after successful consumption', async () => {
  const h = harness(), location = h.issue('same-code');
  assert.throws(() => h.issue('same-code', 'B'.repeat(43)), errorIs(409, 'code_replayed'));
  await h.broker.exchange(h.body(location));
  assert.throws(() => h.issue('same-code'), errorIs(409, 'code_replayed'));
  assert.equal(h.calls.exchange.length, 1);
});

test('ticket and replay caches are separately bounded without early replay eviction', async () => {
  const h = harness({ maxTickets: 1 }), first = h.issue('code1');
  assert.throws(() => h.issue('code2'), errorIs(429, 'broker_busy'));
  await h.broker.exchange(h.body(first));
  await h.broker.exchange(h.body(h.issue('code2')));
  assert.throws(() => h.issue('code3'), errorIs(429, 'broker_busy'));
  assert.throws(() => h.issue('code1'), errorIs(409, 'code_replayed'));
  h.setNow(31_000);
  assert.ok(h.issue('code3').searchParams.get('ticket'));
});

test('random generation failures and collisions fail closed without revealing raw errors', () => {
  const malformed = harness({ randomTicket: () => 'short' });
  assert.throws(() => malformed.issue(), errorIs(500, 'ticket_generation_failed'));
  const broken = harness({ randomTicket: () => { throw new Error('synthetic-sensitive-detail'); } });
  assert.throws(() => broken.issue(), errorIs(500, 'ticket_generation_failed'));
  let generated = 0;
  const collided = harness({ randomTicket: () => { generated++; return 'A'.repeat(43); } });
  collided.issue('first');
  assert.throws(() => collided.issue('second'), errorIs(500, 'ticket_generation_failed'));
  assert.equal(generated, 5);
});

test('same refresh token cannot race itself; different tokens may run concurrently and in-flight state clears', async () => {
  const pending = deferred(), h = harness({ upstream: { refreshToken: () => pending.promise } });
  const first = h.broker.refresh({ refresh_token: 'synthetic-one' });
  await assert.rejects(h.broker.refresh({ refresh_token: 'synthetic-one' }), errorIs(409, 'refresh_in_progress'));
  const second = h.broker.refresh({ refresh_token: 'synthetic-two' });
  assert.equal(h.calls.refresh.length, 2);
  pending.resolve(tokenResult); await Promise.all([first, second]);
  assert.equal(await h.broker.refresh({ refresh_token: 'synthetic-one' }), tokenResult);
  assert.equal(h.calls.refresh.length, 3);
});

test('refresh validates exact body and token before calling upstream', async () => {
  const h = harness();
  for (const body of [null, [], { refresh_token: 'synthetic', extra: 'forbidden' }, {}]) {
    await assert.rejects(h.broker.refresh(body), errorIs(400, 'invalid_request'));
  }
  for (const token of ['', ' ', 'synthetic with spaces', 'synthetic\nnewline', 'x'.repeat(4097), '非ASCII']) {
    await assert.rejects(h.broker.refresh({ refresh_token: token }), errorIs(400, 'invalid_refresh_token'));
  }
  assert.equal(h.calls.refresh.length, 0);
});

test('refresh failure clears in-flight guard and preserves only explicitly safe adapter errors', async () => {
  let attempt = 0;
  const h = harness({ upstream: { refreshToken: async () => {
    attempt++;
    if (attempt === 1) throw new Error('synthetic-sensitive-detail');
    if (attempt === 2) throw new BrokerError(401, 'authorization_expired');
    return tokenResult;
  } } });
  await assert.rejects(h.broker.refresh({ refresh_token: 'synthetic' }), errorIs(502, 'upstream_failed'));
  await assert.rejects(h.broker.refresh({ refresh_token: 'synthetic' }), errorIs(401, 'authorization_expired'));
  assert.equal(await h.broker.refresh({ refresh_token: 'synthetic' }), tokenResult);
});

test('global upstream limit covers refresh and exchange, consumes rejected tickets, and releases slots', async () => {
  const pending = deferred(), h = harness({ maxUpstream: 2, upstream: {
    exchangeCode: () => pending.promise, refreshToken: () => pending.promise,
  } });
  const first = h.broker.exchange(h.body(h.issue('first')));
  const second = h.broker.refresh({ refresh_token: 'synthetic-one' });
  const rejectedBody = h.body(h.issue('rejected'));
  await assert.rejects(h.broker.exchange(rejectedBody), errorIs(429, 'upstream_busy'));
  await assert.rejects(h.broker.refresh({ refresh_token: 'synthetic-two' }), errorIs(429, 'upstream_busy'));
  pending.resolve(tokenResult); await Promise.all([first, second]);
  await assert.rejects(h.broker.exchange(rejectedBody), errorIs(409, 'ticket_unavailable'));
  assert.equal(await h.broker.refresh({ refresh_token: 'synthetic-two' }), tokenResult);
  assert.equal(h.calls.exchange.length, 1); assert.equal(h.calls.refresh.length, 2);
});

test('configuration never reads client secret, and invalid tunables fail closed', () => {
  const guarded = { ...config };
  Object.defineProperty(guarded, 'clientSecret', { get() { assert.fail('Broker must not access app secret'); } });
  const upstream = { exchangeCode: async () => tokenResult, refreshToken: async () => tokenResult };
  assert.doesNotThrow(() => new Broker(guarded, { upstream }));
  for (const option of [{ maxTickets: 0 }, { maxTickets: 1.5 }, { ticketTTLms: 30_000 }, { maxUpstream: 0 }]) {
    assert.throws(() => new Broker(config, { upstream, ...option }), errorIs(500, 'invalid_configuration'));
  }
  assert.throws(() => new Broker({ ...config, redirectURI: 'http://insecure.test' }, { upstream }), errorIs(500, 'invalid_configuration'));
  const safe = new BrokerError(999, 'unsafe\nraw text');
  assert.equal(safe.status, 500); assert.equal(safe.message, 'internal_error');
});
