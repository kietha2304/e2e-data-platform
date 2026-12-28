'use strict';

// The internal page: a tab for each department, and on it a card for each
// question. Loaded after common.js, which has the formatting, the charts and
// everything about tabs and cards.
//
// The API adds up what can be added up and leaves the rest to this script:
// every rate here is worked out from two sums, and an average arrives as
// `..._weighted`, to be divided by what it was multiplied with.

// ------------------------------------------------------------ formatting

const NAMES = {
  cod: 'Cash on delivery',
  prepaid: 'Paid up front',
  e_wallet: 'E-wallet',
  ios: 'iOS',
  web: 'Website',
  tiktok: 'TikTok',
  youtube: 'YouTube',
  messaging: 'Messaging apps',
  double_day: 'Double day',
  delivery_failed: 'Delivery failed',
  system: 'The platform',
  seller: 'The seller',
  buyer: 'The buyer',
};
const nameOf = (code) => (code == null ? 'Unknown' : NAMES[code] || titleCase(code));
const shopType = (code) => SHOP_TYPES[code] || nameOf(code);
const marketName = (code) => MARKETS[code] || code;

const dollarsWhole = new Intl.NumberFormat('en-US', { maximumFractionDigits: 0 });
const minus = (value, text) => (value < 0 ? `−${text}` : text);
// In tables: whole dollars. For what one thing costs: cents.
const dollars = (value) => (value == null ? DASH : minus(Math.round(value), `$${dollarsWhole.format(Math.abs(value))}`));
const cents = (value) => formatMoney(value, 'USD');
// In large figures: three digits.
const roughly = (value) => (value == null ? DASH
  : Math.abs(value) < 1000 ? cents(value) : minus(value, `$${compactNumber.format(Math.abs(value))}`));
const decimal = (value, digits = 1) => (value == null ? DASH : value.toFixed(digits));

const share = (part, whole) => (whole ? part / whole : null);
const sum = (rows, column) => rows.reduce((total, row) => total + (row[column] || 0), 0);
const most = (rows, column) => Math.max(0, ...rows.map((row) => row[column] || 0));

const monthLabel = (iso) => monthYear.format(asDate(iso));
const utcTime = new Intl.DateTimeFormat('en-GB', { day: 'numeric', month: 'short', hour: '2-digit', minute: '2-digit', timeZone: 'UTC' });

// ------------------------------------------------------- parts of a card

const exact = (value) => ({ title: cents(value) });

const ICONS = { good: '●', warning: '▲', critical: '✕' };
const chip = (kind, label) => el('span', { class: `status status-${kind}` }, `${ICONS[kind]} ${label}`);
const pastLimit = (label, past, limit) => (past ? el('span', { class: 'past-limit', title: limit }, `▲ ${label}`) : label);

// A change against the period before, which the caption beside the filters
// names. Nothing at all when the data does not go back that far.
function change(now, before, answer, { points = false, lowerIsBetter = false } = {}) {
  if (!answer.before.comparable) return null;
  const difference = now == null || before == null ? null : points ? now - before : share(now - before, before);
  if (difference == null) return null;
  const up = difference >= 0;
  const size = points ? `${(Math.abs(difference) * 100).toFixed(1)} points` : formatPercent(Math.abs(difference));
  return el('div', { class: `delta ${up === lowerIsBetter ? 'delta-down' : 'delta-up'}`, title: `Compared with ${formatPeriod(answer.before)}` },
    el('b', {}, `${up ? '▲ +' : '▼ −'}${size}`));
}

// Steps from the first to the last. What happens between two of them goes in `then`.
function funnel(steps) {
  const first = steps[0].count;
  return el('div', { class: 'steps' }, steps.flatMap((step) => [
    step.then && el('div', { class: 'funnel-step' }, `↓ ${step.then}`),
    el('div', { class: 'funnel-stage' },
      el('span', {}, step.label),
      bar(step.count, first),
      el('span', { class: 'figure' }, formatCount(step.count))),
  ]));
}

// Groups by month, and what share of each was active in every month after.
// `size` is the number a share is of; the shades run from 0 to the largest share.
function cohorts(rows, { groupLabel, sizeLabel, size, from }) {
  const groups = new Map();
  for (const row of rows) {
    if (!groups.has(row.cohort_month)) groups.set(row.cohort_month, new Map());
    groups.get(row.cohort_month).set(row.months_since, row);
  }
  const last = Math.max(...rows.map((row) => row.months_since));
  const columns = Array.from({ length: last - from + 1 }, (_, index) => from + index);
  const rateOf = (group, month) => (group.has(month) ? share(group.get(month).active, size(group)) : null);
  const largest = Math.max(...[...groups.values()].flatMap((group) => columns.map((month) => rateOf(group, month) || 0)));
  return el('div', { class: 'table-scroll' }, el('table', { class: 'heat' },
    el('thead', {}, el('tr', {},
      el('th', { class: 'first', scope: 'col' }, groupLabel), el('th', { scope: 'col' }, sizeLabel),
      columns.map((month) => el('th', { scope: 'col' }, `+${month}`)))),
    el('tbody', {}, [...groups].map(([month, group]) => el('tr', {},
      el('th', { class: 'first', scope: 'row' }, monthLabel(month)),
      el('td', {}, formatCount(size(group))),
      columns.map((since) => {
        const rate = rateOf(group, since);
        // At most 70 of 100: darker than that, the figure on it is hard to read.
        return rate == null ? el('td') : el('td', { class: 'shade', style: `--strength:${Math.round((rate / largest) * 70)}`,
          title: `${formatCount(group.get(since).active)} of ${formatCount(size(group))}` }, formatPercent(rate, 0));
      }))))));
}

// -------------------------------------------------------------- overview

function renderHeadline([row], answer) {
  const average = share(row.sales, row.orders);
  const averageBefore = share(row.before_sales, row.before_orders);
  const cancelled = share(row.cancelled_orders, row.confirmed_orders);
  const cancelledBefore = share(row.before_cancelled_orders, row.before_confirmed_orders);
  return [
    stats(
      stat('Sales', roughly(row.sales), { ...exact(row.sales), change: change(row.sales, row.before_sales, answer) }),
      stat('Orders', formatCount(row.orders), { change: change(row.orders, row.before_orders, answer) }),
      stat('Average order', cents(average), { change: change(average, averageBefore, answer) }),
      stat('Cancelled', formatPercent(cancelled), { change: change(cancelled, cancelledBefore, answer, { points: true, lowerIsBetter: true }) }),
      stat('New buyers', formatCount(row.new_buyers), { change: change(row.new_buyers, row.before_new_buyers, answer) }),
      stat('Revenue', roughly(row.revenue), { ...exact(row.revenue), change: change(row.revenue, row.before_revenue, answer) })),
    note('Sales is the value of the goods on confirmed orders that were not cancelled, on every card of this page. '
      + 'Revenue is what the marketplace earns: fees on the day an order is settled, and advertising on the day it runs.'),
  ];
}

