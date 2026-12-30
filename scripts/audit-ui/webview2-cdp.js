#!/usr/bin/env node
/* 映刻 · Windows 真机 WebView2 CDP 回归（与 Electron mock 回归互补）
 *
 * 用法（Windows，Node 22+）：
 *   1. 启动前开启 WebView2 远程调试端口（PowerShell）：
 *        $env:WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS='--remote-debugging-port=9333'
 *        .\target\debug\yingke.exe   # 或打包后的 映刻.exe
 *   2. 另开终端运行：
 *        node scripts/audit-ui/webview2-cdp.js --port 9222
 *   可选：--screenshot path.png 保存当前窗口截图；--report path.json 指定报告路径。
 * 退出码：0 全部通过且无控制台错误；1 有失败/连接失败。
 */
'use strict';
const fs = require('fs');
const path = require('path');

const argv = process.argv.slice(2);
function arg(name, def) {
  const i = argv.indexOf('--' + name);
  return i >= 0 && argv[i + 1] ? argv[i + 1] : def;
}
const PORT = Number(arg('port', process.env.YK_CDP_PORT || '9333')) || 9333;
const HOST = arg('host', '127.0.0.1');
const REPORT = path.resolve(arg('report', path.join(__dirname, 'report-webview2.json')));
const SCREENSHOT = arg('screenshot', '');
const BASE = 'http://' + HOST + ':' + PORT;

if (typeof WebSocket === 'undefined' || typeof fetch === 'undefined') {
  console.error('需要 Node 22+（内置 fetch / WebSocket）。当前：' + process.version);
  process.exit(2);
}

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

async function fetchJson(url) {
  const res = await fetch(url);
  if (!res.ok) throw new Error('HTTP ' + res.status + ' ' + url);
  return res.json();
}

async function findPageTarget() {
  const list = await fetchJson(BASE + '/json/list');
  const pages = (Array.isArray(list) ? list : []).filter((t) => t && t.type === 'page' && t.webSocketDebuggerUrl);
  if (!pages.length) throw new Error('未发现 WebView2 页面目标，请确认已带 --remote-debugging-port 启动映刻');
  const mine = pages.find((t) => /^(https?:\/\/)?tauri\.localhost/i.test(t.url || '') || t.title === '映刻');
  if (!mine) {
    const other = pages.map((t) => (t.title || '') + ' @ ' + (t.url || '')).join('；');
    throw new Error('该调试端口上的页面不是映刻（可能是其他 WebView2 应用占用了端口）：' + other + '。请换一个端口（如 9333）重启映刻后再运行。');
  }
  return mine;
}

function connectCdp(wsUrl) {
  return new Promise((resolve, reject) => {
    const ws = new WebSocket(wsUrl);
    let seq = 0;
    const pending = new Map();
    const listeners = [];
    const timer = setTimeout(() => { try { ws.close(); } catch (e) { /* ignore */ } reject(new Error('CDP WebSocket 连接超时')); }, 8000);
    ws.addEventListener('open', () => {
      clearTimeout(timer);
      resolve({
        send(method, params) {
          return new Promise((res, rej) => {
            const id = ++seq;
            pending.set(id, { res, rej });
            ws.send(JSON.stringify({ id, method, params: params || {} }));
            setTimeout(() => {
              if (pending.has(id)) { pending.delete(id); rej(new Error('CDP 超时：' + method)); }
            }, 20000);
          });
        },
        onEvent(fn) { listeners.push(fn); },
        close() { try { ws.close(); } catch (e) { /* ignore */ } }
      });
    });
    ws.addEventListener('error', () => { clearTimeout(timer); reject(new Error('CDP WebSocket 连接失败：' + wsUrl)); });
    ws.addEventListener('message', (ev) => {
      let msg;
      try { msg = JSON.parse(typeof ev.data === 'string' ? ev.data : String(ev.data)); } catch (e) { return; }
      if (msg.id && pending.has(msg.id)) {
        const p = pending.get(msg.id);
        pending.delete(msg.id);
        if (msg.error) p.rej(new Error(msg.error.message || JSON.stringify(msg.error)));
        else p.res(msg.result || {});
      } else if (msg.method) {
        for (const fn of listeners) { try { fn(msg); } catch (e) { /* ignore */ } }
      }
    });
    ws.addEventListener('close', () => {
      for (const [, p] of pending) p.rej(new Error('CDP 连接已关闭'));
      pending.clear();
    });
  });
}

