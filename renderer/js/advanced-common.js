/* 批量处理 / 音频增强 / 字幕烧录 · 公共页头与字幕样式记忆（桌面端） */
(function () {
  const YK = window.YK;

  function head(title, sub, actions) {
    const meta = {
      '批量处理': { group: '批量与音频', icon: 'batch', badge: '多选排队 · 断点续跑' },
      '音频增强': { group: '批量与音频', icon: 'audio', badge: '响度 / 降噪' },
      '字幕烧录': { group: '批量与音频', icon: 'subtitle', badge: '实时预览 · 样式可调' }
    }[title] || { group: '批量与音频', icon: 'batch', badge: '' };
    return YK.toolHead({ group: meta.group, icon: meta.icon, badge: meta.badge, title: title, sub: sub, actions: actions || '' });
  }
  function nameOf(p) {
    return window.api.basename(p).replace(/\.[^.]+$/, '');
  }
  function esc(s) { return YK.esc(String(s == null ? '' : s)); }

  /* ==================== 字幕样式记忆（与鸿蒙端/安卓端同一口径） ==================== */
  /* 字号以 1080P 为基准 12..48（默认 24）；位置用字幕中心占画面高度的比例（默认 0.90 即「下」） */
  const ST = { loaded: false, font: 24, ratio: 0.90 };
  function ratioOfPos(v) { return v === 0 ? 0.10 : (v === 1 ? 0.50 : 0.90); }
  function posOfRatio(r) {
    if (Math.abs(r - 0.10) < 0.01) return 0;
    if (Math.abs(r - 0.50) < 0.01) return 1;
    if (Math.abs(r - 0.90) < 0.01) return 2;
    return -1;
  }
  function ratioLabel(r) {
    const p = posOfRatio(r);
    if (p === 0) return '上';
    if (p === 1) return '中';
    if (p === 2) return '下';
    return '自定义 ' + Math.round(r * 100) + '%';
  }
  function subStyleHint() {
    return '字号 ' + Math.round(ST.font) + ' · 位置 ' + ratioLabel(ST.ratio) + '（去「字幕烧录」页可调）';
  }
  async function ensureSubStyle() {
    if (ST.loaded) return;
    ST.loaded = true;
    try {
      const s = await window.api.invoke('settings:get');
      const f = Number(s && s.subFont);
      const r = Number(s && s.subRatio);
      if (f >= 12 && f <= 48) ST.font = Math.round(f);
      if (r > 0.03 && r < 0.99) ST.ratio = r;
    } catch (e) { /* ignore */ }
  }
  function saveSubStyle() {
    try {
      window.api.invoke('settings:set', { subFont: Math.round(ST.font), subRatio: ST.ratio }).catch(() => {});
    } catch (e) { /* ignore */ }
  }
  function fmtOffsetMs(ms) { return (ms > 0 ? '+' : '') + (ms / 1000).toFixed(1) + 's'; }
  /** 按毫秒偏移生成烧录/导出用字幕列表，过滤文本为空或偏移后时间无效的条目 */
  function shiftCueList(list, offsetMs) {
    const out = [];
    const off = Number(offsetMs) || 0;
    for (const c of (Array.isArray(list) ? list : [])) {
      if (!c) continue;
      const t0Ms = Math.max(0, Math.round(Number(c.t0Ms) + off));
      const t1Ms = Math.max(0, Math.round(Number(c.t1Ms) + off));
      const text = String(c.text == null ? '' : c.text).replace(/\r/g, '').trim();
      if (text && t1Ms > t0Ms) out.push({ t0Ms, t1Ms, text });
    }
    return out;
  }
  YK.adv = {
    head, nameOf, esc: YK.esc, ST, ratioOfPos, posOfRatio, ratioLabel,
    subStyleHint, ensureSubStyle, saveSubStyle, fmtOffsetMs, shiftCueList
  };
})();
