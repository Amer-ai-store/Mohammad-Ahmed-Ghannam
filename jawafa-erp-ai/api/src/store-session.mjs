import { randomBytes } from 'node:crypto';
import { assertStore } from './store-values.mjs';
import { readJson } from './store-routes.mjs';

export function createStoreSessions({
  deviceUrl, tokenUrl, clientId, audience, verificationHosts = [],
  fetchImpl = fetch, now = Date.now,
}) {
  if (!deviceUrl && !tokenUrl && !clientId) return null;
  const endpoint = value => {
    const url = new URL(value);
    assertStore(url.protocol === 'https:' && !url.username && !url.password && !url.hash,
      'HTTPS_IDENTITY_ENDPOINT_REQUIRED');
    return url;
  };
  const device = endpoint(deviceUrl);
  const token = endpoint(tokenUrl);
  assertStore(typeof clientId === 'string' && clientId.length > 0, 'OIDC_DEVICE_CLIENT_REQUIRED');
  const issuers = new Set(verificationHosts.length ? verificationHosts : [device.hostname]);
  const pending = new Map();
  let lastWindow = now();
  let starts = 0;
  let inFlight = 0;
  async function exchange(url, fields) {
    const response = await fetchImpl(url, {
      method: 'POST', body: new URLSearchParams({ ...fields, client_id: clientId }),
      redirect: 'error', signal: AbortSignal.timeout(7000),
    });
    const chunks = [];
    let length = 0;
    for await (const chunk of response.body ?? []) {
      length += chunk.length;
      assertStore(length <= 65536, 'INVALID_OIDC_RESPONSE', 503);
      chunks.push(chunk);
    }
    return { ok: response.ok, json: JSON.parse(Buffer.concat(chunks).toString('utf8')) };
  }

  async function handle(req, path, send) {
    if (req.method !== 'POST') return send(405, { error: 'METHOD_NOT_ALLOWED' });
    try {
      const body = await readJson(req);
      const time = now();
      if (path === '/v1/store/session/start') {
        for (const [id, status] of pending) if (status.expires <= time) pending.delete(id);
        if (time - lastWindow >= 60000) { lastWindow = time; starts = 0; }
        assertStore(starts < 40 && pending.size + inFlight < 300, 'IDENTITY_BUSY', 429);
        starts++;
        inFlight++;
        let result;
        try {
          result = await exchange(device, { scope: 'openid', ...(audience ? { audience } : {}) });
        } finally {
          inFlight--;
        }
        const value = result.json;
        assertStore(result.ok && typeof value.device_code === 'string' &&
          value.device_code.length > 0 && value.device_code.length <= 4096 &&
          typeof value.user_code === 'string' && /^[A-Za-z0-9-]{1,32}$/.test(value.user_code),
        'IDENTITY_NO_DEVICE_CODE', 503);
        const verifyAddress = endpoint(value.verification_uri_complete ?? value.verification_uri);
        assertStore(issuers.has(verifyAddress.hostname), 'UNAPPROVED_VERIFICATION_HOST', 503);
        const expiresIn = Math.min(900, Number(value.expires_in));
        const interval = Math.max(5, Number(value.interval ?? 5));
        assertStore(Number.isFinite(expiresIn) && expiresIn > interval && interval <= 60, 'INVALID_DEVICE_TIMING', 503);
        const handle = randomBytes(32).toString('base64url');
        pending.set(handle, {
          code: value.device_code, expires: time + expiresIn * 1000, interval,
          next: time + interval * 1000, waiting: false,
        });
        return send(200, { handle, verificationUrl: verifyAddress.href, userCode: value.user_code, expiresIn, interval });
      }
      if (path !== '/v1/store/session/poll') return send(404, { error: 'NOT_FOUND' });
      const entry = pending.get(body.handle);
      if (!entry) return send(410, { error: 'DEVICE_SESSION_EXPIRED' });
      if (entry.expires <= time) {
        pending.delete(body.handle);
        return send(410, { error: 'DEVICE_SESSION_EXPIRED' });
      }
      if (entry.waiting || time < entry.next) return send(200, { status: 'pending', interval: entry.interval });
      entry.waiting = true;
      entry.next = time + entry.interval * 1000;
      try {
        const { ok, json } = await exchange(token, {
          grant_type: 'urn:ietf:params:oauth:grant-type:device_code', device_code: entry.code,
        });
        if (ok && typeof json.access_token === 'string' && json.access_token.length <= 16384) {
          pending.delete(body.handle);
          return send(200, { status: 'active', accessToken: json.access_token });
        }
        if (json.error === 'authorization_pending' || json.error === 'slow_down') {
          if (json.error === 'slow_down') {
            entry.interval = Math.min(entry.interval + 5, 60);
            entry.next = now() + entry.interval * 1000;
          }
          return send(200, { status: 'pending', interval: entry.interval });
        }
        pending.delete(body.handle);
        return send(403, { error: 'IDENTITY_AUTHORIZATION_REJECTED' });
      } finally {
        entry.waiting = false;
      }
    } catch (error) {
      return send(error.status ?? 503, { error: error.status ? error.message : 'IDENTITY_UNAVAILABLE' });
    }
  }
  return { handle };
}
