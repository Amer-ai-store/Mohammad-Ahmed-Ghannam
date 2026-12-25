const fs=require('node:fs'),vm=require('node:vm'),test=require('node:test'),assert=require('node:assert/strict');
const read=f=>fs.readFileSync(__dirname+'/../one/'+f,'utf8'),js=read('app.js');
test('four groups cover every view once, excluding the landing page',()=>{
 const groups=vm.runInNewContext(js.slice(js.indexOf('const GROUPS ='),js.indexOf('let current ='))+';GROUPS');
 assert.equal(groups.length,4);
 const views=Array.from(read('index.html').matchAll(/data-view="([^"]+)"/g),m=>m[1]);
 assert.deepEqual(['home',...groups.flatMap(g=>g[2].split(' '))].sort(),views.sort());
});
for(const code of ['auth/popup-blocked','auth/unauthorized-domain','auth/popup-closed-by-user']){
 test('Google sign-in handles '+code,async()=>{
  const events=[];
  const ctx={authError:e=>events.push(e.code),auth:{signInWithPopup:async()=>{throw {code}},signInWithRedirect:async()=>{events.push('redirect');throw {code:'failed'}}},fb:{auth:{GoogleAuthProvider:class{setCustomParameters(){}}}}};
  await vm.runInNewContext(js.slice(js.indexOf('async function signIn()'),js.indexOf('function onUser('))+';signIn()',ctx);
  assert.deepEqual(events,code.endsWith('blocked')?['redirect','failed']:code.endsWith('domain')?[code]:[]);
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
