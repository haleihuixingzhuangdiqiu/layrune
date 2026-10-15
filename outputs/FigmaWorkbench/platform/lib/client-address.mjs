import { isIP } from 'node:net';

/**
 * Return one canonical IP literal or null. Do not trim or split untrusted input:
 * X-Forwarded-For lists, duplicate fields, endpoints, zone IDs and control
 * characters are not part of this single-proxy contract.
 */
export function normalizeIPAddress(value) {
  if (typeof value !== 'string' || value.length === 0 || value.length > 45 || /[%\s\x00-\x1f\x7f]/u.test(value)) return null;
  const family = isIP(value);
  if (family === 4) return value; // isIP rejects leading zeroes and legacy IPv4 forms.
  if (family !== 6) return null;

  // WHATWG host serialization lowercases hex and removes redundant zeroes.
  // Validation above prevents this URL construction from accepting a hostname,
  // credentials, port, IPv6 zone, or another address syntax.
  const canonical = new URL(`http://[${value}]/`).hostname.slice(1, -1);
  const mapped = /^::ffff:([0-9a-f]{1,4}):([0-9a-f]{1,4})$/.exec(canonical);
  if (mapped) {
    const high = parseInt(mapped[1], 16), low = parseInt(mapped[2], 16);
    // A mapped IPv4 peer and its ordinary IPv4 form must use the same bucket.
    return `${high >>> 8}.${high & 255}.${low >>> 8}.${low & 255}`;
  }
  return canonical;
}

/** Only the literal value "1" opts into the same-host Caddy deployment. */
export function loopbackProxyEnabled(environment = process.env) {
  return environment.LAYRUNE_TRUST_LOOPBACK_PROXY === '1';
}

/**
 * Rate-limit identity, not an authentication factor.
 *
 * Default: ignore all forwarding headers. Explicit trusted mode accepts a
 * single X-Forwarded-For only from the exact loopback peer 127.0.0.1 / ::1.
 * Caddy MUST overwrite that header with {http.request.remote.host}, and Node
 * MUST remain bound to loopback. Other proxies, containers and public CDN
 * headers are not trusted. A local process can impersonate a local proxy;
 * this mode assumes the server's local users/processes are trusted.
 *
 * Missing or malformed header data fails closed to the normalized socket IP.
 * A missing/invalid peer shares the "unknown" bucket, never a header bucket.
 */
export function getClientAddress(request, { trustLoopbackProxy = false } = {}) {
  const peer = normalizeIPAddress(request?.socket?.remoteAddress);
  if (trustLoopbackProxy !== true || (peer !== '127.0.0.1' && peer !== '::1')) return peer ?? 'unknown';
  return normalizeIPAddress(request?.headers?.['x-forwarded-for']) ?? peer;
}
