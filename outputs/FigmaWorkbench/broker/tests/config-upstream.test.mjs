import test from 'node:test';
import assert from 'node:assert/strict';
import { inspect } from 'node:util';
import { EventEmitter } from 'node:events';
import { PassThrough } from 'node:stream';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { loadConfig } from '../src/config.mjs';
import { createFigmaUpstream, validateTokenResponse } from '../src/upstream.mjs';
import { parseRequestBody } from '../src/server.mjs';

const env = {
  FIGMAN_FIGMA_CLIENT_ID: 'synthetic-client',
  FIGMAN_FIGMA_CLIENT_SECRET: 'synthetic-secret-ONLY',
  FIGMAN_OAUTH_BROKER_BASE_URL: 'https://broker.example/api/',
  FIGMAN_OAUTH_REDIRECT_URL: 'https://broker.example/oauth/callback',
  FIGMAN_OAUTH_APP_KIND: 'public',
};
const tokens = { access_token: 'synthetic-access', refresh_token: 'synthetic-refresh', token_type: 'Bearer', expires_in: 3600 };
const configError = error => error.code === 'invalid_configuration' && !error.message.includes('synthetic-secret');

test('configuration is complete, same-origin HTTPS, frozen and secret-redacted', () => {
  const config = loadConfig(env);
  assert.equal(config.port, 8787);
  assert.equal(config.clientSecret, env.FIGMAN_FIGMA_CLIENT_SECRET);
  assert.ok(Object.isFrozen(config));
  for (const output of [JSON.stringify(config), inspect(config)]) assert.ok(!output.includes(env.FIGMAN_FIGMA_CLIENT_SECRET));
  assert.equal(loadConfig({ ...env, FIGMAN_BROKER_PORT: '65535', FIGMAN_OAUTH_APP_KIND: 'private' }).port, 65535);
  assert.equal(loadConfig({ ...env, FIGMAN_OAUTH_BROKER_BASE_URL: 'https://broker.example:443/' }).clientId, 'synthetic-client');
});

test('missing configuration and malformed identifiers/ports fail without echoing input', () => {
  for (const key of Object.keys(env)) {
    const missing = { ...env }; delete missing[key];
    assert.throws(() => loadConfig(missing), configError, key);
  }
  for (const [key, values] of [
    ['FIGMAN_FIGMA_CLIENT_ID', ['', 'id:secret', ' x', 'x'.repeat(257)]],
    ['FIGMAN_FIGMA_CLIENT_SECRET', ['', 'secret\n', 'secret space', 'x'.repeat(4097)]],
    ['FIGMAN_OAUTH_APP_KIND', ['Public', '', 'other']],
    ['FIGMAN_BROKER_PORT', ['0', '1.5', '-1', '65536', ' 8787', '08787']],
  ]) for (const value of values) assert.throws(() => loadConfig({ ...env, [key]: value }), configError);
});

test('configuration rejects insecure URLs, ambiguous paths, cross-origin callbacks and route collisions', () => {
  for (const url of [
    'http://broker.example', 'https://localhost', 'https://127.0.0.1', 'https://host.local',
    'https://broker.example:8443', 'https://user:pass@broker.example', 'https://broker.example/a?x=1',
    'https://broker.example/#fragment', 'https://broker.example/?', 'https://broker.example/#',
    'https://broker.example/a/../b', 'https://broker.example/a/./b', 'https://broker.example/%2e',
    'https://broker.example/a\\b', 'https://broker.example//a', 'https://broker.example/a b',
  ]) assert.throws(() => loadConfig({ ...env, FIGMAN_OAUTH_BROKER_BASE_URL: url }), configError, url);
  assert.throws(() => loadConfig({ ...env, FIGMAN_OAUTH_REDIRECT_URL: 'https://another.example/callback' }), configError);
  for (const path of ['/healthz', '/api/v1/oauth/figma/exchange', '/api/v1/oauth/figma/refresh']) {
    assert.throws(() => loadConfig({ ...env, FIGMAN_OAUTH_REDIRECT_URL: `https://broker.example${path}` }), configError);
  }
});

