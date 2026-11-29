'use strict';

// The seller dashboard. It asks the API one question per section, in
// parallel, and each section renders (or fails) on its own, so a slow or
// empty section never holds up or breaks the rest of the page.
//
// Everything that comes from the API (shop names, product titles) is put
// into the page as text, never as HTML.

// ------------------------------------------------------------ formatting

// Symbols and decimals of the six markets' currencies. Rupiah and dong have
// no minor unit in practice, and their amounts run to billions.
const CURRENCIES = {
  IDR: { symbol: 'Rp ', decimals: 0 },
  VND: { symbol: '₫', decimals: 0 },
  THB: { symbol: '฿', decimals: 2 },
  PHP: { symbol: '₱', decimals: 2 },
  MYR: { symbol: 'RM ', decimals: 2 },
  SGD: { symbol: 'S$', decimals: 2 },
};
const MARKETS = { ID: 'Indonesia', VN: 'Vietnam', TH: 'Thailand', PH: 'Philippines', MY: 'Malaysia', SG: 'Singapore' };
const SHOP_TYPES = { standard: 'Standard seller', preferred: 'Preferred seller', mall: 'Mall' };
const CAMPAIGNS = { search: 'Search ads', discovery: 'Discovery ads', shop: 'Shop ads' };
const DASH = '—';

const compactNumber = new Intl.NumberFormat('en-US', { notation: 'compact', maximumSignificantDigits: 3 });
const wholeNumber = new Intl.NumberFormat('en-US', { maximumFractionDigits: 0 });
const dayMonth = new Intl.DateTimeFormat('en-GB', { day: 'numeric', month: 'short', timeZone: 'UTC' });
const dayMonthYear = new Intl.DateTimeFormat('en-GB', { day: 'numeric', month: 'short', year: 'numeric', timeZone: 'UTC' });
const weekdayDayMonth = new Intl.DateTimeFormat('en-GB', { weekday: 'short', day: 'numeric', month: 'short', timeZone: 'UTC' });
const monthYear = new Intl.DateTimeFormat('en-GB', { month: 'short', year: 'numeric', timeZone: 'UTC' });

// Dates arrive as YYYY-MM-DD and mean that calendar day wherever the viewer
// is, so they are read and printed as UTC.
const asDate = (iso) => new Date(`${iso.slice(0, 10)}T00:00:00Z`);

function formatMoney(value, currencyCode, { compact = false } = {}) {
  if (value == null) return DASH;
  const currency = CURRENCIES[currencyCode] || { symbol: `${currencyCode} `, decimals: 2 };
  const size = Math.abs(value);
  const digits = compact && size >= 1e6
    ? compactNumber.format(size)
    : size.toLocaleString('en-US', { minimumFractionDigits: currency.decimals, maximumFractionDigits: currency.decimals });
  return (value < 0 ? '−' : '') + currency.symbol + digits;
}

function formatCount(value, { compact = false } = {}) {
  if (value == null) return DASH;
  return compact && Math.abs(value) >= 1e6 ? compactNumber.format(value) : wholeNumber.format(value);
}

function formatPercent(fraction, digits = 1) {
  return fraction == null ? DASH : `${(fraction * 100).toFixed(digits)}%`;
}

function formatPeriod(period) {
  if (period.days < 1) return 'No days in this period';
  return `${dayMonth.format(asDate(period.start))} – ${dayMonthYear.format(asDate(period.end))}`;
}

const titleCase = (text) => text.replace(/_/g, ' ').replace(/^\w/, (letter) => letter.toUpperCase());

// ------------------------------------------------------------------- DOM

// el('p', { class: 'note' }, 'text', child) builds an element. Strings among
// the children become text nodes; null and false are skipped.
function el(tag, attributes = {}, ...children) {
  const node = document.createElement(tag);
  for (const [name, value] of Object.entries(attributes)) {
    if (value == null || value === false) continue;
    if (name === 'class') node.className = value;
    else if (name === 'style') node.style.cssText = value;
    else node.setAttribute(name, value);
  }
  fill(node, ...children);
  return node;
}

// Replaces what is inside a node, with the same rules for children as el().
function fill(node, ...children) {
  node.replaceChildren(...children.flat().filter((child) => child != null && child !== false));
}

const byId = (id) => document.getElementById(id);
const cardBody = (card) => card.querySelector('.card-body');
const token = (name) => getComputedStyle(document.documentElement).getPropertyValue(name).trim();

function stat(label, value, { title, small = false, change } = {}) {
  return el('div', { class: small ? 'stat stat-small' : 'stat' },
    el('div', { class: 'stat-label' }, label),
    el('div', { class: 'stat-value', title }, value),
    change);
}

// A change against an earlier period: an arrow and a signed figure, then
// what it is compared with. Direction is in the arrow and the sign, not
// only in the colour.
function delta(change, comparedWith) {
  if (change == null) {
    return el('div', { class: 'delta', title: `No comparison: nothing was sold in the ${comparedWith}, or the data does not go back that far` }, `${DASH} vs ${comparedWith}`);
  }
  const up = change >= 0;
  return el('div', { class: `delta ${up ? 'delta-up' : 'delta-down'}` },
    el('b', {}, `${up ? '▲ +' : '▼ −'}${formatPercent(Math.abs(change))}`), ` vs ${comparedWith}`);
}

