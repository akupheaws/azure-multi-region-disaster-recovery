const ids = [
  'products', 'results', 'sort', 'catalog-query', 'search-form', 'show-search', 'clear-filters', 'empty-products',
  'show-bag', 'bag-count', 'bag-dialog', 'bag-title', 'bag-step', 'bag-empty', 'bag-items',
  'checkout-step', 'checkout-items', 'edit-bag', 'order-form', 'access-field', 'access-code',
  'receipt-step', 'receipt-summary', 'receipt-id', 'receipt-region', 'receipt-instance',
  'totals', 'subtotal', 'saved', 'start-checkout', 'place-order', 'continue-shopping', 'bag-status',
  'product-dialog', 'detail-image', 'detail-category', 'detail-title', 'detail-description', 'detail-finish',
  'detail-prices', 'detail-add', 'toast', 'store-region', 'api-state', 'writer-state'
];
const ui = Object.fromEntries(ids.map(id => [id, document.getElementById(id)]));
const money = new Intl.NumberFormat('en-US', { style: 'currency', currency: 'USD', maximumFractionDigits: 0 });
const displayRegions = { eastus2: 'East US 2', centralus: 'Central US', local: 'Local preview' };
const regionName = value => displayRegions[value] || value || '—';
const storageKey = 'northline.shopping.v2';
const skuPattern = /^[a-z][a-z0-9-]{1,39}$/;
const catalog = new Map();
let category = 'All';
let step = 'bag';
let busy = false;
let accessRequired = false;
let detail;
let toastTimer;

function validLine(line) {
  return line && typeof line.sku === 'string' && skuPattern.test(line.sku) &&
    Number.isInteger(line.quantity) && line.quantity >= 1 && line.quantity <= 5;
}

function readState() {
  try {
    const state = JSON.parse(localStorage.getItem(storageKey));
    const lines = Array.isArray(state?.lines) ? state.lines.filter(validLine).slice(0, 6) : [];
    const stored = state?.pending;
    const pending = /^[a-f0-9-]{36}$/.test(stored?.id ?? '') && Array.isArray(stored.items) &&
      stored.items.length > 0 && stored.items.length <= 6 && stored.items.every(validLine) &&
      JSON.stringify(stored.items) === JSON.stringify(lines) ? stored : undefined;
    return { lines, pending };
  } catch {
    return { lines: [] };
  }
}

const restored = readState();
const bag = new Map(restored.lines.map(line => [line.sku, line.quantity]));
let pending = restored.pending;

function node(tag, text = '', className = '') {
  const el = document.createElement(tag);
  el.textContent = text;
  if (className) el.className = className;
  return el;
}

function button(text, className, action, label) {
  const el = node('button', text, className);
  el.type = 'button';
  if (label) el.setAttribute('aria-label', label);
  el.addEventListener('click', action);
  return el;
}

function image(item, lazy = true) {
  const el = node('img');
  el.src = '/' + item.sku + '.jpg';
  el.alt = item.name;
  el.width = 554;
  el.height = 558;
  el.decoding = 'async';
  if (lazy) el.loading = 'lazy';
  return el;
}

function lines() {
  return [...bag].map(([sku, quantity]) => ({ sku, quantity }));
}

function retainBag() {
  try { localStorage.setItem(storageKey, JSON.stringify({ lines: lines(), pending })); } catch {}
}

function showToast(message) {
  clearTimeout(toastTimer);
  ui.toast.textContent = message;
  ui.toast.hidden = false;
  toastTimer = setTimeout(() => { ui.toast.hidden = true; }, 2600);
}

function showStatus(message = '') {
  ui['bag-status'].textContent = message;
  ui['bag-status'].hidden = !message;
}

function updateBag(sku, next) {
  if (busy || pending) return;
  if (next > 5) {
    showToast('The limit is five per product.');
    return;
  }
  if (next > 0) bag.set(sku, next);
  else bag.delete(sku);
  retainBag();
  renderBag();
}

function add(item) {
  if (pending) {
    openBag();
    showStatus('Retry your pending order before starting another.');
    return;
  }
  const quantity = bag.get(item.sku) ?? 0;
  updateBag(item.sku, quantity + 1);
  if (quantity < 5) showToast(item.name + ' added to your bag.');
}

function priceParts(container, item) {
  container.replaceChildren(node('strong', money.format(item.price)), node('s', money.format(item.retail)));
}

function openProduct(item) {
  detail = item;
  ui['detail-image'].src = '/' + item.sku + '.jpg';
  ui['detail-image'].alt = item.name;
  ui['detail-category'].textContent = item.category;
  ui['detail-title'].textContent = item.name;
  ui['detail-description'].textContent = item.description;
  ui['detail-finish'].textContent = item.finish;
  priceParts(ui['detail-prices'], item);
  ui['product-dialog'].showModal();
}

