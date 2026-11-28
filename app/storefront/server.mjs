import { createServer } from 'node:http';
import { readFile } from 'node:fs/promises';
import { createHash, timingSafeEqual } from 'node:crypto';

const port = Number(process.env.PORT ?? 3000);
const region = process.env.LAB_REGION || 'local';
const api = new URL(process.env.CHECKOUT_API_ORIGIN || 'http://127.0.0.1:8080');
const hash = process.env.LAB_WRITE_KEY_SHA256;
const accessRequired = process.env.LAB_REQUIRE_WRITE_KEY === '1' || Boolean(hash);
if (accessRequired && !/^[0-9a-f]{64}$/.test(hash ?? '')) {
  throw new Error('Configure a SHA-256 digest for the lab access code.');
}

const items = [
  { sku: 'field-headphones', name: 'Field Headphones', category: 'Audio', finish: 'Onyx', detail: 'Wireless over-ear headphones', description: 'Cushioned over-ear cups, a soft headband, and wireless listening for long sessions at your desk.', price: 99, retail: 159 },
  { sku: 'switch-keyboard', name: 'Switch Keyboard', category: 'Keyboards', finish: 'Graphite', detail: 'Compact mechanical keyboard', description: 'A compact layout with tactile keys and a solid frame that leaves room to move your mouse.', price: 79, retail: 119 },
  { sku: 'arc-mouse', name: 'Arc Mouse', category: 'Desk gear', finish: 'Graphite', detail: 'Quiet wireless mouse', description: 'A sculpted wireless mouse with a textured scroll wheel and quiet buttons for shared spaces.', price: 49, retail: 79 },
  { sku: 'pulse-speaker', name: 'Pulse Speaker', category: 'Audio', finish: 'Charcoal', detail: 'Compact Bluetooth speaker', description: 'A compact wireless speaker with a woven grille and physical controls within easy reach.', price: 69, retail: 99 },
  { sku: 'link-dock', name: 'Link Dock', category: 'Desk gear', finish: 'Space grey', detail: 'Multiport USB-C dock', description: 'Connect a display, wired network, and USB accessories from a single compact dock.', price: 59, retail: 89 },
  { sku: 'studio-desk-mat', name: 'Studio Desk Mat', category: 'Desk gear', finish: 'Warm grey', detail: 'Soft felt desk mat', description: 'A wide felt surface with softly rounded corners that keeps a keyboard and mouse on one surface.', price: 35, retail: 49 }
];
const publicRoot = new URL('./public/', import.meta.url);
const files = new Map([
  ['/', ['index.html', 'text/html; charset=utf-8']],
  ['/store.css', ['store.css', 'text/css; charset=utf-8']],
  ['/store.js', ['store.js', 'text/javascript; charset=utf-8']],
  ['/hardware.jpg', ['hardware.jpg', 'image/jpeg']],
  ...items.map(({ sku }) => ['/' + sku + '.jpg', [sku + '.jpg', 'image/jpeg']])
]);
for (const file of files.values()) file.push(await readFile(new URL(file[0], publicRoot)));
 
function send(res, status, body, headers = {}) {
  res.writeHead(status, {
    'content-type': 'application/json; charset=utf-8',
    'cache-control': 'no-store',
    'x-content-type-options': 'nosniff',
    'x-storefront-region': region,
    ...headers
  });
  res.end(Buffer.isBuffer(body) ? body : JSON.stringify(body));
}

function permitted(request) {
  if (!accessRequired) return true;
  const key = request.headers['x-lab-key'];
  if (typeof key !== 'string' || key.length === 0 || key.length > 256) return false;
  const digest = createHash('sha256').update(key).digest();
  return timingSafeEqual(digest, Buffer.from(hash, 'hex'));
}

async function body(req) {
  const chunks = [];
  let size = 0;
  for await (const chunk of req) {
    size += chunk.length;
    if (size > 4096) throw Object.assign(new Error('body_too_large'), { status: 413 });
    chunks.push(chunk);
  }
  return Buffer.concat(chunks);
}

function checkout(path, options = {}, timeout = 9500) {
  return fetch(new URL(path, api), { ...options, signal: AbortSignal.timeout(timeout) });
}

async function health(path, timeout) {
  try {
    const response = await checkout(path, {}, timeout);
    const telemetry = await response.json();
    return { ok: response.ok, instance: response.headers.get('x-api-instance'), ...telemetry };
  } catch {
    return { ok: false };
  }
}

async function handle(req, res) {
  const path = new URL(req.url, 'http://storefront.local').pathname;
  if (req.method === 'GET' && files.has(path)) {
    const [, type, content] = files.get(path);
    send(res, 200, content, {
      'content-type': type,
      'cache-control': path === '/' ? 'no-cache' : 'public, max-age=3600',
      'content-security-policy': "default-src 'self'; object-src 'none'; frame-ancestors 'none'; base-uri 'none'; form-action 'self'"
    });
    return;
  }

  if (req.method === 'GET' && path === '/api/catalog') {
    send(res, 200, { items });
    return;
  }

  if (req.method === 'GET' && path === '/traffic-ready') {
    const live = await health('/healthz', 1400);
    send(res, live.ok ? 200 : 503, { ready: live.ok, region });
    return;
  }

  if (req.method === 'GET' && path === '/api/status') {
    const [live, writer] = await Promise.all([health('/healthz', 1400), health('/readyz', 2100)]);
    send(res, 200, { region, regionalApi: live.ok, checkoutReady: writer.ok, accessRequired });
    return;
  }

  const orderLookup = path.match(/^\/api\/orders\/[0-9a-f-]{36}$/i);
  const orderPost = req.method === 'POST' && path === '/api/orders';
  if (orderPost || (req.method === 'GET' && orderLookup)) {
    if (!permitted(req)) {
      send(res, 403, { code: 'access_required', message: 'Enter the lab access code to use checkout.' });
      return;
    }

    if (orderPost && !req.headers['content-type']?.toLowerCase().startsWith('application/json')) {
      send(res, 415, { code: 'invalid_content_type', message: 'Send JSON.' });
      return;
    }
    try {
      const options = orderPost
        ? { method: 'POST', body: await body(req), headers: { 'content-type': 'application/json' } }
        : {};
      const response = await checkout(path.slice('/api'.length), options);
      const telemetry = { 'x-api-instance': response.headers.get('x-api-instance') ?? '' };
      if (response.status === 503) telemetry['retry-after'] = '2';
      send(res, response.status, await response.json(), telemetry);
    } catch (error) {
      const status = error.status ?? 503;
      send(res, status, {
        code: status === 413 ? 'body_too_large' : 'checkout_unavailable',
        message: status === 413 ? 'Order payload is too large.' : 'Checkout is reconnecting. Retry this order in a moment.'
      }, status === 503 ? { 'retry-after': '2' } : {});
    }
    return;
  }

  send(res, 404, { code: 'not_found' });
}

const server = createServer({ requestTimeout: 16000 }, (req, res) => {
  handle(req, res).catch(error => {
    console.error(JSON.stringify({ event: 'storefront_error', region, code: error.code ?? 'unknown' }));
    if (!res.headersSent) send(res, 500, { code: 'storefront_error' });
    else res.destroy();
  });
});
server.listen(port, process.env.HOST || '0.0.0.0', () => console.log(JSON.stringify({ event: 'storefront_started', region, port: server.address().port })));
