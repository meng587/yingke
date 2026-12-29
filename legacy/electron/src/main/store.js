'use strict';
/**
 * 本地存储：设置 / 任务队列 / 解析历史，落盘到 userData/store.json
 * 对应鸿蒙版的 AppStore（preferences 持久化）
 */
const fs = require('fs');
const path = require('path');
const { app, safeStorage } = require('electron');

const COOKIE_KEYS = ['cookieDouyin', 'cookieXhs', 'cookieKuaishou', 'cookieBilibili', 'cookieCsdn', 'cookieWeibo', 'cookieXigua', 'cookieYoutube', 'cookieBaidu'];
const ENC_PREFIX = 'enc:v1:';

/** 磁盘上使用系统安全存储（Windows DPAPI / macOS Keychain）加密 Cookie，内存中仍保持明文供各解析器使用 */
function encryptSettings(settings) {
  const out = Object.assign({}, settings || {});
  let avail = false;
  try { avail = safeStorage && typeof safeStorage.isEncryptionAvailable === 'function' && safeStorage.isEncryptionAvailable(); } catch (e) { avail = false; }
  if (!avail) return out;
  for (const k of COOKIE_KEYS) {
    const v = String(out[k] || '');
    if (!v || v.indexOf(ENC_PREFIX) === 0) continue;
    try { out[k] = ENC_PREFIX + safeStorage.encryptString(v).toString('base64'); } catch (e) { /* 保留原值 */ }
  }
  return out;
}

function decryptSettings(settings) {
  const out = Object.assign({}, settings || {});
  for (const k of COOKIE_KEYS) {
    const v = String(out[k] || '');
    if (v.indexOf(ENC_PREFIX) !== 0) continue;
    try {
      const buf = Buffer.from(v.slice(ENC_PREFIX.length), 'base64');
      out[k] = safeStorage.decryptString(buf);
    } catch (e) {
      console.error('[store] cookie decrypt failed key=' + k);
      out[k] = '';
    }
  }
  return out;
}

function hasPlainCookie(settings) {
  for (const k of COOKIE_KEYS) {
    const v = String((settings || {})[k] || '');
    if (v && v.indexOf(ENC_PREFIX) !== 0) return true;
  }
  return false;
}

const DEFAULTS = () => ({
  customApi: '',
  cookieDouyin: '',
  cookieXhs: '',
  cookieKuaishou: '',
  cookieBilibili: '',
  cookieCsdn: '',
  cookieWeibo: '',
  cookieXigua: '',
  cookieYoutube: '',
  cookieBaidu: '',
  concurrency: 2,
  preferNoWatermark: true,
  autoSaveAlbum: false,
  wifiOnly: false,
  autoClean: true,
  wmMode: 2,
  wmStrength: 8,
  themeKey: 'gold',
  styleKey: 'mist',
  migStyleB: false,
  subFont: 24,
  subRatio: 0.90
});

class Store {
  constructor() {
    this.dataDir = app.getPath('userData');
    this.downloadDir = path.join(this.dataDir, 'downloads');
    this.outputDir = path.join(this.dataDir, 'outputs');
    this.tmpDir = path.join(this.dataDir, 'tmp');
    for (const d of [this.downloadDir, this.outputDir, this.tmpDir]) {
      try { fs.mkdirSync(d, { recursive: true }); } catch (e) { /* ignore */ }
    }
    this.file = path.join(this.dataDir, 'store.json');
    this.settings = DEFAULTS();
    this.tasks = [];
    this.history = [];
    this.exports = [];
    this.parseStats = [];
    this.parseDiag = [];
    this._saveTimer = null;
    this.load();
  }

  load() {
    try {
      if (fs.existsSync(this.file)) {
        const raw = JSON.parse(fs.readFileSync(this.file, 'utf8'));
        const loadedSettings = decryptSettings(raw.settings || {});
        this.settings = Object.assign(DEFAULTS(), loadedSettings);
        // 方案 B「晨雾浅色」上线迁移：旧版默认深蓝夜一次性切到 mist，保留用户之后主动改回的选择
        if (!loadedSettings.migStyleB) {
          if (!loadedSettings.styleKey || loadedSettings.styleKey === 'night') this.settings.styleKey = 'mist';
          this.settings.migStyleB = true;
          this.saveNow && this.saveNow();
        }
        this.tasks = Array.isArray(raw.tasks) ? raw.tasks : [];
        this.history = Array.isArray(raw.history) ? raw.history.slice(0, 5) : [];
        this.exports = Array.isArray(raw.exports) ? raw.exports : [];
        this.parseStats = Array.isArray(raw.parseStats) ? raw.parseStats : [];
        this.parseDiag = Array.isArray(raw.parseDiag) ? raw.parseDiag : [];
        // 旧版明文 Cookie 自动迁移为加密存储
        if (hasPlainCookie(loadedSettings)) {
          try {
            const avail = safeStorage && typeof safeStorage.isEncryptionAvailable === 'function' && safeStorage.isEncryptionAvailable();
            if (avail) this.saveNow();
          } catch (e) { /* ignore */ }
        }
        // 上次进程退出时还在下载的任务重新排队
        for (const t of this.tasks) {
          if (t.status === 'downloading' || t.status === 'muxing') {
            t.status = 'waiting';
            t.stage = '重新排队';
            t.error = '';
          }
        }
      }
    } catch (e) {
      console.error('[store] load failed', e.message);
    }
  }