// A horizontal bar whose length is value / scale. Zero draws nothing.
function bar(value, scale, { colour = 'var(--series-1)', title, track = 'bar-track' } = {}) {
  const width = scale > 0 ? Math.min(100, (value / scale) * 100) : 0;
  return el('div', { class: track },
    value > 0 && el('div', { class: 'bar', style: `width:${width}%;background:${colour}`, title }));
}

function table(headers, rows, { tall = false } = {}) {
  const head = el('tr', {}, headers.map((header) => el('th', { class: header.class, scope: 'col' }, header.label)));
  const body = rows.map((cells) => el('tr', {}, cells.map((cell, column) => el('td', { class: headers[column].class }, cell))));
  return el('div', { class: tall ? 'table-scroll tall' : 'table-scroll' },
    el('table', { class: 'data-table' }, el('thead', {}, head), el('tbody', {}, body)));
}

// ---------------------------------------------------------------- charts

const charts = new Map();
// Cards whose chart the viewer has swapped for its table.
const showingTable = new Set();

// Draws a vertical hairline at the day the pointer is on, so the reader
// aims at a date rather than at a two-pixel line.
const crosshair = {
  id: 'crosshair',
  afterDatasetsDraw(chart) {
    const [active] = chart.getActiveElements();
    if (!active) return;
    const { ctx, chartArea } = chart;
    ctx.save();
    ctx.strokeStyle = token('--axis');
    ctx.lineWidth = 1;
    ctx.beginPath();
    ctx.moveTo(active.element.x, chartArea.top);
    ctx.lineTo(active.element.x, chartArea.bottom);
    ctx.stroke();
    ctx.restore();
  },
};

function chartOptions({ tooltipLines }) {
  const muted = token('--text-muted');
  return {
    responsive: true,
    maintainAspectRatio: false,
    animation: false,
    interaction: { mode: 'index', intersect: false },
    plugins: {
      legend: { display: false },
      tooltip: {
        displayColors: false,
        backgroundColor: token('--text'),
        titleColor: token('--surface'),
        bodyColor: token('--surface'),
        padding: 10,
        callbacks: {
          title: (items) => weekdayDayMonth.format(asDate(items[0].label)),
          label: (item) => tooltipLines(item.dataIndex),
        },
      },
    },
    scales: {
      x: {
        grid: { display: false },
        border: { color: token('--axis') },
        ticks: {
          color: muted,
          maxRotation: 0,
          autoSkipPadding: 18,
          callback(value) { return dayMonth.format(asDate(this.getLabelForValue(value))); },
        },
      },
      y: {
        beginAtZero: true,
        border: { display: false },
        grid: { color: token('--grid') },
        ticks: { color: muted, maxTicksLimit: 6, callback: (value) => compactNumber.format(value) },
      },
    },
  };
}

function discardChart(key) {
  charts.get(key)?.destroy();
  charts.delete(key);
}

// A chart with its table twin. The table holds every value the chart shows,
// and is what is shown when the chart library could not be loaded.
function figure(card, { caption, legend, height = '', chart, headers, rows }) {
  const key = card.id;
  discardChart(key);

  const chartAvailable = typeof Chart !== 'undefined';
  const asTable = !chartAvailable || showingTable.has(key);
  const toggle = chartAvailable && el('button', { type: 'button', class: 'link-button' }, asTable ? 'Show chart' : 'Show table');
  if (toggle) {
    toggle.addEventListener('click', () => {
      if (showingTable.has(key)) showingTable.delete(key); else showingTable.add(key);
      rerender(key);
    });
  }
  const tools = el('div', { class: 'figure-tools' },
    el('span', { class: 'muted' }, caption, !chartAvailable && ' The chart library could not be loaded, so this is the table.'),
    toggle);

  if (asTable) return [tools, table(headers, rows, { tall: true })];

  const canvas = el('canvas', { role: 'img', 'aria-label': caption });
  // Chart.js measures the canvas's box, so it is created once the canvas
  // is in the page.
  queueMicrotask(() => charts.set(key, new Chart(canvas, chart())));
  return [tools, legend, el('div', { class: `chart-box ${height}` }, canvas)];
}

// ------------------------------------------------------------------- API

// Every request the page makes, for the footer.
const queryLog = [];

class ApiError extends Error {
  constructor(status, detail) {
    super(typeof detail === 'string' ? detail : `The request failed (${status}).`);
    this.status = status;
  }
}

// Server-Timing: engine;dur=4.21, total;dur=5.02
function parseServerTiming(header) {
  const timings = {};
  for (const part of (header || '').split(',')) {
    const match = part.match(/^\s*([\w-]+);dur=([\d.]+)/);
    if (match) timings[match[1]] = Number(match[2]);
  }
  return timings;
}

async function ask(name, path, load = null) {
  const started = performance.now();
  const response = await fetch(path, { headers: { Accept: 'application/json' } });
  const body = await response.json().catch(() => null);
  const timings = parseServerTiming(response.headers.get('Server-Timing'));
  queryLog.push({ name, load, engine: timings.engine, total: timings.total, roundTrip: performance.now() - started });
  renderFooter();
  if (!response.ok) throw new ApiError(response.status, body && body.detail);
  return body;
}