test('CLI with missing configuration fails closed before listening and never prints a secret', () => {
  const result = spawnSync(process.execPath, [fileURLToPath(new URL('../src/server.mjs', import.meta.url))], {
    env: { FIGMAN_FIGMA_CLIENT_SECRET: env.FIGMAN_FIGMA_CLIENT_SECRET }, encoding: 'utf8', timeout: 3000,
  });
  assert.equal(result.status, 1);
  assert.equal(result.stdout, '');
  assert.equal(result.stderr, 'Figman OAuth Broker: invalid_configuration\n');
});

function fakeRequest({ status = 200, mime = 'application/json', body = JSON.stringify(tokens), length, error, neverEnd = false } = {}) {
  const calls = [];
  function request(url, options, callback) {
    const req = new EventEmitter();
    req.destroyed = false;
    req.destroy = () => { req.destroyed = true; };
    req.end = form => {
      calls.push({ url: url.href, options, form, req });
      queueMicrotask(() => {
        if (error) { req.emit('error', new Error(error)); return; }
        const response = new PassThrough();
        response.statusCode = status;
        response.headers = { 'content-type': mime };
        if (length !== undefined) response.headers['content-length'] = length;
        callback(response);
        if (!response.destroyed && !neverEnd) response.end(body);
      });
    };
    return req;
  }
  return { request, calls };
}

test('exchange uses fixed Figma endpoint, Basic server secret and exact PKCE form', async () => {
  const fake = fakeRequest();
  const upstream = createFigmaUpstream(loadConfig(env), fake);
  const result = await upstream.exchangeCode({ code: 'synthetic-code', codeVerifier: 'a'.repeat(43) });
  assert.equal(fake.calls.length, 1);
  const call = fake.calls[0];
  assert.equal(call.url, 'https://api.figma.com/v1/oauth/token');
  assert.equal(call.options.method, 'POST');
  assert.equal(call.options.rejectUnauthorized, true);
  assert.equal(call.options.agent.keepAlive, false);
  assert.equal(call.options.agent.options.rejectUnauthorized, true);
  assert.equal(call.options.headers.Authorization, `Basic ${Buffer.from('synthetic-client:synthetic-secret-ONLY').toString('base64')}`);
  assert.deepEqual(Object.fromEntries(new URLSearchParams(call.form)), {
    code: 'synthetic-code', code_verifier: 'a'.repeat(43), redirect_uri: env.FIGMAN_OAUTH_REDIRECT_URL,
    grant_type: 'authorization_code',
  });
  assert.deepEqual(result, { ...tokens, token_type: 'bearer' });
  assert.ok(!JSON.stringify(result).includes('synthetic-secret'));
});

test('refresh uses fixed endpoint and whitelist; omitted token is not invented', async () => {
  const fake = fakeRequest({ body: JSON.stringify({ access_token: 'new-access', token_type: 'bearer', expires_in: 10, unrelated: 'ignored' }) });
  const upstream = createFigmaUpstream(loadConfig(env), fake);
  assert.deepEqual(await upstream.refreshToken('synthetic-refresh'), { access_token: 'new-access', token_type: 'bearer', expires_in: 10 });
  assert.equal(fake.calls[0].url, 'https://api.figma.com/v1/oauth/refresh');
  assert.deepEqual(Object.fromEntries(new URLSearchParams(fake.calls[0].form)), { refresh_token: 'synthetic-refresh' });
});