function renderSalesTrend(rows, answer, card) {
  return lines(card, rows, {
    day: 'date_day',
    format: cents,
    caption: 'Sales per day. The dots are double days (1.1, 2.2 and so on).',
    series: [{ label: 'Sales', colour: '--series-1', column: 'sales' }],
    marked: (row) => row.is_double_day,
    extra: (row) => [`Orders: ${formatCount(row.orders)}`, `Revenue: ${cents(row.revenue)}`],
    headers: [text('Day'), num('Sales'), num('Orders'), num('Revenue')],
    cells: (row) => [weekdayDayMonth.format(asDate(row.date_day)), dollars(row.sales), formatCount(row.orders), dollars(row.revenue)],
  });
}

function renderMarkets(rows, answer) {
  const total = sum(rows, 'sales');
  const largest = most(rows, 'sales');
  const open = (code) => {
    const button = el('button', { type: 'button', class: 'link-button', title: 'Show this market only' }, marketName(code));
    button.addEventListener('click', () => show({ market: code }));
    return button;
  };
  return table(
    [text('Market'), num('Sales'), num('Change'), num('Share', 'wide-only'), num('Orders', 'wide-only'), num('Average order', 'wide-only'),
      num('Cancelled', 'wide-only'), num('Cash on delivery', 'wide-only'), num('Revenue')],
    rows.map((row) => {
      const grown = answer.before.comparable ? share(row.sales - row.before_sales, row.before_sales) : null;
      return [
        named(open(row.market_code), null, row.sales, largest),
        dollars(row.sales),
        grown == null ? DASH : `${grown >= 0 ? '▲ +' : '▼ −'}${formatPercent(Math.abs(grown))}`,
        formatPercent(share(row.sales, total)),
        formatCount(row.orders),
        cents(share(row.sales, row.orders)),
        formatPercent(share(row.cancelled_orders, row.confirmed_orders)),
        formatPercent(share(row.cod_orders, row.confirmed_orders), 0),
        dollars(row.revenue),
      ];
    }));
}

function renderMonths(rows) {
  const largest = most(rows, 'sales');
  return [table(
    [text('Month'), num('Sales'), num('Buyers'), num('Shops that sold', 'wide-only'), num('New accounts', 'wide-only'),
      num('New shops', 'wide-only'), num('Revenue')],
    rows.map((row, index) => [
      named(monthLabel(row.month_start), index === 0 && 'So far', row.sales, largest),
      dollars(row.sales), formatCount(row.buyers), formatCount(row.selling_shops), formatCount(row.new_users),
      formatCount(row.new_shops), dollars(row.revenue)]))];
}

// ------------------------------------------------------------ commercial

function renderOrderFunnel([row]) {
  const hours = (weighted, volume) => (volume ? `${decimal(weighted / volume, 0)} hours` : DASH);
  const of = (part, whole) => formatPercent(share(part, whole));
  return [
    funnel([
      { label: 'Placed', count: row.placed },
      { label: 'Confirmed', count: row.confirmed, then: `${of(row.confirmed, row.placed)} paid, or are to be paid on delivery` },
      { label: 'Shipped', count: row.shipped, then: `${of(row.shipped, row.confirmed)}, after ${hours(row.hours_to_ship_weighted, row.shipped)} on average` },
      { label: 'Delivered', count: row.delivered, then: `${of(row.delivered, row.shipped)}, after ${hours(row.hours_to_deliver_weighted, row.delivered)}` },
      { label: 'Completed', count: row.completed, then: `${of(row.completed, row.delivered)}, after ${hours(row.hours_to_complete_weighted, row.completed)}` },
    ]),
    note(`${formatCount(row.cancelled)} of the orders placed (${of(row.cancelled, row.placed)}) were cancelled, unpaid ones included. `
      + 'The newest orders are still on their way, so the later steps keep filling.'),
  ];
}

function renderTrafficFunnel(rows) {
  const total = (column) => sum(rows, column);
  return [
    stats(
      stat('Impressions', formatCount(total('impressions'), { compact: true }), { small: true }),
      stat('Opened', formatPercent(share(total('page_views'), total('impressions'))), { small: true, title: 'Product pages opened, of the times products were shown' }),
      stat('Added to cart', formatPercent(share(total('add_to_carts'), total('page_views'))), { small: true, title: 'Of the pages opened' }),
      stat('Conversion', formatPercent(share(total('orders'), total('visitors')), 2), { small: true, title: 'Orders per visitor' })),
    table([text('Category'), num('Page views'), num('Opened', 'wide-only'), num('Added to cart'), num('Conversion')],
      rows.map((row) => [
        named(row.category, null, row.page_views, most(rows, 'page_views')),
        formatCount(row.page_views, { compact: true }),
        formatPercent(share(row.page_views, row.impressions)),
        formatPercent(share(row.add_to_carts, row.page_views)),
        formatPercent(share(row.orders, row.visitors), 2)])),
    note('A visitor who looks at two products counts twice, and so does an order with goods from two categories.'),
  ];
}

function renderCategories(rows) {
  return table([text('Category'), num('Sales'), num('Units', 'wide-only'), num('From ads'), num('Returned')],
    rows.map((row) => [
      named(row.category, null, row.sales, most(rows, 'sales')), dollars(row.sales), formatCount(row.units),
      formatPercent(share(row.ad_sales, row.sales)), formatPercent(share(row.returned_units, row.units), 2)]));
}

function renderBrands(rows) {
  return table([text('#', 'rank'), text('Brand'), num('Sales'), num('Units')],
    rows.map((row, index) => [
      String(index + 1), named(row.brand_name, !row.is_authorised && 'Not authorised', row.sales, most(rows, 'sales')),
      dollars(row.sales), formatCount(row.units)]));
}

function renderProducts(rows) {
  return table([text('#', 'rank'), text('Product'), num('Sales'), num('Units'), num('Conversion', 'wide-only'), num('Returned', 'wide-only'), num('Rating', 'wide-only')],
    rows.map((row, index) => [
      String(index + 1), named(row.product_title, `${marketName(row.market_code)} · ${row.category} · ID ${row.product_id}`, row.sales, most(rows, 'sales')),
      dollars(row.sales), formatCount(row.units), formatPercent(row.conversion_rate), formatPercent(row.return_rate),
      row.rating_average == null ? DASH : `${row.rating_average.toFixed(2)} ★ (${formatCount(row.rating_count)})`]));
}

