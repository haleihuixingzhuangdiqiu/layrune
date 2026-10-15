import http from 'node:http';
import { pathToFileURL } from 'node:url';
import { Broker, BrokerError } from './broker.mjs';
import { loadConfig } from './config.mjs';
import { createFigmaUpstream } from './upstream.mjs';

const MAX_BODY = 16 * 1024;
const fail = (status, code) => { throw new BrokerError(status, code); };
const jsonString = '"(?:[^"\\\\\\x00-\\x1f]|\\\\(?:["\\\\/bfnrt]|u[0-9a-fA-F]{4}))*"';
const pair = new RegExp(`[ \\t\\r\\n]*(${jsonString})[ \\t\\r\\n]*:[ \\t\\r\\n]*(${jsonString})[ \\t\\r\\n]*`, 'y');

/** Only flat string dictionaries are part of the wire protocol. Reject duplicate keys. */
export function parseRequestBody(text) {
  if (typeof text !== 'string') fail(400, 'invalid_request');
  const input = text.replace(/^[ \t\r\n]+|[ \t\r\n]+$/g, '');
  if (!input.startsWith('{') || !input.endsWith('}')) fail(400, 'invalid_request');
  const result = Object.create(null), inner = input.slice(1, -1);
  if (!inner.replace(/[ \t\r\n]/g, '')) return result;
  let offset = 0;
  while (offset < inner.length) {
    pair.lastIndex = offset;
    const match = pair.exec(inner);
    if (!match || match.index !== offset) fail(400, 'invalid_request');
    let key, value;
    try { key = JSON.parse(match[1]); value = JSON.parse(match[2]); } catch { fail(400, 'invalid_request'); }
    if (Object.hasOwn(result, key)) fail(400, 'invalid_request');
    result[key] = value;
    offset = pair.lastIndex;
    if (offset === inner.length) return result;
    if (inner[offset] !== ',') fail(400, 'invalid_request');
    offset++;
    if (offset === inner.length) fail(400, 'invalid_request');
  }
  return result;
}

function header(req, name) {
  const matches = [];
  for (let i = 0; i < req.rawHeaders.length; i += 2) {
    if (req.rawHeaders[i].toLowerCase() === name) matches.push(req.rawHeaders[i + 1]);
  }
  if (matches.length > 1) fail(400, 'invalid_headers');
  return matches[0];
}

async function readBody(req) {
  const length = header(req, 'content-length');
  if (header(req, 'transfer-encoding') !== undefined || length === undefined || !/^\d+$/.test(length)) fail(400, 'invalid_headers');
  if (Number(length) > MAX_BODY) fail(413, 'request_too_large');
  if (!/^application\/json(?:\s*;\s*charset=utf-8)?$/i.test(header(req, 'content-type') ?? '')) fail(415, 'unsupported_media_type');
  if (header(req, 'content-encoding') !== undefined) fail(415, 'unsupported_media_type');
  let bytes = 0;
  const chunks = [];
  try {
    for await (const chunk of req) {
      bytes += chunk.length;
      if (bytes > MAX_BODY) fail(413, 'request_too_large');
      chunks.push(chunk);
    }
  } catch (error) {
    if (error instanceof BrokerError) throw error;
    fail(400, 'invalid_request');
  }
  if (!req.complete || req.aborted || bytes !== Number(length)) fail(400, 'invalid_request');
  try { return parseRequestBody(new TextDecoder('utf-8', { fatal: true }).decode(Buffer.concat(chunks))); }
  catch (error) { if (error instanceof BrokerError) throw error; fail(400, 'invalid_request'); }
}

function secureHeaders(res) {
  res.setHeader('Cache-Control', 'no-store');
  res.setHeader('Pragma', 'no-cache');
  res.setHeader('Referrer-Policy', 'no-referrer');
  res.setHeader('X-Content-Type-Options', 'nosniff');
  res.setHeader('Content-Security-Policy', "default-src 'none'; frame-ancestors 'none'");
}

class NoStoreResponse extends http.ServerResponse {
  constructor(...args) {
    super(...args);
    // Node can reject a missing Host or invalid Expect before the request listener.
    // Apply these headers at response construction so those paths also fail safely.
    secureHeaders(this);
  }
}

function json(res, status, value) {
  if (res.destroyed || res.writableEnded) return;
  const data = JSON.stringify(value);
  res.writeHead(status, { 'Content-Type': 'application/json; charset=utf-8', 'Content-Length': Buffer.byteLength(data) });
  res.end(data);
}

