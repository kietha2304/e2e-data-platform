'use strict';

// The seller page: what one shop sees of itself, in six tabs. Loaded after
// common.js, which has the formatting, the charts and everything about tabs
// and cards.

// ---------------------------------------------------------------- period

// The last N days up to the shop's "today", or two dates the seller picked.
const DAYS = ['7', '30', '90'];
const DEFAULT_DAYS = '7';
// The longest range the API answers for.
const LONGEST_RANGE_DAYS = 366;

const periodOf = ({ days, start, end }) => (days ? { days } : { start, end });

function showRangeProblem(message) {
  const problem = byId('range-problem');
  problem.textContent = message;
  problem.hidden = !message;
}

function applyRange(event) {
  event.preventDefault();
  const start = byId('range-start').value;
  const end = byId('range-end').value;
  if (!start || !end) return showRangeProblem('Choose both dates.');
  if (start > end) return showRangeProblem('The first date is after the last.');
  const days = Math.round((asDate(end) - asDate(start)) / 86400000) + 1;
  if (days > LONGEST_RANGE_DAYS) return showRangeProblem(`Choose at most ${LONGEST_RANGE_DAYS} days.`);
  return show({ days: '', start, end });
}

// The two date fields always show the period on the page, whichever way it
// was chosen, so a seller can start from the last 30 days and move one end.
// Nothing later than the shop's "today" can be asked for.
function showPeriod(answer) {
  byId('period-caption').textContent = formatPeriod(answer.period);
  byId('range-start').value = answer.period.start;
  byId('range-end').value = answer.period.end;
  byId('range-start').max = answer.as_of_date;
  byId('range-end').max = answer.as_of_date;
}

// ------------------------------------------------------------------ shop

// The shop the page is about, once its overview has been read.
let knownShop = null;

function showShop(answer) {
  knownShop = answer.shop;
  const { shop_name: name, market_code: market, currency_code: currency } = knownShop;
  byId('who').textContent = `${name} · ${MARKETS[market] || market} · ${currency}`;
  document.title = pageTitle(shown, page.tabs.find((tab) => tab.id === shown.tab));
}

const isKnown = (shop) => knownShop && String(knownShop.shop_id) === String(shop);
const pageTitle = ({ shop }, tab) => `${tab.name} · ${isKnown(shop) ? knownShop.shop_name : 'Seller Centre'}`;

// A tab without the overview on it still has to say whose figures it shows.
async function identify(shop, load) {
  if (isKnown(shop)) return;
  byId('who').textContent = `Shop ${shop}`;
  try {
    const answer = await ask('Shop', `/api/shops/${shop}/overview`, load);
    if (shown && shown.shop === shop) showShop(answer);
  } catch (error) {
    // The cards say what is wrong; an unknown shop leads back to the list.
  }
}

// -------------------------------------------------------------- overview

function renderOverview(data) {
  const { shop } = data;
  const currency = shop.currency_code;
  const active = shop.status === 'active';
  const refreshed = data.refreshed_at.replace('T', ' ').slice(0, 16);
  const periods = { today: 'Today', last_7_days: 'Last 7 days', last_30_days: 'Last 30 days' };
  return [
    el('div', { class: 'shop-title' },
      el('span', { class: 'badge' }, SHOP_TYPES[shop.shop_type] || titleCase(shop.shop_type)),
      el('span', { class: `status ${active ? 'status-good' : 'status-warning'}` }, `${active ? '●' : '▲'} ${titleCase(shop.status)}`)),
    el('div', { class: 'shop-meta' },
      el('span', {}, shop.rating_average == null
        ? 'No ratings yet'
        : `★ ${shop.rating_average.toFixed(2)} (${formatCount(shop.rating_count)} ratings)`),
      el('span', {}, `${formatCount(shop.follower_count)} followers`),
      el('span', {}, `${formatCount(shop.active_products)} active products`),
      el('span', {}, `Joined ${monthYear.format(asDate(shop.joined_date))}`),
      el('span', {}, `${formatCount(data.penalty_points_quarter)} penalty points this quarter`),
      el('span', {}, `ID ${shop.shop_id}`)),
    el('div', { class: 'tiles' }, data.tiles.map((tile) => {
      const comparedWith = tile.compared_with.replace(/_/g, ' ');
      return el('div', { class: 'tile-group' },
        el('h3', {}, periods[tile.period]),
        el('div', { class: 'tile-pair' },
          stat('Sales', formatMoney(tile.sales.value, currency, { compact: true }),
            { title: formatMoney(tile.sales.value, currency), change: delta(tile.sales.change, comparedWith) }),
          stat('Orders', formatCount(tile.orders.value),
            { title: 'Cancelled orders are not counted', change: delta(tile.orders.change, comparedWith) })));
    })),
    note(`Figures up to ${dayMonthYear.format(asDate(data.as_of_date))}, which is "today" on this page. Refreshed ${refreshed} UTC.`),
  ];
}