  saveNow() {
    try {
      fs.writeFileSync(this.file, JSON.stringify({
        settings: encryptSettings(this.settings),
        tasks: this.tasks,
        history: this.history,
        exports: this.exports,
        parseStats: this.parseStats,
        parseDiag: this.parseDiag
      }));
    } catch (e) {
      console.error('[store] save failed', e.message);
    }
  }

  /** 任务进度高频更新时合并写盘 */
  save() {
    if (this._saveTimer) return;
    this._saveTimer = setTimeout(() => {
      this._saveTimer = null;
      this.saveNow();
    }, 400);
  }

  addHistory(link) {
    if (!link) return;
    const i = this.history.indexOf(link);
    if (i >= 0) this.history.splice(i, 1);
    this.history.unshift(link);
    if (this.history.length > 5) this.history = this.history.slice(0, 5);
    this.save();
  }

  removeHistory(link) {
    const i = this.history.indexOf(link);
    if (i >= 0) { this.history.splice(i, 1); this.save(); }
  }

  dirSize(dir) {
    let total = 0;
    try {
      for (const n of fs.readdirSync(dir)) {
        const p = path.join(dir, n);
        try {
          const st = fs.statSync(p);
          total += st.isDirectory() ? this.dirSize(p) : st.size;
        } catch (e) { /* skip */ }
      }
    } catch (e) { /* skip */ }
    return total;
  }

  wipeDir(dir) {
    let freed = 0;
    try {
      for (const n of fs.readdirSync(dir)) {
        const p = path.join(dir, n);
        try {
          const st = fs.statSync(p);
          if (st.isDirectory()) {
            freed += this.wipeDir(p);
            try { fs.rmdirSync(p); } catch (e) { /* skip */ }
          } else {
            fs.unlinkSync(p);
            freed += st.size;
          }
        } catch (e) { /* skip */ }
      }
    } catch (e) { /* skip */ }
    return freed;
  }

  /** 未在任务列表里引用的 downloads 残留文件（分片/临时轨，与鸿蒙 AutoClean.orphanCache 对齐） */
  orphanFiles() {
    const AutoClean = require('./autoclean');
    return AutoClean.orphanCache(this);
  }

  stats() {
    let done = 0;
    let run = 0;
    for (const t of this.tasks) {
      if (t.status === 'done') done++;
      else if (t.status === 'waiting' || t.status === 'downloading' || t.status === 'muxing') run++;
    }
    const orphans = this.orphanFiles();
    let cacheBytes = 0;
    for (const p of orphans) {
      try {
        const st = fs.statSync(p);
        cacheBytes += st.isDirectory() ? this.dirSize(p) : st.size;
      } catch (e) { /* skip */ }
    }
    return {
      doneCount: done,
      runCount: run,
      usedBytes: this.dirSize(this.downloadDir) + this.dirSize(this.outputDir),
      outputBytes: this.dirSize(this.outputDir),
      cacheBytes,
      cacheFiles: orphans.length
    };
  }

  /** 记录一次工具导出，供「我的 → 最近导出」使用（最多保留 80 条） */
  addExport(rec) {
    if (!rec || !rec.path) return;
    const item = {
      path: rec.path,
      name: rec.name || path.basename(rec.path),
      tool: rec.tool || '',
      size: Number(rec.size) || 0,
      duration: Number(rec.duration) || 0,
      at: Date.now()
    };
    try {
      const st = fs.statSync(item.path);
      item.size = st.size;
    } catch (e) { /* 文件可能已被移走 */ }
    this.exports = (this.exports || []).filter((x) => x.path !== item.path);
    this.exports.unshift(item);
    if (this.exports.length > 80) this.exports.length = 80;
    this.saveNow();
  }

  removeExport(p) {
    this.exports = (this.exports || []).filter((x) => x.path !== p);
    this.saveNow();
    return this.exports;
  }

  clearExports() {
    this.exports = [];
    this.saveNow();
    return true;
  }

  /** 去掉已被外部删除/移动的导出记录 */
  pruneExports() {
    const keep = [];
    for (const x of this.exports || []) {
      try {
        if (fs.existsSync(x.path)) keep.push(x);
      } catch (e) { /* skip */ }
    }
    this.exports = keep;
    return keep;
  }

  /** 生成 outputs 下不冲突的文件名 */
  outPath(name) {
    let base = name.replace(/[\\/:*?"<>|\r\n\t]/g, ' ').trim();
    if (!base) base = 'output_' + Date.now();
    const dot = base.lastIndexOf('.');
    const stem = dot > 0 ? base.slice(0, dot) : base;
    const ext = dot > 0 ? base.slice(dot) : '';
    let p = path.join(this.outputDir, base);
    let i = 1;
    while (fs.existsSync(p)) {
      p = path.join(this.outputDir, stem + '_' + i + ext);
      i++;
    }
    return p;
  }
}

let instance = null;
function getStore() {
  if (!instance) instance = new Store();
  return instance;
}

module.exports = { getStore, DEFAULTS };