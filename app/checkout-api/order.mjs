const uuid = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
const skuPattern = /^[a-z][a-z0-9-]{1,39}$/;
const bootStock = ['field-headphones', 'switch-keyboard', 'arc-mouse', 'pulse-speaker', 'link-dock', 'studio-desk-mat'];

export class OrderError extends Error {
  constructor(status, code, message) {
    super(message);
    this.status = status;
    this.code = code;
  }
}

export function orderId(value) {
  if (typeof value !== 'string' || !uuid.test(value)) {
    throw new OrderError(400, 'invalid_order_id', 'Use a valid order ID.');
  }
  return value.toLowerCase();
}

export function checkoutInput(value) {
  const id = orderId(value?.id);
  const lines = Object.hasOwn(value, 'items') ? value.items : [{ sku: value.sku, quantity: value.quantity }];
  if (!Array.isArray(lines) || lines.length < 1 || lines.length > 6) {
    throw new OrderError(400, 'invalid_order', 'Choose one to six products.');
  }
  const unique = new Set();
  const items = lines.map(line => {
    const { sku, quantity } = line ?? {};
    if (typeof sku !== 'string' || !skuPattern.test(sku) ||
        !Number.isInteger(quantity) || quantity < 1 || quantity > 5 || unique.has(sku)) {
      throw new OrderError(400, 'invalid_order', 'Use one entry per product and a quantity from 1 to 5.');
    }
    unique.add(sku);
    return { sku, quantity };
  });
  items.sort((a, b) => a.sku.localeCompare(b.sku, 'en'));
  return { id, items };
}

export function memoryStore({ stock = 500, region = 'local', now = () => new Date() } = {}) {
  const inventory = new Map(bootStock.map(sku => [sku, stock]));
  const orders = new Map();
  return {
    async ready() { return true; },
    async get(id) { return orders.get(id) ?? null; },
    async place({ id, items }) {
      const existing = orders.get(id);
      if (existing) {
        if (JSON.stringify(existing.items) !== JSON.stringify(items)) {
          throw new OrderError(409, 'order_conflict', 'This order ID belongs to a different checkout.');
        }
        return { order: existing, replay: true };
      }

      if (items.some(({ sku, quantity }) => (inventory.get(sku) ?? 0) < quantity)) {
        throw new OrderError(409, 'out_of_stock', 'One or more items are out of stock in that quantity.');
      }
      for (const { sku, quantity } of items) inventory.set(sku, inventory.get(sku) - quantity);
      const order = { id, items, region, recordedAt: now().toISOString() };
      if (items.length === 1) Object.assign(order, items[0]);
      orders.set(id, order);
      return { order, replay: false };
    }
  };
}
