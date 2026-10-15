#!/usr/bin/env node
// Read-only source validation; fixtures and validation cache stay in this package.
import { readFileSync, existsSync, mkdirSync, writeFileSync } from 'node:fs';
import { resolve, dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { spawnSync } from 'node:child_process';
const root = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const outputs = resolve(root, '..');
const results = [];
function check(name, ok) { results.push({ name, status: ok ? 'passed' : 'failed' }); }
function run(name, command, args, options = {}) {
  const result = spawnSync(command, args, { cwd: root, encoding: 'utf8', timeout: 45000, ...options });
  check(name, result.status === 0);
  return result;
}
check('Node.js 24 or newer', Number(process.versions.node.split('.')[0]) >= 24);
for (const path of ['FigmaWorkbench/platform/server.mjs','FigmaWorkbench/broker/src/server.mjs','SigmanWebsite/dist/index.html']) {
  check(`source layout: ${path}`, existsSync(join(outputs, path)));
}
for (const unit of ['layrune-platform','layrune-broker']) {
  const text = readFileSync(join(root,'systemd',`${unit}.service`),'utf8');
  check(`${unit}: non-root and hardened`, /User=layrune-/.test(text) && text.includes('ProtectSystem=strict') && text.includes('LimitCORE=0'));
}
const env = readFileSync(join(root,'env/platform.env.example'),'utf8');
check('production simulation off and persistent directory', env.includes('FIGMAN_ENV=production') && env.includes('FIGMAN_ENABLE_SIMULATION=0') && env.includes('/var/lib/layrune-platform'));
const caddyTemplate = readFileSync(join(root,'Caddyfile.example'),'utf8');
check('static same-host proxy contract', /^LAYRUNE_TRUST_LOOPBACK_PROXY=1$/m.test(env) && /reverse_proxy 127\.0\.0\.1:4319 \{[\s\S]*?header_up X-Forwarded-For \{http\.request\.remote\.host\}/.test(caddyTemplate));
run('backup syntax', process.execPath, ['--check',join(root,'scripts/backup-sqlite.mjs')]);
run('synthetic online SQLite backup regression', process.execPath, ['--test',join(root,'scripts/backup-sqlite.test.mjs')]);
const caddy = process.env.LAYRUNE_CADDY_BINARY || join(root,'.validation-tools/caddy');
if (existsSync(caddy)) {
  const cache = join(root,'.validation-cache'); mkdirSync(cache,{recursive:true});
  run('Caddy template provisioning validation', caddy, ['validate','--config',join(root,'Caddyfile.example'),'--adapter','caddyfile'], { env: {...process.env, XDG_DATA_HOME:cache, XDG_CONFIG_HOME:cache} });
} else results.push({name:'Caddy template provisioning validation',status:'not_run',reason:'Caddy binary unavailable'});
results.push({name:'Ubuntu systemd, firewall, live TLS and real OAuth',status:'not_run',reason:'No Linux host or registered domain has been provisioned'});
const report = {checkedAt:new Date().toISOString(),node:process.version,scope:'Local checks only; not_run is not a pass and exit 0 is not deployment approval.',results};
writeFileSync(join(root,'validation.json'),JSON.stringify(report,null,2)+'\n');
console.log(JSON.stringify(report,null,2));
if (results.some(r=>r.status==='failed')) process.exitCode=1;
