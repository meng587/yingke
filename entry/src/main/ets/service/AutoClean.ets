import { fileIo as fs } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { AppStore } from '../store/AppStore';

export class CleanResult {
  freed: number = 0;
  removed: number = 0;

  add(other: CleanResult): void {
    this.freed += other.freed;
    this.removed += other.removed;
  }
}

/** 自动清理：未被任务引用的下载分片 + 超过保留天数的历史导出 */
export class AutoClean {
  /** outputs 里的历史导出保留天数 */
  static readonly KEEP_DAYS: number = 7;

  /** 下载目录里没有被任何任务引用的临时缓存（.seg / .ts / .tmp） */
  static orphanCache(): string[] {
    const out: string[] = [];
    const dir: string = AppStore.downloadDir();
    if (dir.length === 0) {
      return out;
    }
    try {
      if (!fs.accessSync(dir)) {
        return out;
      }
      const keep: string[] = [];
      for (let i = 0; i < AppStore.tasks.length; i++) {
        const t = AppStore.tasks[i];
        if (t.filePath.length > 0) {
          keep.push(t.filePath);
        }
      }
      const names: string[] = fs.listFileSync(dir);
      for (let i = 0; i < names.length; i++) {
        const n: string = names[i];
        const full: string = dir + '/' + n;
        /* 任务本体及它派生的全部临时轨（.v.ts / .a.ts / .v.mp4 / .a.m4a / *.seg）都保留，
           避免启动清理把未完成任务的分片删掉导致断点失效 */
        let owned: boolean = false;
        for (let k = 0; k < keep.length; k++) {
          if (full === keep[k] || full.startsWith(keep[k] + '.')) {
            owned = true;
            break;
          }
        }
        if (owned) {
          continue;
        }
        const low: string = n.toLowerCase();
        if (low.endsWith('.seg') || low.endsWith('.ts') || low.endsWith('.tmp')) {
          out.push(full);
        }
      }
    } catch (e) {
      // 目录不可读按空处理
    }
    return out;
  }

  static orphanCacheBytes(): number {
    const files: string[] = AutoClean.orphanCache();
    let b: number = 0;
    for (let i = 0; i < files.length; i++) {
      try {
        const st: fs.Stat = fs.statSync(files[i]);
        if (!st.isDirectory()) {
          b += st.size;
        }
      } catch (e) {
        // skip
      }
    }
    return b;
  }

  /** 清掉所有孤立缓存 */
  static cleanOrphans(): CleanResult {
    const r: CleanResult = new CleanResult();
    const files: string[] = AutoClean.orphanCache();
    for (let i = 0; i < files.length; i++) {
      try {
        const st: fs.Stat = fs.statSync(files[i]);
        const sz: number = st.isDirectory() ? 0 : st.size;
        fs.unlinkSync(files[i]);
        r.removed++;
        r.freed += sz;
      } catch (e) {
        // skip single file
      }
    }
    return r;
  }

  private static mtimeMs(st: fs.Stat): number {
    const m: number = st.mtime;
    return m > 100000000000 ? m : m * 1000;
  }

  /** 删除 outputs 下修改时间早于 keepDays 天的文件，并回收任务中失效的成片路径 */
  static cleanOldOutputs(keepDays: number): CleanResult {
    const r: CleanResult = new CleanResult();
    const dir: string = AppStore.outputDir();
    if (dir.length === 0) {
      return r;
    }
    const cutoff: number = Date.now() - keepDays * 86400000;
    try {
      if (!fs.accessSync(dir)) {
        return r;
      }
      const names: string[] = fs.listFileSync(dir);
      for (let i = 0; i < names.length; i++) {
        const p: string = dir + '/' + names[i];
        try {
          const st: fs.Stat = fs.statSync(p);
          if (st.isDirectory()) {
            continue;
          }
          if (AutoClean.mtimeMs(st) < cutoff) {
            const sz: number = st.size;
            fs.unlinkSync(p);
            r.removed++;
            r.freed += sz;
          }
        } catch (e) {
          // skip single file
        }
      }
      if (r.removed > 0) {
        let changed: boolean = false;
        for (let j = 0; j < AppStore.tasks.length; j++) {
          const t = AppStore.tasks[j];
          if (t.outPaths === undefined || t.outPaths.length === 0) {
            continue;
          }
          const alive: string[] = [];
          for (let k = 0; k < t.outPaths.length; k++) {
            const op: string = t.outPaths[k];
            try {
              if (fs.accessSync(op)) {
                alive.push(op);
              } else {
                changed = true;
              }
            } catch (e) {
              changed = true;
            }
          }
          if (alive.length !== t.outPaths.length) {
            t.outPaths = alive;
          }
        }
        if (changed) {
          AppStore.save();
        }
      }
    } catch (e) {
      hilog.error(0x0000, 'shiyi', 'auto clean outputs failed %{public}s', JSON.stringify(e));
    }
    return r;
  }

  /** 启动时执行：孤立缓存必清；开启自动清理开关时再清过期导出 */
  static runOnStart(): CleanResult {
    const total: CleanResult = new CleanResult();
    try {
      const r1: CleanResult = AutoClean.cleanOrphans();
      total.add(r1);
      if (AppStore.settings.autoClean) {
        const r2: CleanResult = AutoClean.cleanOldOutputs(AutoClean.KEEP_DAYS);
        total.add(r2);
        if (r1.removed + r2.removed > 0) {
          hilog.info(0x0000, 'shiyi', 'auto clean removed %{public}d freed %{public}d',
            total.removed, total.freed);
        }
      }
    } catch (e) {
      // 清理失败不影响启动
    }
    return total;
  }
}