// ----------------------------------------------------------------- state

// One load of the dashboard: a shop and a period. A new shop or a new
// period makes a new load, and answers that belong to an older one are
// dropped when they arrive.
let currentLoad = null;

// A period is the last N days up to the shop's "today", or two dates the
// seller picked. The page opens on the last 7 days.
const DEFAULT_PERIOD = { days: 7 };
// The longest range the API answers for.
const LONGEST_RANGE_DAYS = 366;

function periodQuery(period) {
  return period.days ? `days=${period.days}` : `start=${period.start}&end=${period.end}`;
}

function samePeriod(a, b) {
  return a.days === b.days && a.start === b.start && a.end === b.end;
}
// The last answer of each section, to draw it again without asking again
// (chart or table, light or dark).
const lastAnswer = new Map();

const SECTIONS = [
  { name: 'overview', card: 'shop-header', scoped: false, path: (shop) => `/api/shops/${shop}/overview`, render: renderOverview },
  { name: 'sales', card: 'card-sales', scoped: true, path: (shop, period) => `/api/shops/${shop}/sales?${periodQuery(period)}`, render: renderSales },
  { name: 'products', card: 'card-products', scoped: true, path: (shop, period) => `/api/shops/${shop}/products?${periodQuery(period)}&limit=10`, render: renderProducts },
  { name: 'traffic', card: 'card-traffic', scoped: true, path: (shop, period) => `/api/shops/${shop}/traffic?${periodQuery(period)}`, render: renderTraffic },
  { name: 'ads', card: 'card-ads', scoped: true, path: (shop, period) => `/api/shops/${shop}/ads?${periodQuery(period)}`, render: renderAds },
  { name: 'operations', card: 'card-operations', scoped: true, path: (shop, period) => `/api/shops/${shop}/operations?${periodQuery(period)}`, render: renderOperations },
  { name: 'wallet', card: 'card-wallet', scoped: true, path: (shop, period) => `/api/shops/${shop}/wallet?${periodQuery(period)}`, render: renderWallet },
  { name: 'stock alerts', card: 'card-stock', scoped: false, path: (shop) => `/api/shops/${shop}/stock-alerts?limit=10`, render: renderStock },
  { name: 'ratings', card: 'card-ratings', scoped: false, path: (shop) => `/api/shops/${shop}/ratings?limit=5`, render: renderRatings },
];

async function loadSection(section, load) {
  const card = byId(section.card);
  card.classList.add('is-loading');
  try {
    const answer = await ask(section.name, section.path(load.shop, load.period), load);
    if (load !== currentLoad) return;
    lastAnswer.set(section.card, { section, answer });
    section.render(answer, card);
  } catch (error) {
    if (load !== currentLoad) return;
    lastAnswer.delete(section.card);
    if (section.name === 'overview') {
      showChooser(error.status === 404 ? `There is no shop ${load.shop}.` : `The shop could not be loaded: ${error.message}`);
    } else {
      fill(cardBody(card), el('p', { class: 'problem' }, `This section could not be loaded. ${error.message}`));
    }
  }
  if (load === currentLoad) card.classList.remove('is-loading');
}

function rerender(cardId) {
  const last = lastAnswer.get(cardId);
  if (last) last.section.render(last.answer, byId(cardId));
}

function openShop(shop, { remember = true } = {}) {
  const period = currentLoad ? currentLoad.period : DEFAULT_PERIOD;
  currentLoad = { shop, period, purpose: `to open shop ${shop}` };
  showPeriodChoice(period);
  if (remember) history.pushState({ shop }, '', `?shop=${shop}`);
  lastAnswer.clear();
  byId('chooser').hidden = true;
  byId('dashboard').hidden = false;
  fill(byId('shop-header'));
  fill(byId('tiles'));
  fill(byId('wallet-balances'));
  for (const section of SECTIONS) {
    if (section.card.startsWith('card-')) fill(cardBody(byId(section.card)), el('p', { class: 'empty' }, 'Loading…'));
    loadSection(section, currentLoad);
  }
}

// Which of the 7, 30 and 90 day buttons is pressed. None is, for a range the
// seller picked.
function showPeriodChoice(period) {
  for (const button of document.querySelectorAll('.segmented button')) {
    button.setAttribute('aria-pressed', String(Number(button.dataset.days) === period.days));
  }
  showRangeProblem('');
}

function changePeriod(period) {
  if (!currentLoad || samePeriod(currentLoad.period, period)) return;
  const purpose = period.days ? `to show the last ${period.days} days` : `to show ${period.start} to ${period.end}`;
  currentLoad = { shop: currentLoad.shop, period, purpose };
  showPeriodChoice(period);
  for (const section of SECTIONS.filter((each) => each.scoped)) loadSection(section, currentLoad);
}

// ------------------------------------------------------------ date range

function showRangeProblem(message) {
  const problem = byId('range-problem');
  problem.textContent = message;
  problem.hidden = !message;
}

// The two date fields always show the period on the page, whichever way it
// was chosen, so a seller can start from the last 30 days and move one end.
function showRange(period) {
  byId('range-start').value = period.start;
  byId('range-end').value = period.end;
}