function renderSales(data, card) {
  const currency = data.currency_code;
  const { totals, change, series } = data;
  const money = (value) => formatMoney(value, currency);
  const before = `previous ${data.period.days} days`;
  const figures = stats(
    stat('Sales', formatMoney(totals.sales_amount, currency, { compact: true }),
      { title: money(totals.sales_amount), change: delta(change.sales_amount, before) }),
    stat('Orders', formatCount(totals.orders), { title: 'Cancelled orders are not counted', change: delta(change.orders, before) }),
    stat('Units sold', formatCount(totals.units_sold), { change: delta(change.units_sold, before) }),
    stat('Average order', formatMoney(totals.average_order_value, currency, { compact: true }),
      { title: money(totals.average_order_value), change: delta(change.average_order_value, before) }));
  if (!totals.orders) return [figures, el('p', { class: 'empty' }, 'No sales in this period.')];
  return [figures, lines(card, series, {
    day: 'date',
    caption: `Sales per day in ${currency}.`,
    format: money,
    series: [{ label: 'Sales', colour: '--series-1', column: 'sales_amount' }],
    extra: (day) => [`Orders: ${formatCount(day.orders)}`],
    headers: [text('Day'), num('Sales'), num('Orders'), num('Units')],
    cells: (day) => [weekdayDayMonth.format(asDate(day.date)), money(day.sales_amount), formatCount(day.orders), formatCount(day.units_sold)],
  })];
}

function renderStock(data) {
  const { totals, alerts } = data;
  if (!totals.alerts) return el('p', { class: 'empty' }, 'Nothing is out of stock or running low.');
  const level = (alert) => (alert.alert_level === 'out_of_stock'
    ? el('span', { class: 'status status-critical' }, '✕ Out of stock')
    : el('span', { class: 'status status-warning' }, '▲ Low stock'));
  return [
    stats(
      stat('Out of stock', formatCount(totals.out_of_stock), { small: true }),
      stat('Running low', formatCount(totals.low_stock), { small: true })),
    table(
      [text('Product'), num('In stock'), num('Sold in 30 days', 'wide-only'), num('Days left'), text('Status')],
      alerts.map((alert) => [
        named(alert.product_title, `${alert.variant_name} · ${alert.sku}`),
        formatCount(alert.quantity_on_hand),
        formatCount(alert.units_sold_30d),
        alert.days_of_cover == null ? DASH : alert.days_of_cover.toFixed(1),
        level(alert),
      ])),
    totals.alerts > alerts.length
      && note(`The ${alerts.length} most urgent of ${formatCount(totals.alerts)}: out of stock first, then the fastest sellers.`),
  ];
}

// ----------------------------------------------------------------- sales

function renderProducts(data) {
  const currency = data.currency_code;
  if (!data.products.length) return el('p', { class: 'empty' }, 'No product was viewed or sold in this period.');
  const largest = Math.max(...data.products.map((product) => product.sales_amount));
  return table(
    [text('#', 'rank'), text('Product'), num('Sales'), num('Units'), num('Views', 'wide-only'), num('Added to cart', 'wide-only')],
    data.products.map((product, index) => [
      String(index + 1),
      named(product.product_title, null, product.sales_amount, largest),
      el('span', { title: formatMoney(product.sales_amount, currency) }, formatMoney(product.sales_amount, currency, { compact: true })),
      formatCount(product.units_sold),
      formatCount(product.page_views),
      formatCount(product.add_to_carts),
    ]));
}

