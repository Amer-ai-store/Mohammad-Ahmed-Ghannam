import test from 'node:test';
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
const source = await readFile(new URL('./jawaffa-control.js', import.meta.url), 'utf8');
const { gatewayUrl, checkGateway, checkServerHealth } = await import('data:text/javascript;base64,' + Buffer.from(source).toString('base64'));
test('unapproved gateway fails closed', () => assert.throws(() => checkServerHealth('https://gateway.example')));
test('only HTTPS origin and allowlisted GET routes', () => {
  for (const origin of ['http://gateway.example','https://user:pass@gateway.example','https://gateway.example/sub','https://gateway.example/?q=1']) assert.throws(() => gatewayUrl(origin, '/health'));
  assert.throws(() => gatewayUrl('https://gateway.example', '/connection/recover'));
  assert.equal(gatewayUrl('https://gateway.example','/database/health').href,'https://gateway.example/database/health');
});
test('successful HTTP remains unverified and redirects are denied', async () => {
  const actual = await checkGateway('https://gateway.example','/health',async (url, opts) => {
    assert.equal(opts.method,'GET'); assert.equal(opts.redirect,'error'); assert.equal(opts.cache,'no-store');
    return new Response(JSON.stringify({ok:true}),{status:200,headers:{'content-type':'application/json'}});
  });
  assert.deepEqual(actual,{httpStatus:200,verified:false});
});
test('HTTP errors and non-JSON responses fail closed', async () => {
  await assert.rejects(checkGateway('https://gateway.example','/health',async()=>new Response('{}',{status:401})));
  await assert.rejects(checkGateway('https://gateway.example','/health',async()=>new Response('<html>',{status:200})));
});
