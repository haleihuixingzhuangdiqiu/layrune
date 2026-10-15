import https from 'node:https';
import { BrokerError } from './broker.mjs';

const MAX_RESPONSE = 64 * 1024;
const token = value => typeof value === 'string' && /^[\x21-\x7e]{1,4096}$/.test(value);
const failure = (status = 502, code = 'upstream_failed') => new BrokerError(status, code);

export function validateTokenResponse(value, refresh = false) {
  if (!value || typeof value !== 'object' || Array.isArray(value)
      || !token(value.access_token) || typeof value.token_type !== 'string'
      || value.token_type.toLowerCase() !== 'bearer' || typeof value.expires_in !== 'number'
      || !Number.isFinite(value.expires_in) || value.expires_in <= 0 || value.expires_in > 366 * 86400
      || (!refresh && !token(value.refresh_token))
      || (Object.hasOwn(value, 'refresh_token') && !token(value.refresh_token))) {
    throw failure(502, 'invalid_upstream_response');
  }
  const result = { access_token: value.access_token, token_type: 'bearer', expires_in: value.expires_in };
  if (Object.hasOwn(value, 'refresh_token')) result.refresh_token = value.refresh_token;
  return result;
}

/** Fixed upstream only. request is an in-process synthetic test seam, never configuration. */
export function createFigmaUpstream(config, { request = https.request, timeoutMs = 10_000 } = {}) {
  if (!config || typeof config.clientId !== 'string' || typeof config.clientSecret !== 'string'
      || typeof config.redirectURI !== 'string' || !Number.isInteger(timeoutMs) || timeoutMs < 1 || timeoutMs > 10_000) {
    throw failure(500, 'invalid_configuration');
  }
  const authorization = `Basic ${Buffer.from(`${config.clientId}:${config.clientSecret}`, 'utf8').toString('base64')}`;
  const agent = new https.Agent({ keepAlive: false, maxSockets: 8, rejectUnauthorized: true });
  function send(route, form, refresh) {
    return new Promise((resolve, reject) => {
      let settled = false, req, response, timer;
      const finish = (error, value) => {
        if (settled) return;
        settled = true;
        clearTimeout(timer);
        if (error) {
          // Destroy sockets without passing an error containing upstream material.
          req?.destroy(); response?.destroy(); reject(error);
        } else resolve(value);
      };
      const body = new URLSearchParams(form).toString();
      timer = setTimeout(() => finish(failure(504, 'upstream_timeout')), timeoutMs);
      timer.unref?.();
      try {
        req = request(new URL(`https://api.figma.com/v1/oauth/${route}`), {
          method: 'POST',
          agent,
          rejectUnauthorized: true,
          // Do not inherit a caller-controlled endpoint, agent, proxy, or TLS options.
          headers: {
            Authorization: authorization,
            'Content-Type': 'application/x-www-form-urlencoded',
            Accept: 'application/json',
            'Content-Length': Buffer.byteLength(body),
          },
        }, res => {
          response = res;
          res.on('error', () => finish(failure()));
          if (settled) { res.destroy(); return; }
          const status = res.statusCode;
          if (status !== 200) {
            if (status === 401 || status === 403) finish(failure(401, 'upstream_unauthorized'));
            else if (status === 429) finish(failure(429, 'upstream_rate_limited'));
            else finish(failure());
            return;
          }
          const mime = res.headers['content-type'];
          const length = res.headers['content-length'];
          if (typeof mime !== 'string' || !/^application\/json(?:\s*;|$)/i.test(mime)
              || (length !== undefined && (!/^\d+$/.test(length) || Number(length) > MAX_RESPONSE))) {
            finish(failure(502, 'invalid_upstream_response')); return;
          }
          let bytes = 0;
          const chunks = [];
          res.on('data', chunk => {
            if (settled) return;
            const buffer = Buffer.isBuffer(chunk) ? chunk : Buffer.from(chunk);
            bytes += buffer.length;
            if (bytes > MAX_RESPONSE) { finish(failure(502, 'upstream_response_too_large')); return; }
            chunks.push(buffer);
          });
          res.on('aborted', () => finish(failure()));
          res.on('end', () => {
            if (settled) return;
            try {
              const text = new TextDecoder('utf-8', { fatal: true }).decode(Buffer.concat(chunks));
              finish(null, validateTokenResponse(JSON.parse(text), refresh));
            } catch { finish(failure(502, 'invalid_upstream_response')); }
          });
        });
        req.on('error', () => finish(failure()));
        req.end(body);
      } catch { finish(failure()); }
    });
  }
  return Object.freeze({
    exchangeCode: ({ code, codeVerifier }) => send('token', {
      code, code_verifier: codeVerifier, redirect_uri: config.redirectURI, grant_type: 'authorization_code',
    }, false),
    refreshToken: refreshToken => send('refresh', { refresh_token: refreshToken }, true),
  });
}