function renderCancellations(rows) {
  const total = sum(rows, 'orders');
  return [table([text('Reason'), num('Orders'), num('Share'), num('Lost sales')],
    rows.map((row) => [
      named(nameOf(row.cancel_reason), `Cancelled by ${nameOf(row.cancelled_by).toLowerCase()}`, row.orders, most(rows, 'orders')),
      formatCount(row.orders), formatPercent(share(row.orders, total)), dollars(row.lost_sales)]))];
}

function renderSearches(rows) {
  return table([text('Searched for'), num('Searches'), num('Clicks per search')],
    rows.map((row) => [named(row.keyword, null, row.searches, most(rows, 'searches')),
      formatCount(row.searches, { compact: true }), decimal(share(row.result_clicks, row.searches), 2)]));
}

// ---------------------------------------------------------------- growth

function renderSignUps(rows, answer, card) {
  const total = sum(rows, 'sign_ups');
  return [
    stats(stat('New accounts', formatCount(total)), stat('A day', formatCount(share(total, rows.length)))),
    lines(card, rows, {
      day: 'signup_date',
      height: 'short',
      caption: 'New accounts per day.',
      series: [{ label: 'New accounts', colour: '--series-1', column: 'sign_ups', format: formatCount }],
      headers: [text('Day'), num('New accounts')],
      cells: (row) => [weekdayDayMonth.format(asDate(row.signup_date)), formatCount(row.sign_ups)],
    }),
  ];
}

function renderNewAndReturning(rows, answer, card) {
  const fresh = sum(rows, 'new_sales');
  return [
    stats(
      stat('Sales to new buyers', roughly(fresh), exact(fresh)),
      stat('Share of sales', formatPercent(share(fresh, fresh + sum(rows, 'returning_sales'))))),
    lines(card, rows, {
      day: 'order_date',
      height: 'short',
      format: cents,
      caption: 'Sales per day.',
      series: [
        { label: 'Returning buyers', colour: '--series-1', column: 'returning_sales' },
        { label: 'New buyers', colour: '--series-2', column: 'new_sales' }],
      headers: [text('Day'), num('Returning buyers'), num('New buyers')],
      cells: (row) => [weekdayDayMonth.format(asDate(row.order_date)), dollars(row.returning_sales), dollars(row.new_sales)],
    }),
  ];
}

function renderSignUpSources(rows) {
  const grouped = (column) => {
    const groups = new Map();
    for (const row of rows) groups.set(row[column], [...(groups.get(row[column]) || []), row]);
    return [...groups].map(([name, group]) => ({
      name,
      sign_ups: sum(group, 'sign_ups'),
      in_7: share(sum(group, 'ordered_in_7_days'), sum(group, 'had_7_days')),
      in_30: share(sum(group, 'ordered_in_30_days'), sum(group, 'had_30_days')),
    })).sort((a, b) => b.sign_ups - a.sign_ups);
  };
  const part = (label, groups) => table([text(label), num('New accounts'), num('Bought in 7 days'), num('In 30 days')],
    groups.map((group) => [named(nameOf(group.name), null, group.sign_ups, most(groups, 'sign_ups')),
      formatCount(group.sign_ups), formatPercent(group.in_7), formatPercent(group.in_30)]));
  return [
    part('Came from', grouped('signup_source')),
    el('div', { style: 'height:14px' }),
    part('Signed up on', grouped('signup_platform')),
    note('Only accounts that have had their 7 or 30 days count towards those shares.'),
  ];
}

const SEGMENTS = [
  ['champions', 'Bought lately, often and for the most'],
  ['loyal', 'Bought lately and often'],
  ['new', 'Bought lately, once or twice'],
  ['regular', 'Everyone in between'],
  ['at_risk', 'Used to buy often, not lately'],
  ['lapsed', 'Bought little, long ago'],
];

function renderSegments(rows) {
  const ordered = SEGMENTS.map(([segment, meaning]) => ({ ...rows.find((row) => row.segment === segment), meaning })).filter((row) => row.segment);
  return table([text('Segment'), num('Buyers'), num('Share of sales'), num('Orders each', 'wide-only'), num('Days since last order')],
    ordered.map((row) => [
      named(nameOf(row.segment), row.meaning, row.buyers, most(rows, 'buyers')), formatCount(row.buyers),
      formatPercent(share(row.sales, sum(rows, 'sales')), 0), decimal(share(row.orders, row.buyers)), decimal(row.recency_days, 0)]));
}

function renderBuyerCohorts(rows, answer) {
  return [
    cohorts(rows, { groupLabel: 'First order in', sizeLabel: 'Buyers', from: 1, size: (group) => group.get(0)?.active }),
    note(`The share of each month's new buyers who ordered again 1, 2, 3 months later and so on. The data starts on ${dayMonthYear.format(asDate(answer.data_start_date))}, `
      + 'so the first months also hold buyers who had been buying before, and the last figure of every row is for a month that is still running.'),
  ];
}

function renderLifetimeValue(rows) {
  // A window that has not ended for the whole month would read as a fall.
  const spent = (row, days) => (row.days_since_closed >= days ? cents(share(row[`spend_${days}_weighted`], row.buyers)) : DASH);
  return [
    table([text('First order in'), num('Buyers'), num('30 days'), num('90 days'), num('180 days')],
      rows.map((row) => [monthLabel(row.cohort_month), formatCount(row.buyers), spent(row, 30), spent(row, 90), spent(row, 180)])),
    note('What a buyer paid on average in the days from their first order, vouchers taken off and shipping added. A dash means the days are not over yet.'),
  ];
}

function renderCarts(rows) {
  const total = (column) => sum(rows, column);
  return [
    stats(
      stat('Carts', formatCount(total('carts')), { small: true }),
      stat('Abandoned', formatPercent(share(total('abandoned'), total('carts'))), { small: true }),
      stat('Left in them', roughly(total('abandoned_value')), { small: true, ...exact(total('abandoned_value')) })),
    table([text('Filled on'), num('Carts'), num('Checked out'), num('Abandoned'), num('Still open', 'wide-only')],
      rows.map((row) => [named(nameOf(row.platform), null, row.carts, most(rows, 'carts')), formatCount(row.carts),
        formatPercent(share(row.checked_out, row.carts)), formatPercent(share(row.abandoned, row.carts)), formatPercent(share(row.still_active, row.carts))])),
    note('A cart is abandoned after a week without activity.'),
  ];
}

// --------------------------------------------------------------- sellers

const STANDINGS = [
  ['good', 'good', 'Good', 'Under 3 penalty points'],
  ['watch', 'warning', 'Watch', '3 to 5 points'],
  ['warned', 'warning', 'Warned', '6 to 11 points'],
  ['restricted', 'critical', 'Restricted', '12 points or more'],
];
const LATE_LIMIT = 0.10;
const CHAT_TARGET = 0.80;
const latePercent = (rate) => pastLimit(formatPercent(rate), rate > LATE_LIMIT, 'More than 10% shipped late');
const chatPercent = (rate) => pastLimit(formatPercent(rate), rate != null && rate < CHAT_TARGET, 'Fewer than 80% answered within 12 hours');

