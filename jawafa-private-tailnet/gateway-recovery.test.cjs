'use strict';
const {test}=require('node:test'),assert=require('node:assert/strict'),crypto=require('node:crypto'),http=require('node:http');
const {makeOwnerVerifier}=require('./owner-token.cjs'),{createGateway}=require('./gateway-recovery.cjs');
const {privateKey,publicKey}=crypto.generateKeyPairSync('rsa',{modulusLength:2048});
const jwk=publicKey.export({format:'jwk'});jwk.kid='test-key';
const now=Date.now(),sec=Math.floor(now/1000);
const payload={sub:'owner-uid',aud:'ameraistore-1c81d',iss:'https://securetoken.google.com/ameraistore-1c81d',iat:sec,auth_time:sec,exp:sec+3600,email_verified:true};
const enc=o=>Buffer.from(JSON.stringify(o)).toString('base64url');
function token(p){const data=enc({alg:'RS256',kid:'test-key'})+'.'+enc(p);return 'Bearer '+data+'.'+crypto.sign('RSA-SHA256',Buffer.from(data),privateKey).toString('base64url')}
const verifier=()=>makeOwnerVerifier({getOwner:()=>payload.sub,clock:()=>now,fetchImpl:async()=>({ok:true,text:async()=>JSON.stringify({keys:[jwk]})})});
test('verified owner JWT only; wrong UID, wrong project, expiry, unverified email and bad signatures rejected',async()=>{
  const v=verifier();assert.equal(await v(token(payload)),true);
  for(const p of [{...payload,sub:'other'},{...payload,aud:'other'},{...payload,exp:sec-1},{...payload,email_verified:false}])await assert.rejects(v(token(p)));
  await assert.rejects(v(token(payload).replace(/\.[^.]+$/,'.AAAA')),/TOKEN_INVALID/);
});
test('missing owner configuration fails closed without network',async()=>{
  const v=makeOwnerVerifier({getOwner:()=>null,fetchImpl:()=>{throw Error('unexpected network')}});
  await assert.rejects(v(token(payload)),/OWNER_UID_NOT_CONFIGURED/);
});
test('owner health route and performance gate; anonymous requests never touch reader',async()=>{
  let reads=0;const s=createGateway({verifyOwner:verifier(),fetchHealth:async()=>{reads++;return{ok:true,login:'user_read',database:'Jawafa_DB',reader:1,writer:0,mode:'READ_ONLY_LOCAL',tls_status:'LOCAL_ENCRYPTED_CERT_CHAIN_NOT_VERIFIED'}}});
  await new Promise(r=>s.listen(0,'127.0.0.1',r));try{
    const base='http://127.0.0.1:'+s.address().port;
    const req=(path,auth,method='GET')=>fetch(base+path,{method,headers:auth?{Authorization:auth}:{},redirect:'manual'});
    assert.equal((await req('/health')).status,200);
    assert.equal((await req('/api/jawafa/v1/sql-health')).status,401);
    assert.equal((await req('/api/jawafa/v1/sql-health',token({...payload,sub:'other'}))).status,403);
    assert.equal(reads,0);
    const h=await req('/api/jawafa/v1/sql-health',token(payload));assert.equal(h.status,200);assert.equal((await h.json()).production_accepted,false);assert.equal(reads,1);
    assert.equal((await req('/api/jawafa/v1/performance',token(payload))).status,503);
    assert.equal((await req('/api/jawafa/v1/performance',token(payload),'POST')).status,405);
  }finally{await new Promise(r=>s.close(r))}
});
