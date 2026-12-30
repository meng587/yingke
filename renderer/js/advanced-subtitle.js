/* 字幕烧录（桌面端） */
(function () {
  const YK = window.YK;
  const { head, nameOf, esc, ST, ratioOfPos, posOfRatio, ratioLabel, subStyleHint, ensureSubStyle, saveSubStyle, fmtOffsetMs, shiftCueList } = YK.adv;

  /* ==================== 字幕烧录 ==================== */
  const S = {
    path: '', info: null, sub: '', cues: [], cueIdx: 0, offsetMs: 0,
    busy: false, jobId: '', pct: 0, out: '', err: '',
    pvUrl: '', pvLoading: false, pvSeq: 0, pvBox: null, dragging: false,
    previewMs: 500, scrubbing: false, pvTimer: null, pvCache: new Map(), pvLastScrub: 0
  };
  const fmtOffset = fmtOffsetMs;
  function shiftedCues() { return shiftCueList(S.cues, S.offsetMs); }
  const fmtPlayTime = (ms) => YK.fmtClockMs(ms, true);
  const fmtCueTime = (ms) => YK.fmtClockMs(ms, false);
  function cueTimeFor(idx) {
    const c = S.cues[idx];
    if (!c) return 500;
    return Math.max(0, Math.round(Number(c.t0Ms) + (Number(S.offsetMs) || 0) + 200));
  }
  function cueIndexAt(ms) {
    if (!S.cues.length) return -1;
    const off = Number(S.offsetMs) || 0;
    let nearest = 0, best = Infinity;
    for (let i = 0; i < S.cues.length; i++) {
      const t0 = Number(S.cues[i].t0Ms) + off;
      const t1 = Number(S.cues[i].t1Ms) + off;
      if (ms >= t0 && ms <= t1) return i;
      const d = Math.min(Math.abs(ms - t0), Math.abs(ms - t1));
      if (d < best) { best = d; nearest = i; }
    }
    return nearest;
  }
  function cancelPvTimer() {
    if (S.pvTimer) { clearTimeout(S.pvTimer); S.pvTimer = null; }
  }
  function schedulePreview(delay) {
    const d = Math.max(0, delay == null ? 180 : delay);
    /* 拖动中节流约 180ms 连续取帧；松手(delay=0)立即取最后一帧 */
    if (d > 0 && S.scrubbing) {
      const now = Date.now();
      const since = now - (S.pvLastScrub || 0);
      if (since >= 180) {
        cancelPvTimer();
        S.pvLastScrub = now;
        loadSPreview();
        return;
      }
      if (S.pvTimer) return;
      S.pvTimer = setTimeout(() => {
        S.pvTimer = null;
        S.pvLastScrub = Date.now();
        loadSPreview();
      }, Math.max(16, 180 - since));
      return;
    }
    cancelPvTimer();
    if (!S.scrubbing) { S.pvLoading = true; renderS(); }
    S.pvTimer = setTimeout(() => { S.pvTimer = null; loadSPreview(); }, d);
  }
  function syncScrubDom() {
    const cue = S.cues[S.cueIdx] || null;
    const pv = YK.$('#sbPvSub');
    if (pv) pv.textContent = cue ? (cue.text || '（空字幕）') : '字幕预览';
    const ta = YK.$('#sbText');
    if (ta && document.activeElement !== ta) ta.value = cue ? (cue.text || '') : '';
    const info = YK.$('#sbCueInfo');
    if (info && cue) {
      const off = Number(S.offsetMs) || 0;
      info.innerHTML = '<b>' + (S.cueIdx + 1) + '</b> / ' + S.cues.length + ' 句 · ' +
        fmtCueTime(Math.max(0, cue.t0Ms + off)) + ' – ' + fmtCueTime(Math.max(0, cue.t1Ms + off));
    }
    const tv = YK.$('#sbTimeVal');
    if (tv) tv.textContent = fmtPlayTime(S.previewMs);
    const pvTime = YK.$('#sbPvTime');
    if (pvTime) pvTime.textContent = fmtPlayTime(S.previewMs);
    YK.$$('[data-cue]').forEach((el) => {
      el.classList.toggle('on', Number(el.getAttribute('data-cue')) === S.cueIdx);
    });
  }
  const PV_H = 340;

  async function loadS(p) {
    if (!p) return;
    let info = null;
    try { info = await window.api.invoke('media:probe', p); } catch (e) { info = null; }
    if (!info || !info.ok) { YK.toast('无法读取该视频', 'err'); return; }
    await ensureSubStyle();
    S.path = p; S.info = info; S.out = ''; S.err = ''; S.pct = 0;
    if (S.cueIdx >= S.cues.length) S.cueIdx = 0;
    S.previewMs = S.cues.length ? cueTimeFor(S.cueIdx) : 500;
    renderS();
    cancelPvTimer();
    loadSPreview();
  }

  async function loadSubFile(p) {
    if (!p) return false;
    let r = null;
    try { r = await window.api.invoke('media:parseSub', p); } catch (e) { r = null; }
    if (!r || !r.cues || !r.cues.length) {
      YK.toast((r && r.error) || '字幕文件没有解析到条目', 'err');
      return false;
    }
    S.sub = p; S.cues = r.cues.map((c) => ({ t0Ms: c.t0Ms, t1Ms: c.t1Ms, text: c.text || '', dirty: false })); S.cueIdx = 0; S.offsetMs = 0; S.out = ''; S.err = '';
    S.previewMs = cueTimeFor(0);
    renderS();
    cancelPvTimer();
    loadSPreview();
    return true;
  }

  async function loadSPreview() {
    if (!S.path) return;
    const seq = ++S.pvSeq;
    const transfer = (S.info && S.info.colorTransfer) || '';
    const tSec = Math.max(0, (Number(S.previewMs) || 0) / 1000);
    const cacheKey = S.path + '|' + Math.round(tSec * 20) + '|' + transfer;
    const setImgQuiet = (url) => {
      if (!url) return;
      const img = YK.$('#sbPvImg');
      if (img) img.src = url + '?t=' + Date.now();
    };
    const cached = S.pvCache.get(cacheKey);
    if (cached) {
      S.pvUrl = cached;
      S.pvLoading = false;
      if (S.scrubbing) setImgQuiet(cached); else renderS();
      return;
    }
    S.pvLoading = true;
    if (!S.scrubbing) renderS();
    let url = '';
    try {
      const r = await window.api.invoke('media:previewFrame', {
        filePath: S.path, timeSec: tSec, key: 'sb_' + seq, transfer
      });
      if (seq !== S.pvSeq) return;
      if (r && r.ok) url = YK.fileUrl(r.path) + '?t=' + Date.now();
    } catch (e) { /* ignore */ }
    if (seq !== S.pvSeq) return;
    if (url) {
      S.pvCache.set(cacheKey, url);
      while (S.pvCache.size > 36) {
        const first = S.pvCache.keys().next().value;
        S.pvCache.delete(first);
      }
    }
    S.pvUrl = url; S.pvLoading = false;
    if (S.scrubbing) setImgQuiet(url); else renderS();
  }

  function jumpToCue(n) {
    if (S.busy || !S.cues.length) return;
    if (n < 0 || n >= S.cues.length) return;
    S.cueIdx = n;
    S.previewMs = cueTimeFor(n);
    S.scrubbing = false;
    S.out = '';
    cancelPvTimer();
    renderS();
    loadSPreview();
  }

  function stepCue(d) {
    if (S.busy || !S.cues.length) return;
    jumpToCue(S.cueIdx + d);
  }

  function layoutPreview() {
    const stage = YK.$('#sbStage');
    if (!stage || !S.pvBox) return;
    const b = S.pvBox;
    const img = YK.$('#sbPvImg');
    if (img) {
      img.style.left = b.offX + 'px'; img.style.top = b.offY + 'px';
      img.style.width = b.imgW + 'px'; img.style.height = b.imgH + 'px';
    }
    const sub = YK.$('#sbPvSub');
    if (sub) {
      sub.style.left = (b.offX + b.imgW * 0.05) + 'px';
      sub.style.width = (b.imgW * 0.9) + 'px';
      sub.style.top = (b.offY + b.imgH * ST.ratio) + 'px';
      const fpx = Math.max(5, ST.font * b.imgH / 1080);
      sub.style.fontSize = fpx + 'px';
      sub.style.lineHeight = (fpx * 1.32) + 'px';
    }
  }

  function measurePreview() {
    const stage = YK.$('#sbStage');
    if (!stage) return;
    const boxW = stage.clientWidth || 800;
    const boxH = stage.clientHeight || PV_H;
    const dw = (S.info && (S.info.displayWidth || S.info.width)) || 1280;
    const dh = (S.info && (S.info.displayHeight || S.info.height)) || 720;
    const k = Math.min(boxW / dw, boxH / dh);
    const imgW = dw * k, imgH = dh * k;
    S.pvBox = { offX: (boxW - imgW) / 2, offY: (boxH - imgH) / 2, imgW, imgH };
    layoutPreview();
  }

  function bindPreviewDrag() {
    const sub = YK.$('#sbPvSub');
    if (!sub) return;
    sub.onpointerdown = (ev) => {
      if (S.busy || !S.pvBox) return;
      ev.preventDefault();
      try { sub.setPointerCapture(ev.pointerId); } catch (e) { /* ignore */ }
      S.dragging = true;
      sub.classList.add('dragging');
      const startY = ev.clientY;
      const base = ST.ratio;
      const tag = YK.$('#sbPvTag');
      const move = (e2) => {
        if (!S.pvBox) return;
        let r = base + (e2.clientY - startY) / S.pvBox.imgH;
        r = Math.max(0.06, Math.min(0.97, r));
        ST.ratio = r;
        sub.style.top = (S.pvBox.offY + S.pvBox.imgH * r) + 'px';
        if (tag) { tag.textContent = Math.round(r * 100) + '%'; tag.style.color = 'var(--accent)'; }
      };
      const up = () => {
        S.dragging = false;
        sub.classList.remove('dragging');
        window.removeEventListener('pointermove', move);
        window.removeEventListener('pointerup', up);
        window.removeEventListener('pointercancel', up);
        saveSubStyle();
        invalidateSubOut();
        renderS();
      };
      window.addEventListener('pointermove', move);
      window.addEventListener('pointerup', up);
      window.addEventListener('pointercancel', up);
    };
  }

  function invalidateSubOut() {
    if (S.out) S.out = '';
    if (S.err) S.err = '';
    const slot = YK.$('#sbResSlot'); if (slot) slot.innerHTML = '';
    const errEl = YK.$('#sbErr'); if (errEl) errEl.remove();
  }

  function renderS() {
    const root = YK.$('#pageRoot');
    if (!root) return;
    let html = head('字幕烧录', '导入 SRT / ASS 字幕，直接烧进画面，导出即带字幕的成片');
    if (!S.path) {
      html += YK.toolEmpty({
        icon: 'subtitle', title: '先选择视频，再选择字幕文件',
        desc: '导入 SRT / ASS 字幕，实时预览并直接烧进画面，导出带字幕的成片。',
        feats: ['实时预览', '字号 / 位置可调', '整条偏移', '可带入剪辑'],
        btnId: 'sbPick', btnText: '选择视频'
      });
      root.innerHTML = html;
      YK.$('#toolBack').onclick = () => YK.closeTool();
      YK.$('#sbPick').onclick = async () => {
        const f = await window.api.invoke('dialog:pick', { kind: 'video', title: '选择视频' });
        if (f && f.length) loadS(f[0]);
      };
      return;
    }
    const okSub = !!S.sub;
    const pos = posOfRatio(ST.ratio);
    const cue = S.cues[S.cueIdx] || null;
    const off = Number(S.offsetMs) || 0;
    const cueStart = cue ? Math.max(0, cue.t0Ms + off) : 0;
    const cueEnd = cue ? Math.max(0, cue.t1Ms + off) : 0;
    const pvText = cue ? (cue.text || '（空字幕）') : '字幕预览';
    const durMs = Math.round(((S.info && Number(S.info.duration)) || 0) * 1000);
    const lastCueEnd = S.cues.length ? Math.max(0, Math.round(S.cues[S.cues.length - 1].t1Ms + off)) : 0;
    const maxPvMs = Math.max(1000, durMs, lastCueEnd + 500, Math.round(S.previewMs) + 200);
    const pvTag = S.pvLoading ? '取帧中…' : (S.dragging ? Math.round(ST.ratio * 100) + '%' : (pos < 0 ? '自定义 · ' + Math.round(ST.ratio * 100) + '%' : '按住字幕上下拖'));
    const editedCount = S.cues.filter((c) => c && c.dirty).length;
    const posText = pos === 0 ? '上（10%）' : (pos === 1 ? '中（50%）' : (pos === 2 ? '下（90%）' : '自定义 ' + Math.round(ST.ratio * 100) + '%'));
    const videoName = window.api.basename(S.path);
    const subName = okSub ? window.api.basename(S.sub) : '';
    const fileLine = videoName + (subName ? ' · ' + subName + ' · ' + S.cues.length + ' 条' : ' · 尚未选择字幕');

    html = head('字幕烧录', '<span class="mono" title="' + esc(S.path) + '">' + esc(videoName) + '</span>',
      '<button class="btn small" id="sbChangeHead"' + (S.busy ? ' disabled' : '') + '>更换视频</button>');
    const resHtml = (!S.busy && S.out) ? YK.toolResult({
      path: S.out, kind: 'video', title: '字幕成片',
      actions: ['save', 'reveal', 'play', 'edit', 'compare']
    }) : '';
    html += '<div id="sbResSlot">' + resHtml + '</div>';

    const pct = Math.max(0, Math.min(100, Math.round((S.previewMs / maxPvMs) * 100)));
    const segs = S.cues.map((c, i) => {
      const t0 = Math.max(0, Number(c.t0Ms) + off);
      const t1 = Math.max(0, Number(c.t1Ms) + off);
      const l = Math.max(0, Math.min(100, (t0 / maxPvMs) * 100));
      const w = Math.max(0.8, Math.min(100 - l, ((t1 - t0) / maxPvMs) * 100));
      const lab = w >= 7 ? '第' + (i + 1) + '句' : '';
      return '<button type="button" class="sb-seg' + (i === S.cueIdx ? ' on' : '') + (c.dirty ? ' dirty' : '') +
        '" data-cue="' + i + '" style="left:' + l.toFixed(2) + '%;width:' + w.toFixed(2) + '%" title="第' + (i + 1) + '句">' +
        (lab ? '<span class="sb-seg-lab">' + lab + '</span>' : '') + '</button>';
    }).join('');
    const ticks = [0, 1, 2, 3, 4].map((k) => '<span>' + YK.fmtDur((maxPvMs / 1000) * k / 4) + '</span>').join('');
    const cueRows = S.cues.map((c, i) => {
      const t0 = Math.max(0, Number(c.t0Ms) + off);
      const t1 = Math.max(0, Number(c.t1Ms) + off);
      return '<button type="button" class="sb-cue-row' + (i === S.cueIdx ? ' on' : '') + '" data-cue="' + i + '">' +
        '<span class="sb-cue-idx">' + (i + 1) + '</span>' +
        '<span class="sb-cue-time">' + fmtCueTime(t0) + ' – ' + fmtCueTime(t1) + '</span>' +
        '<span class="sb-cue-txt">' + esc(c.text || '（空）') + '</span>' +
        (c.dirty ? '<span class="sb-cue-dot" title="已修改"></span>' : '') +
        '</button>';
    }).join('');

    html += '<div class="sb-layout"><div class="sb-left">';

    /* 左栏：预览画面 */
    html += '<div class="card sb-pv-card"><div class="sb-pv-head">' +
      '<span class="sb-pv-title">画面预览</span>' +
      '<span class="sb-pv-tag" id="sbPvTag" style="color:' + ((pos < 0 || S.dragging) ? 'var(--accent2)' : 'var(--sub)') + '">' + pvTag + '</span>' +
      '<span class="sb-pv-file" title="' + esc(fileLine) + '">' + esc(fileLine) + '</span>' +
      '<button class="btn small' + (okSub ? ' ghost' : '') + '" id="sbPickSub"' + (S.busy ? ' disabled' : '') + '>' + (okSub ? '换字幕' : '选择字幕') + '</button>' +
      '</div>' +
      '<div id="sbStage" class="sb-stage">' +
      (S.pvUrl ? '<img id="sbPvImg" src="' + esc(S.pvUrl) + '" style="position:absolute;border-radius:6px;object-fit:fill" alt="">' : '') +
      '<div class="sb-pv-chip">画面预览</div>' +
      (S.cues.length ? '<div class="sb-pv-overlay">按住字幕上下拖动调整位置</div>' : '') +
      '<div id="sbPvSub" style="position:absolute;transform:translateY(-50%);text-align:center;color:#fff;font-weight:700;white-space:pre-wrap;word-break:break-word;cursor:grab;user-select:none;padding:4px 0;border-radius:6px;border:1px solid transparent;text-shadow:0 0 3px #000,1px 0 2px #000,-1px 0 2px #000,0 1px 2px #000,0 -1px 2px #000">' + esc(pvText) + '</div>' +
      '<div class="sb-pv-time" id="sbPvTime">' + fmtPlayTime(S.previewMs) + '</div>' +
      (!S.pvUrl && !S.pvLoading ? '<div class="muted small" style="position:absolute;left:0;right:0;top:46%;text-align:center">暂无预览帧</div>' : '') +
      '</div>' +
      '<div class="sb-pv-foot"><span>预览里的位置就是成片位置</span><span>·</span><span>字号 <b>' + Math.round(ST.font) + '</b></span><span>·</span><span>位置 <b>' + esc(posText) + '</b></span><span class="sp">拖动后即时落盘</span></div>' +
      '</div>';

    /* 左栏：时间轴 + 偏移 */
    html += '<div class="card sb-tl-card"><div class="sb-tl-head">' +
      '<button class="btn small ghost" id="sbPrevCue"' + (cue && S.cueIdx > 0 && !S.busy ? '' : ' disabled') + '>‹ 上一句</button>' +
      '<button class="btn small ghost" id="sbNextCue"' + (cue && S.cueIdx < S.cues.length - 1 && !S.busy ? '' : ' disabled') + '>下一句 ›</button>' +
      (cue ? '<span class="sb-tl-info" id="sbCueInfo"><b>' + (S.cueIdx + 1) + '</b> / ' + S.cues.length + ' 句 · ' + fmtCueTime(cueStart) + ' – ' + fmtCueTime(cueEnd) + '</span>' : '<span class="sb-tl-info">未选择字幕</span>') +
      '<span class="sb-tl-now"><b id="sbTimeVal">' + fmtPlayTime(S.previewMs) + '</b><small>时间轴预览</small></span>' +
      '</div>';
    if (S.cues.length) {
      html += '<div class="sb-timeline">' +
        '<div class="sb-segs">' + segs + '</div>' +
        '<input type="range" id="sbTime" class="sb-range" min="0" max="' + maxPvMs + '" step="50" value="' + Math.max(0, Math.min(maxPvMs, Math.round(S.previewMs))) + '" style="--p:' + pct + '%">' +
        '<div class="sb-ticks">' + ticks + '</div>' +
        '</div>';
    } else {
      html += '<div class="sb-empty-sub" style="margin-top:10px">选择字幕后这里显示分句时间轴，点击分句可直接定位</div>';
    }
    html += '<div class="sb-offset-row">' +
      '<span class="sb-offset-label">字幕偏移</span>' +
      '<span class="sb-offset-val">' + fmtOffset(off) + '</span>' +
      '<button class="btn tiny ghost" data-sb-off="-1000"' + (S.busy ? ' disabled' : '') + '>-1s</button>' +
      '<button class="btn tiny ghost" data-sb-off="-100"' + (S.busy ? ' disabled' : '') + '>-0.1s</button>' +
      '<button class="btn tiny ghost" data-sb-off="100"' + (S.busy ? ' disabled' : '') + '>+0.1s</button>' +
      '<button class="btn tiny ghost" data-sb-off="1000"' + (S.busy ? ' disabled' : '') + '>+1s</button>' +
      '<button class="btn tiny ghost reset" data-sb-off="0"' + (off && !S.busy ? '' : ' disabled') + '>归零</button>' +
      '</div></div>';
    html += '</div>'; /* sb-left */

    /* 右栏：字幕列表 + 当前句 + 样式 + 导出烧录 */
    html += '<div class="sb-right"><div class="card sb-side-card">';
    html += '<div class="sb-sec"><div class="sb-sec-head"><span class="t">字幕列表</span><span class="mini">点击定位</span>' +
      '<span class="hint muted small">共 ' + S.cues.length + ' 条' + (editedCount ? ' · 已修改 ' + editedCount : '') + '</span></div>' +
      (S.cues.length ? '<div class="sb-cue-list">' + cueRows + '</div>' : '<div class="sb-empty-sub">还没有字幕，点上方「选择字幕」导入 SRT / ASS</div>') +
      '</div>';

    if (cue) {
      html += '<div class="sb-sec"><div class="sb-sec-head"><span class="t">当前句文本</span><span class="hint muted small">第 ' + (S.cueIdx + 1) + ' 句 · 仅本次任务</span></div>' +
        '<textarea class="sb-textarea" id="sbText" rows="2" placeholder="当前句字幕文本，支持换行">' + esc(cue.text || '') + '</textarea>' +
        '<div class="sb-style-row"><span class="lbl">字号</span>' +
        '<input type="range" min="12" max="48" step="1" id="sbFont" value="' + Math.round(ST.font) + '">' +
        '<b class="val" id="sbFontVal">' + Math.round(ST.font) + '</b>' +
        '<span class="lbl">位置</span><div class="chips">' +
        ['上', '中', '下'].map((t, i) => '<button class="chip click' + (pos === i ? ' active' : '') + '" data-pos="' + i + '">' + t + '</button>').join('') +
        (pos < 0 ? '<span class="chip active">自定义</span>' : '') + '</div></div>' +
        '<div class="sb-note">修改会实时反映到预览，并随烧录和导出生效；不改原字幕文件。白字黑描边、居中自动折行，HDR 源会先做 SDR 色调映射。</div>' +
        '</div>';
    }

    html += '<div class="sb-sec sb-sec-actions"><div class="sb-sec-head"><span class="t">导出与烧录</span><span class="hint muted small">导出包含修改与偏移</span></div>' +
      '<div class="sb-export-row">' +
      '<button class="btn small" id="sbToEditor" title="把当前视频和修改/偏移后的字幕带入剪辑器，字幕铺成文字图层，导出即烧录"' + (S.busy || !S.path || !S.cues.length ? ' disabled' : '') + '>带字幕进剪辑</button>' +
      '<button class="btn small ghost" id="sbExportSrt"' + (S.busy || !S.cues.length ? ' disabled' : '') + '>导出 SRT</button>' +
      '<button class="btn small ghost" id="sbExportAss"' + (S.busy || !S.cues.length ? ' disabled' : '') + '>导出 ASS</button></div>' +
      '<div class="sb-run-row"><button class="btn primary sb-run-btn" id="sbRun"' + (S.busy || !okSub ? ' disabled' : '') + '>' +
      (S.busy ? '正在烧录…' : '开始烧录') + '</button>' +
      (S.busy ? '<button class="btn small" id="sbStop">取消</button>' : '') + '</div>';
    if (S.busy) {
      html += '<div class="progress-panel"><div class="row" style="justify-content:space-between"><span class="small">正在烧录字幕</span><span class="small" id="sbPct">' + S.pct + '%</span></div>' +
        '<div class="progress-bar"><i id="sbBar" style="width:' + S.pct + '%"></i></div></div>';
    }
    if (S.err) html += '<div class="muted small" id="sbErr" style="margin-top:10px;color:var(--red)">' + esc(S.err) + '</div>';
    html += '</div></div></div></div>'; /* actions, side-card, sb-right, sb-layout */
    root.innerHTML = html;

    measurePreview();
    bindPreviewDrag();

    YK.$('#toolBack').onclick = () => { if (S.busy) YK.cancelJob(S.jobId); YK.closeTool(); };
    const changeVideo = async () => {
      if (S.busy) { YK.toast('请等待烧录完成或取消', 'err'); return; }
      const f = await window.api.invoke('dialog:pick', { kind: 'video', title: '选择视频' });
      if (f && f.length) loadS(f[0]);
    };
    YK.$('#sbChangeHead') && (YK.$('#sbChangeHead').onclick = changeVideo);
    YK.$('#sbPickSub').onclick = async () => {
      if (S.busy) return;
      const f = await window.api.invoke('dialog:pick', { kind: 'subtitle', title: '选择字幕文件' });
      if (f && f.length) loadSubFile(f[0]);
    };
    if (resHtml) YK.bindToolResult(YK.$('#sbResSlot'), { path: S.out, title: '字幕成片', original: S.path, kind: 'video' });
    YK.$$('.sb-cue-row').forEach((el) => {
      el.onclick = () => jumpToCue(Number(el.getAttribute('data-cue')));
    });
    YK.$$('.sb-seg').forEach((el) => {
      el.onclick = () => jumpToCue(Number(el.getAttribute('data-cue')));
    });
    const prevCue = YK.$('#sbPrevCue');
    if (prevCue) prevCue.onclick = () => stepCue(-1);
    const nextCue = YK.$('#sbNextCue');
    if (nextCue) nextCue.onclick = () => stepCue(1);
    const timeEl = YK.$('#sbTime');
    if (timeEl) {
      const paintRange = () => {
        const mx = Number(timeEl.max) || 1;
        timeEl.style.setProperty('--p', Math.round((Number(timeEl.value) / mx) * 100) + '%');
      };
      timeEl.oninput = () => {
        if (S.busy) return;
        S.scrubbing = true;
        S.previewMs = Math.max(0, Number(timeEl.value) || 0);
        const idx = cueIndexAt(S.previewMs);
        if (idx >= 0) S.cueIdx = idx;
        invalidateSubOut();
        paintRange();
        syncScrubDom();
        schedulePreview(170);
      };
      timeEl.onchange = () => {
        if (S.busy) return;
        S.scrubbing = false;
        schedulePreview(0);
      };
    }
    YK.$$('[data-sb-off]').forEach((el) => {
      el.onclick = () => {
        if (S.busy) return;
        const v = el.getAttribute('data-sb-off');
        S.offsetMs = v === '0' ? 0 : Math.max(-300000, Math.min(300000, S.offsetMs + Number(v)));
        invalidateSubOut();
        S.previewMs = cueTimeFor(S.cueIdx);
        schedulePreview(180);
      };
    });
    const textEl = YK.$('#sbText');
    if (textEl && cue) {
      textEl.oninput = () => {
        const idx = S.cueIdx;
        if (S.cues[idx]) S.cues[idx].dirty = true;
        S.cues[idx].text = textEl.value;
        const pv = YK.$('#sbPvSub');
        if (pv) pv.textContent = textEl.value || ' ';
        const row = YK.$('.sb-cue-row[data-cue="' + idx + '"]');
        if (row) {
          const txt = row.querySelector('.sb-cue-txt');
          if (txt) txt.textContent = textEl.value || '（空）';
          if (!row.querySelector('.sb-cue-dot')) {
            const dot = document.createElement('span');
            dot.className = 'sb-cue-dot';
            dot.title = '已修改';
            row.appendChild(dot);
          }
        }
        const seg = YK.$('.sb-seg[data-cue="' + idx + '"]');
        if (seg) seg.classList.add('dirty');
        invalidateSubOut();
      };
    }
    YK.$$('[data-pos]').forEach((el) => {
      el.onclick = () => {
        if (S.busy) return;
        ST.ratio = ratioOfPos(Number(el.getAttribute('data-pos')));
        saveSubStyle();
        invalidateSubOut();
        renderS();
      };
    });
    const fontEl = YK.$('#sbFont');
    if (fontEl) {
      const applyFont = () => {
        ST.font = Math.max(12, Math.min(48, Math.round(Number(fontEl.value) || 24)));
        const val = YK.$('#sbFontVal'); if (val) val.textContent = String(ST.font);
        layoutPreview();
        invalidateSubOut();
      };
      fontEl.oninput = applyFont;
      fontEl.onchange = () => { applyFont(); saveSubStyle(); };
    }
    YK.$('#sbRun').onclick = async () => {
      if (!S.sub) return;
      const cues = shiftedCues();
      if (!cues.length) { YK.toast('当前偏移后没有可烧录的字幕条目', 'err'); return; }
      saveSubStyle();
      S.busy = true; S.err = ''; S.out = ''; S.pct = 0; renderS();
      const r = await YK.runJob('subtitle', {
        input: S.path, subtitle: S.sub, cues, fontSize: Math.round(ST.font), posRatio: ST.ratio,
        name: nameOf(S.path) + '_字幕'
      }, (pct) => {
        S.pct = pct;
        const bar = YK.$('#sbBar'); if (bar) bar.style.width = pct + '%';
        const lab = YK.$('#sbPct'); if (lab) lab.textContent = pct + '%';
      }, (jobId) => { S.jobId = jobId; });
      S.busy = false;
      if (r && r.ok) { S.out = r.path; YK.toast('字幕烧录完成', 'ok'); }
      else S.err = (r && r.error) || '烧录失败';
      renderS();
    };
    const stopBtn = YK.$('#sbStop');
    if (stopBtn) stopBtn.onclick = () => { if (S.jobId) YK.cancelJob(S.jobId); };
    const doExport = async (format) => {
      if (S.busy || !S.cues.length) return;
      const cues = shiftedCues();
      if (!cues.length) { YK.toast('当前偏移后没有可导出的字幕条目', 'err'); return; }
      const stem = S.path ? nameOf(S.path) : (S.sub ? window.api.basename(S.sub).replace(/\.[^.]+$/, '') : '字幕');
      let r = null;
      try {
        r = await window.api.invoke('subtitle:save', {
          cues, format, name: stem + '_字幕', fontSize: Math.round(ST.font), posRatio: ST.ratio
        });
      } catch (e) { r = { ok: false, error: e && e.message || String(e) }; }
      if (r && r.ok) YK.toast('已导出 ' + window.api.basename(r.path), 'ok');
      else if (r && !r.canceled) YK.toast((r && r.error) || '导出失败', 'err');
    };
    const exSrt = YK.$('#sbExportSrt');
    if (exSrt) exSrt.onclick = () => doExport('srt');
    const exAss = YK.$('#sbExportAss');
    if (exAss) exAss.onclick = () => doExport('ass');
    const toEd = YK.$('#sbToEditor');
    if (toEd) toEd.onclick = () => {
      if (S.busy || !S.path) { YK.toast('请先选择视频', 'err'); return; }
      const cues = shiftedCues();
      if (!cues.length) { YK.toast('当前偏移后没有可带入的字幕条目', 'err'); return; }
      saveSubStyle();
      YK.openTool('editor', {
        presetPath: S.path,
        presetSubs: cues.map((c) => ({ t0Ms: c.t0Ms, t1Ms: c.t1Ms, text: c.text })),
        presetSubFont: ST.font,
        presetSubPos: ST.ratio
      });
    };
  }

  window.addEventListener('resize', () => { if (YK.$('#sbStage') && S.pvBox) { measurePreview(); } });

  YK.toolSubtitle = {
    render(presetPath, opts) {
      ensureSubStyle().then(async () => {
        if (presetPath) await loadS(presetPath); else renderS();
        if (opts && opts.presetSub) await loadSubFile(opts.presetSub);
      });
    },
    dispose() { if (S.busy && S.jobId) YK.cancelJob(S.jobId); S.busy = false; cancelPvTimer(); }
  };
})();
