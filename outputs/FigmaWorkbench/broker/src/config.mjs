import { inspect } from 'node:util';
import { isIP } from 'node:net';
import { BrokerError } from './broker.mjs';

const invalid = () => { throw new BrokerError(500, 'invalid_configuration'); };

function publicHTTPS(value) {
  if (typeof value !== 'string' || value.length > 2048 || !value.length
      || /[\s\\%\x00-\x1f\x7f]/.test(value) || /(?:^|\/)\.{1,2}(?:\/|$)/.test(value)) invalid();
  let url;
  try { url = new URL(value); } catch { invalid(); }
  if (!value.startsWith('https://') || url.protocol !== 'https:' || url.username || url.password
      || url.search || url.hash || value.includes('?') || value.includes('#')
      || url.port || !url.hostname.includes('.') || isIP(url.hostname)
      || url.hostname.endsWith('.localhost') || url.hostname.endsWith('.local')
      || url.pathname.includes('//')) invalid();
  return url;
}

/** Environment is the sole source of the server secret; no CLI arguments or config files. */
export function loadConfig(env = process.env) {
  const clientId = env.FIGMAN_FIGMA_CLIENT_ID;
  const secret = env.FIGMAN_FIGMA_CLIENT_SECRET;
  const appKind = env.FIGMAN_OAUTH_APP_KIND;
  if (typeof clientId !== 'string' || !/^[A-Za-z0-9_-]{1,256}$/.test(clientId)
      || typeof secret !== 'string' || !/^[\x21-\x7e]{1,4096}$/.test(secret)
      || !['public', 'private'].includes(appKind)) invalid();
  const publicBaseURL = env.FIGMAN_OAUTH_BROKER_BASE_URL;
  const redirectURI = env.FIGMAN_OAUTH_REDIRECT_URL;
  const base = publicHTTPS(publicBaseURL), redirect = publicHTTPS(redirectURI);
  if (base.origin !== redirect.origin) invalid();
  const portString = env.FIGMAN_BROKER_PORT ?? '8787';
  if (typeof portString !== 'string' || !/^[1-9][0-9]{0,4}$/.test(portString)) invalid();
  const port = Number(portString);
  if (port > 65535) invalid();
  const prefix = base.pathname.replace(/\/$/, '');
  const paths = [redirect.pathname, `${prefix}/v1/oauth/figma/exchange`, `${prefix}/v1/oauth/figma/refresh`, '/healthz'];
  if (new Set(paths).size !== paths.length) invalid();
  const config = { clientId, publicBaseURL, redirectURI, appKind, port };
  // Defense against incidental inspection/JSON logging. The transport reads the property
  // directly, but it never appears in object enumeration or the custom inspect output.
  Object.defineProperty(config, 'clientSecret', { value: secret, enumerable: false });
  Object.defineProperty(config, inspect.custom, { value: () => '[FigmanBrokerConfig: redacted]' });
  return Object.freeze(config);
}
