import test from 'node:test';
import assert from 'node:assert/strict';
import {readFile} from 'node:fs/promises';
import vm from 'node:vm';

const source=await readFile(new URL('../public/app.js',import.meta.url),'utf8');
function page(){
 const nodes=new Map(),stored=new Map();let request=null,finish=null;
 for(const id of ['language','auth-form','auth','signed-in','message','feedback-limit','feedback-status','account-status','email','password','register','logout','refresh','protected','payment','confirm-payment','feedback-form'])nodes.set(id,{value:'',textContent:'',dataset:{},disabled:false,listeners:{},classList:{toggle(){},add(){}},addEventListener(name,callback){this.listeners[name]=callback;},setAttribute(name,value){this[name]=value;}});
 const sessionStorage={getItem:key=>stored.get(key)||null,setItem:(key,value)=>stored.set(key,value),removeItem:key=>stored.delete(key)};
 const context=vm.createContext({document:{getElementById:id=>nodes.get(id)||null,querySelectorAll:()=>[],documentElement:{}},localStorage:{getItem:()=>null,setItem(){}},sessionStorage,crypto:{randomUUID:()=> 'feedback-browser-test-key'},Date,console,fetch:(path,options)=>{if(path==='/api/health')return new Promise(()=>{});assert.equal(path,'/api/feedback');request=JSON.parse(options.body);return new Promise(resolve=>finish=()=>resolve({ok:true,json:async()=>({id:'receipt',replayed:false})}));}});
 vm.runInContext(source,context);
 vm.runInContext("current={user:{id:'A'}};feedbackOwner='A'",context);
 return {nodes,stored,context,sessionStorage,get request(){return request;},async submit(text){nodes.get('message').value=text;nodes.get('feedback-form').listeners.submit({preventDefault(){},submitter:{disabled:false}});await new Promise(resolve=>setImmediate(resolve));},async finish(){finish();await new Promise(resolve=>setImmediate(resolve));}};
}
test('browser counts Unicode code points and removes the UTF-16 maxlength restriction',async()=>{
 const p=page();for(const [text,valid]of [['😀'.repeat(2500),true],['😀'.repeat(4000),true],['e\u0301'.repeat(2000),true],['👩‍💻'.repeat(1333)+'a',true],['😀'.repeat(4001),false],['e\u0301'.repeat(2000)+'a',false],['👩‍💻'.repeat(1333)+'ab',false],['\uFEFF \n',false],['\u0085',true]]){p.context.testText=text;assert.equal(vm.runInContext('feedbackValid(testText)',p.context),valid);}
 const html=await readFile(new URL('../public/index.html',import.meta.url),'utf8'),textarea=html.match(/<textarea[^>]*id="message"[^>]*>/)[0];assert.doesNotMatch(textarea,/maxlength/);assert.match(textarea,/aria-describedby="feedback-limit"/);
 await p.submit('😀'.repeat(4001));assert.equal(p.request,null);assert.equal(p.nodes.get('message').value,'😀'.repeat(4001));assert.equal(p.nodes.get('feedback-status').dataset.messageKey,'feedbackLengthError');
});
test('a response cannot clear a newer feedback draft',async()=>{
 const p=page();await p.submit('Original synthetic feedback');assert.equal(p.request.message,'Original synthetic feedback');p.nodes.get('message').value='New draft typed while sending';await p.finish();assert.equal(p.nodes.get('message').value,'New draft typed while sending');assert.equal(p.stored.has('figman-feedback.A'),false);
});
test('a response for the previous account cannot clear the current account draft or queue',async()=>{
 const p=page();await p.submit('Account A feedback');vm.runInContext("current={user:{id:'B'}};feedbackOwner='B';feedbackRequest={message:'B draft',idempotencyKey:'feedback-B-key',source:'website'}",p.context);p.nodes.get('message').value='B draft';p.stored.set('figman-feedback.B',JSON.stringify({message:'B draft',idempotencyKey:'feedback-B-key'}));await p.finish();assert.equal(p.nodes.get('message').value,'B draft');assert.equal(p.stored.has('figman-feedback.B'),true);assert.equal(p.stored.has('figman-feedback.A'),false);
});
test('browser storage failure keeps input and sends nothing',async()=>{
 const p=page();p.sessionStorage.setItem=()=>{throw new Error('synthetic quota failure');};await p.submit('Preserve this synthetic draft');assert.equal(p.request,null);assert.equal(p.nodes.get('message').value,'Preserve this synthetic draft');assert.equal(p.nodes.get('feedback-status').dataset.messageKey,'feedbackSaveError');
});
