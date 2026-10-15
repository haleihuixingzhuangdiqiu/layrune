import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtemp, mkdir, rm, symlink, writeFile, open } from 'node:fs/promises';
import { request } from 'node:http';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { createPlatform } from '../server.mjs';

const videoPath='/assets/videos/layrune-workflow.mp4';
const bytes=Buffer.from('0123456789abcdefghijklmnopqrstuvwxyz');
async function fixture(t){
 const directory=await mkdtemp(join(tmpdir(),'figman-media-routes-')),site=join(directory,'site');
 await mkdir(join(site,'assets/videos'),{recursive:true});
 for(const name of ['layrune-workflow.mp4','layrune-workflow-mobile.mp4','layrune-workflow-poster.webp','layrune-workflow-mobile-poster.webp','layrune-workflow.zh.vtt'])await writeFile(join(site,'assets/videos',name),bytes);
 const app=createPlatform({dataDir:join(directory,'database'),websiteDirectory:site});
 t.after(async()=>{await app.close();await rm(directory,{recursive:true,force:true});});
 await new Promise(resolve=>app.server.listen(0,'127.0.0.1',resolve));
 const port=app.server.address().port;
 return {directory,site,port,get(path=videoPath,{method='GET',headers={}}={}){
  return new Promise((resolve,reject)=>{const req=request({hostname:'127.0.0.1',port,path,method,headers},res=>{const chunks=[];res.on('data',chunk=>chunks.push(chunk));res.on('end',()=>resolve({status:res.statusCode,headers:res.headers,body:Buffer.concat(chunks)}));});req.on('error',reject);req.end();});
 }};
}

test('only the five named video assets are served with correct types and HEAD lengths',async t=>{
 const f=await fixture(t);
 for(const [name,type]of [['layrune-workflow.mp4','video/mp4'],['layrune-workflow-mobile.mp4','video/mp4'],['layrune-workflow-poster.webp','image/webp'],['layrune-workflow-mobile-poster.webp','image/webp'],['layrune-workflow.zh.vtt','text/vtt; charset=utf-8']]){
  const path='/assets/videos/'+name,response=await f.get(path),head=await f.get(path,{method:'HEAD'});
  assert.equal(response.status,200);assert.deepEqual(response.body,bytes);assert.equal(response.headers['content-type'],type);
  assert.equal(head.status,200);assert.equal(head.body.length,0);assert.equal(Number(head.headers['content-length']),bytes.length);assert.equal(head.headers['accept-ranges'],'bytes');
 }
 for(const suffix of ['.mp4','-mobile.mp4','-poster.webp','-mobile-poster.webp','.zh.vtt']) { const legacy=await f.get('/assets/videos/figman-workflow'+suffix); assert.equal(legacy.status,200); assert.deepEqual(legacy.body,bytes); }
 for(const path of ['/assets/videos/private.mp4','/assets/videos/','/assets/videos/../layrune-workflow.mp4','/assets/videos/%6cayrune-workflow.mp4','/assets/videos/layrune-workflow.en.vtt','/work/private.mp4'])assert.equal((await f.get(path)).status,404,path);
});

test('single explicit, open-ended and suffix ranges return exact bytes with 206',async t=>{
 const f=await fixture(t);
 for(const [range,start,end]of [['bytes=0-0',0,0],['bytes=5-12',5,12],['bytes=30-',30,35],['bytes=-5',31,35],['bytes=33-100',33,35],['bytes=-100',0,35]]){
  const result=await f.get(videoPath,{headers:{Range:range}});
  assert.equal(result.status,206,range);assert.deepEqual(result.body,bytes.subarray(start,end+1));
  assert.equal(result.headers['content-range'],`bytes ${start}-${end}/${bytes.length}`);assert.equal(Number(result.headers['content-length']),end-start+1);
 }
});

test('unsatisfiable and unsupported multipart ranges return bounded 416 responses',async t=>{
 const f=await fixture(t);
 for(const range of ['bytes=36-','bytes=10-2','bytes=-0','bytes=-','bytes=0-1,4-5','bytes=9007199254740993-','bytes=0-9007199254740993','items=0-1','bytes=abc']){
  const result=await f.get(videoPath,{headers:{Range:range}});assert.equal(result.status,416,range);assert.equal(result.headers['content-range'],'bytes */36');assert.equal(result.body.length,0);
 }
 await writeFile(join(f.site,videoPath),Buffer.alloc(0));
 assert.equal((await f.get()).status,200);assert.equal((await f.get(videoPath,{headers:{Range:'bytes=0-'}})).status,416);
});

test('HEAD ignores Range; If-Range without matching validators sends the full representation',async t=>{
 const f=await fixture(t),head=await f.get(videoPath,{method:'HEAD',headers:{Range:'bytes=5-8'}});
 assert.equal(head.status,200);assert.equal(Number(head.headers['content-length']),36);assert.equal(head.headers['content-range'],undefined);assert.equal(head.body.length,0);
 const result=await f.get(videoPath,{headers:{Range:'bytes=5-8','If-Range':'"old-video"'}});assert.equal(result.status,200);assert.deepEqual(result.body,bytes);
});

test('allowlisted media cannot expose an outside file through symlinks',async t=>{
 const f=await fixture(t),outside=join(f.directory,'private.mp4');await writeFile(outside,'private-synthetic-data');
 await rm(join(f.site,videoPath));await symlink(outside,join(f.site,videoPath));
 const result=await f.get();assert.equal(result.status,404);assert.doesNotMatch(result.body.toString(),/private-synthetic-data/);
});

test('large media supports tail seeks and client cancellation while the server remains responsive',async t=>{
 const f=await fixture(t),size=128*1024*1024,handle=await open(join(f.site,videoPath),'w');
 await handle.truncate(size);await handle.write(Buffer.from('tail'),0,4,size-4);await handle.close();
 const tail=await f.get(videoPath,{headers:{Range:'bytes=-4'}});assert.equal(tail.status,206);assert.equal(tail.body.toString(),'tail');
 await new Promise((resolve,reject)=>{const req=request({hostname:'127.0.0.1',port:f.port,path:videoPath},res=>{res.once('data',()=>{res.destroy();resolve();});});req.on('error',reject);req.end();});
 const health=await f.get('/api/health');assert.equal(health.status,200);assert.equal(JSON.parse(health.body).ok,true);
 assert.equal((await f.get(videoPath,{method:'HEAD'})).headers['content-length'],String(size));
});
