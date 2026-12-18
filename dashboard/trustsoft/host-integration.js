(() => {
 'use strict';
 const button=document.getElementById('trustsoft-toggle');
 const container=document.getElementById('trustsoft-container');
 const frame=document.getElementById('trustsoft-frame');
 if(!button||!container||!frame)return;
 function close(){
  container.hidden=true;
  if(frame.hasAttribute('src')){
   // Detach first so closing the frame doesn't add a blank browser history entry.
   frame.remove();frame.removeAttribute('src');container.appendChild(frame);
  }
  button.setAttribute('aria-expanded','false');button.textContent='فتح لوحة TrustSoft هنا';
 }
 frame.addEventListener('load',()=>{
  const doc=frame.contentDocument;
  if(!doc||doc.getElementById('portal-return'))return;
  const back=doc.querySelector('aside footer a[href="../index.html#jawafa-trustsoft"]');
  const main=doc.querySelector('main');
  if(!back||!main)return;
  back.id='portal-return';
  back.removeAttribute('target');
  back.addEventListener('click',event=>{
   event.preventDefault();
   close();button.focus();
  });
  main.prepend(back);
 });
 window.addEventListener('message',event=>{
  if(event.origin===location.origin&&event.source===frame.contentWindow&&event.data==='trustsoft-close'){
   close();button.focus();
  }
 });
 button.addEventListener('click',()=>{
  if(!container.hidden){close();return;}
  container.hidden=false;frame.src='./trustsoft/';
  button.setAttribute('aria-expanded','true');button.textContent='إغلاق TrustSoft ومسح جلسة العرض';
 });
 window.addEventListener('hashchange',()=>{if(location.hash!=='#jawafa-trustsoft')close();});
 window.addEventListener('pagehide',close);
 const section=button.closest('section.view');
 if(section)new MutationObserver(()=>{if(section.hidden)close();}).observe(section,{attributes:true,attributeFilter:['hidden']});
})();