test('redirects, unauthorized, rate limits, server failures and raw errors are sanitized without retries', async () => {
  for (const [status, expectedStatus, code] of [
    [302, 502, 'upstream_failed'], [401, 401, 'upstream_unauthorized'], [403, 401, 'upstream_unauthorized'],
    [429, 429, 'upstream_rate_limited'], [500, 502, 'upstream_failed'],
  ]) {
    const fake = fakeRequest({ status, body: 'secret-upstream-body' });
    await assert.rejects(createFigmaUpstream(loadConfig(env), fake).refreshToken('synthetic-refresh'),
      error => error.status === expectedStatus && error.message === code);
    assert.equal(fake.calls.length, 1);
    assert.ok(fake.calls[0].req.destroyed);
  }
  const fake = fakeRequest({ error: 'secret-upstream-stack' });
  await assert.rejects(createFigmaUpstream(loadConfig(env), fake).refreshToken('synthetic-refresh'), { message: 'upstream_failed' });
});

test('upstream strictly caps size, MIME, UTF-8 and JSON before returning token material', async () => {
  for (const [options, expected] of [
    [{ length: '65537' }, 'invalid_upstream_response'],
    [{ body: ' '.repeat(65537) }, 'upstream_response_too_large'],
    [{ mime: 'text/html' }, 'invalid_upstream_response'],
    [{ body: '{"access_token":' }, 'invalid_upstream_response'],
    [{ body: Buffer.from([0xff]) }, 'invalid_upstream_response'],
  ]) {
    await assert.rejects(createFigmaUpstream(loadConfig(env), fakeRequest(options)).refreshToken('synthetic-refresh'), { message: expected });
  }
});

test('one bounded timeout destroys upstream work and never retries', async () => {
  const fake = fakeRequest({ neverEnd: true });
  const keepAlive = setTimeout(() => {}, 1000);
  try {
    await assert.rejects(createFigmaUpstream(loadConfig(env), { ...fake, timeoutMs: 10 }).refreshToken('synthetic-refresh'),
      error => error.status === 504 && error.code === 'upstream_timeout');
    assert.equal(fake.calls.length, 1);
    assert.ok(fake.calls[0].req.destroyed);
  } finally { clearTimeout(keepAlive); }
});

test('token decoder rejects missing refresh on exchange and invalid token/expiry boundaries', () => {
  for (const value of [
    null, [], {}, { ...tokens, access_token: '' }, { ...tokens, access_token: 'bad token' },
    { ...tokens, access_token: 'x'.repeat(4097) }, { ...tokens, token_type: 'basic' },
    { ...tokens, refresh_token: undefined }, { ...tokens, refresh_token: null },
    { ...tokens, expires_in: 0 }, { ...tokens, expires_in: '3600' }, { ...tokens, expires_in: Infinity },
    { ...tokens, expires_in: 366 * 86400 + 1 },
  ]) assert.throws(() => validateTokenResponse(value), { code: 'invalid_upstream_response' });
  const omitted = { ...tokens }; delete omitted.refresh_token;
  assert.throws(() => validateTokenResponse(omitted), { code: 'invalid_upstream_response' });
  assert.deepEqual(validateTokenResponse(omitted, true), { access_token: tokens.access_token, token_type: 'bearer', expires_in: 3600 });
  assert.equal(validateTokenResponse({ ...tokens, access_token: 'x'.repeat(4096) }).access_token.length, 4096);
});

test('flat JSON parser rejects duplicate decoded keys and non-JSON whitespace/types', () => {
  assert.deepEqual({ ...parseRequestBody(' \n { "a": "b", "escaped":"\\\"\\\\" }\r\n') }, { a: 'b', escaped: '"\\' });
  for (const body of ['{"a":"1","a":"2"}', '{"a":"1","\\u0061":"2"}', '{"a":1}', '{"a":null}',
    '{"a":{}}', '{"a":[]}', '[]', '{"a":"b",}', '{"a":"b"} trailing', '\u00a0{}', '{\u00a0}', '{"a":"b",\u00a0"c":"d"}']) {
    assert.throws(() => parseRequestBody(body), { code: 'invalid_request' }, body);
  }
});
