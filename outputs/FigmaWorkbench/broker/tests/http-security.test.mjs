import test from 'node:test';
import assert from 'node:assert/strict';
import http from 'node:http';
import net from 'node:net';
import { once } from 'node:events';
import { spawn } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { Broker } from '../src/broker.mjs';
import { createBrokerServer } from '../src/server.mjs';

// Synthetic data only. All listeners bind an ephemeral 127.0.0.1 port; no external requests.
const config = Object.freeze({ clientId: 'synthetic-http-client', publicBaseURL: 'https://broker.example.test/desktop',
  redirectURI: 'https://broker.example.test/figma/callback', appKind: 'public' });
const state = 's'.repeat(43), verifier = 'v'.repeat(43);
const refreshPath = '/desktop/v1/oauth/figma/refresh', exchangePath = '/desktop/v1/oauth/figma/exchange';
const tokens = { access_token: 'synthetic-access', refresh_token: 'synthetic-refresh', token_type: 'Bearer', expires_in: 3600 };
const settings = { timeout: 8_000 };
const nextTurn = () => new Promise(resolve => setImmediate(resolve));
function deferred() { let resolve; const promise = new Promise(done => { resolve = done; }); return { promise, resolve }; }

async function fixture(t, options = {}) {
  const calls = { exchange: [], refresh: [] };
  const broker = new Broker(config, { upstream: {
    async exchangeCode(value) { calls.exchange.push(value); return options.exchange ? options.exchange(value) : tokens; },
    async refreshToken(value) { calls.refresh.push(value); return options.refresh ? options.refresh(value) : tokens; },
  } });
  const server = createBrokerServer({ config, broker });
  await new Promise((resolve, reject) => { server.once('error', reject); server.listen(0, '127.0.0.1', resolve); });
  t.after(() => new Promise(resolve => { server.close(resolve); server.closeAllConnections(); }));
  const port = server.address().port;
  return {
    server, port, broker, calls,
    async request(path, { method = 'GET', text, body, headers = {} } = {}) {
      const data = text === undefined ? (body === undefined ? undefined : Buffer.from(JSON.stringify(body))) : Buffer.from(text);
      return new Promise((resolve, reject) => {
        const req = http.request({ hostname: '127.0.0.1', port, path, method, agent: false, headers: {
          Host: 'broker.example.test', 'X-Forwarded-Proto': 'https',
          ...(data ? { 'Content-Type': 'application/json', 'Content-Length': data.length } : {}), ...headers,
        } }, res => {
          const chunks = []; res.on('data', chunk => chunks.push(chunk)); res.on('error', reject);
          res.on('end', () => resolve({ status: res.statusCode, headers: res.headers, body: Buffer.concat(chunks).toString() }));
        });
        req.on('error', reject); req.setTimeout(3000, () => req.destroy(new Error('synthetic_local_timeout'))); req.end(data);
      });
    },
    async issue(code = 'synthetic-http-code') {
      const result = await this.request(`/figma/callback?${new URLSearchParams({ code, state })}`);
      assert.equal(result.status, 303);
      const url = new URL(result.headers.location);
      return { ticket: url.searchParams.get('ticket'), state: url.searchParams.get('state'), code_verifier: verifier, redirect_uri: config.redirectURI };
    },
  };
}

function rawMessage(path, { method = 'POST', body = '{"refresh_token":"synthetic-refresh"}', headers = [], includeDefaultHost = true,
  includeDefaultProto = true, includeDefaultBodyHeaders = true } = {}) {
  const data = Buffer.isBuffer(body) ? body : Buffer.from(body);
  const values = [
    ...(includeDefaultHost ? ['Host: broker.example.test'] : []),
    ...(includeDefaultProto ? ['X-Forwarded-Proto: https'] : []),
    ...(includeDefaultBodyHeaders ? ['Content-Type: application/json', `Content-Length: ${data.length}`] : []),
    ...headers, 'Connection: close',
  ];
  return Buffer.concat([Buffer.from(`${method} ${path} HTTP/1.1\r\n${values.join('\r\n')}\r\n\r\n`), data]);
}

