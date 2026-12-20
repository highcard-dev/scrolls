const $ = (selector) => document.querySelector(selector);
const el = (tag, text) => Object.assign(document.createElement(tag), { textContent: text });
const dialog = $('dialog'),
  content = $('article'),
  grid = $('section');
let offset = 0,
  type = '',
  pending,
  timer;
function picture(asset) {
  const img = Object.assign(document.createElement('img'), {
    src: asset.image,
    alt: asset.title,
    loading: 'lazy',
    referrerPolicy: 'no-referrer',
  });
  img.onerror = () => img.replaceWith(el('span', 'Preview unavailable'));
  return img;
}
function details(asset) {
  const preview = asset.audio
    ? Object.assign(document.createElement('audio'), {
        src: asset.audio,
        controls: true,
        preload: 'none',
      })
    : picture(asset);
  const link = Object.assign(el('a', 'View on source site ↗'), {
    href: asset.url,
    target: '_blank',
    rel: 'noreferrer',
    className: 'action',
  });
  content.replaceChildren(
    el('h2', asset.title),
    preview,
    el('p', [asset.source, asset.type, asset.license].join(' · ')),
    el('p', asset.tags),
    link,
  );
  dialog.showModal();
}
dialog.onclose = () => content.replaceChildren();
$('#connect').onclick = () => {
  content.replaceChildren(
    el('h2', 'MCP tools'),
    el('p', 'Use the private tools port in Druid with the /mcp path and Streamable HTTP.'),
    el('code', 'search_assets'),
    el('p', 'Search by query, source or type. Use offset and limit to page through results.'),
    el('code', 'get_asset'),
    el('p', 'Pass an id from search results to get the preview, license and source link.'),
  );
  dialog.showModal();
};
function card(asset) {
  const btn = el('button', ''),
    frame = el('figure', '');
  btn.className = 'card';
  frame.append(asset.audio ? el('span', '♫  Listen to preview') : picture(asset));
  btn.append(frame, el('b', asset.title), el('small', asset.source + ' · ' + asset.type));
  btn.onclick = () => details(asset);
  return btn;
}
async function load() {
  pending?.abort();
  const { signal } = (pending = new AbortController());
  const params = new URLSearchParams({ query: $('input').value, offset });
  if (type) params.set('type', type);
  if ($('#source').value) params.set('source', $('#source').value);
  try {
    const response = await fetch('./assets?' + params, { signal });
    if (!response.ok) throw Error();
    const { total, items, types, sources } = await response.json();
    if (signal.aborted) return;
    if (!$('nav').childElementCount) {
      for (const source of sources) $('#source').add(new Option(source, source));
      for (const value of ['', ...types]) {
        const btn = el('button', value || 'All');
        btn.value = value;
        btn.onclick = () => {
          type = value;
          resetPage();
        };
        $('nav').append(btn);
      }
    }
    for (const btn of $('nav').children) btn.setAttribute('aria-pressed', String(btn.value === type));
    $('#count').textContent = total
      ? total + ' result' + (total === 1 ? '' : 's')
      : 'No matches. Try another term or reset filters.';
    $('#range').textContent = total ? offset + 1 + '–' + (offset + items.length) + ' of ' + total : '';
    $('#prev').disabled = offset === 0;
    $('#next').disabled = offset + items.length >= total;
    grid.replaceChildren(...items.map(card));
  } catch {
    if (signal.aborted) return;
    grid.replaceChildren();
    $('#range').textContent = '';
    $('#count').textContent = 'Catalog unavailable. Reset to retry.';
  }
}
function resetPage() {
  offset = 0;
  load();
}
$('input').oninput = () => {
  clearTimeout(timer);
  timer = setTimeout(resetPage, 150);
};
$('#source').onchange = resetPage;
$('main form').onsubmit = (event) => {
  event.preventDefault();
  resetPage();
};
$('main form').onreset = () => {
  type = '';
  setTimeout(resetPage);
};
for (const [id, delta] of [
  ['#prev', -12],
  ['#next', 12],
]) {
  $(id).onclick = () => {
    offset = Math.max(0, offset + delta);
    load();
    $('nav').scrollIntoView();
  };
}
load();
