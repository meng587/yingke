/** 单个解析策略的本地统计：只存平台、策略名与成败次数/评分，不存链接与 Cookie */
export class StrategyStat {
  platform: string = '';
  strategy: string = '';
  ok: number = 0;
  fail: number = 0;
  score: number = 0;
  msSum: number = 0;
  msCount: number = 0;
}

/**
 * 本地解析策略评分：
 * 成功 +2、失败 -1，按评分从高到低决定同一平台内的尝试顺序。
 * 数据只存在本机偏好设置里，用于自动优化，不做任何上报。
 */
export class StrategyStore {
  private static list: StrategyStat[] = [];

  static load(raw: string): void {
    StrategyStore.list = [];
    try {
      if (raw === undefined || raw === null || raw.length <= 2) {
        return;
      }
      const arr: StrategyStat[] = JSON.parse(raw) as StrategyStat[];
      if (arr === null || arr === undefined) {
        return;
      }
      for (let i = 0; i < arr.length; i++) {
        const a: StrategyStat = arr[i];
        if (a === null || a === undefined || a.platform === undefined || a.strategy === undefined) {
          continue;
        }
        const st: StrategyStat = new StrategyStat();
        st.platform = a.platform;
        st.strategy = a.strategy;
        st.ok = a.ok !== undefined && a.ok !== null ? a.ok : 0;
        st.fail = a.fail !== undefined && a.fail !== null ? a.fail : 0;
        st.score = a.score !== undefined && a.score !== null ? a.score : 0;
        st.msSum = a.msSum !== undefined && a.msSum !== null ? a.msSum : 0;
        st.msCount = a.msCount !== undefined && a.msCount !== null ? a.msCount : 0;
        StrategyStore.list.push(st);
      }
    } catch (e) {
      StrategyStore.list = [];
    }
  }

  static dump(): string {
    return JSON.stringify(StrategyStore.list);
  }

  private static find(platform: string, strategy: string): StrategyStat {
    for (let i = 0; i < StrategyStore.list.length; i++) {
      const st: StrategyStat = StrategyStore.list[i];
      if (st.platform === platform && st.strategy === strategy) {
        return st;
      }
    }
    const n: StrategyStat = new StrategyStat();
    n.platform = platform;
    n.strategy = strategy;
    StrategyStore.list.push(n);
    return n;
  }

  /** 记录一次策略尝试结果；只做轻量统计，不存任何用户内容 */
  static record(platform: string, strategy: string, ok: boolean, ms: number = 0): void {
    if (platform.length === 0 || strategy.length === 0) {
      return;
    }
    const st: StrategyStat = StrategyStore.find(platform, strategy);
    if (ok) {
      st.ok++;
      st.score = Math.min(8, st.score + 2);
      if (ms > 0) {
        st.msSum += ms;
        st.msCount++;
      }
    } else {
      st.fail++;
      st.score = Math.max(-4, st.score - 1);
    }
  }

  static avgMs(platform: string, strategy: string): number {
    for (let i = 0; i < StrategyStore.list.length; i++) {
      const st: StrategyStat = StrategyStore.list[i];
      if (st.platform === platform && st.strategy === strategy && st.msCount > 0) {
        return Math.round(st.msSum / st.msCount);
      }
    }
    return 0;
  }

  /** 质量面板：每个平台的成功/失败/平均耗时明细 */
  static detailLines(keys: string[], names: string[]): string[] {
    const out: string[] = [];
    for (let i = 0; i < keys.length; i++) {
      const parts: string[] = [];
      for (let j = 0; j < StrategyStore.list.length; j++) {
        const st: StrategyStat = StrategyStore.list[j];
        if (st.platform !== keys[i]) {
          continue;
        }
        let one: string = StrategyStore.label(st.strategy) + ' 成' + st.ok + '/败' + st.fail;
        if (st.msCount > 0) {
          one += ' ' + (Math.round(st.msSum / st.msCount / 100) / 10) + 's';
        }
        parts.push(one);
      }
      if (parts.length > 0) {
        out.push(names[i] + '：' + parts.join(' · '));
      }
    }
    return out;
  }

  static score(platform: string, strategy: string): number {
    for (let i = 0; i < StrategyStore.list.length; i++) {
      const st: StrategyStat = StrategyStore.list[i];
      if (st.platform === platform && st.strategy === strategy) {
        return st.score;
      }
    }
    return 0;
  }

  private static attempts(platform: string, strategy: string): number {
    for (let i = 0; i < StrategyStore.list.length; i++) {
      const st: StrategyStat = StrategyStore.list[i];
      if (st.platform === platform && st.strategy === strategy) {
        return st.ok + st.fail;
      }
    }
    return 0;
  }

  /** a 是否应排在 b 前面：已有记录的策略优先（先试过再换路），再按评分高到低 */
  private static before(platform: string, a: string, b: string): boolean {
    const ta: number = StrategyStore.attempts(platform, a);
    const tb: number = StrategyStore.attempts(platform, b);
    if (ta > 0 && tb === 0) {
      return true;
    }
    if (ta === 0 && tb > 0) {
      return false;
    }
    return StrategyStore.score(platform, a) > StrategyStore.score(platform, b);
  }

  /** 按本地评分重排候选策略；只有严格更优才前移，同分或都没试过保持默认顺序 */
  static rank(platform: string, strategies: string[]): string[] {
    const out: string[] = strategies.slice(0);
    for (let i = 1; i < out.length; i++) {
      const cur: string = out[i];
      let j: number = i - 1;
      while (j >= 0 && StrategyStore.before(platform, cur, out[j])) {
        out[j + 1] = out[j];
        j--;
      }
      out[j + 1] = cur;
    }
    return out;
  }

  /** 策略中文名，用于界面展示 */
  static label(strategy: string): string {
    if (strategy === 'custom') {
      return '自建接口';
    }
    if (strategy === 'native') {
      return '内置接口';
    }
    if (strategy === 'detail') {
      return '详情接口';
    }
    if (strategy === 'page') {
      return '页面取数';
    }
    if (strategy === 'web') {
      return '浏览器兜底';
    }
    return strategy;
  }

  /** 返回某平台当前策略摘要，例如「详情接口 +2 / 浏览器兜底 -1」 */
  static summary(platform: string): string {
    const parts: string[] = [];
    for (let i = 0; i < StrategyStore.list.length; i++) {
      const st: StrategyStat = StrategyStore.list[i];
      if (st.platform !== platform) {
        continue;
      }
      const sign: string = st.score > 0 ? '+' : '';
      parts.push(StrategyStore.label(st.strategy) + ' ' + sign + st.score);
    }
    return parts.join(' · ');
  }

  static totalAttempts(): number {
    let n: number = 0;
    for (let i = 0; i < StrategyStore.list.length; i++) {
      n += StrategyStore.list[i].ok + StrategyStore.list[i].fail;
    }
    return n;
  }

  static reset(): void {
    StrategyStore.list = [];
  }

  /** 只清理指定平台的历史评分（用于纠正早期错误策略排序导致的脏数据） */
  static resetPlatform(platform: string): void {
    const keep: StrategyStat[] = [];
    for (let i = 0; i < StrategyStore.list.length; i++) {
      if (StrategyStore.list[i].platform !== platform) {
        keep.push(StrategyStore.list[i]);
      }
    }
    StrategyStore.list = keep;
  }
}