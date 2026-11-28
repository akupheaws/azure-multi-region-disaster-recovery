import { readFile } from 'node:fs/promises';

const [file, endpoint] = process.argv.slice(2);
if (!file || !endpoint) throw new Error('Usage: node scripts/reconcile.mjs <ledger.jsonl> <storefront URL>');
const origin = new URL(endpoint);
if (origin.protocol !== 'https:' && origin.hostname !== '127.0.0.1') {
  throw new Error('Use HTTPS for Azure or HTTP on loopback.');
}

const acknowledged = new Map();
for (const line of (await readFile(file, 'utf8')).split('\n').filter(Boolean)) {
  const sample = JSON.parse(line);
  const receipt = sample.checkout;
  if (sample.kind === 'sample' && receipt?.acknowledged &&
      /^[0-9a-f-]{36}$/.test(receipt.id) && !acknowledged.has(receipt.id)) {
    acknowledged.set(receipt.id, receipt.completedAt ?? sample.at);
  }
}
if (!acknowledged.size) throw new Error('The ledger has no acknowledged orders.');

const found = [];
const missing = [];
const unknown = [];
const entries = [...acknowledged];
for (let index = 0; index < entries.length; index += 4) {
  await Promise.all(entries.slice(index, index + 4).map(async ([id, at]) => {
    try {
      const response = await fetch(new URL('/api/orders/' + id, origin), {
        headers: { 'x-lab-key': process.env.LAB_WRITE_KEY ?? '' },
        redirect: 'error',
        signal: AbortSignal.timeout(8500)
      });
      if (response.status === 404) missing.push({ id, at });
      else if (response.ok && (await response.json()).order?.id === id) found.push(id);
      else unknown.push({ id, status: response.status });
    } catch {
      unknown.push({ id, status: 0 });
    }
  }));
}
missing.sort((a, b) => a.at.localeCompare(b.at));
console.log(JSON.stringify({
  acknowledged: acknowledged.size,
  recovered: found.length,
  missing,
  unknown,
  earliestMissingAcknowledgement: missing[0]?.at ?? null
}, null, 2));
if (unknown.length || missing.length) process.exitCode = 1;