function renderTraffic(data) {
  const { totals, rates } = data;
  if (!totals.visits && !totals.orders) return el('p', { class: 'empty' }, 'No visits in this period.');
  // Three steps of one colour: the stages are an order, not three things.
  const stage = (label, count, colour) => el('div', { class: 'funnel-stage' },
    el('span', {}, label),
    bar(count, totals.visits, { colour, title: `${label}: ${formatCount(count)}` }),
    el('span', { class: 'figure' }, formatCount(count, { compact: true })));
  return [
    stage('Visits', totals.visits, 'var(--stage-1)'),
    el('div', { class: 'funnel-step' }, `↓ ${formatPercent(rates.visit_to_cart)} added to cart`),
    stage('Added to cart', totals.add_to_carts, 'var(--stage-2)'),
    el('div', { class: 'funnel-step' }, `↓ ${formatPercent(rates.cart_to_order)} went on to order`),
    stage('Orders', totals.orders, 'var(--stage-3)'),
    el('div', { class: 'stat-row', style: 'margin:18px 0 0' },
      stat('Conversion', formatPercent(rates.visit_to_order, 2), { small: true }),
      stat('Page views', formatCount(totals.page_views, { compact: true }), { small: true, title: formatCount(totals.page_views) }),
      stat('Impressions', formatCount(totals.impressions, { compact: true }), { small: true, title: formatCount(totals.impressions) })),
    note('Visits are counted per product and per day: someone who looks at two products, or comes on two days, counts twice. Conversion is orders per visit.'),
  ];
}

// ------------------------------------------------------------- customers

function renderRatings(data) {
  const rated = data.stars.reduce((total, star) => total + star.count, 0);
  if (!rated) return el('p', { class: 'empty' }, 'No ratings yet.');
  return [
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
      [text('Product'), num('Rating'), num('Ratings'), num('Replied', 'wide-only')],
      data.lowest_rated_products.map((product) => [
        named(product.product_title),
        `${product.rating_average.toFixed(2)} ★`,
        formatCount(product.rating_count),
        formatCount(product.replied_count),
      ])),
  ];
}

// ------------------------------------------------------------- marketing

function renderAds(data) {
  const currency = data.currency_code;
  const { totals, campaigns } = data;
  if (!campaigns.length) return el('p', { class: 'empty' }, 'No advertising in this period.');
  const scale = Math.max(...campaigns.map((campaign) => Math.max(campaign.spend, campaign.sales_amount)));
  const roas = (figures) => (figures.return_on_ad_spend == null ? DASH : `${figures.return_on_ad_spend.toFixed(1)}×`);
  const money = (value) => formatMoney(value, currency, { compact: true });
  return [
    stats(
      stat('Ad spend', money(totals.spend), { title: formatMoney(totals.spend, currency) }),
      stat('Sales from ads', money(totals.sales_amount), { title: formatMoney(totals.sales_amount, currency) }),
      stat('Return on ad spend', roas(totals), { title: 'Sales from ads divided by ad spend' })),
    legend(['Ad spend', '--series-1'], ['Sales from ads', '--series-2']),
    campaigns.map((campaign) => el('div', { class: 'campaign' },
      el('div', { class: 'campaign-head' },
        el('b', {}, CAMPAIGNS[campaign.campaign_type] || titleCase(campaign.campaign_type)),
        el('span', {}, `Return ${roas(campaign)}`)),
      el('div', { class: 'campaign-bar' },
        bar(campaign.spend, scale, { title: `Ad spend: ${formatMoney(campaign.spend, currency)}` }),
        el('span', { class: 'figure' }, money(campaign.spend))),
      el('div', { class: 'campaign-bar' },
        bar(campaign.sales_amount, scale, { colour: 'var(--series-2)', title: `Sales from ads: ${formatMoney(campaign.sales_amount, currency)}` }),
        el('span', { class: 'figure' }, money(campaign.sales_amount))),
      el('div', { class: 'cell-sub', style: 'margin-top:4px' },
        `${formatCount(campaign.clicks)} clicks · ${formatPercent(campaign.click_through_rate, 2)} click-through · `
        + `${formatMoney(campaign.cost_per_click, currency)} per click · ${formatCount(campaign.orders)} orders`))),
  ];
}

// --------------------------------------------------------------- service

