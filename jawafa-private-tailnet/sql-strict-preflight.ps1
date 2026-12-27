[CmdletBinding()]
param(
 [Parameter(Mandatory=$true)][string]$SqlHost,
 [Parameter(Mandatory=$true)][string]$CredentialPath
)
$ErrorActionPreference='Stop'
$result=[ordered]@{schema='jawafa.sql-preflight.v1';checked_at=[DateTime]::UtcNow.ToString('o');source='Jawafa_DB';strict_tls=$false;least_privilege=$false;visible_tables=$null;foreign_keys=$null;sales_query_verified=$false;production_accepted=$false;error=$null}
$conn=$null;$secure=$null
function Read-Table([string]$query){
 $cmd=$conn.CreateCommand()
 try {
  $cmd.CommandTimeout=12
  $cmd.CommandText=$query
  $adapter=[System.Data.SqlClient.SqlDataAdapter]::new($cmd)
  try {$dt=[System.Data.DataTable]::new();[void]$adapter.Fill($dt);return ,$dt}finally{$adapter.Dispose()}
 }finally{$cmd.Dispose()}
}
try {
 if($SqlHost -notmatch '^[A-Za-z0-9][A-Za-z0-9.-]{0,252}$'){throw 'INVALID_SQL_HOST'}
 Add-Type -AssemblyName System.Data
 $cred=Import-Clixml -LiteralPath $CredentialPath
 if($cred -isnot [pscredential] -or $cred.UserName -cne 'user_read'){throw 'INVALID_READER_CREDENTIAL'}
 $secure=$cred.Password.Copy();$secure.MakeReadOnly()
 $sqlCred=[System.Data.SqlClient.SqlCredential]::new('user_read',$secure)
 $b=[System.Data.SqlClient.SqlConnectionStringBuilder]::new()
 $b['Data Source']='tcp:'+$SqlHost
 $b['Initial Catalog']='Jawafa_DB'
 $b['Encrypt']=$true
 $b['TrustServerCertificate']=$false
 $b['ApplicationIntent']='ReadOnly'
 $b['Connect Timeout']=7
 $b['Application Name']='JawafaStrictSqlPreflight'
 $conn=[System.Data.SqlClient.SqlConnection]::new($b.ConnectionString)
 $conn.Credential=$sqlCred
 try {$conn.Open()}catch {
  $result.error=if($_.Exception.ToString() -match '(?i)certificate|certificat|chain|trust|SSL|TLS|target principal'){'CERTIFICATE_OR_TRUST_FAILURE'}else{'SQL_CONNECTION_FAILED'}
  throw 'STRICT_TLS_CONNECTION_FAILED'
 }
 $result.strict_tls=$true
 $identity=Read-Table @'
SELECT DB_NAME() AS db,ORIGINAL_LOGIN() AS login,
 IS_MEMBER('db_datareader') AS reader,IS_MEMBER('db_datawriter') AS writer,
 IS_MEMBER('db_owner') AS db_owner,IS_MEMBER('db_ddladmin') AS ddl_admin,
 IS_MEMBER('db_securityadmin') AS security_admin,IS_SRVROLEMEMBER('sysadmin') AS sys_admin,
 HAS_PERMS_BY_NAME(DB_NAME(),'DATABASE','INSERT') AS can_insert,
 HAS_PERMS_BY_NAME(DB_NAME(),'DATABASE','UPDATE') AS can_update,
 HAS_PERMS_BY_NAME(DB_NAME(),'DATABASE','DELETE') AS can_delete,
 HAS_PERMS_BY_NAME(DB_NAME(),'DATABASE','ALTER') AS can_alter
'@
 if($identity.Rows.Count -ne 1){throw 'IDENTITY_RESULT_INVALID'}
 $r=$identity.Rows[0]
 if([string]$r.db -cne 'Jawafa_DB' -or [string]$r.login -cne 'user_read' -or [int]$r.reader -ne 1){throw 'READ_ONLY_IDENTITY_FAILED'}
 foreach($k in @('writer','db_owner','ddl_admin','security_admin','sys_admin','can_insert','can_update','can_delete','can_alter')){
   if($r[$k] -is [DBNull] -or [int]$r[$k] -ne 0){throw 'READ_ONLY_ROLE_FAILED'}
 }
 $effective=Read-Table @'
SELECT COUNT_BIG(*) AS visible_tables,
 COALESCE(SUM(CASE WHEN HAS_PERMS_BY_NAME(QUOTENAME(SCHEMA_NAME(schema_id))+'.'+QUOTENAME(name),'OBJECT','INSERT')=0
 AND HAS_PERMS_BY_NAME(QUOTENAME(SCHEMA_NAME(schema_id))+'.'+QUOTENAME(name),'OBJECT','UPDATE')=0
 AND HAS_PERMS_BY_NAME(QUOTENAME(SCHEMA_NAME(schema_id))+'.'+QUOTENAME(name),'OBJECT','DELETE')=0
 AND HAS_PERMS_BY_NAME(QUOTENAME(SCHEMA_NAME(schema_id))+'.'+QUOTENAME(name),'OBJECT','ALTER')=0 THEN 0 ELSE 1 END),0) AS unexpected_grants
FROM sys.tables
'@
 if($effective.Rows.Count -ne 1 -or [int64]$effective.Rows[0].visible_tables -lt 1 -or [int64]$effective.Rows[0].unexpected_grants -ne 0){throw 'OBJECT_WRITE_PERMISSION_OR_UNKNOWN'}
 $result.least_privilege=$true
 $result.visible_tables=[int64]$effective.Rows[0].visible_tables
 $fk=Read-Table 'SELECT COUNT_BIG(*) AS foreign_keys FROM sys.foreign_keys'
 $result.foreign_keys=[int64]$fk.Rows[0].foreign_keys
 # Fixed, bounded, read-only existence check. The accounting total is not accepted or emitted.
 $sales=Read-Table 'SELECT TOP (1) SaleDate AS sample_date FROM dbo.SlipInfo WHERE SaleDate IS NOT NULL'
 $result.sales_query_verified=$sales.Rows.Count -eq 1
} catch {
 if(-not $result.error){$result.error='SQL_PREFLIGHT_FAILED'}
} finally {
 if($conn){$conn.Dispose()}
 if($secure){$secure.Dispose()}
}
# Independent reconciliation, owner end-to-end and security review remain mandatory.
[pscustomobject]$result|ConvertTo-Json -Compress
if(-not $result.strict_tls -or -not $result.least_privilege -or -not $result.sales_query_verified){exit 2}
