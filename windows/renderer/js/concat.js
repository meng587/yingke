/* 拼接合并（对应 Concat.ets：多片段排序 / 裁剪 / 静音 / 导出） */
(function () {
  const YK = window.YK;
  const L = {
    clips: [], sel: -1, name: '',
    busy: false, jobId: '', pct: 0, msg: '', msgType: '', result: '',
    curTime: 0, seq: 1
  };

  function resetAll() {
    L.clips = []; L.sel = -1; L.name = ''; L.busy = false; L.jobId = ''; L.pct = 0; L.msg = ''; L.msgType = ''; L.result = ''; L.curTime = 0; L.seq = 1;
  }
  function clipDur(c) {
    const s = Number(c.start) || 0;
    const e = c.end > 0 ? Math.min(c.end, c.duration) : c.duration;
    return Math.max(0, e - s);
  }
  function totalDur() { return L.clips.reduce((a, c) => a + clipDur(c), 0); }
  function cur() { return L.sel >= 0 ? L.clips[L.sel] : null; }

  async function addClips() {
    const files = await window.api.invoke('dialog:pick', { kind: 'video', multi: true, title: '选择要拼接的视频（可多选）' });
    if (!files || !files.length) return;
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
    let html = '<div class="tool-page-head"><button class="btn small ghost" id="toolBack">' + YK.icons.back + ' 返回工具</button>' +
      '<div class="grow"><div class="page-title" style="font-size:21px">拼接合并</div>' +
      '<div class="page-desc">添加多个视频，可逐段裁剪、静音、排序后合并为一个视频</div></div>' +
      '<button class="btn small primary" id="ccAdd">' + YK.icons.plus + ' 添加视频</button></div>';

    if (L.clips.length === 0) {
      html += '<div class="card"><div class="empty"><div class="empty-icon">🎞</div>还没有片段，点击「添加视频」可一次选择多个文件' +
        '<div style="margin-top:14px"><button class="btn primary" id="ccAdd2">添加视频</button></div></div></div>';
      root.innerHTML = html;
      YK.$('#toolBack').onclick = () => YK.closeTool();
      YK.$('#ccAdd').onclick = addClips;
      YK.$('#ccAdd2').onclick = addClips;
      return;
    }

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
        '<div class="field-row"><label>起点 ' + s.toFixed(1) + 's</label>' +
        '<input type="range" id="ccStart" min="0" max="' + Math.max(0.1, (c.duration - 0.1).toFixed(1)) + '" step="0.1" value="' + s.toFixed(1) + '" style="flex:1;accent-color:var(--accent)"></div>' +
        '<div class="field-row" style="margin-top:8px"><label>终点 ' + e.toFixed(1) + 's</label>' +
        '<input type="range" id="ccEnd" min="0.1" max="' + c.duration.toFixed(1) + '" step="0.1" value="' + e.toFixed(1) + '" style="flex:1;accent-color:var(--accent)"></div>' +
        '<div class="row wrap" style="margin-top:10px;gap:8px">' +
        '<button class="btn tiny" id="ccSetStart">把当前播放位置设为起点</button>' +
        '<button class="btn tiny" id="ccSetEnd">设为终点</button>' +
        '<button class="btn tiny ghost" id="ccResetTrim">恢复整段</button>' +
        '<label class="row small sub" style="gap:6px"><input type="checkbox" id="ccMute"' + (c.mute ? ' checked' : '') + '> 该片段静音</label>' +
        '</div><div class="inline-note" style="margin-top:8px">片段裁剪后有效时长：' + YK.fmtDur(clipDur(c)) + '。各片段分辨率/编码不一致时会自动统一到首片段规格并重新编码。</div>' +
        '</div>';
    }
    html += '</div>';

    // 右侧列表
    html += '<div class="card"><div class="card-title">片段列表 <span class="hint">共 ' + L.clips.length + ' 段 · 合计 ' + YK.fmtDur(totalDur()) + '</span></div>';
    html += '<div class="list-scroll" style="max-height:320px">' + L.clips.map((cl, i) =>
      '<div class="list-item' + (i === L.sel ? ' active' : '') + '" data-csel="' + i + '">' +
      '<span class="badge neutral">' + (i + 1) + '</span>' +
      '<span class="li-title" title="' + YK.esc(cl.name) + '">' + YK.esc(cl.name) + '<span class="muted"> · ' + YK.fmtDur(clipDur(cl)) + (cl.mute ? ' · 静音' : '') + '</span></span>' +
      '<button class="btn tiny ghost" data-cup="' + i + '" title="上移"' + (i === 0 ? ' disabled' : '') + '>↑</button>' +
      '<button class="btn tiny ghost" data-cdown="' + i + '" title="下移"' + (i === L.clips.length - 1 ? ' disabled' : '') + '>↓</button>' +
      '<button class="btn tiny danger" data-cdel="' + i + '">删</button></div>').join('') + '</div>';

    html += '<div class="col" style="margin-top:14px">' +
      '<div class="field"><label>输出文件名</label><input class="input" id="ccName" value="' + YK.esc(L.name) + '"></div>' +
      '<button class="btn primary" id="ccRun" ' + (L.busy ? 'disabled' : '') + '>' + (L.busy ? '合并中…' : '开始拼接导出') + '</button>' +
      '</div>';

    if (L.busy || L.msg) {
      html += '<div class="progress-panel"><div class="row between"><span class="small sub">' + (L.busy ? '正在拼接…' : '处理结果') + '</span>' +
        (L.busy ? '<button class="btn tiny danger" id="ccCancel">取消</button>' : '') + '</div>' +
        '<div class="progress-bar"><i id="ccBar" style="width:' + L.pct + '%"></i></div>' +
        '<div class="result-msg ' + (L.msgType || '') + '">' + YK.esc(L.msg) + '</div>' +
        (L.result && !L.busy ? '<div class="row wrap" style="margin-top:10px"><button class="btn small primary" id="ccSaveRes">保存到…</button>' +
          '<button class="btn small" id="ccOpenFolder">打开文件夹</button><button class="btn small" id="ccPlayRes">播放成片</button></div>' : '') +
        '</div>';
    }
    html += '</div></div>';
    root.innerHTML = html;
    bind();
  }

  function bind() {
    YK.$('#toolBack').onclick = () => { if (L.busy) YK.cancelJob(L.jobId); YK.closeTool(); };
    YK.$('#ccAdd').onclick = addClips;
    const v = YK.$('#ccVideo');
    if (v) v.ontimeupdate = () => { L.curTime = v.currentTime; };

    YK.$$('[data-csel]').forEach((el) => el.onclick = (ev) => {
      if (ev.target.closest('button')) return;
      L.sel = Number(el.getAttribute('data-csel')); L.curTime = 0; render();
    });
    YK.$$('[data-cup]').forEach((el) => el.onclick = (ev) => {
      ev.stopPropagation();
      const i = Number(el.getAttribute('data-cup'));
      if (i <= 0) return;
      const t = L.clips[i - 1]; L.clips[i - 1] = L.clips[i]; L.clips[i] = t;
      if (L.sel === i) L.sel = i - 1; else if (L.sel === i - 1) L.sel = i;
      render();
    });
    YK.$$('[data-cdown]').forEach((el) => el.onclick = (ev) => {
      ev.stopPropagation();
      const i = Number(el.getAttribute('data-cdown'));
      if (i >= L.clips.length - 1) return;
      const t = L.clips[i + 1]; L.clips[i + 1] = L.clips[i]; L.clips[i] = t;
      if (L.sel === i) L.sel = i + 1; else if (L.sel === i + 1) L.sel = i;
      render();
    });
    YK.$$('[data-cdel]').forEach((el) => el.onclick = (ev) => {
      ev.stopPropagation();
      const i = Number(el.getAttribute('data-cdel'));
      L.clips.splice(i, 1);
      if (L.sel >= L.clips.length) L.sel = L.clips.length - 1;
      render();
    });

    const c = cur();
    if (c) {
      const st = YK.$('#ccStart'), en = YK.$('#ccEnd');
      const apply = () => {
        let s = Number(st.value) || 0;
        let e = Number(en.value) || c.duration;
        if (e <= s + 0.1) {
          if (document.activeElement === en) { e = Math.min(c.duration, s + 0.1); en.value = e.toFixed(1); }
          else { s = Math.max(0, e - 0.1); st.value = s.toFixed(1); }
        }
        c.start = s; c.end = e;
        render();
      };
      st.onchange = apply; en.onchange = apply;
      YK.$('#ccSetStart').onclick = () => {
        c.start = Math.max(0, Math.min(c.duration - 0.1, Math.round(L.curTime * 10) / 10));
        if (c.end <= c.start + 0.1) c.end = c.duration;
        render();
      };
      YK.$('#ccSetEnd').onclick = () => {
        c.end = Math.max(c.start + 0.1, Math.min(c.duration, Math.round(L.curTime * 10) / 10));
        render();
      };
      YK.$('#ccResetTrim').onclick = () => { c.start = 0; c.end = c.duration; render(); };
      YK.$('#ccMute').onchange = (ev) => { c.mute = ev.target.checked; render(); };
    }
    const nm = YK.$('#ccName');
    if (nm) nm.oninput = () => { L.name = nm.value; };
    YK.$('#ccRun').onclick = run;
    YK.$('#ccCancel') && (YK.$('#ccCancel').onclick = () => { if (L.jobId) YK.cancelJob(L.jobId); });
    YK.$('#ccSaveRes') && (YK.$('#ccSaveRes').onclick = async () => {
      const r = await YK.saveFile(L.result, window.api.basename(L.result), false);
      if (r.ok) YK.toast('已保存到 ' + r.path, 'ok'); else if (!r.canceled) YK.toast(r.error || '保存失败', 'err');
    });
    YK.$('#ccOpenFolder') && (YK.$('#ccOpenFolder').onclick = () => window.api.invoke('shell:showItem', L.result));
    YK.$('#ccPlayRes') && (YK.$('#ccPlayRes').onclick = () => YK.playVideo(L.result, '拼接成片'));
  }

  async function run() {
    if (L.busy || L.clips.length === 0) return;
    L.busy = true; L.pct = 0; L.msg = '正在拼接…'; L.msgType = ''; L.result = '';
    render();
    const r = await YK.runJob('concat', {
      name: L.name || '拼接视频',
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
        (async () => {
          for (const f of presetPaths) {
            let info; try { info = await window.api.invoke('media:probe', f); } catch (e) { info = null; }
            if (info && info.ok) L.clips.push({ id: 'c' + (L.seq++), path: f, name: window.api.basename(f), info, duration: info.duration || 0, start: 0, end: info.duration || 0, mute: false });
          }
          if (L.sel < 0 && L.clips.length) L.sel = 0;
          if (!L.name && L.clips.length) L.name = L.clips[0].name.replace(/\.[^.]+$/, '') + '_拼接';
          render();
        })();
      }
      render();
    },
    dispose() { if (L.busy && L.jobId) YK.cancelJob(L.jobId); },
    reset() { resetAll(); }
  };
})();