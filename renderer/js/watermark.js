/* 去水印工具（对应 Watermark.ets：框选区域 + 马赛克/模糊/抹除 + 时间段） */
(function () {
  const YK = window.YK;
  const W = {
    path: '', info: null, boxes: [], sel: -1,
    drawMode: 'rect', // rect 框选 | tap 点选自动贴合
    curTime: 0,
    defMode: 'mosaic', defStrength: 8,
    busy: false, jobId: '', pct: 0, msg: '', msgType: '', result: '',
    seq: 1
  };

  function resetAll() {
    W.path = ''; W.info = null; W.boxes = []; W.sel = -1; W.drawMode = 'rect'; W.curTime = 0;
    W.defMode = 'mosaic'; W.defStrength = 8; W.busy = false; W.jobId = ''; W.pct = 0; W.msg = ''; W.msgType = ''; W.result = ''; W.seq = 1;
  }

  async function loadFile(filePath) {
    if (W.busy && W.jobId) YK.cancelJob(W.jobId);
    resetAll();
    if (!filePath) { render(); return; }
    let info;
    try { info = await window.api.invoke('media:probe', filePath); } catch (e) { info = { ok: false, error: e.message }; }
    if (!info || !info.ok) { YK.toast('无法读取该视频', 'err'); render(); return; }
    W.path = filePath; W.info = info;
    const s = (window.YK.state.settings || {});
    if (s.wmMode) W.defMode = ['mosaic', 'blur', 'erase'][Math.max(0, Math.min(2, Number(s.wmMode) - 1))] || 'mosaic';
    if (s.wmStrength) W.defStrength = Math.max(1, Math.min(10, Number(s.wmStrength)));
    render();
  }

  function render() {
    const root = YK.$('#pageRoot');
    if (!W.path) {
      root.innerHTML = YK.toolHead({ group: '创作编辑', icon: 'watermark', badge: '框选覆盖 · 一键盖住', title: '去水印',
        sub: '框选水印区域，马赛克 / 模糊 / 抹除，支持多区域与时间段' }) +
        YK.toolEmpty({
          icon: 'watermark', title: '选择一个要去水印的视频',
          desc: '框选水印区域，马赛克 / 模糊 / 智能抹除，支持多区域与时间段。',
          feats: ['拖拽框选', '点选自动贴合', '多区域', '时间段生效'],
          btnId: 'wmPick', btnText: '选择视频'
        });
      YK.$('#toolBack').onclick = () => YK.closeTool();
      YK.$('#wmPick').onclick = async () => {
        const files = await window.api.invoke('dialog:pick', { kind: 'video', title: '选择视频' });
        if (files && files.length) loadFile(files[0]);
      };
      return;
    }
    const info = W.info;
    const fname = window.api.basename(W.path);
    const resHtml = (!W.busy && W.result) ? YK.toolResult({
      path: W.result, kind: 'video', title: '去水印成片',
      actions: ['save', 'reveal', 'play', 'edit', 'compare']
    }) : '';
    root.innerHTML = YK.toolHead({ group: '创作编辑', icon: 'watermark', badge: '框选覆盖 · 一键盖住', title: '去水印',
      sub: '<span class="mono" title="' + YK.esc(W.path) + '">' + YK.esc(fname) + '</span>',
      actions: '<button class="btn small" id="wmChange">更换视频</button>' }) +
      '<div id="wmResSlot">' + resHtml + '</div>' +
      '<div class="tool-layout wide-right"><div class="col">' +
      '<div class="card" style="padding:12px"><div class="player-box"><div class="stage-inner" id="wmStage" style="max-width:100%">' +
      '<video id="wmVideo" src="' + YK.esc(YK.fileUrl(W.path)) + '" controls preload="auto" style="width:auto;max-width:100%;max-height:420px;display:block"></video>' +
      '<div class="draw-layer" id="wmLayer"></div></div></div>' +
      '<div class="row wrap" style="margin-top:12px;gap:8px">' +
      '<span class="badge neutral">' + info.displayWidth + '×' + info.displayHeight + '</span>' +
      '<span class="badge neutral">' + YK.fmtDur(info.duration) + '</span>' +
      '<span class="muted small">在画面上按住拖动框选水印区域；选中框可拖动、右下角缩放</span>' +
      '</div></div>' +
      '<div class="card"><div class="card-title">检测与导出</div>' +
      '<div class="row wrap" style="gap:8px">' +
      '<button class="chip click' + (W.drawMode === 'rect' ? ' active' : '') + '" id="wmModeRect">拖拽框选</button>' +
      '<button class="chip click' + (W.drawMode === 'tap' ? ' active' : '') + '" id="wmModeTap">点选位置自动贴合</button>' +
      '<span class="grow"></span><button class="btn small ghost" id="wmClearAll" ' + (W.boxes.length ? '' : 'disabled') + '>清空全部区域</button></div>' +
      '<div class="inline-note" style="margin-top:8px">共 ' + W.boxes.length + ' 个区域。点选自动贴合会按水印常见尺寸（宽 22% × 高 10%）在点击处生成可调框。</div>' +
      (W.busy || (W.msg && !W.result) ? '<div class="progress-panel"><div class="row between"><span class="small sub">' + (W.busy ? '正在处理…' : '处理结果') + '</span>' +
        (W.busy ? '<button class="btn tiny danger" id="wmCancel">取消</button>' : '') + '</div>' +
        '<div class="progress-bar"><i id="wmBar" style="width:' + W.pct + '%"></i></div>' +
        '<div class="result-msg ' + (W.msgType || '') + '">' + YK.esc(W.msg) + '</div></div>' : '') +
      '<div class="row" style="margin-top:12px"><button class="btn primary" id="wmRun" ' + (W.busy || W.boxes.length === 0 ? 'disabled' : '') + '>' +
      (W.busy ? '处理中…' : '开始去水印并导出') + '</button></div>' +
      '</div></div>' +
      '<div class="card" id="wmPanel"></div></div>';

    YK.$('#toolBack').onclick = () => { if (W.busy) YK.cancelJob(W.jobId); YK.closeTool(); };
    YK.$('#wmChange').onclick = async () => {
      if (W.busy) { YK.toast('请等待处理完成或取消', 'err'); return; }
      const files = await window.api.invoke('dialog:pick', { kind: 'video', title: '选择视频' });
      if (files && files.length) loadFile(files[0]);
    };
    const v = YK.$('#wmVideo');
    v.ontimeupdate = () => { W.curTime = v.currentTime || 0; };
    v.onseeked = () => { W.curTime = v.currentTime || 0; };
    if (W.curTime > 0.01) {
      v.onloadedmetadata = () => { try { v.currentTime = Math.min(W.curTime, Number(info.duration) || 0); } catch (e) { /* ignore */ } };
    }
    YK.$('#wmModeRect').onclick = () => { if (W.busy) return; W.drawMode = 'rect'; render(); };
    YK.$('#wmModeTap').onclick = () => { if (W.busy) return; W.drawMode = 'tap'; render(); };
    YK.$('#wmClearAll').onclick = () => { if (W.busy) return; W.boxes = []; W.sel = -1; invalidateResult(); render(); };
    YK.$('#wmRun').onclick = run;
    const on = (sel, fn) => { const el = YK.$(sel); if (el) el.onclick = fn; };
    on('#wmCancel', () => { if (W.jobId) YK.cancelJob(W.jobId); });
    if (resHtml) YK.bindToolResult(YK.$('#wmResSlot'), { path: W.result, title: '去水印成片', original: W.path, kind: 'video' });

    renderLayer();
    renderPanel();
  }
  function invalidateResult() {
    if (!W.result && !W.msg) return;
    W.result = ''; W.msg = ''; W.msgType = '';
    const slot = YK.$('#wmResSlot'); if (slot) slot.innerHTML = '';
  }

  function stageRect() {
    const st = YK.$('#wmStage');
    return st ? st.getBoundingClientRect() : { width: 1, height: 1, left: 0, top: 0 };
  }

  function renderLayer() {
    const layer = YK.$('#wmLayer');
    if (!layer) return;
    const info = W.info;
    const Wpx = info.displayWidth || info.width || 1;
    const Hpx = info.displayHeight || info.height || 1;
    let html = '';
    W.boxes.forEach((b, i) => {
      html += '<div class="wm-box' + (i === W.sel ? ' active' : '') + '" data-box="' + i + '" style="left:' +
        (b.x / Wpx * 100) + '%;top:' + (b.y / Hpx * 100) + '%;width:' + (b.w / Wpx * 100) + '%;height:' + (b.h / Hpx * 100) + '%">' +
        '<span class="wm-tag">区域 ' + (i + 1) + ' · ' + modeName(b.mode) + '</span>' +
        (i === W.sel ? '<div class="ch" style="position:absolute;right:-7px;bottom:-7px;width:14px;height:14px;background:var(--accent2);border-radius:3px;cursor:nwse-resize" data-resize="' + i + '"></div>' : '') +
        '</div>';
    });
    layer.innerHTML = html;

    // 新建框（拖拽）
    layer.onmousedown = (ev) => {
      if (W.busy) return;
      if (ev.target.closest('.wm-box')) return;
      ev.preventDefault();
      const rect = stageRect();
      const sx = ev.clientX, sy = ev.clientY;
      const startX = (sx - rect.left) / rect.width, startY = (sy - rect.top) / rect.height;
      if (W.drawMode === 'tap') {
        const bw = 0.22, bh = 0.10;
        let nx = Math.max(0, Math.min(1 - bw, startX - bw / 2));
        let ny = Math.max(0, Math.min(1 - bh, startY - bh / 2));
        addBox(nx * Wpx, ny * Hpx, bw * Wpx, bh * Hpx);
        return;
      }
      let ghost = document.createElement('div');
      ghost.style.cssText = 'position:absolute;border:1.5px dashed var(--accent2);background:rgba(240,169,59,.12);pointer-events:none;';
      layer.appendChild(ghost);
      const onMove = (me) => {
        const cx = Math.max(0, Math.min(1, (me.clientX - rect.left) / rect.width));
        const cy = Math.max(0, Math.min(1, (me.clientY - rect.top) / rect.height));
        const l = Math.min(startX, cx), t = Math.min(startY, cy);
        const w = Math.abs(cx - startX), h = Math.abs(cy - startY);
        ghost.style.left = (l * 100) + '%'; ghost.style.top = (t * 100) + '%';
        ghost.style.width = (w * 100) + '%'; ghost.style.height = (h * 100) + '%';
      };
      const onUp = (me) => {
        window.removeEventListener('mousemove', onMove);
        window.removeEventListener('mouseup', onUp);
        try { ghost.remove(); } catch (e) { /* ignore */ }
        const ex = Math.max(0, Math.min(1, (me.clientX - rect.left) / rect.width));
        const ey = Math.max(0, Math.min(1, (me.clientY - rect.top) / rect.height));
        const l = Math.min(startX, ex), t = Math.min(startY, ey);
        const w = Math.abs(ex - startX), h = Math.abs(ey - startY);
        if (w * Wpx < 8 || h * Hpx < 8) return;
        addBox(l * Wpx, t * Hpx, w * Wpx, h * Hpx);
      };
      window.addEventListener('mousemove', onMove);
      window.addEventListener('mouseup', onUp);
    };

    YK.$$('[data-box]', layer).forEach((el) => {
      el.onmousedown = (ev) => {
        if (W.busy) return;
        if (ev.target.getAttribute('data-resize') !== null) return;
        ev.preventDefault();
        ev.stopPropagation();
        const i = Number(el.parentElement ? el.getAttribute('data-box') : el.getAttribute('data-box'));
        W.sel = i;
        renderLayer(); renderPanel();
        const b = W.boxes[i];
        const rect = stageRect();
        const Wpx = W.info.displayWidth || W.info.width, Hpx = W.info.displayHeight || W.info.height;
        const startX = ev.clientX, startY = ev.clientY;
        const orig = { x: b.x, y: b.y };
        const onMove = (me) => {
          const dx = (me.clientX - startX) / rect.width * Wpx;
          const dy = (me.clientY - startY) / rect.height * Hpx;
          b.x = Math.max(0, Math.min(Wpx - b.w, orig.x + dx));
          b.y = Math.max(0, Math.min(Hpx - b.h, orig.y + dy));
          const boxEl = YK.$('.wm-box[data-box="' + i + '"]');
          if (boxEl) { boxEl.style.left = (b.x / Wpx * 100) + '%'; boxEl.style.top = (b.y / Hpx * 100) + '%'; }
        };
        const onUp = () => {
          window.removeEventListener('mousemove', onMove);
          window.removeEventListener('mouseup', onUp);
          refreshBoxFields(); invalidateResult();
        };
        window.addEventListener('mousemove', onMove);
        window.addEventListener('mouseup', onUp);
      };
    });

    YK.$$('[data-resize]', layer).forEach((h) => {
      h.onmousedown = (ev) => {
        ev.preventDefault(); ev.stopPropagation();
        const i = Number(h.getAttribute('data-resize'));
        const b = W.boxes[i];
        const rect = stageRect();
        const Wpx = W.info.displayWidth || W.info.width, Hpx = W.info.displayHeight || W.info.height;
        const startX = ev.clientX, startY = ev.clientY;
        const orig = { w: b.w, h: b.h };
        const onMove = (me) => {
          const dx = (me.clientX - startX) / rect.width * Wpx;
          const dy = (me.clientY - startY) / rect.height * Hpx;
          b.w = Math.max(10, Math.min(Wpx - b.x, orig.w + dx));
          b.h = Math.max(10, Math.min(Hpx - b.y, orig.h + dy));
          const boxEl = YK.$('.wm-box[data-box="' + i + '"]');
          if (boxEl) { boxEl.style.width = (b.w / Wpx * 100) + '%'; boxEl.style.height = (b.h / Hpx * 100) + '%'; }
        };
        const onUp = () => {
          window.removeEventListener('mousemove', onMove);
          window.removeEventListener('mouseup', onUp);
          refreshBoxFields(); invalidateResult();
        };
        window.addEventListener('mousemove', onMove);
        window.addEventListener('mouseup', onUp);
      };
    });
  }

  function refreshBoxFields() {
    const b = W.boxes[W.sel]; if (!b) return;
    const map = { wmX: b.x, wmY: b.y, wmW: b.w, wmH: b.h };
    for (const id of Object.keys(map)) { const el = YK.$('#' + id); if (el) el.value = Math.round(map[id]); }
  }

  function modeName(m) { return m === 'mosaic' ? '马赛克' : (m === 'blur' ? '模糊' : '抹除'); }

  function addBox(x, y, w, h) {
    const info = W.info;
    const Wpx = info.displayWidth || info.width, Hpx = info.displayHeight || info.height;
    x = Math.max(0, Math.min(Wpx - 4, Math.round(x)));
    y = Math.max(0, Math.min(Hpx - 4, Math.round(y)));
    w = Math.max(4, Math.min(Wpx - x, Math.round(w)));
    h = Math.max(4, Math.min(Hpx - y, Math.round(h)));
    const b = {
      id: 'b' + (W.seq++), x, y, w, h, t0: 0, t1: 0,
      mode: W.defMode, strength: W.defStrength
    };
    W.boxes.push(b);
    W.sel = W.boxes.length - 1;
    invalidateResult();
    render();
  }

  function renderPanel() {
    const panel = YK.$('#wmPanel');
    if (!panel) return;
    let html = '<div class="card-title">水印区域 <span class="hint">' + W.boxes.length + ' 个</span></div>';
    if (W.boxes.length === 0) {
      html += '<div class="inline-note">还没有区域。在左侧画面中按住拖出覆盖水印的矩形，或切换「点选位置自动贴合」后点一下水印位置。</div>';
      panel.innerHTML = html;
      return;
    }
    html += '<div class="list-scroll">' + W.boxes.map((b, i) =>
      '<div class="list-item' + (i === W.sel ? ' active' : '') + '" data-wsel="' + i + '">' +
      '<span class="li-title">区域 ' + (i + 1) + ' · ' + modeName(b.mode) + ' · ' + b.w + '×' + b.h +
      (b.t0 > 0 || b.t1 > 0 ? (' · ' + (b.t0 || 0).toFixed(1) + 's-' + (b.t1 > 0 ? b.t1.toFixed(1) + 's' : '结束')) : ' · 全程') + '</span>' +
      '<button class="btn tiny" data-wcopy="' + i + '" title="复制该区域">复制</button>' +
      '<button class="btn tiny danger" data-wdel="' + i + '">删</button></div>').join('') + '</div>';

    const b = W.boxes[W.sel];
    if (b) {
      html += '<div class="card soft" style="padding:13px;margin-top:12px"><div class="col">' +
        '<div class="field"><label>处理方式</label><div class="chips">' +
        [['mosaic', '马赛克'], ['blur', '模糊'], ['erase', '智能抹除']].map(([k, n]) =>
          '<button class="chip click' + (b.mode === k ? ' active' : '') + '" data-wmode="' + k + '">' + n + '</button>').join('') +
        '</div></div>' +
        '<div class="field"><label>强度 <b id="wmStrVal">' + b.strength + ' / 10</b></label>' +
        '<input type="range" id="wmStr" min="1" max="10" value="' + b.strength + '" style="accent-color:var(--accent)"></div>' +
        '<div class="field"><label>位置与大小（源画面像素）</label>' +
        '<div class="row" style="gap:6px"><input class="input" id="wmX" type="number" value="' + Math.round(b.x) + '" title="X"><input class="input" id="wmY" type="number" value="' + Math.round(b.y) + '" title="Y"></div>' +
        '<div class="row" style="gap:6px"><input class="input" id="wmW" type="number" value="' + Math.round(b.w) + '" title="宽"><input class="input" id="wmH" type="number" value="' + Math.round(b.h) + '" title="高"></div></div>' +
        '<div class="field"><label>生效时间段（秒，0 表示全程）</label>' +
        '<div class="row" style="gap:6px"><input class="input" id="wmT0" type="number" min="0" step="0.1" value="' + (b.t0 || 0).toFixed(1) + '">' +
        '<input class="input" id="wmT1" type="number" min="0" step="0.1" value="' + (b.t1 || 0).toFixed(1) + '"></div>' +
        '<div class="row" style="gap:6px;margin-top:6px"><button class="btn tiny" id="wmSetT0">当前播放位置设为起点</button>' +
        '<button class="btn tiny" id="wmSetT1">设为终点</button></div>' +
        '<div class="inline-note">若水印全程存在，保持 0 / 0 即可。智能抹除仅支持全程；带时间范围时会自动按模糊处理。</div></div>' +
        '</div></div>';
    }
    panel.innerHTML = html;

    YK.$$('[data-wsel]', panel).forEach((el) => el.onclick = (e) => {
      if (e.target.closest('button')) return;
      if (W.busy) return;
      W.sel = Number(el.getAttribute('data-wsel')); render();
    });
    YK.$$('[data-wcopy]', panel).forEach((el) => el.onclick = (e) => {
      e.stopPropagation();
      if (W.busy) return;
      const i = Number(el.getAttribute('data-wcopy'));
      const src = W.boxes[i]; if (!src) return;
      const Wpx = W.info.displayWidth || W.info.width, Hpx = W.info.displayHeight || W.info.height;
      const nb = Object.assign({}, src, {
        id: 'b' + (W.seq++),
        x: Math.max(0, Math.min(Wpx - src.w, src.x + 20)),
        y: Math.max(0, Math.min(Hpx - src.h, src.y + 20))
      });
      W.boxes.push(nb); W.sel = W.boxes.length - 1;
      invalidateResult(); render();
    });
    YK.$$('[data-wdel]', panel).forEach((el) => el.onclick = (e) => {
      e.stopPropagation();
      if (W.busy) return;
      const i = Number(el.getAttribute('data-wdel'));
      W.boxes.splice(i, 1);
      if (W.sel >= W.boxes.length) W.sel = W.boxes.length - 1;
      invalidateResult(); render();
    });
    if (!b) return;
    YK.$$('[data-wmode]', panel).forEach((el) => el.onclick = () => {
      if (W.busy) return;
      b.mode = el.getAttribute('data-wmode'); W.defMode = b.mode; persistDefaults(); invalidateResult(); render();
    });
    const st = YK.$('#wmStr', panel);
    if (st) st.oninput = () => { b.strength = Number(st.value); W.defStrength = b.strength; const l = YK.$('#wmStrVal'); if (l) l.textContent = b.strength + ' / 10'; persistDefaults(); invalidateResult(); };
    const bindNum = (id, key, min, max) => {
      const el = YK.$('#' + id, panel);
      if (!el) return;
      el.onchange = () => {
        if (W.busy) return;
        const v = Number(el.value) || 0;
        b[key] = Math.max(min, Math.min(max, v));
        invalidateResult(); renderLayer(); renderPanel();
      };
    };
    const Wpx = W.info.displayWidth || W.info.width, Hpx = W.info.displayHeight || W.info.height;
    bindNum('wmX', 'x', 0, Wpx - 4); bindNum('wmY', 'y', 0, Hpx - 4);
    bindNum('wmW', 'w', 4, Wpx); bindNum('wmH', 'h', 4, Hpx);
    bindNum('wmT0', 't0', 0, W.info.duration); bindNum('wmT1', 't1', 0, W.info.duration);
    YK.$('#wmSetT0', panel) && (YK.$('#wmSetT0').onclick = () => { if (W.busy) return; b.t0 = Math.round(W.curTime * 10) / 10; invalidateResult(); render(); });
    YK.$('#wmSetT1', panel) && (YK.$('#wmSetT1').onclick = () => { if (W.busy) return; b.t1 = Math.round(W.curTime * 10) / 10; invalidateResult(); render(); });
  }

  let persistTimer = null;
  function persistDefaults() {
    clearTimeout(persistTimer);
    persistTimer = setTimeout(() => {
      const idx = ['mosaic', 'blur', 'erase'].indexOf(W.defMode) + 1;
      window.api.invoke('settings:set', { wmMode: idx, wmStrength: W.defStrength }).catch(() => {});
    }, 500);
  }

  async function run() {
    if (W.busy || !W.path || W.boxes.length === 0) return;
    const bad = W.boxes.find((b) => Number(b.t1) > 0 && Number(b.t1) <= Number(b.t0) + 0.05);
    if (bad) {
      W.msg = '时间段无效：终点必须大于起点（0 表示全程）'; W.msgType = 'err'; W.result = '';
      YK.toast(W.msg, 'err'); render(); return;
    }
    const v = YK.$('#wmVideo'); if (v) v.pause();
    W.busy = true; W.pct = 0; W.msg = '正在处理…'; W.msgType = ''; W.result = '';
    render();
    const name = window.api.basename(W.path).replace(/\.[^.]+$/, '') + '_去水印';
    const r = await YK.runJob('watermark', {
      input: W.path, name,
      boxes: W.boxes.map((b) => ({ x: b.x, y: b.y, w: b.w, h: b.h, t0: b.t0 || 0, t1: b.t1 || 0, mode: b.mode, strength: b.strength }))
    }, (pct) => {
      W.pct = pct;
      const bar = YK.$('#wmBar'); if (bar) bar.style.width = pct + '%';
    }, (id) => { W.jobId = id; });
    W.busy = false; W.jobId = '';
    if (r.ok) {
      W.pct = 100; W.msg = '处理完成 · ' + r.path; W.msgType = 'ok'; W.result = r.path;
      YK.toast('去水印完成，已保存到输出目录', 'ok');
    } else if (r.cancelled) {
      W.msg = '已取消'; W.msgType = 'err';
    } else {
      W.msg = '处理失败：' + (r.error || '未知错误'); W.msgType = 'err';
    }
    render();
  }

  YK.toolWatermark = {
    render(presetPath) { if (presetPath) loadFile(presetPath); else render(); },
    dispose() { if (W.busy && W.jobId) YK.cancelJob(W.jobId); },
    reset() { resetAll(); }
  };
})();