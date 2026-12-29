/* 视频封面（对应 Cover.ets：逐帧定位 / 截取 PNG） */
(function () {
  const YK = window.YK;
  const V = {
    path: '', info: null, time: 0, name: '', fmtJpg: false,
    busy: false, jobId: '', msg: '', msgType: '', result: '', curTime: 0,
    resultTime: null, resultName: '', resultFmt: false
  };
  function resetAll() {
    V.path = ''; V.info = null; V.time = 0; V.name = ''; V.fmtJpg = false; V.busy = false; V.jobId = ''; V.msg = ''; V.msgType = ''; V.result = ''; V.curTime = 0;
    V.resultTime = null; V.resultName = ''; V.resultFmt = false;
  }
  function invalidateResult() {
    if (!V.result && !V.msg) return;
    V.result = ''; V.msg = ''; V.msgType = '';
    const slot = YK.$('#cvResSlot'); if (slot) slot.innerHTML = '';
  }
  function syncResultValidity() {
    if (!V.result) return;
    const stale = (V.resultTime != null && Math.abs(V.time - V.resultTime) > 0.015) ||
      ((V.name || '封面') !== V.resultName) || (V.fmtJpg !== V.resultFmt);
    if (stale) invalidateResult();
  }
  async function loadFile(filePath) {
    resetAll();
    if (!filePath) { render(); return; }
    let info;
    try { info = await window.api.invoke('media:probe', filePath); } catch (e) { info = { ok: false, error: e.message }; }
    if (!info || !info.ok) { YK.toast('无法读取该视频', 'err'); render(); return; }
    V.path = filePath; V.info = info; V.time = 0;
    V.name = window.api.basename(filePath).replace(/\.[^.]+$/, '') + '_封面';
    render();
  }
  function render() {
    const root = YK.$('#pageRoot');
    if (!V.path) {
      root.innerHTML = YK.toolHead({ group: '创作编辑', icon: 'cover', badge: '抽帧 · PNG / JPG', title: '视频封面',
        sub: '逐帧定位画面，一键截取高清 PNG / JPG 封面图' }) +
        YK.toolEmpty({
          icon: 'cover', title: '选择一个视频开始截取封面',
          desc: '逐帧定位画面，预览并导出高清 PNG / JPG 封面图。',
          feats: ['逐帧微调', '首帧 / 中间帧 / 当前位置', 'PNG · JPG'],
          btnId: 'cvPick', btnText: '选择视频'
        });
      YK.$('#toolBack').onclick = () => YK.closeTool();
      YK.$('#cvPick').onclick = async () => {
        const files = await window.api.invoke('dialog:pick', { kind: 'video', title: '选择视频' });
        if (files && files.length) loadFile(files[0]);
      };
      return;
    }
    const dur = V.info.duration || 0;
    const fname = window.api.basename(V.path);
    const resHtml = (!V.busy && V.result) ? YK.toolResult({
      path: V.result, kind: 'image', title: '视频封面',
      actions: ['save', 'reveal', 'open']
    }) : '';
    root.innerHTML = YK.toolHead({ group: '创作编辑', icon: 'cover', badge: '抽帧 · PNG / JPG', title: '视频封面',
      sub: '<span class="mono" title="' + YK.esc(V.path) + '">' + YK.esc(fname) + '</span>',
      actions: '<button class="btn small" id="cvChange">更换视频</button>' }) +
      '<div id="cvResSlot">' + resHtml + '</div>' +
      '<div class="tool-layout wide-right"><div class="col">' +
      '<div class="card" style="padding:12px"><div class="player-box"><video id="cvVideo" src="' + YK.esc(YK.fileUrl(V.path)) + '" controls preload="auto"></video></div>' +
      '<div class="seek-row"><span class="time-label">0:00</span>' +
      '<input type="range" id="cvSeek" min="0" max="' + Math.max(0.05, dur).toFixed(2) + '" step="0.05" value="' + V.time.toFixed(2) + '">' +
      '<span class="time-label">' + YK.fmtDur(dur) + '</span></div>' +
      '<div class="row wrap" style="margin-top:10px;gap:8px">' +
      '<button class="btn small ghost" id="cvFirst">首帧</button>' +
      '<button class="btn small ghost" id="cvMid">中间帧</button>' +
      '<button class="btn small ghost" id="cvTail">靠近结尾</button>' +
      '<button class="btn small" id="cvSetCur">取当前播放位置</button>' +
      '<button class="btn small ghost" id="cvPrevF">◀ 帧</button><button class="btn small ghost" id="cvNextF">帧 ▶</button>' +
      '<button class="btn small" id="cvFmt" title="切换输出格式">' + (V.fmtJpg ? 'JPG · 92%' : 'PNG 无损') + '</button>' +
      '<span class="badge neutral" id="cvTimeBadge">截取时间 ' + V.time.toFixed(2) + 's</span>' +
      '</div></div>' +
      '</div>' +
      '<div class="card"><div class="card-title">封面设置</div>' +
      '<div class="field"><label>截取时间（秒）</label><input class="input" id="cvTimeInput" type="number" min="0" max="' + dur.toFixed(2) + '" step="0.1" value="' + V.time.toFixed(2) + '"></div>' +
      '<div class="field" style="margin-top:12px"><label>文件名</label><input class="input" id="cvName" value="' + YK.esc(V.name) + '"></div>' +
      '<div class="inline-note" style="margin-top:10px">输出为' + (V.fmtJpg ? ' JPG（92% 画质，体积更小）' : '无损 PNG（原始分辨率）') + '封面，保存在输出目录，可另存到任意位置。</div>' +
      '<button class="btn primary" id="cvRun" style="margin-top:12px" ' + (V.busy ? 'disabled' : '') + '>' + (V.busy ? '截取中…' : '截取封面') + '</button>' +
      (V.msg && !V.result ? '<div class="result-msg ' + (V.msgType || '') + '">' + YK.esc(V.msg) + '</div>' : '') +
      '</div></div>';
    bind();
    if (resHtml) YK.bindToolResult(YK.$('#cvResSlot'), { path: V.result, kind: 'image', title: '视频封面' });
  }
  function updateTimeUI() {
    const badge = YK.$('#cvTimeBadge'); if (badge) badge.textContent = '截取时间 ' + V.time.toFixed(2) + 's';
    const inp = YK.$('#cvTimeInput'); if (inp && document.activeElement !== inp) inp.value = V.time.toFixed(2);
    const seek = YK.$('#cvSeek'); if (seek) seek.value = V.time.toFixed(2);
  }
  function seekPreview(t) {
    const v = YK.$('#cvVideo'); if (!v) return;
    V.time = Math.max(0, Math.min(V.info.duration || 0, t));
    try { v.currentTime = V.time; } catch (e) { /* ignore */ }
    updateTimeUI();
    syncResultValidity();
  }
  function bind() {
    YK.$('#toolBack').onclick = () => YK.closeTool();
    YK.$('#cvChange').onclick = async () => {
      const files = await window.api.invoke('dialog:pick', { kind: 'video', title: '选择视频' });
      if (files && files.length) loadFile(files[0]);
    };
    const v = YK.$('#cvVideo');
    const seek = YK.$('#cvSeek');
    if (v) {
      if (V.time > 0.01) {
        v.onloadedmetadata = () => { try { v.currentTime = Math.min(V.time, V.info.duration || 0); } catch (e) { /* ignore */ } };
      }
      v.onseeked = () => {
        V.curTime = v.currentTime || 0;
        V.time = Math.max(0, Math.min(V.info.duration || 0, V.curTime));
        updateTimeUI();
        syncResultValidity();
      };
    }
    if (seek) seek.oninput = () => { seekPreview(Number(seek.value)); };
    YK.$('#cvFirst').onclick = () => seekPreview(0.01);
    YK.$('#cvMid').onclick = () => seekPreview((V.info.duration || 0) / 2);
    YK.$('#cvTail').onclick = () => seekPreview(Math.max(0, (V.info.duration || 0) - 0.5));
    YK.$('#cvSetCur').onclick = () => seekPreview(v.currentTime);
    const fps = V.info.fps > 0 ? V.info.fps : 30;
    YK.$('#cvPrevF').onclick = () => seekPreview(V.time - 1 / fps);
    YK.$('#cvNextF').onclick = () => seekPreview(V.time + 1 / fps);
    YK.$('#cvFmt').onclick = () => { if (V.busy) return; V.fmtJpg = !V.fmtJpg; V.result = ''; render(); };
    const ti = YK.$('#cvTimeInput');
    ti.onchange = () => seekPreview(Number(ti.value) || 0);
    const nm = YK.$('#cvName'); nm.oninput = () => { V.name = nm.value; syncResultValidity(); };
    YK.$('#cvRun').onclick = run;
  }
  async function run() {
    if (V.busy) return;
    V.busy = true; V.msg = '正在截取封面…'; V.msgType = ''; V.result = '';
    render();
    const r = await YK.runJob('cover', { input: V.path, time: V.time, name: V.name || '封面', format: V.fmtJpg ? 'jpg' : 'png', quality: 92 });
    V.busy = false;
    if (r.ok) {
      V.result = r.path; V.resultTime = V.time; V.resultName = V.name || '封面'; V.resultFmt = V.fmtJpg;
      V.msg = '封面已保存到 ' + r.path; V.msgType = 'ok'; YK.toast('封面已截取', 'ok');
    }
    else { V.msg = '截取失败：' + (r.error || ''); V.msgType = 'err'; }
    render();
  }
  YK.toolCover = {
    render(presetPath) { if (presetPath) loadFile(presetPath); else render(); },
    dispose() {},
    reset() { resetAll(); }
  };
})();