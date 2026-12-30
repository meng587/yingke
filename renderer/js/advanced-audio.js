/* 音频增强（桌面端） */
(function () {
  const YK = window.YK;
  const { head, nameOf, esc, ST, ratioOfPos, posOfRatio, ratioLabel, subStyleHint, ensureSubStyle, saveSubStyle, fmtOffsetMs, shiftCueList } = YK.adv;

  /* ==================== 音频增强 ==================== */
  const A = { path: '', info: null, mode: 'loudnorm', targetDb: -16, lv: 1, busy: false, jobId: '', pct: 0, out: '', err: '' };

  async function loadA(p) {
    if (!p) return;
    let info = null;
    try { info = await window.api.invoke('media:probe', p); } catch (e) { info = null; }
    if (!info || !info.ok) { YK.toast('无法读取该文件', 'err'); return; }
    if (!info.hasAudio) { YK.toast('该文件没有音频轨', 'err'); return; }
    A.path = p; A.info = info; A.out = ''; A.err = ''; A.pct = 0;
    renderA();
  }

  function renderA() {
    const root = YK.$('#pageRoot');
    let html = head('音频增强', '响度标准化统一音量，降噪压制底噪；视频画面直通不重编码');
    if (!A.path) {
      html += YK.toolEmpty({
        icon: 'audio', title: '选择一个带音轨的视频',
        desc: '响度标准化统一音量，或降噪压制底噪，视频画面直通不重编码。',
        feats: ['-16 LUFS 响度标准化', '频域降噪 + 80Hz 高通', '画面直通'],
        btnId: 'auPick', btnText: '选择视频'
      });
      root.innerHTML = html;
      YK.$('#toolBack').onclick = () => YK.closeTool();
      YK.$('#auPick').onclick = async () => {
        const f = await window.api.invoke('dialog:pick', { kind: 'video', title: '选择视频' });
        if (f && f.length) loadA(f[0]);
      };
      return;
    }
    const fname = window.api.basename(A.path);
    html = head('音频增强', '<span class="mono" title="' + esc(A.path) + '">' + esc(fname) + '</span>',
      '<button class="btn small" id="auChangeHead"' + (A.busy ? ' disabled' : '') + '>更换视频</button>');
    const resHtml = (!A.busy && A.out) ? YK.toolResult({
      path: A.out, kind: 'video', title: '音频增强成片',
      actions: ['save', 'reveal', 'play', 'edit', 'compare']
    }) : '';
    html += '<div id="auResSlot">' + resHtml + '</div>';
    html += '<div class="card"><div class="card-title">源文件</div>' +
      '<div class="set-row"><div><div class="set-label">' + esc(fname) + '</div>' +
      '<div class="set-desc">' + (A.info ? (YK.fmtDur(A.info.duration) + ' · ' + (A.info.channels || 2) + ' 声道 · ' + (A.info.sampleRate || 0) + ' Hz') : '') + '</div></div></div></div>';
    html += '<div class="card"><div class="card-title">处理方式</div><div class="chips">' +
      '<button class="chip click' + (A.mode === 'loudnorm' ? ' active' : '') + '" data-mode="loudnorm">响度标准化</button>' +
      '<button class="chip click' + (A.mode === 'denoise' ? ' active' : '') + '" data-mode="denoise">降噪 · 压制底噪</button>' +
      '</div><div class="muted small" style="margin-top:10px">' +
      (A.mode === 'loudnorm' ? '按 EBU R128 把整体响度拉到目标值，峰值限幅 -1.5 dB，适合各平台音量不一致的素材。' : '频域降噪 + 80Hz 高通，适合环境噪声、电流声明显的录屏与现场素材。') +
      '</div>';
    if (A.mode === 'loudnorm') {
      html += '<div class="set-label" style="margin-top:12px">目标响度</div><div class="chips" style="margin-top:8px">' +
        [-14, -16, -18, -20].map((v) => '<button class="chip click' + (A.targetDb === v ? ' active' : '') + '" data-db="' + v + '">' + v + ' dB</button>').join('') +
        '</div><div class="muted small" style="margin-top:8px">短视频/平台发布 -14，口播与播客 -16，留余量 -18 / -20。</div>';
    } else {
      html += '<div class="set-label" style="margin-top:12px">降噪强度</div><div class="chips" style="margin-top:8px">' +
        [0, 1, 2].map((v) => '<button class="chip click' + (A.lv === v ? ' active' : '') + '" data-lv="' + v + '">' + ['轻', '中', '强'][v] + '</button>').join('') +
        '</div><div class="muted small" style="margin-top:8px">强度越高底噪压得越狠，人声偏薄时选轻。</div>';
    }
    html += '</div>';
    html += '<div class="card"><div class="row wrap" style="gap:8px">' +
      '<button class="btn primary" id="auRun"' + (A.busy ? ' disabled' : '') + '>开始处理</button>' +
      '<button class="btn small" id="auStop"' + (A.busy ? '' : ' disabled') + '>取消</button></div>';
    if (A.busy) {
      html += '<div class="progress-panel"><div class="row" style="justify-content:space-between"><span class="small">正在处理音频</span><span class="small" id="auPct">' + A.pct + '%</span></div>' +
        '<div class="progress-bar"><i id="auBar" style="width:' + A.pct + '%"></i></div></div>';
    }
    if (A.err) html += '<div class="muted small" style="margin-top:10px;color:var(--red)">' + esc(A.err) + '</div>';
    html += '</div>';
    root.innerHTML = html;
    YK.$('#toolBack').onclick = () => { if (A.busy) YK.cancelJob(A.jobId); YK.closeTool(); };
    const changeA = async () => {
      if (A.busy) { YK.toast('请等待处理完成或取消', 'err'); return; }
      const f = await window.api.invoke('dialog:pick', { kind: 'video', title: '选择视频' });
      if (f && f.length) loadA(f[0]);
    };
    YK.$('#auChangeHead') && (YK.$('#auChangeHead').onclick = changeA);
    if (resHtml) YK.bindToolResult(YK.$('#auResSlot'), { path: A.out, title: '音频增强成片', original: A.path, kind: 'video' });
    YK.$$('[data-mode]').forEach((el) => { el.onclick = () => { if (A.busy) return; A.mode = el.getAttribute('data-mode'); A.out = ''; renderA(); }; });
    YK.$$('[data-db]').forEach((el) => { el.onclick = () => { if (A.busy) return; A.targetDb = Number(el.getAttribute('data-db')); A.out = ''; renderA(); }; });
    YK.$$('[data-lv]').forEach((el) => { el.onclick = () => { if (A.busy) return; A.lv = Number(el.getAttribute('data-lv')); A.out = ''; renderA(); }; });
    YK.$('#auRun').onclick = async () => {
      A.busy = true; A.err = ''; A.out = ''; A.pct = 0; renderA();
      const r = await YK.runJob('audioEnhance', {
        input: A.path, mode: A.mode, targetDb: A.targetDb, strength: A.lv,
        name: nameOf(A.path) + (A.mode === 'denoise' ? '_降噪' : '_响度')
      }, (pct) => {
        A.pct = pct;
        const bar = YK.$('#auBar'); if (bar) bar.style.width = pct + '%';
        const lab = YK.$('#auPct'); if (lab) lab.textContent = pct + '%';
      }, (jobId) => { A.jobId = jobId; });
      A.busy = false;
      if (r && r.ok) { A.out = r.path; YK.toast('音频处理完成', 'ok'); }
      else A.err = (r && r.error) || '处理失败';
      renderA();
    };
    YK.$('#auStop').onclick = () => { if (A.jobId) YK.cancelJob(A.jobId); };
  }

  YK.toolAudio = {
    render(presetPath) { if (presetPath) loadA(presetPath); else renderA(); },
    dispose() { if (A.busy && A.jobId) YK.cancelJob(A.jobId); A.busy = false; }
  };
})();
