// Public dashboard: deliberately no deployed gateway until an authorized review.
const APPROVED_GATEWAY_ORIGIN = '';
const PATHS = new Set(['/health', '/database/health', '/backups/status', '/exports/status']);
export function gatewayUrl(origin, path) {
  if (!PATHS.has(path)) throw new Error('Route not allowed');
  const url = new URL(origin);
  if (url.protocol !== 'https:' || url.username || url.password || url.search || url.hash || url.pathname !== '/') throw new Error('Invalid gateway origin');
  return new URL(path, url.origin);
}
export async function checkGateway(origin, path, fetcher = globalThis.fetch) {
  const url = gatewayUrl(origin, path);
  const response = await fetcher(url.href, { method: 'GET', credentials: 'include', cache: 'no-store', redirect: 'error', headers: { Accept: 'application/json' } });
  if (!response.ok) throw new Error('HTTP ' + response.status);
  if (!/^application\/json(?:;|$)/i.test(response.headers.get('content-type') || '')) throw new Error('Invalid response format');
  await response.json();
  // HTTP response is not evidence that the underlying SQL, backup or export is healthy.
  return { httpStatus: response.status, verified: false };
}
export function checkServerHealth(baseUrl) {
  if (!APPROVED_GATEWAY_ORIGIN || baseUrl !== APPROVED_GATEWAY_ORIGIN) throw new Error('Gateway not approved');
  return checkGateway(baseUrl, '/health');
}
if (typeof document !== 'undefined') {
  const container = document.getElementById('jawaffa-private-controls');
  if (container) {
    const title = document.createElement('h2');
    title.textContent = 'مركز صحة النظام';
    const status = document.createElement('div');
    status.id = 'service-health';
    status.setAttribute('role', 'status');
    const toolbar = document.createElement('div');
    toolbar.className = 'toolbar';
    const recheck = document.createElement('button');
    recheck.id = 'service-check';
    recheck.className = 'btn';
    recheck.type = 'button';
    recheck.textContent = 'إعادة فحص الخدمات المتاحة';
    const link = document.createElement('a');
    link.href = '#jawafa-trustsoft';
    link.textContent = 'فحوص الوكيل وSQL وسجل الاستعادة داخل TrustSoft';
    toolbar.append(recheck,link);
    container.prepend(title,status,toolbar);
    import('./service-health.js').catch(()=>{
      recheck.disabled = true;
      status.textContent = 'تعذر تحميل مركز الصحة. أعد تحميل الصفحة.';
    });
  }
  const result = document.getElementById('jawaffa-result');
  if (result && APPROVED_GATEWAY_ORIGIN) {
    for (const button of document.querySelectorAll('[data-jawaffa-check]')) {
      button.disabled = false;
      button.addEventListener('click', async () => {
        button.disabled = true;
        result.textContent = 'جارٍ التحقق من استجابة البوابة...';
        try {
          const status = await checkGateway(APPROVED_GATEWAY_ORIGIN, button.dataset.jawaffaCheck);
          result.textContent = 'HTTP ' + status.httpStatus + ' — استجابة فقط؛ حالة التشغيل غير معتمدة.';
        } catch {
          result.textContent = 'تعذر التحقق من استجابة البوابة الخاصة.';
        } finally { button.disabled = false; }
      });
    }
  }
  // Recovery POST stays disabled until private gateway authorization, CSRF and live recovery are proven.
}