// Nothing later than the shop's "today" can be asked for.
function limitRange(asOfDate) {
  byId('range-start').max = asOfDate;
  byId('range-end').max = asOfDate;
}

function applyRange(event) {
  event.preventDefault();
  const start = byId('range-start').value;
  const end = byId('range-end').value;
  if (!start || !end) return showRangeProblem('Choose both dates.');
  if (start > end) return showRangeProblem('The first date is after the last.');
  const days = Math.round((asDate(end) - asDate(start)) / 86400000) + 1;
  if (days > LONGEST_RANGE_DAYS) return showRangeProblem(`Choose at most ${LONGEST_RANGE_DAYS} days.`);
  changePeriod({ start, end });
}

async function showChooser(message) {
  currentLoad = null;
  byId('dashboard').hidden = true;
  byId('chooser').hidden = false;
  if (message) byId('chooser-message').textContent = `${message} Pick one of the largest shops below, or search by name or ID above.`;
  try {
    const { shops } = await ask('shop list', '/api/shops?limit=12');
    fill(byId('chooser-list'), shops.map((shop) => {
      const button = el('button', { type: 'button' }, shopOption(shop));
      button.addEventListener('click', () => openShop(shop.shop_id));
      return el('li', {}, button);
    }));
  } catch (error) {
    byId('chooser-message').textContent = `The shops could not be loaded. ${error.message}`;
  }
}

// ----------------------------------------------------------- shop picker

function shopOption(shop) {
  return [
    el('span', { class: 'shop-option-name' }, shop.shop_name),
    el('span', { class: 'shop-option-meta' },
      `ID ${shop.shop_id} · ${MARKETS[shop.market_code] || shop.market_code} · ${SHOP_TYPES[shop.shop_type] || shop.shop_type}`),
  ];
}

function setUpPicker() {
  const input = byId('shop-search');
  const list = byId('shop-results');
  let options = [];
  let active = -1;
  let latestSearch = 0;
  let timer = null;

  const close = () => {
    list.hidden = true;
    input.setAttribute('aria-expanded', 'false');
    active = -1;
  };
  const highlight = (index) => {
    active = index;
    [...list.children].forEach((item, position) => item.setAttribute('aria-selected', String(position === active)));
    if (active >= 0) list.children[active].scrollIntoView({ block: 'nearest' });
  };
  const choose = (shop) => {
    input.value = '';
    input.blur();
    close();
    openShop(shop.shop_id);
  };
  const search = async () => {
    const mine = ++latestSearch;
    let shops;
    try {
      ({ shops } = await ask('shop search', `/api/shops?limit=8&q=${encodeURIComponent(input.value.trim())}`));
    } catch (error) {
      shops = [];
    }
    // An answer to an earlier keystroke may arrive after a later one's.
    if (mine !== latestSearch) return;
    options = shops;
    fill(list, (shops.length
      ? shops.map((shop) => {
        const item = el('li', { role: 'option', 'aria-selected': 'false' }, shopOption(shop));
        // mousedown, not click: it comes before the input loses focus.
        item.addEventListener('mousedown', (event) => { event.preventDefault(); choose(shop); });
        return item;
      })
      : el('li', { class: 'none' }, 'No shop matches.')));
    list.hidden = false;
    input.setAttribute('aria-expanded', 'true');
    active = -1;
  };

  input.addEventListener('input', () => {
    clearTimeout(timer);
    timer = setTimeout(search, 180);
  });
  input.addEventListener('focus', search);
  input.addEventListener('blur', close);
  input.addEventListener('keydown', (event) => {
    if (event.key === 'Escape') { close(); return; }
    if (list.hidden || !options.length) return;
    if (event.key === 'ArrowDown') { event.preventDefault(); highlight((active + 1) % options.length); }
    if (event.key === 'ArrowUp') { event.preventDefault(); highlight((active - 1 + options.length) % options.length); }
    if (event.key === 'Enter') { event.preventDefault(); choose(options[Math.max(active, 0)]); }
  });
}

// -------------------------------------------------------------- sections

