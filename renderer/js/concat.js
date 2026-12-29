/* 拼接合并（对应 Concat.ets：多片段排序 / 裁剪 / 静音 / 导出） */
(function () {
  const YK = window.YK;
  const L = {
    clips: [], sel: -1, name: '', spec: 'source',
    busy: false, jobId: '', pct: 0, msg: '', msgType: '', result: '',
    curTime: 0, seq: 1, presetSeq: 0
  };

  function resetAll() {
    L.clips = []; L.sel = -1; L.name = ''; L.spec = 'source'; L.busy = false; L.jobId = ''; L.pct = 0; L.msg = ''; L.msgType = ''; L.result = ''; L.curTime = 0; L.seq = 1;
    L.presetSeq++;
  }
  function specLabel() {
    if (L.spec === '1080') return '1080P（横屏 1920×1080 / 竖屏 1080×1920）';
    if (L.spec === '720') return '720P（横屏 1280×720 / 竖屏 720×1280）';
    return '跟随首段规格（无损优先）';
  }
  function clipDur(c) {
    const s = Number(c.start) || 0;
    const e = c.end > 0 ? Math.min(c.end, c.duration) : c.duration;
    return Math.max(0, e - s);
  }
  function fmtClipDur(sec) {
    const d = Math.max(0, Number(sec) || 0);
    if (d < 60) return (Math.round(d * 10) / 10).toFixed(1) + 's';
    return YK.fmtDur(d);
  }
  function totalDur() { return L.clips.reduce((a, c) => a + clipDur(c), 0); }
  function cur() { return L.sel >= 0 ? L.clips[L.sel] : null; }

  async function addClips() {
    if (L.busy) return;
    const files = await window.api.invoke('dialog:pick', { kind: 'video', multi: true, title: '选择要拼接的视频（可多选）' });
    if (!files || !files.length) return;
    invalidateResult();
    for (const f of files) {
      let info;
      try { info = await window.api.invoke('media:probe', f); } catch (e) { info = { ok: false }; }
      if (!info || !info.ok) { YK.toast('无法读取：' + window.api.basename(f), 'err'); continue; }
      L.clips.push({
        id: 'c' + (L.seq++), path: f, name: window.api.basename(f),
        info, duration: info.duration || 0, start: 0, end: info.duration || 0, mute: false
      });
    }
    if (L.sel < 0 && L.clips.length) L.sel = 0;
    if (!L.name && L.clips.length) L.name = L.clips[0].name.replace(/\.[^.]+$/, '') + '_拼接';
    render();
  }

  function render() {
    const root = YK.$('#pageRoot');
    let html = YK.toolHead({ group: '创作编辑', icon: 'concat', badge: L.clips.length ? (L.clips.length + ' 段 · 可排序') : '多段首尾相接',
      title: '拼接合并', sub: '添加多个视频，可逐段裁剪、静音、排序后合并为一个视频',
      actions: L.clips.length ? '<button class="btn small primary" id="ccAdd"' + (L.busy ? ' disabled' : '') + '>' + YK.icons.plus + ' 添加视频</button>' : '' });

    if (L.clips.length === 0) {
      html += YK.toolEmpty({
        icon: 'concat', title: '还没有片段',
        desc: '添加多个视频，可逐段裁剪、静音、排序后合并为一个视频。',
        feats: ['一次添加多个', '自由排序', '逐段裁剪', '统一输出规格'],
        btnId: 'ccAdd2', btnText: '添加视频'
      });
      root.innerHTML = html;
      YK.$('#toolBack').onclick = () => YK.closeTool();
      const topAdd = YK.$('#ccAdd'); if (topAdd) topAdd.onclick = addClips;
      YK.$('#ccAdd2').onclick = addClips;
      return;
    }

    const resHtml = (!L.busy && L.result) ? YK.toolResult({
      path: L.result, kind: 'video', title: '拼接成片',
      actions: ['save', 'reveal', 'play', 'edit']
    }) : '';
    html += '<div id="ccResSlot">' + resHtml + '</div>';
    const c = cur();
    html += '<div class="tool-layout wide-right"><div class="col">';
    html += '<div class="card" style="padding:12px"><div class="player-box">' +
      (c ? '<video id="ccVideo" src="' + YK.esc(YK.fileUrl(c.path)) + '" controls preload="metadata"></video>' :
        '<div class="player-placeholder">点击右侧片段进行预览</div>') + '</div>';
    if (c) {
      html += '<div class="row wrap" style="margin-top:10px;gap:8px">' +
        '<span class="badge neutral">' + (c.info.displayWidth || '') + '×' + (c.info.displayHeight || '') + '</span>' +
        '<span class="badge neutral">' + YK.fmtDur(c.duration) + '</span>' +
        '<span class="muted small">当前片段：' + YK.esc(c.name) + '</span></div>';
    }
    html += '</div>';

    if (c) {
      const s = Number(c.start) || 0;
      const e = c.end > 0 ? c.end : c.duration;
      html += '<div class="card"><div class="card-title">裁剪当前片段 <span class="hint">' + YK.esc(c.name) + '</span></div>' +
        '<div class="field-row"><label>起点 <span id="ccStartVal">' + s.toFixed(1) + 's</span></label>' +
        '<input type="range" id="ccStart" min="0" max="' + Math.max(0.1, (c.duration - 0.1).toFixed(1)) + '" step="0.1" value="' + s.toFixed(1) + '" style="flex:1;accent-color:var(--accent)"></div>' +
        '<div class="field-row" style="margin-top:8px"><label>终点 <span id="ccEndVal">' + e.toFixed(1) + 's</span></label>' +
        '<input type="range" id="ccEnd" min="0.1" max="' + c.duration.toFixed(1) + '" step="0.1" value="' + e.toFixed(1) + '" style="flex:1;accent-color:var(--accent)"></div>' +
        '<div class="row wrap" style="margin-top:10px;gap:8px">' +
        '<button class="btn tiny" id="ccSetStart">把当前播放位置设为起点</button>' +
        '<button class="btn tiny" id="ccSetEnd">设为终点</button>' +
        '<button class="btn tiny ghost" id="ccResetTrim">恢复整段</button>' +
        '<label class="row small sub" style="gap:6px"><input type="checkbox" id="ccMute"' + (c.mute ? ' checked' : '') + '> 该片段静音</label>' +
        '</div><div class="inline-note" style="margin-top:8px">片段裁剪后有效时长：' + fmtClipDur(clipDur(c)) + '。当前输出规格：' + specLabel() + '；规格不一致时会自动重编码，混比例按黑边补齐。</div>' +
        '</div>';
    }
    html += '</div>';

    // 右侧列表
    html += '<div class="card"><div class="card-title">片段列表 <span class="hint">共 ' + L.clips.length + ' 段 · 合计 ' + YK.fmtDur(totalDur()) + '</span></div>';
    html += '<div class="list-scroll" style="max-height:320px">' + L.clips.map((cl, i) =>
      '<div class="list-item' + (i === L.sel ? ' active' : '') + '" data-csel="' + i + '">' +
      '<span class="badge neutral">' + (i + 1) + '</span>' +
      '<span class="li-title" title="' + YK.esc(cl.name) + '">' + YK.esc(cl.name) + '<span class="muted"> · ' + fmtClipDur(clipDur(cl)) + (cl.mute ? ' · 静音' : '') + '</span></span>' +
      '<button class="btn tiny ghost" data-cup="' + i + '" title="上移"' + (i === 0 ? ' disabled' : '') + '>↑</button>' +
      '<button class="btn tiny ghost" data-cdown="' + i + '" title="下移"' + (i === L.clips.length - 1 ? ' disabled' : '') + '>↓</button>' +
      '<button class="btn tiny danger" data-cdel="' + i + '">删</button></div>').join('') + '</div>';

    html += '<div class="col" style="margin-top:14px">' +
      '<div class="field"><label>输出规格</label><div class="chips">' +
      [['source', '跟随首段'], ['1080', '1080P'], ['720', '720P']].map(([k, n]) =>
        '<button class="chip click' + (L.spec === k ? ' active' : '') + '" data-ccspec="' + k + '">' + n + '</button>').join('') +
      '</div><div class="inline-note" style="margin-top:6px">' + specLabel() + '；1080P / 720P 会按首段方向自动横竖屏。</div></div>' +
      '<div class="field"><label>输出文件名</label><input class="input" id="ccName" value="' + YK.esc(L.name) + '"></div>' +
      '<button class="btn primary" id="ccRun" ' + (L.busy ? 'disabled' : '') + '>' + (L.busy ? '合并中…' : '开始拼接导出') + '</button>' +
      '</div>';

    if (L.busy || (L.msg && !L.result)) {
      html += '<div class="progress-panel"><div class="row between"><span class="small sub">' + (L.busy ? '正在拼接…' : '处理结果') + '</span>' +
        (L.busy ? '<button class="btn tiny danger" id="ccCancel">取消</button>' : '') + '</div>' +
        '<div class="progress-bar"><i id="ccBar" style="width:' + L.pct + '%"></i></div>' +
        '<div class="result-msg ' + (L.msgType || '') + '">' + YK.esc(L.msg) + '</div>' +
        '</div>';
    }
    html += '</div></div>';
    root.innerHTML = html;
    bind();
    if (resHtml) YK.bindToolResult(YK.$('#ccResSlot'), { path: L.result, title: '拼接成片', kind: 'video' });
  }
  function invalidateResult() {
    if (!L.result && !L.msg) return;
    L.result = ''; L.msg = ''; L.msgType = '';
    const slot = YK.$('#ccResSlot'); if (slot) slot.innerHTML = '';
  }

  function bind() {
    YK.$('#toolBack').onclick = () => { if (L.busy) YK.cancelJob(L.jobId); YK.closeTool(); };
    YK.$('#ccAdd').onclick = addClips;
    const c = cur();
    const v = YK.$('#ccVideo');
    if (v) {
      v.ontimeupdate = () => { L.curTime = v.currentTime || 0; };
      v.onseeked = () => { L.curTime = v.currentTime || 0; };
      if (L.curTime > 0.01 && c) {
        v.onloadedmetadata = () => {
          try { v.currentTime = Math.min(L.curTime, Math.max(0, c.duration || 0)); } catch (e) { /* ignore */ }
        };
      }
    }

    YK.$$('[data-csel]').forEach((el) => el.onclick = (ev) => {
      if (ev.target.closest('button')) return;
      if (L.busy) return;
      L.sel = Number(el.getAttribute('data-csel')); L.curTime = 0; render();
    });
    YK.$$('[data-cup]').forEach((el) => el.onclick = (ev) => {
      ev.stopPropagation();
      if (L.busy) return;
      const i = Number(el.getAttribute('data-cup'));
      if (i <= 0) return;
      const t = L.clips[i - 1]; L.clips[i - 1] = L.clips[i]; L.clips[i] = t;
      if (L.sel === i) L.sel = i - 1; else if (L.sel === i - 1) L.sel = i;
      invalidateResult();
      render();
    });
    YK.$$('[data-cdown]').forEach((el) => el.onclick = (ev) => {
      ev.stopPropagation();
      if (L.busy) return;
      const i = Number(el.getAttribute('data-cdown'));
      if (i >= L.clips.length - 1) return;
      const t = L.clips[i + 1]; L.clips[i + 1] = L.clips[i]; L.clips[i] = t;
      if (L.sel === i) L.sel = i + 1; else if (L.sel === i + 1) L.sel = i;
      invalidateResult();
      render();
    });
    YK.$$('[data-cdel]').forEach((el) => el.onclick = (ev) => {
      ev.stopPropagation();
      if (L.busy) return;
      const i = Number(el.getAttribute('data-cdel'));
      L.clips.splice(i, 1);
      if (L.sel >= L.clips.length) L.sel = L.clips.length - 1;
      invalidateResult();
      render();
    });

    if (c) {
      const st = YK.$('#ccStart'), en = YK.$('#ccEnd');
      const sv = YK.$('#ccStartVal'), ev2 = YK.$('#ccEndVal');
      if (st) st.oninput = () => { if (sv) sv.textContent = (Number(st.value) || 0).toFixed(1) + 's'; };
      if (en) en.oninput = () => { if (ev2) ev2.textContent = (Number(en.value) || 0).toFixed(1) + 's'; };
      const apply = () => {
        if (L.busy) return;
        let s = Number(st.value) || 0;
        let e = Number(en.value) || c.duration;
        if (e <= s + 0.1) {
          if (document.activeElement === en) { e = Math.min(c.duration, s + 0.1); en.value = e.toFixed(1); }
          else { s = Math.max(0, e - 0.1); st.value = s.toFixed(1); }
        }
        c.start = s; c.end = e;
        invalidateResult();
        render();
      };
      st.onchange = apply; en.onchange = apply;
      YK.$('#ccSetStart').onclick = () => {
        if (L.busy) return;
        c.start = Math.max(0, Math.min(c.duration - 0.1, Math.round(L.curTime * 10) / 10));
        if (c.end <= c.start + 0.1) c.end = c.duration;
        invalidateResult();
        render();
      };
      YK.$('#ccSetEnd').onclick = () => {
        if (L.busy) return;
        c.end = Math.max(c.start + 0.1, Math.min(c.duration, Math.round(L.curTime * 10) / 10));
        invalidateResult();
        render();
      };
      YK.$('#ccResetTrim').onclick = () => { if (L.busy) return; c.start = 0; c.end = c.duration; invalidateResult(); render(); };
      YK.$('#ccMute').onchange = (ev) => { if (L.busy) return; c.mute = ev.target.checked; invalidateResult(); render(); };
    }
    YK.$$('[data-ccspec]').forEach((el) => el.onclick = () => {
      if (L.busy) return;
      L.spec = el.getAttribute('data-ccspec') || 'source';
      invalidateResult();
      render();
    });
    const nm = YK.$('#ccName');
    if (nm) nm.oninput = () => { L.name = nm.value; invalidateResult(); };
    YK.$('#ccRun').onclick = run;
    YK.$('#ccCancel') && (YK.$('#ccCancel').onclick = () => { if (L.jobId) YK.cancelJob(L.jobId); });
  }

  async function run() {
    if (L.busy || L.clips.length === 0) return;
    L.busy = true; L.pct = 0; L.msg = '正在拼接…'; L.msgType = ''; L.result = '';
    render();
    const r = await YK.runJob('concat', {
      name: L.name || '拼接视频',
      spec: L.spec || 'source',
      clips: L.clips.map((c) => ({ path: c.path, start: Number(c.start) || 0, end: Number(c.end) || 0, mute: !!c.mute }))
    }, (pct) => {
      L.pct = pct;
      const bar = YK.$('#ccBar'); if (bar) bar.style.width = pct + '%';
    }, (id) => { L.jobId = id; });
    L.busy = false; L.jobId = '';
    if (r.ok) { L.pct = 100; L.msg = '拼接完成 · ' + r.path; L.msgType = 'ok'; L.result = r.path; YK.toast('拼接完成', 'ok'); }
    else if (r.cancelled) { L.msg = '已取消'; L.msgType = 'err'; }
    else { L.msg = '拼接失败：' + (r.error || '未知错误'); L.msgType = 'err'; }
    render();
  }

  YK.toolConcat = {
    render(presetPaths) {
      if (Array.isArray(presetPaths) && presetPaths.length) {
        if (L.busy && L.jobId) YK.cancelJob(L.jobId);
        resetAll();
        const token = L.presetSeq;
        (async () => {
          for (const f of presetPaths) {
            let info; try { info = await window.api.invoke('media:probe', f); } catch (e) { info = null; }
            if (token !== L.presetSeq || YK.state.tool !== 'concat') return;
            if (info && info.ok) L.clips.push({ id: 'c' + (L.seq++), path: f, name: window.api.basename(f), info, duration: info.duration || 0, start: 0, end: info.duration || 0, mute: false });
          }
          if (token !== L.presetSeq || YK.state.tool !== 'concat') return;
          if (L.sel < 0 && L.clips.length) L.sel = 0;
          if (!L.name && L.clips.length) L.name = L.clips[0].name.replace(/\.[^.]+$/, '') + '_拼接';
          render();
        })();
      }
      render();
    },
    dispose() { L.presetSeq++; if (L.busy && L.jobId) YK.cancelJob(L.jobId); },
    reset() { resetAll(); }
  };
})();