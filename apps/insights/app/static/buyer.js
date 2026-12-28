'use strict';

// The buyer page: what one buyer sees of their own shopping. Loaded after
// common.js, which has the formatting, the charts and everything about tabs
// and cards. It shows no name, address or contact details; none of them is in
// the tables this app can read.

function renderOverview(buyer) {
  const money = (value) => formatMoney(value, buyer.currency_code, { compact: true });
  const exact = (value) => ({ title: formatMoney(value, buyer.currency_code) });
  // What the orders would have cost without the savings.
  const full = buyer.total_spent + buyer.total_saved;
  return [
    stats(
      stat('Orders', formatCount(buyer.orders), { title: 'Cancelled orders are not counted' }),
      stat('Paid', money(buyer.total_spent), exact(buyer.total_spent)),
      stat('Saved', money(buyer.total_saved), exact(buyer.total_saved)),
      stat('Coins', formatCount(buyer.coin_balance))),
    el('div', { class: 'shop-meta' },
      el('span', {}, `Member since ${monthYear.format(asDate(buyer.member_since))}`),
      buyer.last_order_date && el('span', {}, `Last order on ${dayMonthYear.format(asDate(buyer.last_order_date))}`),
      el('span', {}, `${formatCount(buyer.completed_orders)} orders completed`),
      buyer.favourite_category && el('span', {}, `Most spent on ${buyer.favourite_category}`)),
    note('Paid is goods less vouchers and coins, plus shipping. '
      + (full > 0 ? `Vouchers, coins and shipping discounts took ${formatPercent(buyer.total_saved / full, 0)} off.` : '')),
  ];
}

// The table has a row only for a month with an order. The others are months
// of zero, or the columns would sit closer together than the time they stand for.
function everyMonth(months) {
  const byMonth = new Map(months.map((month) => [month.month.slice(0, 7), month]));
  const all = [];
  let [year, month] = months[0].month.split('-').map(Number);
  const last = months[months.length - 1].month.slice(0, 7);
  for (;;) {
    const key = `${year}-${String(month).padStart(2, '0')}`;
    all.push(byMonth.get(key) || { month: `${key}-01`, orders: 0, spent: 0, saved: 0 });
    if (key >= last) return all;
    if (month === 12) { year += 1; month = 1; } else month += 1;
  }
}

function renderMonths(data, card) {
  if (!data.months.length) return el('p', { class: 'empty' }, 'No orders yet.');
  const money = (value) => formatMoney(value, data.currency_code);
  const label = (month) => monthYear.format(asDate(month));
  return stackedColumns(card, everyMonth(data.months), {
    period: 'month',
    periodLabel: label,
    caption: `What the orders of each month cost, in ${data.currency_code}.`,
    series: [{ label: 'Paid', colour: '--series-1', column: 'spent' }, { label: 'Saved', colour: '--series-2', column: 'saved' }],
    format: money,
    extra: (month) => [`Orders: ${formatCount(month.orders)}`],
    headers: [text('Month'), num('Orders'), num('Paid'), num('Saved')],
    cells: (month) => [label(month.month), formatCount(month.orders), money(month.spent), money(month.saved)],
  });
}

function renderCategories(data) {
  if (!data.categories.length) return el('p', { class: 'empty' }, 'No orders yet.');
  const total = data.categories.reduce((all, category) => all + category.spent, 0);
  const largest = data.categories[0].spent;
  return [
    table([text('Category'), num('Spent'), num('Share'), num('Orders'), num('Items', 'wide-only')],
      data.categories.map((category) => [
        named(category.category_name, null, category.spent, largest),
        formatMoney(category.spent, data.currency_code),
        formatPercent(total ? category.spent / total : null, 0),
        formatCount(category.orders),
        formatCount(category.units),
      ])),
    note('The price of the goods only, before vouchers and coins and without shipping, so it does not add up to what was paid.'),
  ];
}

const TABS = [
  { id: 'overview', name: 'Overview', icon: 'M6 8h12l1 12H5zM9 8a3 3 0 0 1 6 0', cards: [
    { key: 'overview', title: 'So far', wide: true, path: 'overview', render: renderOverview },
    { key: 'months', title: 'Month by month', wide: true, scope: 'Last 12 months with an order', path: 'monthly-spend?months=12', render: renderMonths },
    { key: 'categories', title: 'What the money went on', wide: true, path: 'categories?limit=20', render: renderCategories }] },
];

openPage({
  tabs: TABS,
  subject: 'buyer',
  question: (card, now) => `/api/buyers/${now.buyer}/${card.path}`,
  address: (now) => `?${new URLSearchParams({ buyer: now.buyer })}`,
  fromAddress() {
    const buyer = new URLSearchParams(location.search).get('buyer');
    return /^\d{1,19}$/.test(buyer || '') ? { buyer, tab: 'overview' } : null;
  },
  title: (now) => `Buyer ${now.buyer} · My shopping`,
  controls(now) {
    byId('who').textContent = `Buyer ${now.buyer}`;
    byId('period-caption').textContent = '';
  },
  answered(answer, load, card) {
    if (card.key !== 'overview') return;
    byId('who').textContent = `Buyer ${answer.user_id} · ${MARKETS[answer.market_code] || answer.market_code} · ${answer.currency_code}`;
    byId('period-caption').textContent = `Orders up to ${dayMonthYear.format(asDate(answer.as_of_date))}.`;
  },
  failed(error) {
    if (error.status !== 404) return false;
    showChooser(`There is no buyer ${shown.buyer} with an order.`);
    return true;
  },
  choices: {
    hint: 'Pick one below, or type a buyer number.',
    none: 'No buyer has that number.',
    search: async (text, limit) => (await ask('Buyer search', `/api/buyers?limit=${limit}&q=${encodeURIComponent(text.replace(/\D/g, ''))}`)).buyers,
    describe: (buyer) => [`Buyer ${buyer.user_id}`, `${MARKETS[buyer.market_code] || buyer.market_code} · ${formatCount(buyer.orders)} orders`],
    choose: (buyer) => show({ tab: 'overview', buyer: String(buyer.user_id) }),
  },
});
