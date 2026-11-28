import { createHash, randomUUID } from 'node:crypto';
import { setTimeout } from 'node:timers/promises';

const [host, expectedRegion] = process.argv.slice(2);
const key = process.env.LAB_WRITE_KEY;
if (!/^(?:[a-z0-9](?:[a-z0-9-]*[a-z0-9])?\.)+azurewebsites\.net$/i.test(host ?? '') || !['eastus2', 'centralus'].includes(expectedRegion) || !key) {
  throw new Error('Supply the Azure Web App hostname, expected region, and LAB_WRITE_KEY.');
}
if (process.env.TF_VAR_write_access_sha256) {
  const expectedHash = process.env.TF_VAR_write_access_sha256.trim();
  if (createHash('sha256').update(key).digest('hex') !== expectedHash) {
    throw new Error('LAB_WRITE_KEY does not match the provisioned hash.');
  }
}
const origin = new URL('https://' + host);
const order = { id: randomUUID(), sku: 'arc-mouse', quantity: 1 };
const headers = { 'content-type': 'application/json', 'x-lab-key': key };
const request = (path, options) => fetch(new URL(path, origin), {
  ...options, redirect: 'error', signal: AbortSignal.timeout(10000)
});
let last = 'No ready response';
for (let attempt = 1; attempt <= 36; attempt++) {
  try {
    const health = await request('/api/status');
    if (!health.ok) throw new Error('Status HTTP ' + health.status);
    const status = await health.json();
    if (status.region !== expectedRegion || !status.regionalApi || !status.checkoutReady) {
      throw new Error('Regional API or SQL writer is not ready');
    }
    const created = await request('/api/orders', { method: 'POST', headers, body: JSON.stringify(order) });
    if (created.status === 403) throw new Error('Lab checkout authorization failed');
    if (![200, 201].includes(created.status) || (await created.json()).order?.id !== order.id) {
      throw new Error('Create HTTP ' + created.status);
    }
    const read = await request('/api/orders/' + order.id, { headers });
    if (!read.ok || (await read.json()).order?.id !== order.id) throw new Error('Receipt lookup failed');
    console.log('Test order confirmed in ' + expectedRegion + ': ' + order.id);
    process.exit(0);
  } catch (error) {
    last = error.message;
    if (last === 'Lab checkout authorization failed') throw error;
  }
  await setTimeout(5000);
}
throw new Error('Storefront verification failed in ' + expectedRegion + '. Last result: ' + last);