function renderOverview(data) {
  limitRange(data.as_of_date);
  const { shop } = data;
  const currency = shop.currency_code;
  const active = shop.status === 'active';
  const refreshed = data.refreshed_at.replace('T', ' ').slice(0, 16);
  fill(byId('shop-header'),
    el('div', { class: 'shop-title' },
      el('h1', {}, shop.shop_name),
      el('span', { class: 'badge' }, SHOP_TYPES[shop.shop_type] || titleCase(shop.shop_type)),
      el('span', { class: `status ${active ? 'status-good' : 'status-warning'}` }, `${active ? '●' : '▲'} ${titleCase(shop.status)}`)),
    el('div', { class: 'shop-meta' },
      el('span', {}, `${MARKETS[shop.market_code] || shop.market_code} · ${currency}`),
      el('span', {}, shop.rating_average == null
        ? 'No ratings yet'
        : `★ ${shop.rating_average.toFixed(2)} (${formatCount(shop.rating_count)} ratings)`),
      el('span', {}, `${formatCount(shop.follower_count)} followers`),
      el('span', {}, `${formatCount(shop.active_products)} active products`),
      el('span', {}, `Joined ${monthYear.format(asDate(shop.joined_date))}`),
      el('span', {}, `${formatCount(data.penalty_points_quarter)} penalty points this quarter`),
      el('span', {}, `ID ${shop.shop_id}`)),
    el('div', { class: 'shop-asof' },
      `Figures up to ${dayMonthYear.format(asDate(data.as_of_date))}, which is "today" on this page. Refreshed ${refreshed} UTC.`));

  const periods = { today: 'Today', last_7_days: 'Last 7 days', last_30_days: 'Last 30 days' };
  fill(byId('tiles'), data.tiles.map((tile) => {
    const comparedWith = tile.compared_with.replace(/_/g, ' ');
    return el('div', { class: 'tile-group' },
      el('h3', {}, periods[tile.period]),
      el('div', { class: 'tile-pair' },
        stat('Sales', formatMoney(tile.sales.value, currency, { compact: true }),
          { title: formatMoney(tile.sales.value, currency), change: delta(tile.sales.change, comparedWith) }),
        stat('Orders', formatCount(tile.orders.value),
          { title: 'Cancelled orders are not counted', change: delta(tile.orders.change, comparedWith) })));
  }));
  // The balances are the shop's, not a period's: they come with the
  // overview and sit above the wallet card's movements.
  const compactMoney = (value) => formatMoney(value, currency, { compact: true });
  fill(byId('wallet-balances'),
    stat('Balance now', compactMoney(data.wallet_balance), { title: formatMoney(data.wallet_balance, currency) }),
    stat('Still in escrow', compactMoney(data.escrow_pending_amount),
      { title: `${formatMoney(data.escrow_pending_amount, currency)}, paid out as orders complete` }),
    stat('Ad credit', compactMoney(data.ad_credit_balance), { title: formatMoney(data.ad_credit_balance, currency) }));
  document.title = `${shop.shop_name} · Business Insights`;
}

function renderSales(data, card) {
  const currency = data.currency_code;
  const { totals, change, series } = data;
  byId('period-caption').textContent = formatPeriod(data.period);
  showRange(data.period);
  const before = `previous ${data.period.days} days`;
  const stats = el('div', { class: 'stat-row' },
    stat('Sales', formatMoney(totals.sales_amount, currency, { compact: true }),
      { title: formatMoney(totals.sales_amount, currency), change: delta(change.sales_amount, before) }),
    stat('Orders', formatCount(totals.orders), { title: 'Cancelled orders are not counted', change: delta(change.orders, before) }),
    stat('Units sold', formatCount(totals.units_sold), { change: delta(change.units_sold, before) }),
    stat('Average order', formatMoney(totals.average_order_value, currency, { compact: true }),
      { title: formatMoney(totals.average_order_value, currency), change: delta(change.average_order_value, before) }));

  if (!totals.orders) {
    discardChart(card.id);
    fill(cardBody(card), stats, el('p', { class: 'empty' }, 'No sales in this period.'));
    return;
  }
  fill(cardBody(card), stats, figure(card, {
    caption: `Sales per day in ${currency}.`,
    headers: [{ label: 'Day' }, { label: 'Sales', class: 'num' }, { label: 'Orders', class: 'num' }, { label: 'Units', class: 'num' }],
    rows: series.map((day) => [weekdayDayMonth.format(asDate(day.date)), formatMoney(day.sales_amount, currency),
      formatCount(day.orders), formatCount(day.units_sold)]),
    chart: () => ({
      type: 'line',
      data: {
        labels: series.map((day) => day.date),
        datasets: [{
          data: series.map((day) => day.sales_amount),
          borderColor: token('--series-1'),
          borderWidth: 2,
          borderJoinStyle: 'round',
          // A wash under the line, not a block of colour: the series
          // colour at a tenth of its strength.
          backgroundColor: `${token('--series-1')}1a`,
          fill: true,
          pointRadius: 0,
          pointHoverRadius: 4,
          pointHoverBackgroundColor: token('--series-1'),
          pointHoverBorderColor: token('--surface'),
          pointHoverBorderWidth: 2,
        }],
      },
      options: chartOptions({
        tooltipLines: (index) => [
          `${formatMoney(series[index].sales_amount, currency)} sales`,
          `${formatCount(series[index].orders)} orders`,
        ],
      }),
      plugins: [crosshair],
    }),
  }));
}

function renderProducts(data, card) {
  const currency = data.currency_code;
  if (!data.products.length) {
    fill(cardBody(card), el('p', { class: 'empty' }, 'No product was viewed or sold in this period.'));
    return;
  }
  const largest = Math.max(...data.products.map((product) => product.sales_amount));
  fill(cardBody(card), table(
    [{ label: '#', class: 'rank' }, { label: 'Product' }, { label: 'Sales', class: 'num' }, { label: 'Units', class: 'num' },
      { label: 'Views', class: 'num wide-only' }, { label: 'Added to cart', class: 'num wide-only' }],
    data.products.map((product, index) => [
      String(index + 1),
      [el('div', { class: 'cell-title' }, product.product_title),
        bar(product.sales_amount, largest, { track: 'inline-bar' })],
      el('span', { title: formatMoney(product.sales_amount, currency) }, formatMoney(product.sales_amount, currency, { compact: true })),
      formatCount(product.units_sold),
      formatCount(product.page_views),
      formatCount(product.add_to_carts),
    ])));
}

