(function () {
  'use strict';

  var BASES = ['/data/adb/modules/app_data_guard', '/data/adb/modules_update/app_data_guard'];
  var BASE = null;
  var apps = [];
  var excludes = [];
  var st = {};
  var mode = 'global';
  var tab = 'status';
  var busy = {};
  var iconCache = {};
  var iconLoading = {};
  var iconTries = {};
  var iconTimers = {};
  var pollTimer = null;
  var cbCounter = 0;

  function $(id) { return document.getElementById(id); }

  function $$(sel, root) {
    return Array.prototype.slice.call((root || document).querySelectorAll(sel));
  }

  function esc(s) {
    return String(s).replace(/[&<>"']/g, function (c) {
      return { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c];
    });
  }

  function hueOf(str) {
    var h = 0;
    for (var i = 0; i < str.length; i++) h = (h * 31 + str.charCodeAt(i)) % 360;
    return h;
  }

  function initial(label) {
    var s = String(label || '?').replace(/^\s+/, '');
    return (s.charAt(0) || '?').toUpperCase();
  }

  function findApp(pkg) {
    for (var i = 0; i < apps.length; i++) {
      if (apps[i].pkg === pkg) return apps[i];
    }
    return null;
  }

  function bridge() {
    return window.ksu || window.finasu || window.apatch || window.mgr || window.kernelsu || null;
  }

  function bridgeName() {
    if (window.ksu) return 'ksu';
    if (window.finasu) return 'finasu';
    if (window.apatch) return 'apatch';
    if (window.mgr) return 'mgr';
    if (window.kernelsu) return 'kernelsu';
    return 'none';
  }

  function outText(r) {
    if (r === null || r === undefined) return '';
    if (typeof r === 'string') return r;
    if (typeof r.stdout === 'string') return r.stdout;
    return String(r);
  }

  // KernelSU / FinaSU / APatch 的原生 exec 是回调式：
  // exec(command, optionsJson, callbackName)，回调参数为 (errno, stdout, stderr)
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

      function done(r) {
        if (finished) return;
        finished = true;
        clearTimeout(timer);
        try { delete window[name]; } catch (e) {}
        resolve(outText(r));
      }

      function fail(e) {
        if (finished) return;
        finished = true;
        clearTimeout(timer);
        try { delete window[name]; } catch (e2) {}
        reject(e);
      }

      window[name] = function (errno, stdout, stderr) {
        if (errno === 0 || errno === undefined || errno === null) {
          done(stdout);
        } else if (stdout) {
          done(stdout);
        } else {
          fail(new Error('命令失败 (errno=' + errno + ')' + (stderr ? '：' + stderr : '')));
        }
      };

      var ret;
      try {
        ret = b.exec(cmd, JSON.stringify({ cwd: '/' }), name);
      } catch (err) {
        try {
          var p = b.exec(cmd, { cwd: '/' });
          if (p && typeof p.then === 'function') {
            p.then(done, fail);
          } else {
            done(p);
          }
        } catch (err2) {
          fail(err2);
        }
        return;
      }

      if (ret && typeof ret.then === 'function') {
        ret.then(done, fail);
      } else if (ret !== undefined && ret !== null) {
        done(ret);
      }
    });
  }

  function api(args, timeoutMs) {
    if (!BASE) return Promise.reject(new Error('模块脚本尚未生效'));
    return sh('MODDIR=' + BASE + ' sh ' + BASE + '/scripts/api.sh ' + args, timeoutMs);
  }

  function resolveBase() {
    var i = 0;
    function next() {
      if (i >= BASES.length) return Promise.resolve(null);
      var b = BASES[i++];
      return sh('test -f ' + b + '/scripts/api.sh && echo OK')
        .then(function (out) { return out.trim() === 'OK' ? b : next(); })
        .catch(function () { return next(); });
    }
    return next();
  }

  function toast(msg, isErr) {
    var t = $('toast');
    t.textContent = msg;
    t.className = 'toast show' + (isErr ? ' err' : '');
    clearTimeout(t._timer);
    t._timer = setTimeout(function () { t.className = 'toast'; }, 2400);
  }

  function parseKV(text) {
    var o = {};
    String(text || '').split('\n').forEach(function (line) {
      var i = line.indexOf('=');
      if (i > 0) o[line.slice(0, i)] = line.slice(i + 1);
    });
    return o;
  }

  function parseList(text) {
    return String(text || '').split('\n').filter(function (l) { return l.trim(); }).map(function (line) {
      var p = line.split('\t');
      return {
        pkg: p[0] || '',
        label: p[1] || p[0] || '',
        trigger: p[2] === '1',
        target: p[3] === '1',
        active: p[4] === '1'
      };
    }).filter(function (a) { return a.pkg; });
  }

  function matchQuery(a, q) {
    return !q || a.label.toLowerCase().indexOf(q) >= 0 || a.pkg.toLowerCase().indexOf(q) >= 0;
  }

  /* ---------------- 状态 ---------------- */

  function renderStatus() {
    var running = st.daemon === '1';
    $('dot').className = 'dot ' + (running ? 'ok' : 'bad');
    $('hero-title').textContent = running ? '守护进程运行中' : '守护进程未运行';
    $('hero-mode').textContent = st.mode === 'list' ? '指定范围' : '全局范围';

    var trig = st.session_trigger || '';
    var phase = st.phase || 'idle';
    var app = findApp(trig);

    if (!running) {
      $('hero-session').textContent = '未生效';
      $('hero-sub').textContent = '请重启手机后重试';
    } else if (phase === 'session' && trig) {
      $('hero-session').textContent = app ? app.label : trig;
      $('hero-sub').textContent = '正在清理其他应用 · 已处理 ' + (st.moved || 0) + ' 个' +
        (Number(st.failed) > 0 ? ' · ' + st.failed + ' 个失败' : '');
    } else if (phase === 'notrigger') {
      $('hero-session').textContent = '未触发';
      $('hero-sub').textContent = '先到「触发」选择应用';
    } else {
      $('hero-session').textContent = '待触发';
      $('hero-sub').textContent = '进入触发应用后自动清理';
    }

    $('m-moved').textContent = st.moved || '0';
    $('m-failed').textContent = st.failed || '0';
    $('m-triggers').textContent = st.triggers || '0';
    $('m-fg').textContent = st.foreground || '-';

    var heroApp = $('hero-app');
    if (trig) {
      heroApp.classList.remove('hidden');
      $('hero-name').textContent = app ? app.label : trig;
      $('hero-pkg').textContent = trig;
      $('hero-letter').textContent = initial(app ? app.label : trig);
      $('hero-icon').style.setProperty('--h', hueOf(trig));
      $('hero-img').setAttribute('data-pkg', trig);
      if (iconCache[trig]) {
        applyIcon(trig);
      } else {
        loadIcons([trig]);
      }
    } else {
      heroApp.classList.add('hidden');
      $('hero-img').removeAttribute('src');
      $('hero-icon').classList.remove('has-icon');
    }

    $('setup-tip').classList.toggle('hidden', Number(st.triggers || 0) > 0);
    $('daemon-tip').classList.toggle('hidden', running);
  }

  /* ---------------- 列表 ---------------- */

  function rowHtml(a, kind) {
    var checked = kind === 'trigger' ? a.trigger : a.target;
    var disabled = kind === 'target' && a.trigger;
    var suffix = disabled ? ' · 触发应用' : (a.active ? ' · 会话中' : '');
    return '<div class="app-row' + (checked ? ' on' : '') + (disabled ? ' disabled' : '') +
      '" data-pkg="' + esc(a.pkg) + '" data-kind="' + kind + '">' +
      '<div class="app-icon" style="--h:' + hueOf(a.pkg) + '">' +
        '<span class="letter">' + esc(initial(a.label)) + '</span>' +
        '<img data-icon data-pkg="' + esc(a.pkg) + '" alt="">' +
      '</div>' +
      '<div class="app-meta">' +
        '<div class="app-name">' + esc(a.label) + '</div>' +
        '<div class="app-pkg">' + esc(a.pkg + suffix) + '</div>' +
      '</div>' +
      '<span class="check' + (checked ? ' on' : '') + '"></span>' +
    '</div>';
  }

  function renderTriggerList() {
    var q = ($('search-trigger').value || '').trim().toLowerCase();
    var shown = apps.filter(function (a) { return matchQuery(a, q); });
    shown.sort(function (a, b) {
      if (a.trigger !== b.trigger) return a.trigger ? -1 : 1;
      return a.label.localeCompare(b.label, 'zh-Hans-CN');
    });
    var list = $('list-trigger');
    list.innerHTML = shown.length
      ? shown.map(function (a) { return rowHtml(a, 'trigger'); }).join('')
      : '<div class="empty">' + (q ? '没有匹配的应用' : '没有找到用户应用') + '</div>';
    $('trigger-count').textContent = '已选 ' + apps.filter(function (a) { return a.trigger; }).length + ' 个';
    applyCachedIcons();
    loadVisibleIcons(list);
  }

  function renderTargetList() {
    if (mode !== 'list') return;
    var q = ($('search-target').value || '').trim().toLowerCase();
    var shown = apps.filter(function (a) { return matchQuery(a, q); });
    shown.sort(function (a, b) { return a.label.localeCompare(b.label, 'zh-Hans-CN'); });
    var list = $('list-target');
    list.innerHTML = shown.length
      ? shown.map(function (a) { return rowHtml(a, 'target'); }).join('')
      : '<div class="empty">' + (q ? '没有匹配的应用' : '没有找到用户应用') + '</div>';
    $('scope-count').textContent = '已选 ' + apps.filter(function (a) { return a.target; }).length + ' 个';
    applyCachedIcons();
    loadVisibleIcons(list);
  }

  function renderScope() {
    $$('#mode-seg button').forEach(function (b) {
      b.classList.toggle('active', b.getAttribute('data-mode') === mode);
    });
    var globalBox = $('global-box');
    var listBox = $('list-box');
    if (mode === 'global') {
      globalBox.classList.remove('hidden');
      listBox.classList.add('hidden');
      $('scope-count').textContent = '全局 · 排除 ' + excludes.length + ' 个';
      renderExcludes();
    } else {
      globalBox.classList.add('hidden');
      listBox.classList.remove('hidden');
      renderTargetList();
    }
  }

  function renderExcludes() {
    $('exclude-count').textContent = excludes.length + ' 个';
    var box = $('exclude-chips');
    var html = '';
    var shown = 0;
    for (var i = 0; i < excludes.length && shown < 10; i++, shown++) {
      var pkg = excludes[i];
      var a = findApp(pkg);
      var text = a ? a.label : pkg;
      html += '<span title="' + esc(pkg) + '">' + esc(text) + '</span>';
    }
    if (excludes.length > shown) {
      html += '<span>+' + (excludes.length - shown) + '</span>';
    }
    box.innerHTML = html || '<span>暂无</span>';
  }

  function renderAll() {
    renderStatus();
    renderTriggerList();
    renderScope();
    applyCachedIcons();
  }

  function showListError(msg) {
    var html = '<div class="empty">' + esc(msg) +
      '<br><span class="hint">点「诊断信息」查看原因</span></div>';
    $('list-trigger').innerHTML = html;
    $('list-target').innerHTML = html;
  }

  /* ---------------- 图标 ---------------- */

  function applyIcon(pkg) {
    var src = iconCache[pkg];
    if (!src) return;
    var imgs = document.querySelectorAll('img[data-icon]');
    for (var i = 0; i < imgs.length; i++) {
      var img = imgs[i];
      if (img.getAttribute('data-pkg') !== pkg) continue;
      img.src = src;
      if (img.parentNode && img.parentNode.classList) img.parentNode.classList.add('has-icon');
    }
  }

  function applyCachedIcons() {
    var imgs = document.querySelectorAll('img[data-icon]');
    for (var i = 0; i < imgs.length; i++) {
      var p = imgs[i].getAttribute('data-pkg');
      if (p && iconCache[p]) applyIcon(p);
    }
  }

  function loadIcons(pkgs) {
    var need = [];
    (pkgs || []).forEach(function (p) {
      if (!p || iconCache[p] || iconLoading[p]) return;
      if ((iconTries[p] || 0) >= 3) return;
      if (need.indexOf(p) < 0) need.push(p);
    });
    need = need.slice(0, 6);
    if (!need.length) return;
    need.forEach(function (p) { iconLoading[p] = 1; });

    api('icon ' + need.join(' ')).then(function (out) {
      var got = {};
      String(out || '').split('\n').forEach(function (line) {
        if (!line) return;
        var i = line.indexOf('\t');
        if (i <= 0) return;
        var p = line.slice(0, i);
        var b = line.slice(i + 1).replace(/\s+/g, '');
        if (!b) return;
        iconCache[p] = 'data:image/png;base64,' + b;
        got[p] = 1;
        applyIcon(p);
      });
      need.forEach(function (p) {
        if (got[p]) return;
        iconTries[p] = (iconTries[p] || 0) + 1;
        if (iconTries[p] >= 3) return;
        clearTimeout(iconTimers[p]);
        iconTimers[p] = setTimeout(function () {
          delete iconTimers[p];
          retryVisibleIcons();
        }, 8000);
      });
    }).catch(function () {}).then(function () {
      need.forEach(function (p) { delete iconLoading[p]; });
    });
  }

  function loadVisibleIcons(el) {
    if (!el || !el.clientHeight) return;
    var rows = el.querySelectorAll('.app-row');
    var top = el.scrollTop;
    var bottom = top + el.clientHeight;
    var need = [];
    for (var i = 0; i < rows.length; i++) {
      var row = rows[i];
      var t = row.offsetTop;
      var h = row.offsetHeight;
      if (t + h < top - 30 || t > bottom + 30) continue;
      var pkg = row.getAttribute('data-pkg');
      if (pkg && !iconCache[pkg]) need.push(pkg);
    }
    loadIcons(need);
  }

  function retryVisibleIcons() {
    if (tab === 'trigger') loadVisibleIcons($('list-trigger'));
    if (tab === 'scope' && mode === 'list') loadVisibleIcons($('list-target'));
    var trig = st.session_trigger;
    if (trig && !iconCache[trig]) loadIcons([trig]);
  }

  function resetIconFailures() {
    iconTries = {};
    iconTimers = {};
  }

  /* ---------------- 数据 ---------------- */

  function loadAll() {
    if (!BASE) return Promise.reject(new Error('模块脚本尚未生效'));
    return Promise.all([
      api('list'),
      api('status'),
      api('excludes').catch(function () { return ''; })
    ]).then(function (res) {
      var listOut = String(res[0] || '');
      if (!listOut) {
        apps = [];
        showListError('未获取到应用列表');
      } else if (listOut.indexOf('ERR:') === 0) {
        apps = [];
        showListError(listOut.replace(/^ERR:/, ''));
      } else {
        apps = parseList(listOut);
      }
      st = parseKV(res[1]);
      mode = st.mode === 'list' ? 'list' : 'global';
      excludes = String(res[2] || '').split('\n').filter(function (x) { return x.trim(); });
      renderAll();
    }).catch(function (e) {
      showListError(e && e.message ? e.message : String(e));
      throw e;
    });
  }

  function loadStatusOnly() {
    if (!BASE || document.hidden) return;
    api('status').then(function (out) {
      st = parseKV(out);
      mode = st.mode === 'list' ? 'list' : 'global';
      renderStatus();
    }).catch(function () {});
  }

  function startPoll() {
    if (pollTimer) return;
    pollTimer = setInterval(loadStatusOnly, 5000);
  }

  function stopPoll() {
    clearInterval(pollTimer);
    pollTimer = null;
  }

  function setTab(name) {
    tab = name;
    $$('.tabbar .tab').forEach(function (b) {
      b.classList.toggle('active', b.getAttribute('data-tab') === name);
    });
    $$('.tab-panel').forEach(function (p) {
      p.classList.toggle('active', p.id === 'panel-' + name);
    });
    if (name === 'trigger') loadVisibleIcons($('list-trigger'));
    if (name === 'scope' && mode === 'list') loadVisibleIcons($('list-target'));
    if (name === 'status') renderStatus();
  }

  /* ---------------- 操作 ---------------- */

  function toggleTrigger(pkg) {
    var a = findApp(pkg);
    if (!a || busy[pkg]) return;
    var on = !a.trigger;
    busy[pkg] = true;
    a.trigger = on;
    renderTriggerList();
    renderScope();

    api('settrigger ' + pkg + ' ' + (on ? 1 : 0)).then(function (out) {
      var t = String(out || '').trim();
      if (/^ERR/.test(t)) throw new Error(t);
      toast(on ? '已设为触发应用：' + a.label : '已取消触发：' + a.label);
      return loadAll();
    }).catch(function (e) {
      a.trigger = !on;
      renderTriggerList();
      renderScope();
      toast('操作失败：' + (e && e.message ? e.message : e), true);
    }).then(function () {
      delete busy[pkg];
    });
  }

  function toggleTarget(pkg) {
    var a = findApp(pkg);
    if (!a || a.trigger || busy[pkg]) return;
    var on = !a.target;
    busy[pkg] = true;
    a.target = on;
    renderTargetList();

    api('settarget ' + pkg + ' ' + (on ? 1 : 0)).then(function (out) {
      var t = String(out || '').trim();
      if (/^ERR/.test(t)) throw new Error(t);
    }).catch(function (e) {
      a.target = !on;
      renderTargetList();
      toast('操作失败：' + (e && e.message ? e.message : e), true);
    }).then(function () {
      delete busy[pkg];
    });
  }

  function applyMode(next) {
    var prev = mode;
    mode = next;
    renderScope();
    api('setmode ' + next).then(function (out) {
      var t = String(out || '').trim();
      if (/^ERR/.test(t)) throw new Error(t);
      toast(next === 'global' ? '已切换为全局清理' : '已切换为指定应用');
      return loadAll();
    }).catch(function (e) {
      mode = prev;
      renderScope();
      toast('切换失败：' + (e && e.message ? e.message : e), true);
    });
  }

  function restoreAll() {
    api('restoreall').then(function () {
      toast('已还原全部数据');
      return loadAll();
    }).catch(function (e) {
      toast('还原失败：' + (e && e.message ? e.message : e), true);
    });
  }

  function doRefresh(manual) {
    if (manual) toast('正在刷新应用信息…');
    var p = api('refresh', 60000);
    // 刷新与图标生成可能较慢，不等命令结束就开始重载
    setTimeout(function () {
      loadAll().catch(function () {});
    }, 3500);
    setTimeout(function () {
      resetIconFailures();
      retryVisibleIcons();
    }, 12000);
    p.catch(function (e) {
      if (manual) toast('刷新仍在后台进行：' + (e && e.message ? e.message : e));
    });
  }

  function showDiag() {
    $('diag').classList.remove('hidden');
    var head = 'bridge=' + bridgeName() + '\npage=' + location.href + '\n';
    $('diag-out').textContent = head + '正在收集诊断信息…';
    if (!BASE) {
      $('diag-out').textContent = head + '未找到模块脚本目录。\n请确认模块已刷入，并重启手机后重试。';
      return;
    }
    api('diag').then(function (t) {
      $('diag-out').textContent = head + (t || '(无输出)');
    }).catch(function (e) {
      $('diag-out').textContent = head + '诊断命令执行失败：' + (e && e.message ? e.message : e);
    });
  }

  /* ---------------- 启动 ---------------- */

  function boot() {
    resolveBase().then(function (b) {
      BASE = b;
      if (!b) {
        showListError('未找到模块脚本');
        $('hero-title').textContent = '未生效';
        $('dot').className = 'dot bad';
        $('hero-session').textContent = '未生效';
        $('hero-sub').textContent = '请确认模块已刷入，并重启手机';
        $('daemon-tip').classList.remove('hidden');
        return;
      }
      loadAll().then(function () {
        doRefresh(false);
      }).catch(function () {});
      startPoll();
    });
  }

  $('btn-refresh').addEventListener('click', function () { doRefresh(true); });
  $('btn-restore').addEventListener('click', restoreAll);
  $('btn-diag').addEventListener('click', showDiag);
  $('btn-diag-close').addEventListener('click', function () { $('diag').classList.add('hidden'); });

  $('search-trigger').addEventListener('input', renderTriggerList);
  $('search-target').addEventListener('input', renderTargetList);

  $$('.tabbar .tab').forEach(function (b) {
    b.addEventListener('click', function () { setTab(b.getAttribute('data-tab')); });
  });

  $$('#mode-seg button').forEach(function (b) {
    b.addEventListener('click', function () {
      var m = b.getAttribute('data-mode');
      if (m === mode) return;
      if (m === 'global') {
        $('modal-global').classList.remove('hidden');
      } else {
        applyMode('list');
      }
    });
  });

  $('btn-global-cancel').addEventListener('click', function () {
    $('modal-global').classList.add('hidden');
    renderScope();
  });
  $('btn-global-ok').addEventListener('click', function () {
    $('modal-global').classList.add('hidden');
    applyMode('global');
  });

  $('btn-select-all').addEventListener('click', function () {
    api('settargets all').then(function () {
      toast('已全选要清理的应用');
      return loadAll();
    }).catch(function (e) { toast('操作失败：' + (e && e.message ? e.message : e), true); });
  });
  $('btn-select-none').addEventListener('click', function () {
    api('settargets none').then(function () {
      toast('已清空清理名单');
      return loadAll();
    }).catch(function (e) { toast('操作失败：' + (e && e.message ? e.message : e), true); });
  });

  document.addEventListener('click', function (e) {
    var el = e.target;
    while (el && el !== document) {
      if (el.classList && el.classList.contains('app-row')) {
        var pkg = el.getAttribute('data-pkg');
        var kind = el.getAttribute('data-kind');
        if (el.classList.contains('disabled')) {
          toast('触发应用不会被清理');
          return;
        }
        if (kind === 'trigger') toggleTrigger(pkg);
        else toggleTarget(pkg);
        return;
      }
      el = el.parentNode;
    }
  });

  function throttle(fn, ms) {
    var last = 0;
    return function () {
      var now = Date.now();
      if (now - last < ms) return;
      last = now;
      fn();
    };
  }

  $('list-trigger').addEventListener('scroll', throttle(function () {
    loadVisibleIcons($('list-trigger'));
  }, 150));
  $('list-target').addEventListener('scroll', throttle(function () {
    loadVisibleIcons($('list-target'));
  }, 150));

  document.addEventListener('visibilitychange', function () {
    if (document.hidden) {
      stopPoll();
    } else {
      loadAll().catch(function () {});
      startPoll();
      retryVisibleIcons();
    }
  });

  boot();
})();
