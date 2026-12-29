/* 视频剪辑（对应 Editor.ets 核心能力：分段剪切 / 变速 / 滤镜 / 画幅 / 旋转镜像 / 文本贴纸 / 配乐 / 画中画 / 导出） */
(function () {
  const YK = window.YK;
  const FILTERS = [
    ['original', '原画'], ['warm', '暖阳'], ['cool', '冷调'], ['vivid', '鲜明'], ['retro', '复古'],
    ['fresh', '清透'], ['sunset', '日落'], ['night', '夜色'], ['matte', '雾面'], ['jelly', '果冻']
  ];
  const EMOJIS = ['⭐', '❤️', '🔥', '😂', '👍', '🎉', '✨', '💡', '📍', '🎵', '🌸', '👑'];
  const COLORS = ['#FFFFFF', '#FFD84D', '#FF5A5A', '#FF9F43', '#2ED3A0', '#78A5FF', '#FF7EB6', '#111111'];
  /** 上次用过的文字样式：新增文字时沿用（对应鸿蒙 1.0.10 lastTxt*） */
  let lastTxtStyle = { outline: true, bgOn: false };
  let fullUiTimer = 0;
  let fullListenBound = false;
  let editorKeysBound = false;
  let draftTimer = 0;
  let lastDraftSnap = '';
  let leavePromptBusy = false;
  const segThumbCache = new Map();
  const DRAFT_KEY = 'yk.editorDraft.v1';

  const E = {
    path: '', info: null, segs: [], sel: -1, activeSeg: 0, curTime: 0, playing: false,
    cropRatio: '', rotate: 0, mirror: false, speed: 1, muted: false, volume: 1,
    bgmPath: '', bgmName: '', bgmVol: 0.25, bgmInfo: null, bgmFadeIn: 1, bgmFadeOut: 1, bgmDuck: true,
    filterKey: 'original', filterStrength: 100,
    brightness: 0, contrast: 0, saturation: 0,
    texts: [], selText: -1, textSeq: 1,
    pips: [], selPip: -1, pipPickSeq: 1,
    tab: 'edit', resolution: 'source', fps: 0, bitrate: 'mid', allowUpscale: false, origDirect: false, name: '',
    timelineZoom: 1, full: false,
    busy: false, jobId: '', pct: 0, msg: '', msgType: '', result: '', resultState: '',
    undoStack: [], redoStack: [], audioBusy: false
  };

  function totalSegDur() { return E.segs.reduce((a, s) => a + Math.max(0, s.e - s.s), 0); }
  function totalGapSec() { return E.segs.reduce((a, s, i) => a + (i > 0 ? Math.max(0, s.gapBeforeMs || 0) / 1000 : 0), 0); }
  function outDurSec() { return totalSegDur() / E.speed + totalGapSec(); }
  function canOrigDirect() {
    if (!E.info) return false;
    return E.segs.length === 1 && E.segs[0].s <= 0.02 && E.segs[0].e >= (E.info.duration || 0) - 0.05
      && E.speed === 1 && !E.cropRatio && !E.rotate && !E.mirror
      && E.filterKey === 'original' && E.texts.length === 0
      && !E.brightness && !E.contrast && !E.saturation
      && !E.pips.length && !E.bgmPath && !E.muted && Math.abs(E.volume - 1) < 0.01
      && E.resolution === 'source' && !E.fps;
  }
  function estSizeMB() {
    const dur = outDurSec();
    const h = E.resolution === 'source'
      ? ((E.info && (E.info.displayHeight || E.info.height)) || 1080)
      : (Number(E.resolution) || 1080);
    const base = E.bitrate === 'low' ? 2.2 : (E.bitrate === 'high' ? 9.0 : 4.8);
    const ratio = Math.pow(h / 1080, 2);
    const fps = E.fps > 0 ? E.fps : ((E.info && E.info.fps) || 30);
    const fr = Math.max(0.4, Math.min(2.2, fps / 30));
    const mbps = base * Math.max(0.15, ratio) * fr + 0.192;
    return Math.max(0.1, mbps * dur / 8);
  }
  function fmt(sec) { return YK.fmtDur(sec); }
  function cssFilter() {
    const k = Math.max(0, Math.min(100, Number(E.filterStrength) || 0)) / 100;
    const f = [];
    if (k > 0 && E.filterKey !== 'original') {
      if (E.filterKey === 'warm') f.push('sepia(' + (0.22 * k).toFixed(3) + ')', 'saturate(' + (1 + 0.18 * k).toFixed(3) + ')', 'contrast(' + (1 + 0.06 * k).toFixed(3) + ')', 'brightness(' + (1 + 0.02 * k).toFixed(3) + ')');
      else if (E.filterKey === 'cool') f.push('saturate(' + (1 + 0.06 * k).toFixed(3) + ')', 'contrast(' + (1 + 0.05 * k).toFixed(3) + ')', 'hue-rotate(' + (-10 * k).toFixed(1) + 'deg)', 'brightness(' + (1 + 0.01 * k).toFixed(3) + ')');
      else if (E.filterKey === 'vivid') f.push('saturate(' + (1 + 0.35 * k).toFixed(3) + ')', 'contrast(' + (1 + 0.12 * k).toFixed(3) + ')', 'brightness(' + (1 + 0.01 * k).toFixed(3) + ')');
      else if (E.filterKey === 'retro') f.push('sepia(' + (0.38 * k).toFixed(3) + ')', 'saturate(' + (1 - 0.22 * k).toFixed(3) + ')', 'contrast(' + (1 - 0.05 * k).toFixed(3) + ')');
      else if (E.filterKey === 'fresh') f.push('brightness(' + (1 + 0.04 * k).toFixed(3) + ')', 'contrast(' + (1 + 0.04 * k).toFixed(3) + ')', 'saturate(' + (1 + 0.1 * k).toFixed(3) + ')');
      else if (E.filterKey === 'sunset') f.push('sepia(' + (0.34 * k).toFixed(3) + ')', 'saturate(' + (1 + 0.2 * k).toFixed(3) + ')', 'hue-rotate(' + (-12 * k).toFixed(1) + 'deg)');
      else if (E.filterKey === 'night') f.push('brightness(' + (1 - 0.07 * k).toFixed(3) + ')', 'contrast(' + (1 + 0.1 * k).toFixed(3) + ')', 'saturate(' + (1 + 0.08 * k).toFixed(3) + ')', 'hue-rotate(' + (10 * k).toFixed(1) + 'deg)');
      else if (E.filterKey === 'matte') f.push('contrast(' + (1 - 0.05 * k).toFixed(3) + ')', 'saturate(' + (1 - 0.15 * k).toFixed(3) + ')', 'brightness(' + (1 + 0.04 * k).toFixed(3) + ')');
      else if (E.filterKey === 'jelly') f.push('saturate(' + (1 + 0.5 * k).toFixed(3) + ')', 'contrast(' + (1 + 0.08 * k).toFixed(3) + ')', 'brightness(' + (1 + 0.02 * k).toFixed(3) + ')');
    }
    if (E.brightness) f.push('brightness(' + (1 + E.brightness / 100).toFixed(3) + ')');
    if (E.contrast) f.push('contrast(' + (1 + E.contrast / 100).toFixed(3) + ')');
    if (E.saturation) f.push('saturate(' + Math.max(0, 1 + E.saturation / 100).toFixed(3) + ')');
    return f.length ? f.join(' ') : 'none';
  }
  function applyPreviewVisual() {
    const stage = YK.$('#edStage');
    const v = video();
    if (!v || !stage || !E.info) return;
    const rot = ((Number(E.rotate) || 0) % 360 + 360) % 360;
    v.style.filter = cssFilter();
    v.style.transform = 'translate(-50%, -50%) rotate(' + rot + 'deg)' + (E.mirror ? ' scaleX(-1)' : '');
    let sw = E.info.displayWidth || E.info.width || 16;
    let sh = E.info.displayHeight || E.info.height || 9;
    let rw = sw, rh = sh;
    if (E.cropRatio) {
      const pr = String(E.cropRatio).split(':');
      rw = Number(pr[0]) || 1; rh = Number(pr[1]) || 1;
    }
    if (rot === 90 || rot === 270) { const t = rw; rw = rh; rh = t; }
    const ar = Math.max(0.2, Math.min(5, rw / rh));
    stage.style.setProperty('--ed-ar', ar.toFixed(4));
    if (rot === 90 || rot === 270) {
      v.style.width = 'calc(100% / ' + ar.toFixed(4) + ')';
      v.style.height = 'calc(100% * ' + ar.toFixed(4) + ')';
    } else {
      v.style.width = '100%';
      v.style.height = '100%';
    }
    const hud = YK.$('#edHud');
    if (hud) {
      const bits = [];
      bits.push((E.info.displayWidth || E.info.width || '') + '×' + (E.info.displayHeight || E.info.height || ''));
      if (E.cropRatio) bits.push('画幅 ' + E.cropRatio);
      if (E.filterKey !== 'original' && E.filterStrength > 0) bits.push(FILTERS.find((x) => x[0] === E.filterKey)[1] + ' ' + E.filterStrength + '%');
      if (E.brightness || E.contrast || E.saturation) bits.push('已调色');
      if (rot) bits.push('旋转 ' + rot + '°');
      if (E.mirror) bits.push('镜像');
      hud.innerHTML = bits.map((b) => '<span>' + YK.esc(String(b)) + '</span>').join('');
    }
  }

  /* ---------- 撤销 / 重做（覆盖片段、画面、文字、配乐、画中画与导出参数） ---------- */
  function editSnap() {
    return JSON.stringify({
      segs: E.segs, sel: E.sel, activeSeg: E.activeSeg,
      cropRatio: E.cropRatio, rotate: E.rotate, mirror: E.mirror, speed: E.speed,
      muted: E.muted, volume: E.volume,
      bgmPath: E.bgmPath, bgmName: E.bgmName, bgmVol: E.bgmVol, bgmInfo: E.bgmInfo,
      bgmFadeIn: E.bgmFadeIn, bgmFadeOut: E.bgmFadeOut, bgmDuck: E.bgmDuck,
      filterKey: E.filterKey, filterStrength: E.filterStrength,
      brightness: E.brightness, contrast: E.contrast, saturation: E.saturation,
      texts: E.texts, selText: E.selText, textSeq: E.textSeq,
      pips: E.pips, selPip: E.selPip, pipPickSeq: E.pipPickSeq,
      resolution: E.resolution, fps: E.fps, bitrate: E.bitrate,
      allowUpscale: E.allowUpscale, origDirect: E.origDirect, name: E.name
    });
  }
  function invalidateResult() {
    if (!E.result && !E.msg && !E.resultState) return;
    E.result = ''; E.resultState = ''; E.msg = ''; E.msgType = '';
    const slot = YK.$('#edResSlot'); if (slot) slot.innerHTML = '';
  }
  function updateUndoButtons() {
    const u = YK.$('#edUndo'), r = YK.$('#edRedo');
    if (u) u.disabled = !!E.busy || !E.undoStack.length;
    if (r) r.disabled = !!E.busy || !E.redoStack.length;
  }
  function syncBusyUi() {
    ['edDelSeg', 'edCopySeg', 'edKeepSeg', 'edMoveL', 'edMoveR', 'edTrimStart', 'edTrimEnd', 'edResetSeg', 'edSplit'].forEach((id) => {
      const b = YK.$('#' + id); if (b) b.disabled = !!E.busy;
    });
    updateUndoButtons();
  }
  function pushUndo() {
    invalidateResult();
    E.undoStack.push(editSnap());
    if (E.undoStack.length > 40) E.undoStack.shift();
    E.redoStack = [];
    updateUndoButtons();
  }
  function applyEditSnap(raw) {
    let d = null;
    try { d = JSON.parse(raw); } catch (e) { return; }
    if (!d) return;
    const keys = ['segs', 'sel', 'activeSeg', 'cropRatio', 'rotate', 'mirror', 'speed', 'muted', 'volume',
      'bgmPath', 'bgmName', 'bgmVol', 'bgmInfo', 'bgmFadeIn', 'bgmFadeOut', 'bgmDuck',
      'filterKey', 'filterStrength', 'brightness', 'contrast', 'saturation',
      'texts', 'selText', 'textSeq', 'pips', 'selPip', 'pipPickSeq',
      'resolution', 'fps', 'bitrate', 'allowUpscale', 'origDirect', 'name'];
    keys.forEach((k) => { if (d[k] !== undefined) E[k] = d[k]; });
    if (!Array.isArray(E.segs) || !E.segs.length) E.segs = [{ id: 's1', s: 0, e: (E.info && E.info.duration) || 0 }];
    if (!Array.isArray(E.texts)) E.texts = [];
    if (!Array.isArray(E.pips)) E.pips = [];
    fixSel();
    if (E.selText >= E.texts.length) E.selText = E.texts.length - 1;
    if (E.selPip >= E.pips.length) E.selPip = E.pips.length - 1;
    const v = video();
    if (v) { v.playbackRate = clampRate(E.speed); v.volume = E.muted ? 0 : Math.min(1, E.volume || 1); }
    syncBgmSource();
    updateTimeLabel();
    updateTimeline();
    renderPanel();
    renderOverlay();
    updateOverlayVisibility();
    syncBgmPlayback();
  }
  function undoEdit() {
    if (E.busy || !E.undoStack.length) return;
    E.redoStack.push(editSnap());
    applyEditSnap(E.undoStack.pop());
  }
  function redoEdit() {
    if (E.busy || !E.redoStack.length) return;
    E.undoStack.push(editSnap());
    applyEditSnap(E.redoStack.pop());
  }
  /** 滑块 / 文本框：一次连续操作只记一条撤销 */
  function undoableInput(el) {
    if (!el) return;
    let armed = true;
    const orig = el.oninput;
    el.oninput = (ev) => {
      if (armed) { armed = false; pushUndo(); }
      if (orig) orig.call(el, ev);
    };
    el.addEventListener('change', () => { armed = true; });
  }
  function trimSegToPlayhead(side) {
    if (E.busy) return;
    const seg = E.segs[E.sel];
    if (!seg) { YK.toast('请先在时间轴选中一个片段', 'err'); return; }
    const t = E.curTime;
    if (side === 'start') {
      if (t <= seg.s + 0.08 || t >= seg.e - 0.08) { YK.toast('请把播放头移到片段内部（不要贴在两端）', 'err'); return; }
      pushUndo();
      seg.s = t;
    } else {
      if (t >= seg.e - 0.08 || t <= seg.s + 0.08) { YK.toast('请把播放头移到片段内部（不要贴在两端）', 'err'); return; }
      pushUndo();
      seg.e = t;
    }
    segsChanged();
    YK.toast(side === 'start' ? '已裁到播放头作为起点' : '已裁到播放头作为终点', 'ok');
  }

  function resetAll() {
    Object.assign(E, {
      path: '', info: null, segs: [], sel: -1, activeSeg: 0, curTime: 0, playing: false,
      cropRatio: '', rotate: 0, mirror: false, speed: 1, muted: false, volume: 1,
      bgmPath: '', bgmName: '', bgmVol: 0.25, bgmInfo: null, bgmFadeIn: 1, bgmFadeOut: 1, bgmDuck: true,
      filterKey: 'original', filterStrength: 100, brightness: 0, contrast: 0, saturation: 0, texts: [], selText: -1, textSeq: 1,
      pips: [], selPip: -1, pipPickSeq: 1,
      tab: 'edit', resolution: 'source', fps: 0, bitrate: 'mid', allowUpscale: false, origDirect: false, name: '',
      timelineZoom: 1, full: false,
      busy: false, jobId: '', pct: 0, msg: '', msgType: '', result: '', resultState: '',
      undoStack: [], redoStack: [], audioBusy: false
    });
    segThumbCache.clear();
    fullShow(false);
  }

  /* ---------- 草稿自动保存 / 恢复 ---------- */
  function stateObj() {
    return {
      v: 1,
      path: E.path,
      segs: (E.segs || []).map((sg) => ({ s: Number(sg.s) || 0, e: Number(sg.e) || 0, gapBeforeMs: Math.max(0, Number(sg.gapBeforeMs) || 0) })),
      cropRatio: E.cropRatio || '', rotate: Number(E.rotate) || 0, mirror: !!E.mirror,
      speed: Number(E.speed) || 1, muted: !!E.muted, volume: Number(E.volume) || 0,
      bgmPath: E.bgmPath || '', bgmName: E.bgmName || '', bgmVol: Number(E.bgmVol) || 0,
      bgmFadeIn: Number(E.bgmFadeIn) || 0, bgmFadeOut: Number(E.bgmFadeOut) || 0, bgmDuck: E.bgmDuck !== false,
      filterKey: E.filterKey || 'original', filterStrength: Number(E.filterStrength) || 0,
      brightness: Number(E.brightness) || 0, contrast: Number(E.contrast) || 0, saturation: Number(E.saturation) || 0,
      texts: (E.texts || []).map((t) => ({
        text: t.text || '', kind: t.kind || 'text',
        x: Number(t.x) || 0.5, y: Number(t.y) || 0.8, size: Number(t.size) || 0.07,
        color: t.color || '#FFFFFF', outline: t.outline !== false, bgOn: !!t.bgOn,
        startMs: Math.max(0, Number(t.startMs) || 0), endMs: Math.max(0, Number(t.endMs) || 0),
        rot: Number(t.rot) || 0
      })),
      pips: (E.pips || []).map((pp) => ({
        path: pp.path || '', name: pp.name || '',
        x: Number(pp.x) || 0.5, y: Number(pp.y) || 0.5, scale: Number(pp.scale) || 0.3,
        startMs: Math.max(0, Number(pp.startMs) || 0), endMs: Math.max(0, Number(pp.endMs) || 0),
        aspect: Number(pp.aspect) || (16 / 9)
      })),
      resolution: E.resolution || 'source', fps: Number(E.fps) || 0, bitrate: E.bitrate || 'mid',
      allowUpscale: !!E.allowUpscale, origDirect: !!E.origDirect, name: E.name || ''
    };
  }
  function snapState() { return JSON.stringify(stateObj()); }
  function readDraft() {
    try {
      const raw = localStorage.getItem(DRAFT_KEY);
      if (!raw) return null;
      const d = JSON.parse(raw);
      return (d && d.path) ? d : null;
    } catch (e) { return null; }
  }
  function writeDraft() {
    if (!E.path) return;
    try { localStorage.setItem(DRAFT_KEY, JSON.stringify(Object.assign({}, stateObj(), { savedAt: Date.now() }))); } catch (e) { /* ignore */ }
  }
  function saveDraftNow() {
    if (!E.path) return;
    writeDraft();
    lastDraftSnap = snapState();
  }
  function clearDraft() {
    try { localStorage.removeItem(DRAFT_KEY); } catch (e) { /* ignore */ }
  }
  function stopDraftWatch() {
    if (draftTimer) { clearInterval(draftTimer); draftTimer = 0; }
  }
  function startDraftWatch() {
    stopDraftWatch();
    lastDraftSnap = snapState();
    E.baseState = lastDraftSnap;
    draftTimer = setInterval(() => {
      if (!E.path || E.busy) return;
      if (YK.state.page !== 'tools' || YK.state.tool !== 'editor') return;
      const s = snapState();
      if (s === lastDraftSnap) return;
      if (E.result && E.resultState && s !== E.resultState) invalidateResult();
      lastDraftSnap = s;
      if (s === E.baseState) clearDraft();
      else writeDraft();
    }, 600);
  }
  function askLeaveChoice() {
    return new Promise((resolve) => {
      const root = YK.$('#modalRoot');
      if (!root) { resolve('stay'); return; }
      root.innerHTML = '<div class="modal-mask"><div class="modal"><h3>退出剪辑</h3>' +
        '<p>当前剪辑还没有导出。可以存成草稿，下次进入剪辑时自动恢复继续编辑。</p>' +
        '<div class="modal-actions"><button class="btn small ghost" id="edLeaveStay">继续编辑</button>' +
        '<span class="grow"></span><button class="btn small danger" id="edLeaveDiscard">放弃修改</button>' +
        '<button class="btn small primary" id="edLeaveSave">存草稿并退出</button></div></div></div>';
      const done = (v) => { root.innerHTML = ''; resolve(v); };
      YK.$('#edLeaveStay').onclick = () => done('stay');
      YK.$('#edLeaveDiscard').onclick = () => done('discard');
      YK.$('#edLeaveSave').onclick = () => done('save');
      YK.$('.modal-mask').onclick = (ev) => { if (ev.target.classList.contains('modal-mask')) done('stay'); };
    });
  }
  async function guardLeave() {
    if (!E.path || E.busy) return true;
    if (snapState() === E.baseState) return true;
    if (leavePromptBusy) return false;
    leavePromptBusy = true;
    const ch = await askLeaveChoice();
    leavePromptBusy = false;
    if (ch === 'discard') {
      clearDraft();
      lastDraftSnap = snapState();
      E.baseState = lastDraftSnap;
      return true;
    }
    if (ch === 'save') { saveDraftNow(); return true; }
    return false;
  }

  /* ---------- 字幕导入（SRT / ASS / VTT → 文字图层） ---------- */
  function mapSrcSecToOut(t) {
    const tt = Math.max(0, Number(t) || 0);
    const total = Math.max(0, outDurSec());
    if (!E.segs.length) return Math.min(total, tt);
    if (tt < E.segs[0].s) return 0;
    let acc = 0;
    for (let i = 0; i < E.segs.length; i++) {
      const seg = E.segs[i];
      if (i > 0) acc += Math.max(0, Number(seg.gapBeforeMs) || 0) / 1000;
      if (tt <= seg.e + 1e-4) {
        const local = Math.max(0, Math.min(seg.e - seg.s, Math.max(0, tt - seg.s)));
        return Math.min(total, acc + local / (Number(E.speed) || 1));
      }
      acc += Math.max(0, seg.e - seg.s) / (Number(E.speed) || 1);
    }
    return total;
  }
  function applySubtitleCues(cues, opts) {
    if (!Array.isArray(cues) || !cues.length) return 0;
    const outDur = Math.max(0.001, outDurSec());
    const o = opts || {};
    const srcW = (E.info && (E.info.displayWidth || E.info.width)) || 1920;
    const srcH = (E.info && (E.info.displayHeight || E.info.height)) || 1080;
    let size = Number(o.size) || 0.03;
    if (o.font && Number(o.font) > 0) {
      size = (Number(o.font) / 900) * (srcH / Math.max(1, srcW));
      size = Math.max(0.02, Math.min(0.09, size));
    }
    const y = (Number.isFinite(Number(o.posRatio)) && Number(o.posRatio) > 0)
      ? Math.max(0.08, Math.min(0.94, Number(o.posRatio))) : 0.88;
    let added = 0;
    for (let i = 0; i < cues.length && E.texts.length < 400; i++) {
      const c = cues[i] || {};
      const text = String(c.text || '').trim();
      if (!text) continue;
      const t0 = Number(c.t0Ms) || 0, t1 = Number(c.t1Ms) || 0;
      if (t1 <= t0) continue;
      const s0 = mapSrcSecToOut(t0 / 1000);
      const s1 = Math.min(outDur, mapSrcSecToOut(t1 / 1000));
      if (s1 <= s0 + 0.03) continue;
      E.texts.push({
        text: text.replace(/\n+/g, ' '), kind: 'text', x: 0.5, y: y, size: size, color: '#FFFFFF',
        outline: true, bgOn: false, startMs: Math.round(s0 * 1000), endMs: Math.round(s1 * 1000), rot: 0
      });
      added++;
    }
    return added;
  }
  async function pickSubtitleIntoEditor() {
    if (E.busy) { YK.toast('请等待当前导出完成或取消', 'err'); return; }
    const files = await window.api.invoke('dialog:pick', { kind: 'subtitle', title: '选择字幕文件（SRT / ASS / VTT）' });
    if (!files || !files.length) return;
    let r = null;
    try { r = await window.api.invoke('media:parseSub', files[0]); } catch (e) { r = null; }
    if (!r || !r.cues || !r.cues.length) { YK.toast((r && r.error) || '字幕文件没有解析到条目', 'err'); return; }
    const before = editSnap();
    const n = applySubtitleCues(r.cues, { size: 0.03, posRatio: 0.88 });
    if (!n) { YK.toast('字幕时间不在当前剪辑的有效范围内', 'err'); return; }
    invalidateResult();
    E.undoStack.push(before);
    if (E.undoStack.length > 40) E.undoStack.shift();
    E.redoStack = [];
    updateUndoButtons();
    E.tab = 'text'; E.selText = -1;
    renderPanel(); renderOverlay(); updateTimeline();
    YK.toast('已导入 ' + n + ' 条字幕，导出时烧进画面', 'ok');
  }

  async function tryRestoreDraft() {
    const d = readDraft();
    if (!d || !d.path) return false;
    let info = null;
    try { info = await window.api.invoke('media:probe', d.path); } catch (e) { info = null; }
    if (YK.state.page !== 'tools' || YK.state.tool !== 'editor') return false;
    if (!info || !info.ok) {
      clearDraft();
      YK.toast('上次草稿的视频已不存在，已清除草稿', 'err');
      return false;
    }
    resetAll();
    E.path = d.path; E.info = info;
    const dur = Number(info.duration) || 0;
    const rawSegs = Array.isArray(d.segs) && d.segs.length ? d.segs : [{ s: 0, e: dur }];
    const segs = [];
    rawSegs.forEach((sg, i) => {
      let a = Math.max(0, Math.min(dur, Number(sg.s) || 0));
      let b = Math.max(0, Math.min(dur, Number(sg.e) || dur));
      if (b <= a + 0.04) return;
      segs.push({ id: 's' + (i + 1), s: a, e: b, gapBeforeMs: i > 0 ? Math.max(0, Number(sg.gapBeforeMs) || 0) : 0 });
    });
    E.segs = segs.length ? segs : [{ id: 's1', s: 0, e: dur }];
    E.sel = 0; E.activeSeg = 0; E.curTime = 0;
    E.cropRatio = typeof d.cropRatio === 'string' ? d.cropRatio : '';
    E.rotate = ((Number(d.rotate) || 0) % 360 + 360) % 360;
    E.mirror = !!d.mirror;
    E.speed = Math.max(0.25, Math.min(4, Number(d.speed) || 1));
    E.muted = !!d.muted; E.volume = Math.max(0, Math.min(2, Number(d.volume) == null ? 1 : Number(d.volume)));
    E.filterKey = FILTERS.some((f) => f[0] === d.filterKey) ? d.filterKey : 'original';
    E.filterStrength = Math.max(0, Math.min(100, Number(d.filterStrength) == null ? 100 : Number(d.filterStrength)));
    E.brightness = Math.max(-50, Math.min(50, Number(d.brightness) || 0));
    E.contrast = Math.max(-50, Math.min(50, Number(d.contrast) || 0));
    E.saturation = Math.max(-50, Math.min(50, Number(d.saturation) || 0));
    E.texts = Array.isArray(d.texts) ? d.texts.filter((t) => t && (t.text || '').length).map((t) => ({
      text: String(t.text || ''), kind: t.kind === 'sticker' ? 'sticker' : 'text',
      x: Math.max(0, Math.min(1, Number(t.x) || 0.5)), y: Math.max(0, Math.min(1, Number(t.y) || 0.8)),
      size: Math.max(0.02, Math.min(0.24, Number(t.size) || 0.07)), color: t.color || '#FFFFFF',
      outline: t.outline !== false, bgOn: !!t.bgOn,
      startMs: Math.max(0, Number(t.startMs) || 0), endMs: Math.max(0, Number(t.endMs) || 0),
      rot: Number(t.rot) || 0
    })) : [];
    E.textSeq = E.texts.length + 1;
    E.selText = -1;
    const missing = [];
    E.pips = [];
    if (Array.isArray(d.pips)) {
      for (const pp of d.pips) {
        if (!pp || !pp.path) continue;
        let pinfo = null;
        try { pinfo = await window.api.invoke('media:probe', pp.path); } catch (e) { pinfo = null; }
        if (!pinfo || !pinfo.ok) { missing.push(pp.name || window.api.basename(pp.path)); continue; }
        E.pips.push({
          path: pp.path, name: pp.name || window.api.basename(pp.path),
          x: Math.max(0, Math.min(1, Number(pp.x) || 0.5)), y: Math.max(0, Math.min(1, Number(pp.y) || 0.5)),
          scale: Math.max(0.1, Math.min(0.9, Number(pp.scale) || 0.3)),
          startMs: Math.max(0, Number(pp.startMs) || 0), endMs: Math.max(0, Number(pp.endMs) || 0),
          aspect: Number(pp.aspect) || ((pinfo.displayWidth && pinfo.displayHeight) ? pinfo.displayWidth / pinfo.displayHeight : 16 / 9)
        });
      }
    }
    E.selPip = -1; E.pipPickSeq = E.pips.length + 1;
    E.bgmPath = ''; E.bgmName = ''; E.bgmInfo = null;
    if (d.bgmPath) {
      let binfo = null;
      try { binfo = await window.api.invoke('media:probe', d.bgmPath); } catch (e) { binfo = null; }
      if (binfo && binfo.ok) {
        E.bgmPath = d.bgmPath; E.bgmName = d.bgmName || window.api.basename(d.bgmPath); E.bgmInfo = binfo;
        E.bgmVol = Math.max(0, Math.min(2, Number(d.bgmVol) == null ? 0.25 : Number(d.bgmVol)));
        E.bgmFadeIn = Math.max(0, Math.min(3, Number(d.bgmFadeIn) || 0));
        E.bgmFadeOut = Math.max(0, Math.min(3, Number(d.bgmFadeOut) || 0));
        E.bgmDuck = d.bgmDuck !== false;
      } else {
        missing.push(d.bgmName || window.api.basename(d.bgmPath));
      }
    }
    E.resolution = ['source', '2160', '1440', '1080', '720', '480'].includes(d.resolution) ? d.resolution : 'source';
    E.fps = Math.max(0, Number(d.fps) || 0);
    E.bitrate = ['low', 'mid', 'high'].includes(d.bitrate) ? d.bitrate : 'mid';
    E.allowUpscale = !!d.allowUpscale;
    E.origDirect = !!d.origDirect;
    E.name = d.name || (window.api.basename(d.path).replace(/\.[^.]+$/, '') + '_剪辑');
    E.tab = 'edit';
    if (YK.state.page !== 'tools' || YK.state.tool !== 'editor') return false;
    render();
    if (missing.length) writeDraft();
    lastDraftSnap = snapState();
    E.baseState = lastDraftSnap;
    startDraftWatch();
    YK.toast(missing.length ? '已恢复上次草稿（' + missing.join('、') + ' 缺失，已忽略）' : '已恢复上次草稿', missing.length ? 'err' : 'ok');
    return true;
  }

  async function loadFile(filePath, opts) {
    if (E.busy && E.jobId) YK.cancelJob(E.jobId);
    resetAll();
    if (!filePath) { render(); return; }
    let info;
    try { info = await window.api.invoke('media:probe', filePath); } catch (e) { info = { ok: false, error: e.message }; }
    if (!info || !info.ok) { YK.toast('无法读取该视频: ' + ((info && info.error) || ''), 'err'); render(); return; }
    E.path = filePath; E.info = info;
    E.segs = [{ id: 's1', s: 0, e: info.duration }];
    E.sel = 0; E.activeSeg = 0; E.curTime = 0;
    E.name = window.api.basename(filePath).replace(/\.[^.]+$/, '') + '_剪辑';
    E.textSeq = 1;
    render();
    let subAdded = 0;
    if (opts && Array.isArray(opts.presetSubs) && opts.presetSubs.length) {
      subAdded = applySubtitleCues(opts.presetSubs, {
        font: opts.presetSubFont, posRatio: opts.presetSubPos
      });
      if (subAdded) {
        E.tab = 'text'; E.selText = -1;
        renderPanel(); renderOverlay(); updateTimeline();
        YK.toast('已导入 ' + subAdded + ' 条字幕，导出时烧进画面', 'ok');
      }
    }
    clearDraft();
    lastDraftSnap = snapState();
    E.baseState = lastDraftSnap;
    startDraftWatch();
  }

  /* ---------- 主壳 ---------- */
  function render() {
    const root = YK.$('#pageRoot');
    if (!E.path) {
      root.innerHTML = YK.toolHead({ group: '创作编辑', icon: 'editor', badge: '多段 · 滤镜 · 配乐', title: '视频剪辑',
        sub: '多段剪切 · 变速 · 调色滤镜 · 文本贴纸 · 配乐 · 画中画' }) +
        YK.toolEmpty({
          icon: 'editor', title: '选择一个视频开始创作',
          desc: '多段剪切、滤镜调色、字幕贴纸、配乐与画中画，未导出的草稿会自动保存。',
          feats: ['分段裁剪', '实时滤镜调色', '变速与留缝', '文字 / 贴纸', '配乐与淡入淡出', '多路画中画', '原画直出'],
          btnId: 'edPick', btnText: '选择视频'
        });
      YK.$('#toolBack').onclick = () => YK.closeTool();
      YK.$('#edPick').onclick = async () => {
        const files = await window.api.invoke('dialog:pick', { kind: 'video', title: '选择视频' });
        if (files && files.length) loadFile(files[0]);
      };
      return;
    }
    root.innerHTML = YK.toolHead({ group: '创作编辑', icon: 'editor', title: '视频剪辑',
      sub: '<span class="mono ed-filepath" title="' + YK.esc(E.path) + '">' + YK.esc(window.api.basename(E.path)) + '</span>',
      actions: '<div class="ed-head-meta">' +
      '<span class="ed-pill">' + fmt(E.info.duration) + '</span>' +
      '<span class="ed-pill">' + (E.info.displayWidth || E.info.width || '') + '×' + (E.info.displayHeight || E.info.height || '') + '</span>' +
      (E.info.fps ? '<span class="ed-pill">' + Math.round(E.info.fps) + ' fps</span>' : '') +
      '<button class="btn small" id="edChange">更换视频</button></div>' }) +
      '<div id="edResSlot"></div>' +
      '<div class="tool-layout wide-right ed-layout">' +
      '<div class="col">' +
      '<div class="preview-stage" id="edPreview"><div class="stage-inner" id="edStage">' +
      '<video id="edVideo" src="' + YK.esc(YK.fileUrl(E.path)) + '" preload="auto" playsinline></video>' +
      '<div class="overlay-layer" id="edOverlay"></div>' +
      '</div>' +
      '<div class="ed-hud" id="edHud"></div>' +
      '<audio id="edBgm" preload="auto"></audio>' +
      '<div class="ed-fullbar" id="edFullBar">' +
      '<button class="btn tiny" id="edFullPlay">' + YK.icons.play + '</button>' +
      '<span class="mono" id="edFullTime">00:00 / 00:00</span>' +
      '<span class="grow"></span>' +
      '<button class="btn tiny ghost" id="edFullExit">退出全屏</button></div>' +
      '</div>' +
      '<div class="ed-transport">' +
      '<div class="ed-transport-main">' +
      '<button class="btn small primary ed-playbtn" id="edPlay">' + YK.icons.play + '</button>' +
      '<button class="btn small ghost" id="edPrevS" title="后退 1 秒">-1s</button>' +
      '<button class="btn small ghost" id="edNextS" title="前进 1 秒">+1s</button>' +
      '<button class="btn small ghost" id="edFrameBack" title="上一帧 ←">◀ 帧</button><button class="btn small ghost" id="edFrameFwd" title="下一帧 →">帧 ▶</button>' +
      '<span class="time-label" id="edTimeLabel" style="min-width:96px;text-align:left">00:00 / 00:00</span>' +
      '<span class="grow"></span>' +
      '<button class="btn small ghost" id="edFullBtn" title="全屏预览 F">⛶ 全屏</button>' +
      '</div>' +
      '<div class="row"><button class="btn small primary" id="edSplit" title="在播放头处分割 ' + YK.modKey() + '+B">✂ 分割</button></div>' +
      '</div>' +
      '<div class="tl-head"><span class="small sub">时间轴 · 按住拖动播放头预览，拖动片段 / 图层两端裁剪，拖图层块整体平移</span>' +
      '<div class="row"><span class="small muted" id="edZoomVal">100%</span>' +
      '<button class="btn tiny ghost" id="edZoomOut">−</button><button class="btn tiny ghost" id="edZoomIn">＋</button>' +
      '<button class="btn tiny ghost" id="edZoomFit">适应</button></div></div>' +
      '<div class="seg-scroll" id="edTlScroll"><div class="seg-timeline" id="edTimeline"></div></div>' +
      '<div class="timeline-ruler"><span>00:00（输出时间轴）</span><span id="edTotalLabel"></span></div>' +
      '<div class="toolbar" style="margin-top:10px">' +
      '<button class="btn tiny" id="edDelSeg">删除片段</button>' +
      '<button class="btn tiny" id="edCopySeg">复制片段</button>' +
      '<button class="btn tiny" id="edKeepSeg">仅保留此段</button>' +
      '<button class="btn tiny" id="edMoveL">← 前移</button>' +
      '<button class="btn tiny" id="edMoveR">后移 →</button>' +
      '<button class="btn tiny" id="edTrimStart" title="把选中片段的起点裁到播放头位置">⟦ 起点到此</button>' +
      '<button class="btn tiny" id="edTrimEnd" title="把选中片段的终点裁到播放头位置">到此为终点 ⟧</button>' +
      '<span class="sep"></span>' +
      '<button class="btn tiny ghost" id="edUndo">撤销</button>' +
      '<button class="btn tiny ghost" id="edRedo">重做</button>' +
      '<button class="btn tiny ghost" id="edResetSeg">重置片段</button>' +
      '</div>' +
      '<div class="ed-shortcuts"><span><kbd>空格</kbd> 播放 / 暂停</span><span><kbd>←</kbd><kbd>→</kbd> 逐帧</span><span><kbd>' + YK.modKey() + '</kbd>+<kbd>B</kbd> 分割</span><span><kbd>' + YK.modKey() + '</kbd>+<kbd>Z</kbd> 撤销</span><span><kbd>F</kbd> 全屏</span></div>' +
      '</div>' +
      '<div class="card ed-side" id="edPanel"></div>' +
      '</div>';

    YK.$('#toolBack').onclick = () => { E.playing = false; fullShow(false); YK.closeTool(); };
    YK.$('#edChange').onclick = async () => {
      if (E.busy) { YK.toast('请等待当前导出完成或取消', 'err'); return; }
      if (E.baseState && snapState() !== E.baseState) {
        const ok = await YK.confirm('更换视频', '当前未导出的编辑会被清空，且不会保留草稿。确定要更换视频吗？', '继续更换');
        if (!ok) return;
      }
      const files = await window.api.invoke('dialog:pick', { kind: 'video', title: '选择视频' });
      if (files && files.length) loadFile(files[0]);
    };
    const video = YK.$('#edVideo');
    video.onloadedmetadata = () => { updateTimeLabel(); updateOverlay(); };
    video.ontimeupdate = onTimeUpdate;
    video.onended = () => { E.playing = false; updatePlayBtn(); syncBgmPlayback(); syncPipPlayback(); };
    video.onplay = () => { E.playing = true; updatePlayBtn(); syncBgmPlayback(); syncPipPlayback(); };
    video.onpause = () => { E.playing = false; updatePlayBtn(); syncBgmPlayback(); syncPipPlayback(); };

    YK.$('#edPlay').onclick = togglePlay;
    YK.$('#edFullPlay').onclick = () => { pokeFullUi(); togglePlay(); };
    YK.$('#edFullBtn').onclick = () => fullShow(true);
    YK.$('#edFullExit').onclick = () => fullShow(false);
    const pv = YK.$('#edPreview');
    if (pv) {
      pv.onclick = (ev) => {
        if (!E.full) return;
        if (ev.target && ev.target.closest && ev.target.closest('.ed-fullbar')) return;
        pokeFullUi(true);
      };
      pv.onmousemove = () => { if (E.full) pokeFullUi(false); };
    }
    YK.$('#edZoomIn').onclick = () => setZoom(E.timelineZoom + 0.5);
    YK.$('#edZoomOut').onclick = () => setZoom(E.timelineZoom - 0.5);
    YK.$('#edZoomFit').onclick = () => setZoom(1);
    YK.$('#edPrevS').onclick = () => seekBy(-1);
    YK.$('#edNextS').onclick = () => seekBy(1);
    YK.$('#edSplit').onclick = splitAtPlayhead;
    YK.$('#edFrameBack').onclick = () => stepFrame(-1);
    YK.$('#edFrameFwd').onclick = () => stepFrame(1);
    YK.$('#edDelSeg').onclick = deleteSeg;
    YK.$('#edCopySeg').onclick = copySeg;
    YK.$('#edKeepSeg').onclick = keepOnlySeg;
    YK.$('#edMoveL').onclick = () => moveSeg(-1);
    YK.$('#edMoveR').onclick = () => moveSeg(1);
    YK.$('#edTrimStart').onclick = () => trimSegToPlayhead('start');
    YK.$('#edTrimEnd').onclick = () => trimSegToPlayhead('end');
    YK.$('#edUndo').onclick = undoEdit;
    YK.$('#edRedo').onclick = redoEdit;
    YK.$('#edResetSeg').onclick = () => {
      if (E.busy) return;
      pushUndo();
      E.segs = [{ id: 's1', s: 0, e: E.info.duration }];
      E.sel = 0; E.activeSeg = 0; refreshTimelineAndPanel();
      YK.toast('片段已重置');
    };

    bindFullscreenKeys();
    bindEditorKeys();
    renderPanel();
    updateTimeline();
    updateOverlay();
    applyPreviewVisual();
    syncBgmSource();
    updatePlayBtn();
    updateTimeLabel();
    const v = YK.$('#edVideo');
    if (v) { try { v.currentTime = E.curTime; } catch (e) { /* ignore */ } }
  }

  /* ---------- 时间轴缩放 / 全屏预览 ---------- */
  function setZoom(z) {
    E.timelineZoom = Math.max(1, Math.min(6, Math.round(z * 10) / 10));
    const lbl = YK.$('#edZoomVal'); if (lbl) lbl.textContent = Math.round(E.timelineZoom * 100) + '%';
    updateTimeline();
    const sc = YK.$('#edTlScroll'), tl = YK.$('#edTimeline');
    if (sc && tl) {
      const ph = YK.$('#edPlayhead');
      const ratio = ph ? (parseFloat(ph.style.left) || 0) / 100 : 0;
      sc.scrollLeft = Math.max(0, ratio * tl.scrollWidth - sc.clientWidth / 2);
    }
  }
  function bindFullscreenKeys() {
    if (fullListenBound) return;
    fullListenBound = true;
    document.addEventListener('keydown', (ev) => {
      if (ev.key === 'Escape' && E.full) { fullShow(false); }
    });
  }
  function bindEditorKeys() {
    if (editorKeysBound) return;
    editorKeysBound = true;
    document.addEventListener('keydown', (ev) => {
      if (YK.state.page !== 'tools' || YK.state.tool !== 'editor' || !E.path) return;
      const tag = ((ev.target && ev.target.tagName) || '').toLowerCase();
      if (tag === 'input' || tag === 'textarea' || tag === 'select' || (ev.target && ev.target.isContentEditable)) return;
      if (ev.key === 'Escape' && E.full) { fullShow(false); return; }
      if (ev.key === ' ' || ev.code === 'Space') {
        if (E.busy) return;
        ev.preventDefault();
        if (ev.target && ev.target.blur) ev.target.blur();
        togglePlay(); return;
      }
      if (ev.key === 'ArrowLeft' || ev.key === 'ArrowRight') {
        if (E.busy) return;
        ev.preventDefault();
        if (ev.shiftKey) seekBy(ev.key === 'ArrowLeft' ? -1 : 1);
        else stepFrame(ev.key === 'ArrowLeft' ? -1 : 1);
        return;
      }
      const mod = ev.ctrlKey || ev.metaKey;
      const key = String(ev.key || '').toLowerCase();
      if (mod && key === 'b') { if (E.busy) return; ev.preventDefault(); splitAtPlayhead(); return; }
      if (mod && key === 'z') { if (E.busy) return; ev.preventDefault(); if (ev.shiftKey) redoEdit(); else undoEdit(); return; }
      if (mod && key === 'y') { if (E.busy) return; ev.preventDefault(); redoEdit(); return; }
      if (!mod && key === 'f') { ev.preventDefault(); fullShow(!E.full); return; }
      if (ev.key === 'Delete' || ev.key === 'Backspace') {
        if (E.busy) return;
        if (E.tab === 'text' && E.selText >= 0 && E.texts[E.selText]) { ev.preventDefault(); deleteTextOverlay(); }
        else if (E.tab === 'audio' && E.selPip >= 0 && E.pips[E.selPip]) { ev.preventDefault(); removeSelectedPip(); }
        else if (E.tab === 'edit') { ev.preventDefault(); deleteSeg(); }
      }
    });
  }
  function pokeFullUi(stay) {
    const bar = YK.$('#edFullBar');
    if (!bar) return;
    bar.classList.add('show');
    if (fullUiTimer) clearTimeout(fullUiTimer);
    if (stay || !E.playing) return;
    fullUiTimer = setTimeout(() => { if (!E.playing) return; const b = YK.$('#edFullBar'); if (b) b.classList.remove('show'); }, 2500);
  }
  function fullShow(on) {
    E.full = !!on && !!E.path;
    const pv = YK.$('#edPreview');
    if (pv) pv.classList.toggle('fullscreen', E.full);
    document.body.classList.toggle('ed-full-lock', E.full);
    const btn = YK.$('#edFullBtn');
    if (btn) btn.innerHTML = E.full ? '退出全屏' : '⛶ 全屏';
    if (E.full) {
      setTimeout(() => { renderOverlay(); pokeFullUi(false); }, 40);
    } else {
      if (fullUiTimer) { clearTimeout(fullUiTimer); fullUiTimer = 0; }
      const bar = YK.$('#edFullBar'); if (bar) bar.classList.remove('show');
      setTimeout(() => { renderOverlay(); }, 20);
    }
  }

  function fixSel() {
    if (E.sel >= E.segs.length) E.sel = E.segs.length - 1;
    if (E.sel < 0 && E.segs.length) E.sel = 0;
    if (E.activeSeg >= E.segs.length) E.activeSeg = Math.max(0, E.segs.length - 1);
  }
  function refreshTimelineAndPanel() { updateTimeline(); updateTimeLabel(); renderPanel(); }
  function segsChanged() { updateTimeline(); updateTimeLabel(); renderPanel(); }

  /* ---------- 播放 ---------- */
  function video() { return YK.$('#edVideo'); }
  function bgmAudio() { return YK.$('#edBgm'); }
  function syncBgmSource() {
    const a = bgmAudio(); if (!a) return;
    if (!E.bgmPath) {
      try { a.pause(); a.removeAttribute('src'); a.load(); } catch (e) { /* ignore */ }
      return;
    }
    const url = YK.fileUrl(E.bgmPath);
    if (a.getAttribute('src') !== url) { a.setAttribute('src', url); try { a.load(); } catch (e) { /* ignore */ } }
    a.loop = true;
    a.volume = Math.min(1, Math.max(0, E.bgmVol || 0));
    try { a.currentTime = bgmSyncSec(); } catch (e) { /* ignore */ }
  }
  function bgmSyncSec() {
    const dur = (E.bgmInfo && E.bgmInfo.duration > 0.2) ? E.bgmInfo.duration : 60;
    return Math.max(0, outputTimeOf(E.curTime)) % dur;
  }
  function bgmGainAt(outT) {
    let g = Math.max(0, Math.min(2, Number(E.bgmVol) || 0));
    const fi = Number(E.bgmFadeIn) || 0, fo = Number(E.bgmFadeOut) || 0;
    const total = Math.max(0.001, outDurSec());
    if (fi > 0 && outT < fi) g *= Math.max(0, outT / fi);
    if (fo > 0 && total - outT < fo) g *= Math.max(0, (total - outT) / fo);
    return Math.max(0, Math.min(1, g));
  }
  function syncBgmPlayback() {
    const a = bgmAudio(); if (!a || !E.bgmPath) return;
    a.loop = true;
    if (E.playing) {
      try { if (Math.abs(a.currentTime - bgmSyncSec()) > 0.35) a.currentTime = bgmSyncSec(); } catch (e) { /* ignore */ }
      a.volume = bgmGainAt(outputTimeOf(E.curTime));
      a.play().catch(() => {});
    } else {
      a.pause();
      try { a.currentTime = bgmSyncSec(); } catch (e) { /* ignore */ }
    }
  }
  function tickBgmPreview() {
    const a = bgmAudio(); if (!a || !E.bgmPath) return;
    const outT = outputTimeOf(E.curTime);
    if (E.playing) {
      const want = bgmSyncSec();
      try { if (a.readyState >= 2 && Math.abs(a.currentTime - want) > 0.6) a.currentTime = want; } catch (e) { /* ignore */ }
      a.volume = bgmGainAt(outT);
    } else {
      try { a.currentTime = bgmSyncSec(); } catch (e) { /* ignore */ }
    }
  }
  function updatePlayBtn() {
    const b = YK.$('#edPlay');
    if (b) b.innerHTML = (E.playing ? YK.icons.pause : YK.icons.play) + '<span>' + (E.playing ? '暂停' : '播放') + '</span>';
    const fb = YK.$('#edFullPlay');
    if (fb) fb.innerHTML = E.playing ? YK.icons.pause : YK.icons.play;
    if (E.full) pokeFullUi(false);
  }
  function currentSegIndex(t) {
    for (let i = 0; i < E.segs.length; i++) if (t >= E.segs[i].s - 0.001 && t < E.segs[i].e) return i;
    // 落在空洞：取其后最近的段
    for (let i = 0; i < E.segs.length; i++) if (E.segs[i].s > t) return i;
    return E.segs.length - 1;
  }
  function togglePlay() {
    const v = video(); if (!v) return;
    if (E.playing) { v.pause(); return; }
    // 若当前时间不在任何片段（比如上次暂停在已删除区域），跳到第一段起点
    const idx = currentSegIndex(v.currentTime);
    const seg = E.segs[idx];
    if (seg && (v.currentTime < seg.s - 0.01 || v.currentTime >= seg.e - 0.01)) {
      v.currentTime = E.segs[0] ? E.segs[0].s : 0;
      E.activeSeg = 0;
    } else {
      E.activeSeg = idx;
    }
    v.playbackRate = clampRate(E.speed);
    v.volume = E.muted ? 0 : Math.min(1, E.volume || 1);
    v.play().catch(() => {});
  }
  function clampRate(r) { return Math.max(0.25, Math.min(4, r)); }
  function onTimeUpdate() {
    const v = video(); if (!v) return;
    E.curTime = v.currentTime;
    v.playbackRate = clampRate(E.speed);
    v.volume = E.muted ? 0 : Math.min(1, E.volume || 1);
    // 推进到下一片段
    let guard = 0;
    while (guard++ < E.segs.length + 1) {
      const idx = currentSegIndex(v.currentTime);
      const seg = E.segs[idx];
      if (!seg) break;
      if (v.currentTime < seg.s - 0.01) { v.currentTime = seg.s; E.activeSeg = idx; break; }
      if (v.currentTime >= seg.e - 0.015) {
        const next = E.segs[idx + 1];
        if (next) { v.currentTime = next.s + 0.001; E.activeSeg = idx + 1; if (!E.playing) break; continue; }
        // 最后一段播完
        v.pause();
        try { v.currentTime = seg.e - 0.02; } catch (e) { /* ignore */ }
        E.activeSeg = idx;
        break;
      }
      E.activeSeg = idx;
      break;
    }
    updateTimeLabel();
    updatePlayhead();
    updateOverlayVisibility();
    tickBgmPreview();
  }
  function seekTo(t) {
    const v = video(); if (!v) return;
    const clamped = Math.max(0, Math.min(E.info.duration, t));
    try { v.currentTime = clamped; } catch (e) { /* ignore */ }
    E.curTime = clamped;
    E.activeSeg = currentSegIndex(clamped);
    updateTimeLabel(); updatePlayhead(); updateOverlay();
    if (!E.playing && E.bgmPath) { const a = bgmAudio(); if (a) { try { a.currentTime = bgmSyncSec(); } catch (e) { /* ignore */ } } }
  }
  function seekBy(d) { seekTo(E.curTime + d); }
  function stepFrame(d) {
    const v = video(); if (!v) return;
    if (!v.paused) v.pause();
    const fps = E.info.fps > 0 ? E.info.fps : 30;
    seekTo(E.curTime + d / fps);
  }
  function updateTimeLabel() {
    const txt = fmt(E.curTime) + ' / ' + fmt(E.info ? E.info.duration : 0);
    const el = YK.$('#edTimeLabel');
    if (el) el.textContent = txt;
    const ft = YK.$('#edFullTime');
    if (ft) ft.textContent = txt;
    const tl = YK.$('#edTotalLabel');
    if (tl) tl.textContent = '成片时长 ' + fmt(outDurSec());
  }

  /* ---------- 时间轴 ---------- */
  /** 图层在输出时间轴上的起止秒 */
  function ovRange(kind, idx) {
    const outDur = Math.max(0.001, outDurSec());
    if (kind === 'pip') {
      const pp = E.pips[idx] || { startMs: 0, endMs: 0 };
      const st = Math.max(0, Math.min(outDur, (pp.startMs || 0) / 1000));
      const en = pp.endMs > 0 ? Math.max(st + 0.05, Math.min(outDur, pp.endMs / 1000)) : outDur;
      return { start: st, end: en, outDur };
    }
    const t = E.texts[idx];
    if (!t) return { start: 0, end: 0, outDur };
    const st = Math.max(0, Math.min(outDur, (t.startMs || 0) / 1000));
    const en = t.endMs > 0 ? Math.max(st + 0.05, Math.min(outDur, t.endMs / 1000)) : outDur;
    return { start: st, end: en, outDur };
  }
  function srcTimeAtOutput(outT) {
    const total = Math.max(0.001, outDurSec());
    const t = Math.max(0, Math.min(total, outT));
    let acc = 0;
    for (let i = 0; i < E.segs.length; i++) {
      const seg = E.segs[i];
      if (i > 0) {
        const gap = Math.max(0, seg.gapBeforeMs || 0) / 1000;
        if (t < acc + gap) return { idx: i, src: seg.s };
        acc += gap;
      }
      const dOut = Math.max(0, seg.e - seg.s) / E.speed;
      if (t <= acc + dOut + 1e-6 || i === E.segs.length - 1) {
        const local = Math.max(0, Math.min(dOut, t - acc));
        return { idx: i, src: seg.s + local * E.speed };
      }
      acc += dOut;
    }
    const last = E.segs[E.segs.length - 1];
    return { idx: Math.max(0, E.segs.length - 1), src: last ? last.e : 0 };
  }
  function srcTimeToOutput(srcT) {
    let acc = 0;
    for (let i = 0; i < E.segs.length; i++) {
      const seg = E.segs[i];
      if (i > 0) acc += Math.max(0, seg.gapBeforeMs || 0) / 1000;
      if (srcT >= seg.s - 0.001 && srcT <= seg.e + 0.001) {
        return acc + Math.max(0, Math.min(seg.e - seg.s, srcT - seg.s)) / E.speed;
      }
      acc += Math.max(0, seg.e - seg.s) / E.speed;
    }
    return acc;
  }
  function setOvRange(kind, idx, st, en, outDur) {
    const s0 = Math.max(0, Math.min(outDur, st));
    const e0 = Math.max(s0 + 0.05, Math.min(outDur, en));
    if (kind === 'pip') {
      const pp = E.pips[idx]; if (!pp) return;
      pp.startMs = Math.round(s0 * 1000);
      pp.endMs = Math.round(e0 * 1000);
    } else if (E.texts[idx]) {
      E.texts[idx].startMs = Math.round(s0 * 1000);
      E.texts[idx].endMs = Math.round(e0 * 1000);
    }
  }
  function updateTimeline() {
    const tl = YK.$('#edTimeline');
    if (!tl) return;
    const outDur = Math.max(0.001, outDurSec());
    const total = outDur;
    const lanes = [];
    E.pips.forEach((pp, pi) => {
      const r = ovRange('pip', pi);
      lanes.push({ kind: 'pip', idx: pi, label: '画中画 ' + (pi + 1), start: r.start, end: r.end });
    });
    E.texts.forEach((t, i) => {
      const r = ovRange(t.kind === 'sticker' ? 'sticker' : 'text', i);
      const raw = String(t.text || '').replace(/\s+/g, ' ');
      const short = raw.length > 8 ? raw.slice(0, 8) + '…' : raw;
      lanes.push({
        kind: t.kind === 'sticker' ? 'sticker' : 'text', idx: i,
        label: (t.kind === 'sticker' ? '贴纸 ' : '文字 ') + short,
        start: r.start, end: r.end
      });
    });
    const zoom = Math.max(1, E.timelineZoom || 1);
    tl.style.width = (zoom * 100) + '%';
    tl.style.height = (62 + (lanes.length ? lanes.length * 34 + 4 : 0)) + 'px';
    const zl = YK.$('#edZoomVal');
    if (zl) zl.textContent = Math.round(zoom * 100) + '%';

    let html = '';
    let acc = 0;
    E.segs.forEach((seg, i) => {
      const d = Math.max(0, seg.e - seg.s);
      if (i > 0 && (seg.gapBeforeMs || 0) > 0) {
        const gs = (seg.gapBeforeMs || 0) / 1000;
        html += '<div class="seg-gap" title="段前留缝 ' + gs.toFixed(1) + 's 黑场" style="position:absolute;left:' + (acc / total * 100) + '%;width:' + Math.max(0.6, gs / total * 100) + '%;top:0;height:62px;background:repeating-linear-gradient(135deg,#0c0f16,#0c0f16 6px,#181d28 6px,#181d28 12px);border-left:1px dashed #3b4353;border-right:1px dashed #3b4353;box-sizing:border-box;z-index:1"></div>';
        acc += gs;
      }
      const left = acc / total * 100;
      const dOut = d / E.speed;
      const width = Math.max(1.5, dOut / total * 100);
      acc += dOut;
      html += '<div class="seg-block' + (i === E.sel ? ' active' : '') + '" data-seg="' + i + '" data-seg-id="' + YK.esc(seg.id || ('i' + i)) + '" style="left:' + left + '%;width:' + width + '%;top:6px;height:50px" title="段' + (i + 1) + ' · ' + fmt(d) + '">' +
        '<div class="seg-thumb"></div>' +
        '<span class="seg-name">段' + (i + 1) + '</span><span class="seg-dur">' + fmt(d) + '</span>' +
        (i === E.sel ? '<div class="seg-handle left" data-handle="l" data-seg="' + i + '"></div><div class="seg-handle right" data-handle="r" data-seg="' + i + '"></div>' : '') +
        '</div>';
    });
    lanes.forEach((ln, li) => {
      const y = 64 + li * 34;
      const st = Math.max(0, Math.min(outDur, ln.start));
      const en = Math.max(st + 0.05, Math.min(outDur, ln.end));
      const left = st / outDur * 100;
      const width = Math.max(1.5, (en - st) / outDur * 100);
      const active = ln.kind === 'pip' ? (E.tab === 'audio' && E.selPip === ln.idx) : (E.selText === ln.idx);
      html += '<div class="ov-block kind-' + ln.kind + (active ? ' active' : '') + '" data-ov="' + ln.kind + ':' + ln.idx + '" title="' + YK.esc(ln.label) + '" style="left:' + left + '%;width:' + width + '%;top:' + y + 'px">' +
        '<span class="ov-label">' + YK.esc(ln.label) + '</span>' +
        '<div class="ov-handle left" data-ovh="l" data-ov="' + ln.kind + ':' + ln.idx + '"></div>' +
        '<div class="ov-handle right" data-ovh="r" data-ov="' + ln.kind + ':' + ln.idx + '"></div>' +
        '</div>';
    });
    html += '<div class="playhead" id="edPlayhead" style="left:0%"></div>';
    tl.innerHTML = html;
    hydrateSegmentThumbs(tl);

    tl.onmousedown = (e) => {
      if (E.busy) return;
      if (e.target.closest && (e.target.closest('.seg-handle') || e.target.closest('.ov-block'))) return;
      e.preventDefault();
      const seekFromX = (cx) => {
        const rect = tl.getBoundingClientRect();
        const ratio = Math.max(0, Math.min(1, (cx - rect.left) / rect.width));
        const outT = ratio * outDurSec();
        const hit = srcTimeAtOutput(outT);
        E.sel = hit.idx; E.activeSeg = hit.idx;
        seekTo(hit.src);
        YK.$$('.seg-block', tl).forEach((b) => b.classList.toggle('active', Number(b.getAttribute('data-seg')) === hit.idx));
      };
      seekFromX(e.clientX);
      const onMove = (me) => seekFromX(me.clientX);
      const onUp = () => {
        window.removeEventListener('mousemove', onMove);
        window.removeEventListener('mouseup', onUp);
        updateTimeline();
        renderPanel();
      };
      window.addEventListener('mousemove', onMove);
      window.addEventListener('mouseup', onUp);
    };

    // 主轨片段手柄
    YK.$$('.seg-handle', tl).forEach((h) => {
      h.onmousedown = (ev) => {
        if (E.busy) return;
        ev.stopPropagation();
        ev.preventDefault();
        const i = Number(h.getAttribute('data-seg'));
        const side = h.getAttribute('data-handle');
        const rect = tl.getBoundingClientRect();
        const totalNow = Math.max(0.001, outDurSec());
        const startX = ev.clientX;
        const orig = { s: E.segs[i].s, e: E.segs[i].e };
        let pushed = false;
        const onMove = (me) => {
          if (E.busy) return;
          if (!pushed) { pushUndo(); pushed = true; }
          const dt = (me.clientX - startX) / rect.width * totalNow * E.speed;
          const seg = E.segs[i];
          if (side === 'l') seg.s = Math.max(0, Math.min(seg.e - 0.1, orig.s + dt));
          else seg.e = Math.min(E.info.duration, Math.max(seg.s + 0.1, orig.e + dt));
          updateTimeline();
          updateTimeLabel();
        };
        const onUp = () => {
          window.removeEventListener('mousemove', onMove);
          window.removeEventListener('mouseup', onUp);
          renderPanel();
        };
        window.addEventListener('mousemove', onMove);
        window.addEventListener('mouseup', onUp);
      };
    });

    // 图层块：点击选中 / 整体拖动平移 / 两端手柄裁剪时间段
    YK.$$('.ov-block', tl).forEach((blk) => {
      blk.onmousedown = (ev) => {
        if (E.busy) return;
        ev.stopPropagation();
        ev.preventDefault();
        const key = blk.getAttribute('data-ov') || '';
        const parts = key.split(':');
        const kind = parts[0], idx = Number(parts[1]);
        const handleEl = ev.target.closest ? ev.target.closest('.ov-handle') : null;
        const side = handleEl ? handleEl.getAttribute('data-ovh') : '';
        if (kind === 'pip') { E.selPip = idx; E.tab = 'audio'; }
        else { E.selText = idx; E.tab = 'text'; }
        renderPanel();
        renderOverlay();
        updateTimeline();
        const rect = tl.getBoundingClientRect();
        const orig = ovRange(kind, idx);
        const startX = ev.clientX;
        const len = orig.end - orig.start;
        let moved = false, pushed = false;
        const onMove = (me) => {
          if (E.busy) return;
          const dt = (me.clientX - startX) / rect.width * orig.outDur;
          if (Math.abs(dt) > 0.005) moved = true;
          if (!moved) return;
          if (!pushed) { pushed = true; pushUndo(); }
          if (side === 'l') setOvRange(kind, idx, orig.start + dt, orig.end, orig.outDur);
          else if (side === 'r') setOvRange(kind, idx, orig.start, orig.end + dt, orig.outDur);
          else {
            const ns = Math.max(0, Math.min(orig.outDur - len, orig.start + dt));
            setOvRange(kind, idx, ns, ns + len, orig.outDur);
          }
          updateTimeline();
          updateOverlayVisibility();
        };
        const onUp = () => {
          window.removeEventListener('mousemove', onMove);
          window.removeEventListener('mouseup', onUp);
          renderPanel();
          updateOverlayVisibility();
        };
        window.addEventListener('mousemove', onMove);
        window.addEventListener('mouseup', onUp);
      };
    });
    updatePlayhead();
  }
  /** 为每个片段懒加载一张源视频缩略图（按片段 id 缓存，拆分/复制后重新取帧） */
  function hydrateSegmentThumbs(tl) {
    if (!tl || !E.path) return;
    YK.$$('.seg-block', tl).forEach((block) => {
      const i = Number(block.getAttribute('data-seg'));
      const seg = E.segs[i];
      if (!seg) return;
      const id = seg.id || ('i' + i);
      const th = YK.$('.seg-thumb', block);
      if (!th) return;
      const cached = segThumbCache.get(id);
      if (cached === undefined) {
        segThumbCache.set(id, 'pending');
        const dur = Math.max(0, seg.e - seg.s);
        const maxT = Math.max(0, ((E.info && E.info.duration) || 0) - 0.05);
        const t = Math.max(0, Math.min(maxT, seg.s + Math.min(0.8, dur * 0.35)));
        let h = 0; const hs = E.path + '|' + id;
        for (let k = 0; k < hs.length; k++) h = (h * 31 + hs.charCodeAt(k)) >>> 0;
        window.api.invoke('media:previewFrame', { filePath: E.path, timeSec: t, key: 'ed' + h.toString(36) }).then((r) => {
          const ok = !!(r && r.ok && r.path);
          const u = ok ? YK.fileUrl(r.path) : '';
          segThumbCache.set(id, u);
          if (!u) return;
          YK.$$('.seg-block').forEach((b) => {
            const bi = Number(b.getAttribute('data-seg'));
            const sg = E.segs[bi];
            if (sg && (sg.id || ('i' + bi)) === id) {
              const el = YK.$('.seg-thumb', b);
              if (el) el.style.backgroundImage = 'url("' + u + '")';
            }
          });
        }).catch(() => { segThumbCache.set(id, ''); });
      } else if (cached && cached !== 'pending') {
        th.style.backgroundImage = 'url("' + cached + '")';
      }
    });
  }
  function updatePlayhead() {
    const ph = YK.$('#edPlayhead');
    if (!ph) return;
    const total = Math.max(0.001, outDurSec());
    const outT = Math.max(0, Math.min(total, srcTimeToOutput(E.curTime)));
    const pct = Math.max(0, Math.min(100, outT / total * 100));
    ph.style.left = pct + '%';
    if (E.playing) {
      const sc = YK.$('#edTlScroll'), tl = YK.$('#edTimeline');
      if (sc && tl && sc.scrollWidth > sc.clientWidth + 4) {
        const x = pct / 100 * tl.scrollWidth;
        if (x < sc.scrollLeft + 24 || x > sc.scrollLeft + sc.clientWidth - 24) {
          sc.scrollLeft = Math.max(0, x - sc.clientWidth * 0.35);
        }
      }
    }
  }

  /* ---------- 分段操作 ---------- */
  function splitAtPlayhead() {
    if (E.busy) return;
    const t = E.curTime;
    let idx = E.segs.findIndex((s) => t > s.s + 0.08 && t < s.e - 0.08);
    if (idx < 0) { YK.toast('请把播放位置移到某个片段中间再分割', 'err'); return; }
    pushUndo();
    const seg = E.segs[idx];
    const right = { id: 's' + (++E.textSeq) + '_' + Date.now().toString(36), s: t, e: seg.e };
    seg.e = t;
    E.segs.splice(idx + 1, 0, right);
    E.sel = idx + 1; E.activeSeg = idx + 1;
    segsChanged();
    YK.toast('已在 ' + fmt(t) + ' 处分割', 'ok');
  }
  function deleteSeg() {
    if (E.busy) return;
    if (E.segs.length <= 1) { YK.toast('至少保留一个片段；可拖动两端裁剪', 'err'); return; }
    if (E.sel < 0) return;
    pushUndo();
    E.segs.splice(E.sel, 1);
    fixSel();
    segsChanged();
  }
  function copySeg() {
    if (E.busy || E.sel < 0) return;
    pushUndo();
    const c = Object.assign({}, E.segs[E.sel], { id: 's' + Date.now().toString(36) });
    E.segs.splice(E.sel + 1, 0, c);
    E.sel = E.sel + 1;
    segsChanged();
  }
  function keepOnlySeg() {
    if (E.busy || E.sel < 0) return;
    pushUndo();
    E.segs = [E.segs[E.sel]];
    E.sel = 0; E.activeSeg = 0;
    segsChanged();
    YK.toast('已仅保留当前片段', 'ok');
  }
  function moveSeg(dir) {
    if (E.busy || E.sel < 0) return;
    const j = E.sel + dir;
    if (j < 0 || j >= E.segs.length) return;
    pushUndo();
    const tmp = E.segs[E.sel]; E.segs[E.sel] = E.segs[j]; E.segs[j] = tmp;
    E.sel = j;
    segsChanged();
  }

  /* ---------- 预览叠层（文本 / PIP） ---------- */
  function overlaySize() {
    const stage = YK.$('#edStage');
    if (!stage) return { w: 0, h: 0 };
    const r = stage.getBoundingClientRect();
    return { w: r.width, h: r.height };
  }
  function pipHFrac(pp, sc) {
    const info = E.info;
    const asp = pp && pp.aspect ? pp.aspect : (16 / 9);
    if (info && info.displayWidth && info.displayHeight) return sc * (info.displayWidth / info.displayHeight) / asp;
    return sc;
  }
  function renderOverlay() {
    const layer = YK.$('#edOverlay');
    if (!layer) return;
    const { w, h } = overlaySize();
    let html = '';
    E.pips.forEach((pp, pi) => {
      const scale = pp.scale;
      const hFrac = pipHFrac(pp, scale);
      const left = pp.x * (1 - scale) * 100;
      const top = pp.y * Math.max(0, 1 - hFrac) * 100;
      html += '<div class="overlay-pip' + (E.tab === 'audio' && E.selPip === pi ? ' active' : '') + '" data-pip="' + pi + '" style="left:' + left + '%;top:' + top + '%;width:' + (scale * 100) + '%">' +
        '<video src="' + YK.esc(YK.fileUrl(pp.path)) + '" muted loop playsinline preload="auto"></video>' +
        '<span class="ov-resize pip" data-pip-resize="' + pi + '">⤡</span></div>';
    });
    E.texts.forEach((t, i) => {
      const px = Math.max(9, Math.round(t.size * (w || 600)));
      const cls = 'overlay-text' + (i === E.selText ? ' active' : '') + (t.outline === false ? ' no-outline' : '') + (t.bgOn ? ' bg-on' : '');
      html += '<div class="' + cls + '" data-text="' + i + '" style="left:' +
        (t.x * 100) + '%;top:' + (t.y * 100) + '%;font-size:' + px + 'px;color:' + t.color + ';transform:translate(-50%,-50%)' + (t.rot ? ' rotate(' + t.rot + 'deg)' : '') +
        ';font-weight:' + (t.kind === 'sticker' ? '400' : '700') + '">' + YK.esc(t.text) +
        (i === E.selText ? '<span class="ov-resize" data-text-resize="' + i + '">⤡</span>' : '') + '</div>';
    });
    layer.innerHTML = html;
    YK.$$('.overlay-text', layer).forEach((el) => {
      el.onmousedown = (ev) => {
        if (E.busy) return;
        ev.preventDefault();
        ev.stopPropagation();
        const i = Number(el.getAttribute('data-text'));
        const t = E.texts[i];
        if (!t) return;
        const handleEl = ev.target.closest ? ev.target.closest('[data-text-resize]') : null;
        const stage = YK.$('#edStage').getBoundingClientRect();
        if (handleEl) {
          // 选中框右下角拖拽缩放：改字号
          const startX = ev.clientX, startY = ev.clientY;
          const orig = t.size;
          let pushed = false;
          const move = (me) => {
            if (E.busy) return;
            if (!pushed) { pushed = true; pushUndo(); }
            const delta = ((me.clientX - startX) + (me.clientY - startY)) / Math.max(120, stage.width) * 1.6;
            t.size = Math.max(0.02, Math.min(0.24, orig + delta));
            el.style.fontSize = Math.round(t.size * (stage.width || 600)) + 'px';
            const lbl = YK.$('#edSizeVal'); if (lbl) lbl.textContent = Math.round(t.size * 100) + '%';
            const sl = YK.$('#edTextSize'); if (sl && document.activeElement !== sl) sl.value = Math.round(t.size * 100);
          };
          const up = () => {
            window.removeEventListener('mousemove', move);
            window.removeEventListener('mouseup', up);
            if (E.tab === 'text') renderPanel();
          };
          window.addEventListener('mousemove', move);
          window.addEventListener('mouseup', up);
          return;
        }
        E.selText = i;
        YK.$$('.overlay-text', layer).forEach((o) => o.classList.toggle('active', Number(o.getAttribute('data-text')) === i));
        updateTimeline();
        let movedUndo = false;
        const move = (me) => {
          if (E.busy) return;
          if (!movedUndo) { movedUndo = true; pushUndo(); }
          t.x = Math.max(0, Math.min(1, (me.clientX - stage.left) / stage.width));
          t.y = Math.max(0, Math.min(1, (me.clientY - stage.top) / stage.height));
          el.style.left = (t.x * 100) + '%';
          el.style.top = (t.y * 100) + '%';
        };
        const up = () => {
          window.removeEventListener('mousemove', move);
          window.removeEventListener('mouseup', up);
          if (E.tab === 'text') renderPanel();
        };
        window.addEventListener('mousemove', move);
        window.addEventListener('mouseup', up);
        if (E.tab === 'text') renderPanel();
      };
    });
    YK.$$('.overlay-pip', layer).forEach((pipEl) => {
      const pi = Number(pipEl.getAttribute('data-pip'));
      pipEl.onmousedown = (ev) => {
        if (E.busy) return;
        ev.preventDefault();
        ev.stopPropagation();
        const pp = E.pips[pi]; if (!pp) return;
        E.selPip = pi;
        const handleEl = ev.target.closest ? ev.target.closest('[data-pip-resize]') : null;
        const stage = YK.$('#edStage').getBoundingClientRect();
        if (handleEl) {
          const startX = ev.clientX, startY = ev.clientY;
          const orig = pp.scale;
          let pushed = false;
          const move = (me) => {
            if (E.busy) return;
            if (!pushed) { pushed = true; pushUndo(); }
            const delta = ((me.clientX - startX) + (me.clientY - startY)) / Math.max(160, stage.width) * 1.3;
            pp.scale = Math.max(0.1, Math.min(0.9, orig + delta));
            const sc = pp.scale, hf = pipHFrac(pp, sc);
            pipEl.style.width = (sc * 100) + '%';
            pipEl.style.left = (pp.x * (1 - sc) * 100) + '%';
            pipEl.style.top = (pp.y * Math.max(0, 1 - hf) * 100) + '%';
            const lbl = YK.$('#edPipScaleVal'); if (lbl) lbl.textContent = Math.round(sc * 100) + '%';
            const sl = YK.$('#edPipScale'); if (sl) sl.value = Math.round(sc * 100);
          };
          const up = () => {
            window.removeEventListener('mousemove', move);
            window.removeEventListener('mouseup', up);
            if (E.tab === 'audio') renderPanel();
          };
          window.addEventListener('mousemove', move);
          window.addEventListener('mouseup', up);
          return;
        }
        const scale = pp.scale;
        const hFrac = pipHFrac(pp, scale);
        let movedUndo = false;
        const move = (me) => {
          if (E.busy) return;
          if (!movedUndo) { movedUndo = true; pushUndo(); }
          const rx = (me.clientX - stage.left) / stage.width - scale / 2;
          const ry = (me.clientY - stage.top) / stage.height - hFrac / 2;
          pp.x = Math.max(0, Math.min(1, rx / Math.max(0.01, 1 - scale)));
          pp.y = Math.max(0, Math.min(1, ry / Math.max(0.01, 1 - hFrac)));
          pipEl.style.left = (pp.x * (1 - scale) * 100) + '%';
          pipEl.style.top = (pp.y * Math.max(0, 1 - hFrac) * 100) + '%';
        };
        const up = () => {
          window.removeEventListener('mousemove', move);
          window.removeEventListener('mouseup', up);
          if (E.tab === 'audio') renderPanel();
        };
        window.addEventListener('mousemove', move);
        window.addEventListener('mouseup', up);
        if (E.tab === 'audio') renderPanel();
      };
    });
    updateOverlayVisibility();
  }
  function updateOverlay() { renderOverlay(); }
  function updateOverlayVisibility() {
    // 文本 / 画中画按时间段（输出时间）隐藏
    const layer = YK.$('#edOverlay');
    if (!layer) return;
    const outSec = outputTimeOf(E.curTime);
    YK.$$('.overlay-text', layer).forEach((el) => {
      const i = Number(el.getAttribute('data-text'));
      const t = E.texts[i];
      if (!t) return;
      const t0 = (t.startMs || 0) / 1000, t1 = (t.endMs || 0) / 1000;
      const visible = (t0 <= 0.001 || outSec >= t0 - 0.02) && (t1 <= 0 || outSec <= t1 + 0.02);
      el.classList.toggle('out-time', !visible);
    });
    YK.$$('.overlay-pip', layer).forEach((pipEl) => {
      const pp = E.pips[Number(pipEl.getAttribute('data-pip'))];
      if (!pp) return;
      const p0 = (pp.startMs || 0) / 1000, p1 = (pp.endMs || 0) / 1000;
      const visible = (p0 <= 0.001 || outSec >= p0 - 0.02) && (p1 <= 0 || outSec <= p1 + 0.02);
      pipEl.style.visibility = visible ? 'visible' : 'hidden';
    });
    syncPipPlayback();
  }
  /** 画中画预览：跟随主播放器播放/暂停、倍速与时间位置，不再各自循环 */
  function syncPipPlayback() {
    const layer = YK.$('#edOverlay');
    if (!layer) return;
    const outSec = outputTimeOf(E.curTime);
    YK.$$('.overlay-pip', layer).forEach((pipEl) => {
      const pp = E.pips[Number(pipEl.getAttribute('data-pip'))];
      const v = pipEl.querySelector('video');
      if (!pp || !v) return;
      const p0 = (pp.startMs || 0) / 1000, p1 = (pp.endMs || 0) / 1000;
      const visible = (p0 <= 0.001 || outSec >= p0 - 0.02) && (p1 <= 0 || outSec <= p1 + 0.02);
      if (!visible) {
        if (!v.paused) { try { v.pause(); } catch (e) { /* ignore */ } }
        return;
      }
      const elapsed = Math.max(0, outSec - (p0 > 0.001 ? p0 : 0));
      const dur = (Number.isFinite(v.duration) && v.duration > 0.05) ? v.duration : 0;
      const want = dur > 0 ? (elapsed % dur) : elapsed;
      try { v.playbackRate = clampRate(E.speed); v.volume = 0; } catch (e) { /* ignore */ }
      if (E.playing) {
        if (v.paused) {
          try { v.currentTime = want; } catch (e) { /* ignore */ }
          v.play().catch(() => {});
        } else if (Math.abs(v.currentTime - want) > 0.35) {
          try { v.currentTime = want; } catch (e) { /* ignore */ }
        }
      } else {
        if (!v.paused) { try { v.pause(); } catch (e) { /* ignore */ } }
        if (Math.abs(v.currentTime - want) > 0.05) { try { v.currentTime = want; } catch (e) { /* ignore */ } }
      }
    });
  }
  function outputTimeOf(srcTime) {
    let acc = 0;
    for (let i = 0; i < E.segs.length; i++) {
      const seg = E.segs[i];
      if (i > 0) acc += (seg.gapBeforeMs || 0) / 1000;
      if (srcTime >= seg.s && srcTime <= seg.e) return acc + (srcTime - seg.s) / E.speed;
      acc += (seg.e - seg.s) / E.speed;
    }
    return acc;
  }

  /* ---------- 右侧面板 ---------- */
  function renderEdResult() {
    const slot = YK.$('#edResSlot');
    if (!slot) return;
    if (E.busy || !E.result) { slot.innerHTML = ''; return; }
    slot.innerHTML = YK.toolResult({
      path: E.result, kind: 'video', title: '剪辑成片',
      actions: ['save', 'reveal', 'play']
    });
    YK.bindToolResult(slot, { path: E.result, title: E.name || '剪辑成片', kind: 'video' });
  }

  function renderPanel() {
    const panel = YK.$('#edPanel');
    if (!panel) return;
    if (E.result && E.resultState && snapState() !== E.resultState) invalidateResult();
    renderEdResult();
    const tabs = [['edit', '剪辑'], ['visual', '画面'], ['text', '文本'], ['audio', '配乐与画中画'], ['export', '导出']];
    let html = '<div class="option-tabs">' + tabs.map(([k, n]) =>
      '<button class="option-tab' + (E.tab === k ? ' active' : '') + '" data-etab="' + k + '">' + n + '</button>').join('') + '</div>';
    if (E.busy || (E.msg && !E.result)) {
      html += '<div class="progress-panel"><div class="row between"><span class="small sub">' + (E.busy ? '正在导出…' : '导出结果') + '</span>' +
        '<div class="row"><b class="mono ed-pct" id="edPct">' + Math.round(E.pct || 0) + '%</b>' +
        (E.busy ? '<button class="btn tiny danger" id="edCancel">取消</button>' : '') + '</div></div>' +
        '<div class="progress-bar"><i id="edBar" style="width:' + (E.pct || 0) + '%"></i></div>' +
        '<div class="result-msg ' + (E.msgType || '') + '">' + YK.esc(E.msg || '') + '</div>' +
        '</div>';
    }
    html += '<div class="option-pane active"' + (E.busy ? ' style="pointer-events:none;opacity:.55"' : '') + '>';
    if (E.tab === 'edit') {
      html += '<div class="col">';
      html += '<div class="field"><label>播放速度</label><div class="chips">' +
        [0.25, 0.5, 0.75, 1, 1.25, 1.5, 2, 3, 4].map((r) =>
          '<button class="chip click' + (E.speed === r ? ' active' : '') + '" data-speed="' + r + '">' + r + 'x</button>').join('') + '</div></div>';
      html += '<div class="field"><label>成片时长</label><div class="row"><span class="badge neutral">' + fmt(totalSegDur()) + ' → ' + fmt(outDurSec()) + '</span>' +
        '<span class="muted small">共 ' + E.segs.length + ' 段</span></div></div>';
      {
        const sg = E.segs[E.sel] ? Math.max(0, E.segs[E.sel].gapBeforeMs || 0) : 0;
        html += '<div class="field"><label>段前留缝（黑场）</label><div class="row wrap">' +
          '<span class="small ' + (sg > 0 ? 'sub' : 'muted') + '">' + (E.sel === 0 ? '首段不可留缝' : (sg > 0 ? sg / 1000 + ' 秒（导出为黑场，去原音）' : '未留缝')) + '</span>' +
          '<button class="btn tiny" data-gap="-">−0.5s</button><button class="btn tiny" data-gap="+">+0.5s</button><button class="btn tiny" data-gap="clear">清除</button></div></div>';
      }
      html += '<div class="inline-note">• 点击时间轴定位播放位置，点「分割」切成多段<br>• 选中片段后可删除 / 复制 / 仅保留 / 前后移动<br>• 拖动选中片段两端的手柄裁剪起止点<br>• 撤销 / 重做可回退片段、文字、配乐与画面调整</div>';
      html += '<div class="field"><label>输出文件名</label><input class="input" id="edName" value="' + YK.esc(E.name) + '"></div>';
      html += '<button class="btn primary" id="edGoExport">下一步：导出设置 →</button>';
      html += '</div>';
    } else if (E.tab === 'visual') {
      html += '<div class="col">';
      html += '<div class="field"><label>画幅比例（居中裁剪）</label><div class="chips">' +
        [['', '原画幅'], ['1:1', '1:1'], ['4:3', '4:3'], ['16:9', '16:9'], ['9:16', '9:16'], ['3:4', '3:4'], ['21:9', '21:9']].map(([k, n]) =>
          '<button class="chip click' + (E.cropRatio === k ? ' active' : '') + '" data-ratio="' + k + '">' + n + '</button>').join('') + '</div></div>';
      html += '<div class="field"><label>旋转 / 镜像</label><div class="row wrap">' +
        '<button class="btn small" id="edRotL">↺ 左转 90°</button><button class="btn small" id="edRotR">↻ 右转 90°</button>' +
        '<button class="btn small" id="edRot180">旋转 180°</button>' +
        '<button class="btn small' + (E.mirror ? ' active' : '') + '" id="edMirror">水平镜像</button>' +
        '<span class="badge neutral">当前 ' + E.rotate + '°</span></div></div>';
      html += '<div class="field"><label>滤镜</label><div class="chips">' +
        FILTERS.map(([k, n]) => '<button class="chip click' + (E.filterKey === k ? ' active' : '') + '" data-filter="' + k + '">' + n + '</button>').join('') + '</div></div>';
      if (E.filterKey !== 'original') {
        html += '<div class="field"><label>滤镜强度 <b id="edFSVal">' + E.filterStrength + '%</b></label>' +
          '<input type="range" id="edFS" min="0" max="100" value="' + E.filterStrength + '" style="accent-color:var(--accent)"></div>';
      }
      html += '<div class="field"><div class="row between"><label style="margin:0">画面调色</label><button class="btn tiny ghost" id="edAdjReset">恢复默认</button></div>' +
        '<div class="adj-row"><span>亮度</span><input type="range" id="edBright" min="-50" max="50" step="1" value="' + (E.brightness || 0) + '"><b id="edBrightVal">' + (E.brightness > 0 ? '+' : '') + (E.brightness || 0) + '</b></div>' +
        '<div class="adj-row"><span>对比度</span><input type="range" id="edContrast" min="-50" max="50" step="1" value="' + (E.contrast || 0) + '"><b id="edContrastVal">' + (E.contrast > 0 ? '+' : '') + (E.contrast || 0) + '</b></div>' +
        '<div class="adj-row"><span>饱和度</span><input type="range" id="edSat" min="-50" max="50" step="1" value="' + (E.saturation || 0) + '"><b id="edSatVal">' + (E.saturation > 0 ? '+' : '') + (E.saturation || 0) + '</b></div>' +
        '<div class="inline-note">预览实时生效；导出时由 FFmpeg 按相同数值精确处理。</div></div>';
      html += '<div class="field"><label>成片分辨率</label><div class="size-options">' +
        [['source', '跟随源片 ' + E.info.displayWidth + '×' + E.info.displayHeight], ['2160', '4K · 2160P'], ['1440', '2K · 1440P'], ['1080', '1080P'], ['720', '720P'], ['480', '480P']].map(([k, n]) =>
          '<div class="size-option' + (E.resolution === k ? ' active' : '') + '" data-res="' + k + '">' + n + '</div>').join('') + '</div>' +
        '<label class="row small sub" style="gap:8px;margin-top:2px"><input type="checkbox" id="edAllowUp"' + (E.allowUpscale ? ' checked' : '') + '> 源片小于目标分辨率时放大到目标（较慢）</label></div>';
      html += '</div>';
    } else if (E.tab === 'text') {
      html += '<div class="col">';
      html += '<div class="row wrap"><button class="btn small primary" id="edAddText">' + YK.icons.plus + ' 添加文字</button>' +
        '<button class="btn small" id="edImportSub" title="导入 SRT / ASS / VTT 为文字图层，导出即烧录">导入字幕</button>' +
        '<span class="muted small">贴纸：</span>' + EMOJIS.map((e) => '<button class="btn tiny ghost" data-emoji="' + e + '">' + e + '</button>').join('') + '</div>';
      if (E.texts.length === 0) {
        html += '<div class="inline-note">还没有文字或贴纸。添加后可直接在预览画面上拖动到任意位置。</div>';
      } else {
        html += '<div class="list-scroll">' + E.texts.map((t, i) =>
          '<div class="list-item' + (i === E.selText ? ' active' : '') + '" data-seltext="' + i + '">' +
          '<span class="li-title">' + (t.kind === 'sticker' ? '贴纸 ' : '文字 ') + YK.esc(t.text) + '</span>' +
          '<button class="btn tiny danger" data-deltext="' + i + '">删</button></div>').join('') + '</div>';
      }
      if (E.selText >= 0 && E.texts[E.selText]) {
        const t = E.texts[E.selText];
        html += '<div class="card soft" style="padding:12px"><div class="col">';
        html += '<div class="row wrap"><button class="btn tiny" id="edDupText">复制图层</button>' +
          '<button class="btn tiny" id="edSplitText">播放头处分割</button>' +
          '<button class="btn tiny danger" id="edDelText">删除图层</button></div>';
        if (t.kind !== 'sticker') {
          html += '<div class="field"><label>文字内容</label><textarea class="input" id="edTextVal" style="min-height:52px">' + YK.esc(t.text) + '</textarea></div>';
        }
        html += '<div class="field"><label>字号（占画面宽度 <b id="edSizeVal">' + Math.round(t.size * 100) + '%</b>）</label>' +
          '<input type="range" id="edTextSize" min="2" max="20" value="' + Math.round(t.size * 100) + '" style="accent-color:var(--accent)"></div>';
        if (t.kind !== 'sticker') {
          html += '<div class="field"><label>旋转 <b id="edRotVal">' + (t.rot || 0) + '°</b></label>' +
            '<input type="range" id="edTextRot" min="-180" max="180" step="1" value="' + (t.rot || 0) + '" style="accent-color:var(--accent)">' +
            '<div class="row"><button class="btn tiny" data-trot="0">0°</button><button class="btn tiny" data-trot="-15">-15°</button><button class="btn tiny" data-trot="15">+15°</button><button class="btn tiny" data-trot="-90">-90°</button><button class="btn tiny" data-trot="90">+90°</button></div></div>';
          html += '<div class="field"><label>颜色</label><div class="swatch-row">' +
            COLORS.map((c) => '<div class="swatch' + (t.color.toUpperCase() === c.toUpperCase() ? ' active' : '') + '" data-tcolor="' + c + '" style="background:' + c + '"></div>').join('') + '</div></div>';
          html += '<div class="field"><label>文字样式</label><div class="chips">' +
            '<button class="chip click' + (t.outline !== false ? ' active' : '') + '" id="edTxtOutline">黑边描边</button>' +
            '<button class="chip click' + (t.bgOn ? ' active' : '') + '" id="edTxtBg">半透明底衬</button>' +
            '</div></div>';
        }
        html += '<div class="field"><label>出现时间段（输出时间，秒；结束留空或 0 表示到片尾）</label><div class="row">' +
          '<input class="input" id="edTStart" type="number" min="0" step="0.1" placeholder="开始秒" value="' + (t.startMs > 0 ? (t.startMs / 1000).toFixed(1) : '') + '">' +
          '<input class="input" id="edTEnd" type="number" min="0" step="0.1" placeholder="结束秒" value="' + (t.endMs > 0 ? (t.endMs / 1000).toFixed(1) : '') + '">' +
          '<button class="btn tiny" id="edTSetStart">起点</button><button class="btn tiny" id="edTSetEnd">终点</button></div></div>';
        html += '<div class="inline-note">在预览画面里直接拖动文字调整位置，拖右下角 ⤡ 缩放；也可拖时间轴对应图层块两端裁剪时间段。</div>';
        html += '</div></div>';
      }
      html += '</div>';
    } else if (E.tab === 'audio') {
      html += '<div class="col">';
      html += '<div class="field"><label>原声</label><div class="row wrap">' +
        '<label class="row small sub" style="gap:8px"><input type="checkbox" id="edMuted"' + (E.muted ? ' checked' : '') + '> 静音</label>' +
        '<span class="small sub">音量 <b id="edVolVal">' + Math.round(E.volume * 100) + '%</b></span></div>' +
        '<input type="range" id="edVol" min="0" max="200" value="' + Math.round(E.volume * 100) + '" style="accent-color:var(--accent)"' + (E.muted ? ' disabled' : '') + '>' +
        (E.muted ? '<div class="inline-note" style="margin-top:6px">' + (E.bgmPath ? '原声已静音，导出时仅保留背景音乐。' : '原声已静音，成片将不包含音频。') + '</div>' : '') +
        '</div>';
      html += '<div class="field"><label>背景音乐（BGM）</label><div class="row wrap">' +
        '<button class="btn small" id="edPickBgm">' + (E.bgmPath ? '更换配乐' : '选择配乐') + '</button>' +
        (E.bgmPath ? '<span class="badge neutral" style="max-width:150px;overflow:hidden;text-overflow:ellipsis">' + YK.esc(E.bgmName) + '</span><button class="btn small danger" id="edClearBgm">移除</button>' : '') +
        '</div>' +
        (E.bgmPath ? '<div class="row"><span class="small sub">配乐音量 <b id="edBgmVolVal">' + Math.round(E.bgmVol * 100) + '%</b></span></div>' +
          '<input type="range" id="edBgmVol" min="0" max="200" value="' + Math.round(E.bgmVol * 100) + '" style="accent-color:var(--accent)">' +
          '<div class="field" style="margin-top:4px"><label>配乐淡入 / 淡出（点按循环 关 / 1 / 2 / 3 秒）</label><div class="row wrap">' +
          '<button class="btn small' + (E.bgmFadeIn > 0 ? ' active' : '') + '" data-fade="in">淡入 ' + (E.bgmFadeIn > 0 ? E.bgmFadeIn + ' 秒' : '关') + '</button>' +
          '<button class="btn small' + (E.bgmFadeOut > 0 ? ' active' : '') + '" data-fade="out">淡出 ' + (E.bgmFadeOut > 0 ? E.bgmFadeOut + ' 秒' : '关') + '</button>' +
          '</div>' +
          '<label class="row small sub" style="gap:8px;margin-top:10px"><input type="checkbox" id="edBgmDuck"' + (E.bgmDuck !== false ? ' checked' : '') + '> 自动闪避（原声出现时自动压低配乐）</label>' +
          '<div class="inline-note">配乐会循环铺满成片；淡入从开头生效，淡出在片尾结束前生效。</div></div>' : '') +
        '</div>';
      {
        html += '<div class="field"><label>画中画（最多 4 路）</label><div class="row wrap">' +
          '<button class="btn small" id="edPickPip">' + (E.pips.length ? '添加画中画' : '选择画中画视频') + '</button>' +
          '<span class="muted small">已添加 ' + E.pips.length + '/4</span></div>';
        if (E.pips.length) {
          html += '<div class="list-scroll" style="margin-top:6px">' + E.pips.map((pp, i) =>
            '<div class="list-item' + (i === E.selPip ? ' active' : '') + '" data-selpip="' + i + '">' +
            '<span class="li-title">画中画 ' + (i + 1) + ' · ' + YK.esc(pp.name || '') + '</span></div>').join('') + '</div>';
          const sp = E.pips[E.selPip];
          if (sp) {
            html += '<div class="row"><span class="small sub">画中画大小 <b id="edPipScaleVal">' + Math.round(sp.scale * 100) + '%</b></span></div>' +
              '<input type="range" id="edPipScale" min="10" max="90" value="' + Math.round(sp.scale * 100) + '" style="accent-color:var(--accent)">' +
              '<div class="field" style="margin-top:4px"><label>出现时间段（输出时间，秒；结束留空或 0 表示到片尾）</label><div class="row">' +
              '<input class="input" id="edPStart" type="number" min="0" step="0.1" placeholder="开始秒" value="' + (sp.startMs > 0 ? (sp.startMs / 1000).toFixed(1) : '') + '">' +
              '<input class="input" id="edPEnd" type="number" min="0" step="0.1" placeholder="结束秒" value="' + (sp.endMs > 0 ? (sp.endMs / 1000).toFixed(1) : '') + '">' +
              '<button class="btn tiny" id="edPSetStart">起点</button><button class="btn tiny" id="edPSetEnd">终点</button>' +
              '<button class="btn tiny danger" id="edClearPip">移除</button></div></div>';
          }
          html += '<div class="inline-note">在预览画面拖动小窗调整位置、拖右下角 ⤡ 缩放；可拖时间轴对应「画中画 N」图层块裁剪时间段（小窗音频不混入成片）。</div>';
        }
        html += '</div>';
      }
      html += '<div class="field"><label>提取音频</label><div class="row wrap">' +
        '<button class="btn small" id="edExtractAudio" ' + (E.audioBusy ? 'disabled' : '') + '>' + (E.audioBusy ? '提取中…' : '提取源视频音频为 M4A') + '</button>' +
        '</div></div>';
      html += '</div>';
    } else if (E.tab === 'export') {
      html += '<div class="col">';
      html += '<div class="field"><label>输出文件名</label><input class="input" id="edName" value="' + YK.esc(E.name) + '"></div>';
      html += '<div class="field"><label>分辨率</label><div class="size-options">' +
        [['source', '跟随源片'], ['2160', '4K · 2160P'], ['1440', '2K · 1440P'], ['1080', '1080P'], ['720', '720P'], ['480', '480P']].map(([k, n]) =>
          '<div class="size-option' + (E.resolution === k ? ' active' : '') + '" data-res="' + k + '">' + n + '</div>').join('') + '</div>' +
        '<label class="row small sub" style="gap:8px;margin-top:2px"><input type="checkbox" id="edAllowUp"' + (E.allowUpscale ? ' checked' : '') + '> 源片小于目标分辨率时放大到目标（较慢）</label>' +
        '<label class="row small sub" style="gap:8px;margin-top:4px"><input type="checkbox" id="edOrigDirect"' + (E.origDirect ? ' checked' : '') + '> 原画直出（不重编码，仅整段无编辑时生效，画质无损且最快）</label>' +
        (E.origDirect && !canOrigDirect() ? '<div class="inline-note">当前存在剪辑/滤镜/文本/配乐或参数变更，将自动改为常规重编码导出。</div>' : '') + '</div>';
      html += '<div class="field"><label>帧率</label><div class="chips">' +
        [[0, '跟随源片'], [24, '24 fps'], [25, '25 fps'], [30, '30 fps'], [50, '50 fps'], [60, '60 fps']].map(([k, n]) =>
          '<button class="chip click' + (E.fps === k ? ' active' : '') + '" data-fps="' + k + '">' + n + '</button>').join('') + '</div></div>';
      html += '<div class="field"><label>画质</label><div class="chips">' +
        [['low', '较低 · 文件小'], ['mid', '推荐 · 均衡'], ['high', '较高 · 更清晰']].map(([k, n]) =>
          '<button class="chip click' + (E.bitrate === k ? ' active' : '') + '" data-br="' + k + '">' + n + '</button>').join('') + '</div></div>';
      html += '<div class="field"><label>配置预览</label><div class="row wrap">' +
        '<span class="badge neutral">' + E.segs.length + ' 段</span>' +
        '<span class="badge neutral">时长 ' + fmt(outDurSec()) + '</span>' +
        '<span class="badge neutral">' + E.speed + 'x</span>' +
        (E.cropRatio ? '<span class="badge neutral">画幅 ' + E.cropRatio + '</span>' : '') +
        (E.rotate ? '<span class="badge neutral">旋转 ' + E.rotate + '°</span>' : '') +
        (E.mirror ? '<span class="badge neutral">镜像</span>' : '') +
        (E.filterKey !== 'original' ? '<span class="badge neutral">滤镜</span>' : '') +
        ((E.brightness || E.contrast || E.saturation) ? '<span class="badge neutral">调色</span>' : '') +
        (E.texts.length ? '<span class="badge neutral">' + E.texts.length + ' 文本</span>' : '') +
        (E.bgmPath ? '<span class="badge neutral">配乐' + ((E.bgmFadeIn > 0 || E.bgmFadeOut > 0) ? ' · 淡入' + E.bgmFadeIn + 's/淡出' + E.bgmFadeOut + 's' : '') + (E.bgmDuck === false ? ' · 不闪避' : '') + '</span>' : '') +
        (E.pips.length ? '<span class="badge neutral">画中画 ×' + E.pips.length + '</span>' : '') +
        (totalGapSec() > 0 ? '<span class="badge neutral">留缝 ' + totalGapSec().toFixed(1) + 's</span>' : '') +
        (E.allowUpscale && E.resolution !== 'source' ? '<span class="badge neutral">允许放大</span>' : '') +
        (E.origDirect ? '<span class="badge neutral">' + (canOrigDirect() ? '原画直出' : '原画直出(将回退重编码)') + '</span>' : '') +
        (E.muted ? '<span class="badge neutral">静音</span>' : '') +
        '<span class="badge neutral">预计体积 ' + (E.origDirect && canOrigDirect() ? '≈ 源文件大小' : '约 ' + estSizeMB().toFixed(1) + ' MB') + '</span>' +
        '</div></div>';
      html += '<div class="row wrap"><button class="btn primary" id="edExport" ' + (E.busy ? 'disabled' : '') + '>' + (E.busy ? '导出中…' : '导出成片') + '</button>' +
        '<button class="btn small" id="edSaveFrame" ' + (E.busy ? 'disabled' : '') + '>导出当前帧 PNG</button></div>';
      html += '<div class="inline-note">「导出当前帧」按播放头位置输出原始分辨率 PNG 截图，不受滤镜/文字/配乐影响。</div>';
      html += '</div>';
    }
    html += '</div>';

    panel.innerHTML = html;
    bindPanel();
    applyPreviewVisual();
    syncBusyUi();
  }

  function bindPanel() {
    const panel = YK.$('#edPanel');
    YK.$$('[data-etab]', panel).forEach((el) => el.onclick = () => { E.tab = el.getAttribute('data-etab'); renderPanel(); });
    const nameEl = YK.$('#edName', panel);
    if (nameEl) nameEl.oninput = () => { E.name = nameEl.value; invalidateResult(); };
    YK.$$('[data-speed]', panel).forEach((el) => el.onclick = () => {
      if (E.busy) return;
      const r = Number(el.getAttribute('data-speed'));
      if (E.speed === r) return;
      pushUndo();
      E.speed = r;
      const v = video(); if (v) v.playbackRate = clampRate(E.speed);
      renderPanel(); updateTimeLabel(); syncPipPlayback();
    });
    YK.$$('[data-gap]', panel).forEach((el) => el.onclick = () => {
      if (E.busy) return;
      const seg = E.segs[E.sel]; if (!seg) return;
      if (E.sel === 0) { YK.toast('首段前不能留缝', 'err'); return; }
      const a = el.getAttribute('data-gap');
      const cur = Math.max(0, seg.gapBeforeMs || 0);
      const next = a === 'clear' ? 0 : Math.max(0, Math.min(10000, cur + (a === '+' ? 500 : -500)));
      if (next === cur) return;
      pushUndo();
      seg.gapBeforeMs = next;
      renderPanel(); updateTimeline(); updateTimeLabel();
    });
    YK.$('#edGoExport', panel) && (YK.$('#edGoExport').onclick = () => { E.tab = 'export'; renderPanel(); });
    YK.$$('[data-ratio]', panel).forEach((el) => el.onclick = () => {
      if (E.busy) return;
      const k = el.getAttribute("data-ratio");
      if (E.cropRatio === k) return;
      pushUndo();
      E.cropRatio = k; renderPanel(); renderOverlay();
    });
    const rotateBy = (deg) => {
      if (E.busy) return;
      pushUndo();
      E.rotate = (E.rotate + deg) % 360; renderPanel(); renderOverlay();
    };
    YK.$('#edRotL', panel) && (YK.$('#edRotL').onclick = () => rotateBy(270));
    YK.$('#edRotR', panel) && (YK.$('#edRotR').onclick = () => rotateBy(90));
    YK.$('#edRot180', panel) && (YK.$('#edRot180').onclick = () => rotateBy(180));
    YK.$('#edMirror', panel) && (YK.$('#edMirror').onclick = () => { if (E.busy) return; pushUndo(); E.mirror = !E.mirror; renderPanel(); renderOverlay(); });
    YK.$$('[data-filter]', panel).forEach((el) => el.onclick = () => {
      if (E.busy) return;
      const k = el.getAttribute('data-filter');
      if (E.filterKey === k) return;
      pushUndo();
      E.filterKey = k; renderPanel(); renderOverlay();
    });
    const fs = YK.$('#edFS', panel);
    if (fs) {
      fs.oninput = () => { E.filterStrength = Number(fs.value); const v = YK.$('#edFSVal'); if (v) v.textContent = E.filterStrength + '%'; applyPreviewVisual(); };
      undoableInput(fs);
    }
    const bindAdj = (id, key, valId) => {
      const el = YK.$(id, panel); if (!el) return;
      el.oninput = () => {
        E[key] = Number(el.value);
        const lbl = YK.$(valId); if (lbl) lbl.textContent = (E[key] > 0 ? '+' : '') + E[key];
        applyPreviewVisual();
      };
      undoableInput(el);
    };
    bindAdj('#edBright', 'brightness', '#edBrightVal');
    bindAdj('#edContrast', 'contrast', '#edContrastVal');
    bindAdj('#edSat', 'saturation', '#edSatVal');
    YK.$('#edAdjReset', panel) && (YK.$('#edAdjReset').onclick = () => {
      if (E.busy) return;
      if (!E.brightness && !E.contrast && !E.saturation) return;
      pushUndo();
      E.brightness = 0; E.contrast = 0; E.saturation = 0; renderPanel(); renderOverlay();
    });
    YK.$$('[data-res]', panel).forEach((el) => el.onclick = () => {
      if (E.busy) return;
      const k = el.getAttribute('data-res');
      if (E.resolution === k) return;
      pushUndo(); E.resolution = k; renderPanel();
    });
    const allowUp = YK.$('#edAllowUp', panel);
    if (allowUp) allowUp.onchange = () => { if (allowUp.checked === E.allowUpscale) return; pushUndo(); E.allowUpscale = allowUp.checked; };
    const origDir = YK.$('#edOrigDirect', panel);
    if (origDir) origDir.onchange = () => { if (origDir.checked === E.origDirect) return; pushUndo(); E.origDirect = origDir.checked; renderPanel(); };
    YK.$$('[data-fps]', panel).forEach((el) => el.onclick = () => {
      if (E.busy) return;
      const k = Number(el.getAttribute('data-fps'));
      if (E.fps === k) return;
      pushUndo(); E.fps = k; renderPanel();
    });
    YK.$$('[data-br]', panel).forEach((el) => el.onclick = () => {
      if (E.busy) return;
      const k = el.getAttribute('data-br');
      if (E.bitrate === k) return;
      pushUndo(); E.bitrate = k; renderPanel();
    });

    // 文本
    YK.$('#edAddText', panel) && (YK.$('#edAddText').onclick = () => addTextOverlay('默认文字', 'text', 0.07));
    YK.$('#edImportSub', panel) && (YK.$('#edImportSub').onclick = pickSubtitleIntoEditor);
    YK.$$('[data-emoji]', panel).forEach((el) => el.onclick = () => addTextOverlay(el.getAttribute('data-emoji'), 'sticker', 0.14));
    YK.$('#edDupText', panel) && (YK.$('#edDupText').onclick = duplicateTextOverlay);
    YK.$('#edSplitText', panel) && (YK.$('#edSplitText').onclick = splitTextOverlay);
    YK.$('#edDelText', panel) && (YK.$('#edDelText').onclick = deleteTextOverlay);
    YK.$('#edTxtOutline', panel) && (YK.$('#edTxtOutline').onclick = () => {
      if (E.busy) return;
      const t = E.texts[E.selText]; if (!t) return;
      pushUndo();
      t.outline = t.outline === false;
      lastTxtStyle.outline = t.outline;
      renderPanel(); renderOverlay();
    });
    YK.$('#edTxtBg', panel) && (YK.$('#edTxtBg').onclick = () => {
      if (E.busy) return;
      const t = E.texts[E.selText]; if (!t) return;
      pushUndo();
      t.bgOn = !t.bgOn;
      lastTxtStyle.bgOn = t.bgOn;
      renderPanel(); renderOverlay();
    });
    YK.$$('[data-seltext]', panel).forEach((el) => el.onclick = (e) => {
      if (e.target.getAttribute('data-deltext') !== null) return;
      E.selText = Number(el.getAttribute('data-seltext')); renderPanel(); renderOverlay();
    });
    YK.$$('[data-deltext]', panel).forEach((el) => el.onclick = (e) => {
      e.stopPropagation();
      if (E.busy) return;
      const i = Number(el.getAttribute('data-deltext'));
      if (!E.texts[i]) return;
      pushUndo();
      E.texts.splice(i, 1);
      if (E.selText >= E.texts.length) E.selText = E.texts.length - 1;
      renderPanel(); renderOverlay(); updateTimeline();
    });
    const tv = YK.$('#edTextVal', panel);
    if (tv) {
      let textArmed = true;
      tv.oninput = () => {
        if (E.busy) return;
        const t = E.texts[E.selText]; if (!t) return;
        if (textArmed) { textArmed = false; pushUndo(); }
        t.text = tv.value;
        renderOverlay();
        const li = panel.querySelector('[data-seltext="' + E.selText + '"] .li-title');
        if (li) li.textContent = (t.kind === 'sticker' ? '贴纸 ' : '文字 ') + tv.value;
        const lab = YK.$('.ov-block[data-ov="text:' + E.selText + '"] .ov-label');
        if (lab) {
          const raw = String(tv.value || '').replace(/\s+/g, ' ');
          lab.textContent = '文字 ' + (raw.length > 8 ? raw.slice(0, 8) + '…' : raw);
        }
      };
      tv.addEventListener('change', () => { textArmed = true; });
    }
    const tr = YK.$('#edTextRot', panel);
    if (tr) {
      tr.oninput = () => {
        const t = E.texts[E.selText]; if (!t) return;
        t.rot = Number(tr.value);
        const lbl = YK.$('#edRotVal'); if (lbl) lbl.textContent = t.rot + '°';
        renderOverlay();
      };
      undoableInput(tr);
    }
    YK.$$('[data-trot]', panel).forEach((el) => el.onclick = () => {
      if (E.busy) return;
      const t = E.texts[E.selText]; if (!t) return;
      const r = Number(el.getAttribute('data-trot'));
      if (Number(t.rot) === r) return;
      pushUndo();
      t.rot = r;
      renderPanel(); renderOverlay();
    });
    const ts = YK.$('#edTextSize', panel);
    if (ts) {
      ts.oninput = () => {
        const t = E.texts[E.selText]; if (!t) return;
        t.size = Number(ts.value) / 100;
        const lbl = YK.$('#edSizeVal'); if (lbl) lbl.textContent = ts.value + '%';
        renderOverlay();
      };
      undoableInput(ts);
    }
    YK.$$('[data-tcolor]', panel).forEach((el) => el.onclick = () => {
      if (E.busy) return;
      const t = E.texts[E.selText]; if (!t) return;
      const c = el.getAttribute('data-tcolor');
      if (String(t.color).toUpperCase() === String(c).toUpperCase()) return;
      pushUndo();
      t.color = c; renderPanel(); renderOverlay();
    });
    const tS = YK.$('#edTStart', panel), tE = YK.$('#edTEnd', panel);
    const applyTimeRange = () => {
      if (E.busy) return;
      const t = E.texts[E.selText]; if (!t) return;
      const s0 = Math.max(0, Math.round((Number(tS && tS.value) || 0) * 1000));
      let e0 = Math.round((Number(tE && tE.value) || 0) * 1000);
      if (e0 > 0 && e0 <= s0 + 50) { e0 = s0 + 100; if (tE) tE.value = (e0 / 1000).toFixed(1); }
      if (t.startMs === s0 && t.endMs === e0) return;
      pushUndo();
      t.startMs = s0; t.endMs = e0;
      updateOverlayVisibility(); updateTimeline();
    };
    if (tS) tS.onchange = applyTimeRange;
    if (tE) tE.onchange = applyTimeRange;
    YK.$('#edTSetStart', panel) && (YK.$('#edTSetStart').onclick = () => {
      if (E.busy) return;
      const t = E.texts[E.selText]; if (!t) return;
      const ns = Math.round(outputTimeOf(E.curTime) * 1000);
      if (t.startMs === ns) return;
      pushUndo();
      t.startMs = ns;
      const v = YK.$('#edTStart'); if (v) v.value = (t.startMs / 1000).toFixed(1);
      updateOverlayVisibility(); updateTimeline();
    });
    YK.$('#edTSetEnd', panel) && (YK.$('#edTSetEnd').onclick = () => {
      if (E.busy) return;
      const t = E.texts[E.selText]; if (!t) return;
      const ne = Math.round(outputTimeOf(E.curTime) * 1000);
      if (t.endMs === ne) return;
      pushUndo();
      t.endMs = ne;
      const v = YK.$('#edTEnd'); if (v) v.value = (t.endMs / 1000).toFixed(1);
      updateOverlayVisibility(); updateTimeline();
    });

    // 音频
    const mu = YK.$('#edMuted', panel);
    if (mu) mu.onchange = () => {
      if (E.busy) return;
      if (E.muted === mu.checked) return;
      pushUndo();
      E.muted = mu.checked; const v = video(); if (v) v.volume = E.muted ? 0 : Math.min(1, E.volume); renderPanel();
    };
    const vol = YK.$('#edVol', panel);
    if (vol) {
      vol.oninput = () => { E.volume = Number(vol.value) / 100; const l = YK.$('#edVolVal'); if (l) l.textContent = vol.value + '%'; const v = video(); if (v) v.volume = E.muted ? 0 : Math.min(1, E.volume); };
      undoableInput(vol);
    }
    YK.$('#edPickBgm', panel) && (YK.$('#edPickBgm').onclick = async () => {
      if (E.busy) return;
      const files = await window.api.invoke('dialog:pick', { kind: 'audio', title: '选择背景音乐' });
      if (!files || !files.length) return;
      pushUndo();
      E.bgmPath = files[0]; E.bgmName = window.api.basename(files[0]);
      try { E.bgmInfo = await window.api.invoke('media:probe', E.bgmPath); } catch (e) { E.bgmInfo = null; }
      syncBgmSource();
      renderPanel();
    });
    YK.$('#edClearBgm', panel) && (YK.$('#edClearBgm').onclick = () => {
      if (E.busy || !E.bgmPath) return;
      pushUndo();
      E.bgmPath = ''; E.bgmName = ''; E.bgmInfo = null; syncBgmSource(); renderPanel();
    });
    const bv = YK.$('#edBgmVol', panel);
    if (bv) {
      bv.oninput = () => { E.bgmVol = Number(bv.value) / 100; const l = YK.$('#edBgmVolVal'); if (l) l.textContent = bv.value + '%'; tickBgmPreview(); };
      undoableInput(bv);
    }
    YK.$$('[data-fade]', panel).forEach((el) => el.onclick = () => {
      if (E.busy) return;
      pushUndo();
      if (el.getAttribute('data-fade') === 'in') E.bgmFadeIn = (E.bgmFadeIn + 1) % 4;
      else E.bgmFadeOut = (E.bgmFadeOut + 1) % 4;
      renderPanel(); tickBgmPreview();
    });
    const duckEl = YK.$('#edBgmDuck', panel);
    if (duckEl) duckEl.onchange = () => {
      if (E.busy) return;
      if ((E.bgmDuck !== false) === duckEl.checked) return;
      pushUndo();
      E.bgmDuck = duckEl.checked;
      renderPanel();
    };
    YK.$$('[data-selpip]', panel).forEach((el) => el.onclick = () => {
      E.selPip = Number(el.getAttribute('data-selpip'));
      renderPanel(); renderOverlay(); updateTimeline();
    });
    YK.$('#edPickPip', panel) && (YK.$('#edPickPip').onclick = async () => {
      if (E.busy) return;
      if (E.pips.length >= 4) { YK.toast('最多 4 路画中画', 'err'); return; }
      const files = await window.api.invoke('dialog:pick', { kind: 'video', title: '选择画中画视频' });
      if (!files || !files.length) return;
      let pi = null;
      try { pi = await window.api.invoke('media:probe', files[0]); } catch (e) { pi = null; }
      pushUndo();
      const k = E.pips.length;
      const asp = (pi && pi.displayWidth && pi.displayHeight) ? (pi.displayWidth / pi.displayHeight) : (16 / 9);
      E.pips.push({
        path: files[0], name: window.api.basename(files[0]),
        x: k % 2 === 0 ? 0.34 : 0.64, y: k < 2 ? 0.06 : 0.62,
        scale: Math.max(0.12, 0.32 - k * 0.04), startMs: 0, endMs: 0, aspect: asp
      });
      E.selPip = E.pips.length - 1;
      renderPanel(); renderOverlay(); updateTimeline();
    });
    YK.$('#edClearPip', panel) && (YK.$('#edClearPip').onclick = removeSelectedPip);
    const curPip = () => E.pips[E.selPip] || null;
    const ps = YK.$('#edPipScale', panel);
    if (ps) {
      ps.oninput = () => {
        const pp = curPip(); if (!pp) return;
        pp.scale = Number(ps.value) / 100;
        const l = YK.$('#edPipScaleVal'); if (l) l.textContent = ps.value + '%';
        renderOverlay();
      };
      undoableInput(ps);
    }
    const pS = YK.$('#edPStart', panel), pE = YK.$('#edPEnd', panel);
    const applyPipRange = () => {
      if (E.busy) return;
      const pp = curPip(); if (!pp) return;
      const s0 = Math.max(0, Math.round((Number(pS && pS.value) || 0) * 1000));
      let e0 = Math.round((Number(pE && pE.value) || 0) * 1000);
      if (e0 > 0 && e0 <= s0 + 50) { e0 = s0 + 100; if (pE) pE.value = (e0 / 1000).toFixed(1); }
      if (pp.startMs === s0 && pp.endMs === e0) return;
      pushUndo();
      pp.startMs = s0; pp.endMs = e0;
      updateOverlayVisibility(); updateTimeline();
    };
    if (pS) pS.onchange = applyPipRange;
    if (pE) pE.onchange = applyPipRange;
    YK.$('#edPSetStart', panel) && (YK.$('#edPSetStart').onclick = () => {
      if (E.busy) return;
      const pp = curPip(); if (!pp) return;
      const ns = Math.round(outputTimeOf(E.curTime) * 1000);
      if (pp.startMs === ns) return;
      pushUndo();
      pp.startMs = ns;
      const v = YK.$('#edPStart'); if (v) v.value = (pp.startMs / 1000).toFixed(1);
      updateOverlayVisibility(); updateTimeline();
    });
    YK.$('#edPSetEnd', panel) && (YK.$('#edPSetEnd').onclick = () => {
      if (E.busy) return;
      const pp = curPip(); if (!pp) return;
      const ne = Math.round(outputTimeOf(E.curTime) * 1000);
      if (pp.endMs === ne) return;
      pushUndo();
      pp.endMs = ne;
      const v = YK.$('#edPEnd'); if (v) v.value = (pp.endMs / 1000).toFixed(1);
      updateOverlayVisibility(); updateTimeline();
    });
    YK.$('#edExtractAudio', panel) && (YK.$('#edExtractAudio').onclick = extractAudio);

    // 导出
    YK.$('#edExport', panel) && (YK.$('#edExport').onclick = runExport);
    YK.$('#edSaveFrame', panel) && (YK.$('#edSaveFrame').onclick = saveCurrentFrame);
    YK.$('#edCancel', panel) && (YK.$('#edCancel').onclick = () => { if (E.jobId) YK.cancelJob(E.jobId); });
  }

  function removeSelectedPip() {
    if (E.busy || !E.pips[E.selPip]) return;
    pushUndo();
    E.pips.splice(E.selPip, 1);
    if (E.selPip >= E.pips.length) E.selPip = E.pips.length - 1;
    renderPanel(); renderOverlay(); updateTimeline();
  }
  function addTextOverlay(text, kind, size) {
    if (E.busy) return;
    pushUndo();
    const outDur = outDurSec();
    const t = {
      text: String(text), kind: kind || 'text',
      x: 0.5, y: kind === 'sticker' ? 0.22 + Math.random() * 0.16 : 0.72 + Math.random() * 0.08,
      size: size || 0.07, color: '#FFFFFF',
      outline: kind === 'sticker' ? true : lastTxtStyle.outline,
      bgOn: kind === 'sticker' ? false : lastTxtStyle.bgOn,
      startMs: 0, endMs: Math.round(outDur * 1000), rot: 0
    };
    E.texts.push(t);
    E.selText = E.texts.length - 1;
    E.tab = 'text';
    renderPanel();
    renderOverlay();
    updateTimeline();
  }
  function duplicateTextOverlay() {
    if (E.busy) return;
    const t = E.texts[E.selText]; if (!t) return;
    pushUndo();
    const copy = Object.assign({}, t, {
      x: Math.max(0.04, Math.min(0.96, (t.x || 0.5) + 0.04)),
      y: Math.max(0.04, Math.min(0.96, (t.y || 0.8) + 0.04))
    });
    E.texts.splice(E.selText + 1, 0, copy);
    E.selText += 1;
    renderPanel(); renderOverlay(); updateTimeline();
    YK.toast('已复制图层', 'ok');
  }
  function splitTextOverlay() {
    if (E.busy) return;
    const t = E.texts[E.selText]; if (!t) return;
    const outDur = Math.max(0.001, outDurSec());
    const cur = outputTimeOf(E.curTime);
    const t0 = (t.startMs || 0) / 1000;
    const t1 = t.endMs > 0 ? t.endMs / 1000 : outDur;
    if (!(cur > t0 + 0.08 && cur < t1 - 0.08)) { YK.toast('请把播放头移到该图层时间段中间再分割', 'err'); return; }
    pushUndo();
    const copy = Object.assign({}, t, { startMs: Math.round(cur * 1000), endMs: Math.round(t1 * 1000) });
    t.endMs = Math.round(cur * 1000);
    E.texts.splice(E.selText + 1, 0, copy);
    E.selText += 1;
    renderPanel(); renderOverlay(); updateTimeline();
    YK.toast('已在该时间点分割图层', 'ok');
  }
  function deleteTextOverlay() {
    if (E.busy || !E.texts[E.selText]) return;
    pushUndo();
    E.texts.splice(E.selText, 1);
    if (E.selText >= E.texts.length) E.selText = E.texts.length - 1;
    renderPanel(); renderOverlay(); updateTimeline();
  }

  async function extractAudio() {
    if (E.audioBusy || E.busy) return;
    E.audioBusy = true; renderPanel();
    const r = await YK.runJob('extractAudio', { input: E.path, name: (E.name || 'audio') + '_音频' });
    E.audioBusy = false;
    renderPanel();
    if (r.ok) {
      YK.toast('音频已提取', 'ok');
      const s = await YK.saveFile(r.path, window.api.basename(r.path), false);
      if (s.ok) YK.toast('已保存到 ' + s.path, 'ok');
    } else {
      YK.toast('提取失败：' + (r.error || ''), 'err');
    }
  }

  async function saveCurrentFrame() {
    if (E.busy || E.frameBusy) return;
    E.frameBusy = true;
    try {
      const r = await window.api.invoke('media:saveFrame', {
        filePath: E.path, timeSec: E.curTime,
        name: (E.name || window.api.basename(E.path).replace(/\.[^.]+$/, '')) + '_帧'
      });
      if (!r || !r.ok) { YK.toast((r && r.error) || '导出当前帧失败', 'err'); return; }
      const s = await YK.saveFile(r.path, r.name || window.api.basename(r.path), false);
      if (s.ok) YK.toast('当前帧已保存到 ' + s.path, 'ok');
      else if (!s.canceled) YK.toast(s.error || '保存失败', 'err');
    } catch (err) {
      YK.toast('导出当前帧失败：' + (err && err.message ? err.message : err), 'err');
    } finally { E.frameBusy = false; }
  }

  async function runExport() {
    if (E.busy) return;
    if (!E.segs.length) { YK.toast('没有可导出的片段', 'err'); return; }
    const params = {
      input: E.path,
      name: E.name || (window.api.basename(E.path).replace(/\.[^.]+$/, '') + '_剪辑'),
      segments: E.segs.map((s) => ({ s: s.s, e: s.e, gapBeforeMs: Math.max(0, s.gapBeforeMs || 0) })),
      resolution: E.resolution, fps: E.fps, bitrate: E.bitrate, allowUpscale: E.allowUpscale, origDirect: E.origDirect,
      cropRatio: E.cropRatio, rotate: E.rotate, mirror: E.mirror,
      speed: E.speed, muted: E.muted, volume: E.volume,
      filterKey: E.filterKey === 'original' ? '' : E.filterKey, filterStrength: E.filterStrength,
      adjust: { brightness: (E.brightness || 0) / 100, contrast: E.contrast || 0, saturation: E.saturation || 0 },
      texts: E.texts.map((t) => ({
        text: t.text, x: t.x, y: t.y, size: t.size, color: t.color,
        outline: t.outline !== false, bgOn: !!t.bgOn, startMs: t.startMs, endMs: t.endMs, rot: t.rot || 0
      })),
      pips: E.pips.map((pp) => ({ path: pp.path, x: pp.x, y: pp.y, scale: pp.scale, startMs: pp.startMs || 0, endMs: pp.endMs || 0 })),
      bgm: E.bgmPath ? { path: E.bgmPath, volume: E.bgmVol, fadeIn: E.bgmFadeIn, fadeOut: E.bgmFadeOut, duck: E.bgmDuck !== false } : null
    };
    E.busy = true; E.pct = 0; E.msg = '正在导出成片…'; E.msgType = ''; E.result = ''; E.resultState = '';
    if (E.playing) { const v = video(); if (v) v.pause(); }
    renderPanel();
    const r = await YK.runJob('editor', params, (pct) => {
      E.pct = pct;
      const bar = YK.$('#edBar'); if (bar) bar.style.width = pct + '%';
      const pt = YK.$('#edPct'); if (pt) pt.textContent = Math.round(pct) + '%';
    }, (id) => { E.jobId = id; });
    E.busy = false; E.jobId = '';
    if (r.ok) {
      E.pct = 100; E.msg = '导出完成 · ' + r.path; E.msgType = 'ok'; E.result = r.path;
      E.resultState = snapState();
      clearDraft();
      lastDraftSnap = snapState();
      E.baseState = lastDraftSnap;
      YK.toast('成片已导出到输出目录', 'ok');
    } else if (r.cancelled) {
      E.msg = '已取消导出'; E.msgType = 'err';
    } else {
      E.msg = '导出失败：' + (r.error || '未知错误'); E.msgType = 'err';
    }
    renderPanel();
  }

  window.addEventListener('resize', () => { if (YK.state.page === 'tools' && YK.state.tool === 'editor' && YK.$('#edOverlay')) { applyPreviewVisual(); renderOverlay(); } });

  YK.toolEditor = {
    render(presetPath, opts) {
      if (presetPath) { loadFile(presetPath, opts); return; }
      render();
      tryRestoreDraft();
    },
    guardLeave,
    dispose() {
      stopDraftWatch();
      if (E.path && !E.busy && E.baseState && snapState() !== E.baseState) saveDraftNow();
      E.playing = false; fullShow(false);
      const a = bgmAudio(); if (a) { try { a.pause(); } catch (e) { /* ignore */ } }
      if (E.busy && E.jobId) YK.cancelJob(E.jobId);
    },
    reset() { stopDraftWatch(); clearDraft(); resetAll(); }
  };
})();