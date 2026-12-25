const test=require('node:test'),assert=require('node:assert/strict'),vm=require('node:vm');
const html=require('node:fs').readFileSync(__dirname+'/../one/index.html','utf8');
const source=html.split('<script>').at(-1).split('</script>')[0];
function boot(navigator={}) {
 const input={parentElement:{},addEventListener(_,fn){this.change=fn}};
 const scripts=[];
 const context={navigator,document:{getElementById:()=>input,createElement:()=>({}),getElementsByTagName:()=>[{parentNode:{insertBefore:s=>scripts.push(s)}}]}};
 context.window=context; vm.runInNewContext(source,context);
 return {input,scripts,context};
}
test('no analytics without opt-in or with privacy signals',()=>{
 for(const signal of [{globalPrivacyControl:true},{doNotTrack:'1'}]){
  const {input,scripts}=boot(signal);assert.ok(input.disabled);assert.equal(scripts.length,0);
 }
 assert.equal(boot().scripts.length,0);
});
test('one SDK request, only allowed properties, withdrawal blocks capture',()=>{
 const {input,scripts,context}=boot();input.checked=true;input.change();input.change();
 assert.equal(scripts.length,1);assert.equal(scripts[0].src,'https://us-assets.i.posthog.com/static/array.js');
 const cfg=context.posthog._i[0][1];let hits=0;
 const client={capture(event){hits++;assert.equal(event,'jawafa_one_opened');
 const result=cfg.before_send({event,properties:{token:'test',distinct_id:'id',email:'private',$current_url:'private',amount:90}});
 assert.deepEqual(Object.keys(result.properties).sort(),['$geoip_disable','$process_person_profile','app','distinct_id','token']);}};
 cfg.loaded(client);assert.equal(cfg.before_send({event:'$pageview'}),null);
 input.checked=false;cfg.loaded(client);assert.equal(hits,1);assert.equal(cfg.before_send({event:'jawafa_one_opened'}),null);
});
