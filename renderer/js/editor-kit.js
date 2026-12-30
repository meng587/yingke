/* 剪辑器公共纯计算与样式工具：无 DOM / 无闭包状态，供 editor.js 与离线单测复用 */
(function () {
  const YK = window.YK;
  const FILTERS = [
    ['original', '原画'], ['warm', '暖阳'], ['cool', '冷调'], ['vivid', '鲜明'], ['retro', '复古'],
    ['fresh', '清透'], ['sunset', '日落'], ['night', '夜色'], ['matte', '雾面'], ['jelly', '果冻']
  ];
  const EMOJIS = ['⭐', '❤️', '🔥', '😂', '👍', '🎉', '✨', '💡', '📍', '🎵', '🌸', '👑'];
  const COLORS = ['#FFFFFF', '#FFD84D', '#FF5A5A', '#FF9F43', '#2ED3A0', '#78A5FF', '#FF7EB6', '#111111'];

  function totalSegDur(segs) {
    return (segs || []).reduce((a, s) => a + Math.max(0, s.e - s.s), 0);
  }
  function totalGapSec(segs) {
    return (segs || []).reduce((a, s, i) => a + (i > 0 ? Math.max(0, s.gapBeforeMs || 0) / 1000 : 0), 0);
  }
  function outDurSec(st) {
    const sp = Number(st && st.speed) || 1;
    return totalSegDur(st && st.segs) / sp + totalGapSec(st && st.segs);
  }
  function canOrigDirect(st) {
    if (!st || !st.info) return false;
    return st.segs.length === 1 && st.segs[0].s <= 0.02 && st.segs[0].e >= (st.info.duration || 0) - 0.05
      && st.speed === 1 && !st.cropRatio && !st.rotate && !st.mirror
      && st.filterKey === 'original' && st.texts.length === 0
      && !st.brightness && !st.contrast && !st.saturation
      && !st.pips.length && !st.bgmPath && !st.muted && Math.abs(st.volume - 1) < 0.01
      && st.resolution === 'source' && !st.fps;
  }
  function estSizeMB(st) {
    const dur = outDurSec(st);
    const h = st.resolution === 'source'
      ? ((st.info && (st.info.displayHeight || st.info.height)) || 1080)
      : (Number(st.resolution) || 1080);
    const base = st.bitrate === 'low' ? 2.2 : (st.bitrate === 'high' ? 9.0 : 4.8);
    const ratio = Math.pow(h / 1080, 2);
    const fps = st.fps > 0 ? st.fps : ((st.info && st.info.fps) || 30);
    const fr = Math.max(0.4, Math.min(2.2, fps / 30));
    const mbps = base * Math.max(0.15, ratio) * fr + 0.192;
    return Math.max(0.1, mbps * dur / 8);
  }
  function filterCss(st) {
    const k = Math.max(0, Math.min(100, Number(st.filterStrength) || 0)) / 100;
    const f = [];
    if (k > 0 && st.filterKey !== 'original') {
      if (st.filterKey === 'warm') f.push('sepia(' + (0.22 * k).toFixed(3) + ')', 'saturate(' + (1 + 0.18 * k).toFixed(3) + ')', 'contrast(' + (1 + 0.06 * k).toFixed(3) + ')', 'brightness(' + (1 + 0.02 * k).toFixed(3) + ')');
      else if (st.filterKey === 'cool') f.push('saturate(' + (1 + 0.06 * k).toFixed(3) + ')', 'contrast(' + (1 + 0.05 * k).toFixed(3) + ')', 'hue-rotate(' + (-10 * k).toFixed(1) + 'deg)', 'brightness(' + (1 + 0.01 * k).toFixed(3) + ')');
      else if (st.filterKey === 'vivid') f.push('saturate(' + (1 + 0.35 * k).toFixed(3) + ')', 'contrast(' + (1 + 0.12 * k).toFixed(3) + ')', 'brightness(' + (1 + 0.01 * k).toFixed(3) + ')');
      else if (st.filterKey === 'retro') f.push('sepia(' + (0.38 * k).toFixed(3) + ')', 'saturate(' + (1 - 0.22 * k).toFixed(3) + ')', 'contrast(' + (1 - 0.05 * k).toFixed(3) + ')');
      else if (st.filterKey === 'fresh') f.push('brightness(' + (1 + 0.04 * k).toFixed(3) + ')', 'contrast(' + (1 + 0.04 * k).toFixed(3) + ')', 'saturate(' + (1 + 0.1 * k).toFixed(3) + ')');
      else if (st.filterKey === 'sunset') f.push('sepia(' + (0.34 * k).toFixed(3) + ')', 'saturate(' + (1 + 0.2 * k).toFixed(3) + ')', 'hue-rotate(' + (-12 * k).toFixed(1) + 'deg)');
      else if (st.filterKey === 'night') f.push('brightness(' + (1 - 0.07 * k).toFixed(3) + ')', 'contrast(' + (1 + 0.1 * k).toFixed(3) + ')', 'saturate(' + (1 + 0.08 * k).toFixed(3) + ')', 'hue-rotate(' + (10 * k).toFixed(1) + 'deg)');
      else if (st.filterKey === 'matte') f.push('contrast(' + (1 - 0.05 * k).toFixed(3) + ')', 'saturate(' + (1 - 0.15 * k).toFixed(3) + ')', 'brightness(' + (1 + 0.04 * k).toFixed(3) + ')');
      else if (st.filterKey === 'jelly') f.push('saturate(' + (1 + 0.5 * k).toFixed(3) + ')', 'contrast(' + (1 + 0.08 * k).toFixed(3) + ')', 'brightness(' + (1 + 0.02 * k).toFixed(3) + ')');
    }
    if (st.brightness) f.push('brightness(' + (1 + st.brightness / 100).toFixed(3) + ')');
    if (st.contrast) f.push('contrast(' + (1 + st.contrast / 100).toFixed(3) + ')');
    if (st.saturation) f.push('saturate(' + Math.max(0, 1 + st.saturation / 100).toFixed(3) + ')');
    return f.length ? f.join(' ') : 'none';
  }
  function clampRate(r) { return Math.max(0.25, Math.min(4, r)); }
  function mapSrcSecToOut(segs, speed, t) {
    const list = segs || [];
    const sp = Number(speed) || 1;
    const tt = Math.max(0, Number(t) || 0);
    const total = Math.max(0, outDurSec({ segs: list, speed: sp }));
    if (!list.length) return Math.min(total, tt);
    if (tt < list[0].s) return 0;
    let acc = 0;
    for (let i = 0; i < list.length; i++) {
      const seg = list[i];
      if (i > 0) acc += Math.max(0, Number(seg.gapBeforeMs) || 0) / 1000;
      if (tt <= seg.e + 1e-4) {
        const local = Math.max(0, Math.min(seg.e - seg.s, Math.max(0, tt - seg.s)));
        return Math.min(total, acc + local / sp);
      }
      acc += Math.max(0, seg.e - seg.s) / sp;
    }
    return total;
  }
  function srcTimeToOutput(segs, speed, srcT) {
    const list = segs || [];
    const sp = Number(speed) || 1;
    let acc = 0;
    for (let i = 0; i < list.length; i++) {
      const seg = list[i];
      if (i > 0) acc += Math.max(0, seg.gapBeforeMs || 0) / 1000;
      if (srcT >= seg.s - 0.001 && srcT <= seg.e + 0.001) {
        return acc + Math.max(0, Math.min(seg.e - seg.s, srcT - seg.s)) / sp;
      }
      acc += Math.max(0, seg.e - seg.s) / sp;
    }
    return acc;
  }
  function outputTimeOf(segs, speed, srcTime) {
    const list = segs || [];
    const sp = Number(speed) || 1;
    let acc = 0;
    for (let i = 0; i < list.length; i++) {
      const seg = list[i];
      if (i > 0) acc += (seg.gapBeforeMs || 0) / 1000;
      if (srcTime >= seg.s && srcTime <= seg.e) return acc + (srcTime - seg.s) / sp;
      acc += (seg.e - seg.s) / sp;
    }
    return acc;
  }
  function pipHFrac(info, pp, sc) {
    const asp = pp && pp.aspect ? pp.aspect : (16 / 9);
    if (info && info.displayWidth && info.displayHeight) return sc * (info.displayWidth / info.displayHeight) / asp;
    return sc;
  }
  YK.editorKit = {
    FILTERS, EMOJIS, COLORS,
    totalSegDur, totalGapSec, outDurSec, canOrigDirect, estSizeMB,
    filterCss, clampRate, mapSrcSecToOut, srcTimeToOutput, outputTimeOf, pipHFrac
  };
})();
