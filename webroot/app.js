(function () {
  'use strict';

  var BASES = [
    '/data/adb/modules/app_data_guard',
    '/data/adb/modules_update/app_data_guard'
  ];

  var BASE = null;
  var apps = [];
  var excludes = [];
  var st = {};
  var mode = 'trigger';
  var scope = 'all';
  var enabled = false;
  var globalActive = false;
  var restoreMode = 'auto';
  var intervalSec = 3;
  var pendingCount = 0;
  var tab = 'status';

  var busy = {};
  var iconCache = {};
  var iconLoading = {};
  var iconTries = {};
  var iconFailed = {};

  var cbCounter = 0;
  var pollTimer = null;
  var polling = false;
  var pendingGlobal = null;
  var pollFail = 0;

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

  function findApp(pkg) {
    for (var i = 0; i < apps.length; i++) if (apps[i].pkg === pkg) return apps[i];
    return null;
  }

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

  function lines(out) {
    return String(out || '').split('\n').map(function (s) { return s.trim(); }).filter(Boolean);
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
        active: p[4] === '1'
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

  // 用管理器的 pm API 补全应用名与图标（dex 不可用时也能显示）；只执行一次
  var pmDone = false;
  function enrichLabels(force) {
    if (!window.ksu || (pmDone && !force)) return;
    var fn = null;
    var thisArg = null;
    try {
      if (ksu.pm && typeof ksu.pm.getPackagesInfo === 'function') {
        fn = ksu.pm.getPackagesInfo;
        thisArg = ksu.pm;
      } else if (typeof ksu.getPackagesInfo === 'function') {
        fn = ksu.getPackagesInfo;
        thisArg = ksu;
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
    applyCachedIcons();
    loadVisibleIcons(tab === 'trigger' ? $('list-trigger') : (tab === 'scope' ? $('list-target') : null));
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

  function rowHtml(a, kind) {
    var checked = kind === 'trigger' ? a.trigger : a.target;
    var disabled = kind === 'target' && mode === 'trigger' && a.trigger;
    var badge = '';
    if (disabled) badge = ' · 触发应用';
    else if (a.active) badge = ' · 已清理';

    return '<div class="app-row' + (checked ? ' on' : '') + (disabled ? ' disabled' : '') +
      '" data-pkg="' + esc(a.pkg) + '" data-kind="' + kind + '">' +
      '<div class="app-icon" style="--h:' + hueOf(a.pkg) + '">' +
      '<span class="letter">' + esc(initial(a.label)) + '</span>' +
      '<img data-icon data-pkg="' + esc(a.pkg) + '" alt="">' +
      '</div>' +
      '<div class="app-meta"><div class="app-name">' + esc(a.label) + '</div>' +
      '<div class="app-pkg">' + esc(a.pkg) + badge + '</div></div>' +
      '<span class="check' + (checked ? ' on' : '') + '"></span>' +
      '</div>';
  }

  function emptyHtml(text) {
    return '<div class="empty">' + esc(text) + '</div>';
  }

  function updateRowState(a, kind) {
    var checked = kind === 'trigger' ? a.trigger : a.target;
    var rows = $$('.app-row[data-kind="' + kind + '"]');
    for (var i = 0; i < rows.length; i++) {
      if (rows[i].getAttribute('data-pkg') !== a.pkg) continue;
      rows[i].classList.toggle('on', checked);
      var chk = rows[i].querySelector('.check');
      if (chk) chk.classList.toggle('on', checked);
    }
  }

  function renderTriggerList() {
    var q = ($('search-trigger').value || '').trim().toLowerCase();
    var list = apps.filter(function (a) { return matches(a, q); });
    list.sort(function (a, b) { return String(a.label).localeCompare(String(b.label), 'zh'); });
    var el = $('list-trigger');
    el.innerHTML = list.length ? list.map(function (a) { return rowHtml(a, 'trigger'); }).join('') : emptyHtml(apps.length ? '没有匹配的应用' : '未读取到用户应用');
    $('trigger-count').textContent = '已选 ' + apps.filter(function (a) { return a.trigger; }).length + ' 个';
    $('trigger-global-banner').classList.toggle('hidden', mode !== 'global');
    loadVisibleIcons(el);
  }

  function renderTargetList() {
    var q = ($('search-target').value || '').trim().toLowerCase();
    var list = apps.filter(function (a) { return matches(a, q); });
    var el = $('list-target');
    el.innerHTML = list.length ? list.map(function (a) { return rowHtml(a, 'target'); }).join('') : emptyHtml(apps.length ? '没有匹配的应用' : '未读取到用户应用');
    loadVisibleIcons(el);
  }

  function renderExcludes() {
    $('exclude-count').textContent = excludes.length + ' 个';
    var chips = excludes.slice(0, 12).map(function (pkg) {
      var a = findApp(pkg);
      return '<span class="chip-item">' + esc(a ? a.label : pkg) + '</span>';
    });
    if (excludes.length > 12) chips.push('<span class="chip-item">+' + (excludes.length - 12) + '</span>');
    $('exclude-chips').innerHTML = chips.join('');
  }

  function renderScopeUI() {
    var isG = mode === 'global';
    $('scope-seg').classList.toggle('hidden', isG);
    $('scope-global-hint').classList.toggle('hidden', !isG);
    $('scope-all-box').classList.toggle('hidden', isG || scope !== 'all');
    $('scope-list-box').classList.toggle('hidden', !isG && scope !== 'list');

    $$('#scope-seg button').forEach(function (b) {
      b.classList.toggle('active', b.getAttribute('data-scope') === scope);
    });

    var targetCount = apps.filter(function (a) { return a.target; }).length;
    $('scope-count').textContent = isG ? ('指定 ' + targetCount + ' 个') :
      (scope === 'all' ? '全部其他应用' : ('已选 ' + targetCount + ' 个'));
    $('list-hint').textContent = isG ? '勾选后开启全局清理' : '勾选要清理的应用';
    renderExcludes();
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
    if (iconCache[a.pkg]) applyIcon(a.pkg);
    else loadIcons([a.pkg]);
  }

  function applyStatus() {
    var daemon = st.daemon === '1';
    var phase = st.phase || 'idle';

    mode = st.mode === 'global' ? 'global' : 'trigger';
    scope = st.scope === 'list' ? 'list' : 'all';
    enabled = st.enabled === '1';
    globalActive = st.global_active === '1';
    restoreMode = st.restore === 'manual' ? 'manual' : 'auto';
    intervalSec = parseInt(st.interval || '3', 10);
    if ([0, 3, 5, 10, 30, 60].indexOf(intervalSec) < 0) intervalSec = 3;
    pendingCount = parseInt(st.pending || '0', 10) || 0;

    $('restore-desc').textContent = restoreMode === 'manual'
      ? '会话结束后保留备份，需手动点「立即还原」'
      : '会话结束后自动还原数据';
    $$('#restore-seg button').forEach(function (b) {
      b.classList.toggle('active', b.getAttribute('data-restore') === restoreMode);
    });
    $$('#interval-seg button').forEach(function (b) {
      b.classList.toggle('active', parseInt(b.getAttribute('data-interval'), 10) === intervalSec);
    });
    $('pending-count').textContent = String(pendingCount);
    $('pending-card').classList.toggle('hidden', pendingCount <= 0);

    $('dot').className = 'dot ' + (daemon ? 'ok' : 'bad');
    $('mode-desc').textContent = mode === 'global' ? '无需进入应用，持续清理指定名单' : '触发应用运行时清理其他应用';

    $$('#mode-seg button').forEach(function (b) {
      b.classList.toggle('active', b.getAttribute('data-mode') === mode);
    });

    $('m-moved').textContent = st.moved || '0';
    $('m-failed').textContent = st.failed || '0';
    $('m-triggers').textContent = st.triggers || '0';
    $('m-targets').textContent = st.targets || '0';

    if (mode === 'global') {
      $('hero-trigger-box').classList.add('hidden');
      $('hero-global-box').classList.remove('hidden');
      setHeroApp(null);
      $('hero-title').textContent = daemon ? (enabled ? (globalActive ? '全局清理中' : '正在启动…') : '全局模式') : '守护进程未运行';
      $('hero-chip').textContent = '全局';
      $('global-title').textContent = enabled ? (globalActive ? '已开启' : '正在启动…') : '已关闭';
      $('global-sub').textContent = enabled
        ? ('持续清理 ' + (st.targets || '0') + ' 个应用 · 关闭后还原')
        : '开启后无需进入应用，持续清理指定名单';
      $('global-toggle').classList.toggle('on', enabled);
      $('global-toggle').setAttribute('aria-checked', enabled ? 'true' : 'false');
    } else {
      $('hero-global-box').classList.add('hidden');
      $('hero-trigger-box').classList.remove('hidden');
      $('hero-title').textContent = daemon ? '守护进程运行中' : '守护进程未运行';
      $('hero-chip').textContent = scope === 'list' ? '指定名单' : '全部其他';

      var trigPkg = st.session_trigger || '';
      var trig = findApp(trigPkg);
      if (trigPkg) {
        $('hero-session').textContent = trig ? trig.label : trigPkg;
        $('hero-sub').textContent = phase === 'trigger'
          ? ('已清理 ' + (st.moved || '0') + ' 个应用，完全退出后还原')
          : '会话准备中';
        setHeroApp({ pkg: trigPkg, label: trig ? trig.label : trigPkg });
      } else {
        $('hero-session').textContent = '未触发';
        $('hero-sub').textContent = daemon ? '等待进入触发应用' : '刷入模块后需要重启一次';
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
    tipEl.textContent = tip;
    tipEl.classList.toggle('hidden', !tip);
  }

  function renderAll() {
    applyStatus();
    renderTriggerList();
    renderTargetList();
    renderScopeUI();
    applyCachedIcons();
    loadVisibleIcons(tab === 'trigger' ? $('list-trigger') : (tab === 'scope' ? $('list-target') : null));
  }

  function loadAll() {
    if (!BASE) return Promise.reject(new Error('模块脚本尚未生效'));
    return Promise.all([
      api('list'),
      api('status'),
      api('excludes').catch(function () { return ''; })
    ]).then(function (r) {
      apps = parseList(r[0]);
      st = parseStatus(r[1]);
      excludes = lines(r[2]);
      enrichLabels();
      renderAll();
      pollFail = 0;
    });
  }

  function applyCachedIcons() {
    $$('img[data-icon]').forEach(function (img) {
      var pkg = img.getAttribute('data-pkg');
      if (pkg && iconCache[pkg]) applyIcon(pkg);
    });
  }

  function applyIcon(pkg) {
    var url = iconCache[pkg];
    if (!url) return;
    $$('img[data-icon]').forEach(function (img) {
      if (img.getAttribute('data-pkg') !== pkg) return;
      var parent = img.parentNode;
      img.onload = function () { parent.classList.add('has-icon'); };
      img.onerror = function () {
        parent.classList.remove('has-icon');
        delete iconCache[pkg];
        iconFailed[pkg] = 1;
      };
      if (img.getAttribute('src') !== url) img.src = url;
      if (img.complete && img.naturalWidth > 0) parent.classList.add('has-icon');
    });
  }

  function visiblePkgs(listEl) {
    if (!listEl || !listEl.clientHeight) return [];
    var rows = listEl.querySelectorAll('.app-row');
    var top = listEl.scrollTop;
    var bottom = top + listEl.clientHeight;
    var out = [];
    for (var i = 0; i < rows.length; i++) {
      var r = rows[i];
      var t = r.offsetTop;
      if (t + r.offsetHeight >= top - 30 && t <= bottom + 30) {
        out.push(r.getAttribute('data-pkg'));
      }
    }
    return out;
  }

  function loadVisibleIcons(listEl) {
    loadIcons(visiblePkgs(listEl));
  }

  function loadIcons(pkgs) {
    var need = [];
    var seen = {};
    (pkgs || []).forEach(function (p) {
      if (!p || seen[p]) return;
      seen[p] = 1;
      if (iconCache[p] || iconLoading[p]) return;
      if (iconFailed[p] && (iconTries[p] || 0) >= 5) return;
      need.push(p);
    });
    need = need.slice(0, 6);
    if (!need.length) return;
    need.forEach(function (p) { iconLoading[p] = 1; });

    api('icon ' + need.join(' ')).then(function (out) {
      var got = {};
      String(out || '').split('\n').forEach(function (line) {
        var i = line.indexOf('\t');
        if (i <= 0) return;
        var pkg = line.slice(0, i);
        var b64 = line.slice(i + 1).replace(/\s+/g, '');
        if (!b64) return;
        iconCache[pkg] = 'data:image/png;base64,' + b64;
        got[pkg] = 1;
        applyIcon(pkg);
      });
      need.forEach(function (p) {
        if (got[p]) return;
        iconTries[p] = (iconTries[p] || 0) + 1;
        if (iconTries[p] >= 3) iconFailed[p] = 1;
      });
    }).catch(function () {
      need.forEach(function (p) {
        iconTries[p] = (iconTries[p] || 0) + 1;
      });
    }).then(function () {
      need.forEach(function (p) { delete iconLoading[p]; });
    });
  }

  function retryVisibleIcons() {
    if (tab === 'trigger') loadVisibleIcons($('list-trigger'));
    else if (tab === 'scope') loadVisibleIcons($('list-target'));
  }

  function resetIconFailures() {
    iconFailed = {};
    iconTries = {};
  }

  function switchTab(t) {
    tab = t;
    $$('.tabbar .tab').forEach(function (b) {
      b.classList.toggle('active', b.getAttribute('data-tab') === t);
    });
    ['status', 'trigger', 'scope'].forEach(function (name) {
      $('panel-' + name).classList.toggle('active', name === t);
    });
    if (t === 'trigger') loadVisibleIcons($('list-trigger'));
    if (t === 'scope') loadVisibleIcons($('list-target'));
  }

  function toggleTrigger(pkg) {
    var a = findApp(pkg);
    if (!a || busy[pkg]) return;
    var on = !a.trigger;
    busy[pkg] = 1;
    a.trigger = on;
    updateRowState(a, 'trigger');
    $('trigger-count').textContent = '已选 ' + apps.filter(function (x) { return x.trigger; }).length + ' 个';
    renderScopeUI();
    api('settrigger ' + pkg + ' ' + (on ? '1' : '0'), 60000).then(function () {
      if (mode === 'global') toast('已保存，切换回触发模式后生效');
    }).catch(function (e) {
      a.trigger = !on;
      updateRowState(a, 'trigger');
      $('trigger-count').textContent = '已选 ' + apps.filter(function (x) { return x.trigger; }).length + ' 个';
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
    api('settarget ' + pkg + ' ' + (on ? '1' : '0'), 60000).then(function () {
      if (mode === 'global' && enabled) toast(on ? '已加入并清理' : '已移出并还原');
    }).catch(function (e) {
      a.target = !on;
      updateRowState(a, 'target');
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

  function setScope(s) {
    if (s === scope) return;
    api('setscope ' + s, 60000).then(function () {
      toast(s === 'all' ? '已切换为全部其他应用' : '已切换为指定名单');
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
    toast(which === 'all' ? '正在加入全部应用…' : '正在清空名单…');
    api('settargets ' + which, 300000).then(function () {
      toast(which === 'all' ? '已加入全部用户应用' : '名单已清空');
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
    api('refresh', 20000).catch(function () {
      if (manual) toast('刷新仍在后台进行');
    });
    [4000, 15000, 35000].forEach(function (ms) {
      setTimeout(function () {
        if (manual && ms === 15000) toast('正在刷新应用信息…');
        resetIconFailures();
        loadAll().catch(function () {});
      }, ms);
    });
  }

  function showDiag() {
    $('diag').classList.remove('hidden');
    $('diag-out').textContent = '读取中…';
    var pmInfo = 'pm=' + (window.ksu && (window.ksu.pm || window.ksu.getPackagesInfo) ? 1 : 0) +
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
        st = parseStatus(out);
        applyStatus();
        renderScopeUI();
        if (st.mode !== prevMode) loadAll().catch(function () {});
      }).catch(function () {
        pollFail++;
      }).then(function () { polling = false; });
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
    $$('#scope-seg button').forEach(function (b) {
      b.addEventListener('click', function () { setScope(b.getAttribute('data-scope')); });
    });
    $('global-toggle').addEventListener('click', toggleGlobal);
    $('btn-switch-trigger').addEventListener('click', function () { setMode('trigger'); });
    $('btn-select-all').addEventListener('click', function () { bulkTargets('all'); });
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

    $('search-trigger').addEventListener('input', debounce(renderTriggerList, 160));
    $('search-target').addEventListener('input', debounce(renderTargetList, 160));

    document.addEventListener('click', function (e) {
      var row = closestRow(e.target);
      if (!row) return;
      var pkg = row.getAttribute('data-pkg');
      var kind = row.getAttribute('data-kind');
      if (row.classList.contains('disabled')) {
        toast('触发应用自身不会被清理');
        return;
      }
      if (kind === 'trigger') toggleTrigger(pkg);
      else toggleTarget(pkg);
    });

    ['list-trigger', 'list-target'].forEach(function (id) {
      var el = $(id);
      var timer = null;
      el.addEventListener('scroll', function () {
        clearTimeout(timer);
        timer = setTimeout(function () { loadVisibleIcons(el); }, 150);
      });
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

    resolveBase().then(function (b) {
      BASE = b;
      if (!b) {
        $('hero-title').textContent = '模块脚本未生效';
        $('hero-sub').textContent = '请确认模块已刷入并重启手机';
        $('list-trigger').innerHTML = emptyHtml('未找到模块脚本目录');
        $('list-target').innerHTML = emptyHtml('未找到模块脚本目录');
        return;
      }
      loadAll().then(function () {
        doRefresh(false);
      }).catch(function (e) {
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