function renderTraffic(data, card) {
  const { totals, rates } = data;
  if (!totals.visits && !totals.orders) {
    fill(cardBody(card), el('p', { class: 'empty' }, 'No visits in this period.'));
    return;
  }
  // Three steps of one colour: the stages are an order, not three things.
  const stage = (label, count, colour) => el('div', { class: 'funnel-stage' },
    el('span', {}, label),
    bar(count, totals.visits, { colour, title: `${label}: ${formatCount(count)}` }),
    el('span', { class: 'figure' }, formatCount(count, { compact: true })));
  fill(cardBody(card), 
    stage('Visits', totals.visits, 'var(--stage-1)'),
    el('div', { class: 'funnel-step' }, `↓ ${formatPercent(rates.visit_to_cart)} added to cart`),
    stage('Added to cart', totals.add_to_carts, 'var(--stage-2)'),
    el('div', { class: 'funnel-step' }, `↓ ${formatPercent(rates.cart_to_order)} went on to order`),
    stage('Orders', totals.orders, 'var(--stage-3)'),
    el('div', { class: 'stat-row', style: 'margin:16px 0 0' },
      stat('Conversion', formatPercent(rates.visit_to_order, 2), { small: true }),
      stat('Page views', formatCount(totals.page_views, { compact: true }), { small: true, title: formatCount(totals.page_views) }),
      stat('Impressions', formatCount(totals.impressions, { compact: true }), { small: true, title: formatCount(totals.impressions) })),
    el('p', { class: 'note' }, 'Visits are counted per product and per day: someone who looks at two products, or comes on two days, counts twice. Conversion is orders per visit.'));
}

function renderAds(data, card) {
  const currency = data.currency_code;
  const { totals, campaigns } = data;
  if (!campaigns.length) {
    fill(cardBody(card), el('p', { class: 'empty' }, 'No advertising in this period.'));
    return;
  }
  const scale = Math.max(...campaigns.map((campaign) => Math.max(campaign.spend, campaign.sales_amount)));
  const roas = (figures) => (figures.return_on_ad_spend == null ? DASH : `${figures.return_on_ad_spend.toFixed(1)}×`);
  fill(cardBody(card), 
    el('div', { class: 'stat-row' },
      stat('Ad spend', formatMoney(totals.spend, currency, { compact: true }), { small: true, title: formatMoney(totals.spend, currency) }),
      stat('Sales from ads', formatMoney(totals.sales_amount, currency, { compact: true }), { small: true, title: formatMoney(totals.sales_amount, currency) }),
      stat('Return on ad spend', roas(totals), { small: true, title: 'Sales from ads divided by ad spend' })),
    el('div', { class: 'legend' },
      el('span', {}, el('i', { class: 'swatch', style: 'background:var(--series-1)' }), 'Ad spend'),
      el('span', {}, el('i', { class: 'swatch', style: 'background:var(--series-2)' }), 'Sales from ads')),
    campaigns.map((campaign) => el('div', { class: 'campaign' },
      el('div', { class: 'campaign-head' },
        el('b', {}, CAMPAIGNS[campaign.campaign_type] || titleCase(campaign.campaign_type)),
        el('span', {}, `Return ${roas(campaign)}`)),
      el('div', { class: 'campaign-bar' },
        bar(campaign.spend, scale, { title: `Ad spend: ${formatMoney(campaign.spend, currency)}` }),
        el('span', { class: 'figure' }, formatMoney(campaign.spend, currency, { compact: true }))),
      el('div', { class: 'campaign-bar' },
        bar(campaign.sales_amount, scale, { colour: 'var(--series-2)', title: `Sales from ads: ${formatMoney(campaign.sales_amount, currency)}` }),
        el('span', { class: 'figure' }, formatMoney(campaign.sales_amount, currency, { compact: true }))),
      el('div', { class: 'cell-sub', style: 'margin-top:4px' },
        `${formatCount(campaign.clicks)} clicks · ${formatPercent(campaign.click_through_rate, 2)} click-through · `
        + `${formatMoney(campaign.cost_per_click, currency)} per click · ${formatCount(campaign.orders)} orders`))));
}

const OPERATIONS = {
  late_shipment_rate: { name: 'Late shipment rate', counted: 'shipments were late' },
  non_fulfilment_rate: { name: 'Non-fulfilment rate', counted: 'orders were cancelled by the shop' },
  chat_response_rate: { name: 'Chat response rate', counted: 'chats were answered within 12 hours' },
};

