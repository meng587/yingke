#!/usr/bin/env node
'use strict';
/**
 * 映刻解析回归测试
 * 用法：
 *   node scripts/test-parsers.js            # 34 源站路由识别 + live 用例联网回归
 *   node scripts/test-parsers.js --offline  # 仅离线校验 detect 路由
 *   node scripts/test-parsers.js --only bilibili,youtube
 *   node scripts/test-parsers.js --all-live # 强制对全部 34 条链接联网（需自行确保链接有效）
 */
const fs = require('fs');
const path = require('path');
const { Parser } = require('../src/main/parsers');

const args = process.argv.slice(2);
const offline = args.includes('--offline');
const allLive = args.includes('--all-live');
let only = null;
const onlyIdx = args.indexOf('--only');
if (onlyIdx >= 0 && args[onlyIdx + 1]) only = new Set(args[onlyIdx + 1].split(',').map((s) => s.trim()).filter(Boolean));

const fixturePath = path.join(__dirname, 'parser-fixtures.json');
const { cases } = JSON.parse(fs.readFileSync(fixturePath, 'utf8'));
const selected = cases.filter((c) => !only || only.has(c.platform));

function hasMedia(it) {
  return !!(it && ((it.variants && it.variants.length) || it.videoUrl || (it.images && it.images.length > 0) || (it.docText && String(it.docText).trim().length > 0)));
}
function withTimeout(p, ms, label) {
  return Promise.race([p, new Promise((_, rej) => setTimeout(() => rej(new Error('超时 ' + ms + 'ms: ' + label)), ms))]).finally(() => {});
}
async function pool(items, limit, fn) {
  const out = [];
  let i = 0;
  const workers = Array.from({ length: Math.min(limit, items.length) }, async () => {
    while (i < items.length) { const idx = i++; out[idx] = await fn(items[idx], idx); }
  });
  await Promise.all(workers);
  return out;
}

(async () => {
  const results = [];
  const add = (ok, name, extra) => { results.push({ ok, name, extra }); console.log((ok ? 'PASS ' : 'FAIL ') + name + (extra ? ' :: ' + extra : '')); };

  // 1) 路由识别：全部 34 个源站
  let detectFail = 0;
  for (const c of selected) {
    const got = Parser.detect(c.url);
    const ok = got === c.platform;
    if (!ok) detectFail++;
    add(ok, 'detect ' + c.platform, ok ? '' : 'got=' + got + ' url=' + c.url);
  }

  // 2) 联网解析回归
  const liveCases = selected.filter((c) => (allLive || c.live === true) && c.platform !== 'doc88' && c.platform !== 'generic');
  if (!offline && liveCases.length) {
    console.log('\n--- live parse: ' + liveCases.length + ' cases ---');
    const rs = await pool(liveCases, 4, async (c) => {
      const t0 = Date.now();
      try {
        const item = await withTimeout(Parser.parse(c.url, {}), 45000, c.platform);
        const ok = hasMedia(item);
        const detail = ok
          ? JSON.stringify({ ms: Date.now() - t0, title: String(item.title || '').slice(0, 24), variants: item.variants ? item.variants.length : 0, images: item.images ? item.images.length : 0, doc: item.docText ? item.docText.length : 0 })
          : '无可用媒体结果';
        return { c, ok, detail };
      } catch (e) {
        return { c, ok: false, detail: String(e && e.message || e).slice(0, 160) };
      }
    });
    for (const r of rs) add(r.ok, 'live ' + r.c.platform, r.detail);
  } else if (offline) {
    console.log('\n(skip live: --offline)');
  }

  const fails = results.filter((r) => !r.ok);
  console.log('\nRESULTS', fails.length, 'fails /', results.length, detectsMatchNote(detectFail));
  function detectsMatchNote(n) { return n ? '(detect fails=' + n + ')' : ''; }
  process.exit(fails.length ? 1 : 0);
})().catch((e) => { console.error(e); process.exit(2); });
