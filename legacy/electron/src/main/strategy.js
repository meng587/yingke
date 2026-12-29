'use strict';
/**
 * 本地解析策略评分：成功 +2、失败 -1，按评分从高到低决定同一平台内的尝试顺序。
 * 数据只存在本机 store.json，用于自动优化，不做任何上报。
 * 对应鸿蒙版 service/StrategyStore.ets
 */
const LABELS = {
  custom: '自建接口',
  native: '内置接口',
  detail: '详情接口',
  page: '页面取数',
  web: '浏览器兜底'
};

class StrategyStore {
  constructor() {
    this.list = [];
  }

  load(arr) {
    this.list = [];
    if (!Array.isArray(arr)) return;
    for (const a of arr) {
      if (!a || typeof a.platform !== 'string' || typeof a.strategy !== 'string') continue;
      this.list.push({
        platform: a.platform,
        strategy: a.strategy,
        ok: Number(a.ok) || 0,
        fail: Number(a.fail) || 0,
        score: Number(a.score) || 0,
        msSum: Number(a.msSum) || 0,
        msCount: Number(a.msCount) || 0
      });
    }
  }

  dump() {
    return this.list.map((s) => ({ platform: s.platform, strategy: s.strategy, ok: s.ok, fail: s.fail, score: s.score, msSum: s.msSum, msCount: s.msCount }));
  }

  find(platform, strategy) {
    for (const st of this.list) {
      if (st.platform === platform && st.strategy === strategy) return st;
    }
    const n = { platform, strategy, ok: 0, fail: 0, score: 0, msSum: 0, msCount: 0 };
    this.list.push(n);
    return n;
  }

  /** 记录一次策略尝试结果；只做轻量统计，不存任何用户内容 */
  record(platform, strategy, ok, ms) {
    if (!platform || !strategy) return;
    const st = this.find(platform, strategy);
    if (ok) {
      st.ok++;
      st.score = Math.min(8, st.score + 2);
      const useMs = Number(ms) || 0;
      if (useMs > 0) {
        st.msSum += useMs;
        st.msCount++;
      }
    } else {
      st.fail++;
      st.score = Math.max(-4, st.score - 1);
    }
  }

  avgMs(platform, strategy) {
    const st = this.list.find((s) => s.platform === platform && s.strategy === strategy);
    if (!st || !st.msCount) return 0;
    return Math.round(st.msSum / st.msCount);
  }

  /** 质量面板：每个平台的成功/失败/平均耗时明细 */
  detailLines(keys, names) {
    const out = [];
    for (let i = 0; i < keys.length; i++) {
      const parts = [];
      for (const st of this.list) {
        if (st.platform !== keys[i]) continue;
        let one = this.label(st.strategy) + ' 成' + st.ok + '/败' + st.fail;
        if (st.msCount > 0) one += ' ' + (Math.round(st.msSum / st.msCount / 100) / 10) + 's';
        parts.push(one);
      }
      if (parts.length > 0) out.push(names[i] + '：' + parts.join(' · '));
    }
    return out;
  }

  score(platform, strategy) {
    const st = this.list.find((s) => s.platform === platform && s.strategy === strategy);
    return st ? st.score : 0;
  }

  attempts(platform, strategy) {
    const st = this.list.find((s) => s.platform === platform && s.strategy === strategy);
    return st ? st.ok + st.fail : 0;
  }

  /** a 是否应排在 b 前面：已有记录的策略优先（先试过再换路），再按评分高到低 */
  before(platform, a, b) {
    const ta = this.attempts(platform, a);
    const tb = this.attempts(platform, b);
    if (ta > 0 && tb === 0) return true;
    if (ta === 0 && tb > 0) return false;
    return this.score(platform, a) > this.score(platform, b);
  }

  /** 按本地评分重排候选策略；只有严格更优才前移，同分或都没试过保持默认顺序 */
  rank(platform, strategies) {
    const out = strategies.slice();
    for (let i = 1; i < out.length; i++) {
      const cur = out[i];
      let j = i - 1;
      while (j >= 0 && this.before(platform, cur, out[j])) {
        out[j + 1] = out[j];
        j--;
      }
      out[j + 1] = cur;
    }
    return out;
  }

  label(strategy) {
    return LABELS[strategy] || strategy;
  }

  /** 返回某平台当前策略摘要，例如「详情接口 +2 / 浏览器兜底 -1」 */
  summary(platform) {
    const parts = [];
    for (const st of this.list) {
      if (st.platform !== platform) continue;
      const sign = st.score > 0 ? '+' : '';
      parts.push(this.label(st.strategy) + ' ' + sign + st.score);
    }
    return parts.join(' · ');
  }

  /** 所有平台摘要，给「我的 → 解析自动优化」弹窗展示 */
  detailText() {
    if (this.list.length === 0) return '';
    const keys = ['douyin', 'xhs', 'kuaishou', 'weibo', 'xigua', 'bilibili', 'youtube',
      'toutiao', 'twitter', 'tumblr', 'csdn', 'acfun'];
    const names = ['抖音', '小红书', '快手', '微博', '西瓜', 'B站', 'YouTube',
      '头条', '推特', 'Tumblr', 'CSDN', 'AcFun'];
    const known = new Set(keys);
    const lines = this.detailLines(keys, names);
    for (const pf of new Set(this.list.map((x) => x.platform))) {
      if (known.has(pf)) continue;
      const parts = [];
      for (const st of this.list) {
        if (st.platform !== pf) continue;
        let one = this.label(st.strategy) + ' 成' + st.ok + '/败' + st.fail;
        if (st.msCount > 0) one += ' ' + (Math.round(st.msSum / st.msCount / 100) / 10) + 's';
        parts.push(one);
      }
      if (parts.length) lines.push(pf + '：' + parts.join(' · '));
    }
    return lines.join('\n');
  }

  totalAttempts() {
    let n = 0;
    for (const st of this.list) n += st.ok + st.fail;
    return n;
  }

  reset() {
    this.list = [];
  }

  resetPlatform(platform) {
    this.list = this.list.filter((s) => s.platform !== platform);
  }
}

module.exports = { StrategyStore };