(function () {
  'use strict';

  var BASES = ['/data/adb/modules/app_data_guard', '/data/adb/modules_update/app_data_guard'];
  var BASE = null;
  var apps = [];
  var busy = {};
  var pollTimer = null;
  var labelRefreshed = false;

  function $(id) { return document.getElementById(id); }

  var cbCounter = 0;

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
  function sh(cmd) {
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
      }, 20000);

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
        // 兼容 Promise 风格的管理器实现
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
      // 返回 undefined 时等待原生回调
    });
  }

  function api(args) {
    if (!BASE) return Promise.reject(new Error('模块脚本尚未生效'));
    return sh('MODDIR=' + BASE + ' sh ' + BASE + '/scripts/api.sh ' + args);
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

  function showListMessage(msg, hint) {
    $('list').innerHTML = '<div class="empty">' + esc(msg) +
      (hint ? '<br><span class="hint">' + esc(hint) + '</span>' : '') + '</div>';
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

    api('set ' + pkg + ' ' + next).then(function (out) {
      if (/^ERR/.test(String(out).trim())) throw new Error(String(out).trim());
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
    return api('list').then(function (out) {
      var text = String(out).replace(/\s+$/, '');
      if (!text) {
        showListMessage('未获取到应用列表', '请先重启手机一次；若已重启仍如此，点底部“诊断信息”查看原因');
        return;
      }
      if (text.indexOf('ERR:') === 0) {
        showListMessage(text.replace(/^ERR:/, ''), '点底部“诊断信息”可查看详细原因');
        return;
      }
      apps = text.split('\n').filter(function (l) { return l.trim(); }).map(function (line) {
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
      showListMessage(e && e.message ? e.message : String(e), '点底部“诊断信息”可查看详细原因');
      if (showToast) toast(e && e.message ? e.message : String(e), true);
    });
  }

  function loadStatus() {
    return api('status').then(function (out) {
      var st = {};
      String(out).split('\n').forEach(function (line) {
        var i = line.indexOf('=');
        if (i > 0) st[line.slice(0, i)] = line.slice(i + 1);
      });
      var d = $('st-daemon');
      var running = st.daemon === '1';
      d.textContent = running ? '运行中' : '未运行';
      d.className = 'v ' + (running ? 'ok' : 'bad');
      $('st-fg').textContent = st.foreground || '-';
      $('st-active').textContent = st.active || '-';
      $('st-count').textContent = st.watched || '0';
      var banner = $('banner');
      if (banner) banner.className = running ? 'banner hidden' : 'banner';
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
    api('refresh').catch(function () {}).then(function () {
      return loadList(true);
    }).then(loadStatus);
  }

  function showDiag() {
    var out = $('diag-out');
    var head = 'bridge=' + bridgeName() + '\npage=' + location.href + '\n';
    out.textContent = head + '正在收集诊断信息…';
    $('diag').className = 'modal';
    if (!BASE) {
      out.textContent = head + '未找到模块脚本目录。\n请确认模块已刷入，并重启手机后重试。';
      return;
    }
    api('diag').then(function (t) {
      out.textContent = head + (t || '(无输出)');
    }).catch(function (e) {
      out.textContent = head + '诊断命令执行失败：' + (e && e.message ? e.message : e);
    });
  }

  function boot() {
    resolveBase().then(function (b) {
      BASE = b;
      if (!b) {
        showListMessage('未找到模块脚本', '请确认模块已刷入，并重启手机后重试');
        $('st-daemon').textContent = '未生效';
        $('st-daemon').className = 'v bad';
        return;
      }
      loadList(false);
      loadStatus();
      startPoll();

      // 后台生成应用名缓存后再刷新一次，避免阻塞列表加载
      setTimeout(function () {
        if (labelRefreshed) return;
        labelRefreshed = true;
        api('refresh').then(function () {
          loadList(false);
          loadStatus();
        }).catch(function () {});
      }, 800);
    });
  }

  $('btn-refresh').addEventListener('click', refreshAll);
  $('search').addEventListener('input', render);
  $('btn-restore').addEventListener('click', function () {
    api('restoreall').then(function () {
      toast('已还原所有正在隔离的应用');
      return loadList(false);
    }).then(loadStatus).catch(function (e) {
      toast('还原失败：' + (e && e.message ? e.message : e), true);
    });
  });
  $('btn-diag').addEventListener('click', showDiag);
  $('btn-diag-close').addEventListener('click', function () { $('diag').className = 'modal hidden'; });

  document.addEventListener('visibilitychange', function () {
    if (document.hidden) {
      stopPoll();
    } else {
      loadStatus();
      startPoll();
    }
  });

  boot();
})();
