'use strict';
// Private Firebase owner verifier. Does not accept email, query UID or unsigned claims.
const crypto=require('node:crypto');
const fs=require('node:fs');
const path=require('node:path');
const PROJECT='ameraistore-1c81d';
const JWK_URL='https://www.googleapis.com/service_accounts/v1/jwk/securetoken@system.gserviceaccount.com';
const fail=(code,status)=>Object.assign(new Error(code),{status});
function readOwnerUid(file=path.join(__dirname,'owner-uid.json')){
  try {const d=JSON.parse(fs.readFileSync(file,'utf8'));return typeof d.uid==='string'&&d.uid.length>0&&d.uid.length<=128?d.uid:null}catch{return null}
}
function makeOwnerVerifier({getOwner=readOwnerUid,fetchImpl=fetch,clock=()=>Date.now()}={}){
  let cached=[], until=0, pending=null, windowStart=0, requests=0;
  async function keys(){
    const now=clock();if(now<until&&cached.length)return cached;
    if(!pending)pending=(async()=>{
      let r;try{r=await fetchImpl(JWK_URL,{redirect:'error',signal:AbortSignal.timeout(5000)})}catch{throw fail('AUTH_KEYS_UNAVAILABLE',503)}
      if(!r.ok)throw fail('AUTH_KEYS_UNAVAILABLE',503);
      const raw=await r.text();if(raw.length>100000)throw fail('AUTH_KEYS_UNAVAILABLE',503);
      let d;try{d=JSON.parse(raw)}catch{throw fail('AUTH_KEYS_UNAVAILABLE',503)}
      if(!Array.isArray(d.keys)||d.keys.length<1||d.keys.length>30)throw fail('AUTH_KEYS_UNAVAILABLE',503);
      cached=d.keys.filter(k=>k.kty==='RSA'&&typeof k.kid==='string');until=clock()+300000;return cached;
    })().finally(()=>{pending=null});
    return pending;
  }
  return async function verifyOwner(bearer){
    const uid=getOwner();
    if(!uid)throw fail('OWNER_UID_NOT_CONFIGURED',503);
    const now=clock(), sec=Math.floor(now/1000);
    if(now-windowStart>=60000){windowStart=now;requests=0}
    if(++requests>60)throw fail('AUTH_RATE_LIMIT',429);
    if(typeof bearer!=='string'||!/^Bearer [A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+$/.test(bearer)||bearer.length>8192)throw fail('TOKEN_INVALID',401);
    const [a,b,c]=bearer.slice(7).split('.');let h,p;
    try{h=JSON.parse(Buffer.from(a,'base64url'));p=JSON.parse(Buffer.from(b,'base64url'))}catch{throw fail('TOKEN_INVALID',401)}
    if(h?.alg!=='RS256'||typeof h.kid!=='string'||h.kid.length>200||
      p?.aud!==PROJECT||p.iss!=='https://securetoken.google.com/'+PROJECT||
      !Number.isFinite(p.exp)||p.exp<=sec||!Number.isFinite(p.iat)||p.iat>sec+60||
      !Number.isFinite(p.auth_time)||p.auth_time>sec+60||
      typeof p.sub!=='string'||!p.sub||p.sub.length>128||p.email_verified!==true||
      p.firebase?.sign_in_provider==='anonymous')throw fail('TOKEN_INVALID',401);
    const jwk=(await keys()).find(k=>k.kid===h.kid);
    let signature=false;try{signature=!!jwk&&crypto.verify('RSA-SHA256',Buffer.from(a+'.'+b),crypto.createPublicKey({key:jwk,format:'jwk'}),Buffer.from(c,'base64url'))}catch{}
    if(!signature)throw fail('TOKEN_INVALID',401);
    if(p.sub!==uid)throw fail('NOT_OWNER',403);
    return true;
  }
}
module.exports={makeOwnerVerifier,readOwnerUid};