function renderProducts() {
  const search = ui['catalog-query'].value.trim().toLowerCase();
  const matches = [...catalog.values()].filter(item => (category === 'All' || item.category === category) &&
    [item.name, item.detail, item.finish, item.category, item.description].some(value => value.toLowerCase().includes(search)));

  if (ui.sort.value === 'price-up') matches.sort((a, b) => a.price - b.price);
  else if (ui.sort.value === 'price-down') matches.sort((a, b) => b.price - a.price);
  ui.results.textContent = matches.length + (matches.length === 1 ? ' product' : ' products');
  ui['empty-products'].hidden = matches.length > 0;
  ui.products.replaceChildren();
  for (const [index, item] of matches.entries()) {
    const card = node('article', '', 'product');
    card.dataset.sku = item.sku;
    const media = button('', 'product-photo', () => openProduct(item), 'View ' + item.name);
    media.append(image(item, index >= 3), node('span', 'Save ' + money.format(item.retail - item.price), 'saving'));
    const content = node('div', '', 'product-content');
    const title = node('h3');
    title.append(button(item.name, 'product-title', () => openProduct(item), 'Details for ' + item.name));
    const prices = node('div', '', 'prices');
    priceParts(prices, item);
    const addButton = button('Add to bag ', 'outline', () => add(item), 'Add ' + item.name + ' to bag');
    const plus = node('span', '＋');
    plus.setAttribute('aria-hidden', 'true');
    addButton.append(plus);
    content.append(
      node('p', item.category, 'category-label'), title,
      node('p', item.detail, 'product-description'), prices, addButton
    );
    card.append(media, content);
    ui.products.append(card);
  }
}

function applyCategory(next) {
  category = next;
  for (const filter of document.querySelectorAll('.categories button')) {
    filter.setAttribute('aria-pressed', String(filter.dataset.category === category));
  }
  if (catalog.size) renderProducts();
}

function quantityButton(item, delta, quantity) {
  const label = (delta < 0 ? 'Decrease' : 'Increase') + ' quantity of ' + item.name;
  const el = button(delta < 0 ? '−' : '+', '', () => {
    updateBag(item.sku, quantity + delta);
    const replacement = [...ui['bag-items'].querySelectorAll('button')].find(control => control.getAttribute('aria-label') === label);
    if (replacement && !replacement.disabled) replacement.focus();
  }, label);
  el.disabled = delta > 0 && quantity >= 5;
  return el;
}

function renderBag() {
  let count = 0;
  let total = 0;
  let saved = 0;
  ui['bag-items'].replaceChildren();
  ui['checkout-items'].replaceChildren();

  for (const [sku, quantity] of bag) {
    const item = catalog.get(sku);
    if (!item) continue;
    count += quantity;
    total += item.price * quantity;
    saved += (item.retail - item.price) * quantity;

    const body = node('div');
    const quantityControl = node('div', '', 'qty');
    quantityControl.append(quantityButton(item, -1, quantity), node('span', String(quantity)), quantityButton(item, 1, quantity));
    body.append(node('h3', item.name), node('p', item.finish, 'finish-text'), quantityControl,
      button('Remove', 'text-button remove', () => updateBag(sku, 0), 'Remove ' + item.name));
    const row = node('div', '', 'bag-line');
    row.append(image(item, false), body, node('span', money.format(item.price * quantity), 'line-price'));
    ui['bag-items'].append(row);

    const review = node('div', '', 'review-line');
    const title = node('div');
    title.append(node('h3', item.name), node('p', 'Quantity ' + quantity));
    review.append(title, node('strong', money.format(item.price * quantity)));
    ui['checkout-items'].append(review);
  }

  ui['bag-count'].textContent = count;
  ui['show-bag'].setAttribute('aria-label', 'Shopping bag, ' + count + (count === 1 ? ' item' : ' items'));
  ui.subtotal.textContent = money.format(total);
  ui.saved.textContent = money.format(saved);
  ui['bag-empty'].hidden = count !== 0;
  ui['start-checkout'].disabled = !count || busy;
  ui['place-order'].disabled = !count || busy;
  ui['edit-bag'].disabled = Boolean(pending || busy);
  ui['access-field'].hidden = !accessRequired;
  ui['access-code'].required = accessRequired;
  ui['place-order'].firstChild.nodeValue = busy ? 'Placing order… ' : pending ? 'Retry this order ' : 'Place test order ';
  return { count, total };
}

function showStep(next) {
  step = next;
  ui['bag-title'].textContent = { bag: 'Shopping bag', checkout: 'Checkout', receipt: 'Order confirmed' }[step];
  ui['bag-step'].hidden = step !== 'bag';
  ui['checkout-step'].hidden = step !== 'checkout';
  ui['receipt-step'].hidden = step !== 'receipt';
  ui['start-checkout'].hidden = step !== 'bag';
  ui['place-order'].hidden = step !== 'checkout';
  ui['continue-shopping'].hidden = step !== 'receipt';
  ui.totals.hidden = step === 'receipt';
  renderBag();
}

