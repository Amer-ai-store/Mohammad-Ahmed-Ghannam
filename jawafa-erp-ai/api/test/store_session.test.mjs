import { once } from 'node:events';
import http from 'node:http';
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { createStoreSessions } from '../src/store-session.mjs';

test('runs the device-code exchange privately, throttles polling and returns a token once', async t => {
  let time = 0;
  let polls = 0;
  const service = createStoreSessions({
    deviceUrl: 'https://identity.example.test/device',
    tokenUrl: 'https://identity.example.test/token',
    clientId: 'store-ci',
    now: () => time,
    fetchImpl: async (url, options) => {
      assert.equal(options.redirect, 'error');
      assert.equal(options.body.get('client_id'), 'store-ci');
      if (url.pathname === '/device') return Response.json({
        verification_uri: 'https://identity.example.test/verify',
        device_code: 'sensitive-provider-code', user_code: 'OPEN-CI',
        expires_in: 60, interval: 5,
      });
      assert.equal(options.body.get('device_code'), 'sensitive-provider-code');
      return ++polls === 1 ? Response.json({ error: 'slow_down' }, { status: 400 })
        : Response.json({ access_token: 'ci-token', refresh_token: 'not-returned' });
    },
  });
  const server = http.createServer((req, res) => service.handle(req, req.url, (status, data) => {
    res.writeHead(status, { 'content-type': 'application/json' });
    res.end(JSON.stringify(data));
  }));
  server.listen(0, '127.0.0.1');
  await once(server, 'listening');
  t.after(() => new Promise(resolve => server.close(resolve)));
  async function call(path, body = {}) {
    const response = await fetch('http://127.0.0.1:' + server.address().port + '/v1/store/session/' + path, {
      method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify(body),
    });
    return { status: response.status, body: await response.json() };
  }

  const start = await call('start');
  assert.equal(start.status, 200);
  assert.equal(start.body.verificationUrl, 'https://identity.example.test/verify');
  assert.equal(JSON.stringify(start.body).includes('sensitive-provider-code'), false);
  const input = { handle: start.body.handle };
  assert.equal((await call('poll', input)).body.status, 'pending');
  assert.equal(polls, 0);
  time = 5000;
  assert.equal((await call('poll', input)).body.interval, 10);
  assert.equal(polls, 1);
  time = 15000;
  assert.deepEqual((await call('poll', input)).body, { status: 'active', accessToken: 'ci-token' });
  assert.equal((await call('poll', input)).status, 410);
});
