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

  const E = {
    path: '', info: null, segs: [], sel: -1, activeSeg: 0, curTime: 0, playing: false,
    cropRatio: '', rotate: 0, mirror: false, speed: 1, muted: false, volume: 1,
    bgmPath: '', bgmName: '', bgmVol: 0.25, bgmInfo: null, bgmFadeIn: 1, bgmFadeOut: 1,
    filterKey: 'original', filterStrength: 100,
    texts: [], selText: -1, textSeq: 1,
    pipPath: '', pipName: '', pipInfo: null, pip: { x: 0.64, y: 0.06, scale: 0.32, startMs: 0, endMs: 0 },
    tab: 'edit', resolution: 'source', fps: 0, bitrate: 'mid', allowUpscale: false, origDirect: false, name: '',
    timelineZoom: 1, full: false,
    busy: false, jobId: '', pct: 0, msg: '', msgType: '', result: '',
    undoStack: [], redoStack: [], audioBusy: false
  };

  function totalSegDur() { return E.segs.reduce((a, s) => a + Math.max(0, s.e - s.s), 0); }
  function canOrigDirect() {
    if (!E.info) return false;
    return E.segs.length === 1 && E.segs[0].s <= 0.02 && E.segs[0].e >= (E.info.duration || 0) - 0.05
      && E.speed === 1 && !E.cropRatio && !E.rotate && !E.mirror
      && E.filterKey === 'original' && E.texts.length === 0
      && !E.pipPath && !E.bgmPath && !E.muted && Math.abs(E.volume - 1) < 0.01
      && E.resolution === 'source' && !E.fps;
  }
  function estSizeMB() {
    const dur = totalSegDur() / E.speed;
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
  function pushUndo() {
    E.undoStack.push(JSON.stringify(E.segs));
    if (E.undoStack.length > 30) E.undoStack.shift();
    E.redoStack = [];
  }

  function resetAll() {
    Object.assign(E, {
      path: '', info: null, segs: [], sel: -1, activeSeg: 0, curTime: 0, playing: false,
      cropRatio: '', rotate: 0, mirror: false, speed: 1, muted: false, volume: 1,
      bgmPath: '', bgmName: '', bgmVol: 0.25, bgmInfo: null, bgmFadeIn: 1, bgmFadeOut: 1,
      filterKey: 'original', filterStrength: 100, texts: [], selText: -1, textSeq: 1,
      pipPath: '', pipName: '', pipInfo: null, pip: { x: 0.64, y: 0.06, scale: 0.32, startMs: 0, endMs: 0 },
      tab: 'edit', resolution: 'source', fps: 0, bitrate: 'mid', allowUpscale: false, origDirect: false, name: '',
      timelineZoom: 1, full: false,
      busy: false, jobId: '', pct: 0, msg: '', msgType: '', result: '',
      undoStack: [], redoStack: [], audioBusy: false
    });
    fullShow(false);
  }

  async function loadFile(filePath) {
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
  }

  /* ---------- 主壳 ---------- */
  function render() {
    const root = YK.$('#pageRoot');
    if (!E.path) {
      root.innerHTML = '<div class="tool-page-head"><button class="btn small ghost" id="toolBack">' + YK.icons.back + ' 返回工具</button>' +
        '<div><div class="page-title" style="font-size:21px">视频剪辑</div>' +
        '<div class="page-desc">多段剪切 · 变速 · 滤镜 · 文本贴纸 · 配乐 · 画中画</div></div></div>' +
        '<div class="card"><div class="empty"><div class="empty-icon">🎬</div>选择一个视频开始剪辑' +
        '<div style="margin-top:14px"><button class="btn primary" id="edPick">选择视频</button></div></div></div>';
      YK.$('#toolBack').onclick = () => YK.closeTool();
      YK.$('#edPick').onclick = async () => {
        const files = await window.api.invoke('dialog:pick', { kind: 'video', title: '选择视频' });
        if (files && files.length) loadFile(files[0]);
      };
      return;
    }
    root.innerHTML = '<div class="tool-page-head"><button class="btn small ghost" id="toolBack">' + YK.icons.back + ' 返回工具</button>' +
      '<div class="grow"><div class="page-title" style="font-size:21px">视频剪辑</div>' +
      '<div class="page-desc mono" style="overflow:hidden;text-overflow:ellipsis;white-space:nowrap">' + YK.esc(E.path) + '</div></div>' +
      '<button class="btn small" id="edChange">更换视频</button></div>' +
      '<div class="tool-layout wide-right">' +
      '<div class="col">' +
      '<div class="preview-stage" id="edPreview"><div class="stage-inner" id="edStage">' +
      '<video id="edVideo" src="' + YK.esc(YK.fileUrl(E.path)) + '" preload="auto" playsinline></video>' +
      '<div class="overlay-layer" id="edOverlay"></div>' +
      '</div>' +
      '<div class="ed-fullbar" id="edFullBar">' +
      '<button class="btn tiny" id="edFullPlay">' + YK.icons.play + '</button>' +
      '<span class="mono" id="edFullTime">00:00 / 00:00</span>' +
      '<span class="grow"></span>' +
      '<button class="btn tiny ghost" id="edFullExit">退出全屏</button></div>' +
      '</div>' +
      '<div class="row between" style="margin-top:10px">' +
      '<div class="row"><button class="btn small" id="edPlay">' + YK.icons.play + '</button>' +
      '<button class="btn small ghost" id="edPrevS">-1s</button>' +
      '<button class="btn small ghost" id="edNextS">+1s</button>' +
      '<button class="btn small" id="edFullBtn">⛶ 全屏</button>' +
      '<span class="time-label" id="edTimeLabel" style="min-width:94px;text-align:left">00:00 / 00:00</span></div>' +
      '<div class="row"><button class="btn small primary" id="edSplit">✂ 分割</button>' +
      '<button class="btn small" id="edFrameBack">◀ 帧</button><button class="btn small" id="edFrameFwd">帧 ▶</button></div>' +
      '</div>' +
      '<div class="tl-head"><span class="small sub">时间轴 · 点击定位，拖动片段 / 图层两端裁剪，拖图层块整体平移</span>' +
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
      '<span class="sep"></span>' +
      '<button class="btn tiny ghost" id="edUndo">撤销</button>' +
      '<button class="btn tiny ghost" id="edRedo">重做</button>' +
      '<button class="btn tiny ghost" id="edResetSeg">重置片段</button>' +
      '</div>' +
      '<div class="inline-note" style="margin-top:8px">选中的是片段；拖动片段两端手柄可裁剪，播放到目标位置按「分割」可切成多段后删除/排序。</div>' +
      '</div>' +
      '<div class="card" id="edPanel"></div>' +
      '</div>';

    YK.$('#toolBack').onclick = () => { if (E.busy) YK.cancelJob(E.jobId); E.playing = false; fullShow(false); YK.closeTool(); };
    YK.$('#edChange').onclick = async () => {
      if (E.busy) { YK.toast('请等待当前导出完成或取消', 'err'); return; }
      const files = await window.api.invoke('dialog:pick', { kind: 'video', title: '选择视频' });
      if (files && files.length) loadFile(files[0]);
    };
    const video = YK.$('#edVideo');
    video.onloadedmetadata = () => { updateTimeLabel(); updateOverlay(); };
    video.ontimeupdate = onTimeUpdate;
    video.onended = () => { E.playing = false; updatePlayBtn(); };
    video.onplay = () => { E.playing = true; updatePlayBtn(); };
    video.onpause = () => { E.playing = false; updatePlayBtn(); };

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
    YK.$('#edUndo').onclick = () => { if (!E.undoStack.length) return; E.redoStack.push(JSON.stringify(E.segs)); E.segs = JSON.parse(E.undoStack.pop()); fixSel(); refreshTimelineAndPanel(); };
    YK.$('#edRedo').onclick = () => { if (!E.redoStack.length) return; E.undoStack.push(JSON.stringify(E.segs)); E.segs = JSON.parse(E.redoStack.pop()); fixSel(); refreshTimelineAndPanel(); };
    YK.$('#edResetSeg').onclick = () => {
      pushUndo();
      E.segs = [{ id: 's1', s: 0, e: E.info.duration }];
      E.sel = 0; E.activeSeg = 0; refreshTimelineAndPanel();
      YK.toast('片段已重置');
    };

    bindFullscreenKeys();
    renderPanel();
    updateTimeline();
    updateOverlay();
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
  }
  function seekTo(t) {
    const v = video(); if (!v) return;
    const clamped = Math.max(0, Math.min(E.info.duration, t));
    try { v.currentTime = clamped; } catch (e) { /* ignore */ }
    E.curTime = clamped;
    E.activeSeg = currentSegIndex(clamped);
    updateTimeLabel(); updatePlayhead(); updateOverlay();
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
    if (tl) tl.textContent = '成片时长 ' + fmt(totalSegDur() / E.speed);
  }

  /* ---------- 时间轴 ---------- */
  /** 图层在输出时间轴上的起止秒 */
  function ovRange(kind, idx) {
    const outDur = Math.max(0.001, totalSegDur() / E.speed);
    if (kind === 'pip') {
      const st = Math.max(0, Math.min(outDur, (E.pip.startMs || 0) / 1000));
      const en = E.pip.endMs > 0 ? Math.max(st + 0.05, Math.min(outDur, E.pip.endMs / 1000)) : outDur;
      return { start: st, end: en, outDur };
    }
    const t = E.texts[idx];
    if (!t) return { start: 0, end: 0, outDur };
    const st = Math.max(0, Math.min(outDur, (t.startMs || 0) / 1000));
    const en = t.endMs > 0 ? Math.max(st + 0.05, Math.min(outDur, t.endMs / 1000)) : outDur;
    return { start: st, end: en, outDur };
  }
  function setOvRange(kind, idx, st, en, outDur) {
    const s0 = Math.max(0, Math.min(outDur, st));
    const e0 = Math.max(s0 + 0.05, Math.min(outDur, en));
    if (kind === 'pip') {
      E.pip.startMs = Math.round(s0 * 1000);
      E.pip.endMs = Math.round(e0 * 1000);
    } else if (E.texts[idx]) {
      E.texts[idx].startMs = Math.round(s0 * 1000);
      E.texts[idx].endMs = Math.round(e0 * 1000);
    }
  }
  function updateTimeline() {
    const tl = YK.$('#edTimeline');
    if (!tl) return;
    const total = Math.max(0.001, totalSegDur());
    const outDur = Math.max(0.001, total / E.speed);
    const lanes = [];
    if (E.pipPath) {
      const r = ovRange('pip', -1);
      lanes.push({ kind: 'pip', idx: -1, label: '画中画', start: r.start, end: r.end });
    }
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
    tl.style.height = (58 + (lanes.length ? lanes.length * 34 + 4 : 0)) + 'px';
    const zl = YK.$('#edZoomVal');
    if (zl) zl.textContent = Math.round(zoom * 100) + '%';

    let html = '';
    let acc = 0;
    E.segs.forEach((seg, i) => {
      const d = Math.max(0, seg.e - seg.s);
      const left = acc / total * 100;
      const width = Math.max(1.5, d / total * 100);
      acc += d;
      html += '<div class="seg-block' + (i === E.sel ? ' active' : '') + '" data-seg="' + i + '" style="left:' + left + '%;width:' + width + '%">' +
        '<span style="pointer-events:none;white-space:nowrap;overflow:hidden;display:block">段' + (i + 1) + ' · ' + fmt(d) + '</span>' +
        (i === E.sel ? '<div class="seg-handle left" data-handle="l" data-seg="' + i + '"></div><div class="seg-handle right" data-handle="r" data-seg="' + i + '"></div>' : '') +
        '</div>';
    });
    lanes.forEach((ln, li) => {
      const y = 60 + li * 34;
      const st = Math.max(0, Math.min(outDur, ln.start));
      const en = Math.max(st + 0.05, Math.min(outDur, ln.end));
      const left = st / outDur * 100;
      const width = Math.max(1.5, (en - st) / outDur * 100);
      const active = ln.kind === 'pip' ? (E.tab === 'audio') : (E.selText === ln.idx);
      html += '<div class="ov-block kind-' + ln.kind + (active ? ' active' : '') + '" data-ov="' + ln.kind + ':' + ln.idx + '" title="' + YK.esc(ln.label) + '" style="left:' + left + '%;width:' + width + '%;top:' + y + 'px">' +
        '<span class="ov-label">' + YK.esc(ln.label) + '</span>' +
        '<div class="ov-handle left" data-ovh="l" data-ov="' + ln.kind + ':' + ln.idx + '"></div>' +
        '<div class="ov-handle right" data-ovh="r" data-ov="' + ln.kind + ':' + ln.idx + '"></div>' +
        '</div>';
    });
    html += '<div class="playhead" id="edPlayhead" style="left:0%"></div>';
    tl.innerHTML = html;

    tl.onmousedown = (e) => {
      if (e.target.closest && (e.target.closest('.seg-handle') || e.target.closest('.ov-block'))) return;
      const rect = tl.getBoundingClientRect();
      const ratio = Math.max(0, Math.min(1, (e.clientX - rect.left) / rect.width));
      const outT = ratio * total;
      let acc2 = 0;
      for (let i = 0; i < E.segs.length; i++) {
        const d = E.segs[i].e - E.segs[i].s;
        if (outT <= acc2 + d || i === E.segs.length - 1) {
          const local = Math.max(0, Math.min(d, outT - acc2));
          E.sel = i;
          seekTo(E.segs[i].s + local);
          updateTimeline();
          renderPanel();
          break;
        }
        acc2 += d;
      }
    };

    // 主轨片段手柄
    YK.$$('.seg-handle', tl).forEach((h) => {
      h.onmousedown = (ev) => {
        ev.stopPropagation();
        ev.preventDefault();
        const i = Number(h.getAttribute('data-seg'));
        const side = h.getAttribute('data-handle');
        const rect = tl.getBoundingClientRect();
        const totalNow = totalSegDur();
        const startX = ev.clientX;
        const orig = { s: E.segs[i].s, e: E.segs[i].e };
        let pushed = false;
        const onMove = (me) => {
          if (!pushed) { pushUndo(); pushed = true; }
          const dt = (me.clientX - startX) / rect.width * totalNow;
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
        ev.stopPropagation();
        ev.preventDefault();
        const key = blk.getAttribute('data-ov') || '';
        const parts = key.split(':');
        const kind = parts[0], idx = Number(parts[1]);
        const handleEl = ev.target.closest ? ev.target.closest('.ov-handle') : null;
        const side = handleEl ? handleEl.getAttribute('data-ovh') : '';
        if (kind === 'pip') E.tab = 'audio';
        else { E.selText = idx; E.tab = 'text'; }
        renderPanel();
        renderOverlay();
        updateTimeline();
        const rect = tl.getBoundingClientRect();
        const orig = ovRange(kind, idx);
        const startX = ev.clientX;
        const len = orig.end - orig.start;
        let moved = false;
        const onMove = (me) => {
          const dt = (me.clientX - startX) / rect.width * orig.outDur;
          if (Math.abs(dt) > 0.005) moved = true;
          if (!moved) return;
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
  function updatePlayhead() {
    const ph = YK.$('#edPlayhead');
    if (!ph) return;
    const total = Math.max(0.001, totalSegDur());
    let acc = 0;
    let outT = 0;
    let found = false;
    for (let i = 0; i < E.segs.length; i++) {
      const seg = E.segs[i];
      if (E.curTime >= seg.s && E.curTime <= seg.e) { outT = acc + (E.curTime - seg.s); found = true; break; }
      acc += seg.e - seg.s;
    }
    if (!found) outT = Math.min(total, acc);
    ph.style.left = Math.max(0, Math.min(100, outT / total * 100)) + '%';
  }

  /* ---------- 分段操作 ---------- */
  function splitAtPlayhead() {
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
    if (E.segs.length <= 1) { YK.toast('至少保留一个片段；可拖动两端裁剪', 'err'); return; }
    if (E.sel < 0) return;
    pushUndo();
    E.segs.splice(E.sel, 1);
    fixSel();
    segsChanged();
  }
  function copySeg() {
    if (E.sel < 0) return;
    pushUndo();
    const c = Object.assign({}, E.segs[E.sel], { id: 's' + Date.now().toString(36) });
    E.segs.splice(E.sel + 1, 0, c);
    E.sel = E.sel + 1;
    segsChanged();
  }
  function keepOnlySeg() {
    if (E.sel < 0) return;
    pushUndo();
    E.segs = [E.segs[E.sel]];
    E.sel = 0; E.activeSeg = 0;
    segsChanged();
    YK.toast('已仅保留当前片段', 'ok');
  }
  function moveSeg(dir) {
    if (E.sel < 0) return;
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
  function renderOverlay() {
    const layer = YK.$('#edOverlay');
    if (!layer) return;
    const { w, h } = overlaySize();
    let html = '';
    if (E.pipPath) {
      const scale = E.pip.scale;
      const info = E.info, pipInfo = E.pipInfo;
      let hFrac = scale;
      if (info && pipInfo && info.displayWidth && info.displayHeight) {
        hFrac = scale * (info.displayWidth / info.displayHeight) / ((pipInfo.displayWidth || 16) / (pipInfo.displayHeight || 9));
      }
      const left = E.pip.x * (1 - scale) * 100;
      const top = E.pip.y * Math.max(0, 1 - hFrac) * 100;
      html += '<div class="overlay-pip' + (E.tab === 'audio' ? ' active' : '') + '" id="edPip" style="left:' + left + '%;top:' + top + '%;width:' + (scale * 100) + '%">' +
        '<video src="' + YK.esc(YK.fileUrl(E.pipPath)) + '" muted loop autoplay playsinline></video>' +
        '<span class="ov-resize pip" data-pip-resize="1">⤡</span></div>';
    }
    E.texts.forEach((t, i) => {
      const px = Math.max(9, Math.round(t.size * (w || 600)));
      const cls = 'overlay-text' + (i === E.selText ? ' active' : '') + (t.outline === false ? ' no-outline' : '') + (t.bgOn ? ' bg-on' : '');
      html += '<div class="' + cls + '" data-text="' + i + '" style="left:' +
        (t.x * 100) + '%;top:' + (t.y * 100) + '%;font-size:' + px + 'px;color:' + t.color +
        ';font-weight:' + (t.kind === 'sticker' ? '400' : '700') + '">' + YK.esc(t.text) +
        (i === E.selText ? '<span class="ov-resize" data-text-resize="' + i + '">⤡</span>' : '') + '</div>';
    });
    layer.innerHTML = html;
    YK.$$('.overlay-text', layer).forEach((el) => {
      el.onmousedown = (ev) => {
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
          const move = (me) => {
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
        const move = (me) => {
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
    const pipEl = YK.$('#edPip', layer);
    if (pipEl) {
      pipEl.onmousedown = (ev) => {
        ev.preventDefault();
        ev.stopPropagation();
        const handleEl = ev.target.closest ? ev.target.closest('[data-pip-resize]') : null;
        const stage = YK.$('#edStage').getBoundingClientRect();
        const calcHFrac = (sc) => {
          if (E.info && E.pipInfo) return sc * (E.info.displayWidth / E.info.displayHeight) / ((E.pipInfo.displayWidth || 16) / (E.pipInfo.displayHeight || 9));
          return sc;
        };
        if (handleEl) {
          const startX = ev.clientX, startY = ev.clientY;
          const orig = E.pip.scale;
          const move = (me) => {
            const delta = ((me.clientX - startX) + (me.clientY - startY)) / Math.max(160, stage.width) * 1.3;
            E.pip.scale = Math.max(0.1, Math.min(0.9, orig + delta));
            const sc = E.pip.scale, hf = calcHFrac(sc);
            pipEl.style.width = (sc * 100) + '%';
            pipEl.style.left = (E.pip.x * (1 - sc) * 100) + '%';
            pipEl.style.top = (E.pip.y * Math.max(0, 1 - hf) * 100) + '%';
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
        const scale = E.pip.scale;
        const hFrac = calcHFrac(scale);
        const move = (me) => {
          const rx = (me.clientX - stage.left) / stage.width - scale / 2;
          const ry = (me.clientY - stage.top) / stage.height - hFrac / 2;
          E.pip.x = Math.max(0, Math.min(1, rx / Math.max(0.01, 1 - scale)));
          E.pip.y = Math.max(0, Math.min(1, ry / Math.max(0.01, 1 - hFrac)));
          pipEl.style.left = (E.pip.x * (1 - scale) * 100) + '%';
          pipEl.style.top = (E.pip.y * Math.max(0, 1 - hFrac) * 100) + '%';
        };
        const up = () => {
          window.removeEventListener('mousemove', move);
          window.removeEventListener('mouseup', up);
          if (E.tab === 'audio') renderPanel();
        };
        window.addEventListener('mousemove', move);
        window.addEventListener('mouseup', up);
      };
    }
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
    const pipEl = YK.$('#edPip', layer);
    if (pipEl && E.pipPath) {
      const p0 = (E.pip.startMs || 0) / 1000, p1 = (E.pip.endMs || 0) / 1000;
      const visible = (p0 <= 0.001 || outSec >= p0 - 0.02) && (p1 <= 0 || outSec <= p1 + 0.02);
      pipEl.style.visibility = visible ? 'visible' : 'hidden';
    }
  }
  function outputTimeOf(srcTime) {
    let acc = 0;
    for (const seg of E.segs) {
      if (srcTime >= seg.s && srcTime <= seg.e) return (acc + (srcTime - seg.s)) / E.speed;
      acc += seg.e - seg.s;
    }
    return acc / E.speed;
  }

  /* ---------- 右侧面板 ---------- */
  function renderPanel() {
    const panel = YK.$('#edPanel');
    if (!panel) return;
    const tabs = [['edit', '剪辑'], ['visual', '画面'], ['text', '文本'], ['audio', '配乐与画中画'], ['export', '导出']];
    let html = '<div class="option-tabs">' + tabs.map(([k, n]) =>
      '<button class="option-tab' + (E.tab === k ? ' active' : '') + '" data-etab="' + k + '">' + n + '</button>').join('') + '</div>';
    html += '<div class="option-pane active">';
    if (E.tab === 'edit') {
      html += '<div class="col">';
      html += '<div class="field"><label>播放速度</label><div class="chips">' +
        [0.25, 0.5, 0.75, 1, 1.25, 1.5, 2, 3, 4].map((r) =>
          '<button class="chip click' + (E.speed === r ? ' active' : '') + '" data-speed="' + r + '">' + r + 'x</button>').join('') + '</div></div>';
      html += '<div class="field"><label>成片时长</label><div class="row"><span class="badge neutral">' + fmt(totalSegDur()) + ' → ' + fmt(totalSegDur() / E.speed) + '</span>' +
        '<span class="muted small">共 ' + E.segs.length + ' 段</span></div></div>';
      html += '<div class="inline-note">• 点击时间轴定位播放位置，点「分割」切成多段<br>• 选中片段后可删除 / 复制 / 仅保留 / 前后移动<br>• 拖动选中片段两端的手柄裁剪起止点<br>• 撤销 / 重做可回退片段编辑</div>';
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
      html += '<div class="field"><label>成片分辨率</label><div class="size-options">' +
        [['source', '跟随源片 ' + E.info.displayWidth + '×' + E.info.displayHeight], ['2160', '4K · 2160P'], ['1440', '2K · 1440P'], ['1080', '1080P'], ['720', '720P'], ['480', '480P']].map(([k, n]) =>
          '<div class="size-option' + (E.resolution === k ? ' active' : '') + '" data-res="' + k + '">' + n + '</div>').join('') + '</div>' +
        '<label class="row small sub" style="gap:8px;margin-top:2px"><input type="checkbox" id="edAllowUp"' + (E.allowUpscale ? ' checked' : '') + '> 源片小于目标分辨率时放大到目标（较慢）</label></div>';
      html += '</div>';
    } else if (E.tab === 'text') {
      html += '<div class="col">';
      html += '<div class="row wrap"><button class="btn small primary" id="edAddText">' + YK.icons.plus + ' 添加文字</button>' +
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
        '<input type="range" id="edVol" min="0" max="200" value="' + Math.round(E.volume * 100) + '" style="accent-color:var(--accent)"' + (E.muted ? ' disabled' : '') + '></div>';
      html += '<div class="field"><label>背景音乐（BGM）</label><div class="row wrap">' +
        '<button class="btn small" id="edPickBgm">' + (E.bgmPath ? '更换配乐' : '选择配乐') + '</button>' +
        (E.bgmPath ? '<span class="badge neutral" style="max-width:150px;overflow:hidden;text-overflow:ellipsis">' + YK.esc(E.bgmName) + '</span><button class="btn small danger" id="edClearBgm">移除</button>' : '') +
        '</div>' +
        (E.bgmPath ? '<div class="row"><span class="small sub">配乐音量 <b id="edBgmVolVal">' + Math.round(E.bgmVol * 100) + '%</b></span></div>' +
          '<input type="range" id="edBgmVol" min="0" max="200" value="' + Math.round(E.bgmVol * 100) + '" style="accent-color:var(--accent)">' +
          '<div class="field" style="margin-top:4px"><label>配乐淡入 / 淡出（点按循环 关 / 1 / 2 / 3 秒）</label><div class="row wrap">' +
          '<button class="btn small' + (E.bgmFadeIn > 0 ? ' active' : '') + '" data-fade="in">淡入 ' + (E.bgmFadeIn > 0 ? E.bgmFadeIn + ' 秒' : '关') + '</button>' +
          '<button class="btn small' + (E.bgmFadeOut > 0 ? ' active' : '') + '" data-fade="out">淡出 ' + (E.bgmFadeOut > 0 ? E.bgmFadeOut + ' 秒' : '关') + '</button>' +
          '</div><div class="inline-note">配乐会循环铺满成片；淡入从开头生效，淡出在片尾结束前生效。</div></div>' : '') +
        '</div>';
      html += '<div class="field"><label>画中画（PIP 视频叠层）</label><div class="row wrap">' +
        '<button class="btn small" id="edPickPip">' + (E.pipPath ? '更换画中画' : '选择画中画视频') + '</button>' +
        (E.pipPath ? '<span class="badge neutral" style="max-width:150px;overflow:hidden;text-overflow:ellipsis">' + YK.esc(E.pipName) + '</span><button class="btn small danger" id="edClearPip">移除</button>' : '') +
        '</div>' +
        (E.pipPath ? '<div class="row"><span class="small sub">画中画大小 <b id="edPipScaleVal">' + Math.round(E.pip.scale * 100) + '%</b></span></div>' +
          '<input type="range" id="edPipScale" min="10" max="90" value="' + Math.round(E.pip.scale * 100) + '" style="accent-color:var(--accent)">' +
          '<div class="field" style="margin-top:4px"><label>画中画出现时间段（输出时间，秒；结束留空或 0 表示到片尾）</label><div class="row">' +
          '<input class="input" id="edPStart" type="number" min="0" step="0.1" placeholder="开始秒" value="' + (E.pip.startMs > 0 ? (E.pip.startMs / 1000).toFixed(1) : '') + '">' +
          '<input class="input" id="edPEnd" type="number" min="0" step="0.1" placeholder="结束秒" value="' + (E.pip.endMs > 0 ? (E.pip.endMs / 1000).toFixed(1) : '') + '">' +
          '<button class="btn tiny" id="edPSetStart">起点</button><button class="btn tiny" id="edPSetEnd">终点</button></div></div>' +
          '<div class="inline-note">在预览画面拖动小窗调整位置、拖右下角 ⤡ 缩放；也可直接拖时间轴上的「画中画」图层块裁剪时间段（小窗音频不混入成片）。</div>' : '') +
        '</div>';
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
        '<span class="badge neutral">时长 ' + fmt(totalSegDur() / E.speed) + '</span>' +
        '<span class="badge neutral">' + E.speed + 'x</span>' +
        (E.cropRatio ? '<span class="badge neutral">画幅 ' + E.cropRatio + '</span>' : '') +
        (E.rotate ? '<span class="badge neutral">旋转 ' + E.rotate + '°</span>' : '') +
        (E.mirror ? '<span class="badge neutral">镜像</span>' : '') +
        (E.filterKey !== 'original' ? '<span class="badge neutral">滤镜</span>' : '') +
        (E.texts.length ? '<span class="badge neutral">' + E.texts.length + ' 文本</span>' : '') +
        (E.bgmPath ? '<span class="badge neutral">配乐' + ((E.bgmFadeIn > 0 || E.bgmFadeOut > 0) ? ' · 淡入' + E.bgmFadeIn + 's/淡出' + E.bgmFadeOut + 's' : '') + '</span>' : '') +
        (E.pipPath ? '<span class="badge neutral">画中画</span>' : '') +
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

    if (E.busy || E.msg) {
      html += '<div class="progress-panel"><div class="row between"><span class="small sub">' + (E.busy ? '正在导出…' : '导出结果') + '</span>' +
        (E.busy ? '<button class="btn tiny danger" id="edCancel">取消</button>' : '') + '</div>' +
        '<div class="progress-bar"><i id="edBar" style="width:' + E.pct + '%"></i></div>' +
        '<div class="result-msg ' + (E.msgType || '') + '">' + YK.esc(E.msg || '') + '</div>' +
        (E.result && !E.busy ? '<div class="row wrap" style="margin-top:10px"><button class="btn small primary" id="edSaveRes">保存到…</button>' +
          '<button class="btn small" id="edOpenFolder">打开文件夹</button>' +
          '<button class="btn small" id="edPlayRes">播放成片</button></div>' : '') +
        '</div>';
    }
    panel.innerHTML = html;
    bindPanel();
  }

  function bindPanel() {
    const panel = YK.$('#edPanel');
    YK.$$('[data-etab]', panel).forEach((el) => el.onclick = () => { E.tab = el.getAttribute('data-etab'); renderPanel(); });
    const nameEl = YK.$('#edName', panel);
    if (nameEl) nameEl.oninput = () => { E.name = nameEl.value; };
    YK.$$('[data-speed]', panel).forEach((el) => el.onclick = () => {
      E.speed = Number(el.getAttribute('data-speed'));
      const v = video(); if (v) v.playbackRate = clampRate(E.speed);
      renderPanel(); updateTimeLabel();
    });
    YK.$('#edGoExport', panel) && (YK.$('#edGoExport').onclick = () => { E.tab = 'export'; renderPanel(); });
    YK.$$('[data-ratio]', panel).forEach((el) => el.onclick = () => { E.cropRatio = el.getAttribute('data-ratio'); renderPanel(); });
    YK.$('#edRotL', panel) && (YK.$('#edRotL').onclick = () => { E.rotate = (E.rotate + 270) % 360; renderPanel(); });
    YK.$('#edRotR', panel) && (YK.$('#edRotR').onclick = () => { E.rotate = (E.rotate + 90) % 360; renderPanel(); });
    YK.$('#edRot180', panel) && (YK.$('#edRot180').onclick = () => { E.rotate = (E.rotate + 180) % 360; renderPanel(); });
    YK.$('#edMirror', panel) && (YK.$('#edMirror').onclick = () => { E.mirror = !E.mirror; renderPanel(); });
    YK.$$('[data-filter]', panel).forEach((el) => el.onclick = () => { E.filterKey = el.getAttribute('data-filter'); renderPanel(); });
    const fs = YK.$('#edFS', panel);
    if (fs) fs.oninput = () => { E.filterStrength = Number(fs.value); const v = YK.$('#edFSVal'); if (v) v.textContent = E.filterStrength + '%'; };
    YK.$$('[data-res]', panel).forEach((el) => el.onclick = () => { E.resolution = el.getAttribute('data-res'); renderPanel(); });
    const allowUp = YK.$('#edAllowUp', panel);
    if (allowUp) allowUp.onchange = () => { E.allowUpscale = allowUp.checked; };
    const origDir = YK.$('#edOrigDirect', panel);
    if (origDir) origDir.onchange = () => { E.origDirect = origDir.checked; renderPanel(); };
    YK.$$('[data-fps]', panel).forEach((el) => el.onclick = () => { E.fps = Number(el.getAttribute('data-fps')); renderPanel(); });
    YK.$$('[data-br]', panel).forEach((el) => el.onclick = () => { E.bitrate = el.getAttribute('data-br'); renderPanel(); });

    // 文本
    YK.$('#edAddText', panel) && (YK.$('#edAddText').onclick = () => addTextOverlay('默认文字', 'text', 0.07));
    YK.$$('[data-emoji]', panel).forEach((el) => el.onclick = () => addTextOverlay(el.getAttribute('data-emoji'), 'sticker', 0.14));
    YK.$('#edDupText', panel) && (YK.$('#edDupText').onclick = duplicateTextOverlay);
    YK.$('#edSplitText', panel) && (YK.$('#edSplitText').onclick = splitTextOverlay);
    YK.$('#edDelText', panel) && (YK.$('#edDelText').onclick = deleteTextOverlay);
    YK.$('#edTxtOutline', panel) && (YK.$('#edTxtOutline').onclick = () => {
      const t = E.texts[E.selText]; if (!t) return;
      t.outline = t.outline === false;
      lastTxtStyle.outline = t.outline;
      renderPanel(); renderOverlay();
    });
    YK.$('#edTxtBg', panel) && (YK.$('#edTxtBg').onclick = () => {
      const t = E.texts[E.selText]; if (!t) return;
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
      const i = Number(el.getAttribute('data-deltext'));
      E.texts.splice(i, 1);
      if (E.selText >= E.texts.length) E.selText = E.texts.length - 1;
      renderPanel(); renderOverlay(); updateTimeline();
    });
    const tv = YK.$('#edTextVal', panel);
    if (tv) tv.oninput = () => {
      const t = E.texts[E.selText]; if (!t) return;
      t.text = tv.value;
      renderOverlay();
    };
    const ts = YK.$('#edTextSize', panel);
    if (ts) ts.oninput = () => {
      const t = E.texts[E.selText]; if (!t) return;
      t.size = Number(ts.value) / 100;
      const lbl = YK.$('#edSizeVal'); if (lbl) lbl.textContent = ts.value + '%';
      renderOverlay();
    };
    YK.$$('[data-tcolor]', panel).forEach((el) => el.onclick = () => {
      const t = E.texts[E.selText]; if (!t) return;
      t.color = el.getAttribute('data-tcolor'); renderPanel(); renderOverlay();
    });
    const tS = YK.$('#edTStart', panel), tE = YK.$('#edTEnd', panel);
    const applyTimeRange = () => {
      const t = E.texts[E.selText]; if (!t) return;
      const s0 = Math.max(0, Math.round((Number(tS && tS.value) || 0) * 1000));
      let e0 = Math.round((Number(tE && tE.value) || 0) * 1000);
      if (e0 > 0 && e0 <= s0 + 50) { e0 = s0 + 100; if (tE) tE.value = (e0 / 1000).toFixed(1); }
      t.startMs = s0; t.endMs = e0;
      updateOverlayVisibility(); updateTimeline();
    };
    if (tS) tS.onchange = applyTimeRange;
    if (tE) tE.onchange = applyTimeRange;
    YK.$('#edTSetStart', panel) && (YK.$('#edTSetStart').onclick = () => {
      const t = E.texts[E.selText]; if (!t) return;
      t.startMs = Math.round(outputTimeOf(E.curTime) * 1000);
      const v = YK.$('#edTStart'); if (v) v.value = (t.startMs / 1000).toFixed(1);
      updateOverlayVisibility(); updateTimeline();
    });
    YK.$('#edTSetEnd', panel) && (YK.$('#edTSetEnd').onclick = () => {
      const t = E.texts[E.selText]; if (!t) return;
      t.endMs = Math.round(outputTimeOf(E.curTime) * 1000);
      const v = YK.$('#edTEnd'); if (v) v.value = (t.endMs / 1000).toFixed(1);
      updateOverlayVisibility(); updateTimeline();
    });

    // 音频
    const mu = YK.$('#edMuted', panel);
    if (mu) mu.onchange = () => { E.muted = mu.checked; const v = video(); if (v) v.volume = E.muted ? 0 : Math.min(1, E.volume); renderPanel(); };
    const vol = YK.$('#edVol', panel);
    if (vol) vol.oninput = () => { E.volume = Number(vol.value) / 100; const l = YK.$('#edVolVal'); if (l) l.textContent = vol.value + '%'; const v = video(); if (v) v.volume = E.muted ? 0 : Math.min(1, E.volume); };
    YK.$('#edPickBgm', panel) && (YK.$('#edPickBgm').onclick = async () => {
      const files = await window.api.invoke('dialog:pick', { kind: 'audio', title: '选择背景音乐' });
      if (!files || !files.length) return;
      E.bgmPath = files[0]; E.bgmName = window.api.basename(files[0]);
      try { E.bgmInfo = await window.api.invoke('media:probe', E.bgmPath); } catch (e) { E.bgmInfo = null; }
      renderPanel();
    });
    YK.$('#edClearBgm', panel) && (YK.$('#edClearBgm').onclick = () => { E.bgmPath = ''; E.bgmName = ''; E.bgmInfo = null; renderPanel(); });
    const bv = YK.$('#edBgmVol', panel);
    if (bv) bv.oninput = () => { E.bgmVol = Number(bv.value) / 100; const l = YK.$('#edBgmVolVal'); if (l) l.textContent = bv.value + '%'; };
    YK.$$('[data-fade]', panel).forEach((el) => el.onclick = () => {
      if (el.getAttribute('data-fade') === 'in') E.bgmFadeIn = (E.bgmFadeIn + 1) % 4;
      else E.bgmFadeOut = (E.bgmFadeOut + 1) % 4;
      renderPanel();
    });
    YK.$('#edPickPip', panel) && (YK.$('#edPickPip').onclick = async () => {
      const files = await window.api.invoke('dialog:pick', { kind: 'video', title: '选择画中画视频' });
      if (!files || !files.length) return;
      E.pipPath = files[0]; E.pipName = window.api.basename(files[0]);
      E.pip.startMs = 0; E.pip.endMs = 0;
      try { E.pipInfo = await window.api.invoke('media:probe', E.pipPath); } catch (e) { E.pipInfo = null; }
      renderPanel(); renderOverlay(); updateTimeline();
    });
    YK.$('#edClearPip', panel) && (YK.$('#edClearPip').onclick = () => { E.pipPath = ''; E.pipName = ''; E.pipInfo = null; renderPanel(); renderOverlay(); updateTimeline(); });
    const ps = YK.$('#edPipScale', panel);
    if (ps) ps.oninput = () => { E.pip.scale = Number(ps.value) / 100; const l = YK.$('#edPipScaleVal'); if (l) l.textContent = ps.value + '%'; renderOverlay(); };
    const pS = YK.$('#edPStart', panel), pE = YK.$('#edPEnd', panel);
    const applyPipRange = () => {
      const s0 = Math.max(0, Math.round((Number(pS && pS.value) || 0) * 1000));
      let e0 = Math.round((Number(pE && pE.value) || 0) * 1000);
      if (e0 > 0 && e0 <= s0 + 50) { e0 = s0 + 100; if (pE) pE.value = (e0 / 1000).toFixed(1); }
      E.pip.startMs = s0; E.pip.endMs = e0;
      updateOverlayVisibility(); updateTimeline();
    };
    if (pS) pS.onchange = applyPipRange;
    if (pE) pE.onchange = applyPipRange;
    YK.$('#edPSetStart', panel) && (YK.$('#edPSetStart').onclick = () => {
      E.pip.startMs = Math.round(outputTimeOf(E.curTime) * 1000);
      const v = YK.$('#edPStart'); if (v) v.value = (E.pip.startMs / 1000).toFixed(1);
      updateOverlayVisibility(); updateTimeline();
    });
    YK.$('#edPSetEnd', panel) && (YK.$('#edPSetEnd').onclick = () => {
      E.pip.endMs = Math.round(outputTimeOf(E.curTime) * 1000);
      const v = YK.$('#edPEnd'); if (v) v.value = (E.pip.endMs / 1000).toFixed(1);
      updateOverlayVisibility(); updateTimeline();
    });
    YK.$('#edExtractAudio', panel) && (YK.$('#edExtractAudio').onclick = extractAudio);

    // 导出
    YK.$('#edExport', panel) && (YK.$('#edExport').onclick = runExport);
    YK.$('#edSaveFrame', panel) && (YK.$('#edSaveFrame').onclick = saveCurrentFrame);
    YK.$('#edCancel', panel) && (YK.$('#edCancel').onclick = () => { if (E.jobId) YK.cancelJob(E.jobId); });
    YK.$('#edSaveRes', panel) && (YK.$('#edSaveRes').onclick = async () => {
      if (!E.result) return;
      const r = await YK.saveFile(E.result, window.api.basename(E.result), false);
      if (r.ok) YK.toast('已保存到 ' + r.path, 'ok');
      else if (!r.canceled) YK.toast(r.error || '保存失败', 'err');
    });
    YK.$('#edOpenFolder', panel) && (YK.$('#edOpenFolder').onclick = () => { if (E.result) window.api.invoke('shell:showItem', E.result); });
    YK.$('#edPlayRes', panel) && (YK.$('#edPlayRes').onclick = () => { if (E.result) YK.playVideo(E.result, E.name); });
  }

  function addTextOverlay(text, kind, size) {
    const outDur = totalSegDur() / E.speed;
    const t = {
      text: String(text), kind: kind || 'text',
      x: 0.5, y: kind === 'sticker' ? 0.22 + Math.random() * 0.16 : 0.72 + Math.random() * 0.08,
      size: size || 0.07, color: '#FFFFFF',
      outline: kind === 'sticker' ? true : lastTxtStyle.outline,
      bgOn: kind === 'sticker' ? false : lastTxtStyle.bgOn,
      startMs: 0, endMs: Math.round(outDur * 1000)
    };
    E.texts.push(t);
    E.selText = E.texts.length - 1;
    E.tab = 'text';
    renderPanel();
    renderOverlay();
    updateTimeline();
  }
  function duplicateTextOverlay() {
    const t = E.texts[E.selText]; if (!t) return;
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
    const t = E.texts[E.selText]; if (!t) return;
    const outDur = Math.max(0.001, totalSegDur() / E.speed);
    const cur = outputTimeOf(E.curTime);
    const t0 = (t.startMs || 0) / 1000;
    const t1 = t.endMs > 0 ? t.endMs / 1000 : outDur;
    if (!(cur > t0 + 0.08 && cur < t1 - 0.08)) { YK.toast('请把播放头移到该图层时间段中间再分割', 'err'); return; }
    const copy = Object.assign({}, t, { startMs: Math.round(cur * 1000), endMs: Math.round(t1 * 1000) });
    t.endMs = Math.round(cur * 1000);
    E.texts.splice(E.selText + 1, 0, copy);
    E.selText += 1;
    renderPanel(); renderOverlay(); updateTimeline();
    YK.toast('已在该时间点分割图层', 'ok');
  }
  function deleteTextOverlay() {
    if (!E.texts[E.selText]) return;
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
      segments: E.segs.map((s) => ({ s: s.s, e: s.e })),
      resolution: E.resolution, fps: E.fps, bitrate: E.bitrate, allowUpscale: E.allowUpscale, origDirect: E.origDirect,
      cropRatio: E.cropRatio, rotate: E.rotate, mirror: E.mirror,
      speed: E.speed, muted: E.muted, volume: E.volume,
      filterKey: E.filterKey === 'original' ? '' : E.filterKey, filterStrength: E.filterStrength,
      texts: E.texts.map((t) => ({
        text: t.text, x: t.x, y: t.y, size: t.size, color: t.color,
        outline: t.outline !== false, bgOn: !!t.bgOn, startMs: t.startMs, endMs: t.endMs
      })),
      pip: E.pipPath ? { path: E.pipPath, x: E.pip.x, y: E.pip.y, scale: E.pip.scale, startMs: E.pip.startMs || 0, endMs: E.pip.endMs || 0 } : null,
      bgm: E.bgmPath ? { path: E.bgmPath, volume: E.bgmVol, fadeIn: E.bgmFadeIn, fadeOut: E.bgmFadeOut } : null
    };
    E.busy = true; E.pct = 0; E.msg = '正在导出成片…'; E.msgType = ''; E.result = '';
    if (E.playing) { const v = video(); if (v) v.pause(); }
    renderPanel();
    const r = await YK.runJob('editor', params, (pct) => {
      E.pct = pct;
      const bar = YK.$('#edBar'); if (bar) bar.style.width = pct + '%';
    }, (id) => { E.jobId = id; });
    E.busy = false; E.jobId = '';
    if (r.ok) {
      E.pct = 100; E.msg = '导出完成 · ' + r.path; E.msgType = 'ok'; E.result = r.path;
      YK.toast('成片已导出到输出目录', 'ok');
    } else if (r.cancelled) {
      E.msg = '已取消导出'; E.msgType = 'err';
    } else {
      E.msg = '导出失败：' + (r.error || '未知错误'); E.msgType = 'err';
    }
    renderPanel();
  }

  window.addEventListener('resize', () => { if (YK.state.page === 'tools' && YK.state.tool === 'editor' && YK.$('#edOverlay')) renderOverlay(); });

  YK.toolEditor = {
    render(presetPath) {
      if (presetPath) loadFile(presetPath); else render();
    },
    dispose() { E.playing = false; fullShow(false); if (E.busy && E.jobId) YK.cancelJob(E.jobId); },
    reset() { resetAll(); }
  };
})();