function renderShopStanding(rows) {
  const ordered = STANDINGS.map(([standing, kind, label, meaning]) => ({ ...rows.find((row) => row.standing === standing), kind, label, meaning }))
    .filter((row) => row.standing);
  const shops = sum(rows, 'shops');
  return [
    table([text('Standing'), num('Shops'), num('Share'), num('Sales'), num('Share of sales', 'wide-only')],
      ordered.map((row) => [
        [chip(row.kind, row.label), el('div', { class: 'cell-sub' }, row.meaning)],
        formatCount(row.shops), formatPercent(share(row.shops, shops)), dollars(row.sales), formatPercent(share(row.sales, sum(rows, 'sales')))])),
    note(`Penalty points count per quarter. ${formatCount(sum(rows, 'meet_preferred_criteria'))} shops meet what the preferred badge asks for.`),
  ];
}

function renderShopsToWatch(rows) {
  return [
    table([text('Shop'), text('Standing'), num('Points', 'wide-only'), num('Sales'), num('Shipped late', 'wide-only'),
      num('Cancelled by shop', 'wide-only'), num('Chats answered', 'wide-only'), num('Rating', 'wide-only')],
    rows.map((row) => {
      const [, kind, label] = STANDINGS.find(([standing]) => standing === row.standing);
      return [named(row.shop_name, `${marketName(row.market_code)} · ${shopType(row.shop_type)} · ID ${row.shop_id}`), chip(kind, label),
        formatCount(row.penalty_points), dollars(row.sales), latePercent(row.late_shipment_rate), formatPercent(row.non_fulfilment_rate),
        chatPercent(row.chat_response_rate), row.rating_average == null ? DASH : `${row.rating_average.toFixed(2)} ★`];
    })),
    note('The largest shops by sales among those warned or restricted. ▲ marks a figure past its limit: more than 10% shipped late, or fewer than 80% of chats answered within 12 hours.'),
  ];
}

function renderOnboarding([row]) {
  const after = (weighted, count) => (count ? `${decimal(weighted / count)} days after opening, on average` : DASH);
  const of = (part) => formatPercent(share(part, row.opened), 0);
  return [
    funnel([
      { label: 'Opened', count: row.opened },
      { label: 'Verified', count: row.verified, then: `${of(row.verified)}, ${after(row.days_to_verify_weighted, row.verified)}` },
      { label: 'Listed a product', count: row.with_listing, then: `${of(row.with_listing)}, ${after(row.days_to_listing_weighted, row.with_listing)}` },
      { label: 'Made a sale', count: row.with_sale, then: `${of(row.with_sale)}, ${after(row.days_to_sale_weighted, row.with_sale)}` },
    ]),
    note('Shares of the shops opened in the period. The newest have had little time.'),
  ];
}

function renderConcentration(rows) {
  return [
    table([text('Market'), num('Shops that sold'), num('Top 1%'), num('Top 10%'), num('Top half')],
      rows.map((row) => [named(marketName(row.market_code), null, row.top_10, 1), formatCount(row.shops),
        formatPercent(row.top_1, 0), formatPercent(row.top_10, 0), formatPercent(row.top_50, 0)])),
    note('Share of the market\'s sales held by its best-selling shops. The bar is the top 10%.'),
  ];
}

function renderShopTypes(rows) {
  return [
    table([text('Kind of shop'), num('Sales'), num('Average order', 'wide-only'), num('Fees'), num('Ads'), num('Earned of sales')],
      rows.map((row) => [named(shopType(row.shop_type), null, row.sales, most(rows, 'sales')), dollars(row.sales),
        cents(share(row.sales, row.orders)), dollars(row.fees), dollars(row.ads), formatPercent(share(row.fees + row.ads, row.sales))])),
    note('Earned of sales is fees and advertising divided by sales. Fees come when an order is settled, days after it was placed.'),
  ];
}

function renderShippingService(rows) {
  const late = share(sum(rows, 'late'), sum(rows, 'shipped'));
  return [
    el('p', { class: 'lead' }, late == null ? null : late <= LATE_LIMIT ? chip('good', 'Within the limit') : chip('critical', 'Past the limit'),
      ` ${formatPercent(late)} shipped late; the limit is 10%`),
    table([text('Kind of shop'), num('Shipped', 'wide-only'), num('Late'), num('Hours to ship'), num('Delivered on time')],
      rows.map((row) => [shopType(row.shop_type), formatCount(row.shipped), latePercent(share(row.late, row.shipped)),
        decimal(share(row.hours_to_ship_weighted, row.shipped), 0), formatPercent(share(row.on_time, row.delivered))])),
  ];
}

function renderChatService(rows) {
  const answered = share(sum(rows, 'answered_in_time'), sum(rows, 'chats'));
  return [
    el('p', { class: 'lead' }, answered == null ? null : answered >= CHAT_TARGET ? chip('good', 'On target') : chip('critical', 'Under target'),
      ` ${formatPercent(answered)} answered within 12 hours; the target is 80%`),
    table([text('Kind of shop'), num('Chats', 'wide-only'), num('Answered in time'), num('Never answered'), num('Minutes to answer')],
      rows.map((row) => [shopType(row.shop_type), formatCount(row.chats), chatPercent(share(row.answered_in_time, row.chats)),
        formatPercent(share(row.chats - row.answered, row.chats)), decimal(share(row.minutes_weighted, row.answered), 0)])),
  ];
}

function renderShopCohorts(rows) {
  return [
    cohorts(rows, { groupLabel: 'Opened in', sizeLabel: 'Shops', from: 0, size: (group) => [...group.values()][0].joined }),
    note('The share of the shops opened in each month that sold something in that month (+0) and in each month after.'),
  ];
}

function renderModeration(rows) {
  return table([text('Month'), num('Listings reviewed'), num('Banned'), num('As counterfeit', 'wide-only'), num('As prohibited', 'wide-only'),
    num('Shops penalised'), num('Points given', 'wide-only'), num('Shops suspended', 'wide-only')],
  rows.map((row) => [monthLabel(row.month_start), formatCount(row.reviewed), formatCount(row.banned), formatCount(row.counterfeit),
    formatCount(row.prohibited), formatCount(row.penalised), formatCount(row.penalty_points), formatCount(row.suspended)]));
}

// ------------------------------------------------------------- marketing