const OPERATIONS = {
  late_shipment_rate: { name: 'Late shipment rate', counted: 'shipments were late' },
  non_fulfilment_rate: { name: 'Non-fulfilment rate', counted: 'orders were cancelled by the shop' },
  chat_response_rate: { name: 'Chat response rate', counted: 'chats were answered within 12 hours' },
};

function renderOperations(data) {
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
  return [
    meters,
    el('div', { class: 'stat-row', style: 'margin:16px 0 0' },
      stat('Time to ship', average(data.average_hours_to_ship, 'h'), { small: true, title: 'Average, from order to handover' }),
      stat('First chat reply', average(data.average_first_response_minutes, 'min'), { small: true, title: 'Average' }),
      stat('Return requests', formatCount(data.returns_requested), { small: true })),
  ];
}

// ----------------------------------------------------------------- money

function renderBalances(data) {
  const currency = data.shop.currency_code;
  const balance = (label, value, more = '') => stat(label, formatMoney(value, currency, { compact: true }), { title: formatMoney(value, currency) + more });
  return stats(
    balance('Wallet', data.wallet_balance),
    balance('Still in escrow', data.escrow_pending_amount, ', paid out as orders complete'),
    balance('Ad credit', data.ad_credit_balance));
}

function renderWallet(data, card) {
  const currency = data.currency_code;
  const { totals, movements } = data;
  const money = (value) => formatMoney(value, currency);
  if (!movements.some((day) => day.closing_balance != null)) return el('p', { class: 'empty' }, 'No money moved in this period.');
  // The table stores money out as positive amounts; here it reads as a minus.
  const out = (value) => money(-value);
  return [
    figure(card, {
      caption: `Net movement per day in ${currency}: what came in minus what went out.`,
      height: 'short',
      legend: legend(['More in than out', '--series-1'], ['More out than in', '--negative']),
      headers: [text('Day'), num('In from orders'), num('Net change'), num('Balance after')],
      rows: movements.filter((day) => day.closing_balance != null).map((day) => [
        weekdayDayMonth.format(asDate(day.date)), money(day.order_income), money(day.net_change), money(day.closing_balance)]),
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
            `${money(movements[index].net_change)} net change`,
            `${money(movements[index].order_income)} in from orders`,
            `${money(movements[index].withdrawals)} withdrawn`,
          ],
        }),
        plugins: [crosshair],
      }),
    }),
    el('dl', { class: 'breakdown' },
      el('dt', {}, 'Income from orders'), el('dd', {}, money(totals.order_income)),
      el('dt', {}, 'Withdrawals'), el('dd', {}, out(totals.withdrawals)),
      el('dt', {}, 'Ad top-ups'), el('dd', {}, out(totals.ad_top_ups)),
      el('dt', {}, 'Penalties'), el('dd', {}, out(totals.penalties)),
      el('dt', {}, 'Adjustments'), el('dd', {}, money(totals.adjustments)),
      el('dt', { class: 'total' }, 'Net change'), el('dd', { class: 'total' }, money(totals.net_change))),
  ];
}

// ------------------------------------------------------------------ tabs

// `path` is the end of the card's address in the API. A card with a `scope`
// does not follow the period.
const TABS = [
  { id: 'overview', name: 'Overview', icon: 'M4 4h7v7H4zM13 4h7v7h-7zM4 13h7v7H4zM13 13h7v7h-7z', cards: [
    { key: 'overview', title: 'At a glance', wide: true, scope: 'Now', path: 'overview', render: renderOverview },
    { key: 'sales', title: 'Sales trend', wide: true, path: 'sales', render: renderSales },
    { key: 'stock', title: 'Stock alerts', wide: true, scope: 'Right now', path: 'stock-alerts?limit=10', render: renderStock }] },
  { id: 'sales', name: 'Sales', icon: 'M4 17l5-5 4 4 7-8M15 8h5v5', cards: [
    { key: 'products', title: 'Top products', path: 'products?limit=10', render: renderProducts },
    { key: 'traffic', title: 'Traffic and conversion', path: 'traffic', render: renderTraffic }] },
  { id: 'customers', name: 'Customers', icon: 'M12 4l2.3 5 5.5.6-4.1 3.7 1.2 5.4L12 16l-4.9 2.7 1.2-5.4-4.1-3.7 5.5-.6z', cards: [
    { key: 'ratings', title: 'Ratings', wide: true, scope: 'All ratings so far', path: 'ratings?limit=5', render: renderRatings }] },
  { id: 'marketing', name: 'Marketing', icon: 'M4 10v4h3l8 4V6l-8 4zM18.5 9.5a4 4 0 0 1 0 5', cards: [
    { key: 'ads', title: 'Advertising', wide: true, path: 'ads', render: renderAds }] },
  { id: 'service', name: 'Service', icon: 'M3 7h11v9H3zM14 10h4l3 3v3h-7M7 19a1.8 1.8 0 1 0 0-3.6A1.8 1.8 0 0 0 7 19zM17 19a1.8 1.8 0 1 0 0-3.6 1.8 1.8 0 0 0 0 3.6z', cards: [
    { key: 'operations', title: 'Operations health', wide: true, path: 'operations', render: renderOperations }] },
  { id: 'money', name: 'Money', icon: 'M4 7h16v11H4zM4 11h16M15 15h2', cards: [
    { key: 'balances', title: 'Balances', wide: true, scope: 'Right now', path: 'overview', render: renderBalances },
    { key: 'wallet', title: 'Wallet', wide: true, path: 'wallet', render: renderWallet }] },
];

