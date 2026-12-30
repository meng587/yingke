/* 批量处理（桌面端） */
(function () {
  const YK = window.YK;
  const { head, nameOf, esc, ST, ratioOfPos, posOfRatio, ratioLabel, subStyleHint, ensureSubStyle, saveSubStyle, fmtOffsetMs, shiftCueList } = YK.adv;

  /* ==================== 批量处理 ==================== */
  const OPS = [
    ['c720', '压缩 720P', 'compress', { level: 'balanced' }],
    ['c480', '压缩 480P', 'compress', { level: 'small' }],
    ['corig', '原画压缩', 'compress', { level: 'original' }],
    ['r720', '720P 分片(可续跑)', 'compressResume', { level: 'balanced' }],
    ['r480', '480P 分片(可续跑)', 'compressResume', { level: 'small' }],
    ['mp4', '转封装 MP4', 'convert', { format: 'mp4' }],
    ['m4a', '提取音频', 'convert', { format: 'm4a' }],
    ['loud', '响度标准化', 'audioEnhance', { mode: 'loudnorm' }],
    ['denoise', '降噪', 'audioEnhance', { mode: 'denoise' }],
    ['sub', '烧字幕', 'subtitle', {}]
  ];
  const B = {
    files: [], op: 'c720', busy: false, idx: -1, jobId: '', cancelAll: false, skip: false, pct: 0, startedAt: 0,
    sub: '', subCues: [], subOffsetMs: 0, subFromTools: false
  };

  function opDef(key) { return OPS.find((o) => o[0] === key) || OPS[0]; }

  function estBytes(info, opKey) {
    if (!info || !info.ok) return 0;
    const dur = Number(info.duration) || 0;
    if (opKey === 'm4a') return Math.round(192000 * dur / 8);
    if (opKey === 'mp4') return Math.round((Number(info.bitrate) || 0) * dur / 8);
    if (opKey === 'sub') return Math.round((Number(info.size) || 0) * 1.02);
    if (opKey === 'loud' || opKey === 'denoise') return Number(info.size) || 0;
    if (opKey === 'c480' || opKey === 'r480') return Math.round((900000 + 96000) * dur / 8);
    if (opKey === 'c720' || opKey === 'r720') return Math.round((2200000 + 128000) * dur / 8);
    return Math.round((Number(info.bitrate) || 0) * dur / 8 * 0.92);
  }
  function estSec(info, opKey) {
    const dur = (info && Number(info.duration)) || 0;
    if (!dur) return 0;
    const speed = (opKey === 'mp4') ? 60 : (opKey === 'm4a' || opKey === 'loud' || opKey === 'denoise') ? 12 : (opKey === 'sub') ? 4 : (opKey === 'c480' || opKey === 'r480') ? 5.5 : (opKey === 'c720' || opKey === 'r720') ? 4.2 : 1.8;
    return Math.max(3, Math.round(dur / speed));
  }

  async function addFiles(list) {
    const known = new Set(B.files.map((f) => f.path));
    for (const p of list) {
      if (known.has(p)) continue;
      let info = null;
      try { info = await window.api.invoke('media:probe', p); } catch (e) { info = null; }
      B.files.push({ path: p, name: window.api.basename(p), info, status: '待处理', pct: 0, out: '', error: '' });
    }
    renderB();
  }

  function pendingCount() {
    return B.files.filter((f) => f.status === '待处理' || f.status === '失败' || f.status === '已取消').length;
  }
  function doneCount() {
    return B.files.filter((f) => f.status === '完成').length;
  }

  async function runQueue() {
    if (B.busy || !B.files.length) return;
    if (B.op === 'sub' && B.subCues.length === 0) { YK.toast('请先选择字幕文件', 'err'); return; }
    const batchCues = B.op === 'sub' ? shiftCueList(B.subCues, B.subOffsetMs) : null;
    if (B.op === 'sub' && batchCues.length === 0) { YK.toast('当前字幕偏移后没有可烧录的条目', 'err'); return; }
    B.busy = true; B.cancelAll = false; B.skip = false; B.startedAt = Date.now();
    const def = opDef(B.op);
    const tool = def[2], base = Object.assign({}, def[3]);
    for (let i = 0; i < B.files.length; i++) {
      const f = B.files[i];
      if (!(f.status === '待处理' || f.status === '失败' || f.status === '已取消')) continue;
      if (B.cancelAll) break;
      B.idx = i; B.skip = false; B.pct = 0;
      f.status = '处理中'; f.pct = 0; f.error = '';
      renderB();
      const params = Object.assign({ input: f.path, name: nameOf(f.path) + (tool === 'subtitle' ? '_字幕' : '') }, base);
      if (tool === 'subtitle') {
        params.subtitle = B.sub;
        params.cues = batchCues;
        params.fontSize = Math.round(ST.font);
        params.posRatio = ST.ratio;
      }
      const r = await YK.runJob(tool, params, (pct) => {
        B.pct = pct; f.pct = pct;
        const bar = YK.$('#bqBar');
        if (bar) bar.style.width = pct + '%';
        const lab = YK.$('#bqPct');
        if (lab) lab.textContent = pct + '%';
        const row = YK.$('[data-row="' + i + '"] .bq-row-pct');
        if (row) row.textContent = pct + '%';
      }, (jobId) => { B.jobId = jobId; }, { silent: true });
      if (r && r.ok) {
        f.status = '完成'; f.pct = 100; f.out = r.path || '';
      } else if (r && r.cancelled) {
        f.status = B.skip ? '已跳过' : '已取消'; f.pct = 0; f.error = r.error || '已取消';
      } else {
        f.status = '失败'; f.error = (r && r.error) || '未知错误';
      }
      B.jobId = '';
      renderB();
      if (B.cancelAll) break;
    }
    B.busy = false; B.idx = -1;
    renderB();
    const ok = doneCount();
    const failCnt = B.files.filter((f) => f.status === '失败').length;
    if (!B.cancelAll && YK.desktop) {
      YK.desktop.notify('映刻 · 批量处理完成', '已完成 ' + ok + ' 个文件' + (failCnt ? ('，失败 ' + failCnt + ' 个') : ''));
    }
    YK.toast(B.cancelAll ? ('已停止，完成 ' + ok + ' 个') : ('批量完成 ' + ok + ' 个文件'), ok ? 'ok' : 'err');
  }

  function renderB() {
    const root = YK.$('#pageRoot');
    if (!root) return;
    const def = opDef(B.op);
    let totalEst = 0, totalSec = 0;
    for (const f of B.files) {
      if (!f.info || !f.info.ok) continue;
      totalEst += estBytes(f.info, B.op);
      totalSec += estSec(f.info, B.op);
    }
    let html = head('批量处理', '一次选多个视频，按同一套参数顺序处理；支持随时停止、跳过当前与断点续跑');
    html += '<div class="card"><div class="card-title">1. 选择文件 <span class="hint">' + B.files.length + ' 个已添加</span></div>' +
      '<div class="row wrap" style="gap:8px">' +
      '<button class="btn primary" id="bqPick"' + (B.busy ? ' disabled' : '') + '>选择视频（可多选）</button>' +
      '<button class="btn small" id="bqClear"' + (B.busy || !B.files.length ? ' disabled' : '') + '>清空列表</button>' +
      '<span class="muted small">支持 mp4 / mov / mkv / flv / ts 等</span></div>';
    if (B.files.length) {
      html += '<div style="margin-top:12px;max-height:300px;overflow:auto">';
      B.files.forEach((f, i) => {
        const dur = (f.info && f.info.duration) ? YK.fmtDur(f.info.duration) : '—';
        const size = (f.info && f.info.size) ? YK.fmtBytes(f.info.size) : '—';
        const color = f.status === '完成' ? 'var(--green)' : (f.status === '失败' ? 'var(--red)' : (f.status === '处理中' ? 'var(--accent)' : 'var(--sub)'));
        html += '<div class="set-row" tabindex="0" data-batch-row data-row="' + i + '" data-batch-path="' + esc(f.path) + '" style="align-items:center;gap:10px">' +
          '<div style="min-width:0;flex:1"><div style="overflow:hidden;text-overflow:ellipsis;white-space:nowrap">' + esc(f.name) + '</div>' +
          '<div class="muted small">' + dur + ' · ' + size + (f.error ? ' · <span style="color:var(--red)">' + esc(f.error) + '</span>' : '') + '</div></div>' +
          '<span class="small bq-row-pct" style="color:' + color + ';min-width:86px;text-align:right">' + (f.status === '处理中' ? (f.pct + '%') : esc(f.status)) + '</span>' +
          (f.out ? '<button class="btn small ghost" data-play="' + esc(f.out) + '">播放</button>' : '') +
          (f.out ? '<button class="btn small ghost" data-reveal="' + esc(f.out) + '" title="在文件夹中显示">文件夹</button>' : '') +
          (!B.busy && (f.status === '失败' || f.status === '已取消') ? '<button class="btn small ghost" data-retry="' + i + '">重跑</button>' : '') +
          (!B.busy ? '<button class="btn small ghost" data-del="' + i + '">移除</button>' : '') +
          '</div>';
      });
      html += '</div>';
    }
    html += '</div>';

    html += '<div class="card"><div class="card-title">2. 处理方式</div><div class="chips">';
    for (const o of OPS) {
      html += '<button class="chip click' + (B.op === o[0] ? ' active' : '') + '" data-op="' + o[0] + '"' + (B.busy ? ' disabled' : '') + '>' + o[1] + '</button>';
    }
    html += '</div>';
    if (B.op === 'sub') {
      const canUseTools = S.cues.length > 0 && !B.busy;
      const subLabel = B.subCues.length
        ? (B.subFromTools ? '字幕烧录页编辑结果' : esc(window.api.basename(B.sub))) + ' · ' + B.subCues.length + ' 条'
        : '<span class="muted">选一条字幕，套用到队列全部视频</span>';
      html += '<div class="set-row" style="margin-top:10px"><div style="min-width:0;flex:1"><div class="set-label" style="overflow:hidden;text-overflow:ellipsis;white-space:nowrap">' +
        subLabel + '</div><div class="set-desc">样式沿用上次设置：' + esc(subStyleHint()) +
        (B.subFromTools ? ' · 已包含文本修改与偏移' : '') + '</div></div>' +
        '<div class="row" style="gap:6px;flex:0 0 auto">' +
        '<button class="btn small ghost" id="bqUseEdited"' + (canUseTools ? '' : ' disabled') + ' title="把字幕烧录页当前编辑后的文本与偏移套用到批量任务">套用编辑结果</button>' +
        '<button class="btn small" id="bqPickSub"' + (B.busy ? ' disabled' : '') + '>' + (B.subCues.length ? '换一条' : '选择') + '</button></div></div>' +
        '<div class="row" style="align-items:center;gap:6px;margin-top:8px;flex-wrap:wrap">' +
        '<span class="muted small">字幕偏移</span>' +
        [-1000, -100, 100, 1000].map((d) => '<button class="btn tiny ghost" data-bq-off="' + d + '"' + (B.busy || !B.subCues.length ? ' disabled' : '') + '>' + (d > 0 ? '+' : '') + (Math.abs(d) / 1000) + 's</button>').join('') +
        '<span class="chip' + (B.subOffsetMs ? ' active' : '') + '" style="min-width:64px;text-align:center">' + fmtOffsetMs(B.subOffsetMs) + '</span>' +
        '<button class="btn tiny ghost" data-bq-off="0"' + (B.busy || !B.subOffsetMs ? ' disabled' : '') + '>归零</button>' +
        '</div>';
    }
    html += '<div class="muted small" style="margin-top:10px">当前：<b style="color:var(--accent2)">' + def[1] + '</b>' +
      (B.files.length ? ('　预计输出约 ' + YK.fmtBytes(totalEst) + '，预计耗时约 ' + YK.fmtDur(totalSec)) : '') + '</div></div>';

    html += '<div class="card"><div class="card-title">3. 执行</div>' +
      '<div class="row wrap" style="gap:8px">' +
      '<button class="btn primary" id="bqRun"' + (B.busy || !B.files.length || !pendingCount() ? ' disabled' : '') + '>' +
      (doneCount() && pendingCount() ? '继续处理剩余 ' + pendingCount() + ' 个' : '开始处理') + '</button>' +
      '<button class="btn small" id="bqStop"' + (B.busy ? '' : ' disabled') + '>停止</button>' +
      '<button class="btn small" id="bqSkip"' + (B.busy ? '' : ' disabled') + '>跳过当前</button>' +
      (doneCount() ? '<button class="btn small" id="bqOpen">打开输出目录</button>' : '') +
      '</div>';
    if (B.busy) {
      const overall = Math.round((doneCount() / Math.max(1, B.files.length)) * 100);
      html += '<div class="progress-panel"><div class="row" style="justify-content:space-between">' +
        '<span class="small">第 ' + (B.idx + 1) + ' / ' + B.files.length + ' 个：' + esc((B.files[B.idx] || {}).name || '') + '</span>' +
        '<span class="small" id="bqPct">' + B.pct + '%</span></div>' +
        '<div class="progress-bar"><i id="bqBar" style="width:' + B.pct + '%"></i></div>' +
        '<div class="muted small" style="margin-top:6px">已完成 ' + doneCount() + ' 个 · 总进度 ' + overall + '%</div></div>';
    }
    html += '</div>';
    root.innerHTML = html;

    YK.$('#toolBack').onclick = () => { if (B.busy) { YK.cancelJob(B.jobId); B.cancelAll = true; } YK.closeTool(); };
    const pick = YK.$('#bqPick');
    if (pick) pick.onclick = async () => {
      const files = await window.api.invoke('dialog:pick', { kind: 'video', multi: true, title: '选择要批量处理的视频' });
      if (files && files.length) addFiles(files);
    };
    const clr = YK.$('#bqClear');
    if (clr) clr.onclick = () => { B.files = []; renderB(); };
    YK.$$('[data-op]').forEach((el) => {
      el.onclick = () => { B.op = el.getAttribute('data-op'); renderB(); };
    });
    const pickSub = YK.$('#bqPickSub');
    if (pickSub) pickSub.onclick = async () => {
      if (B.busy) return;
      const f = await window.api.invoke('dialog:pick', { kind: 'subtitle', title: '选择字幕文件' });
      if (!f || !f.length) return;
      let r = null;
      try { r = await window.api.invoke('media:parseSub', f[0]); } catch (e) { r = null; }
      if (!r || !r.cues || !r.cues.length) { YK.toast((r && r.error) || '字幕文件没有解析到条目', 'err'); return; }
      B.sub = f[0]; B.subCues = r.cues; B.subOffsetMs = 0; B.subFromTools = false;
      renderB();
    };
    const useEdited = YK.$('#bqUseEdited');
    if (useEdited) useEdited.onclick = () => {
      if (B.busy || !S.cues.length) return;
      B.sub = S.sub || B.sub;
      B.subCues = S.cues.map((c) => ({ t0Ms: c.t0Ms, t1Ms: c.t1Ms, text: c.text }));
      B.subOffsetMs = Number(S.offsetMs) || 0;
      B.subFromTools = true;
      renderB();
      YK.toast('已套用字幕烧录页编辑结果：' + B.subCues.length + ' 条 · 偏移 ' + fmtOffsetMs(B.subOffsetMs));
    };
    YK.$$('[data-bq-off]').forEach((el) => {
      el.onclick = () => {
        if (B.busy || !B.subCues.length) return;
        const v = el.getAttribute('data-bq-off');
        B.subOffsetMs = v === '0' ? 0 : Math.max(-300000, Math.min(300000, B.subOffsetMs + Number(v)));
        renderB();
      };
    });
    YK.$$('[data-del]').forEach((el) => {
      el.onclick = () => { B.files.splice(Number(el.getAttribute('data-del')), 1); renderB(); };
    });
    YK.$$('[data-retry]').forEach((el) => {
      el.onclick = () => {
        const f = B.files[Number(el.getAttribute('data-retry'))];
        if (!f) return;
        f.status = '待处理'; f.pct = 0; f.out = ''; f.error = '';
        renderB();
      };
    });
    YK.$$('[data-play]').forEach((el) => {
      el.onclick = () => YK.playVideo(el.getAttribute('data-play'), '处理结果');
    });
    YK.$$('[data-reveal]').forEach((el) => {
      el.onclick = () => window.api.invoke('exports:reveal', el.getAttribute('data-reveal'));
    });
    const run = YK.$('#bqRun');
    if (run) run.onclick = () => runQueue();
    const stop = YK.$('#bqStop');
    if (stop) stop.onclick = () => { B.cancelAll = true; if (B.jobId) YK.cancelJob(B.jobId); };
    const skip = YK.$('#bqSkip');
    if (skip) skip.onclick = () => { B.skip = true; if (B.jobId) YK.cancelJob(B.jobId); };
    const open = YK.$('#bqOpen');
    if (open) open.onclick = async () => {
      const first = B.files.find((f) => f.out);
      if (first) window.api.invoke('exports:reveal', first.out);
    };
  }

  YK.toolBatch = {
    render(presetPath) {
      ensureSubStyle().then(() => {
        if (presetPath) addFiles([presetPath]); else renderB();
      });
    },
    dispose() { if (B.busy) { B.cancelAll = true; if (B.jobId) YK.cancelJob(B.jobId); } }
  };
})();