function renderOperations(data, card) {
  const meters = data.metrics.map((metric) => {
    const labels = OPERATIONS[metric.key];
    const below = metric.good_when === 'below';
    // A rate that should stay low is drawn against twice its limit, so the
    // limit sits mid-bar; one that should stay high is drawn against 100%.
    const scale = below ? metric.target * 2 : 1;
    const state = metric.on_target == null ? 'unknown' : metric.on_target ? 'good' : 'critical';
    const verdict = {
      unknown: el('span', { class: 'status' }, 'No activity'),
      good: el('span', { class: 'status status-good' }, '✓ On target'),
      critical: el('span', { class: 'status status-critical' }, below ? '✕ Above the limit' : '✕ Below the target'),
    }[state];
    return el('div', { class: `meter is-${state}` },
      el('div', { class: 'meter-head' },
        el('span', { class: 'meter-name' }, labels.name),
        el('span', {}, el('span', { class: 'meter-figure' }, formatPercent(metric.value)), verdict)),
      el('div', { class: 'meter-track' },
        metric.value != null && el('div', { class: 'meter-fill', style: `width:${Math.min(100, (metric.value / scale) * 100)}%` }),
        el('div', { class: 'meter-target', style: `left:calc(${(metric.target / scale) * 100}% - 1px)` })),
      el('div', { class: 'cell-sub' },
        `${formatCount(metric.count)} of ${formatCount(metric.out_of)} ${labels.counted} · `
        + `${below ? 'keep under' : 'keep over'} ${formatPercent(metric.target, 0)}`));
  });
  const average = (value, unit) => (value == null ? DASH : `${value.toFixed(1)} ${unit}`);
  fill(cardBody(card), 
    meters,
    el('div', { class: 'stat-row', style: 'margin:14px 0 0' },
      stat('Time to ship', average(data.average_hours_to_ship, 'h'), { small: true, title: 'Average, from order to handover' }),
      stat('First chat reply', average(data.average_first_response_minutes, 'min'), { small: true, title: 'Average' }),
      stat('Return requests', formatCount(data.returns_requested), { small: true })));
}

function renderWallet(data, card) {
  const currency = data.currency_code;
  const { totals, movements } = data;
  if (!movements.some((day) => day.closing_balance != null)) {
    discardChart(card.id);
    fill(cardBody(card), el('p', { class: 'empty' }, 'No money moved in this period.'));
    return;
  }
  // The table stores money out as positive amounts; here it reads as a minus.
  const out = (value) => formatMoney(-value, currency);
  const breakdown = el('dl', { class: 'breakdown' },
    el('dt', {}, 'Income from orders'), el('dd', {}, formatMoney(totals.order_income, currency)),
    el('dt', {}, 'Withdrawals'), el('dd', {}, out(totals.withdrawals)),
    el('dt', {}, 'Ad top-ups'), el('dd', {}, out(totals.ad_top_ups)),
    el('dt', {}, 'Penalties'), el('dd', {}, out(totals.penalties)),
    el('dt', {}, 'Adjustments'), el('dd', {}, formatMoney(totals.adjustments, currency)),
    el('dt', { class: 'total' }, 'Net change'), el('dd', { class: 'total' }, formatMoney(totals.net_change, currency)));

  fill(cardBody(card), figure(card, {
    caption: `Net movement per day in ${currency}: what came in minus what went out.`,
    height: 'short',
    legend: el('div', { class: 'legend' },
      el('span', {}, el('i', { class: 'swatch', style: 'background:var(--series-1)' }), 'More in than out'),
      el('span', {}, el('i', { class: 'swatch', style: 'background:var(--negative)' }), 'More out than in')),
    headers: [{ label: 'Day' }, { label: 'In from orders', class: 'num' }, { label: 'Net change', class: 'num' },
      { label: 'Balance after', class: 'num' }],
    rows: movements.filter((day) => day.closing_balance != null).map((day) => [
      weekdayDayMonth.format(asDate(day.date)), formatMoney(day.order_income, currency),
      formatMoney(day.net_change, currency), formatMoney(day.closing_balance, currency)]),
    chart: () => ({
      type: 'bar',
      data: {
        labels: movements.map((day) => day.date),
        datasets: [{
          data: movements.map((day) => day.net_change),
          backgroundColor: movements.map((day) => token(day.net_change < 0 ? '--negative' : '--series-1')),
          maxBarThickness: 24,
          // Rounded at the end that carries the value, square at zero.
          borderRadius: 4,
          borderSkipped: 'start',
        }],
      },
      options: chartOptions({
        tooltipLines: (index) => [
          `${formatMoney(movements[index].net_change, currency)} net change`,
          `${formatMoney(movements[index].order_income, currency)} in from orders`,
          `${formatMoney(movements[index].withdrawals, currency)} withdrawn`,
        ],
      }),
      plugins: [crosshair],
    }),
  }), breakdown);
}

function renderStock(data, card) {
  const { totals, alerts } = data;
  if (!totals.alerts) {
    fill(cardBody(card), el('p', { class: 'empty' }, 'Nothing is out of stock or running low.'));
    return;
  }
  const level = (alert) => (alert.alert_level === 'out_of_stock'
    ? el('span', { class: 'status status-critical' }, '✕ Out of stock')
    : el('span', { class: 'status status-warning' }, '▲ Low stock'));
  fill(cardBody(card), 
    el('div', { class: 'stat-row' },
      stat('Out of stock', formatCount(totals.out_of_stock), { small: true }),
      stat('Running low', formatCount(totals.low_stock), { small: true })),
    table(
      [{ label: 'Product' }, { label: 'In stock', class: 'num' }, { label: 'Sold in 30 days', class: 'num wide-only' },
        { label: 'Days left', class: 'num' }, { label: 'Status' }],
      alerts.map((alert) => [
        [el('div', { class: 'cell-title' }, alert.product_title),
          el('div', { class: 'cell-sub' }, `${alert.variant_name} · ${alert.sku}`)],
        formatCount(alert.quantity_on_hand),
        formatCount(alert.units_sold_30d),
        alert.days_of_cover == null ? DASH : alert.days_of_cover.toFixed(1),
        level(alert),
      ])),
    totals.alerts > alerts.length
      && el('p', { class: 'note' }, `The ${alerts.length} most urgent of ${formatCount(totals.alerts)}: out of stock first, then the fastest sellers.`));
}

