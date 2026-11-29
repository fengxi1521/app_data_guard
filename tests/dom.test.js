// 前端状态机测试：Node DOM shim + 回调式 ksu.exec
'use strict';

const fs = require('fs');
const vm = require('vm');

const els = {};
const commands = [];

function mkEl(id) {
  if (els[id]) return els[id];
  const classes = new Set();
  const attrs = {};
  const el = {
    id,
    innerHTML: '',
    textContent: '',
    value: '',
    className: '',
    clientHeight: 0,
    scrollTop: 0,
    style: { setProperty() {} },
    classList: {
      add(c) { classes.add(c); },
      remove(c) { classes.delete(c); },
      contains(c) { return classes.has(c); },
      toggle(c, force) {
        if (force === undefined) {
          if (classes.has(c)) classes.delete(c); else classes.add(c);
        } else if (force) classes.add(c); else classes.delete(c);
      }
    },
    addEventListener() {},
    getAttribute(k) { return attrs[k] === undefined ? null : attrs[k]; },
    setAttribute(k, v) { attrs[k] = String(v); },
    removeAttribute(k) { delete attrs[k]; },
    querySelectorAll() { return []; }
  };
  els[id] = el;
  return el;
}

const document = {
  hidden: false,
  getElementById: mkEl,
  addEventListener() {},
  querySelectorAll() { return []; }
};

const window = {
  ksu: {
    exec(cmd, options, cb) {
      commands.push(cmd);
      let out = '';
      if (cmd.indexOf('test -f') === 0) {
        out = 'OK\n';
      } else if (/ list$/.test(cmd)) {
        out = [
          'com.tencent.mm\t微信\t1\t0\t1',
          'com.taobao.taobao\t淘宝\t1\t0\t0',
          'com.other.app\t其他应用\t0\t0\t0',
          ''
        ].join('\n');
      } else if (/ status$/.test(cmd)) {
        out = [
          'daemon=1', 'pid=100', 'foreground=com.tencent.mm',
          'session_trigger=com.tencent.mm', 'moved=3', 'failed=0',
          'phase=session', 'mode=global', 'triggers=2', 'targets=3', ''
        ].join('\n');
      } else if (/ excludes$/.test(cmd)) {
        out = 'com.test.home\ncom.test.ime\n';
      } else if (/ refresh$/.test(cmd)) {
        out = 'OK\n';
      } else if (/ icon /.test(cmd)) {
        out = '';
      }
      setTimeout(() => {
        const fn = typeof cb === 'string' ? window[cb] : cb;
        if (typeof fn === 'function') fn(0, out, '');
      }, 1);
    }
  }
};

Object.assign(global, {
  window,
  document,
  location: { href: 'https://mui.test/' },
  console
});
window.window = window;
window.document = document;

const code = fs.readFileSync(__dirname + '/../webroot/app.js', 'utf8');
vm.runInThisContext(code, { filename: 'app.js' });

setTimeout(() => {
  const checks = [
    ['守护进程状态', '守护进程运行中', mkEl('hero-title').textContent],
    ['会话应用', '微信', mkEl('hero-session').textContent],
    ['已清理数量', '3', mkEl('m-moved').textContent],
    ['触发应用数量', '2', mkEl('m-triggers').textContent],
    ['触发列表计数', '已选 2 个', mkEl('trigger-count').textContent],
    ['范围计数', '全局 · 排除 2 个', mkEl('scope-count').textContent],
    ['触发列表包含微信', true, mkEl('list-trigger').innerHTML.indexOf('微信') >= 0],
    ['触发列表包含淘宝', true, mkEl('list-trigger').innerHTML.indexOf('淘宝') >= 0],
    ['触发列表包含其他应用', true, mkEl('list-trigger').innerHTML.indexOf('其他应用') >= 0],
    ['已请求图标', true, commands.some(c => / icon com\.tencent\.mm/.test(c))],
    ['状态页无需重启提示', true, mkEl('daemon-tip').classList.contains('hidden')]
  ];

  let fail = 0;
  checks.forEach(([name, expect, actual]) => {
    if (expect !== actual) {
      fail++;
      console.log(`FAIL: ${name} expected=[${expect}] actual=[${actual}]`);
    }
  });
  console.log(`PASS=${checks.length - fail} FAIL=${fail}`);
  if (fail === 0) console.log('DOM_TEST_PASSED');
  process.exit(fail === 0 ? 0 : 1);
}, 500);
