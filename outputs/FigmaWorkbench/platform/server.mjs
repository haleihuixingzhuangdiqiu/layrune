import http from 'node:http';
import { getClientAddress, loopbackProxyEnabled } from './lib/client-address.mjs';
import { DatabaseSync } from 'node:sqlite';
import { randomBytes, randomUUID, createHash, scrypt as scryptCallback, timingSafeEqual } from 'node:crypto';
import { promisify } from 'node:util';
import { mkdirSync, chmodSync, realpathSync, constants } from 'node:fs';
import { open } from 'node:fs/promises';
import { pipeline } from 'node:stream/promises';
import { join, dirname, resolve, relative, isAbsolute, sep, extname } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
const scrypt = promisify(scryptCallback);
const DAY = 86400000;
const root = dirname(fileURLToPath(import.meta.url));
const websiteRoot = resolve(root,'../../SigmanWebsite/dist');
const staticTypes = {'.html':'text/html; charset=utf-8','.css':'text/css; charset=utf-8','.js':'text/javascript; charset=utf-8','.svg':'image/svg+xml','.zip':'application/zip','.txt':'text/plain; charset=utf-8','.mp4':'video/mp4','.webp':'image/webp','.vtt':'text/vtt; charset=utf-8'};
function staticRoutes(websiteDirectory) {
 const routes=new Map();
 const add=(url,directory,file)=>routes.set(url,{directory,file});
 add('/',websiteDirectory,'index.html');
 for(const page of ['index','guide','data','download','releases','faq','about','404']) {
  add(`/${page}.html`,websiteDirectory,`${page}.html`);
  if(page!=='index'&&page!=='404')add(`/${page}`,websiteDirectory,`${page}.html`);
 }
 for(const file of ['site.js','site.css','mark.svg','example-handoff.zip'])add(`/assets/${file}`,websiteDirectory,`assets/${file}`);
 for(const suffix of ['.mp4','-mobile.mp4','-poster.webp','-mobile-poster.webp','.zh.vtt']) {
  const file=`layrune-workflow${suffix}`;
  add(`/assets/videos/${file}`,websiteDirectory,`assets/videos/${file}`);
  // Keep previous media bookmarks working without maintaining duplicate files.
  add(`/assets/videos/figman-workflow${suffix}`,websiteDirectory,`assets/videos/${file}`);
 }
 add('/robots.txt',websiteDirectory,'robots.txt');
 for(const [url,file] of [['/account','index.html'],['/admin','admin.html'],['/app.js','app.js'],['/style.css','style.css']])add(url,join(root,'public'),file);
 return routes;
}
async function serveStaticFile(req,res,{directory,file}) {
 let handle;
 try {
  const base=realpathSync(directory),path=realpathSync(join(base,file)),location=relative(base,path);
  // Only exact allowlisted URLs reach this function. Also reject a listed file
  // replaced with a symlink outside its public directory.
  if(isAbsolute(location)||location==='..'||location.startsWith(`..${sep}`))throw new APIError(404,'not_found');
  handle=await open(path,constants.O_RDONLY|constants.O_NOFOLLOW);
  const info=await handle.stat();
  if(!info.isFile())throw new APIError(404,'not_found');
  const headers={'Content-Type':staticTypes[extname(file)],'Content-Length':info.size,'Accept-Ranges':'bytes'};
  // Range applies to GET. Without validators an If-Range request gets the whole
  // representation, rather than accidentally joining bytes from different edits.
  const range=req.method==='GET'&&!req.headers['if-range']?req.headers.range:undefined;
  let start=0,end=info.size-1,status=200;
  if(range!==undefined){
   const match=/^bytes=(\d*)-(\d*)$/.exec(range.trim());
   let valid=!!match&&!!(match[1]||match[2])&&info.size>0;
   if(valid){
    if(!match[1]){const suffix=Number(match[2]);valid=Number.isSafeInteger(suffix)&&suffix>0;start=Math.max(0,info.size-suffix);}
    else{start=Number(match[1]);end=match[2]?Math.min(Number(match[2]),info.size-1):info.size-1;valid=Number.isSafeInteger(start)&&Number.isSafeInteger(Number(match[2]||end))&&start<info.size&&end>=start;}
   }
   if(!valid){res.writeHead(416,{...headers,'Content-Length':0,'Content-Range':`bytes */${info.size}`});res.end();return;}
   status=206;headers['Content-Range']=`bytes ${start}-${end}/${info.size}`;headers['Content-Length']=end-start+1;
  }
  res.writeHead(status,headers);
  if(req.method==='HEAD'||info.size===0){res.end();return;}
  // Stream bounded chunks; seeking a video must not load the full MP4 in memory.
  await pipeline(handle.createReadStream({start,end,autoClose:false}),res);
 } catch(error) {
  if(res.destroyed)return; // Client cancellation closes the stream and file below.
  if(['ENOENT','ENOTDIR','ELOOP','EISDIR'].includes(error.code))throw new APIError(404,'not_found');
  throw error;
 } finally {
  await handle?.close();
 }
}
const sha = value => createHash('sha256').update(value).digest('hex');
const iso = value => new Date(value).toISOString();
const messages = {
 bad_request:['请求内容不正确。','The request is invalid.'], unauthorized:['请先登录 Layrune 账户。','Sign in to your Layrune account first.'], forbidden:['此账户没有管理权限。','This account does not have administrator access.'], invalid_credentials:['邮箱或密码不正确。','Email or password is incorrect.'], account_exists:['此邮箱已注册，请登录。','This email is already registered. Please sign in.'], registration_unavailable:['此服务暂未开放注册。','Registration is not available on this service.'], trial_expired:['试用已结束，请确认模拟付款后继续。','Your trial has ended. Confirm a simulated payment to continue.'], conflict:['此次重试与原请求不一致，请使用新的请求编号。','This retry differs from the original request. Use a new request ID.'], not_found:['未找到此内容。','This item was not found.'], simulation_disabled:['此服务未启用模拟付款。','Simulated payment is not enabled on this service.'], rate_limited:['请求过于频繁，请稍后重试。','Too many requests. Please try again later.'], unavailable:['服务暂时不可用，请重试。','The service is temporarily unavailable. Please retry.'], confirmation_required:['请明确确认本次模拟付款。','Explicit confirmation is required for this simulated payment.']
};
class APIError extends Error { constructor(status, code) { super(code); this.status=status; this.code=code; } }
const invalid = () => { throw new APIError(400,'bad_request'); };
const cleanEmail = raw => { if (typeof raw !== 'string' || raw.length > 254) invalid(); const email=raw.trim().toLowerCase(); if (!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email)) invalid(); return email; };
const key = value => { if (typeof value !== 'string' || !/^[a-zA-Z0-9_-]{8,100}$/.test(value)) invalid(); return value; };
const textField = (value,min,max) => { if(typeof value!=='string') invalid(); const v=value.trim(); if(v.length<min||v.length>max) invalid(); return v; };
// Feedback uses Unicode code points; password and other field policies remain unchanged.
const feedbackText = value => { if(typeof value!=='string'||!value.isWellFormed()) invalid(); const v=value.trim(),count=Array.from(v).length; if(count<1||count>4000) invalid(); return v; };
async function passwordHash(password,salt) { return Buffer.from(await scrypt(password,salt,32,{N:16384,r:8,p:1,maxmem:64*1024*1024})); }
function publicUser(row) { return {id:row.id,email:row.email,role:row.role}; }
export function createPlatform({dataDir,environment='test',clock=()=>Date.now(),publicOrigin=null,allowRegistration=environment==='test',enableSimulation=environment==='test',sessionTTL=7*DAY,websiteDirectory=websiteRoot,trustLoopbackProxy=false}={}) {
 if(!['test','production'].includes(environment)) throw new Error('Invalid platform environment');
 if(!dataDir) throw new Error('A persistent data directory is required');
 if(publicOrigin && (!['http:','https:'].includes(new URL(publicOrigin).protocol)||new URL(publicOrigin).origin!==publicOrigin)) throw new Error('Public origin must be a plain origin');
 if(environment==='production' && (!publicOrigin || !publicOrigin.startsWith('https://'))) throw new Error('Production requires an HTTPS public origin');
 const directory=join(resolve(dataDir),environment); mkdirSync(directory,{recursive:true,mode:0o700}); chmodSync(directory,0o700);
 const databasePath=join(directory,'figman.sqlite'); const db=new DatabaseSync(databasePath); chmodSync(databasePath,0o600);
 db.exec(`PRAGMA journal_mode=WAL; PRAGMA foreign_keys=ON; PRAGMA busy_timeout=5000;
 CREATE TABLE IF NOT EXISTS users(id TEXT PRIMARY KEY,email TEXT UNIQUE NOT NULL,password_hash TEXT NOT NULL,salt TEXT NOT NULL,role TEXT NOT NULL CHECK(role IN ('member','admin')),trial_started INTEGER NOT NULL,trial_ends INTEGER NOT NULL,paid_until INTEGER,created_at INTEGER NOT NULL);
 CREATE TABLE IF NOT EXISTS sessions(hash TEXT PRIMARY KEY,user_id TEXT NOT NULL REFERENCES users(id),expires_at INTEGER NOT NULL);
 CREATE TABLE IF NOT EXISTS orders(id TEXT PRIMARY KEY,user_id TEXT NOT NULL REFERENCES users(id),request_key TEXT NOT NULL,status TEXT NOT NULL,kind TEXT NOT NULL CHECK(kind='simulated'),created_at INTEGER NOT NULL,confirmed_at INTEGER,confirmation_key TEXT,UNIQUE(user_id,request_key));
 CREATE TABLE IF NOT EXISTS feedback(id TEXT PRIMARY KEY,user_id TEXT NOT NULL REFERENCES users(id),request_key TEXT NOT NULL,message TEXT NOT NULL,source TEXT NOT NULL,created_at INTEGER NOT NULL,UNIQUE(user_id,request_key));
 CREATE TABLE IF NOT EXISTS launches(id TEXT PRIMARY KEY,user_id TEXT NOT NULL REFERENCES users(id),request_key TEXT NOT NULL,source TEXT NOT NULL,created_at INTEGER NOT NULL,UNIQUE(user_id,request_key));
 CREATE TABLE IF NOT EXISTS audit(id INTEGER PRIMARY KEY,actor_id TEXT,event TEXT NOT NULL,created_at INTEGER NOT NULL);
 CREATE TABLE IF NOT EXISTS settings(key TEXT PRIMARY KEY,value TEXT NOT NULL);
 CREATE INDEX IF NOT EXISTS orders_created ON orders(created_at DESC);
 CREATE INDEX IF NOT EXISTS feedback_created ON feedback(created_at DESC);
 CREATE INDEX IF NOT EXISTS sessions_expiry ON sessions(expires_at);
 CREATE INDEX IF NOT EXISTS launches_user ON launches(user_id);
 CREATE INDEX IF NOT EXISTS launches_source ON launches(source);`);
 const storeEnvironment=db.prepare("SELECT value FROM settings WHERE key='environment'").get();
 if(storeEnvironment && storeEnvironment.value!==environment) {db.close();throw new Error('Data environment mismatch');}
 db.prepare("INSERT OR IGNORE INTO settings VALUES('environment',?)").run(environment);
 const buckets=new Map();
 const trialDuration=environment==='test'?600000:DAY;
 const rateLimit = (bucket,limit=20) => { const now=clock(); let data=buckets.get(bucket); if(!data||data.until<=now){ if(buckets.size>=10000){for(const[k,v]of buckets)if(v.until<=now)buckets.delete(k);if(buckets.size>=10000&&!buckets.has(bucket))throw new APIError(429,'rate_limited');} data={count:0,until:now+900000}; buckets.set(bucket,data); } if(++data.count>limit) throw new APIError(429,'rate_limited'); if(buckets.size>10000) for(const[k,v]of buckets)if(v.until<=now)buckets.delete(k); };
 function entitlement(user) { const now=clock();const paid=!!user.paid_until&&user.paid_until>now; const trial=user.trial_ends>now; return {environment,serverTime:iso(now),trialStartedAt:iso(user.trial_started),trialEndsAt:iso(user.trial_ends),state:paid?'active':trial?'trial':'expired',canUseProtectedFeatures:paid||trial,paidUntil:user.paid_until?iso(user.paid_until):null,simulationEnabled:enableSimulation}; }
 function freshUser(id){return db.prepare('SELECT * FROM users WHERE id=?').get(id);}
 function tokenFor(user) {const token=randomBytes(32).toString('base64url');db.prepare('DELETE FROM sessions WHERE expires_at<=?').run(clock()); db.prepare('INSERT INTO sessions VALUES(?,?,?)').run(sha(token),user.id,clock()+sessionTTL);return token;}
 async function createAccount(email,password,role='member') {
  email=cleanEmail(email); password=textField(password,12,128);const salt=randomBytes(16).toString('hex'),hash=(await passwordHash(password,salt)).toString('hex'); const now=clock(),id=randomUUID();
  try {db.prepare('INSERT INTO users VALUES(?,?,?,?,?,?,?,?,?)').run(id,email,hash,salt,role,now,now+trialDuration,null,now);} catch(error){ if(String(error.code).includes('SQLITE')&&db.prepare('SELECT id FROM users WHERE email=?').get(email))throw new APIError(409,'account_exists'); throw error; }return freshUser(id);
 }
 function authenticate(req){const auth=req.headers.authorization;let token;if(auth){if(!auth.startsWith('Bearer '))throw new APIError(401,'unauthorized');token=auth.slice(7);}else token=(req.headers.cookie||'').split(';').map(x=>x.trim()).find(x=>x.startsWith('figman_session='))?.slice(15); if(!token||token.length>200)throw new APIError(401,'unauthorized');const session=db.prepare('SELECT user_id FROM sessions WHERE hash=? AND expires_at>?').get(sha(token),clock());if(!session)throw new APIError(401,'unauthorized');return {user:freshUser(session.user_id),token};}
 function orderView(row){return {id:row.id,status:row.status,kind:row.kind,environment,amountMinor:0,currency:'CNY',accessDays:30,createdAt:iso(row.created_at),confirmedAt:row.confirmed_at?iso(row.confirmed_at):null};}
 async function body(req){const chunks=[];let size=0;for await(const chunk of req){size+=chunk.length;if(size>32768)throw new APIError(413,'bad_request');chunks.push(chunk);}try{const result=JSON.parse(Buffer.concat(chunks).toString()||'{}');if(!result||Array.isArray(result)||typeof result!=='object')invalid();return result;}catch(e){if(e instanceof APIError)throw e;invalid();}}
 const staticFiles=staticRoutes(websiteDirectory);
 const server=http.createServer(async(req,res)=>{
  res.setHeader('X-Content-Type-Options','nosniff');res.setHeader('Referrer-Policy','no-referrer');res.setHeader('X-Frame-Options','DENY');res.setHeader('Content-Security-Policy',"default-src 'self'; script-src 'self'; style-src 'self'; img-src 'self' data:; connect-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'self'");res.setHeader('Cache-Control','no-store');
  const send=(status,value)=>{res.writeHead(status,{'Content-Type':'application/json; charset=utf-8'});res.end(JSON.stringify(value));};
  try {
   const rawPath=req.url.split('?')[0],path=new URL(req.url,'http://localhost').pathname;
   // Match the raw path, before URL normalization or percent decoding, so dot
   // segments and encoded separators cannot become allowlisted public files.
   const staticFile=staticFiles.get(rawPath);
   if(['GET','HEAD'].includes(req.method)&&staticFile){await serveStaticFile(req,res,staticFile);return;}
   if(!rawPath.startsWith('/api/'))throw new APIError(404,'not_found');
   if(req.method==='GET'&&path==='/api/health'){send(200,{ok:true,environment,simulationEnabled:enableSimulation,serverTime:iso(clock())});return;}
   const origins=publicOrigin?[publicOrigin]:[`http://127.0.0.1:${server.address()?.port}`,`http://localhost:${server.address()?.port}`];
   if(req.headers.origin && !origins.includes(req.headers.origin)) throw new APIError(403,'forbidden');
   if(!['GET','POST'].includes(req.method))throw new APIError(405,'bad_request');
   if(req.method==='POST' && (!String(req.headers['content-type']||'').startsWith('application/json') || (req.headers.cookie && !req.headers.authorization && req.headers['x-figman-request']!=='1')))throw new APIError(403,'forbidden');
   if(path==='/api/auth/register'||path==='/api/auth/login'){
    if(req.method!=='POST')throw new APIError(405,'bad_request');rateLimit(`auth-ip:${getClientAddress(req,{trustLoopbackProxy})}`,60); const input=await body(req),email=cleanEmail(input.email);rateLimit(`auth-email:${sha(email)}`,12);let user;
    if(path.endsWith('register')){if(!allowRegistration)throw new APIError(403,'registration_unavailable');user=await createAccount(email,input.password);} else {const password=textField(input.password,1,128);user=db.prepare('SELECT * FROM users WHERE email=?').get(email);const check=await passwordHash(password,user?.salt||'no-account-timing-salt');const expected=user?Buffer.from(user.password_hash,'hex'):Buffer.alloc(32);if(!user||!timingSafeEqual(check,expected))throw new APIError(401,'invalid_credentials');}
    const token=tokenFor(user);res.setHeader('Set-Cookie',`figman_session=${token}; HttpOnly; SameSite=Strict; Path=/; Max-Age=${Math.floor(sessionTTL/1000)}${environment==='production'?'; Secure':''}`);send(200,{token,user:publicUser(user),entitlement:entitlement(user)});return;
   }
   const {user,token}=authenticate(req);const input=req.method==='POST'?await body(req):{};
   if(req.method==='POST'&&path==='/api/auth/logout'){db.prepare('DELETE FROM sessions WHERE hash=?').run(sha(token));res.setHeader('Set-Cookie','figman_session=; HttpOnly; SameSite=Strict; Path=/; Max-Age=0');send(200,{ok:true});return;}
   if(req.method==='GET'&&path==='/api/me'){send(200,{user:publicUser(user),entitlement:entitlement(user)});return;}
   if(req.method==='GET'&&path==='/api/entitlements'){send(200,entitlement(user));return;}
   if(req.method==='POST'&&path==='/api/actions/authorize'){const feature=textField(input.feature,1,80);if(!['ai_export','codex_handoff','cloud_sync'].includes(feature))invalid();const ent=entitlement(user);if(!ent.canUseProtectedFeatures){send(402,{error:{code:'trial_expired',messages:{zh:messages.trial_expired[0],en:messages.trial_expired[1]}},entitlement:ent});return;}send(200,{allowed:true,feature,entitlement:ent});return;}
   if(req.method==='POST'&&path==='/api/orders'){
    if(!enableSimulation)throw new APIError(403,'simulation_disabled');const requestKey=key(input.idempotencyKey);let order=db.prepare('SELECT * FROM orders WHERE user_id=? AND request_key=?').get(user.id,requestKey);if(!order){const id=randomUUID();db.prepare("INSERT INTO orders(id,user_id,request_key,status,kind,created_at) VALUES(?,?,?,'pending','simulated',?)").run(id,user.id,requestKey,clock());order=db.prepare('SELECT * FROM orders WHERE id=?').get(id);}send(200,{order:orderView(order)});return;
   }
   const confirmation=path.match(/^\/api\/orders\/([0-9a-f-]{36})\/confirm$/);
   if(req.method==='POST'&&confirmation){
    if(!enableSimulation)throw new APIError(403,'simulation_disabled');if(input.confirmSimulation!==true)throw new APIError(400,'confirmation_required');const requestKey=key(input.idempotencyKey);const order=db.prepare('SELECT * FROM orders WHERE id=? AND user_id=?').get(confirmation[1],user.id);if(!order)throw new APIError(404,'not_found');
    if(order.status!=='confirmed'){db.exec('BEGIN IMMEDIATE');try{const now=clock();db.prepare("UPDATE orders SET status='confirmed',confirmed_at=?,confirmation_key=? WHERE id=?").run(now,requestKey,order.id);const latest=freshUser(user.id);db.prepare('UPDATE users SET paid_until=? WHERE id=?').run(Math.max(now,latest.paid_until||0)+30*DAY,user.id);db.prepare('INSERT INTO audit(actor_id,event,created_at) VALUES(?,?,?)').run(user.id,'simulated_payment_confirmed',now);db.exec('COMMIT');}catch(e){db.exec('ROLLBACK');throw e;}}send(200,{order:orderView(db.prepare('SELECT * FROM orders WHERE id=?').get(order.id)),entitlement:entitlement(freshUser(user.id))});return;
   }
   if(req.method==='POST'&&(path==='/api/feedback'||path==='/api/events/launch')){
    const feedback=path==='/api/feedback',table=feedback?'feedback':'launches',requestKey=key(input.idempotencyKey),source=input.source;if(!['app','website'].includes(source))invalid();const message=feedback?feedbackText(input.message):null;
    const old=db.prepare(`SELECT * FROM ${table} WHERE user_id=? AND request_key=?`).get(user.id,requestKey);if(old){if(old.source!==source||(feedback&&old.message!==message))throw new APIError(409,'conflict');send(200,{id:old.id,replayed:true});return;}
    rateLimit(`${table}:${user.id}`,feedback?30:300);const id=randomUUID();if(feedback)db.prepare('INSERT INTO feedback VALUES(?,?,?,?,?,?)').run(id,user.id,requestKey,message,source,clock());else db.prepare('INSERT INTO launches VALUES(?,?,?,?,?)').run(id,user.id,requestKey,source,clock());send(201,{id,replayed:false});return;
   }
   if(req.method==='GET'&&path==='/api/admin/dashboard'){
    if(user.role!=='admin')throw new APIError(403,'forbidden');const count=sql=>Number(db.prepare(sql).get().n);const orders=db.prepare('SELECT o.*,u.email FROM orders o JOIN users u ON u.id=o.user_id ORDER BY created_at DESC LIMIT 200').all().map(o=>({...orderView(o),userEmail:o.email}));const feedback=db.prepare('SELECT f.*,u.email FROM feedback f JOIN users u ON u.id=f.user_id ORDER BY created_at DESC LIMIT 200').all().map(f=>({id:f.id,message:f.message,source:f.source,createdAt:iso(f.created_at),userEmail:f.email}));
    send(200,{environment,serverTime:iso(clock()),metrics:{registeredUsers:count('SELECT COUNT(*) n FROM users'),launchCount:count('SELECT COUNT(*) n FROM launches'),uniqueLaunchedUsers:count('SELECT COUNT(DISTINCT user_id) n FROM launches'),appLaunchCount:count("SELECT COUNT(*) n FROM launches WHERE source='app'"),websiteLaunchCount:count("SELECT COUNT(*) n FROM launches WHERE source='website'"),simulatedConfirmedOrders:count("SELECT COUNT(*) n FROM orders WHERE status='confirmed'"),realConfirmedOrders:0,feedbackCount:count('SELECT COUNT(*) n FROM feedback')},orders,feedback});return;
   }
   throw new APIError(404,'not_found');
  }catch(error){const known=error instanceof APIError;const code=known?error.code:'unavailable';if(!known)console.error('Layrune platform request failed: internal_error');if(!res.headersSent){if(error.status===429)res.setHeader('Retry-After','900');send(known?error.status:503,{error:{code,messages:{zh:messages[code]?.[0]||messages.unavailable[0],en:messages[code]?.[1]||messages.unavailable[1]}}});}else res.end();}
 });
 server.requestTimeout=15000;server.headersTimeout=10000;server.keepAliveTimeout=5000;server.maxHeadersCount=40;
 return {server,databasePath,async bootstrapAdmin(email,password){const user=await createAccount(email,password,'admin');return publicUser(user);},close:()=>new Promise((done,reject)=>{if(!server.listening){db.close();done();return;}server.close(err=>{db.close();err?reject(err):done();});server.closeIdleConnections();})};
}
if(process.argv[1]&&import.meta.url===pathToFileURL(resolve(process.argv[1])).href){
 const environment=process.env.FIGMAN_ENV||'test';const app=createPlatform({dataDir:process.env.FIGMAN_DATA_DIR||join(root,'.data'),environment,publicOrigin:process.env.FIGMAN_PUBLIC_ORIGIN||null,allowRegistration:environment==='test',enableSimulation:process.env.FIGMAN_ENABLE_SIMULATION==='1'||environment==='test',trustLoopbackProxy:loopbackProxyEnabled()});const port=Number(process.env.PORT||4319);app.server.listen(port,'127.0.0.1',()=>console.log(`Layrune platform listening on loopback port ${port} (${environment}; simulated payments only)`));for(const signal of ['SIGINT','SIGTERM'])process.on(signal,()=>app.close().then(()=>process.exit(0)));
}
