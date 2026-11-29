// 静态契约测试：index.html / app.js / style.css 的关键元素必须保持一致
const fs = require('fs');
const path = require('path');

const root = path.join(__dirname, '..');
const html = fs.readFileSync(path.join(root, 'webroot/index.html'), 'utf8');
const js = fs.readFileSync(path.join(root, 'webroot/app.js'), 'utf8');
const css = fs.readFileSync(path.join(root, 'webroot/style.css'), 'utf8');

let pass = 0;
let fail = 0;
function ok(name) { pass++; }
function bad(name) { fail++; console.log('FAIL: ' + name); }
function has(name, hay) { hay.includes(name) ? ok(name) : bad(name); }

const ids = [
  'mode-seg', 'mode-desc', 'global-toggle', 'global-title', 'global-sub',
  'hero-title', 'hero-chip', 'hero-trigger-box', 'hero-global-box',
  'hero-session', 'hero-sub', 'hero-app', 'hero-img', 'hero-icon',
  'dot', 'm-moved', 'm-failed', 'm-triggers', 'm-targets',
  'setup-tip', 'trigger-global-banner', 'btn-switch-trigger',
  'restore-seg', 'restore-desc', 'interval-seg', 'pending-card', 'pending-count', 'pending-restore',
  'trigger-count', 'search-trigger', 'list-trigger', 'cats-trigger',
  'scope-count',
  'scope-global-hint', 'list-hint', 'search-target', 'list-target', 'cats-target',
  'label-banner', 'btn-label-retry', 'label-banner-scope', 'btn-label-retry-scope',
  'btn-select-all', 'btn-select-none', 'btn-restore', 'btn-diag',
  'btn-refresh', 'modal-global', 'btn-global-cancel', 'btn-global-ok',
  'diag', 'diag-out', 'btn-diag-close', 'toast',
  'sys-toggle-trigger', 'sys-toggle-scope', 'btn-custom-paths', 'path-count',
  'modal-paths', 'path-close', 'path-mode-seg', 'path-input', 'path-add',
  'path-warn', 'path-list',
  'panel-status', 'panel-trigger', 'panel-scope'
];

for (const id of ids) {
  has(`id="${id}"`, html);
  if (!id.startsWith('panel-')) has(id, js);
}
has("'panel-'", js);

for (const s of ['setmode', 'setenabled', 'settarget', 'settargets',
  'setrestore', 'setinterval', 'restoreall', 'getPackagesInfo', 'data-icon', 'iconCache',
  'applyStaticIcons', 'ensureIcons', 'localStorage', 'applyFilters', 'data-cat']) {
  has(s, js);
}

for (const s of ['.mode-card', '.switch', '.segmented.compact', '.banner',
  '.applist', '.tabbar', '.cats', '.app-row.hide', '[hidden]']) {
  has(s, css);
}

has('updateJson=https://raw.githubusercontent.com', fs.readFileSync(path.join(root, 'module.prop'), 'utf8'));

console.log('----------------------------------------');
console.log(`PASS=${pass} FAIL=${fail}`);
if (fail === 0) console.log('UI_CONTRACT_PASSED');
else process.exit(1);