function openBag() {
  if (!busy) {
    showStep(pending ? 'checkout' : 'bag');
    showStatus('');
  }
  if (!ui['bag-dialog'].open) ui['bag-dialog'].showModal();
}

function updateHealth(status) {
  accessRequired = Boolean(status.accessRequired);
  ui['store-region'].textContent = regionName(status.region);
  ui['api-state'].textContent = status.regionalApi ? 'Online' : 'Unavailable';
  ui['writer-state'].textContent = status.checkoutReady ? 'Ready' : 'Reconnecting';
  ui['access-field'].hidden = !accessRequired;
  ui['access-code'].required = accessRequired;
}

async function refreshHealth() {
  try {
    const response = await fetch('/api/status', { signal: AbortSignal.timeout(4200) });
    if (!response.ok) throw new Error('Unavailable');
    updateHealth(await response.json());
  } catch {
    ui['api-state'].textContent = 'Reconnecting';
    ui['writer-state'].textContent = 'Reconnecting';
  } finally {
    setTimeout(refreshHealth, 5000);
  }
}

ui['order-form'].addEventListener('submit', async event => {
  event.preventDefault();
  if (!bag.size || busy || !catalog.size) return;
  pending ??= { id: crypto.randomUUID(), items: lines() };
  retainBag();
  busy = true;
  showStatus('');
  const { count, total } = renderBag();
  try {
    const response = await fetch('/api/orders', {
      method: 'POST',
      headers: { 'content-type': 'application/json', 'x-lab-key': ui['access-code'].value },
      body: JSON.stringify(pending),
      signal: AbortSignal.timeout(11500)
    });
    const body = await response.json().catch(() => ({}));
    if (!response.ok) {
      if (response.status < 500) pending = undefined;
      if (response.status === 403) {
        accessRequired = true;
        ui['access-field'].hidden = false;
        ui['access-code'].focus();
      }
      showStatus(body.message ?? 'Checkout is temporarily unavailable.');
      return;
    }
    if (body.order?.id !== pending.id) throw new Error('Receipt did not match this order.');
    ui['receipt-summary'].textContent = count + (count === 1 ? ' item' : ' items') + ' · ' + money.format(total) + ' test order';
    ui['receipt-id'].textContent = body.order.id;
    ui['receipt-region'].textContent = regionName(response.headers.get('x-storefront-region'));
    ui['receipt-instance'].textContent = response.headers.get('x-api-instance') || '—';
    bag.clear();
    pending = undefined;
    ui['access-code'].value = '';
    showStep('receipt');
    if (!ui['bag-dialog'].open) showToast('Order confirmed.');
  } catch {
    showStatus('Checkout is reconnecting. Retry this order to keep the same order ID.');
  } finally {
    busy = false;
    retainBag();
    renderBag();
  }
});

for (const control of document.querySelectorAll('[data-category]')) {
  control.addEventListener('click', () => applyCategory(control.dataset.category));
}
for (const close of document.querySelectorAll('[data-close]')) {
  close.addEventListener('click', () => close.closest('dialog').close());
}
ui['show-search'].addEventListener('click', () => {
  document.getElementById('shop').scrollIntoView();
  ui['catalog-query'].focus({ preventScroll: true });
});
ui['show-bag'].addEventListener('click', openBag);
ui['detail-add'].addEventListener('click', () => {
  ui['product-dialog'].close();
  if (detail) add(detail);
});
ui['catalog-query'].addEventListener('input', () => { if (catalog.size) renderProducts(); });
ui['search-form'].addEventListener('submit', event => {
  event.preventDefault();
  ui.results.scrollIntoView({ block: 'nearest' });
});
ui.sort.addEventListener('change', () => { if (catalog.size) renderProducts(); });
ui['clear-filters'].addEventListener('click', () => {
  ui['catalog-query'].value = '';
  applyCategory('All');
});
ui['start-checkout'].addEventListener('click', () => { showStatus(''); showStep('checkout'); });
ui['edit-bag'].addEventListener('click', () => { showStatus(''); showStep('bag'); });
ui['continue-shopping'].addEventListener('click', () => ui['bag-dialog'].close());

try {
  const response = await fetch('/api/catalog');
  if (!response.ok) throw new Error('Catalog unavailable.');
  for (const item of (await response.json()).items) catalog.set(item.sku, item);
  if (!pending) {
    for (const sku of bag.keys()) if (!catalog.has(sku)) bag.delete(sku);
    retainBag();
  }
  renderProducts();
  renderBag();
} catch {
  ui.results.textContent = 'The catalog is temporarily unavailable.';
  ui['start-checkout'].disabled = true;
}
void refreshHealth();
