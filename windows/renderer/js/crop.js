/* 裁剪画幅（对应 Crop.ets：比例预设 / 自由框选 / 导出） */
(function () {
  const YK = window.YK;
  const RATIOS = [
    ['free', '自由'], ['1:1', '1:1 方形'], ['4:3', '4:3'], ['16:9', '16:9 横屏'], ['9:16', '9:16 竖屏'], ['3:4', '3:4'], ['21:9', '21:9 电影']
  ];
  const K = {
    path: '', info: null, ratio: 'free', rect: null, name: '',
    busy: false, jobId: '', pct: 0, msg: '', msgType: '', result: ''
  };

  function resetAll() {
    K.path = ''; K.info = null; K.ratio = 'free'; K.rect = null; K.name = '';
    K.busy = false; K.jobId = ''; K.pct = 0; K.msg = ''; K.msgType = ''; K.result = '';
  }
  function srcW() { return (K.info && (K.info.displayWidth || K.info.width)) || 1; }
  function srcH() { return (K.info && (K.info.displayHeight || K.info.height)) || 1; }
  function ratioValue() {
    if (K.ratio === 'free') return 0;
    const p = K.ratio.split(':').map(Number);
    return p[0] / p[1];
  }
  function centeredRect(ratio) {
    const W = srcW(), H = srcH();
    if (!ratio) return { x: 0, y: 0, w: W, h: H };
    let w = W, h = W / ratio;
    if (h > H) { h = H; w = H * ratio; }
    return { x: (W - w) / 2, y: (H - h) / 2, w, h };
  }

  async function loadFile(filePath) {
    if (K.busy && K.jobId) YK.cancelJob(K.jobId);
    resetAll();
    if (!filePath) { render(); return; }
    let info;
    try { info = await window.api.invoke('media:probe', filePath); } catch (e) { info = { ok: false, error: e.message }; }
    if (!info || !info.ok) { YK.toast('无法读取该视频', 'err'); render(); return; }
    K.path = filePath; K.info = info;
    K.rect = { x: 0, y: 0, w: info.displayWidth || info.width, h: info.displayHeight || info.height };
    K.name = window.api.basename(filePath).replace(/\.[^.]+$/, '') + '_裁剪';
    render();
  }

  function render() {
    const root = YK.$('#pageRoot');
    if (!K.path) {
      root.innerHTML = '<div class="tool-page-head"><button class="btn small ghost" id="toolBack">' + YK.icons.back + ' 返回工具</button>' +
        '<div><div class="page-title" style="font-size:21px">裁剪画幅</div>' +
        '<div class="page-desc">自由框选或按比例裁剪画面，去除黑边、适配短视频平台</div></div></div>' +
        '<div class="card"><div class="empty"><div class="empty-icon">✂️</div>选择一个视频开始裁剪' +
        '<div style="margin-top:14px"><button class="btn primary" id="crPick">选择视频</button></div></div></div>';
      YK.$('#toolBack').onclick = () => YK.closeTool();
      YK.$('#crPick').onclick = async () => {
        const files = await window.api.invoke('dialog:pick', { kind: 'video', title: '选择视频' });
        if (files && files.length) loadFile(files[0]);
      };
      return;
    }
    root.innerHTML = '<div class="tool-page-head"><button class="btn small ghost" id="toolBack">' + YK.icons.back + ' 返回工具</button>' +
      '<div class="grow"><div class="page-title" style="font-size:21px">裁剪画幅</div>' +
      '<div class="page-desc mono" style="overflow:hidden;text-overflow:ellipsis;white-space:nowrap">' + YK.esc(K.path) + '</div></div>' +
      '<button class="btn small" id="crChange">更换视频</button></div>' +
      '<div class="tool-layout wide-right"><div class="col">' +
      '<div class="card" style="padding:12px"><div class="player-box"><div class="stage-inner" id="crStage" style="max-width:100%">' +
      '<video id="crVideo" src="' + YK.esc(YK.fileUrl(K.path)) + '" controls preload="auto" style="width:auto;max-width:100%;max-height:420px;display:block"></video>' +
      '<div id="crLayer" style="position:absolute;inset:0;pointer-events:none"></div></div></div>' +
      '<div class="row wrap" style="margin-top:10px;gap:8px">' +
      '<span class="badge neutral">源片 ' + srcW() + '×' + srcH() + '</span>' +
      '<span class="badge neutral">输出 ' + Math.round(K.rect.w) + '×' + Math.round(K.rect.h) + '</span>' +
      '<span class="muted small">拖动框内移动 · 拖四角缩放' + (K.ratio !== 'free' ? '（已锁定比例 ' + K.ratio + '）' : '') + '</span></div></div>' +
      '</div>' +
      '<div class="card"><div class="card-title">裁剪设置</div>' +
      '<div class="field"><label>画幅比例</label><div class="chips">' +
      RATIOS.map(([k, n]) => '<button class="chip click' + (K.ratio === k ? ' active' : '') + '" data-crratio="' + k + '">' + n + '</button>').join('') +
      '</div></div>' +
      '<div class="field" style="margin-top:12px"><label>精确位置与大小（源像素）</label>' +
      '<div class="row" style="gap:6px"><input class="input" id="crX" type="number" value="' + Math.round(K.rect.x) + '"><input class="input" id="crY" type="number" value="' + Math.round(K.rect.y) + '"></div>' +
      '<div class="row" style="gap:6px;margin-top:6px"><input class="input" id="crW" type="number" value="' + Math.round(K.rect.w) + '"><input class="input" id="crH" type="number" value="' + Math.round(K.rect.h) + '"></div>' +
      '<div class="row" style="gap:6px;margin-top:6px"><button class="btn tiny ghost" id="crCenter">居中</button>' +
      '<button class="btn tiny ghost" id="crFull">恢复全画面</button></div></div>' +
      '<div class="field" style="margin-top:12px"><label>输出文件名</label><input class="input" id="crName" value="' + YK.esc(K.name) + '"></div>' +
      '<button class="btn primary" id="crRun" style="margin-top:12px" ' + (K.busy ? 'disabled' : '') + '>' + (K.busy ? '导出中…' : '导出裁剪视频') + '</button>' +
      (K.busy || K.msg ? '<div class="progress-panel"><div class="row between"><span class="small sub">' + (K.busy ? '正在处理…' : '处理结果') + '</span>' +
        (K.busy ? '<button class="btn tiny danger" id="crCancel">取消</button>' : '') + '</div>' +
        '<div class="progress-bar"><i id="crBar" style="width:' + K.pct + '%"></i></div>' +
        '<div class="result-msg ' + (K.msgType || '') + '">' + YK.esc(K.msg) + '</div>' +
        (K.result && !K.busy ? '<div class="row wrap" style="margin-top:10px"><button class="btn small primary" id="crSaveRes">保存到…</button>' +
          '<button class="btn small" id="crOpenFolder">打开文件夹</button><button class="btn small" id="crPlayRes">播放成片</button></div>' : '') +
        '</div>' : '') +
      '</div></div></div>';
    bind();
    renderBox();
  }

  function renderBox() {
    const layer = YK.$('#crLayer');
    if (!layer || !K.rect) return;
    const W = srcW(), H = srcH(), r = K.rect;
    layer.innerHTML = '<div class="crop-box" id="crBox" style="left:' + (r.x / W * 100) + '%;top:' + (r.y / H * 100) + '%;width:' + (r.w / W * 100) + '%;height:' + (r.h / H * 100) + '%">' +
      '<div class="ch tl" data-ch="tl"></div><div class="ch tr" data-ch="tr"></div><div class="ch bl" data-ch="bl"></div><div class="ch br" data-ch="br"></div></div>';
    const box = YK.$('#crBox');
    box.style.pointerEvents = 'auto';
    box.onmousedown = (ev) => {
      ev.preventDefault();
      if (ev.target.classList.contains('ch')) return;
      const rect = YK.$('#crStage').getBoundingClientRect();
      const sx = ev.clientX, sy = ev.clientY;
      const orig = { x: r.x, y: r.y };
      const onMove = (me) => {
        const dx = (me.clientX - sx) / rect.width * W;
        const dy = (me.clientY - sy) / rect.height * H;
        r.x = Math.max(0, Math.min(W - r.w, orig.x + dx));
        r.y = Math.max(0, Math.min(H - r.h, orig.y + dy));
        updateBoxDom(); updateFields();
      };
      const onUp = () => { window.removeEventListener('mousemove', onMove); window.removeEventListener('mouseup', onUp); updateSummary(); };
      window.addEventListener('mousemove', onMove); window.addEventListener('mouseup', onUp);
    };
    YK.$$('.ch', box).forEach((h) => {
      h.onmousedown = (ev) => {
        ev.preventDefault(); ev.stopPropagation();
        const corner = h.getAttribute('data-ch');
        const rect = YK.$('#crStage').getBoundingClientRect();
        const sx = ev.clientX, sy = ev.clientY;
        const orig = { x: r.x, y: r.y, w: r.w, h: r.h };
        const ratio = ratioValue();
        const onMove = (me) => {
          const dx = (me.clientX - sx) / rect.width * W;
          const dy = (me.clientY - sy) / rect.height * H;
          let nx = orig.x, ny = orig.y, nw = orig.w, nh = orig.h;
          if (corner === 'br') { nw = orig.w + dx; nh = orig.h + dy; }
          else if (corner === 'bl') { nw = orig.w - dx; nh = orig.h + dy; nx = orig.x + dx; }
          else if (corner === 'tr') { nw = orig.w + dx; nh = orig.h - dy; ny = orig.y + dy; }
          else if (corner === 'tl') { nw = orig.w - dx; nh = orig.h - dy; nx = orig.x + dx; ny = orig.y + dy; }
          nw = Math.max(16, Math.min(W, nw));
          if (ratio) nh = nw / ratio;
          else nh = Math.max(16, nh);
          // 边界约束
          if (nx < 0) { nx = 0; nw = orig.x + orig.w; if (ratio) nh = nw / ratio; }
          if (ny < 0) { ny = 0; nh = orig.y + orig.h; if (ratio) nw = nh * ratio; }
          if (nx + nw > W) { nw = W - nx; if (ratio) nh = nw / ratio; }
          if (ny + nh > H) { nh = H - ny; if (ratio) nw = nh * ratio; }
          if (nw < 8 || nh < 8) return;
          r.x = nx; r.y = ny; r.w = nw; r.h = nh;
          updateBoxDom(); updateFields();
        };
        const onUp = () => { window.removeEventListener('mousemove', onMove); window.removeEventListener('mouseup', onUp); updateSummary(); };
        window.addEventListener('mousemove', onMove); window.addEventListener('mouseup', onUp);
      };
    });
  }
  function updateBoxDom() {
    const box = YK.$('#crBox'); if (!box || !K.rect) return;
    const W = srcW(), H = srcH(), r = K.rect;
    box.style.left = (r.x / W * 100) + '%'; box.style.top = (r.y / H * 100) + '%';
    box.style.width = (r.w / W * 100) + '%'; box.style.height = (r.h / H * 100) + '%';
  }
  function updateFields() {
    const map = { crX: K.rect.x, crY: K.rect.y, crW: K.rect.w, crH: K.rect.h };
    for (const id of Object.keys(map)) { const el = YK.$('#' + id); if (el) el.value = Math.round(map[id]); }
  }
  function updateSummary() {
    const badges = YK.$$('.badge.neutral');
    for (const b of badges) {
      if (b.textContent.indexOf('输出 ') === 0) b.textContent = '输出 ' + Math.round(K.rect.w) + '×' + Math.round(K.rect.h);
    }
  }

  function bind() {
    YK.$('#toolBack').onclick = () => { if (K.busy) YK.cancelJob(K.jobId); YK.closeTool(); };
    YK.$('#crChange').onclick = async () => {
      if (K.busy) { YK.toast('请等待导出完成或取消', 'err'); return; }
      const files = await window.api.invoke('dialog:pick', { kind: 'video', title: '选择视频' });
      if (files && files.length) loadFile(files[0]);
    };
    YK.$$('[data-crratio]').forEach((el) => el.onclick = () => {
      K.ratio = el.getAttribute('data-crratio');
      K.rect = centeredRect(ratioValue());
      render();
    });
    const bindNum = (id, key, min, max) => {
      const el = YK.$('#' + id); if (!el) return;
      el.onchange = () => {
        const W = srcW(), H = srcH(), r = K.rect;
        let v = Number(el.value) || 0;
        if (key === 'w') {
          v = Math.max(16, Math.min(W, v));
          r.w = v;
          if (ratioValue()) r.h = Math.min(H, r.w / ratioValue());
          if (r.x + r.w > W) r.x = Math.max(0, W - r.w);
        } else if (key === 'h') {
          v = Math.max(16, Math.min(H, v));
          r.h = v;
          if (ratioValue()) r.w = Math.min(W, r.h * ratioValue());
          if (r.y + r.h > H) r.y = Math.max(0, H - r.h);
        } else if (key === 'x') {
          r.x = Math.max(0, Math.min(W - r.w, v));
        } else if (key === 'y') {
          r.y = Math.max(0, Math.min(H - r.h, v));
        }
        renderBox(); updateFields(); updateSummary();
      };
    };
    bindNum('crX', 'x'); bindNum('crY', 'y'); bindNum('crW', 'w'); bindNum('crH', 'h');
    YK.$('#crCenter').onclick = () => {
      K.rect.x = (srcW() - K.rect.w) / 2; K.rect.y = (srcH() - K.rect.h) / 2;
      renderBox(); updateFields();
    };
    YK.$('#crFull').onclick = () => { K.ratio = 'free'; K.rect = { x: 0, y: 0, w: srcW(), h: srcH() }; render(); };
    const nm = YK.$('#crName'); if (nm) nm.oninput = () => { K.name = nm.value; };
    YK.$('#crRun').onclick = run;
    YK.$('#crCancel') && (YK.$('#crCancel').onclick = () => { if (K.jobId) YK.cancelJob(K.jobId); });
    YK.$('#crSaveRes') && (YK.$('#crSaveRes').onclick = async () => {
      const r = await YK.saveFile(K.result, window.api.basename(K.result), false);
      if (r.ok) YK.toast('已保存到 ' + r.path, 'ok'); else if (!r.canceled) YK.toast(r.error || '保存失败', 'err');
    });
    YK.$('#crOpenFolder') && (YK.$('#crOpenFolder').onclick = () => window.api.invoke('shell:showItem', K.result));
    YK.$('#crPlayRes') && (YK.$('#crPlayRes').onclick = () => YK.playVideo(K.result, '裁剪成片'));
  }

  async function run() {
    if (K.busy || !K.path || !K.rect) return;
    if (K.rect.w < 16 || K.rect.h < 16) { YK.toast('裁剪区域太小', 'err'); return; }
    K.busy = true; K.pct = 0; K.msg = '正在裁剪…'; K.msgType = ''; K.result = '';
    render();
    const r = await YK.runJob('crop', {
      input: K.path, name: K.name || '裁剪视频',
      x: Math.round(K.rect.x), y: Math.round(K.rect.y), w: Math.round(K.rect.w), h: Math.round(K.rect.h)
    }, (pct) => {
      K.pct = pct;
      const bar = YK.$('#crBar'); if (bar) bar.style.width = pct + '%';
    }, (id) => { K.jobId = id; });
    K.busy = false; K.jobId = '';
    if (r.ok) { K.pct = 100; K.msg = '裁剪完成 · ' + r.path; K.msgType = 'ok'; K.result = r.path; YK.toast('裁剪完成', 'ok'); }
    else if (r.cancelled) { K.msg = '已取消'; K.msgType = 'err'; }
    else { K.msg = '裁剪失败：' + (r.error || '未知错误'); K.msgType = 'err'; }
    render();
  }

  YK.toolCrop = {
    render(presetPath) { if (presetPath) loadFile(presetPath); else render(); },
    dispose() { if (K.busy && K.jobId) YK.cancelJob(K.jobId); },
    reset() { resetAll(); }
  };
})();