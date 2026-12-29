'use strict';
/* UI 冒烟测试（仅开发用）：启动真实主进程与窗口，逐页截图并检查控制台错误 */
const { app, BrowserWindow } = require('electron');
const path = require('path');
const fs = require('fs');
const { spawnSync } = require('child_process');

const OUT = process.env.YK_SMOKE_OUT || '/tmp/yk-ui';
fs.rmSync(OUT, { recursive: true, force: true });
fs.mkdirSync(path.join(OUT, 'shots'), { recursive: true });
app.setPath('userData', path.join(OUT, 'userdata'));

const ff = process.env.FFMPEG_PATH || '/opt/homebrew/bin/ffmpeg';
function mk(args, file) {
  const r = spawnSync(ff, ['-hide_banner', '-y', '-loglevel', 'error', ...args, file], { encoding: 'utf8' });
  if (r.status !== 0) throw new Error('生成测试素材失败: ' + r.stderr);
  return file;
}
const v1 = mk(['-f', 'lavfi', '-i', 'testsrc2=size=1280x720:rate=30:duration=8', '-f', 'lavfi', '-i', 'sine=frequency=330:duration=8', '-c:v', 'libx264', '-pix_fmt', 'yuv420p', '-c:a', 'aac', '-shortest'], path.join(OUT, '测试视频.mp4'));
const v2 = mk(['-f', 'lavfi', '-i', 'testsrc=size=640x360:rate=25:duration=5', '-f', 'lavfi', '-i', 'sine=frequency=550:duration=5', '-c:v', 'libx264', '-pix_fmt', 'yuv420p', '-c:a', 'aac', '-shortest'], path.join(OUT, 'clip2.mp4'));
const pip = mk(['-f', 'lavfi', '-i', 'color=c=orange:size=320x240:rate=30:duration=8', '-c:v', 'libx264', '-pix_fmt', 'yuv420p', '-an'], path.join(OUT, 'pip.mp4'));
const bgm = mk(['-f', 'lavfi', '-i', 'sine=frequency=220:duration=10', '-c:a', 'aac'], path.join(OUT, 'bgm.m4a'));

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

