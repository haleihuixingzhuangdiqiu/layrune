import test from 'node:test';
import assert from 'node:assert/strict';
import http from 'node:http';
import { mkdtemp, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { createPlatform } from '../server.mjs';

// Exercise the real HTTP handler against a new isolated DB, never user state.
// An invalid email reaches the IP limiter and exits before email limits/scrypt.
async function fixture(t, options = {}) {
  const dataDir = await mkdtemp(join(tmpdir(), 'layrune-proxy-limit-'));
  let app;
  t.after(async () => {
    if (app) await app.close();
    await rm(dataDir, { recursive: true, force: true });
  });
  app = createPlatform({ dataDir, ...options });
  await new Promise((resolve, reject) => {
    app.server.once('error', reject);
    app.server.listen(0, '127.0.0.1', resolve);
  });
  const port = app.server.address().port;
  return forwarded => new Promise((resolve, reject) => {
    const body = JSON.stringify({email:'invalid-email',password:'synthetic-unused'});
    const headers = {'Content-Type':'application/json','Content-Length':Buffer.byteLength(body)};
    // An array makes node:http send multiple actual header fields, verifying
    // the IncomingMessage join behavior rather than faking req.headers.
    if (forwarded !== undefined) headers['X-Forwarded-For'] = forwarded;
    const request = http.request({host:'127.0.0.1',port,path:'/api/auth/login',method:'POST',headers,agent:false}, response => {
      const chunks = [];
      response.on('data', chunk => chunks.push(chunk));
      response.on('error', reject);
      response.on('end', () => {
        try { resolve({status:response.statusCode,headers:response.headers,data:JSON.parse(Buffer.concat(chunks).toString())}); }
        catch (error) { reject(error); }
      });
    });
    request.on('error', reject);
    request.setTimeout(5000, () => request.destroy(new Error('Isolated proxy limit test request timed out')));
    request.end(body);
  });
}

function admitted(result) {
  assert.equal(result.status,400);
  assert.equal(result.data.error.code,'bad_request');
}
function limited(result) {
  assert.equal(result.status,429);
  assert.equal(result.data.error.code,'rate_limited');
  assert.equal(result.headers['retry-after'],'900');
}

test('HTTP: trusted same-host proxy gives two real client headers separate 60-attempt buckets', async t => {
  const request = await fixture(t,{trustLoopbackProxy:true});
  for (let i=0;i<60;i++) {
    admitted(await request('203.0.113.8'));
    admitted(await request('2001:db8::9'));
  }
  limited(await request('203.0.113.8'));
  limited(await request('2001:db8::9'));
});

test('HTTP: forwarding stays off by default and rotating forged XFF cannot reset the socket bucket', async t => {
  const request = await fixture(t);
  for (let i=1;i<=60;i++) admitted(await request(`203.0.113.${i}`));
  limited(await request('203.0.113.200'));
  limited(await request('2001:db8::200'));
  limited(await request(undefined));
});

test('HTTP: absent, malformed and duplicated XFF share the same fail-closed loopback bucket', async t => {
  const request = await fixture(t,{trustLoopbackProxy:true});
  const invalid = [undefined,'not-an-ip','203.0.113.8, 203.0.113.9','203.0.113.8:443',
    '[2001:db8::1]:443','fe80::1%eth0',['203.0.113.8','203.0.113.9'],['203.0.113.8','203.0.113.8']];
  for (let i=0;i<60;i++) admitted(await request(invalid[i%invalid.length]));
  for (const value of invalid) limited(await request(value));
  // A valid independent client was not blocked by the failed proxy metadata.
  admitted(await request('203.0.113.42'));
});

test('HTTP: equivalent IPv6 spellings and mapped IPv4 forms do not split limiter buckets', async t => {
  const request = await fixture(t,{trustLoopbackProxy:true});
  const ipv6 = ['2001:db8::1','2001:0DB8:0:0:0:0:0:1','2001:db8:0000:0000::0001'];
  const ipv4 = ['192.0.2.1','::ffff:192.0.2.1','::FFFF:C000:0201','0:0:0:0:0:ffff:c000:201'];
  for (let i=0;i<60;i++) {
    admitted(await request(ipv6[i%ipv6.length]));
    admitted(await request(ipv4[i%ipv4.length]));
  }
  for (const address of [...ipv6,...ipv4]) limited(await request(address));
});
