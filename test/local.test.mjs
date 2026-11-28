import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { createHash, randomUUID } from 'node:crypto';
import { once } from 'node:events';
import { mkdtemp, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { createInterface } from 'node:readline';
import { fileURLToPath } from 'node:url';
import { test } from 'node:test';

async function boot(file, env, context) {
  const child = spawn(process.execPath, [fileURLToPath(new URL('../' + file, import.meta.url))], {
    stdio: ['ignore', 'pipe', 'inherit'],
    env: { ...process.env, HOST: '127.0.0.1', PORT: '0', ...env }
  });
  const wait = once(child, 'close');
  context.after(async () => {
    child.kill('SIGTERM');
    await wait;
  });
  const lines = createInterface({ input: child.stdout });
  for await (const line of lines) {
    const info = JSON.parse(line);
    if (info.port > 0) return 'http://127.0.0.1:' + info.port;
  }
  throw new Error(file + ' closed before opening a port.');
}

test('catalog, restricted checkout, idempotent replay, and a regional API failure', { timeout: 16000 }, async context => {
  const scratch = await mkdtemp(join(tmpdir(), 'northline-test-'));
  const fault = join(scratch, 'fault');
  context.after(() => rm(scratch, { recursive: true, force: true }));

  const api = await boot('app/checkout-api/server.mjs', { CHECKOUT_STORE: 'memory', LAB_FAULT_FILE: fault, LAB_INSTANCE: 'test-vm' }, context);
  const code = 'local-integration-test';
  const origin = await boot('app/storefront/server.mjs', {
    CHECKOUT_API_ORIGIN: api,
    LAB_REQUIRE_WRITE_KEY: '1',
    LAB_WRITE_KEY_SHA256: createHash('sha256').update(code).digest('hex')
  }, context);

  const html = await fetch(origin);
  assert.match(await html.text(), /Northline Supply/);
  const images = await Promise.all(['hardware', 'field-headphones', 'switch-keyboard', 'arc-mouse', 'pulse-speaker', 'link-dock', 'studio-desk-mat'].map(name => fetch(origin + '/' + name + '.jpg')));
  assert.ok(images.every(response => response.ok && response.headers.get('content-type') === 'image/jpeg'));
  assert.equal((await (await fetch(origin + '/api/catalog')).json()).items.length, 6);
  assert.equal((await fetch(origin + '/traffic-ready')).status, 200);

  function place(input, key = code) {
    return fetch(origin + '/api/orders', {
      method: 'POST',
      headers: { 'content-type': 'application/json', 'x-lab-key': key },
      body: JSON.stringify(input)
    });
  }

  const order = { id: randomUUID(), sku: 'arc-mouse', quantity: 1 };
  assert.equal((await place(order, '')).status, 403);

  const [first, second] = await Promise.all([place(order), place(order)]);
  assert.deepEqual([first.status, second.status].sort(), [200, 201]);
  assert.equal(first.headers.get('x-api-instance'), 'test-vm');
  const [one, two] = await Promise.all([first.json(), second.json()]);
  assert.deepEqual(one.order, two.order);
  assert.equal((await place({ ...order, quantity: 2 })).status, 409);

  const orderUrl = origin + '/api/orders/' + order.id;
  assert.equal((await fetch(orderUrl)).status, 403);
  assert.deepEqual((await (await fetch(orderUrl, { headers: { 'x-lab-key': code } })).json()).order, one.order);

  await writeFile(fault, 'drill');
  const secondOrder = { ...order, id: randomUUID() };
  assert.equal((await fetch(origin + '/traffic-ready')).status, 503);
  assert.equal((await fetch(origin + '/api/catalog')).status, 200);
  assert.equal((await place(secondOrder)).status, 503);
  await rm(fault);
  assert.equal((await fetch(origin + '/traffic-ready')).status, 200);
  assert.equal((await place(secondOrder)).status, 201);

  const cart = {
    id: randomUUID(),
    items: [{ sku: 'pulse-speaker', quantity: 1 }, { sku: 'link-dock', quantity: 2 }]
  };
  const cartResponse = await place(cart);
  assert.equal(cartResponse.status, 201);
  const storedCart = (await cartResponse.json()).order;
  assert.deepEqual(storedCart.items, [...cart.items].reverse());
  const replay = await place({ ...cart, items: [...cart.items].reverse() });
  assert.equal(replay.status, 200);
  assert.deepEqual((await replay.json()).order, storedCart);
  assert.equal((await place({ ...cart, items: [cart.items[0]] })).status, 409);
  assert.equal((await place({ ...cart, id: randomUUID(), items: [cart.items[0], cart.items[0]] })).status, 400);

  const short = { id: randomUUID(), items: [...cart.items, { sku: 'unknown-product', quantity: 1 }] };
  assert.equal((await place(short)).status, 409);
  assert.equal((await fetch(origin + '/api/orders/' + short.id, { headers: { 'x-lab-key': code } })).status, 404);
});
