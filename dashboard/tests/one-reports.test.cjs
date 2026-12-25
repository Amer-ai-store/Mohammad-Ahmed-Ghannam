const test=require('node:test'),assert=require('node:assert/strict'),C=require('../one/core.js');
test('14 calendar days agree with daily series and exclude future and void',()=>{
 const d=C.demoDataset(),t=d.generatedAt,day=86400000;
 d.invoices=[{at:t,total:20},{at:t-13*day,total:5},{at:t-14*day,total:80},{at:t+1,total:40},{at:t,total:2,status:'void'}];
 assert.equal(C.kpis(d).sales,25);assert.equal(C.kpis(d).invoices,2);
 assert.equal(C.dailySales(d,14).reduce((n,p)=>n+p.total,0),25);
});
test('pending cheques exclude overdue and beyond seven days',()=>{
 const d=C.demoDataset();d.cheques=[-1,0,7,8].map(i=>({due:d.generatedAt+i*86400000,status:'pending',amount:50}));
 assert.equal(C.kpis(d).chequesDue7Amount,100);
});
test('bank requires number and amount',()=>{
 const bank=[{chequeNo:'1',amount:10}];
 assert.equal(C.matchesCheque(bank,{no:'1',amount:11}),false);
 assert.equal(C.matchesCheque(bank,{no:'2',amount:10}),false);
 assert.equal(C.matchesCheque(bank,{no:'1',amount:10}),true);
});