for (const button of byId('days').children) {
  button.addEventListener('click', () => show({ days: button.dataset.days, start: '', end: '' }));
}
byId('range-form').addEventListener('submit', applyRange);

openPage({
  tabs: TABS,
  subject: 'shop',
  question(card, now) {
    const [path, limit] = card.path.split('?');
    const query = new URLSearchParams([...new URLSearchParams(limit), ...(card.scope ? [] : Object.entries(periodOf(now)))]).toString();
    return `/api/shops/${now.shop}/${path}${query && `?${query}`}`;
  },
  // The first tab and the first period are left out, so /seller?shop=4653 is the plain address of a shop.
  address: (now) => `?${new URLSearchParams({
    shop: now.shop, ...(now.tab !== 'overview' && { tab: now.tab }), ...(now.days !== DEFAULT_DAYS && periodOf(now)) })}`,
  fromAddress() {
    const wanted = new URLSearchParams(location.search);
    const shop = wanted.get('shop');
    if (!/^\d{1,19}$/.test(shop || '')) return null;
    const [start, end] = ['start', 'end'].map((name) => (/^\d{4}-\d\d-\d\d$/.test(wanted.get(name) || '') ? wanted.get(name) : ''));
    const picked = Boolean(start && end && start <= end);
    return {
      shop,
      tab: TABS.some((tab) => tab.id === wanted.get('tab')) ? wanted.get('tab') : 'overview',
      days: picked ? '' : DAYS.includes(wanted.get('days')) ? wanted.get('days') : DEFAULT_DAYS,
      start: picked ? start : '',
      end: picked ? end : '',
    };
  },
  title: pageTitle,
  controls(now, tab) {
    // None of the buttons is pressed for a range the seller picked.
    for (const button of byId('days').children) button.setAttribute('aria-pressed', String(button.dataset.days === now.days));
    showRangeProblem('');
    const follows = tab.cards.some((card) => !card.scope);
    byId('controls').hidden = !follows;
    byId('period-caption').hidden = !follows;
    if (!tab.cards.some((card) => card.path === 'overview')) identify(now.shop, currentLoad);
  },
  answered(answer, load, card) {
    if (card.path === 'overview') showShop(answer);
    // A card asked before the period was changed again has the period of then.
    if (answer.period && load === currentLoad) showPeriod(answer);
  },
  failed(error) {
    if (error.status !== 404) return false;
    showChooser(`There is no shop ${shown.shop}.`);
    return true;
  },
  choices: {
    hint: 'Pick one of the largest shops below, or search by name or ID.',
    none: 'No shop matches.',
    search: async (text, limit) => (await ask('Shop search', `/api/shops?limit=${limit}&q=${encodeURIComponent(text)}`)).shops,
    describe: (shop) => [shop.shop_name,
      `ID ${shop.shop_id} · ${MARKETS[shop.market_code] || shop.market_code} · ${SHOP_TYPES[shop.shop_type] || shop.shop_type}`],
    choose: (shop) => show({ tab: 'overview', days: DEFAULT_DAYS, start: '', end: '', ...shown, shop: String(shop.shop_id) }),
  },
});
