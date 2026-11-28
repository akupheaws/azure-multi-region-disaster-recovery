import { createServer } from 'node:http';
import { existsSync } from 'node:fs';
import { hostname } from 'node:os';
import { checkoutInput, memoryStore, orderId, OrderError } from './order.mjs';

const port = Number(process.env.PORT ?? 8080);
const region = process.env.LAB_REGION || 'local';
const instance = process.env.LAB_INSTANCE || hostname();
const faultPath = process.env.LAB_FAULT_FILE || '/run/checkout-lab/unavailable';

const store = process.env.CHECKOUT_STORE === 'memory'
  ? memoryStore({ region })
  : (await import('./sql-store.mjs')).sqlStore({
      server: process.env.CHECKOUT_DB_HOST,
      database: process.env.CHECKOUT_DB_NAME,
      clientId: process.env.CHECKOUT_IDENTITY_CLIENT_ID
    }, region);

function respond(res, status, body, close = false) {
  const headers = {
    'content-type': 'application/json; charset=utf-8',
    'cache-control': 'no-store',
    'x-api-region': region,
    'x-api-instance': instance
  };
  if (close) headers.connection = 'close';
  if (status === 503) headers['retry-after'] = '2';
  res.writeHead(status, headers);
  res.end(JSON.stringify(body));
}

async function parse(req) {
  if (!req.headers['content-type']?.toLowerCase().startsWith('application/json')) {
    throw new OrderError(415, 'invalid_content_type', 'Send JSON.');
  }
  const parts = [];
  let size = 0;
  for await (const chunk of req) {
    size += chunk.length;
    if (size > 4096) throw new OrderError(413, 'body_too_large', 'Order payload is too large.');
    parts.push(chunk);
  }
  try {
    return JSON.parse(Buffer.concat(parts).toString('utf8'));
  } catch {
    throw new OrderError(400, 'invalid_json', 'Send a valid JSON order.');
  }
}

const handler = async (req, res) => {
  const path = new URL(req.url, 'http://checkout-api.internal').pathname;
  if (existsSync(faultPath)) {
    respond(res, 503, { code: 'instance_unavailable' }, true);
    return;
  }

  try {
    if (req.method === 'GET' && path === '/healthz') {
      respond(res, 200, { status: 'healthy', region, instance });
    } else if (req.method === 'GET' && path === '/readyz') {
      const ready = await store.ready();
      respond(res, ready ? 200 : 503, { status: ready ? 'ready' : 'writer_unavailable' });
    } else if (req.method === 'POST' && path === '/orders') {
      const result = await store.place(checkoutInput(await parse(req)));
      respond(res, result.replay ? 200 : 201, result);
    } else if (req.method === 'GET' && path.startsWith('/orders/')) {
      const order = await store.get(orderId(path.slice('/orders/'.length)));
      respond(res, order ? 200 : 404, order ? { order } : { code: 'order_not_found' });
    } else {
      respond(res, 404, { code: 'not_found' });
    }
  } catch (error) {
    if (error instanceof OrderError) {
      respond(res, error.status, { code: error.code, message: error.message });
      return;
    }
    console.error(JSON.stringify({ event: 'checkout_error', region, code: error.code ?? error.number ?? 'unknown' }));
    respond(res, 503, { code: 'checkout_unavailable', message: 'Checkout is temporarily unavailable. Retry with the same order ID.' });
  }
};

const server = createServer({ requestTimeout: 12000, keepAliveTimeout: 3500 }, (req, res) => {
  handler(req, res).catch(() => res.destroy());
});
server.listen(port, process.env.HOST || '0.0.0.0', () => console.log(JSON.stringify({ event: 'api_started', region, instance, port: server.address().port })));