async function main() {
  const report = { generatedAt: new Date().toISOString(), endpoint: BASE, target: null, passed: 0, failed: 0, results: [], consoleErrors: [] };
  const target = await findPageTarget();
  report.target = { id: target.id, title: target.title, url: target.url };
  const cdp = await connectCdp(target.webSocketDebuggerUrl);

  const consoleErrors = report.consoleErrors;
  cdp.onEvent((msg) => {
    if (msg.method === 'Runtime.exceptionThrown') {
      const d = msg.params && msg.params.exceptionDetails;
      const text = (d && (d.exception && d.exception.description || d.text)) || '未知异常';
      consoleErrors.push('EXCEPTION: ' + text);
    } else if (msg.method === 'Runtime.consoleAPICalled' && msg.params && msg.params.type === 'error') {
      const text = (msg.params.args || []).map((a) => a.value !== undefined ? String(a.value) : (a.description || a.type)).join(' ');
      consoleErrors.push('console.error: ' + text);
    } else if (msg.method === 'Log.entryAdded' && msg.params && msg.params.entry && msg.params.entry.level === 'error') {
      consoleErrors.push('log: ' + String(msg.params.entry.text || ''));
    }
  });
  await cdp.send('Runtime.enable');
  await cdp.send('Page.enable');
  try { await cdp.send('Log.enable'); } catch (e) { /* ignore */ }

  async function evaluate(expression) {
    const r = await cdp.send('Runtime.evaluate', { expression, awaitPromise: true, returnByValue: true });
    if (r.exceptionDetails) {
      const d = r.exceptionDetails;
      throw new Error((d.exception && d.exception.description) || d.text || '页面脚本异常');
    }
    return r.result ? r.result.value : undefined;
  }
  async function waitFor(expression, timeoutMs) {
    const end = Date.now() + timeoutMs;
    while (Date.now() < end) {
      try { if (await evaluate(expression)) return true; } catch (e) { /* not ready */ }
      await sleep(120);
    }
    return false;
  }
  async function test(name, fn) {
    try {
      await fn();
      report.results.push({ name, ok: true });
      console.log('  PASS  ' + name);
    } catch (e) {
      report.results.push({ name, ok: false, detail: (e && e.message) || String(e) });
      console.log('  FAIL  ' + name + ' -> ' + ((e && e.message) || e));
    }
  }
  function assert(cond, msg) { if (!cond) throw new Error(msg || '断言失败'); }

  try {
    await test('WebView2 页面已启动并注入 Tauri 兼容桥', async () => {
      const ok = await waitFor("!!(window.YK && window.YK.parsePage && window.YK.navigate && document.querySelector('#pageRoot') && window.api && typeof window.api.invoke === 'function')", 20000);
      assert(ok, '页面启动超时：未找到 YK/pageRoot/api');
      const mode = await evaluate('!!window.__YK_TAURI_MODE__');
      assert(mode === true, '未运行在 Tauri 模式（__YK_TAURI_MODE__ !== true）');
      // 无论应用此前停留在哪个页面，先回到解析下载页再校验输入框（保证脚本可重复运行）
      const landed = await evaluate("(async () => { if (window.YK.navigate) { await window.YK.navigate('parse'); await new Promise((r) => setTimeout(r, 150)); } return !!document.querySelector('#parseInput'); })()");
      assert(landed, '解析下载页未渲染出 #parseInput');
    });

    await test('真实 IPC：app:info / settings:get / tasks:list / history:list', async () => {
      const out = await evaluate(`(async () => {
        const info = await window.api.invoke('app:info');
        const settings = await window.api.invoke('settings:get');
        const tasks = await window.api.invoke('tasks:list');
        const history = await window.api.invoke('history:list');
        return { info, settings, tasks, hist: history };
      })()`);
      assert(out && out.info && typeof out.info.version === 'string' && out.info.version.length > 0, 'app:info 缺少 version');
      assert(out.settings && typeof out.settings === 'object', 'settings:get 返回值无效');
      assert(Array.isArray(out.tasks && out.tasks.tasks || out.tasks) || Array.isArray(out.tasks), 'tasks:list 应为数组');
      assert(Array.isArray(out.hist) || Array.isArray(out.hist && out.hist.items) || typeof out.hist === 'object', 'history:list 返回值无效');
    });

    await test('IPC 参数校验：不存在路径与非法 URL 被一致拒绝', async () => {
      const out = await evaluate(`(async () => {
        const open = await window.api.invoke('exports:open', 'Z:\\\\__yingke_not_exists__\\\\x.mp4');
        let probe = '';
        try {
          await window.api.invoke('parse:probeUrl', { url: 'file:///etc/passwd' });
          probe = 'NO_ERROR';
        } catch (err) {
          probe = String((err && err.message) || err);
        }
        return { open, probe };
      })()`);
      assert(out.open && out.open.ok === false, 'exports:open 应返回 ok:false');
      assert(/不存在/.test(out.open.error || ''), 'exports:open 错误提示应为「文件不存在」，实际：' + out.open.error);
      assert(out.probe !== 'NO_ERROR' && /http|链接/.test(out.probe), 'file:// URL 应被拒绝，实际：' + out.probe);
    });

    await test('主导航四页渲染正常', async () => {
      const out = await evaluate(`(async () => {
        const pages = {};
        for (const p of ['parse', 'tasks', 'tools', 'mine']) {
          await window.YK.navigate(p);
          await new Promise((r) => setTimeout(r, 120));
          pages[p] = !!document.querySelector('#pageRoot') && document.querySelector('#pageRoot').innerHTML.length > 50;
        }
        return pages;
      })()`);
      for (const p of ['parse', 'tasks', 'tools', 'mine']) assert(out[p], '页面 ' + p + ' 内容为空');
    });

    await test('全部工具二级页可在真实 WebView2 打开（含拆分后的批量/音频/字幕）', async () => {
      const out = await evaluate(`(async () => {
        const keys = ['compress', 'concat', 'watermark', 'crop', 'cover', 'batch', 'audio', 'subtitle', 'editor'];
        const res = {};
        for (const k of keys) {
          try {
            window.YK.openTool(k);
            await new Promise((r) => setTimeout(r, 120));
            const root = document.querySelector('#pageRoot');
            res[k] = { ok: !!root && root.innerHTML.length > 80, len: root ? root.innerHTML.length : 0 };
            await window.YK.closeTool();
            await new Promise((r) => setTimeout(r, 60));
          } catch (e) {
            res[k] = { ok: false, error: String((e && e.message) || e) };
          }
        }
        return res;
      })()`);
      for (const k of Object.keys(out)) assert(out[k] && out[k].ok, '工具页 ' + k + ' 打开失败：' + JSON.stringify(out[k]));
    });

    await test('公共前端层（YK.fmt* / YK.adv）在真机可用', async () => {
      const out = await evaluate(`(() => ({
        speed: window.YK.fmtSpeed(1048576),
        mb: window.YK.fmtMB(1048576),
        shortDur: window.YK.fmtShortDur(12.34),
        clock: window.YK.fmtClockMs(61234, true),
        adv: !!(window.YK.adv && window.YK.adv.head && window.YK.adv.shiftCueList)
      }))()`);
      assert(out.speed === '1.0 MB/s', 'fmtSpeed 异常：' + out.speed);
      assert(out.mb === '1.0 MB', 'fmtMB 异常：' + out.mb);
      assert(out.shortDur === '12.3s', 'fmtShortDur 异常：' + out.shortDur);
      assert(out.clock === '01:01.2', 'fmtClockMs 异常：' + out.clock);
      assert(out.adv === true, 'YK.adv 公共层缺失');
    });

    if (SCREENSHOT) {
      await test('保存 WebView2 截图', async () => {
        const shot = await cdp.send('Page.captureScreenshot', { format: 'png' });
        fs.writeFileSync(path.resolve(SCREENSHOT), Buffer.from(shot.data, 'base64'));
      });
    }
  } finally {
    cdp.close();
  }

  report.passed = report.results.filter((r) => r.ok).length;
  report.failed = report.results.filter((r) => !r.ok).length;
  if (consoleErrors.length) {
    console.log('  控制台错误 (' + consoleErrors.length + '):');
    for (const e of consoleErrors) console.log('    ' + e);
  }
  console.log('\n结果: 通过 ' + report.passed + ' / 失败 ' + report.failed + ' / 控制台错误 ' + consoleErrors.length);
  try { fs.writeFileSync(REPORT, JSON.stringify(report, null, 2)); } catch (e) { console.error('写入报告失败：' + e); }
  console.log('报告: ' + REPORT);
  process.exit(report.failed === 0 && consoleErrors.length === 0 ? 0 : 1);
}

main().catch((err) => {
  const msg = (err && err.stack) || String(err);
  console.error('WebView2 CDP 回归失败：' + msg);
  try {
    fs.writeFileSync(REPORT, JSON.stringify({ generatedAt: new Date().toISOString(), endpoint: BASE, error: msg }, null, 2));
  } catch (e) { /* ignore */ }
  process.exit(1);
});