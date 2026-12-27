// JAWAFA ONE — private, owner-only, read-only aggregate reporting.
// This adapter never uses the public Pages host, arbitrary endpoints or SQL credentials.
export const METRICS = Object.freeze(["sales","purchases","inventory","payables","postdated_cheques"]);
export function sourceEligible(config, loc, user, companyId, role) {
  return !!config && config.enabled === true && typeof config.companyId === "string" &&
    config.companyId === companyId && !!companyId && role === "owner" &&
    !!user?.uid && loc.protocol === "https:" && !loc.hostname.toLowerCase().endsWith(".github.io") &&
    config.origin === loc.origin;
}
export function verifyHealth(h) {
  if(h?.schema !== "jawafa.sql-connectivity.v1" || h.source_system !== "Jawafa_DB" ||
    h.sql_login !== "user_read" || h.sql_read_proven !== true ||
    h.read_only !== true || h.writer_role !== false) throw Error("SQL_READER_NOT_VERIFIED");
  if(h.production_accepted !== true || h.certificate_trusted !== true) throw Error("SQL_PRODUCTION_GATE_PENDING");
}
export function verifyPerformance(v, now=Date.now()) {
  const p=v?.verification;
  const ts=Date.parse(v?.verified_at);
  if(v?.format !== "jawafa-performance-v1" || v.source_system !== "Jawafa_DB" ||
    v.data_verified !== true || v.read_only !== true || p?.sql_login !== "user_read" ||
    p.tls_encrypted !== true || p.tls_certificate_trusted !== true ||
    p.deny_write_test_passed !== true || !Number.isFinite(ts) || ts > now+60000 || now-ts > 900000)
    throw Error("SQL_REPORT_NOT_VERIFIED_OR_STALE");
  const result = {};
  for(const k of METRICS) {
    const x=v.metrics?.[k]?.today;
    if(x !== null && (typeof x !== "number" || !Number.isFinite(x) || Math.abs(x)>1e15))
      throw Error("SQL_METRIC_INVALID");
    result[k]=x;
  }
  return Object.freeze({metrics:Object.freeze(result), verifiedAt:ts});
}
export async function fetchPrivateReports({config, loc, user, companyId, role, getToken, fetcher=fetch, signal}) {
  if(!sourceEligible(config,loc,user,companyId,role)) throw Error("PRIVATE_GATEWAY_OR_OWNER_REQUIRED");
  const jwt=await getToken();
  if(typeof jwt !== "string" || !jwt) throw Error("AUTH_REQUIRED");
  const options={method:"GET",credentials:"same-origin",redirect:"error",cache:"no-store",
    headers:{Accept:"application/json",Authorization:"Bearer "+jwt},signal};
  const request=async(path)=>{
    const res=await fetcher(path,options);
    if(!res.ok) throw Error("GATEWAY_HTTP_"+res.status);
    return res.json();
  };
  verifyHealth(await request("/api/jawafa/v1/sql-health"));
  return verifyPerformance(await request("/api/jawafa/v1/performance"));
}
