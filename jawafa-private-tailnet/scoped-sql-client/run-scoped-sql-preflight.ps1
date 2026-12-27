[CmdletBinding()]
param([switch]$NegativeOnly,[string]$CredentialPath)
$ErrorActionPreference='Stop'
$script=Join-Path $PSScriptRoot 'scoped-sql-preflight.cjs'
$node='C:\Program Files\nodejs\node.exe'
$cred=$null;$plain=$null;$bytes=$null;$p=$null
try{
 if(!(Test-Path -LiteralPath $script -PathType Leaf) -or !(Test-Path -LiteralPath $node -PathType Leaf)){throw 'SCOPED_CLIENT_MISSING'}
 $mode=if($NegativeOnly){'--negative-only'}else{'--actual'}
 if(!$NegativeOnly){
  if(!$CredentialPath){throw 'LOCAL_CREDENTIAL_PATH_REQUIRED'}
  $cred=Import-Clixml -LiteralPath $CredentialPath
  if($cred -isnot [pscredential] -or $cred.UserName -cne 'user_read'){throw 'INVALID_READER_CREDENTIAL'}
  $plain=$cred.GetNetworkCredential().Password
  $bytes=[Text.Encoding]::UTF8.GetBytes(([pscustomobject]@{userName='user_read';password=$plain}|ConvertTo-Json -Compress))
 }
 $si=[Diagnostics.ProcessStartInfo]::new()
 $si.FileName=$node
 $si.Arguments=('"'+$script+'" '+$mode)
 $si.WorkingDirectory=$PSScriptRoot
 $si.UseShellExecute=$false
 $si.CreateNoWindow=$true
 $si.RedirectStandardInput=$true
 $si.RedirectStandardOutput=$true
 $si.RedirectStandardError=$true
 $p=[Diagnostics.Process]::Start($si)
 $out=$p.StandardOutput.ReadToEndAsync()
 $err=$p.StandardError.ReadToEndAsync()
 if($bytes){$p.StandardInput.BaseStream.Write($bytes,0,$bytes.Length);$p.StandardInput.BaseStream.Flush()}
 $p.StandardInput.Close()
 if($bytes){[Array]::Clear($bytes,0,$bytes.Length);$bytes=$null}
 $plain=$null;$cred=$null
 if(!$p.WaitForExit(35000)){$p.Kill();throw 'SCOPED_CLIENT_TIMEOUT'}
 $stdout=$out.GetAwaiter().GetResult()
 $null=$err.GetAwaiter().GetResult()
 if($stdout.Length -gt 8192){throw 'UNEXPECTED_RESPONSE_SIZE'}
 $v=$stdout.Trim()|ConvertFrom-Json
 if($v.schema -cne 'jawafa.scoped-sql-preflight.v1' -or $v.ca_scope -cne 'THIS_CLIENT_ONLY'){throw 'UNEXPECTED_RESPONSE_SCHEMA'}
 $v|Select-Object schema,checked_at,source,tls_mode,ca_scope,local_certificate_verified,negative_rejection,strict_tls,least_privilege,visible_tables,foreign_keys,sales_query_verified,production_accepted,error|ConvertTo-Json -Compress
 exit $p.ExitCode
}catch{
 Write-Output '{"schema":"jawafa.scoped-sql-preflight.v1","production_accepted":false,"error":"SCOPED_CLIENT_WRAPPER_FAILED"}'
 exit 2
}finally{
 if($bytes){[Array]::Clear($bytes,0,$bytes.Length)}
 $plain=$null;$cred=$null
 if($p){$p.Dispose()}
}
