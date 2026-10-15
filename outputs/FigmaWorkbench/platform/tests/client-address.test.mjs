import test from 'node:test';
import assert from 'node:assert/strict';
import { getClientAddress, loopbackProxyEnabled, normalizeIPAddress } from '../lib/client-address.mjs';

const request = (peer, forwarded, extraHeaders = {}) => ({socket:{remoteAddress:peer},headers:{'x-forwarded-for':forwarded,...extraHeaders}});
const trusted = {trustLoopbackProxy:true};

test('forwarding is disabled unless explicitly enabled, including from localhost', () => {
  for (const peer of ['127.0.0.1','::1','198.51.100.9']) {
    assert.equal(getClientAddress(request(peer,'203.0.113.8')),peer);
    for (const value of [undefined,false,'1','true',1]) {
      assert.equal(getClientAddress(request(peer,'203.0.113.8'),{trustLoopbackProxy:value}),peer);
    }
  }
});

test('only the exact deployment env value 1 enables trusted mode', () => {
  assert.equal(loopbackProxyEnabled({LAYRUNE_TRUST_LOOPBACK_PROXY:'1'}),true);
  for (const value of [undefined,'','0','true','TRUE','yes',' 1','1 ',1,true]) {
    assert.equal(loopbackProxyEnabled({LAYRUNE_TRUST_LOOPBACK_PROXY:value}),false);
  }
  assert.equal(loopbackProxyEnabled({TRUST_PROXY:'1',X_FORWARDED_FOR:'203.0.113.8'}),false);
});

test('forged headers from public, private, container and other loopback peers are ignored', () => {
  for (const peer of ['198.51.100.9','10.0.0.1','172.17.0.1','192.168.1.1','127.0.0.2','2001:db8::9','::ffff:198.51.100.9']) {
    assert.equal(getClientAddress(request(peer,'203.0.113.8'),trusted),normalizeIPAddress(peer));
  }
});

test('same-host proxy can separate two legitimate client identities', () => {
  for (const peer of ['127.0.0.1','::1','0:0:0:0:0:0:0:1','::ffff:127.0.0.1','::ffff:7f00:1']) {
    const first = getClientAddress(request(peer,'203.0.113.8'),trusted);
    const second = getClientAddress(request(peer,'2001:db8::9'),trusted);
    assert.equal(first,'203.0.113.8');
    assert.equal(second,'2001:db8::9');
    assert.notEqual(first,second);
  }
});

test('missing, invalid and multiple forwarding addresses fail closed to the proxy peer', () => {
  const invalid = [undefined,null,[],['203.0.113.8'],['203.0.113.8','203.0.113.9'],{},1,'','unknown','localhost',
    '203.0.113.8, 203.0.113.9','203.0.113.8,203.0.113.8','203.0.113.8:443','[2001:db8::1]:443','[2001:db8::1]',
    ' 203.0.113.8','203.0.113.8 ','203.0.113.8\r\nX-Test: yes','203.0.113.8\t','203.0.113.8\0','203.0.113.8\x7f',
    'fe80::1%eth0','::1%lo0','203.0.113.008','0xcb007108','3405803784','203.113.8','999.0.0.1',
    '2001:db8::1/64','2001:db8:::1','a'.repeat(10000)];
  for (const value of invalid) {
    assert.equal(normalizeIPAddress(value),null,JSON.stringify(value));
    assert.equal(getClientAddress(request('127.0.0.1',value),trusted),'127.0.0.1',JSON.stringify(value));
  }
});

test('other forwarding header formats are never a fallback', () => {
  assert.equal(getClientAddress(request('127.0.0.1',undefined,{
    'forwarded':'for=203.0.113.8','x-real-ip':'203.0.113.8','cf-connecting-ip':'203.0.113.8',
    'true-client-ip':'203.0.113.8','X-Forwarded-For':'203.0.113.8',
  }),trusted),'127.0.0.1');
});

test('missing or malformed socket peers never gain trust from headers', () => {
  for (const peer of [undefined,null,'','localhost','127.0.0.1:4319','127.000.000.001','127.0.0.1\r','not-an-ip']) {
    assert.equal(getClientAddress(request(peer,'203.0.113.8'),trusted),'unknown');
  }
  assert.equal(getClientAddress({},trusted),'unknown');
  assert.equal(getClientAddress(undefined,trusted),'unknown');
});

test('equivalent IPv6 spelling shares the same limiter identity', () => {
  const forms = ['2001:db8::1','2001:0DB8:0:0:0:0:0:1','2001:db8:0000:0000::0001'];
  for (const address of forms) {
    assert.equal(normalizeIPAddress(address),'2001:db8::1');
    assert.equal(getClientAddress(request('127.0.0.1',address),trusted),'2001:db8::1');
    assert.equal(getClientAddress(request(address,'203.0.113.8'),trusted),'2001:db8::1');
  }
});

test('mapped IPv4 dotted and hex IPv6 forms cannot create separate rate-limit buckets', () => {
  for (const address of ['192.0.2.1','::ffff:192.0.2.1','::FFFF:C000:0201','0:0:0:0:0:ffff:c000:201']) {
    assert.equal(normalizeIPAddress(address),'192.0.2.1');
    assert.equal(getClientAddress(request('::1',address),trusted),'192.0.2.1');
    assert.equal(getClientAddress(request(address,'203.0.113.8'),trusted),'192.0.2.1');
  }
});

test('valid IPv6 boundaries stay IP literals, not bracketed endpoints or guessed ports', () => {
  for (const [input,expected] of [
    ['0:0:0:0:0:0:0:0','::'],['2001:DB8:0:1:0:0:0:1','2001:db8:0:1::1'],
    ['2001:db8::1:443','2001:db8::1:443'],
    ['ffff:ffff:ffff:ffff:ffff:ffff:ffff:ffff','ffff:ffff:ffff:ffff:ffff:ffff:ffff:ffff'],
  ]) assert.equal(normalizeIPAddress(input),expected);
  assert.equal(normalizeIPAddress('[2001:db8::1]:443'),null);
});
