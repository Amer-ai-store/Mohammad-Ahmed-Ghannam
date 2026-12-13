import test from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {runInNewContext} from 'node:vm';

test('Firebase recovery renders once and requests a provider email without changing the role or confirming enrollment',async()=>{
  const status={};
  let click,requested,button;
  const field={value:'test@example.invalid',reportValidity:()=>true};
  const form={
    querySelector:id=>id==='[name=owner-login-email]'?field:null,
    addEventListener(){},
    append(node){assert.equal(button,undefined);button=node;}
  };
  const panel={querySelector:id=>({'#owner-email-signin-form':form,'#owner-sso-status':status})[id]||null};
  const document={
    readyState:'complete',
    getElementById:id=>id==='owner-security-root'?panel:null,
    createElement:()=>({addEventListener(name,fn){if(name==='click')click=fn;}})
  };
  const auth={setPersistence:async()=>{},onAuthStateChanged:cb=>cb(null)};
  const app={options:{projectId:'fixture'},auth:()=>auth};
  const sdk=()=>auth;
  sdk.Auth={Persistence:{LOCAL:'LOCAL'}};
  const window={firebase:{apps:[app],app:()=>app,auth:sdk},AMER_FIREBASE_CONFIG:{projectId:'fixture',apiKey:'fixture'}};
  runInNewContext(readFileSync('dashboard/owner-auth.js','utf8'),{window,document});
  const service=window.AAS_OWNER_AUTH;
  await service.ready;
  assert.equal(button.type,'button');
  auth.sendPasswordResetEmail=async address=>{requested=address;};
  await click();
  assert.equal(requested,field.value);
  const accepted=status.textContent;
  assert.match(accepted,/Firebase/);
  auth.sendPasswordResetEmail=async()=>{throw {code:'auth/user-not-found'};};
  await click();
  assert.equal(status.textContent,accepted);
  auth.sendPasswordResetEmail=async()=>{throw {code:'auth/network-request-failed'};};
  await click();
  assert.match(status.textContent,/تعذر/);
  assert.equal(button.disabled,false);
  assert.equal(service.isAuthenticated,false);
  assert.equal(service.accessRole,'guest');
});
