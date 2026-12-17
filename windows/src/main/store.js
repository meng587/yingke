'use strict';
/**
 * 本地存储：设置 / 任务队列 / 解析历史，落盘到 userData/store.json
 * 对应鸿蒙版的 AppStore（preferences 持久化）
 */
const fs = require('fs');
const path = require('path');
const { app } = require('electron');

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
  concurrency: 2,
  preferNoWatermark: true,
  autoSaveAlbum: false,
  wifiOnly: false,
  autoClean: true,
  wmMode: 2,
  wmStrength: 8,
  themeKey: 'gold',
  styleKey: 'night'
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
    this.parseStats = [];
    this._saveTimer = null;
    this.load();
  }

  load() {
    try {
      if (fs.existsSync(this.file)) {
        const raw = JSON.parse(fs.readFileSync(this.file, 'utf8'));
        this.settings = Object.assign(DEFAULTS(), raw.settings || {});
        this.tasks = Array.isArray(raw.tasks) ? raw.tasks : [];
        this.history = Array.isArray(raw.history) ? raw.history.slice(0, 5) : [];
        this.parseStats = Array.isArray(raw.parseStats) ? raw.parseStats : [];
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
        settings: this.settings,
        tasks: this.tasks,
        history: this.history,
        parseStats: this.parseStats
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