function renderCampaigns(rows) {
  const days = (row) => (row.start_date === row.end_date ? dayMonth.format(asDate(row.start_date))
    : `${dayMonth.format(asDate(row.start_date))} – ${dayMonth.format(asDate(row.end_date))}`);
  return [
    table([text('Campaign'), num('Sales'), num('Of all sales then'), num('Orders', 'wide-only'), num('Shops', 'wide-only'), num('Discounts', 'wide-only')],
      rows.map((row) => [
        named(row.campaign_name, `${nameOf(row.campaign_type)} · ${days(row)} · ${row.markets === 1 ? '1 market' : `${row.markets} markets`}`, row.sales, most(rows, 'sales')),
        dollars(row.sales), formatPercent(share(row.sales, row.market_sales), 0), formatCount(row.orders), formatCount(row.shops), dollars(row.discount)])),
    note('The twelve largest that opened in the period. Sales are of goods at the campaign\'s price, and the discount is what sellers took off for it.'),
  ];
}

function renderVouchers(rows) {
  return table([text('Voucher'), num('Uses'), num('Discount'), num('On orders of', 'wide-only'), num('Of order value')],
    rows.map((row) => [named(nameOf(row.voucher_type), `Paid for by ${row.funded_by === 'shop' ? 'shops' : 'the platform'}`, row.discount, most(rows, 'discount')),
      formatCount(row.uses), dollars(row.discount), dollars(row.order_value), formatPercent(share(row.discount, row.order_value))]));
}

function renderAffiliateChannels(rows) {
  return table([text('Channel'), num('Sales'), num('Commission'), num('Of sales'), num('Rejected', 'wide-only')],
    rows.map((row) => [named(nameOf(row.main_channel), null, row.sales, most(rows, 'sales')), dollars(row.sales), dollars(row.commission),
      formatPercent(share(row.commission, row.sales)), formatPercent(share(row.rejected, row.conversions))]));
}

function renderAffiliateLeaders(rows) {
  return table([text('#', 'rank'), text('Affiliate'), num('Orders'), num('Sales'), num('Commission', 'wide-only')],
    rows.map((row, index) => [String(index + 1),
      named(`ID ${row.affiliate_id}`, `${marketName(row.market_code)} · ${nameOf(row.main_channel)} · ${formatCount(row.follower_count)} followers`, row.sales, most(rows, 'sales')),
      formatCount(row.orders), dollars(row.sales), dollars(row.commission)]));
}

function renderLive(rows) {
  return table([text('Month'), num('Sessions'), num('Viewers'), num('Orders'), num('Sales'), num('Orders per 10,000 viewers', 'wide-only')],
    rows.map((row) => [monthLabel(row.month_start), formatCount(row.sessions), formatCount(row.viewers, { compact: true }), formatCount(row.orders),
      dollars(row.sales), decimal(row.viewers ? (row.orders / row.viewers) * 10000 : null, 1)]));
}

function renderCoins(rows) {
  return [
    table([text('Month'), num('Earned'), num('Spent'), num('Expired'), num('Still held')],
      rows.map((row) => [monthLabel(row.month_start), formatCount(row.earned + row.given_back), formatCount(row.spent), formatCount(row.expired), dollars(row.outstanding_value)])),
    note('Earned includes coins given back for cancelled orders. Still held is what the coins of all buyers are worth at the end of the month, at a cent each.'),
  ];
}

// ----------------------------------------------------------- advertising

const times = (value) => (value == null ? DASH : `${value.toFixed(1)}×`);

function renderAdsTrend(rows, answer, card) {
  const spend = sum(rows, 'spend');
  const sales = sum(rows, 'sales');
  return [
    stats(
      stat('Ad spend', roughly(spend), exact(spend)),
      stat('Sales from ads', roughly(sales), exact(sales)),
      stat('Return on ad spend', times(share(sales, spend)), { title: 'Sales from ads divided by ad spend' }),
      stat('Advertisers a day', formatCount(share(sum(rows, 'advertisers'), rows.length)))),
    lines(card, rows, {
      day: 'stat_date',
      format: cents,
      caption: 'Per day.',
      series: [
        { label: 'Ad spend', colour: '--series-1', column: 'spend' },
        { label: 'Sales from ads', colour: '--series-2', column: 'sales' }],
      extra: (row) => [`Advertisers: ${formatCount(row.advertisers)}`],
      headers: [text('Day'), num('Ad spend'), num('Sales from ads'), num('Advertisers')],
      cells: (row) => [weekdayDayMonth.format(asDate(row.stat_date)), dollars(row.spend), dollars(row.sales), formatCount(row.advertisers)],
    }),
    note('A sale counts as from an ad when it follows a click within 7 days, so the last week is still filling.'),
  ];
}

function renderAdsByType(rows) {
  return table([text('Kind of ad'), num('Spend'), num('Sales'), num('Return'), num('Clicked', 'wide-only'), num('Cost per click', 'wide-only')],
    rows.map((row) => [named(CAMPAIGNS[row.campaign_type] || nameOf(row.campaign_type), null, row.spend, most(rows, 'spend')), dollars(row.spend), dollars(row.sales),
      times(share(row.sales, row.spend)), formatPercent(share(row.clicks, row.impressions), 2), cents(share(row.spend, row.clicks))]));
}

function renderKeywords(rows) {
  return table([text('Keyword'), num('Spend'), num('Clicks'), num('Cost per click'), num('Clicks per search', 'wide-only')],
    rows.map((row) => [named(row.keyword, null, row.spend, most(rows, 'spend')), dollars(row.spend), formatCount(row.clicks),
      cents(share(row.spend, row.clicks)), formatPercent(share(row.clicks_with_searches, row.searches))]));
}

function renderAdvertisers(rows) {
  return table([text('#', 'rank'), text('Shop'), num('Spend'), num('Sales from ads', 'wide-only'), num('Return'), num('Of the shop\'s sales', 'wide-only'), num('Cost per click', 'wide-only')],
    rows.map((row, index) => [String(index + 1),
      named(row.shop_name, `${marketName(row.market_code)} · ${shopType(row.shop_type)} · ID ${row.shop_id}`, row.spend, most(rows, 'spend')), dollars(row.spend),
      dollars(row.ad_sales), times(share(row.ad_sales, row.spend)), formatPercent(share(row.ad_sales, row.sales)), cents(share(row.spend, row.clicks))]));
}

// ------------------------------------------------------------- logistics

function renderCarriers(rows) {
  return [
    table([text('Carrier'), num('Parcels'), num('On time'), num('Days on the way', 'wide-only'), num('Not delivered'), num('Cash refused', 'wide-only'), num('Cost per parcel', 'wide-only')],
      rows.map((row) => [named(row.carrier_name || 'Unknown', null, row.parcels, most(rows, 'parcels')), formatCount(row.parcels),
        formatPercent(share(row.on_time, row.delivered)), decimal(share(row.days_weighted, row.delivered)), formatPercent(share(row.failed, row.parcels)),
        formatPercent(share(row.cod_refused, row.cod_parcels)), cents(share(row.cost, row.parcels))])),
    note('The fifteen carriers with the most parcels. Cash refused is the share of cash-on-delivery parcels that did not reach the buyer.'),
  ];
}

