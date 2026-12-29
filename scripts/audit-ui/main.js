#!/usr/bin/env node
/* 映刻桌面端 UI 交互回归入口（Electron）
 * 运行：npm run test:ui  或  ./node_modules/.bin/electron scripts/audit-ui/main.js
 * 加载真实 renderer/index.html + mock preload，执行 browser-tests.js，写入 report.json。
 */
'use strict';
const { app, BrowserWindow } = require('electron');
const path = require('path');
const fs = require('fs');

const ROOT = path.resolve(__dirname, '..', '..');
const REPORT = path.join(__dirname, 'report.json');
const consoleErrors = [];

app.commandLine.appendSwitch('disable-gpu');
app.commandLine.appendSwitch('no-sandbox');

function attachConsoleCapture(win) {
  win.webContents.on('console-message', (...args) => {
    let level;
    let message;
    if (args[0] && typeof args[0] === 'object' && typeof args[1] === 'string') {
      // Electron 新签名：event { level, message, lineNumber, sourceId }
      level = args[0].level;
      message = args[0].message;
    } else if (typeof args[1] === 'number') {
      // Electron 33：event, level(number), message, line, sourceId
      level = args[1];
      message = args[2];
    } else {
      return;
    }
    const isError = level === 3 || level === 'error';
    if (isError) consoleErrors.push(String(message || ''));
  });
}

async function waitForApp(win, timeoutMs) {
  const end = Date.now() + timeoutMs;
  while (Date.now() < end) {
    try {
      const ok = await win.webContents.executeJavaScript(
        "!!(window.YK && window.YK.parsePage && document.querySelector('#parseInput'))", true);
      if (ok) return true;
    } catch (e) { /* page not ready */ }
    await new Promise((r) => setTimeout(r, 100));
  }
  return false;
}

app.whenReady().then(async () => {
  let exitCode = 1;
  const report = { generatedAt: new Date().toISOString(), platform: process.platform, passed: 0, failed: 0, results: [], consoleErrors };
  try {
    const win = new BrowserWindow({
      width: 1400,
      height: 900,
      // 选区文本复制用例依赖窗口处于激活态（隐藏窗口下 Selection.toString() 为空）
      show: true,
      webPreferences: {
        preload: path.join(__dirname, 'preload.js'),
        contextIsolation: false,
        nodeIntegration: false,
        sandbox: false,
        backgroundThrottling: false
      }
    });
    attachConsoleCapture(win);
    await win.loadFile(path.join(ROOT, 'renderer', 'index.html'));
    win.focus();
    win.webContents.focus();
    if (!(await waitForApp(win, 15000))) throw new Error('页面启动超时：未找到 #parseInput');
    const testsSrc = fs.readFileSync(path.join(__dirname, 'browser-tests.js'), 'utf8');
    await win.webContents.executeJavaScript(testsSrc + '\n;true;', true);
    const results = await Promise.race([
      win.webContents.executeJavaScript('window.__runAudit()', true),
      new Promise((_, reject) => setTimeout(() => reject(new Error('UI 回归执行超时（120s）')), 120000))
    ]);
    report.results = Array.isArray(results) ? results : [];
    report.passed = report.results.filter((r) => r.ok).length;
    report.failed = report.results.filter((r) => !r.ok).length;
    for (const r of report.results) {
      if (r.ok) console.log('  PASS  ' + r.name);
      else console.log('  FAIL  ' + r.name + ' -> ' + r.detail);
    }
    if (consoleErrors.length) {
      console.log('  Console errors (' + consoleErrors.length + '):');
      for (const e of consoleErrors) console.log('    ' + e);
    }
    exitCode = report.failed === 0 && consoleErrors.length === 0 ? 0 : 1;
  } catch (err) {
    report.error = (err && err.stack) || String(err);
    console.error('UI audit crashed:', report.error);
    exitCode = 1;
  } finally {
    try { fs.writeFileSync(REPORT, JSON.stringify(report, null, 2)); } catch (e) { console.error('写入 report.json 失败: ' + e); }
    console.log('\n结果: 通过 ' + report.passed + ' / 失败 ' + report.failed + ' / 控制台错误 ' + consoleErrors.length);
    console.log('报告: ' + REPORT);
    app.exit(exitCode);
  }
});

app.on('window-all-closed', () => {});
