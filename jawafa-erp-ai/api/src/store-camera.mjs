import { createHmac, randomBytes, timingSafeEqual } from 'node:crypto';
import { createRequire } from 'node:module';
import { readFile } from 'node:fs/promises';
import { dirname, join } from 'node:path';
import { request as httpRequest } from 'node:http';
import { request as httpsRequest } from 'node:https';
import { pipeline } from 'node:stream/promises';
import { StoreError, assertStore, id } from './store-values.mjs';

const keyPattern = /^[a-zA-Z0-9_-]{1,64}$/;
const assetPattern = /^[a-zA-Z0-9_-]{1,100}\.(?:m3u8|m4s|ts|mp4|aac|vtt)$/;
const sessionPattern = /^[a-zA-Z0-9_-]{1,384}\.[a-zA-Z0-9_-]{43}$/;
const prefix = '/v1/store/media/';
const page = `<!doctype html>
<html lang="ar" dir="rtl"><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>كاميرا الصندوق</title>
<h1>كاميرا الصندوق</h1><video controls muted playsinline aria-label="البث المباشر" width="720"></video>
<p id="status" role="status"></p>
<script src="${prefix}hls.js" defer></script><script src="${prefix}player.js" defer></script></html>`;
const player = String.raw`const video = document.querySelector('video');
const status = document.getElementById('status');
if (video.canPlayType('application/vnd.apple.mpegurl')) video.src = 'index.m3u8';
else if (window.Hls && Hls.isSupported()) {
  const hls = new Hls();
  hls.loadSource('index.m3u8');
  hls.attachMedia(video);
  hls.on(Hls.Events.ERROR, (_, error) => {
    if (error.fatal) {
      hls.destroy();
      status.textContent = 'تعذر تشغيل البث. افتح جلسة جديدة من التطبيق.';
    }
  });
} else status.textContent = 'هذا المتصفح لا يدعم تشغيل البث.';
video.addEventListener('error', () => { status.textContent = 'البث غير متاح.'; });`;

function createRelayRequest(relay) {
  const request = relay.protocol === 'https:' ? httpsRequest : httpRequest;
  const fixedOptions = {
    hostname: relay.hostname === '[::1]' ? '::1' : '127.0.0.1',
    port: relay.port || (relay.protocol === 'https:' ? 443 : 80),
    method: 'GET',
    agent: false,
    ...(relay.protocol === 'https:' && relay.hostname === 'localhost' ? { servername: 'localhost' } : {}),
  };
  return path => new Promise((resolve, reject) => {
    // The local address and port come exclusively from startup configuration.
    // The HLS resource can only supply the request path and query.
    const outbound = request({ ...fixedOptions, path, signal: AbortSignal.timeout(10000) }, incoming => {
      if (incoming.statusCode < 200 || incoming.statusCode >= 300) {
        incoming.destroy();
        reject(new StoreError(503, 'CAMERA_OFFLINE'));
        return;
      }
      resolve(incoming);
    });
    outbound.once('error', reject);
    outbound.end();
  });
}