function renderReturns(rows) {
  return [
    table([text('Reason'), num('Requests'), num('Refunded'), num('Refunds'), num('Days to resolve', 'wide-only')],
      rows.map((row) => [named(nameOf(row.return_reason), null, row.requests, most(rows, 'requests')), formatCount(row.requests),
        formatPercent(share(row.refunded, row.requests), 0), dollars(row.refund), decimal(row.hours_volume ? row.hours_weighted / row.hours_volume / 24 : null)])),
    note('By the day the buyer asked. The newest requests are still being decided.'),
  ];
}

function renderDisputes(rows) {
  return [
    table([text('Reason'), num('Disputed'), num('Of requests'), num('Won by buyer'), num('Still open', 'wide-only'), num('Days to resolve', 'wide-only')],
      rows.map((row) => {
        const decided = row.to_buyer + row.to_seller;
        return [named(nameOf(row.return_reason), null, row.disputed, most(rows, 'disputed')), formatCount(row.disputed), formatPercent(share(row.disputed, row.requests), 0),
          formatPercent(share(row.to_buyer, decided), 0), formatCount(row.still_open), decimal(decided ? row.hours_weighted / decided / 24 : null)];
      })),
    note('Requests the seller contested, so that the platform had to decide.'),
  ];
}

function renderStock(rows) {
  const low = (row) => share(row.low_stock + row.out_of_stock, row.variants);
  return table([text('Category'), num('Variants'), num('Low'), num('Out'), num('Low or out'), num('Stock value', 'wide-only')],
    rows.map((row) => [named(row.category, null, low(row), Math.max(...rows.map(low))), formatCount(row.variants), formatCount(row.low_stock),
      formatCount(row.out_of_stock), formatPercent(low(row)), dollars(row.stock_value)]));
}

function renderFulfilmentCentres(rows) {
  return table([text('Centre'), num('Parcels'), num('Shops', 'wide-only'), num('Units held'), num('Variants out')],
    rows.map((row) => [
      named(row.name, `${row.city}, ${marketName(row.market_code)} · ${row.code}${row.is_active ? '' : ' · closed'}`, row.parcels_30d, most(rows, 'parcels_30d')),
      formatCount(row.parcels_30d), formatCount(row.shops), formatCount(row.units_held), formatCount(row.out_of_stock_variants)]));
}

// --------------------------------------------------------------- finance

const REVENUE = [
  { label: 'Commission', colour: '--series-1', column: 'commission' },
  { label: 'Service fees', colour: '--series-2', column: 'service_fee' },
  { label: 'Payment fees', colour: '--series-3', column: 'transaction_fee' },
  { label: 'Advertising', colour: '--series-4', column: 'ads' },
];

function renderRevenue([row], answer) {
  const fees = row.commission + row.service_fee + row.transaction_fee;
  return [
    stats(
      stat('Revenue', roughly(row.revenue), { ...exact(row.revenue), change: change(row.revenue, row.before_revenue, answer) }),
      ...REVENUE.map(({ label, column }) => stat(label, roughly(row[column]),
        { ...exact(row[column]), change: change(row[column], row[`before_${column}`], answer) }))),
    note(`Orders worth ${roughly(row.settled_sales)} were settled. ${roughly(row.paid_to_sellers)} of it went to the sellers, and ${formatPercent(share(fees, row.settled_sales))} was kept as fees.`),
  ];
}

function renderRevenueMonths(rows, answer, card) {
  const total = (row) => REVENUE.reduce((all, { column }) => all + row[column], 0);
  return stackedColumns(card, rows, {
    period: 'month_start',
    periodLabel: monthLabel,
    caption: 'Per month. The last one is still running.',
    series: REVENUE,
    format: cents,
    extra: (row) => [`Total: ${cents(total(row))}`],
    headers: [text('Month'), ...REVENUE.map(({ label }) => num(label)), num('Total')],
    cells: (row) => [monthLabel(row.month_start), ...REVENUE.map(({ column }) => dollars(row[column])), dollars(total(row))],
  });
}

function renderSettlementControl(rows) {
  const currency = { ID: 'IDR', VN: 'VND', TH: 'THB', PH: 'PHP', MY: 'MYR', SG: 'SGD' };
  const wrong = (row) => row.without_settlement + row.do_not_add_up + row.without_wallet_income;
  const balanced = (row) => !wrong(row) && Math.abs(row.difference) < 0.005;
  const off = rows.filter((row) => !balanced(row));
  return [
    el('p', { class: 'lead' }, off.length
      ? [chip('critical', 'Does not balance'), ` in ${off.map((row) => marketName(row.market_code)).join(', ')}`]
      : [chip('good', 'Balanced'), ` ${formatCount(sum(rows, 'completed_orders'))} completed orders are settled, add up and reached the sellers' wallets`]),
    table([text('Market'), num('Completed orders'), num('Not settled'), num('Do not add up', 'wide-only'), num('Not in a wallet', 'wide-only'),
      num('Settled', 'wide-only'), num('Difference'), text('Control')],
    rows.map((row) => [marketName(row.market_code), formatCount(row.completed_orders), formatCount(row.without_settlement), formatCount(row.do_not_add_up),
      formatCount(row.without_wallet_income), formatMoney(row.settled_amount, currency[row.market_code], { compact: true }),
      formatMoney(row.difference, currency[row.market_code]), balanced(row) ? chip('good', 'Balanced') : chip('critical', 'Off')])),
    note('Amounts in each market\'s own currency.'),
  ];
}

function renderPayouts(rows) {
  return table([text('Month'), num('Shops paid'), num('Income from orders'), num('Withdrawn'), num('Ad top-ups', 'wide-only'), num('Penalties', 'wide-only'), num('Adjustments', 'wide-only')],
    rows.map((row) => [monthLabel(row.month_start), formatCount(row.shops_paid), dollars(row.income), dollars(row.withdrawals), dollars(row.ad_top_ups),
      dollars(row.penalties), dollars(row.adjustments)]));
}

function renderPaymentMethods(rows) {
  return [
    table([text('Paid with'), num('Purchases'), num('Share'), num('Value', 'wide-only'), num('Paid')],
      rows.map((row) => [named(nameOf(row.payment_method_type), null, row.checkouts, most(rows, 'checkouts')), formatCount(row.checkouts),
        formatPercent(share(row.checkouts, sum(rows, 'checkouts')), 0), dollars(row.value), formatPercent(share(row.paid, row.checkouts))])),
    note('Cash on delivery is paid when the parcel arrives, so the newest purchases are not paid yet.'),
  ];
}

