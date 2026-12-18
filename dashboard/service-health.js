(() => {
  const panel = document.getElementById('service-health');
  const button = document.getElementById('service-check');
  const view = panel.closest('.view');
  let lastSuccess, timer, running = false;
  async function check() {
    clearTimeout(timer);
    if (running || view.hidden || document.hidden) return;
    running = button.disabled = true;
    const controller = new AbortController();
    const timeout = setTimeout(() => controller.abort(), 8000);
    const auth = window.AAS_OWNER_AUTH;
    const items = [
      ['جلسة Firebase', auth?.isAuthenticated ? 'هوية موثقة' : 'لا توجد هوية موثقة'],
      ['دور اللوحة', ({guest:'زائر',viewer:'مشاهد',owner:'مالك'})[auth?.accessRole] || 'غير معلوم'],
      ['صلاحية الخادم', 'تُفحص لكل طلب في الخدمة الخاصة'],
      ['بوابة JAWAFFASVR', document.querySelector('[data-jawaffa-check]')?.disabled ? 'الفحص غير متاح' : 'متاح للفحص اليدوي'],
      ['TrustSoft وJawafa_DB', 'يتطلب التحقق جلسة TrustSoft مستقلة']
    ];
    try {
      const response = await fetch('./data/jawafa-investigation-reports.json',
        {signal:controller.signal,cache:'no-store',credentials:'omit',redirect:'error'});
      if (!response.ok) throw Error('HTTP '+response.status);
      const manifest = await response.json();
      if (!Array.isArray(manifest.reports)) throw Error();
      lastSuccess = new Date().toLocaleString('ar');
      items.push(['فهرس التقارير العام',manifest.reports.length+' بندًا • لا يثبت توفر البيانات الخاصة']);
    } catch (e) {
      items.push(['فهرس التقارير العام',e.name==='AbortError'?'انتهت المهلة':
        /^HTTP [0-9]{3}$/.test(e.message)?e.message:'تعذر تحميل الفهرس أو قراءة محتواه']);
    } finally {
      clearTimeout(timeout);
      running = button.disabled = false;
      items.push(['آخر قراءة ناجحة للفهرس',lastSuccess || 'لم تسجل'],['آخر فحص',new Date().toLocaleString('ar')]);
      panel.replaceChildren(...items.map(([label,value])=>{
        const p=document.createElement('p');
        p.textContent=label+' — '+value;
        return p;
      }));
      if (!view.hidden && !document.hidden) timer=setTimeout(check,60000);
    }
  }
  button.addEventListener('click',check);
  new MutationObserver(check).observe(view,{attributes:true,attributeFilter:['hidden']});
  document.addEventListener('visibilitychange',check);
  window.addEventListener('online',check);
  window.AAS_OWNER_AUTH?.onAccessChange(check);
  check();
})();