function renderRatings(data, card) {
  const rated = data.stars.reduce((sum, star) => sum + star.count, 0);
  if (!rated) {
    fill(cardBody(card), el('p', { class: 'empty' }, 'No ratings yet.'));
    return;
  }
  fill(cardBody(card), 
    el('div', { class: 'rating-head' },
      el('span', { class: 'rating-figure' }, data.rating_average == null ? DASH : `${data.rating_average.toFixed(2)} ★`),
      el('span', { class: 'muted' },
        `${formatCount(data.rating_count)} ratings on ${formatCount(data.rated_products)} products · ${formatPercent(data.reply_rate, 0)} replied to`)),
    data.stars.map((star) => el('div', { class: 'star-row' },
      el('span', {}, `${star.stars} ★`),
      bar(star.count, rated, { title: `${star.stars} stars: ${formatCount(star.count)}` }),
      el('span', { class: 'figure' }, `${formatCount(star.count)} · ${formatPercent(star.count / rated, 0)}`))),
    el('h3', { class: 'subheading' }, 'Lowest rated products'),
    table(
      [{ label: 'Product' }, { label: 'Rating', class: 'num' }, { label: 'Ratings', class: 'num' }, { label: 'Replied', class: 'num wide-only' }],
      data.lowest_rated_products.map((product) => [
        el('div', { class: 'cell-title' }, product.product_title),
        `${product.rating_average.toFixed(2)} ★`,
        formatCount(product.rating_count),
        formatCount(product.replied_count),
      ])));
}

// ---------------------------------------------------------------- footer

const median = (values) => {
  const sorted = [...values].sort((a, b) => a - b);
  return sorted.length ? sorted[Math.floor((sorted.length - 1) / 2)] : null;
};
const milliseconds = (value) => (value == null ? DASH : `${value < 10 ? value.toFixed(1) : Math.round(value)} ms`);

// How many queries the page made and how long they took: in the engine, in
// the API as a whole, and as seen from this browser.
function renderFooter() {
  const load = currentLoad;
  const shown = load ? queryLog.filter((query) => query.load === load) : queryLog;
  const engine = shown.map((query) => query.engine).filter((value) => value != null);
  const slowest = shown.reduce((worst, query) => (worst == null || (query.engine || 0) > (worst.engine || 0) ? query : worst), null);
  const scope = `${shown.length} ${shown.length === 1 ? 'query' : 'queries'}${load ? ` ${load.purpose}` : ''}`;
  byId('query-summary').textContent = shown.length
    ? `${scope} · in the engine: median ${milliseconds(median(engine))}, slowest ${milliseconds(slowest.engine)} (${slowest.name}) · `
      + `in the browser: median ${milliseconds(median(shown.map((query) => query.roundTrip)))} · `
      + `${queryLog.length} since the page opened`
    : 'No queries yet.';
  fill(byId('query-table'), 
    el('thead', {}, el('tr', {},
      el('th', { scope: 'col' }, 'Query'), el('th', { scope: 'col', class: 'num' }, 'Engine'),
      el('th', { scope: 'col', class: 'num' }, 'API total'), el('th', { scope: 'col', class: 'num' }, 'Browser'))),
    el('tbody', {}, shown.map((query) => el('tr', {},
      el('td', {}, query.name), el('td', { class: 'num' }, milliseconds(query.engine)),
      el('td', { class: 'num' }, milliseconds(query.total)), el('td', { class: 'num' }, milliseconds(query.roundTrip))))));
}

// ------------------------------------------------------------------ start

function shopInAddress() {
  const shop = new URLSearchParams(location.search).get('shop');
  return /^\d{1,19}$/.test(shop || '') ? shop : null;
}

function start() {
  setUpPicker();
  for (const button of document.querySelectorAll('.segmented button')) {
    button.addEventListener('click', () => changePeriod({ days: Number(button.dataset.days) }));
  }
  byId('range-form').addEventListener('submit', applyRange);
  // Chart colours are read from the page's tokens when a chart is drawn, so
  // a change between light and dark needs the charts drawn again.
  matchMedia('(prefers-color-scheme: dark)').addEventListener('change', () => {
    for (const cardId of [...charts.keys()]) rerender(cardId);
  });
  addEventListener('popstate', () => {
    const shop = shopInAddress();
    if (shop) openShop(shop, { remember: false }); else showChooser();
  });
  const shop = shopInAddress();
  if (shop) openShop(shop, { remember: false }); else showChooser();
}

start();
