/* 映刻桌面端 UI 回归测试：mock window.api（Electron preload，contextIsolation=false） */
const path = require('path');

const initial = () => ({
  settings: {
    customApi: '', cookieDouyin: '', cookieXhs: '', cookieKuaishou: '', cookieBilibili: '',
    cookieCsdn: '', cookieWeibo: '', cookieXigua: '', cookieYoutube: '', cookieBaidu: '',
    concurrency: 2, preferNoWatermark: true, autoSaveAlbum: false, wifiOnly: false,
    autoClean: true, notifyOnDone: true, wmMode: 2, wmStrength: 8, themeKey: 'gold',
    styleKey: 'mist', migStyleB: true, subFont: 24, subRatio: 0.9
  },
  tasks: [
    { id: 't1', title: '已完成视频', status: 'done', kind: 'video', platform: 'bilibili', createdAt: 1000, filePath: '/tmp/audit/downloads/done.mp4', totalBytes: 1048576, downloadedBytes: 1048576 },
    { id: 't2', title: '暂停任务', status: 'paused', kind: 'video', platform: 'douyin', createdAt: 2000, filePath: '/tmp/audit/downloads/paused.mp4', totalBytes: 2048, downloadedBytes: 1024 },
    { id: 't3', title: '失败任务', status: 'failed', kind: 'video', platform: 'xhs', createdAt: 3000, filePath: '/tmp/audit/downloads/failed.mp4', totalBytes: 4096, downloadedBytes: 100, error: '网络异常' },
    { id: 't4', title: '下载中任务', status: 'downloading', kind: 'video', platform: 'kuaishou', createdAt: 4000, filePath: '/tmp/audit/downloads/active.mp4', totalBytes: 1000, downloadedBytes: 500 }
  ],
  history: ['https://v.douyin.com/audit1/', 'https://www.bilibili.com/video/BV1audit2'],
  exports: [{ path: '/tmp/audit/outputs/export.mp4', name: 'export.mp4', tool: 'editor', size: 123456, at: Date.now() - 60000 }],
  clipboard: '',
  calls: [],
  listeners: {},
  pasteClicks: 0
});

const A = window.__AUDIT__ = {
  ...initial(),
  reset() {
    const fresh = initial();
    this.settings = fresh.settings;
    this.tasks = fresh.tasks;
    this.history = fresh.history;
    this.exports = fresh.exports;
    this.clipboard = fresh.clipboard;
    this.calls = [];
    this.pasteClicks = 0;
  },
  emit(channel, payload) {
    for (const cb of (this.listeners[channel] || [])) {
      try { cb(payload); } catch (e) { console.error(e); }
    }
  }
};

const clone = (v) => JSON.parse(JSON.stringify(v));

const api = {
  async invoke(channel, ...args) {
    A.calls.push({ channel, args: clone(args) });
    switch (channel) {
      case 'settings:get': return clone(A.settings);
      case 'settings:set': Object.assign(A.settings, args[0] || {}); return clone(A.settings);
      case 'settings:reset': A.settings = initial().settings; return clone(A.settings);
      case 'tasks:list': return clone(A.tasks);
      case 'tasks:pause':
      case 'tasks:resume': return true;
      case 'tasks:remove': A.tasks = A.tasks.filter((t) => t.id !== args[0]); return true;
      case 'tasks:pauseAll':
      case 'tasks:resumeAll': return true;
      case 'tasks:clearFinished': return 0;
      case 'tasks:saveAs': return { ok: false, canceled: true };
      case 'history:list': return clone(A.history);
      case 'history:remove':
        A.history = A.history.filter((x) => x !== args[0]);
        return clone(A.history);
      case 'history:clear': A.history = []; return true;
      case 'clip:read': return A.clipboard;
      case 'clip:write': A.clipboard = String(args[0] == null ? '' : args[0]); return true;
      case 'storage:stats': return { usedBytes: 1048576, outputBytes: 123456, cacheBytes: 0, cacheFiles: 0, doneCount: 1 };
      case 'app:info': return {
        version: '1.0.28', name: '映刻', platform: 'darwin', isPackaged: false, justUpdated: false,
        downloadDir: '/tmp/audit/downloads', outputDir: '/tmp/audit/outputs'
      };
      case 'exports:list': return clone(A.exports);
      case 'exports:resume': return [];
      case 'exports:remove': A.exports = A.exports.filter((x) => x.path !== args[0]); return clone(A.exports);
      case 'exports:open':
      case 'exports:reveal': return { ok: true };
      case 'parse:stats': return { total: 0, summary: '暂无解析记录' };
      case 'parse:diag': return [];
      case 'rules:status': return { version: 'test', platformCount: 1, patternCount: 1, source: '内置' };
      case 'rules:check': return { ok: true, updated: false, version: 'test' };
      case 'update:check': return { ok: true, hasUpdate: false, current: '1.0.28', latest: '1.0.28' };
      case 'window:setTheme':
      case 'window:setProgress':
      case 'window:attention':
      case 'notify:send':
      case 'shell:showItem':
      case 'shell:openPath':
      case 'auth:login': return true;
      case 'media:probe': return {
        ok: true, path: String(args[0] || ''), duration: 12.5,
        width: 1920, height: 1080, displayWidth: 1920, displayHeight: 1080, fps: 30
      };
      case 'dialog:pick': return [];
      case 'parse:run': return { ok: false, error: '测试解析失败' };
      case 'dl:variant':
      case 'dl:images':
      case 'dl:text': return { ok: true };
      default: return null;
    }
  },
  on(channel, cb) {
    if (!A.listeners[channel]) A.listeners[channel] = [];
    A.listeners[channel].push(cb);
    return () => {
      A.listeners[channel] = (A.listeners[channel] || []).filter((x) => x !== cb);
    };
  },
  toFileUrl(p) { return p ? 'file://' + encodeURI(String(p)) : ''; },
  basename(p) { return String(p || '').replace(/\\/g, '/').split('/').filter(Boolean).pop() || ''; },
  onNativeDrop() { return () => {}; },
  pathForFile(f) { return (f && f.path) || ''; }
};

window.api = api;
