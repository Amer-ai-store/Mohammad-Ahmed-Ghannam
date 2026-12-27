'use strict';
// Restores the approved private same-origin mirror. No SQL credentials, writes,
// public listener, or fabricated production acceptance. Financial route fails closed.
const http=require('node:http');
const {createRouter,requireBearer}=require('./secure-central-router.cjs');
const {makeOwnerVerifier}=require('./owner-token.cjs');
const NUM=3462;
const json=(res,status,obj)=>{if(!res.writableEnded){res.writeHead(status,{'content-type':'application/json','cache-control':'no-store','x-content-type-options':'nosniff','referrer-policy':'no-referrer'});res.end(JSON.stringify(obj))}};
function createGateway({verifyOwner=makeOwnerVerifier(),fetchHealth,staticProxy}={}){
  const router=createRouter({verifyOwner,fetchHealth,staticProxy});
  return http.createServer({maxHeaderSize:16384,requestTimeout:15000,headersTimeout:10000},(req,res)=>{
    let url;try{url=new URL(req.url,'http://localhost')}catch{return json(res,400,{error:'INVALID_URL'})}
    if(url.pathname==='/health'){
      if(req.method!=='GET')return json(res,405,{error:'GET_ONLY'});
      return json(res,200,{ok:true,gateway:'JAWAFA_PRIVATE',scope:'STATUS_ONLY',production_accepted:false});
    }
    if(url.pathname==='/api/jawafa/v1/performance'){
      if(req.method!=='GET')return json(res,405,{error:'READ_ONLY_GET_ONLY'});
      let bearer;try{bearer=requireBearer(req)}catch(e){return json(res,e.status||401,{error:e.message})}
      return Promise.resolve().then(()=>verifyOwner(bearer)).then(()=>json(res,503,{error:'SQL_PRODUCTION_GATE_PENDING'})).catch(e=>json(res,e.status||503,{error:e.status?e.message:'OWNER_AUTH_UNAVAILABLE'}));
    }
    if(url.pathname==='/central/one/'){
      if(req.method!=='GET')return json(res,405,{error:'GET_ONLY'});
      res.writeHead(302,{location:'/central/one/index.html','cache-control':'no-store'});return res.end()
    }
    if(router(req,res))return;
    json(res,404,{error:'NOT_FOUND'});
  });
}
if(require.main===module){
  const port=process.argv[2]==='test'?3468:NUM;
  createGateway().listen(port,'127.0.0.1',()=>console.log('JAWAFA_PRIVATE_GATEWAY_LISTENING '+port));
}
module.exports={createGateway};
