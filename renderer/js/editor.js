/* 视频剪辑（对应 Editor.ets 核心能力：分段剪切 / 变速 / 滤镜 / 画幅 / 旋转镜像 / 文本贴纸 / 配乐 / 画中画 / 导出） */
(function () {
  const YK = window.YK;
  const K = window.YK.editorKit;
  const { FILTERS, EMOJIS, COLORS } = K;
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

  function totalSegDur() { return K.totalSegDur(E.segs); }

  function totalGapSec() { return K.totalGapSec(E.segs); }

  function outDurSec() { return K.outDurSec(E); }

  function canOrigDirect() { return K.canOrigDirect(E); }

  function estSizeMB() { return K.estSizeMB(E); }

  function fmt(sec) { return YK.fmtDur(sec); }
  function cssFilter() { return K.filterCss(E); }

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
  function mapSrcSecToOut(t) { return K.mapSrcSecToOut(E.segs, E.speed, t); }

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
  function clampRate(r) { return K.clampRate(r); }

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
  function srcTimeToOutput(srcT) { return K.srcTimeToOutput(E.segs, E.speed, srcT); }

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
  /* 预览叠层/面板逻辑位于 editor-overlay.js、editor-panel.js，通过下方 create(ctx) 注入共享状态与回调 */
  function renderOverlay() { return overlayApi.renderOverlay(); }
  function updateOverlay() { return overlayApi.updateOverlay(); }
  function updateOverlayVisibility() { return overlayApi.updateOverlayVisibility(); }
  function syncPipPlayback() { return overlayApi.syncPipPlayback(); }

  function outputTimeOf(srcTime) { return K.outputTimeOf(E.segs, E.speed, srcTime); }


  /* ---------- 右侧面板 ---------- */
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

  const overlayApi = YK.editorOverlay.create({
    E, K, pushUndo, renderPanel, updateTimeline, outputTimeOf
  });
  const panelApi = YK.editorPanel.create({
    E, K,
    lastTxtStyle, fmt, snapState, invalidateResult, applyPreviewVisual, canOrigDirect,
    totalGapSec, outDurSec, estSizeMB, totalSegDur, pushUndo, undoableInput, video,
    updateTimeLabel, updateTimeline, renderOverlay, updateOverlayVisibility, syncPipPlayback, syncBusyUi, clampRate,
    syncBgmSource, tickBgmPreview, addTextOverlay, duplicateTextOverlay, splitTextOverlay,
    deleteTextOverlay, pickSubtitleIntoEditor, removeSelectedPip, extractAudio, runExport, saveCurrentFrame,
    outputTimeOf
  });
  function renderPanel() { return panelApi.renderPanel(); }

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
