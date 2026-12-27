'use strict';
// Process-local private CA trust; no Windows trust-store modification, no trust bypass.
const fs=require('node:fs'),path=require('node:path'),crypto=require('node:crypto');
const {Connection,Request}=require('tedious');
const root=path.resolve(__dirname,'..');
const output={schema:'jawafa.scoped-sql-preflight.v1',checked_at:new Date().toISOString(),source:'Jawafa_DB',tls_mode:'VALIDATED_PRIVATE_CA',ca_scope:'THIS_CLIENT_ONLY',strict_tls:false,least_privilege:false,sales_query_verified:false,production_accepted:false};
let connection,timer,done=false;
const close=(code=2,err)=>{
 if(done)return; done=true; clearTimeout(timer);
 if(err)output.error=err;
 try{connection?.close()}catch{}
 process.stdout.write(JSON.stringify(output)+'\n');
 process.exitCode=code;
};
function category(err){
 const m=[err?.code,err?.message,err?.cause?.code,err?.cause?.message].join(' ');
 if(/certificate|self.signed|issuer|cert_|unable.to.verify|hostname|TLS|SSL|trust/i.test(m))return 'CERTIFICATE_OR_TRUST_FAILURE';
 if(/ELOGIN|login failed/i.test(m))return 'LOGIN_REJECTED';
 return 'SQL_CONNECTION_OR_QUERY_FAILED';
}
const identitySQL="SELECT DB_NAME() AS db,ORIGINAL_LOGIN() AS login,IS_MEMBER('db_datareader') AS reader,IS_MEMBER('db_datawriter') AS writer,IS_MEMBER('db_owner') AS db_owner,IS_MEMBER('db_ddladmin') AS ddl_admin,IS_MEMBER('db_securityadmin') AS security_admin,IS_SRVROLEMEMBER('sysadmin') AS sys_admin,HAS_PERMS_BY_NAME(DB_NAME(),'DATABASE','INSERT') AS can_insert,HAS_PERMS_BY_NAME(DB_NAME(),'DATABASE','UPDATE') AS can_update,HAS_PERMS_BY_NAME(DB_NAME(),'DATABASE','DELETE') AS can_delete,HAS_PERMS_BY_NAME(DB_NAME(),'DATABASE','ALTER') AS can_alter";
const grantsSQL="SELECT COUNT_BIG(*) AS visible_tables, COALESCE(SUM(CASE WHEN HAS_PERMS_BY_NAME(QUOTENAME(SCHEMA_NAME(schema_id))+'.'+QUOTENAME(name),'OBJECT','INSERT')=0 AND HAS_PERMS_BY_NAME(QUOTENAME(SCHEMA_NAME(schema_id))+'.'+QUOTENAME(name),'OBJECT','UPDATE')=0 AND HAS_PERMS_BY_NAME(QUOTENAME(SCHEMA_NAME(schema_id))+'.'+QUOTENAME(name),'OBJECT','DELETE')=0 AND HAS_PERMS_BY_NAME(QUOTENAME(SCHEMA_NAME(schema_id))+'.'+QUOTENAME(name),'OBJECT','ALTER')=0 THEN 0 ELSE 1 END),0) AS unexpected_grants FROM sys.tables";
function query(sql){
 return new Promise((resolve,reject)=>{
  const rows=[];const request=new Request(sql,error=>error?reject(error):resolve(rows));
  request.on('row',cols=>{if(rows.length>=5)return reject(Error('UNEXPECTED_ROW_COUNT'));rows.push(Object.fromEntries(cols.map(c=>[c.metadata.colName,c.value])))});
  connection.execSql(request);
 });
}
async function run(){
 const state=JSON.parse(fs.readFileSync(path.join(root,'certificate-staging.json'),'utf8').replace(/^\uFEFF/,''));
 const ca=new crypto.X509Certificate(fs.readFileSync(path.join(root,'jawafa-sql-ca.cer')));
 const leaf=new crypto.X509Certificate(fs.readFileSync(path.join(root,'jawafa-sql-server.cer')));
 const compact=v=>v.replace(/:/g,'').toUpperCase();
 const valid=x=>Date.parse(x.validFrom)<=Date.now()&&Date.parse(x.validTo)>Date.now();
 if(!ca.ca||!valid(ca)||!valid(leaf)||compact(ca.fingerprint)!==state.root_thumbprint||compact(leaf.fingerprint)!==state.leaf_thumbprint||
 !leaf.checkIssued(ca)||!leaf.verify(ca.publicKey)||!leaf.checkHost('JAWAFFASVR')||
 leaf.publicKey.asymmetricKeyType!=='rsa')return close(2,'LOCAL_CERTIFICATE_PROOF_FAILED');
 output.local_certificate_verified=true;
 const mode=process.argv[2];
 if(!['--negative-only','--actual'].includes(mode))return close(2,'INVALID_MODE');
 let userName='jawafa_tls_negative_probe_not_a_login',password='not-a-real-credential';
 if(mode==='--actual'){
  const raw=fs.readFileSync(0,'utf8');
  if(raw.length>8192)return close(2,'INVALID_INPUT_LENGTH');
  const input=JSON.parse(raw);
  if(input.userName!=='user_read'||typeof input.password!=='string'||!input.password)return close(2,'INVALID_READER_IDENTITY');
  userName=input.userName;password=input.password;input.password='';
 }
 connection=new Connection({server:'127.0.0.1',authentication:{type:'default',options:{userName,password}},options:{database:'Jawafa_DB',port:1433,serverName:'JAWAFFASVR',encrypt:true,trustServerCertificate:false,cryptoCredentialsDetails:{ca:ca.toString(),minVersion:'TLSv1.2'},tdsVersion:'7_4',readOnlyIntent:true,connectTimeout:8000,requestTimeout:12000}});
 password='';
 timer=setTimeout(()=>close(2,'PREFLIGHT_TIMEOUT'),30000);timer.unref();
 connection.on('error',e=>close(2,category(e)));
 connection.connect(async e=>{
  if(e){const c=category(e);if(mode==='--negative-only'&&c==='CERTIFICATE_OR_TRUST_FAILURE'){output.negative_rejection=true;return close(0,c)}return close(2,c)}
  if(mode==='--negative-only')return close(2,'NEGATIVE_PROBE_UNEXPECTEDLY_CONNECTED');
  output.strict_tls=true;
  try{
   const [r]=await query(identitySQL);
   if(!r||r.db!=='Jawafa_DB'||r.login!=='user_read'||Number(r.reader)!==1||
    ['writer','db_owner','ddl_admin','security_admin','sys_admin','can_insert','can_update','can_delete','can_alter'].some(k=>r[k]===null||r[k]===undefined||Number(r[k])!==0))
     return close(2,'READ_ONLY_IDENTITY_OR_ROLE_FAILED');
   const [g]=await query(grantsSQL);
   if(!g||Number(g.visible_tables)<1||Number(g.unexpected_grants)!==0)return close(2,'OBJECT_WRITE_PERMISSION_OR_UNKNOWN');
   output.least_privilege=true;output.visible_tables=Number(g.visible_tables);
   const [fk]=await query('SELECT COUNT_BIG(*) AS foreign_keys FROM sys.foreign_keys');output.foreign_keys=Number(fk.foreign_keys);
   const sample=await query('SELECT TOP (1) SaleDate AS sample_date FROM dbo.SlipInfo WHERE SaleDate IS NOT NULL');
   output.sales_query_verified=sample.length===1;
   close(output.sales_query_verified?0:2,output.sales_query_verified?undefined:'SALES_QUERY_EMPTY');
  }catch(err){close(2,category(err))}
 });
}
run().catch(()=>close(2,'PREFLIGHT_INITIALIZATION_FAILED'));