function renderPaymentFailures(rows) {
  const of = (row, column) => formatPercent(share(row[column], row.failed), 0);
  return [
    table([text('Paid with'), num('Attempts', 'wide-only'), num('Failed'), num('No funds'), num('Declined'), num('Timed out', 'wide-only'), num('Not confirmed', 'wide-only')],
      rows.map((row) => [nameOf(row.payment_method_type), formatCount(row.attempts), formatPercent(share(row.failed, row.attempts)), of(row, 'insufficient_funds'),
        of(row, 'bank_declined'), of(row, 'timed_out'), of(row, 'authentication_failed')])),
    note('Failed is a share of the attempts; the reasons are shares of the failures.'),
  ];
}

function renderCashOnDelivery(rows) {
  return table([text('Paid'), num('Orders'), num('Average order'), num('Cancelled'), num('Not delivered')],
    rows.map((row) => [named(nameOf(row.payment_kind), null, row.orders, most(rows, 'orders')), formatCount(row.orders), cents(share(row.value, row.orders)),
      formatPercent(share(row.cancelled, row.orders)), formatPercent(share(row.failed_deliveries, row.parcels))]));
}

function renderShippingSubsidy(rows) {
  return [
    table([text('Service'), num('Orders', 'wide-only'), num('Carriers charged'), num('Buyers paid'), num('Platform paid'), num('Sellers paid')],
      rows.map((row) => [nameOf(row.service_level), formatCount(row.orders), dollars(row.carrier_cost), dollars(row.paid_by_buyers), dollars(row.paid_by_platform), dollars(-row.difference)])),
    note('By the month the order was settled.'),
  ];
}

// --------------------------------------------------------------- support

function renderTicketsTrend(rows, answer, card) {
  return [
    stats(stat('From buyers', formatCount(sum(rows, 'buyers'))), stat('From sellers', formatCount(sum(rows, 'sellers')))),
    stackedColumns(card, rows, {
      period: 'week_start',
      periodLabel: (label) => dayMonth.format(asDate(label)),
      caption: 'Tickets opened per week, by its Monday. The last week is still running.',
      series: [{ label: 'Buyers', colour: '--series-1', column: 'buyers' }, { label: 'Sellers', colour: '--series-2', column: 'sellers' }],
      format: formatCount,
      headers: [text('Week of'), num('Buyers'), num('Sellers')],
      cells: (row) => [dayMonthYear.format(asDate(row.week_start)), formatCount(row.buyers), formatCount(row.sellers)],
    }),
  ];
}

function renderTicketCategories(rows) {
  return table([text('About'), num('Tickets'), num('Hours to first answer'), num('Hours to resolve'), num('Resolved', 'wide-only'), num('Satisfaction', 'wide-only')],
    rows.map((row) => [named(nameOf(row.ticket_category), null, row.tickets, most(rows, 'tickets')), formatCount(row.tickets),
      decimal(share(row.response_weighted, row.response_volume)), decimal(share(row.resolution_weighted, row.resolved)),
      formatPercent(share(row.resolved, row.tickets), 0), row.satisfaction_volume ? `${decimal(row.satisfaction_weighted / row.satisfaction_volume)} of 5` : DASH]));
}

function renderRatings(rows) {
  const low = (row) => share(row.low_ratings, row.reviews);
  return [
    table([text('Category'), num('Ratings', 'wide-only'), num('Average'), num('1 or 2 stars'), num('Replied to')],
      rows.map((row) => [named(row.category, null, low(row), Math.max(...rows.map(low))), formatCount(row.reviews), `${decimal(share(row.rating_weighted, row.reviews), 2)} ★`,
        formatPercent(low(row)), formatPercent(share(row.replied, row.reviews), 0)])),
    note('Lowest average first. The bar is the share with 1 or 2 stars.'),
  ];
}

// ------------------------------------------------------------------ tabs