async function rawRequest(port, message) {
  return new Promise((resolve, reject) => {
    const chunks = [], socket = net.createConnection({ host: '127.0.0.1', port }, () => socket.write(message));
    socket.setTimeout(3000, () => socket.destroy(new Error('synthetic_local_timeout')));
    socket.on('error', reject); socket.on('data', chunk => chunks.push(chunk));
    socket.on('end', () => {
      const text = Buffer.concat(chunks).toString();
      const split = text.indexOf('\r\n\r\n'), head = text.slice(0, split).split('\r\n');
      const headers = Object.create(null);
      for (const line of head.slice(1)) { const at = line.indexOf(':'); if (at > 0) headers[line.slice(0, at).toLowerCase()] = line.slice(at + 1).trim(); }
      resolve({ status: Number(head[0]?.split(' ')[1]), headers, body: text.slice(split + 4) });
    });
  });
}

function safeHeaders(response) {
  assert.equal(response.headers['cache-control'], 'no-store');
  assert.equal(response.headers.pragma, 'no-cache');
  assert.equal(response.headers['referrer-policy'], 'no-referrer');
  assert.equal(response.headers['x-content-type-options'], 'nosniff');
  assert.equal(response.headers['content-security-policy'], "default-src 'none'; frame-ancestors 'none'");
  assert.equal(response.headers['set-cookie'], undefined);
  assert.equal(response.headers['access-control-allow-origin'], undefined);
}

test('HTTP requires exact proxy Host and HTTPS protocol; duplicate headers fail closed', settings, async t => {
  const context = await fixture(t);
  const cases = [
    // Node itself may reject missing Host before the request listener. The custom response
    // and raw parser-error path must still supply the same non-cacheable security headers.
    { includeDefaultHost: false }, { includeDefaultProto: false },
    { includeDefaultHost: false, headers: ['Host: attacker.example.test'] },
    { includeDefaultHost: false, headers: ['Host: broker.example.test.attacker.test'] },
    { includeDefaultProto: false, headers: ['X-Forwarded-Proto: http'] },
    { includeDefaultProto: false, headers: ['X-Forwarded-Proto: https,http'] },
    { headers: ['hOsT: broker.example.test'] }, { headers: ['x-forwarded-proto: https'] },
    { headers: ['Content-Type: application/json'] }, { headers: ['Content-Length: 37'] },
  ];
  for (const options of cases) {
    const response = await rawRequest(context.port, rawMessage(refreshPath, options));
    assert.equal(response.status, 400, JSON.stringify(options));
    safeHeaders(response);
  }
  assert.equal(context.calls.refresh.length, 0);
});

test('HTTP rejects Origin including empty or duplicate origins for native token endpoints', settings, async t => {
  const context = await fixture(t);
  for (const headers of [['Origin: https://attacker.example.test'], ['Origin: null'], ['Origin:'], ['Origin: https://one.test', 'Origin: https://two.test']]) {
    const response = await rawRequest(context.port, rawMessage(refreshPath, { headers }));
    assert.equal(response.status, 400); safeHeaders(response);
  }
  assert.equal(context.calls.refresh.length, 0);
});

test('HTTP JSON parser rejects unknown, nested, duplicate and unicode-escaped duplicate keys', settings, async t => {
  const context = await fixture(t);
  for (const text of [
    '{"refresh_token":"synthetic","extra":"unknown"}', '{"refresh_token":{"nested":"synthetic"}}',
    '{"refresh_token":"one","refresh_token":"two"}', String.raw`{"refresh_token":"one","\u0072efresh_token":"two"}`,
    '{"refresh_token":["synthetic"]}', '{"refresh_token":null}', '{"refresh_token":123}',
    '{"refresh_token":"synthetic",}', '{"__proto__":"synthetic","refresh_token":"synthetic"}',
    '[{"refresh_token":"synthetic"}]', 'true',
  ]) {
    const response = await context.request(refreshPath, { method: 'POST', text });
    assert.equal(response.status, 400, text); safeHeaders(response);
    assert.equal(JSON.parse(response.body).error, 'invalid_request');
  }
  assert.equal(context.calls.refresh.length, 0);
  const validEscaped = await context.request(refreshPath, { method: 'POST', text: String.raw`{"refresh_token":"synthetic\u002Drefresh"}` });
  assert.equal(validEscaped.status, 200); assert.deepEqual(context.calls.refresh, ['synthetic-refresh']); safeHeaders(validEscaped);
});

