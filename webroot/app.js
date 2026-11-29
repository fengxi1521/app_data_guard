(function () {
  'use strict';

  var BASES = [
    '/data/adb/modules_update/app_data_guard',
    '/data/adb/modules/app_data_guard'
  ];

  var BASE = null;
  var apps = [];
  var appMap = {};
  var st = {};
  var mode = 'trigger';
  var enabled = false;
  var globalActive = false;
  var restoreMode = 'auto';
  var intervalSec = 3;
  var pendingCount = 0;
  var tab = 'status';
  var cats = { trigger: 'all', target: 'all' };
  var customPaths = [];
  var pathMode = 'backup';
  var showSys = true;
  try { showSys = localStorage.getItem('adg_show_sys') !== '0'; } catch (e) {}

  var busy = {};
  var iconCache = {};
  var ICON_STORE = 'adg_icons_v1';
  var bulkStamp = '';
  var bulkRunning = false;
  var bulkTries = 0;

  var iconsReady = false;
  var iconStamp = '0';
  var labelsStamp = '0';

  var cbCounter = 0;
  var pollTimer = null;
  var polling = false;
  var pendingGlobal = null;

  function $(id) { return document.getElementById(id); }
  function $$(sel) { return Array.prototype.slice.call(document.querySelectorAll(sel)); }

  function esc(s) {
    return String(s == null ? '' : s).replace(/[&<>"']/g, function (c) {
      return { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c];
    });
  }

  function hueOf(s) {
    var h = 0;
    for (var i = 0; i < s.length; i++) h = (h * 31 + s.charCodeAt(i)) % 360;
    return h;
  }

  function initial(name) {
    var s = String(name || '?').trim();
    return s ? s.charAt(0).toUpperCase() : '?';
  }

  function sq(s) {
    return "'" + String(s == null ? '' : s).replace(/'/g, "'\\''") + "'";
  }

  function findApp(pkg) { return appMap[pkg] || null; }

  var toastTimer = null;
  function toast(msg) {
    var el = $('toast');
    el.textContent = msg;
    el.classList.add('show');
    clearTimeout(toastTimer);
    toastTimer = setTimeout(function () { el.classList.remove('show'); }, 2400);
  }

  function bridge() {
    if (window.ksu) return window.ksu;
    if (window.apatch) return window.apatch;
    if (window.mgr) return window.mgr;
    return null;
  }

  function bridgeName() {
    if (window.ksu) return 'ksu';
    if (window.apatch) return 'apatch';
    if (window.mgr) return 'mgr';
    return 'none';
  }

  function sh(cmd, timeoutMs) {
    var b = bridge();
    if (!b || typeof b.exec !== 'function') {
      return Promise.reject(new Error('请在 KernelSU / APatch / FinaSU 的模块页面中打开本界面'));
    }
    return new Promise(function (resolve, reject) {
      var name = '__adg_exec_' + Date.now() + '_' + (cbCounter++);
      var finished = false;
      var timer = setTimeout(function () {
        if (!finished) {
          finished = true;
          try { delete window[name]; } catch (e) {}
          reject(new Error('命令执行超时：' + cmd));
        }
      }, timeoutMs || 20000);

      window[name] = function (errno, stdout, stderr) {
        if (finished) return;
        finished = true;
        clearTimeout(timer);
        try { delete window[name]; } catch (e) {}
        stdout = stdout == null ? '' : String(stdout);
        stderr = stderr == null ? '' : String(stderr);
        if (stderr && !stdout) reject(new Error(stderr.trim()));
        else resolve(stdout);
      };

      try {
        var ret = b.exec(cmd, JSON.stringify({ cwd: '/' }), name);
        if (ret && typeof ret.then === 'function') {
          ret.then(function (r) {
            if (finished) return;
            finished = true;
            clearTimeout(timer);
            try { delete window[name]; } catch (e) {}
            if (r && typeof r === 'object') {
              resolve(String(r.stdout == null ? '' : r.stdout));
            } else {
              resolve(String(r == null ? '' : r));
            }
          }, function (e) {
            if (finished) return;
            finished = true;
            clearTimeout(timer);
            try { delete window[name]; } catch (e2) {}
            reject(e);
          });
        }
      } catch (e) {
        if (!finished) {
          finished = true;
          clearTimeout(timer);
          try { delete window[name]; } catch (e2) {}
          reject(e);
        }
      }
    });
  }

  function api(args, timeoutMs) {
    if (!BASE) return Promise.reject(new Error('模块脚本尚未生效'));
    return sh('MODDIR=' + BASE + ' sh ' + BASE + '/scripts/api.sh ' + args, timeoutMs);
  }

  function resolveBase() {
    return BASES.reduce(function (p, b) {
      return p.then(function (found) {
        if (found) return found;
        return sh('test -f ' + b + '/scripts/api.sh && echo OK').then(function (out) {
          return String(out).indexOf('OK') >= 0 ? b : null;
        }).catch(function () { return null; });
      });
    }, Promise.resolve(null));
  }

  function parseList(out) {
    var list = [];
    String(out || '').split('\n').forEach(function (line) {
      if (!line) return;
      var p = line.split('\t');
      if (p.length < 2) return;
      list.push({
        pkg: p[0],
        label: p[1] || p[0],
        trigger: p[2] === '1',
        target: p[3] === '1',
        active: p[4] === '1',
        xp: p[5] === '1',
        mgr: p[6] === '1',
        sys: p[7] === '1'
      });
    });
    list.sort(function (a, b) { return String(a.label).localeCompare(String(b.label), 'zh'); });
    return list;
  }

  function parseStatus(out) {
    var o = {};
    String(out || '').split('\n').forEach(function (line) {
      var i = line.indexOf('=');
      if (i > 0) o[line.slice(0, i).trim()] = line.slice(i + 1).trim();
    });
    return o;
  }

  // 用管理器的应用信息接口补全名称与图标（dex 不可用时也能显示）
  var pmDone = false;
  function enrichLabels(force) {
    var b = bridge();
    if (!b || (pmDone && !force)) return;
    var fn = null;
    var thisArg = null;
    try {
      if (b.pm && typeof b.pm.getPackagesInfo === 'function') {
        fn = b.pm.getPackagesInfo;
        thisArg = b.pm;
      } else if (typeof b.getPackagesInfo === 'function') {
        fn = b.getPackagesInfo;
        thisArg = b;
      }
    } catch (e) { return; }
    if (!fn) return;

    var ret;
    try {
      ret = fn.call(thisArg, apps.map(function (a) { return a.pkg; }));
    } catch (e) { return; }
    if (typeof ret === 'string') {
      try { ret = JSON.parse(ret); } catch (e) { return; }
    }
    if (ret && typeof ret.then === 'function') {
      ret.then(consumePm, function () {});
      return;
    }
    consumePm(ret);
  }

  function consumePm(list) {
    if (!list) return;
    if (!Array.isArray(list)) {
      list = list.packages || list.data || list.list || [];
    }
    if (!list || !list.length) return;
    list.forEach(function (x) {
      if (!x) return;
      var pkg = x.packageName || x.pkg || x.package;
      if (!pkg) return;
      var label = x.appLabel || x.label || x.appName || x.name;
      if (label) {
        var a = findApp(pkg);
        if (a) a.label = String(label);
      }
      var icon = x.icon || x.iconBase64 || x.appIcon || x.iconData;
      if (typeof icon === 'string' && icon) {
        if (icon.indexOf('data:') !== 0) {
          icon = /^[A-Za-z0-9+\/=]+$/.test(icon.slice(0, 64)) ? ('data:image/png;base64,' + icon) : '';
        }
        if (icon) iconCache[pkg] = icon;
      }
    });
    pmDone = true;
    applyManagerInfo();
  }

  function applyManagerInfo() {
    if (!apps.length) return;
    $$('.app-row').forEach(function (r) {
      var a = findApp(r.getAttribute('data-pkg'));
      if (!a) return;
      var nameEl = r.querySelector('.app-name');
      if (nameEl && nameEl.textContent !== a.label) nameEl.textContent = a.label;
      var letter = r.querySelector('.letter');
      if (letter) letter.textContent = initial(a.label);
    });
    if (mode === 'trigger') {
      var h = findApp(st.session_trigger || '');
      if (h) {
        $('hero-app-name').textContent = h.label;
        $('hero-letter').textContent = initial(h.label);
        $('hero-session').textContent = h.label;
      }
    }
    applyStaticIcons(false);
    updateLabelBanner();
  }

  function debounce(fn, ms) {
    var timer = null;
    return function () {
      clearTimeout(timer);
      timer = setTimeout(fn, ms);
    };
  }

  function matches(a, q) {
    if (!q) return true;
    return String(a.label).toLowerCase().indexOf(q) >= 0 ||
      String(a.pkg).toLowerCase().indexOf(q) >= 0;
  }

  function bindIcon(img) {
    if (img.getAttribute('data-bound') === '1') return;
    img.setAttribute('data-bound', '1');
    img.onload = function () {
      if (img.parentNode) img.parentNode.classList.add('has-icon');
    };
    img.onerror = function () {
      if (img.parentNode) img.parentNode.classList.remove('has-icon');
    };
  }

  function applyIcon(pkg) {
    var url = iconCache[pkg];
    if (!url) return;
    var imgs = $$('img[data-icon]');
    for (var i = 0; i < imgs.length; i++) {
      if (imgs[i].getAttribute('data-pkg') !== pkg) continue;
      bindIcon(imgs[i]);
      if (imgs[i].getAttribute('src') !== url) imgs[i].src = url;
    }
  }

  function applyStaticIcons(force) {
    var imgs = $$('img[data-icon]');
    for (var i = 0; i < imgs.length; i++) {
      var img = imgs[i];
      var pkg = img.getAttribute('data-pkg');
      if (!pkg) continue;
      var url = iconCache[pkg];
      if (!url) continue;
      if (!force && img.getAttribute('src')) continue;
      if (img.getAttribute('src') === url) continue;
      bindIcon(img);
      img.src = url;
    }
  }

  function readIconStore(stamp) {
    if (!stamp || stamp === '0') return;
    try {
      var raw = localStorage.getItem(ICON_STORE);
      if (!raw) return;
      var obj = JSON.parse(raw);
      if (!obj || obj.stamp !== stamp || !obj.icons) return;
      Object.keys(obj.icons).forEach(function (pkg) {
        if (obj.icons[pkg]) iconCache[pkg] = obj.icons[pkg];
      });
      bulkStamp = stamp;
    } catch (e) {}
  }

  function saveIconStore() {
    try {
      var icons = {};
      var n = 0;
      apps.forEach(function (a) {
        if (iconCache[a.pkg]) {
          icons[a.pkg] = iconCache[a.pkg];
          n++;
        }
      });
      if (!n) return;
      localStorage.setItem(ICON_STORE, JSON.stringify({ stamp: iconStamp, icons: icons }));
    } catch (e) {}
  }

  // 图标统一批量读取一次并缓存到 localStorage：WebUI 静态文件路径在不同管理器下并不可靠
  function ensureIcons() {
    if (!iconsReady || !apps.length || bulkRunning) return;
    if (bulkStamp === iconStamp || bulkTries >= 3) return;
    var pending = apps.filter(function (a) { return !iconCache[a.pkg]; });
    if (!pending.length) {
      bulkStamp = iconStamp;
      return;
    }

    bulkRunning = true;
    var queue = pending.map(function (a) { return a.pkg; });
    var total = queue.length;
    var got = 0;

    (function next() {
      var batch = queue.splice(0, 15);
      if (!batch.length) {
        bulkRunning = false;
        if (got >= Math.ceil(total * 0.8)) bulkStamp = iconStamp;
        else bulkTries++;
        if (bulkStamp === iconStamp) saveIconStore();
        return;
      }
      api('icon ' + batch.join(' '), 30000).then(function (out) {
        String(out || '').split('\n').forEach(function (line) {
          var i = line.indexOf('\t');
          if (i <= 0) return;
          var pkg = line.slice(0, i);
          var b64 = line.slice(i + 1).replace(/\s+/g, '');
          if (!b64) return;
          iconCache[pkg] = 'data:image/png;base64,' + b64;
          got++;
          applyIcon(pkg);
        });
      }).catch(function () {}).then(function () {
        setTimeout(next, 20);
      });
    })();
  }

  function rowHtml(a, kind) {
    var checked = kind === 'trigger' ? a.trigger : a.target;
    var disabled = kind === 'target' && mode === 'trigger' && a.trigger;
    var badges = [];
    if (disabled) badges.push('触发应用');
    else if (a.active) badges.push('已清理');
    if (a.sys) badges.push('系统');
    var badge = badges.join(' · ');

    return '<div class="app-row' + (checked ? ' on' : '') + (disabled ? ' disabled' : '') +
      '" data-pkg="' + esc(a.pkg) + '" data-kind="' + kind + '" data-on="' + (checked ? '1' : '0') + '"' +
      (disabled ? ' data-disabled="1"' : '') + '>' +
      '<div class="app-icon" style="--h:' + hueOf(a.pkg) + '">' +
      '<span class="letter">' + esc(initial(a.label)) + '</span>' +
      '<img data-icon data-pkg="' + esc(a.pkg) + '" alt="" loading="lazy" decoding="async">' +
      '</div>' +
      '<div class="app-meta"><div class="app-name">' + esc(a.label) + '</div>' +
      '<div class="app-pkg">' + esc(a.pkg) + (badge ? ' · ' + esc(badge) : '') + '</div></div>' +
      '<span class="check' + (checked ? ' on' : '') + '"></span>' +
      '</div>';
  }

  function listElOf(kind) { return $(kind === 'trigger' ? 'list-trigger' : 'list-target'); }
  function searchOf(kind) { return $(kind === 'trigger' ? 'search-trigger' : 'search-target'); }

  function renderList(kind) {
    var el = listElOf(kind);
    var html = apps.map(function (a) { return rowHtml(a, kind); }).join('');
    el.innerHTML = html + '<div class="empty" id="empty-' + kind + '" hidden></div>';
    applyFilters(kind);
    applyStaticIcons(false);
    updateCounts();
  }

  function applyFilters(kind) {
    var el = listElOf(kind);
    if (!el) return;
    var q = (searchOf(kind).value || '').trim().toLowerCase();
    var cat = cats[kind] || 'all';
    var rows = el.getElementsByClassName('app-row');
    var visible = 0;
    for (var i = 0; i < rows.length; i++) {
      var a = findApp(rows[i].getAttribute('data-pkg'));
      if (!a) continue;
      var show = true;
      if (cat === 'xp') show = !!a.xp;
      else if (cat === 'mgr') show = !!a.mgr;
      else if (cat === 'sys') show = !!a.sys;
      else if (cat === 'sel') show = kind === 'trigger' ? a.trigger : a.target;
      if (show && !showSys && a.sys) show = false;
      if (show && q) show = matches(a, q);
      rows[i].classList.toggle('hide', !show);
      if (show) visible++;
    }
    var empty = $('empty-' + kind);
    if (empty) {
      empty.hidden = visible > 0;
      empty.textContent = visible > 0 ? '' : (apps.length ? '没有匹配的应用' : '未读取到应用');
    }
  }

  function applySysToggle() {
    ['sys-toggle-trigger', 'sys-toggle-scope'].forEach(function (id) {
      var b = $(id);
      if (!b) return;
      b.classList.toggle('on', showSys);
      b.setAttribute('aria-pressed', showSys ? 'true' : 'false');
    });
    if (!showSys) {
      ['trigger', 'target'].forEach(function (kind) {
        if (cats[kind] !== 'sys') return;
        cats[kind] = 'all';
        var catsEl = $(kind === 'trigger' ? 'cats-trigger' : 'cats-target');
        if (catsEl) {
          $$('#' + catsEl.id + ' button').forEach(function (b) {
            b.classList.toggle('active', b.getAttribute('data-cat') === 'all');
          });
        }
      });
    }
    applyFilters('trigger');
    applyFilters('target');
  }

  function toggleSys() {
    showSys = !showSys;
    try { localStorage.setItem('adg_show_sys', showSys ? '1' : '0'); } catch (e) {}
    applySysToggle();
  }

  function parsePaths(out) {
    var list = [];
    String(out || '').split('\n').forEach(function (line) {
      if (!line) return;
      var i = line.indexOf('\t');
      if (i <= 0) return;
      list.push({ mode: line.slice(0, i), path: line.slice(i + 1) });
    });
    return list;
  }

  function renderPaths() {
    var el = $('path-list');
    var count = $('path-count');
    if (count) count.textContent = customPaths.length ? ' ' + customPaths.length : '';
    if (!el) return;
    if (!customPaths.length) {
      el.innerHTML = '<div class="empty">还没有自定义路径</div>';
      return;
    }
    el.innerHTML = customPaths.map(function (x) {
      var del = x.mode === 'delete';
      return '<div class="path-row" data-path="' + esc(x.path) + '">' +
        '<span class="path-text" title="' + esc(x.path) + '">' + esc(x.path) + '</span>' +
        '<button class="path-mode' + (del ? ' delete' : '') + '" data-path="' + esc(x.path) + '" data-mode="' + (del ? 'delete' : 'backup') + '">' + (del ? '永久删除' : '备份') + '</button>' +
        '<button class="path-del" data-path="' + esc(x.path) + '" aria-label="移除">×</button>' +
        '</div>';
    }).join('');
  }

  function loadPaths() {
    return api('pathlist').then(function (out) {
      customPaths = parsePaths(out);
      renderPaths();
    });
  }

  function addPath() {
    var input = $('path-input');
    var p = (input.value || '').trim();
    if (!p) return;
    if (p.charAt(0) !== '/') { toast('请输入绝对路径'); return; }
    if (p.indexOf('..') >= 0) { toast('路径不能包含 ..'); return; }
    if (pathMode === 'delete' && !confirm('永久删除 ' + p + '？\n将同时丢弃已有备份，无法恢复。')) return;
    api('pathadd ' + pathMode + ' ' + sq(p), 60000).then(function () {
      input.value = '';
      toast(pathMode === 'delete' ? '已添加永久删除路径' : '已添加备份路径');
      return loadPaths();
    }).catch(function (e) {
      toast(e && e.message ? e.message : '添加失败');
    });
  }

  function setPathMode(p, mode) {
    if (mode === 'delete' && !confirm('改为永久删除 ' + p + '？\n将同时丢弃已有备份，无法恢复。')) return;
    api('pathmode ' + mode + ' ' + sq(p), 60000).then(function () {
      return loadPaths();
    }).catch(function (e) {
      toast(e && e.message ? e.message : '修改失败');
    });
  }

  function delPath(p) {
    api('pathdel ' + sq(p), 30000).then(function () {
      return loadPaths();
    }).catch(function (e) {
      toast(e && e.message ? e.message : '移除失败');
    });
  }

  function openPaths() {
    $('modal-paths').classList.remove('hidden');
    loadPaths().catch(function (e) {
      toast(e && e.message ? e.message : '读取失败');
    });
  }

  function updateCounts() {
    var n = apps.filter(function (a) { return a.trigger; }).length;
    $('trigger-count').textContent = '已选 ' + n + ' 个';
  }

  function updateLabelBanner() {
    var labeled = 0;
    for (var i = 0; i < apps.length; i++) {
      if (apps[i].label && apps[i].label !== apps[i].pkg) labeled++;
    }
    var show = apps.length > 0 && labeled === 0;
    ['label-banner', 'label-banner-scope'].forEach(function (id) {
      var el = $(id);
      if (el) el.classList.toggle('hidden', !show);
    });
  }

  function renderScopeUI() {
    var isG = mode === 'global';
    $('scope-global-hint').classList.toggle('hidden', !isG);

    var targetCount = apps.filter(function (a) { return a.target; }).length;
    $('scope-count').textContent = '已选 ' + targetCount + ' 个';
    $('list-hint').textContent = isG ? '勾选后开启全局清理' : '勾选要清理的应用';
  }

  function setHeroApp(a) {
    var box = $('hero-app');
    if (!a) {
      box.classList.add('hidden');
      return;
    }
    box.classList.remove('hidden');
    $('hero-icon').style.setProperty('--h', hueOf(a.pkg));
    $('hero-letter').textContent = initial(a.label);
    $('hero-app-name').textContent = a.label;
    $('hero-app-pkg').textContent = a.pkg;
    var img = $('hero-img');
    img.setAttribute('data-pkg', a.pkg);
    var url = iconCache[a.pkg];
    if (!url) return;
    bindIcon(img);
    if (img.getAttribute('src') !== url) img.src = url;
  }

  function setText(id, v) {
    var el = $(id);
    if (el && el.textContent !== String(v)) el.textContent = String(v);
  }

  function applyStatus() {
    var daemon = st.daemon === '1';
    var phase = st.phase || 'idle';

    mode = st.mode === 'global' ? 'global' : 'trigger';
    enabled = st.enabled === '1';
    globalActive = st.global_active === '1';
    restoreMode = st.restore === 'manual' ? 'manual' : 'auto';
    intervalSec = parseInt(st.interval || '3', 10);
    if ([0, 3, 5, 10, 30, 60].indexOf(intervalSec) < 0) intervalSec = 3;
    pendingCount = parseInt(st.pending || '0', 10) || 0;

    var newStamp = st.icon_stamp || '0';
    var newReady = st.icons_ready === '1';
    var stampChanged = newStamp !== iconStamp;
    iconStamp = newStamp;
    iconsReady = newReady;
    labelsStamp = st.labels_stamp || labelsStamp;
    if (stampChanged) {
      bulkStamp = '';
      bulkTries = 0;
      readIconStore(iconStamp);
    }
    if (stampChanged || newReady) applyStaticIcons(stampChanged);
    if (newReady) ensureIcons();

    setText('restore-desc', restoreMode === 'manual'
      ? '会话结束后保留备份，需手动点「立即还原」'
      : '会话结束后自动还原数据');
    $$('#restore-seg button').forEach(function (b) {
      b.classList.toggle('active', b.getAttribute('data-restore') === restoreMode);
    });
    $$('#interval-seg button').forEach(function (b) {
      b.classList.toggle('active', parseInt(b.getAttribute('data-interval'), 10) === intervalSec);
    });
    setText('pending-count', pendingCount);
    $('pending-card').classList.toggle('hidden', pendingCount <= 0);

    $('dot').className = 'dot ' + (daemon ? 'ok' : 'bad');
    setText('mode-desc', mode === 'global' ? '无需进入应用，持续清理指定名单' : '触发应用运行时清理其他应用');
    $('trigger-global-banner').classList.toggle('hidden', mode !== 'global');

    $$('#mode-seg button').forEach(function (b) {
      b.classList.toggle('active', b.getAttribute('data-mode') === mode);
    });

    setText('m-moved', st.moved || '0');
    setText('m-failed', st.failed || '0');
    setText('m-triggers', st.triggers || '0');
    setText('m-targets', st.targets || '0');

    if (mode === 'global') {
      $('hero-trigger-box').classList.add('hidden');
      $('hero-global-box').classList.remove('hidden');
      setHeroApp(null);
      setText('hero-title', daemon ? (enabled ? (globalActive ? '全局清理中' : '正在启动…') : '全局模式') : '守护进程未运行');
      setText('hero-chip', '全局');
      setText('global-title', enabled ? (globalActive ? '已开启' : '正在启动…') : '已关闭');
      setText('global-sub', enabled
        ? ('持续清理 ' + (st.targets || '0') + ' 个应用 · 关闭后还原')
        : '开启后无需进入应用，持续清理指定名单');
      $('global-toggle').classList.toggle('on', enabled);
      $('global-toggle').setAttribute('aria-checked', enabled ? 'true' : 'false');
    } else {
      $('hero-global-box').classList.add('hidden');
      $('hero-trigger-box').classList.remove('hidden');
      setText('hero-title', daemon ? '守护进程运行中' : '守护进程未运行');
      setText('hero-chip', '指定名单');

      var trigPkg = st.session_trigger || '';
      var trig = findApp(trigPkg);
      if (trigPkg) {
        setText('hero-session', trig ? trig.label : trigPkg);
        setText('hero-sub', phase === 'trigger'
          ? ('已清理 ' + (st.moved || '0') + ' 个应用，完全退出后还原')
          : '会话准备中');
        setHeroApp({ pkg: trigPkg, label: trig ? trig.label : trigPkg });
      } else {
        setText('hero-session', '未触发');
        setText('hero-sub', daemon ? '等待进入触发应用' : '刷入模块后需要重启一次');
        setHeroApp(null);
      }
    }

    var tip = '';
    if (!daemon) {
      tip = '守护进程未运行：模块刷入后需要重启手机一次。仍不行请点「诊断信息」。';
    } else if (mode === 'trigger' && parseInt(st.triggers || '0', 10) === 0) {
      tip = '还没有触发应用。到「触发」选择应用后生效。';
    } else if (mode === 'global' && parseInt(st.targets || '0', 10) === 0) {
      tip = '清理名单为空。到「清理」勾选应用后再开启全局清理。';
    }
    var tipEl = $('setup-tip');
    setText('setup-tip', tip);
    tipEl.classList.toggle('hidden', !tip);
  }

  function renderAll() {
    applyStatus();
    renderList('trigger');
    renderList('target');
    renderScopeUI();
    updateLabelBanner();
  }

  function loadAll() {
    if (!BASE) return Promise.reject(new Error('模块脚本尚未生效'));
    return Promise.all([
      api('list'),
      api('status'),
      api('pathlist')
    ]).then(function (r) {
      apps = parseList(r[0]);
      appMap = {};
      apps.forEach(function (a) { appMap[a.pkg] = a; });
      st = parseStatus(r[1]);
      customPaths = parsePaths(r[2]);
      readIconStore(st.icon_stamp || '0');
      renderAll();
      renderPaths();
      applySysToggle();
      enrichLabels();
    });
  }

  function resetIconFailures() {
    bulkStamp = '';
    bulkTries = 0;
  }

  function switchTab(t) {
    tab = t;
    $$('.tabbar .tab').forEach(function (b) {
      b.classList.toggle('active', b.getAttribute('data-tab') === t);
    });
    ['status', 'trigger', 'scope'].forEach(function (name) {
      $('panel-' + name).classList.toggle('active', name === t);
    });
    if (t === 'trigger' || t === 'scope') applyStaticIcons(false);
  }

  function updateRowState(a, kind) {
    var checked = kind === 'trigger' ? a.trigger : a.target;
    var rows = $$('.app-row[data-kind="' + kind + '"]');
    for (var i = 0; i < rows.length; i++) {
      if (rows[i].getAttribute('data-pkg') !== a.pkg) continue;
      rows[i].classList.toggle('on', checked);
      rows[i].setAttribute('data-on', checked ? '1' : '0');
      var chk = rows[i].querySelector('.check');
      if (chk) chk.classList.toggle('on', checked);
    }
  }

  function syncTargetDisabled(a) {
    var row = document.querySelector('.app-row[data-kind="target"][data-pkg="' + a.pkg + '"]');
    if (!row) return;
    var dis = mode === 'trigger' && a.trigger;
    row.classList.toggle('disabled', dis);
    if (dis) row.setAttribute('data-disabled', '1');
    else row.removeAttribute('data-disabled');
  }

  function toggleTrigger(pkg) {
    var a = findApp(pkg);
    if (!a || busy[pkg]) return;
    var on = !a.trigger;
    busy[pkg] = 1;
    a.trigger = on;
    updateRowState(a, 'trigger');
    syncTargetDisabled(a);
    updateCounts();
    applyFilters('trigger');
    renderScopeUI();
    api('settrigger ' + pkg + ' ' + (on ? '1' : '0'), 60000).then(function () {
      if (mode === 'global') toast('已保存，切换回触发模式后生效');
    }).catch(function (e) {
      a.trigger = !on;
      updateRowState(a, 'trigger');
      syncTargetDisabled(a);
      updateCounts();
      applyFilters('trigger');
      toast(e && e.message ? e.message : '设置失败');
    }).then(function () { delete busy[pkg]; });
  }

  function toggleTarget(pkg) {
    var a = findApp(pkg);
    if (!a || busy[pkg]) return;
    if (mode === 'trigger' && a.trigger) {
      toast('触发应用自身不会被清理');
      return;
    }
    var on = !a.target;
    busy[pkg] = 1;
    a.target = on;
    updateRowState(a, 'target');
    renderScopeUI();
    applyFilters('target');
    api('settarget ' + pkg + ' ' + (on ? '1' : '0'), 60000).then(function () {
      if (mode === 'global' && enabled) toast(on ? '已加入并清理' : '已移出并还原');
    }).catch(function (e) {
      a.target = !on;
      updateRowState(a, 'target');
      renderScopeUI();
      applyFilters('target');
      toast(e && e.message ? e.message : '设置失败');
    }).then(function () { delete busy[pkg]; });
  }

  function showGlobalModal(action) {
    pendingGlobal = action;
    if (action === 'switch') {
      $('modal-global-title').textContent = '切换到全局模式？';
      $('modal-global-text').textContent = '全局模式会按指定名单持续清理，无需进入任何应用；关闭开关或点「立即还原」时才会恢复数据。';
    } else {
      $('modal-global-title').textContent = '开启全局清理？';
      $('modal-global-text').textContent = '会立即备份并删除名单内应用的数据，后台运行的应用也会受影响；关闭开关后自动还原。';
    }
    $('modal-global').classList.remove('hidden');
  }

  function hideGlobalModal() {
    $('modal-global').classList.add('hidden');
    pendingGlobal = null;
  }

  function setMode(m) {
    if (m === mode) return;
    if (m === 'global') {
      showGlobalModal('switch');
      return;
    }
    api('setmode trigger', 60000).then(function () {
      toast('已切换到触发模式');
      return loadAll();
    }).catch(function (e) {
      toast(e && e.message ? e.message : '切换失败');
    });
  }

  function toggleGlobal() {
    if (mode !== 'global') return;
    if (enabled) {
      api('setenabled 0', 180000).then(function () {
        toast('全局清理已关闭，数据已还原');
        return loadAll();
      }).catch(function (e) {
        toast(e && e.message ? e.message : '关闭失败');
      });
      return;
    }
    if (parseInt(st.targets || '0', 10) === 0) {
      toast('请先在「清理」勾选名单');
      switchTab('scope');
      return;
    }
    showGlobalModal('enable');
  }

  function confirmGlobal() {
    var action = pendingGlobal;
    hideGlobalModal();
    if (action === 'switch') {
      api('setmode global', 60000).then(function () {
        toast('已切换到全局模式');
        return loadAll();
      }).then(function () {
        if (parseInt(st.targets || '0', 10) === 0) {
          switchTab('scope');
          toast('请先勾选清理名单，再打开全局开关');
        }
      }).catch(function (e) {
        toast(e && e.message ? e.message : '切换失败');
      });
    } else if (action === 'enable') {
      toast('正在备份并清理…');
      api('setenabled 1', 300000).then(function () {
        toast('全局清理已开启');
        return loadAll();
      }).catch(function (e) {
        toast(e && e.message ? e.message : '开启失败');
      });
    }
  }

  function bulkTargets(which) {
    var all = which !== 'none';
    toast(all ? '正在加入当前列表的应用…' : '正在清空名单…');
    api('settargets ' + which, 300000).then(function () {
      toast(all ? (which === 'all' ? '已加入全部应用' : '已加入全部用户应用') : '名单已清空');
      return loadAll();
    }).catch(function (e) {
      toast(e && e.message ? e.message : '操作失败');
    });
  }

  function setRestore(m) {
    if (m === restoreMode) return;
    api('setrestore ' + m, 30000).then(function () {
      st.restore = m;
      applyStatus();
      toast(m === 'manual' ? '已切换为手动恢复' : '已切换为自动恢复');
    }).catch(function (e) {
      toast(e && e.message ? e.message : '设置失败');
    });
  }

  function setCleanInterval(v) {
    var n = parseInt(v, 10);
    if (n === intervalSec) return;
    api('setinterval ' + n, 30000).then(function () {
      st.interval = String(n);
      applyStatus();
      toast(n === 0 ? '已设为仅清理一次' : ('已设为每 ' + n + ' 秒检测'));
    }).catch(function (e) {
      toast(e && e.message ? e.message : '设置失败');
    });
  }

  function restoreAll() {
    toast('正在还原…');
    api('restoreall', 300000).then(function () {
      toast('已还原全部数据，触发应用退出前不会再次清理');
      return loadAll();
    }).catch(function (e) {
      toast(e && e.message ? e.message : '还原失败');
    });
  }

  function doRefresh(manual) {
    if (manual) toast('正在后台读取应用信息…');
    pmDone = false;
    resetIconFailures();
    api('refresh', 20000).catch(function () {
      if (manual) toast('刷新仍在后台进行');
    });
    setTimeout(function () { loadAll().catch(function () {}); }, 1200);
    setTimeout(function () { loadAll().catch(function () {}); }, 8000);
  }

  function showDiag() {
    $('diag').classList.remove('hidden');
    $('diag-out').textContent = '读取中…';
    var pmInfo = 'pm=' + (bridge() && (bridge().pm || bridge().getPackagesInfo) ? 1 : 0) +
      ' labeled=' + apps.filter(function (a) { return a.label !== a.pkg; }).length +
      ' icons_mem=' + Object.keys(iconCache).length + '\n';
    api('diag', 30000).then(function (out) {
      $('diag-out').textContent = 'bridge=' + bridgeName() + '\n' + pmInfo + out;
    }).catch(function (e) {
      $('diag-out').textContent = 'bridge=' + bridgeName() + '\n错误：' + (e && e.message ? e.message : e);
    });
  }

  function startPoll() {
    if (pollTimer) return;
    pollTimer = setInterval(function () {
      if (document.hidden || polling || !BASE) return;
      polling = true;
      api('status').then(function (out) {
        var prevMode = mode;
        var prevLabels = labelsStamp;
        var prevIcons = iconsReady;
        st = parseStatus(out);
        var newLabels = st.labels_stamp || prevLabels;
        var newIcons = st.icons_ready === '1';
        var changed = st.mode !== prevMode || newLabels !== prevLabels || (newIcons && !prevIcons);
        applyStatus();
        if (changed) {
          loadAll().catch(function () {});
        } else {
          renderScopeUI();
        }
      }).catch(function () {}).then(function () { polling = false; });
    }, 5000);
  }

  function closestRow(el) {
    while (el && el !== document) {
      if (el.classList && el.classList.contains('app-row')) return el;
      el = el.parentNode;
    }
    return null;
  }

  function boot() {
    // 事件
    $$('.tabbar .tab').forEach(function (b) {
      b.addEventListener('click', function () { switchTab(b.getAttribute('data-tab')); });
    });
    $$('#mode-seg button').forEach(function (b) {
      b.addEventListener('click', function () { setMode(b.getAttribute('data-mode')); });
    });
    $('global-toggle').addEventListener('click', toggleGlobal);
    $('btn-switch-trigger').addEventListener('click', function () { setMode('trigger'); });
    $('btn-select-all').addEventListener('click', function () { bulkTargets(showSys ? 'all' : 'alluser'); });
    $('btn-select-none').addEventListener('click', function () { bulkTargets('none'); });
    $('btn-restore').addEventListener('click', restoreAll);
    $('pending-restore').addEventListener('click', restoreAll);
    $$('#restore-seg button').forEach(function (b) {
      b.addEventListener('click', function () { setRestore(b.getAttribute('data-restore')); });
    });
    $$('#interval-seg button').forEach(function (b) {
      b.addEventListener('click', function () { setCleanInterval(b.getAttribute('data-interval')); });
    });
    $('btn-diag').addEventListener('click', showDiag);
    $('btn-diag-close').addEventListener('click', function () { $('diag').classList.add('hidden'); });
    $('btn-global-cancel').addEventListener('click', hideGlobalModal);
    $('btn-global-ok').addEventListener('click', confirmGlobal);
    $('btn-refresh').addEventListener('click', function () { doRefresh(true); });

    ['sys-toggle-trigger', 'sys-toggle-scope'].forEach(function (id) {
      var b = $(id);
      if (b) b.addEventListener('click', toggleSys);
    });

    $('btn-custom-paths').addEventListener('click', openPaths);
    $('path-close').addEventListener('click', function () { $('modal-paths').classList.add('hidden'); });
    $('path-add').addEventListener('click', addPath);
    $('path-input').addEventListener('keydown', function (e) {
      if (e.key === 'Enter') addPath();
    });
    $$('#path-mode-seg button').forEach(function (b) {
      b.addEventListener('click', function () {
        pathMode = b.getAttribute('data-pmode');
        $$('#path-mode-seg button').forEach(function (x) {
          x.classList.toggle('active', x === b);
        });
        $('path-warn').textContent = pathMode === 'delete'
          ? '永久删除模式：不在备份区保留副本，删除后无法恢复。'
          : '只支持绝对路径；不要填 /、/data/adb、/system 等关键目录。';
      });
    });
    $('path-list').addEventListener('click', function (e) {
      var modeBtn = e.target.closest ? e.target.closest('.path-mode') : null;
      if (modeBtn) {
        var cur = modeBtn.getAttribute('data-mode');
        setPathMode(modeBtn.getAttribute('data-path'), cur === 'backup' ? 'delete' : 'backup');
        return;
      }
      var delBtn = e.target.closest ? e.target.closest('.path-del') : null;
      if (delBtn) delPath(delBtn.getAttribute('data-path'));
    });

    ['trigger', 'target'].forEach(function (kind) {
      var catsEl = $(kind === 'trigger' ? 'cats-trigger' : 'cats-target');
      if (catsEl) {
        catsEl.addEventListener('click', function (e) {
          var btn = e.target;
          while (btn && btn !== catsEl && !btn.getAttribute('data-cat')) btn = btn.parentNode;
          if (!btn || btn === catsEl) return;
          cats[kind] = btn.getAttribute('data-cat');
          $$('#' + catsEl.id + ' button').forEach(function (b) {
            b.classList.toggle('active', b.getAttribute('data-cat') === cats[kind]);
          });
          if (cats[kind] === 'sys' && !showSys) {
            showSys = true;
            try { localStorage.setItem('adg_show_sys', '1'); } catch (e) {}
            applySysToggle();
          }
          applyFilters(kind);
        });
      }
      var search = $(kind === 'trigger' ? 'search-trigger' : 'search-target');
      search.addEventListener('input', debounce(function () { applyFilters(kind); }, 120));
    });

    ['btn-label-retry', 'btn-label-retry-scope'].forEach(function (id) {
      var b = $(id);
      if (b) b.addEventListener('click', function () { doRefresh(true); });
    });

    document.addEventListener('click', function (e) {
      var row = closestRow(e.target);
      if (!row) return;
      var pkg = row.getAttribute('data-pkg');
      var kind = row.getAttribute('data-kind');
      if (row.getAttribute('data-disabled') === '1') {
        toast('触发应用自身不会被清理');
        return;
      }
      if (kind === 'trigger') toggleTrigger(pkg);
      else toggleTarget(pkg);
    });

    document.addEventListener('visibilitychange', function () {
      if (!document.hidden) loadAll().catch(function () {});
    });

    $('modal-global').addEventListener('click', function (e) {
      if (e.target === this) hideGlobalModal();
    });
    $('diag').addEventListener('click', function (e) {
      if (e.target === this) this.classList.add('hidden');
    });
    $('modal-paths').addEventListener('click', function (e) {
      if (e.target === this) this.classList.add('hidden');
    });

    resolveBase().then(function (b) {
      BASE = b;
      if (!b) {
        $('hero-title').textContent = '模块脚本未生效';
        $('hero-sub').textContent = '请确认模块已刷入并重启手机';
        $('list-trigger').innerHTML = '<div class="empty">未找到模块脚本目录</div>';
        $('list-target').innerHTML = '<div class="empty">未找到模块脚本目录</div>';
        return;
      }
      loadAll().catch(function (e) {
        toast(e && e.message ? e.message : '加载失败');
      });
      startPoll();
    });
  }

  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', boot);
  } else {
    boot();
  }
})();
