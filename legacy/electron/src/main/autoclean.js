'use strict';
/**
 * 自动清理：未被任务引用的下载分片 + 超过保留天数的历史导出
 * 对应鸿蒙版 service/AutoClean.ets
 */
const fs = require('fs');
const path = require('path');

const KEEP_DAYS = 7;

function sizeOf(p) {
  try {
    const st = fs.statSync(p);
    if (!st.isDirectory()) return st.size;
    let total = 0;
    for (const n of fs.readdirSync(p)) total += sizeOf(path.join(p, n));
    return total;
  } catch (e) {
    return 0;
  }
}

/** 下载目录里没有被任何任务引用的临时缓存（.seg / .ts / .tmp / *.hls 分片目录） */
function orphanCache(store) {
  const out = [];
  const dir = store.downloadDir;
  try {
    if (!fs.existsSync(dir)) return out;
    const keep = [];
    for (const t of store.tasks) {
      if (t && t.filePath) keep.push(path.normalize(t.filePath));
    }
    const names = fs.readdirSync(dir);
    for (const n of names) {
      const full = path.normalize(path.join(dir, n));
      /* 任务本体及它派生的全部临时轨（.v.ts / .a.ts / .v.mp4 / .a.m4a / *.hls）都保留，
         避免启动清理把未完成任务的分片删掉导致断点失效 */
      let owned = false;
      for (const k of keep) {
        if (full === k || full.startsWith(k + '.')) {
          owned = true;
          break;
        }
      }
      if (owned) continue;
      const low = n.toLowerCase();
      let isDir = false;
      try { isDir = fs.statSync(full).isDirectory(); } catch (e) { continue; }
      if (isDir) {
        if (low.endsWith('.hls')) out.push(full);
      } else if (low.endsWith('.seg') || low.endsWith('.ts') || low.endsWith('.tmp')) {
        out.push(full);
      }
    }
  } catch (e) {
    // 目录不可读按空处理
  }
  return out;
}

function orphanCacheBytes(store) {
  let b = 0;
  for (const p of orphanCache(store)) b += sizeOf(p);
  return b;
}

function removePath(p) {
  const st = fs.statSync(p);
  const sz = st.isDirectory() ? sizeOf(p) : st.size;
  if (st.isDirectory()) fs.rmSync(p, { recursive: true, force: true });
  else fs.unlinkSync(p);
  return { freed: sz, removed: 1 };
}

/** 清掉所有孤立缓存 */
function cleanOrphans(store) {
  const r = { freed: 0, removed: 0 };
  for (const p of orphanCache(store)) {
    try {
      const one = removePath(p);
      r.freed += one.freed;
      r.removed += one.removed;
    } catch (e) {
      // skip single file
    }
  }
  return r;
}

/** 删除 outputs 下修改时间早于 keepDays 天的文件，并回收任务中失效的成片路径 */
function cleanOldOutputs(store, keepDays) {
  const r = { freed: 0, removed: 0 };
  const dir = store.outputDir;
  const cutoff = Date.now() - keepDays * 86400000;
  try {
    if (!fs.existsSync(dir)) return r;
    for (const n of fs.readdirSync(dir)) {
      const p = path.join(dir, n);
      try {
        const st = fs.statSync(p);
        if (st.isDirectory()) continue;
        if (st.mtimeMs < cutoff) {
          const sz = st.size;
          fs.unlinkSync(p);
          r.removed++;
          r.freed += sz;
        }
      } catch (e) {
        // skip single file
      }
    }
    if (r.removed > 0) {
      let changed = false;
      for (const t of store.tasks) {
        if (!t || !Array.isArray(t.outPaths) || t.outPaths.length === 0) continue;
        const alive = [];
        for (const op of t.outPaths) {
          if (fs.existsSync(op)) alive.push(op);
          else changed = true;
        }
        if (alive.length !== t.outPaths.length) t.outPaths = alive;
      }
      if (changed) store.save();
    }
  } catch (e) {
    console.error('[autoclean] clean outputs failed', e.message);
  }
  return r;
}

/** 启动时执行：孤立缓存必清；开启自动清理开关时再清过期导出 */
function runOnStart(store) {
  const total = { freed: 0, removed: 0 };
  try {
    const r1 = cleanOrphans(store);
    total.freed += r1.freed;
    total.removed += r1.removed;
    if (store.settings.autoClean) {
      const r2 = cleanOldOutputs(store, KEEP_DAYS);
      total.freed += r2.freed;
      total.removed += r2.removed;
    }
  } catch (e) {
    // 清理失败不影响启动
  }
  return total;
}

module.exports = { KEEP_DAYS, orphanCache, orphanCacheBytes, cleanOrphans, cleanOldOutputs, runOnStart };