app.on('browser-window-created', (e, win) => {
  const errors = [];
  const shots = [];
  win.webContents.on('console-message', (...a) => {
    let level, message, line, src;
    if (a[0] && typeof a[0] === 'object' && 'message' in a[0]) { level = a[0].level; message = a[0].message; line = a[0].lineNumber; src = a[0].sourceId; }
    else { level = a[1]; message = a[2]; line = a[3]; src = a[4]; }
    const isErr = level === 'error' || level === 3 || level === 2 || String(level) === '2' || String(level) === '3';
    if (isErr && !String(message).includes('Electron Security Warning')) errors.push(String(message) + ' @' + String(src || '').split('/').pop() + ':' + line);
  });
  win.webContents.on('render-process-gone', (e2, d) => errors.push('render-process-gone ' + JSON.stringify(d)));
  win.webContents.on('did-finish-load', async () => {
    await sleep(1200);
    const ex = async (code) => {
      try { return await win.webContents.executeJavaScript('(async()=>{' + code + '})()', true); }
      catch (err) { errors.push('EXEC: ' + err.message); return null; }
    };
    const shot = async (name) => {
      await sleep(450);
      const img = await win.webContents.capturePage();
      const p = path.join(OUT, 'shots', name + '.png');
      fs.writeFileSync(p, img.toPNG());
      shots.push(name);
    };
    let report = {};
    try {
      // 1. 解析页（空态 + 模拟结果卡）
      await ex("document.querySelector('.nav-item[data-page=parse]').click(); return 1;");
      await shot('01-parse-empty');
      await ex(`
        const P = YK.parseState;
        P.text = 'https://www.bilibili.com/video/BV1xx411c7mD';
        P.item = {
          platform: 'bilibili', platformName: '哔哩哔哩', title: '示例视频：鸿蒙应用移植到 Windows 的完整记录（演示数据）',
          author: '演示作者', cover: '', durationSec: 243, rawUrl: 'https://www.bilibili.com/video/BV1xx411c7mD',
          variants: [
            { id:'v1', label:'1080P 高清 · MP4', quality: 80, sizeText:'约 46 MB', kind:'direct', url:'https://example.com/video.mp4', needHeaders:true, headers:{} },
            { id:'v2', label:'720P 标清 · MP4', quality: 64, sizeText:'约 21 MB', kind:'direct', url:'https://example.com/video.mp4', needHeaders:true, headers:{} }
          ],
          images: [], collection: []
        };
        P.selVariant = 0; YK.parsePage.render(); return 1;
      `);
      await shot('02-parse-result');
      // 2. 任务页
      await ex("document.querySelector('.nav-item[data-page=tasks]').click(); return 1;");
      await shot('03-tasks-empty');
      // 3. 工具 Hub
      await ex("document.querySelector('.nav-item[data-page=tools]').click(); return 1;");
      await shot('04-tools-hub');
      report.hubNames = await ex("return Array.from(document.querySelectorAll('.tool-card .tool-name')).map(x=>x.textContent.trim());");
      // 4. 剪辑
      await ex("YK.openTool('editor', {presetPath: " + JSON.stringify(v1) + "}); return 1;");
      await sleep(1600);
      await shot('05-editor-view');
      // 画面：滤镜 + 调色 + 9:16 画幅实时预览
      await ex(`
        document.querySelector('[data-etab=visual]').click();
        document.querySelector('[data-filter=vivid]').click();
        const br = document.querySelector('#edBright');
        br.value = 15; br.dispatchEvent(new Event('input'));
        const ratios = Array.from(document.querySelectorAll('[data-ratio]'));
        ratios.find((b) => b.textContent.trim() === '9:16').click();
        return getComputedStyle(document.querySelector('#edStage')).aspectRatio;
      `);
      await shot('05b-editor-visual');
      await ex(`
        const ratios = Array.from(document.querySelectorAll('[data-ratio]'));
        ratios.find((b) => b.textContent.trim() === '原画幅').click();
        document.querySelector('[data-filter=original]').click();
        document.querySelector('#edAdjReset').click();
        document.querySelector('[data-etab=edit]').click();
        return 1;
      `);
      // 分割
      await ex("const v=document.querySelector('#edVideo'); v.currentTime=3.2; v.dispatchEvent(new Event('timeupdate')); return document.querySelector('#edVideo').currentTime;");
      await sleep(500);
      await ex("document.querySelector('#edSplit').click(); return document.querySelectorAll('.seg-block').length;");
      await shot('06-editor-split');
      // 文本
      await ex("document.querySelector('[data-etab=text]').click(); document.querySelector('#edAddText').click(); return document.querySelector('#edTextVal') ? 1 : 0;");
      await ex("const t=document.querySelector('#edTextVal'); t.value='你好，映刻 Windows'; t.dispatchEvent(new Event('input')); document.querySelector('[data-emoji]').click(); return 1;");
      await shot('07-editor-text');
      // 音频
      await ex("document.querySelector('[data-etab=audio]').click(); return 1;");
      await shot('08-editor-audio');
      // 导出（真实跑 ffmpeg）
      await ex("document.querySelector('[data-etab=export]').click(); return 1;");
      await shot('09-editor-export');
      await ex("document.querySelector('#edExport').click(); return 1;");
      let done = false;
      for (let i = 0; i < 140; i++) {
        await sleep(500);
        const s = await ex("const r=document.querySelector('#edResult'); const b=document.querySelector('#edExport'); return JSON.stringify({res: !!r || document.body.innerText.includes('导出完成'), busy: b ? b.disabled : false});");
        try { const o = JSON.parse(s); if (o.res && !o.busy) { done = true; break; } } catch (e) { /* ignore */ }
      }
      report.editorExportDone = done;
      report.editorResultVisible = !!(await ex("const r=document.querySelector('#edSaveRes'); if(!r) return false; const b=r.getBoundingClientRect(); return b.top >= 0 && b.top < window.innerHeight;"));
      await shot('10-editor-result');
      // 5. 去水印（模拟拖框）
      await ex("YK.openTool('watermark', {presetPath: " + JSON.stringify(v1) + "}); return 1;");
      await sleep(1400);
      await ex(`
        const layer = document.querySelector('#wmLayer');
        const r = layer.getBoundingClientRect();
        const mk = (type, x, y) => layer.dispatchEvent(new MouseEvent(type, { bubbles: true, clientX: r.left + x, clientY: r.top + y, button: 0 }));
        mk('mousedown', r.width*0.08, r.height*0.08);
        mk('mousemove', r.width*0.32, r.height*0.22);
        mk('mouseup', r.width*0.32, r.height*0.22);
        return document.querySelectorAll('.wm-box').length;
      `);
      await shot('11-watermark');
      // 6. 拼接（回归：再次带预设进入必须清空旧片段）
      await ex("YK.openTool('concat', {presetPaths: [" + JSON.stringify(v1) + "]}); return 1;");
      await sleep(1000);
      await ex("YK.closeTool(); return 1;");
      await sleep(250);
      await ex("YK.openTool('concat', {presetPaths: [" + JSON.stringify(v1) + "," + JSON.stringify(v2) + "]}); return 1;");
      await sleep(1400);
      report.concatCount = await ex("return document.querySelectorAll('[data-csel]').length;");
      // 裁剪第 2 段到 1.5s，检查有效时长显示精度
      await ex("const el=document.querySelector('[data-csel=\"1\"] .li-title') || document.querySelector('[data-csel=\"1\"]'); el.click(); return 1;");
      await sleep(250);
      await ex("const el=document.querySelector('#ccStart'); el.value=0.5; el.dispatchEvent(new Event('change')); return 1;");
      await sleep(250);
      await ex("const el=document.querySelector('#ccEnd'); el.value=2.0; el.dispatchEvent(new Event('change')); return 1;");
      await sleep(350);
      report.concatNote = await ex("return Array.from(document.querySelectorAll('.inline-note')).map(x=>x.textContent).find(x=>x.indexOf('有效时长')>=0)||'';");
      await shot('12-concat');
      // 7. 裁剪
      await ex("YK.openTool('crop', {presetPath: " + JSON.stringify(v1) + "}); return 1;");
      await sleep(1200);
      await shot('13-crop');
      // 8. 封面
      await ex("YK.openTool('cover', {presetPath: " + JSON.stringify(v1) + "}); return 1;");
      await sleep(1200);
      await shot('14-cover');
      // 9. 压缩转换
      await ex("YK.openTool('compress', {presetPath: " + JSON.stringify(v1) + "}); return 1;");
      await sleep(900);
      await shot('15-compress');
      // 9b. 批量处理
      await ex("YK.openTool('batch', {}); return 1;");
      await sleep(700);
      await shot('15b-batch');
      // 9c. 音频增强
      await ex("YK.openTool('audio', {}); return 1;");
      await sleep(600);
      await shot('15c-audio');
      await ex("YK.openTool('audio', {presetPath: " + JSON.stringify(v1) + "}); return 1;");
      await sleep(1200);
      await ex("const b=document.querySelector('[data-db=\"-14\"]'); if(b) b.click(); return b?1:0;");
      await sleep(500);
      await shot('15c2-audio-opt');
      // 9d. 字幕烧录
      await ex("YK.openTool('subtitle', {}); return 1;");
      await sleep(600);
      await shot('15d-subtitle');
      await ex("YK.openTool('subtitle', {presetPath: " + JSON.stringify(v1) + "}); return 1;");
      await sleep(1200);
      await ex("const b=document.querySelector('[data-pos=\"0\"]'); if(b) b.click(); return b?1:0;");
      await sleep(400);
      await shot('15d2-subtitle-opt');
      // 9e. 写入一条导出记录，供「最近导出」面板验证
      await ex("window.api.invoke('exports:add', {path: " + JSON.stringify(v1) + ", tool: 'compress'}); return 1;");
      await sleep(300);
      // 10. 我的
      await ex("document.querySelector('.nav-item[data-page=mine]').click(); return 1;");
      await sleep(500);
      await shot('16-mine');
      await ex("document.querySelector('#main').scrollTop = 99999; return 1;");
      await shot('17-mine-bottom');
      // 模拟发现新版本：检查更新提示条与更新弹窗
      await ex(`
        const u = { current: '1.0.4', latest: '1.0.6', hasUpdate: true, source: 'AtomGit',
          notes: ['主要更新：', '- 新增应用内一键更新', '- 优化解析与下载稳定性', '- 修复已知问题'].join(String.fromCharCode(10)),
          asset: { file: 'yingke-1.0.6-win32-x64.zip', size: 167023768, urls: ['https://example.com/yingke-1.0.6-win32-x64.zip'] } };
        YK.state.updateInfo = u;
        YK.update.state.info = u;
        YK.update.state.phase = 'available';
        YK.update.renderBanner();
        YK.update.showDialog();
        return 1;
      `);
      await shot('18-update-dialog');
    } catch (e) {
      errors.push('DRIVER: ' + (e && e.stack || e));
    }
    const checks = {
      hubNamesOk: Array.isArray(report.hubNames) && report.hubNames.includes('去水印') && report.hubNames.includes('视频封面') &&
        !report.hubNames.includes('去水印区域') && !report.hubNames.includes('导出封面'),
      concatResetOk: report.concatCount === 2,
      concatTrimLabelOk: String(report.concatNote || '').indexOf('1.5s') >= 0
    };
    const failedChecks = Object.keys(checks).filter((k) => !checks[k]);
    fs.writeFileSync(path.join(OUT, 'report.json'), JSON.stringify({
      shots, errors, editorExportDone: report.editorExportDone, editorResultVisible: report.editorResultVisible,
      hubNames: report.hubNames, concatCount: report.concatCount, concatNote: report.concatNote, checks
    }, null, 2));
    console.log('UI-SMOKE shots=' + shots.length + ' errors=' + errors.length + ' exportDone=' + report.editorExportDone + ' resultVisible=' + report.editorResultVisible);
    console.log('UI-CHECKS ' + JSON.stringify(checks));
    errors.slice(0, 20).forEach((e) => console.log('ERR ' + e));
    failedChecks.slice(0, 20).forEach((k) => console.log('CHECK-FAIL ' + k));
    app.exit(errors.length || failedChecks.length ? 1 : 0);
  });
});
require('../main.js');