test('HTTP rejects oversized, compressed, chunked, incorrect media and malformed UTF-8 bodies before upstream', settings, async t => {
  const context = await fixture(t);
  const oversized = await context.request(refreshPath, { method: 'POST', body: { refresh_token: 'x'.repeat(17_000) } });
  assert.equal(oversized.status, 413); safeHeaders(oversized);
  for (const headers of [{ 'Content-Type': 'text/plain' }, { 'Content-Encoding': 'gzip' }]) {
    const response = await context.request(refreshPath, { method: 'POST', body: { refresh_token: 'synthetic' }, headers });
    assert.equal(response.status, 415); safeHeaders(response);
  }
  const chunked = await rawRequest(context.port, rawMessage(refreshPath, {
    includeDefaultBodyHeaders: false, headers: ['Content-Type: application/json', 'Transfer-Encoding: chunked'], body: '0\r\n\r\n',
  }));
  assert.equal(chunked.status, 400); safeHeaders(chunked);
  const missingLength = await rawRequest(context.port, rawMessage(refreshPath, { includeDefaultBodyHeaders: false, headers: ['Content-Type: application/json'], body: '' }));
  assert.equal(missingLength.status, 400); safeHeaders(missingLength);
  const badUTF8 = Buffer.concat([Buffer.from('{"refresh_token":"'), Buffer.from([0xff]), Buffer.from('"}')]);
  const invalid = await rawRequest(context.port, rawMessage(refreshPath, { body: badUTF8 }));
  assert.equal(invalid.status, 400); safeHeaders(invalid);
  assert.equal(context.calls.refresh.length, 0);
});

test('HTTP errors expose only stable safe codes and all responses carry restrictive headers', settings, async t => {
  const context = await fixture(t, { refresh: async () => { throw new Error('synthetic-sensitive-upstream-description'); } });
  const response = await context.request(refreshPath, { method: 'POST', body: { refresh_token: 'synthetic-secret' } });
  assert.equal(response.status, 502); safeHeaders(response);
  assert.deepEqual(JSON.parse(response.body), { error: 'upstream_failed' });
  assert.equal(JSON.stringify(response).includes('synthetic-secret'), false);
  assert.equal(JSON.stringify(response).includes('synthetic-sensitive'), false);
  const callback = await context.request(`/figma/callback?${new URLSearchParams({ code: 'synthetic-code', state })}`);
  assert.equal(callback.status, 303); safeHeaders(callback);
  assert.equal(callback.headers.location.includes('synthetic-code'), false);
  assert.equal(callback.body, '');
});

test('HTTP callback and token endpoints require exact paths and methods, without dot-segment aliases', settings, async t => {
  const context = await fixture(t);
  const query = new URLSearchParams({ code: 'synthetic-route-code', state });
  for (const path of ['/figma/callback/', '/figma/%63allback', '/other/../figma/callback', '/other/%2e%2e/figma/callback', '/other/%2E%2E/figma/callback']) {
    const response = await rawRequest(context.port, rawMessage(`${path}?${query}`, { method: 'GET', body: '', includeDefaultBodyHeaders: false }));
    assert.ok([400, 404].includes(response.status), `${path} unexpectedly returned ${response.status}`);
  }
  for (const path of ['/other/../desktop/v1/oauth/figma/refresh', '/desktop/v1/oauth/figma/refresh/', '/desktop/v1/oauth/figma/refresh?tracking=value']) {
    const response = await rawRequest(context.port, rawMessage(path));
    assert.ok([400, 404].includes(response.status), `${path} unexpectedly returned ${response.status}`);
  }
  const postCallback = await context.request(`/figma/callback?${query}`, { method: 'POST', body: {} });
  assert.equal(postCallback.status, 405); safeHeaders(postCallback);
  const getRefresh = await context.request(refreshPath);
  assert.equal(getRefresh.status, 405); safeHeaders(getRefresh);
  const headExchange = await context.request(exchangePath, { method: 'HEAD' });
  assert.equal(headExchange.status, 405); safeHeaders(headExchange);
  assert.equal(context.calls.refresh.length, 0); assert.equal(context.calls.exchange.length, 0);
});

