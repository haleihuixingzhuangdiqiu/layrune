import test from 'node:test';
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import vm from 'node:vm';

const source=await readFile(new URL('../public/app.js',import.meta.url),'utf8');
const account=id=>({user:{id,email:`${id}@example.test`},entitlement:{state:'trial',trialStartedAt:'2026-10-15T00:00:00Z',trialEndsAt:'2026-10-16T00:00:00Z',simulationEnabled:true}});
function page(){
 const nodes=new Map(),stored=new Map(),requests=[];
 for(const id of ['language','auth-form','auth','signed-in','sign-in','message','feedback-limit','feedback-status','account-status','payment-status','email','password','register','logout','refresh','protected','payment','confirm-payment','feedback-form','user-email','entitlement','trial-dates','order-id','payment-dialog'])nodes.set(id,{value:'',textContent:'',dataset:{},disabled:false,open:false,listeners:{},classList:{toggle(){},add(){}},addEventListener(name,callback){this.listeners[name]=callback;},setAttribute(){},reportValidity(){return true;},querySelector(){return nodes.get('sign-in');},showModal(){this.open=true;},close(){this.open=false;}});
 const storage={getItem:key=>stored.get(key)||null,setItem:(key,value)=>stored.set(key,value),removeItem:key=>stored.delete(key)};
 const context=vm.createContext({document:{getElementById:id=>nodes.get(id)||null,querySelectorAll:()=>[],documentElement:{}},localStorage:{getItem:()=>null,setItem(){}},sessionStorage:storage,crypto:{randomUUID:()=> 'synthetic-request-key'},Date,console,fetch:(path,options)=>{
  if(path==='/api/health')return new Promise(()=>{});
  if(path==='/api/events/launch')return Promise.resolve({ok:true,json:async()=>({id:'synthetic-launch'})});
  return new Promise(resolve=>requests.push({path,options,finish(payload,status=200){resolve({ok:status>=200&&status<300,status,json:async()=>payload});}}));
 }});
 vm.runInContext(source,context);
 return {nodes,requests,context,stored,evaluate:code=>vm.runInContext(code,context),select(id){context.fixture=account(id);vm.runInContext('current=fixture;renderAccount()',context);},click(id){return nodes.get(id).listeners.click({currentTarget:nodes.get(id)});},async logout(){const pending=this.click('logout');requests.at(-1).finish({ok:true});await pending;},async signIn(id){context.button=nodes.get('sign-in');const pending=vm.runInContext('authenticate(false,button)',context);requests.at(-1).finish(account(id));await pending;}};
}

test('a delayed refresh cannot restore an account after logout',async()=>{
 const p=page();p.select('A');const refresh=p.click('refresh'),old=p.requests.at(-1);
 await p.logout();assert.equal(p.evaluate('current'),null);
 old.finish(account('A'));await refresh;
 assert.equal(p.evaluate('current'),null);assert.equal(p.nodes.get('signed-in').hidden,true);
 assert.equal(p.nodes.get('account-status').dataset.messageKey,'signedOut');
});

test('a delayed refresh or unauthorized result cannot replace a subsequent account',async()=>{
 for(const status of [200,401]){
  const p=page();p.select('A');const refresh=p.click('refresh'),old=p.requests.at(-1);
  await p.logout();await p.signIn('B');old.finish(status===200?account('A'):{error:{code:'unauthorized'}},status);await refresh;
  assert.equal(p.evaluate('current.user.id'),'B');assert.equal(p.nodes.get('user-email').textContent,'B@example.test');
  assert.equal(p.nodes.get('account-status').dataset.messageKey,'trial');
 }
});

test('late authorization results and errors cannot alter a later account',async()=>{
 for(const status of [200,402,401]){
  const p=page();p.select('A');const operation=p.click('protected'),old=p.requests.at(-1);
  await p.logout();await p.signIn('B');old.finish({entitlement:{state:'expired'},error:{code:'trial_expired'}},status);await operation;
  assert.equal(p.evaluate('current.user.id'),'B');assert.equal(p.evaluate('current.entitlement.state'),'trial');
  assert.equal(p.nodes.get('account-status').dataset.messageKey,'trial');
 }
});

test('late order creation never opens the previous account payment dialog',async()=>{
 const p=page();p.select('A');const operation=p.click('payment'),old=p.requests.at(-1);
 await p.logout();await p.signIn('B');old.finish({order:{id:'old-account-order'}});await operation;
 assert.equal(p.evaluate('order'),null);assert.equal(p.nodes.get('payment-dialog').open,false);
 assert.equal(p.stored.has('figman-order.B'),false);
});

test('late simulation confirmation does not change another account or erase its pending key',async()=>{
 const p=page();p.select('A');p.evaluate("order={id:'A-order'};paymentKey='A-key'");
 const operation=p.click('confirm-payment'),old=p.requests.at(-1);
 await p.logout();await p.signIn('B');p.stored.set('figman-order.B','B-key');
 old.finish({entitlement:{state:'active'}});await operation;
 assert.equal(p.evaluate('current.entitlement.state'),'trial');assert.equal(p.stored.get('figman-order.B'),'B-key');
});

test('login and registration share a synchronous gate and recover after failure',async()=>{
 const p=page();p.context.button=p.nodes.get('sign-in');
 const login=p.evaluate('authenticate(false,button)');
 p.context.button=p.nodes.get('register');await p.evaluate('authenticate(true,button)');
 assert.equal(p.requests.length,1);assert.equal(p.requests[0].path,'/api/auth/login');
 assert.equal(p.nodes.get('register').disabled,true);assert.equal(p.nodes.get('sign-in').disabled,true);
 p.requests[0].finish({error:{code:'invalid_credentials'}},401);await login;
 assert.equal(p.nodes.get('register').disabled,false);assert.equal(p.nodes.get('sign-in').disabled,false);
 await p.signIn('B');assert.equal(p.evaluate('current.user.id'),'B');
});

test('current-session expiry clears account private UI; anonymous startup remains quiet',async()=>{
 const p=page();p.select('A');p.evaluate("order={id:'old-order'};paymentKey='old-key'");
 const refresh=p.click('refresh');p.requests.at(-1).finish({error:{code:'unauthorized'}},401);await refresh;
 assert.equal(p.evaluate('current'),null);assert.equal(p.evaluate('order'),null);assert.equal(p.nodes.get('signed-in').hidden,true);
 const anonymous=page(),restore=anonymous.evaluate('refresh()');anonymous.requests.at(-1).finish({error:{code:'unauthorized'}},401);await restore;
 assert.equal(anonymous.nodes.get('account-status').textContent,'');
});
