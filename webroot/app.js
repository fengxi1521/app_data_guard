(function () {
  'use strict';

  var API = '/data/adb/modules/app_data_guard/scripts/api.sh';
  var apps = [];
  var busy = {};
  var pollTimer = null;

  function $(id) { return document.getElementById(id); }

  function bridge() {
    return window.ksu || window.apatch || window.mgr || null;
  }

  function outText(r) {
    if (r === null || r === undefined) return '';
    if (typeof r === 'string') return r;
    if (typeof r.stdout === 'string') return r.stdout;
    return String(r);
  }

  function sh(cmd) {
    var b = bridge();
    if (!b || typeof b.exec !== 'function') {
      return Promise.reject(new Error('请在 KernelSU / APatch 的模块页面中打开本界面'));
    }
    return Promise.resolve()
      .then(function () { return b.exec(cmd, { cwd: '/' }); })
      .then(outText)
      .catch(function () {
        return Promise.resolve(b.exec(cmd)).then(outText);
      });
  }

  function toast(msg, isErr) {
    var t = $('toast');
    t.textContent = msg;
    t.className = 'toast show' + (isErr ? ' err' : '');
    clearTimeout(t._timer);
    t._timer = setTimeout(function () { t.className = 'toast'; }, 2200);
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

  function render() {
    var q = $('search').value.trim().toLowerCase();
    var shown = apps.filter(function (a) {
      return !q || a.label.toLowerCase().indexOf(q) >= 0 || a.pkg.toLowerCase().indexOf(q) >= 0;
    });
    shown.sort(function (a, b) {
      if (a.watched !== b.watched) return a.watched ? -1 : 1;
      return a.label.localeCompare(b.label, 'zh-Hans-CN');
    });

    var list = $('list');
    if (!shown.length) {
      list.innerHTML = '<div class="empty">' + (q ? '没有匹配的应用' : '没有找到用户应用') + '</div>';
      return;
    }

    var html = shown.map(function (a) {
      var hue = hueOf(a.pkg);
      var ch = (a.label || a.pkg).trim().charAt(0).toUpperCase() || '?';
      return '<div class="row' + (a.watched ? ' on' : '') + '">' +
        '<div class="avatar" style="background:hsl(' + hue + ',45%,32%)">' + esc(ch) + '</div>' +
        '<div class="meta">' +
          '<div class="name">' + esc(a.label) + '</div>' +
          '<div class="pkg">' + esc(a.pkg) + (a.active ? ' · 隔离中' : '') + '</div>' +
        '</div>' +
        '<button class="switch' + (a.watched ? ' checked' : '') + '" data-pkg="' + esc(a.pkg) +
          '" role="switch" aria-checked="' + (a.watched ? 'true' : 'false') + '"></button>' +
      '</div>';
    }).join('');

    list.innerHTML = html;
    Array.prototype.forEach.call(list.querySelectorAll('.switch'), function (btn) {
      btn.addEventListener('click', function () { toggle(btn.getAttribute('data-pkg')); });
    });
  }

  function toggle(pkg) {
    if (busy[pkg]) return;
    var app = null;
    for (var i = 0; i < apps.length; i++) {
      if (apps[i].pkg === pkg) { app = apps[i]; break; }
    }
    if (!app) return;

    var next = app.watched ? 0 : 1;
    busy[pkg] = true;
    app.watched = !!next;
    render();

    sh('sh ' + API + ' set ' + pkg + ' ' + next).then(function (out) {
      if (/^ERR/.test(out)) throw new Error(out);
      toast(next ? '已开启隔离：' + app.label : '已关闭隔离：' + app.label);
      return loadList(false);
    }).then(function () {
      loadStatus();
    }).catch(function (e) {
      app.watched = !next;
      render();
      toast('操作失败：' + (e && e.message ? e.message : e), true);
    }).then(function () {
      busy[pkg] = false;
    });
  }

  function loadList(showToast) {
    return sh('sh ' + API + ' list').then(function (out) {
      apps = String(out).split('\n').filter(function (l) { return l.trim(); }).map(function (line) {
        var p = line.split('\t');
        return {
          pkg: p[0] || '',
          label: p[1] || p[0] || '',
          watched: p[2] === '1',
          active: p[3] === '1'
        };
      }).filter(function (a) { return a.pkg; });
      render();
      if (showToast) toast('已刷新，共 ' + apps.length + ' 个用户应用');
    }).catch(function (e) {
      $('list').innerHTML = '<div class="empty">' + esc(e && e.message ? e.message : e) + '</div>';
      if (showToast) toast(e && e.message ? e.message : String(e), true);
    });
  }

  function loadStatus() {
    return sh('sh ' + API + ' status').then(function (out) {
      var st = {};
      String(out).split('\n').forEach(function (line) {
        var i = line.indexOf('=');
        if (i > 0) st[line.slice(0, i)] = line.slice(i + 1);
      });
      var d = $('st-daemon');
      d.textContent = st.daemon === '1' ? '运行中' : '未运行';
      d.className = 'v ' + (st.daemon === '1' ? 'ok' : 'bad');
      $('st-fg').textContent = st.foreground || '-';
      $('st-active').textContent = st.active || '-';
      $('st-count').textContent = st.watched || '0';
    }).catch(function () {});
  }

  function startPoll() {
    if (pollTimer) return;
    pollTimer = setInterval(loadStatus, 5000);
  }

  function stopPoll() {
    clearInterval(pollTimer);
    pollTimer = null;
  }

  function refreshAll() {
    sh('sh ' + API + ' refresh').catch(function () {}).then(function () {
      return loadList(true);
    }).then(loadStatus);
  }

  $('btn-refresh').addEventListener('click', refreshAll);
  $('search').addEventListener('input', render);
  $('btn-restore').addEventListener('click', function () {
    sh('sh ' + API + ' restoreall').then(function () {
      toast('已还原所有正在隔离的应用');
      return loadList(false);
    }).then(loadStatus).catch(function (e) {
      toast('还原失败：' + (e && e.message ? e.message : e), true);
    });
  });

  document.addEventListener('visibilitychange', function () {
    if (document.hidden) {
      stopPoll();
    } else {
      loadStatus();
      startPoll();
    }
  });

  loadList(false);
  loadStatus();
  startPoll();
})();
