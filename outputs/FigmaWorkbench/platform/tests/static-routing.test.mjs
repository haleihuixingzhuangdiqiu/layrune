import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtemp, mkdir, readFile, rm, symlink, writeFile } from 'node:fs/promises';
import { request } from 'node:http';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { createPlatform } from '../server.mjs';

const websiteDirectory=fileURLToPath(new URL('../../../SigmanWebsite/dist/',import.meta.url));
const publicDirectory=fileURLToPath(new URL('../public/',import.meta.url));
const expectedCSP="default-src 'self'; script-src 'self'; style-src 'self'; img-src 'self' data:; connect-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'self'";

async function fixture(t,{syntheticWebsite=false}={}) {
 const directory=await mkdtemp(join(tmpdir(),'figman-static-routes-'));
 const site=syntheticWebsite?join(directory,'site'):websiteDirectory;
 if(syntheticWebsite)await mkdir(join(site,'assets'),{recursive:true});
 const app=createPlatform({dataDir:join(directory,'database'),websiteDirectory:site});
 t.after(async()=>{await app.close();await rm(directory,{recursive:true,force:true});});
 await new Promise((resolve,reject)=>{app.server.once('error',reject);app.server.listen(0,'127.0.0.1',resolve);});
 const port=app.server.address().port,origin=`http://127.0.0.1:${port}`;
 return {directory,site,origin,async get(path,method='GET') {
  // Keep malicious paths verbatim; fetch/URL would normalize dot segments.
  return new Promise((resolve,reject)=>{
   const req=request({hostname:'127.0.0.1',port,path,method},res=>{
    const chunks=[];res.on('data',chunk=>chunks.push(chunk));res.on('end',()=>resolve({status:res.statusCode,headers:res.headers,body:Buffer.concat(chunks)}));
   });req.on('error',reject);req.end();
  });
 }};
}

test('home and index serve the separate website build with the unchanged CSP',async t=>{
 const f=await fixture(t),expected=await readFile(join(websiteDirectory,'index.html'));
 for(const path of ['/','/index.html','/?from=app']) {
  const response=await f.get(path);
  assert.equal(response.status,200,path);assert.deepEqual(response.body,expected,path);
  assert.equal(response.headers['content-type'],'text/html; charset=utf-8');
  assert.equal(response.headers['content-security-policy'],expectedCSP);
  assert.equal(response.headers['x-content-type-options'],'nosniff');
  assert.equal(response.headers['cache-control'],'no-store');
 }
});

test('all website pages, clean aliases and exact assets have the expected content and MIME',async t=>{
 const f=await fixture(t);
 for(const page of ['guide','data','download','releases','faq','about']) {
  const expected=await readFile(join(websiteDirectory,`${page}.html`));
  for(const path of [`/${page}`,`/${page}.html`]) {
   const response=await f.get(path);assert.equal(response.status,200,path);
   assert.equal(response.headers['content-type'],'text/html; charset=utf-8');assert.deepEqual(response.body,expected);
  }
 }
 for(const [path,type] of [['/404.html','text/html; charset=utf-8'],['/robots.txt','text/plain; charset=utf-8'],['/assets/site.js','text/javascript; charset=utf-8'],['/assets/site.css','text/css; charset=utf-8'],['/assets/mark.svg','image/svg+xml'],['/assets/example-handoff.zip','application/zip']]) {
  const response=await f.get(path);assert.equal(response.status,200,path);
  assert.equal(response.headers['content-type'],type,path);assert.deepEqual(response.body,await readFile(join(websiteDirectory,path.slice(1))),path);
 }
 const head=await f.get('/assets/example-handoff.zip','HEAD');
 assert.equal(head.status,200);assert.equal(head.body.length,0);assert.equal(head.headers['content-type'],'application/zip');
 assert.equal(Number(head.headers['content-length']),(await readFile(join(websiteDirectory,'assets/example-handoff.zip'))).length);
});

test('account, admin and their original assets remain available without changing API authorization',async t=>{
 const f=await fixture(t);
 for(const [path,file] of [['/account','index.html'],['/admin','admin.html'],['/app.js','app.js'],['/style.css','style.css']]) {
  const response=await f.get(path);assert.equal(response.status,200,path);
  assert.deepEqual(response.body,await readFile(join(publicDirectory,file)));
  assert.equal(response.headers['content-security-policy'],expectedCSP);
 }
 const health=await f.get('/api/health');assert.equal(health.status,200);assert.equal(JSON.parse(health.body).environment,'test');
 for(const path of ['/api/me','/api/admin/dashboard','/api/entitlements']) {
  const response=await f.get(path);assert.equal(response.status,401,path);assert.equal(JSON.parse(response.body).error.code,'unauthorized');
 }
});

test('static allowlist rejects unknown files, raw or encoded traversal and URL normalization tricks',async t=>{
 const f=await fixture(t);
 for(const path of ['/server.mjs','/package.json','/.data/test/figman.sqlite','/assets/secret.txt','/assets/','/guide/','/data/private.json','/__proto__','/constructor','//index.html','/assets/../index.html','/assets/%2e%2e/index.html','/assets/%2E%2E%2Findex.html','/%69ndex.html','/assets/%252e%252e%252findex.html','/assets/..\\index.html','/assets/%5c..%5cindex.html','/assets/site.js/../site.css','/account/../admin','/assets/site.js%00']) {
  const response=await f.get(path);assert.equal(response.status,404,path);
  assert.equal(JSON.parse(response.body).error.code,'not_found');
  assert.equal(response.headers['content-security-policy'],expectedCSP);
 }
});

test('an allowlisted file cannot escape the website directory through a symlink',async t=>{
 const f=await fixture(t,{syntheticWebsite:true});
 await writeFile(join(f.site,'index.html'),'<h1>Synthetic homepage</h1>');
 const outside=join(f.directory,'private.js');await writeFile(outside,'private fixture content');
 await symlink(outside,join(f.site,'assets/site.js'));
 assert.equal((await f.get('/')).status,200);
 const escaped=await f.get('/assets/site.js');assert.equal(escaped.status,404);
 assert.doesNotMatch(escaped.body.toString(),/private fixture content/);
 const missing=await f.get('/guide.html');assert.equal(missing.status,404);
 assert.equal(JSON.parse(missing.body).error.code,'not_found');
});