export function createBrokerServer({ config, broker }) {
  const base = new URL(config.publicBaseURL);
  const prefix = base.pathname.replace(/\/$/, '');
  const callbackPath = new URL(config.redirectURI).pathname;
  const exchangePath = `${prefix}/v1/oauth/figma/exchange`, refreshPath = `${prefix}/v1/oauth/figma/refresh`;
  const server = http.createServer({
    ServerResponse: NoStoreResponse,
    maxHeaderSize: 8192, headersTimeout: 5000, requestTimeout: 15000,
    keepAliveTimeout: 1000, connectionsCheckingInterval: 1000,
  }, async (req, res) => {
    try {
      if (!req.url || req.url.length > 8192 || !req.url.startsWith('/') || req.url.startsWith('//')
          || /[\x00-\x20\x7f\\#]/.test(req.url)) fail(400, 'invalid_request');
      const url = new URL(req.url, base.origin);
      if (req.url.split('?')[0] !== url.pathname || url.pathname.includes('%')) fail(400, 'invalid_request');
      if (url.pathname === '/healthz' && !url.search && req.method === 'GET') {
        json(res, 200, { status: 'ok' }); return;
      }
      // The only listener is loopback; a trusted local HTTPS edge must overwrite these
      // headers. Never derive redirect destinations or upstream endpoints from requests.
      if (header(req, 'host')?.toLowerCase() !== base.host.toLowerCase()
          || header(req, 'x-forwarded-proto') !== 'https') fail(400, 'invalid_proxy_headers');
      if (url.pathname === callbackPath) {
        if (req.method !== 'GET') fail(405, 'method_not_allowed');
        const { location } = broker.callback(url.searchParams);
        // Fixed deep link plus opaque ticket/state; never put the Figma code in Location.
        res.writeHead(303, { Location: location, 'Content-Length': 0 }); res.end(); return;
      }
      if (![exchangePath, refreshPath].includes(url.pathname)) fail(404, 'not_found');
      if (req.method !== 'POST') fail(405, 'method_not_allowed');
      if (url.search || header(req, 'origin') !== undefined) fail(400, 'invalid_request');
      const body = await readBody(req);
      if (req.aborted || res.destroyed) return;
      const tokens = url.pathname === exchangePath ? await broker.exchange(body) : await broker.refresh(body);
      // Disconnects after dispatch do not restore a consumed ticket or retry an exchange.
      json(res, 200, tokens);
    } catch (error) {
      if (res.destroyed || res.writableEnded) return;
      const safe = error instanceof BrokerError ? error : new BrokerError(500, 'internal_error');
      // Closing also prevents rejected/unread bodies from being reused on this connection.
      res.setHeader('Connection', 'close');
      json(res, safe.status, { error: safe.code });
    }
  });
  server.maxConnections = 128;
  server.maxRequestsPerSocket = 16;
  server.setTimeout(15000, socket => socket.destroy());
  server.on('clientError', (_error, socket) => {
    if (!socket.writable) return;
    socket.end("HTTP/1.1 400 Bad Request\r\nConnection: close\r\nContent-Length: 0\r\nCache-Control: no-store\r\nPragma: no-cache\r\nReferrer-Policy: no-referrer\r\nX-Content-Type-Options: nosniff\r\nContent-Security-Policy: default-src 'none'; frame-ancestors 'none'\r\n\r\n");
  });
  return server;
}

export function startBroker(env = process.env) {
  const config = loadConfig(env);
  const broker = new Broker(config, { upstream: createFigmaUpstream(config) });
  const server = createBrokerServer({ config, broker });
  server.on('error', () => {
    process.stderr.write('Figman OAuth Broker: listener_failed\n');
    process.exitCode = 1;
  });
  server.listen(config.port, '127.0.0.1', () => {
    process.stdout.write(`Figman OAuth Broker listening on 127.0.0.1:${config.port}\n`);
  });
  return server;
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  try {
    const server = startBroker();
    const stop = () => {
      server.close();
      setTimeout(() => server.closeAllConnections(), 1000).unref();
    };
    process.once('SIGTERM', stop); process.once('SIGINT', stop);
  } catch {
    process.stderr.write('Figman OAuth Broker: invalid_configuration\n');
    process.exitCode = 1;
  }
}
