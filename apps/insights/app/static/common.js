'use strict';

// What the pages share: how figures are written, how elements, tables and
// charts are built, how the API is asked, and the footer that says how long
// the answers took. Nothing here knows what a figure is about.
//
// A page loads this first, then its own script, which describes its tabs and
// cards and hands them to openPage() (at the end of this file).
//
// Everything that comes from the API (shop names, product titles) is put
// into the page as text, never as HTML.

// ------------------------------------------------------------ formatting

// Symbols and decimals of the six markets' currencies, and of the US dollar the
// markets are added up in. Rupiah and dong have no minor unit in practice, and
// their amounts run to billions.
const CURRENCIES = {
  IDR: { symbol: 'Rp ', decimals: 0 },
  VND: { symbol: '₫', decimals: 0 },
  THB: { symbol: '฿', decimals: 2 },
  PHP: { symbol: '₱', decimals: 2 },
  MYR: { symbol: 'RM ', decimals: 2 },
  SGD: { symbol: 'S$', decimals: 2 },
  USD: { symbol: '$', decimals: 2 },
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

// ------------------------------------------------------- parts of a card

const num = (label, more = '') => ({ label, class: `num ${more}`.trim() });
const text = (label, more) => ({ label, class: more });

// A name with a line under it, and optionally a bar for the row's size.
function named(title, under, size, largest) {
  return [
    el('div', { class: 'cell-title' }, title),
    under && el('div', { class: 'cell-sub' }, under),
    size != null && bar(size, largest, { track: 'inline-bar' }),
  ];
}

const note = (...parts) => el('p', { class: 'note' }, ...parts);
const stats = (...items) => el('div', { class: 'stat-row' }, ...items);
const legend = (...series) => el('div', { class: 'legend' }, series.map(([label, colour]) => el('span', {},
  el('i', { class: 'swatch', style: `background:var(${colour})` }), label)));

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

// The labels are days unless the chart says how to write them. `stacked` puts
// the series of a bar chart on top of each other.
function chartOptions({ tooltipLines, tooltipTitle = (label) => weekdayDayMonth.format(asDate(label)),
  axisLabel = (label) => dayMonth.format(asDate(label)), stacked = false }) {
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
        // tooltipLines has every series' line, so only the first series asks for them.
        filter: (item) => item.datasetIndex === 0,
        callbacks: {
          title: (items) => (items.length ? tooltipTitle(items[0].label) : ''),
          label: (item) => tooltipLines(item.dataIndex),
        },
      },
    },
    scales: {
      x: {
        stacked,
        grid: { display: false },
        border: { color: token('--axis') },
        ticks: {
          color: muted,
          maxRotation: 0,
          autoSkipPadding: 18,
          callback(value) { return axisLabel(this.getLabelForValue(value)); },
        },
      },
      y: {
        stacked,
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

// Lines over days. series: { label, colour, column, format }. `extra` adds lines to
// what the pointer shows, and `marked` says which days get a dot.
function lines(card, rows, { day, series, caption, headers, cells, format = formatCount, extra = () => [], marked, height }) {
  return figure(card, {
    caption,
    height,
    legend: series.length > 1 && legend(...series.map((each) => [each.label, each.colour])),
    headers,
    rows: rows.map(cells),
    chart: () => ({
      type: 'line',
      data: {
        labels: rows.map((row) => row[day]),
        datasets: series.map(({ colour, column }) => ({
          data: rows.map((row) => row[column]),
          borderColor: token(colour),
          borderWidth: 2,
          borderJoinStyle: 'round',
          backgroundColor: `${token(colour)}1a`,
          fill: series.length === 1,
          pointRadius: rows.map((row) => (marked && marked(row) ? 4 : 0)),
          pointBackgroundColor: token(colour),
          pointBorderColor: token('--surface'),
          pointBorderWidth: 2,
          pointHoverRadius: 4,
          pointHoverBackgroundColor: token(colour),
          pointHoverBorderColor: token('--surface'),
          pointHoverBorderWidth: 2,
        })),
      },
      options: chartOptions({ tooltipLines: (index) => [
        ...series.map((each) => `${each.label}: ${(each.format || format)(rows[index][each.column])}`), ...extra(rows[index])] }),
      plugins: [crosshair],
    }),
  });
}

// Columns per week or month, the series on top of each other.
function stackedColumns(card, rows, { period, periodLabel, series, caption, headers, cells, format, extra = () => [], height }) {
  return figure(card, {
    caption,
    height,
    legend: legend(...series.map((each) => [each.label, each.colour])),
    headers,
    rows: rows.map(cells),
    chart: () => ({
      type: 'bar',
      data: {
        labels: rows.map((row) => row[period]),
        datasets: series.map(({ colour, column }, index) => ({
          data: rows.map((row) => row[column]),
          backgroundColor: token(colour),
          // The gap between two colours is a line of the surface itself.
          borderColor: token('--surface'),
          borderWidth: { top: index < series.length - 1 ? 2 : 0 },
          borderRadius: index === series.length - 1 ? { topLeft: 4, topRight: 4 } : 0,
          maxBarThickness: 24,
        })),
      },
      options: chartOptions({
        stacked: true,
        tooltipTitle: periodLabel,
        axisLabel: periodLabel,
        tooltipLines: (index) => [...series.map(({ label, column }) => `${label}: ${format(rows[index][column])}`), ...extra(rows[index])],
      }),
    }),
  });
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

// ------------------------------------------------------- a page of tabs

// A page is a sidebar of tabs, and on each tab a card for each question. What
// it shows is a plain object, `shown`: the tab and whatever the page's filters
// choose. A tab's cards are asked for when it is opened, in parallel, and each
// renders (or fails) on its own, so a slow or empty one never holds up or
// breaks the rest. The page describes itself:
//
//   tabs          [{ id, name, icon, cards }], a card being { key, title, wide, scope, render }.
//                 `scope` is said beside the title of a card that does not follow the filters
//   question      (card, shown) => the address of the card's answer. Only what the card depends
//                 on may be in it: a card is asked again when its question changes
//   address       (shown) => the end of the page's own address, to come back to this
//   fromAddress   () => `shown` as the address has it, or null when nobody is chosen yet
//   title         (shown, tab) => the browser tab's title
//   controls      (shown, tab) => puts the filters in the position they are in
//   subject       the field of `shown` the page is about, when it has one: a new shop makes new cards
//   choices       who the page can be about, for the search field and the list to start from
//
// and, where it needs them:
//
//   draw          (card, answer, section) => the card's content, instead of card.render(answer, section)
//   scopeOf       (card) => instead of card.scope
//   answered      (answer, load, card) => for what is shown outside the cards
//   opened        (tab, load) => when all of a newly opened tab's cards have their answers
//   failed        (error) => true when the page has dealt with it
let page = null;
let shown = null;
// One load: what was shown when the questions were asked. For the footer.
let currentLoad = null;
// What each card was last asked. An answer to anything else came too late.
const asked = new Map();
// The last answer of each card, to draw it again without asking again.
const lastAnswer = new Map();

const cardId = (card) => `card-${card.key}`;

// A line drawing for a tab, on a grid of 24.
function icon(path) {
  const make = (tag, attributes) => {
    const node = document.createElementNS('http://www.w3.org/2000/svg', tag);
    for (const [name, value] of Object.entries(attributes)) node.setAttribute(name, value);
    return node;
  };
  const drawing = make('svg', { viewBox: '0 0 24 24', 'aria-hidden': 'true' });
  drawing.append(make('path', { d: path }));
  return drawing;
}

function drawCard(card) {
  const section = byId(cardId(card));
  const answer = lastAnswer.get(section.id);
  discardChart(section.id);
  const content = page.draw ? page.draw(card, answer, section) : card.render(answer, section);
  fill(cardBody(section), [content].flat(3));
}

function rerender(id) {
  const card = page.tabs.flatMap((tab) => tab.cards).find((each) => cardId(each) === id);
  if (card && lastAnswer.has(id)) drawCard(card);
}

async function loadCard(card, load) {
  const section = byId(cardId(card));
  const question = page.question(card, load);
  // Compared with the section too: leaving a tab and coming back makes new ones.
  const tooLate = () => asked.get(section.id) !== question || byId(section.id) !== section;
  asked.set(section.id, question);
  section.classList.add('is-loading');
  try {
    const answer = await ask(card.title, question, load);
    if (tooLate()) return;
    lastAnswer.set(section.id, answer);
    if (page.answered) page.answered(answer, load, card);
    drawCard(card);
  } catch (error) {
    if (tooLate() || (page.failed && page.failed(error))) return;
    asked.delete(section.id);
    lastAnswer.delete(section.id);
    discardChart(section.id);
    fill(cardBody(section), el('p', { class: 'problem' }, `This card could not be loaded. ${error.message}`));
  }
  section.classList.remove('is-loading');
}

function show(changes, { remember = true } = {}) {
  const before = shown;
  shown = { ...shown, ...changes };
  const tab = page.tabs.find((each) => each.id === shown.tab);
  const newCards = !before || before.tab !== shown.tab || (page.subject && before[page.subject] !== shown[page.subject]);
  currentLoad = { ...shown, purpose: `for ${tab.name}` };
  if (remember) history.pushState(null, '', page.address(shown));

  if (page.choices) {
    byId('chooser').hidden = true;
    byId('dashboard').hidden = false;
  }
  byId('tabs').hidden = page.tabs.length < 2;
  for (const link of byId('tabs').children) {
    if (link.dataset.tab === tab.id) link.setAttribute('aria-current', 'page'); else link.removeAttribute('aria-current');
    link.href = page.address({ ...shown, tab: link.dataset.tab });
  }
  byId('tab-title').textContent = tab.name;
  page.controls(shown, tab);

  if (newCards) {
    clearCards();
    fill(byId('cards'), tab.cards.map((card) => {
      const scope = page.scopeOf ? page.scopeOf(card) : card.scope;
      return el('section', { class: card.wide ? 'card card-wide' : 'card', id: cardId(card) },
        el('div', { class: 'card-head' }, el('h2', {}, card.title), scope && el('span', { class: 'card-scope' }, scope)),
        el('div', { class: 'card-body' }, el('p', { class: 'empty' }, 'Loading…')),
        el('div', { class: 'card-foot' }));
    }));
    // The sidebar stays in view, so a tab may be opened from far down another.
    if (before) scrollTo(0, 0);
  }
  document.title = page.title(shown, tab);
  // A card that ignores what changed keeps its answer.
  const affected = tab.cards.filter((card) => asked.get(cardId(card)) !== page.question(card, shown));
  const load = currentLoad;
  Promise.all(affected.map((card) => loadCard(card, load))).then(() => {
    if (newCards && page.opened && currentLoad && load.tab === currentLoad.tab) page.opened(tab, load);
  });
  renderFooter();
}

function clearCards() {
  for (const id of [...charts.keys()]) discardChart(id);
  asked.clear();
  lastAnswer.clear();
}

function openPage(description) {
  page = description;
  // The charts' text in the page's own typeface.
  if (typeof Chart !== 'undefined') Chart.defaults.font.family = getComputedStyle(document.body).fontFamily;
  fill(byId('tabs'), page.tabs.map((tab) => {
    const link = el('a', { 'data-tab': tab.id, 'aria-label': tab.name }, icon(tab.icon), el('span', { class: 'tab-name' }, tab.name));
    link.addEventListener('click', (event) => {
      // With a modifier key it opens in a new browser tab, as any link does.
      if (event.metaKey || event.ctrlKey || event.shiftKey) return;
      event.preventDefault();
      show({ tab: tab.id });
      link.scrollIntoView({ block: 'nearest', inline: 'nearest' });
    });
    return link;
  }));
  if (page.choices) setUpPicker();
  setUpSidebar();
  // Chart colours are read from the page's tokens when a chart is drawn, so
  // a change between light and dark needs the charts drawn again.
  matchMedia('(prefers-color-scheme: dark)').addEventListener('change', () => {
    for (const id of [...charts.keys()]) rerender(id);
  });
  const follow = () => {
    const wanted = page.fromAddress();
    if (wanted) show(wanted, { remember: false }); else showChooser();
  };
  addEventListener('popstate', follow);
  follow();
}

// Folds the sidebar to a strip of icons and back, and remembers it for the
// next page. A line in each page's head puts it back before the first paint.
function foldSidebar(folded) {
  document.documentElement.classList.toggle('is-folded', folded);
  const label = folded ? 'Open the sidebar' : 'Fold the sidebar';
  const toggle = byId('sidebar-toggle');
  toggle.setAttribute('aria-expanded', String(!folded));
  toggle.setAttribute('aria-label', label);
  toggle.title = label;
  // The names are in sight while it is open.
  for (const link of byId('tabs').children) link.title = folded ? link.getAttribute('aria-label') : '';
  try {
    localStorage.setItem('sidebar', folded ? 'folded' : 'open');
  } catch (error) {
    // Without storage it folds for this page only.
  }
}

function setUpSidebar() {
  const isFolded = () => document.documentElement.classList.contains('is-folded');
  byId('sidebar-toggle').addEventListener('click', () => foldSidebar(!isFolded()));
  if (page.choices) {
    const label = byId('picker-input').placeholder;
    const open = el('button', { type: 'button', class: 'icon-button picker-open', 'aria-label': label, title: label },
      icon('M11 18a7 7 0 1 0 0-14 7 7 0 0 0 0 14zM16 16l4.5 4.5'));
    open.addEventListener('click', () => {
      foldSidebar(false);
      byId('picker-input').focus();
    });
    byId('tabs').before(open);
  }
  foldSidebar(isFolded());
}

// ------------------------------------------------- who the page is about

// page.choices: search(text, limit) => what matches, best first; describe(one)
// => its name and a line under it; choose(one); hint and none, two sentences.

function describeChoice(one) {
  const [name, under] = page.choices.describe(one);
  return [el('span', { class: 'option-name' }, name), el('span', { class: 'option-meta' }, under)];
}

// The page before anyone is chosen: a search field and a few to start from.
async function showChooser(message) {
  shown = null;
  currentLoad = null;
  clearCards();
  fill(byId('cards'));
  byId('dashboard').hidden = true;
  byId('tabs').hidden = true;
  byId('chooser').hidden = false;
  byId('chooser-message').textContent = [message, page.choices.hint].filter(Boolean).join(' ');
  try {
    fill(byId('chooser-list'), (await page.choices.search('', 12)).map((one) => {
      const button = el('button', { type: 'button' }, describeChoice(one));
      button.addEventListener('click', () => page.choices.choose(one));
      return el('li', {}, button);
    }));
  } catch (error) {
    byId('chooser-message').textContent = `The list could not be loaded. ${error.message}`;
  }
}

function setUpPicker() {
  const input = byId('picker-input');
  const list = byId('picker-results');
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
  const choose = (one) => {
    input.value = '';
    input.blur();
    close();
    page.choices.choose(one);
  };
  const search = async () => {
    const mine = ++latestSearch;
    let found;
    try {
      found = await page.choices.search(input.value.trim(), 8);
    } catch (error) {
      found = [];
    }
    // An answer to an earlier keystroke may arrive after a later one's.
    if (mine !== latestSearch) return;
    options = found;
    fill(list, (found.length
      ? found.map((one) => {
        const item = el('li', { role: 'option', 'aria-selected': 'false' }, describeChoice(one));
        // mousedown, not click: it comes before the input loses focus.
        item.addEventListener('mousedown', (event) => { event.preventDefault(); choose(one); });
        return item;
      })
      : el('li', { class: 'none' }, page.choices.none)));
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