// A card follows both filters unless it says otherwise: `scope` is what it
// shows instead of the period, and allMarkets is for one that always
// compares all six.
const TABS = [
  { id: 'overview', name: 'Overview', icon: 'M4 4h7v7H4zM13 4h7v7h-7zM4 13h7v7H4zM13 13h7v7h-7z', cards: [
    { key: 'headline', title: 'The marketplace', wide: true, render: renderHeadline },
    { key: 'sales_trend', title: 'Sales trend', wide: true, render: renderSalesTrend },
    { key: 'markets', title: 'Markets', wide: true, allMarkets: true, render: renderMarkets },
    { key: 'months', title: 'Month by month', wide: true, scope: 'Every month of the last year', render: renderMonths }] },
  { id: 'commercial', name: 'Commercial', icon: 'M6 8h12l1 12H5zM9 8a3 3 0 0 1 6 0', cards: [
    { key: 'order_funnel', title: 'From order to completion', render: renderOrderFunnel },
    { key: 'cancellations', title: 'Why orders are cancelled', render: renderCancellations },
    { key: 'categories', title: 'Sales by category', render: renderCategories },
    { key: 'traffic_funnel', title: 'Traffic by category', render: renderTrafficFunnel },
    { key: 'brands', title: 'Top brands', render: renderBrands },
    { key: 'searches', title: 'Top searches', render: renderSearches },
    { key: 'products', title: 'Top products', wide: true, scope: 'Last 30 days', render: renderProducts }] },
  { id: 'growth', name: 'Growth', icon: 'M4 17l5-5 4 4 7-8M15 8h5v5', cards: [
    { key: 'sign_ups', title: 'New accounts', render: renderSignUps },
    { key: 'new_and_returning', title: 'New and returning buyers', render: renderNewAndReturning },
    { key: 'sign_up_sources', title: 'Where new accounts come from', render: renderSignUpSources },
    { key: 'segments', title: 'Buyer segments', scope: 'Right now', render: renderSegments },
    { key: 'buyer_cohorts', title: 'Do buyers come back?', wide: true, scope: 'Since the first full month', render: renderBuyerCohorts },
    { key: 'lifetime_value', title: 'What a new buyer is worth', scope: 'Since the first full month', render: renderLifetimeValue },
    { key: 'carts', title: 'Abandoned carts', render: renderCarts }] },
  { id: 'sellers', name: 'Sellers', icon: 'M4 10l1.5-5h13L20 10M5.5 10v9h13v-9M4 10h16M10 19v-5h4v5', cards: [
    { key: 'shop_standing', title: 'Shop standing', scope: 'Right now, sales of the last 90 days', render: renderShopStanding },
    { key: 'onboarding', title: 'New shops', render: renderOnboarding },
    { key: 'shops_to_watch', title: 'Large shops in trouble', wide: true, scope: 'Last 90 days', render: renderShopsToWatch },
    { key: 'shop_types', title: 'Sales by kind of shop', render: renderShopTypes },
    { key: 'concentration', title: 'How much the largest shops sell', allMarkets: true, scope: 'Last 90 days', render: renderConcentration },
    { key: 'shipping_service', title: 'Shipping', render: renderShippingService },
    { key: 'chat_service', title: 'Answering chats', render: renderChatService },
    { key: 'shop_cohorts', title: 'Do shops keep selling?', wide: true, scope: 'Since the first full month', render: renderShopCohorts },
    { key: 'moderation', title: 'Listing review and penalties', wide: true, render: renderModeration }] },
  { id: 'marketing', name: 'Marketing', icon: 'M4 10v4h3l8 4V6l-8 4zM18.5 9.5a4 4 0 0 1 0 5', cards: [
    { key: 'campaigns', title: 'Campaigns', wide: true, render: renderCampaigns },
    { key: 'vouchers', title: 'Vouchers', render: renderVouchers },
    { key: 'coins', title: 'Coins', render: renderCoins },
    { key: 'affiliate_channels', title: 'Affiliates by channel', render: renderAffiliateChannels },
    { key: 'affiliate_leaders', title: 'Top affiliates', scope: 'Last 90 days', render: renderAffiliateLeaders },
    { key: 'live', title: 'Live selling', wide: true, render: renderLive }] },
  { id: 'advertising', name: 'Advertising', icon: 'M12 20a8 8 0 1 0 0-16 8 8 0 0 0 0 16zM12 15a3 3 0 1 0 0-6 3 3 0 0 0 0 6z', cards: [
    { key: 'ads_trend', title: 'Ad spend and what it sells', wide: true, render: renderAdsTrend },
    { key: 'ads_by_type', title: 'By kind of ad', render: renderAdsByType },
    { key: 'keywords', title: 'Keywords that cost the most', render: renderKeywords },
    { key: 'advertisers', title: 'Largest advertisers', wide: true, scope: 'Last 90 days', render: renderAdvertisers }] },
  { id: 'logistics', name: 'Logistics', icon: 'M3 7h11v9H3zM14 10h4l3 3v3h-7M7 19a1.8 1.8 0 1 0 0-3.6A1.8 1.8 0 0 0 7 19zM17 19a1.8 1.8 0 1 0 0-3.6 1.8 1.8 0 0 0 0 3.6z', cards: [
    { key: 'carriers', title: 'Carriers', wide: true, render: renderCarriers },
    { key: 'returns', title: 'Returns and refunds', render: renderReturns },
    { key: 'disputes', title: 'Disputes', render: renderDisputes },
    { key: 'stock', title: 'Stock', scope: 'Right now', render: renderStock },
    { key: 'fulfilment_centres', title: 'Fulfilment centres', scope: 'Right now, parcels of the last 30 days', render: renderFulfilmentCentres }] },
  { id: 'finance', name: 'Finance', icon: 'M4 7h16v11H4zM4 11h16M15 15h2', cards: [
    { key: 'revenue', title: 'Revenue', wide: true, render: renderRevenue },
    { key: 'revenue_months', title: 'Revenue by source', wide: true, scope: 'Since the first full month', render: renderRevenueMonths },
    { key: 'settlement_control', title: 'Settlement control', wide: true, render: renderSettlementControl },
    { key: 'payouts', title: 'Sellers\' wallets', wide: true, render: renderPayouts },
    { key: 'payment_methods', title: 'How buyers pay', render: renderPaymentMethods },
    { key: 'payment_failures', title: 'Failed payments', render: renderPaymentFailures },
    { key: 'cash_on_delivery', title: 'Cash on delivery against paying up front', render: renderCashOnDelivery },
    { key: 'shipping_subsidy', title: 'Who pays for delivery', render: renderShippingSubsidy }] },
  { id: 'support', name: 'Support', icon: 'M5 5h14v10h-7l-4 4v-4H5z', cards: [
    { key: 'tickets_trend', title: 'Tickets', wide: true, render: renderTicketsTrend },
    { key: 'ticket_categories', title: 'What people ask about', render: renderTicketCategories },
    { key: 'ratings', title: 'Product ratings', render: renderRatings }] },
];

// ------------------------------------------------------------------ page

const PERIODS = ['1', '3', '6', '12'];

// Which table a card reads and when it was last written, under the card.
async function showBuilt(tab, load) {
  let built = {};
  try {
    ({ built } = await ask('when the tables were built', `api/built/${tab.id}`, load));
  } catch (error) {
    return; // The figures are what matters; the cards show without it.
  }
  if (load.tab !== currentLoad.tab) return;
  for (const card of tab.cards) {
    const answer = lastAnswer.get(cardId(card));
    const mart = answer && answer.mart;
    if (mart && built[mart]) {
      byId(cardId(card)).querySelector('.card-foot').textContent = `${mart} · built ${utcTime.format(new Date(`${built[mart]}Z`))} UTC`;
    }
  }
}

byId('market').append(...Object.entries(MARKETS).map(([code, name]) => el('option', { value: code }, name)));
byId('market').addEventListener('change', (event) => show({ market: event.target.value }));
for (const button of byId('months').children) button.addEventListener('click', () => show({ months: button.dataset.months }));

openPage({
  tabs: TABS,
  // Relative: this page is at /internal/.
  question: (card, { market, months }) => `api/cards/${card.key}?market=${card.allMarkets ? '' : market}&months=${card.scope ? '3' : months}`,
  address: ({ tab, market, months }) => `?${new URLSearchParams({ tab, ...(market && { market }), months })}`,
  fromAddress() {
    const wanted = new URLSearchParams(location.search);
    const pick = (name, allowed, otherwise) => (allowed.includes(wanted.get(name)) ? wanted.get(name) : otherwise);
    return {
      tab: pick('tab', TABS.map((tab) => tab.id), 'overview'),
      market: pick('market', Object.keys(MARKETS), ''),
      months: pick('months', PERIODS, '3'),
    };
  },
  title: (now, tab) => `${tab.name} · Marketplace Insights`,
  controls({ market, months }) {
    byId('market').value = market;
    for (const button of byId('months').children) button.setAttribute('aria-pressed', String(button.dataset.months === months));
  },
  scopeOf: (card) => [card.allMarkets && 'All markets', card.scope].filter(Boolean).join(' · '),
  draw(card, answer, section) {
    // A sum over no rows is a row of nothing.
    const empty = answer.rows.every((row) => Object.values(row).every((value) => value == null));
    return empty ? el('p', { class: 'empty' }, 'Nothing in this period.') : card.render(answer.rows, answer, section);
  },
  answered(answer, load) {
    // A card asked before the filters were changed again has the period of then.
    if (load !== currentLoad) return;
    byId('period-caption').textContent = `${formatPeriod(answer.period)} · `
      + (answer.before.comparable
        ? `compared with ${formatPeriod(answer.before)}`
        : `no earlier period to compare with, the data starts on ${dayMonthYear.format(asDate(answer.data_start_date))}`)
      + ' · US dollars';
  },
  opened: showBuilt,
});