test('HTTP client disconnect before complete body never exchanges or consumes a ticket', settings, async t => {
  const context = await fixture(t), body = await context.issue('synthetic-incomplete-code');
  const encoded = JSON.stringify(body);
  const socket = net.createConnection({ host: '127.0.0.1', port: context.port });
  socket.on('error', () => {}); await once(socket, 'connect');
  const requestStarted = once(context.server, 'request');
  socket.write(`POST ${exchangePath} HTTP/1.1\r\nHost: broker.example.test\r\nX-Forwarded-Proto: https\r\nContent-Type: application/json\r\nContent-Length: ${Buffer.byteLength(encoded)}\r\n\r\n${encoded.slice(0, -1)}`);
  const [incoming] = await requestStarted;
  const aborted = once(incoming, 'aborted');
  socket.destroy(); await once(socket, 'close'); await aborted;
  await nextTurn(); await nextTurn();
  assert.equal(context.calls.exchange.length, 0);
  const response = await context.request(exchangePath, { method: 'POST', body });
  assert.equal(response.status, 200); assert.equal(context.calls.exchange.length, 1);
});

test('HTTP client disconnect after dispatch never restores a ticket or repeats an upstream exchange', settings, async t => {
  const dispatched = deferred(), release = deferred();
  const context = await fixture(t, { exchange: async () => { dispatched.resolve(); return release.promise; } });
  const body = await context.issue('synthetic-dispatched-code'), encoded = JSON.stringify(body);
  const socket = net.createConnection({ host: '127.0.0.1', port: context.port });
  socket.on('error', () => {}); await once(socket, 'connect');
  socket.write(rawMessage(exchangePath, { body: encoded }));
  await dispatched.promise;
  socket.destroy(); await once(socket, 'close');
  release.resolve(tokens); await nextTurn(); await nextTurn();
  const replay = await context.request(exchangePath, { method: 'POST', body });
  assert.equal(replay.status, 409); safeHeaders(replay);
  assert.deepEqual(JSON.parse(replay.body), { error: 'ticket_unavailable' });
  assert.equal(context.calls.exchange.length, 1);
});

test('actual Node entry point starts only a synthetic local service, answers health, and exits on SIGTERM', settings, async t => {
  const reserved = net.createServer();
  await new Promise((resolve, reject) => { reserved.once('error', reject); reserved.listen(0, '127.0.0.1', resolve); });
  const port = reserved.address().port;
  await new Promise(resolve => reserved.close(resolve));
  const secret = 'synthetic-http-entrypoint-secret';
  const child = spawn(process.execPath, [fileURLToPath(new URL('../src/server.mjs', import.meta.url))], {
    stdio: ['ignore', 'pipe', 'pipe'],
    env: { FIGMAN_FIGMA_CLIENT_ID: 'synthetic-cli-client', FIGMAN_FIGMA_CLIENT_SECRET: secret,
      FIGMAN_OAUTH_APP_KIND: 'public', FIGMAN_OAUTH_BROKER_BASE_URL: 'https://broker.example.test',
      FIGMAN_OAUTH_REDIRECT_URL: 'https://broker.example.test/figma/callback', FIGMAN_BROKER_PORT: String(port) },
  });
  let output = '', errors = '';
  const exited = once(child, 'exit');
  t.after(async () => {
    if (child.exitCode === null && child.signalCode === null) {
      child.kill('SIGTERM');
      const force = setTimeout(() => child.kill('SIGKILL'), 1500); force.unref();
      await exited; clearTimeout(force);
    }
  });
  child.stderr.on('data', chunk => { errors += chunk.toString(); });
  await new Promise((resolve, reject) => {
    const timeout = setTimeout(() => reject(new Error('synthetic_listener_did_not_start')), 3000);
    child.once('error', error => { clearTimeout(timeout); reject(error); });
    child.once('exit', () => { clearTimeout(timeout); reject(new Error('synthetic_listener_exited_early')); });
    child.stdout.on('data', chunk => {
      output += chunk.toString();
      if (output.includes(`Figman OAuth Broker listening on 127.0.0.1:${port}`)) { clearTimeout(timeout); resolve(); }
    });
  });
  const response = await rawRequest(port, rawMessage('/healthz', { method: 'GET', body: '', includeDefaultBodyHeaders: false,
    includeDefaultHost: false, includeDefaultProto: false, headers: [`Host: 127.0.0.1:${port}`] }));
  assert.equal(response.status, 200); safeHeaders(response);
  assert.deepEqual(JSON.parse(response.body), { status: 'ok' });
  child.kill('SIGTERM');
  const [code, signal] = await exited;
  assert.equal(code, 0); assert.equal(signal, null);
  assert.equal(output.includes(secret), false); assert.equal(errors.includes(secret), false);
  assert.equal(errors, '');
});