export function createStoreCamera({ bindings = [], relayUrl, secret, playbackBaseUrl } = {}) {
  assertStore(Array.isArray(bindings), 'INVALID_CAMERA_STREAM_BINDINGS');
  const streams = new Map();
  for (const binding of bindings) {
    const { key, tenantId, branchId } = binding ?? {};
    assertStore(typeof key === 'string' && keyPattern.test(key) && !streams.has(key),
      'INVALID_CAMERA_STREAM_BINDINGS');
    streams.set(key, id(tenantId, 'CAMERA_TENANT') + '/' + id(branchId, 'CAMERA_BRANCH'));
  }
  const relay = relayUrl ? new URL(relayUrl) : null;
  const playback = playbackBaseUrl ? new URL(playbackBaseUrl) : null;
  assertStore(!relay || (relay.protocol === 'http:' || relay.protocol === 'https:') &&
    ['127.0.0.1', 'localhost', '[::1]'].includes(relay.hostname) &&
    !relay.username && !relay.password && !relay.search && !relay.hash && relay.pathname === '/',
  'CAMERA_RELAY_MUST_BE_LOCAL');
  assertStore(!playback || playback.protocol === 'https:' && !playback.username &&
    !playback.password && !playback.hash && !playback.search, 'INVALID_CAMERA_PLAYBACK_BASE');
  assertStore(!streams.size || relay && typeof secret === 'string' &&
    Buffer.byteLength(secret) >= 32, 'CAMERA_RELAY_AND_SESSION_SECRET_REQUIRED');

  const requestRelay = relay && createRelayRequest(relay);
  const sign = data => createHmac('sha256', secret).update(data).digest();
  const streamsFor = (tenant, branch) => [...streams].filter(([, scope]) => scope === tenant + '/' + branch)
    .map(([key]) => key);
  const allows = (tenant, branch, key) => streams.get(key) === tenant + '/' + branch;
  function issue(tenant, branch, key) {
    assertStore(allows(tenant, branch, key), 'CAMERA_NOT_FOUND', 404);
    const data = Buffer.from(JSON.stringify({
      key, scope: streams.get(key), expires: Date.now() + 5 * 60_000, nonce: randomBytes(12).toString('hex'),
    })).toString('base64url');
    return prefix + data + '.' + sign(data).toString('base64url') + '/index.html';
  }

  function readSession(token) {
    assertStore(relay && sessionPattern.test(token), 'CAMERA_SESSION_INVALID', 403);
    const [data, signature] = token.split('.');
    const provided = Buffer.from(signature, 'base64url');
    assertStore(provided.length === 32 && timingSafeEqual(sign(data), provided), 'CAMERA_SESSION_INVALID', 403);
    const { key, scope, expires } = JSON.parse(Buffer.from(data, 'base64url').toString('utf8'));
    assertStore(typeof scope === 'string' && streams.get(key) === scope && Date.now() < expires,
      'CAMERA_SESSION_EXPIRED', 403);
    return key;
  }

  function playbackUrl(tenant, branch, key, time) {
    if (!playback || !allows(tenant, branch, key)) return null;
    const url = new URL(playback);
    url.searchParams.set('camera', key);
    url.searchParams.set('at', new Date(time).toISOString());
    return url.href;
  }

  const security = {
    'cache-control': 'no-store, private',
    'referrer-policy': 'no-referrer',
    'x-content-type-options': 'nosniff',
    'content-security-policy': "default-src 'none'; script-src 'self'; connect-src 'self'; media-src 'self' blob:; worker-src blob:; frame-ancestors 'none'",
    'permissions-policy': 'camera=(), microphone=(), geolocation=()',
  };
  async function serve(req, res, url, send) {
    if (req.method !== 'GET') return send(405, { error: 'METHOD_NOT_ALLOWED' });
    try {
      const relative = url.pathname.slice(prefix.length);
      if (relative === 'player.js' || relative === 'hls.js') {
        assertStore(relay, 'CAMERA_NOT_AVAILABLE', 404);
        const require = createRequire(import.meta.url);
        const bytes = relative === 'player.js' ? player :
          await readFile(join(dirname(require.resolve('hls.js')), 'hls.min.js'));
        res.writeHead(200, { ...security, 'content-type': 'text/javascript; charset=utf-8' });
        return res.end(bytes);
      }
      const [token, asset, extra] = relative.split('/');
      assertStore(token && asset && extra === undefined, 'CAMERA_ASSET_INVALID', 404);
      const key = readSession(token);
      if (asset === 'index.html') {
        res.writeHead(200, { ...security, 'content-type': 'text/html; charset=utf-8' });
        return res.end(page);
      }
      assertStore(assetPattern.test(asset), 'CAMERA_ASSET_INVALID', 404);
      const params = new URLSearchParams();
      for (const [name, value] of url.searchParams) {
        if ((name === '_HLS_msn' || name === '_HLS_part') && /^\d{1,10}$/.test(value) ||
            name === '_HLS_skip' && ['YES', 'v2'].includes(value)) params.set(name, value);
      }
      const path = '/' + key + '/' + asset + (params.size ? '?' + params : '');
      const upstream = await requestRelay(path);
      const contentLength = Number(upstream.headers['content-length'] ?? 0);
      if (contentLength > 24 * 1024 * 1024) {
        upstream.destroy();
        throw new StoreError(503, 'CAMERA_ASSET_TOO_LARGE');
      }
      if (asset.endsWith('.m3u8')) {
        const chunks = [];
        let length = 0;
        for await (const chunk of upstream) {
          length += chunk.length;
          assertStore(length <= 128 * 1024, 'CAMERA_PLAYLIST_TOO_LARGE', 503);
          chunks.push(chunk);
        }
        const playlist = Buffer.concat(chunks).toString('utf8');
        const links = playlist.split(/\r?\n/).map(line => line.trim()).filter(Boolean).flatMap(line =>
          line.startsWith('#') ? [...line.matchAll(/URI="([^"]+)"/g)].map(match => match[1]) : [line]);
        assertStore(playlist.startsWith('#EXTM3U') &&
          links.every(link => assetPattern.test(link)), 'CAMERA_PLAYLIST_INVALID', 503);
        res.writeHead(200, { ...security, 'content-type': 'application/vnd.apple.mpegurl' });
        return res.end(playlist);
      }
      const ext = asset.split('.').at(-1);
      const type = { m4s: 'video/mp4', mp4: 'video/mp4', ts: 'video/mp2t', aac: 'audio/aac', vtt: 'text/vtt' }[ext];
      res.writeHead(200, { ...security, 'content-type': type });
      let streamed = 0;
      await pipeline(upstream, async function* (chunks) {
        for await (const chunk of chunks) {
          streamed += chunk.length;
          if (streamed > 24 * 1024 * 1024) throw new Error('CAMERA_ASSET_TOO_LARGE');
          yield chunk;
        }
      }, res);
    } catch (error) {
      if (res.headersSent) return res.destroy();
      if (error instanceof StoreError) return send(error.status, { error: error.message });
      return send(503, { error: 'CAMERA_OFFLINE' });
    }
  }

  return { streamsFor, allows, issue, playbackUrl, serve };
}
