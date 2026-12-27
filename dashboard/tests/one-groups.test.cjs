const fs=require('node:fs'),vm=require('node:vm'),test=require('node:test'),assert=require('node:assert/strict');
const read=f=>fs.readFileSync(__dirname+'/../one/'+f,'utf8'),js=read('app.js');
test('four groups cover every view once, excluding the landing page',()=>{
 const groups=vm.runInNewContext(js.slice(js.indexOf('const GROUPS ='),js.indexOf('let current ='))+';GROUPS');
 assert.equal(groups.length,4);
 const views=Array.from(read('index.html').matchAll(/data-view="([^"]+)"/g),m=>m[1]);
 assert.deepEqual(['home',...groups.flatMap(g=>g[2].split(' '))].sort(),views.sort());
});
for(const code of ['auth/popup-blocked','auth/unauthorized-domain','auth/popup-closed-by-user','auth/cancelled-popup-request','auth/invalid-app-credential']){
 test('Google sign-in handles '+code,async()=>{
  const events=[];
  const ctx={state:{},$:()=>null,authError:e=>events.push(e.code),auth:{signInWithPopup:async()=>{throw {code}},signInWithRedirect:async()=>{events.push('redirect');throw {code:'failed'}}},fb:{auth:{GoogleAuthProvider:class{setCustomParameters(){}}}}};
  await vm.runInNewContext(js.slice(js.indexOf('async function signIn('),js.indexOf('function onUser('))+';signIn()',ctx);
  assert.deepEqual(events,[code]);
 });
}
test('App Check verifies the primary app before auth, without emulator or bypass tokens',async()=>{
 const prepare=vm.runInNewContext(js.slice(js.indexOf('async function prepareLoginCheck'),js.indexOf('async function initCloud'))+';prepareLoginCheck');
 const seen=[];
 const sdk={appCheck:{ReCaptchaEnterpriseProvider:class{constructor(k){seen.push(k)}}}};
 const app={appCheck:()=>({activate:(_,refresh)=>seen.push(refresh),getToken:async force=>seen.push(force)})};
 assert.equal(await prepare(app,sdk,'key',true),false);
 assert.equal(await prepare(app,sdk,'',false),false);
 assert.equal(await prepare(app,sdk,'key',false),true);
 assert.deepEqual(seen,['key',true,false]);
 assert.ok(js.indexOf('await prepareLoginCheck(')<js.indexOf('auth = app.auth()'));
 await assert.rejects(prepare({appCheck:()=>({activate(){},getToken:async()=>{throw Error('reject')}})},sdk,'key',false));
});

test('only explicit same-tab action redirects and missing session is surfaced once',async()=>{
 const events=[], storage=new Map();
 const ctx={state:{},$:()=>null,sessionStorage:{getItem:k=>storage.get(k),setItem:(k,v)=>storage.set(k,v),removeItem:k=>storage.delete(k)},
 authError:e=>events.push(e.code),auth:{signInWithPopup:async()=>events.push('popup'),signInWithRedirect:async()=>events.push('redirect'),getRedirectResult:async()=>({user:null})},fb:{auth:{GoogleAuthProvider:class{setCustomParameters(){}}}}};
 const src=js.slice(js.indexOf('const redirectFlag'),js.indexOf('function authError('))+js.slice(js.indexOf('async function signIn('),js.indexOf('function stopAll('));
 await vm.runInNewContext(src+';(async()=>{await Promise.all([signIn({type:"click"}),signIn()]);await signIn(true);await finishRedirect();await finishRedirect()})()',ctx);
 assert.deepEqual(events,['popup','redirect','auth/redirect-incomplete']);
});

test('the production site key is ignored by the localhost emulator',()=>{
 const src=js.slice(js.indexOf('function aiSiteKey()'),js.indexOf('async function getAiRunner()'))+';aiSiteKey()';
 const S=(v,n)=>v.slice(0,n),window={JAWAFA_ONE_APPCHECK_SITE_KEY:'public-site-key'};
 assert.equal(vm.runInNewContext(src,{EMULATOR:true,window,S}),'');
 assert.equal(vm.runInNewContext(src,{EMULATOR:false,window,S}),'public-site-key');
});
