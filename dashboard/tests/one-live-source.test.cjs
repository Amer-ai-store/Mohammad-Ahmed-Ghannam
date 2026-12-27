const test=require("node:test"),assert=require("node:assert/strict");
const modulePromise=import("../one/live-source.mjs");
const config={enabled:true,origin:"https://private.example.test",companyId:"company-A"};
const loc={origin:config.origin,hostname:"private.example.test",protocol:"https:"};
const user={uid:"owner-a"}, health={schema:"jawafa.sql-connectivity.v1",source_system:"Jawafa_DB",sql_login:"user_read",sql_read_proven:true,read_only:true,writer_role:false,production_accepted:true,certificate_trusted:true};
function data(){return {format:"jawafa-performance-v1",source_system:"Jawafa_DB",data_verified:true,read_only:true,verified_at:new Date().toISOString(),verification:{sql_login:"user_read",tls_encrypted:true,tls_certificate_trusted:true,deny_write_test_passed:true},metrics:Object.fromEntries(["sales","purchases","inventory","payables","postdated_cheques"].map(k=>[k,{today:k==="inventory"?null:10}]))}}
test("no token or network on public, insecure, cross-company or non-owner access",async()=>{
 const {fetchPrivateReports}=await modulePromise;let calls=0;
 const base={config,loc,user,companyId:"company-A",role:"owner",getToken:async()=>{calls++;return "test"},fetcher:async()=>{calls++;throw Error("unexpected")}};
 for(const patch of [{loc:{...loc,hostname:"example.github.io"}},{loc:{...loc,protocol:"http:"}},{companyId:"company-B"},{role:"accountant"},{config:null}])
   await assert.rejects(fetchPrivateReports({...base,...patch}),/PRIVATE_GATEWAY_OR_OWNER_REQUIRED/);
 assert.equal(calls,0);
});
test("reads only exact same-origin GET routes; health gate precedes financial data",async()=>{
 const {fetchPrivateReports}=await modulePromise;const urls=[];
 const r=await fetchPrivateReports({config,loc,user,companyId:"company-A",role:"owner",getToken:async()=>"test",fetcher:async(path,opt)=>{
 urls.push(path);assert.equal(opt.method,"GET");assert.equal(opt.redirect,"error");assert.equal(opt.cache,"no-store");return{ok:true,json:async()=>path.endsWith("health")?health:data()};}});
 assert.deepEqual(urls,["/api/jawafa/v1/sql-health","/api/jawafa/v1/performance"]);assert.equal(r.metrics.sales,10);assert.equal(r.metrics.inventory,null);
});
test("reject certificate, read/write identity, missing, stale and invalid values",async()=>{
 const {verifyHealth,verifyPerformance}=await modulePromise;
 assert.throws(()=>verifyHealth({...health,certificate_trusted:false}),/GATE_PENDING/);
 assert.throws(()=>verifyHealth({...health,writer_role:true}),/NOT_VERIFIED/);
 assert.throws(()=>verifyPerformance({...data(),verified_at:"2020-01-01"}),/STALE/);
 const v=data();delete v.metrics.sales;assert.throws(()=>verifyPerformance(v),/METRIC_INVALID/);
 const w=data();w.metrics.sales.today="10";assert.throws(()=>verifyPerformance(w),/METRIC_INVALID/);
});
