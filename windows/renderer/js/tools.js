/* 工具 Hub + 压缩 / 转换 / 无损剪切（对应 ToolView） */
(function () {
  const YK = window.YK;

  const TOOLS = [
    { key: 'editor', name: '视频剪辑', en: 'EDITOR', desc: '多段剪切 · 变速 · 滤镜 · 字幕贴纸 · 画中画 · 配乐 · 导出',
      icon: '<svg viewBox="0 0 24 24"><rect x="3" y="5" width="18" height="14" rx="2"/><path d="M8 5v14"/><path d="M16 5v14"/><path d="M3 10h5"/><path d="M16 10h5"/><path d="M3 14h5"/><path d="M16 14h5"/></svg>' },
    { key: 'compress', name: '压缩 · 转换 · 剪切', en: 'UTILITY', desc: '无损剪切片段 · 720P / 480P 压缩 · MP4 / FLV / M4A 转换',
      icon: '<svg viewBox="0 0 24 24"><path d="M4 7V4h3"/><path d="M20 7V4h-3"/><path d="M4 17v3h3"/><path d="M20 17v3h-3"/><path d="M9 12h6"/><path d="M12 8l4 4-4 4"/></svg>' },
    { key: 'concat', name: '拼接合并', en: 'CONCAT', desc: '多个视频自由排序、逐段裁剪、静音，一键合成一个视频',
      icon: '<svg viewBox="0 0 24 24"><rect x="2" y="6" width="6" height="12" rx="1.5"/><rect x="9" y="6" width="6" height="12" rx="1.5"/><rect x="16" y="6" width="6" height="12" rx="1.5"/></svg>' },
    { key: 'watermark', name: '去水印', en: 'WATERMARK', desc: '框选水印区域，马赛克 / 模糊 / 抹除，支持多区域与时间段',
      icon: '<svg viewBox="0 0 24 24"><rect x="3" y="5" width="18" height="14" rx="2"/><path d="M3 15l5-4 4 3 3-2 6 4"/><circle cx="8.5" cy="9.5" r="1.3"/></svg>' },
    { key: 'crop', name: '裁剪画幅', en: 'CROP', desc: '自由框选或按 1:1 / 16:9 / 9:16 等比例裁剪画面，去除黑边',
      icon: '<svg viewBox="0 0 24 24"><path d="M6 2v16h16"/><path d="M2 6h16v16"/></svg>' },
    { key: 'cover', name: '视频封面', en: 'COVER', desc: '逐帧定位画面，一键截取高清 PNG 封面图',
      icon: '<svg viewBox="0 0 24 24"><rect x="3" y="5" width="18" height="14" rx="2"/><path d="M3 16l5-4 4 3 3-2 6 4"/><circle cx="8.5" cy="9.5" r="1.3"/></svg>' }
  ];

  function renderHub() {
    const root = YK.$('#pageRoot');
    const GROUPS = [
      {
        title: '剪辑与处理',
        desc: '裁剪、拼接、去水印，修改只在本机完成',
        items: [
          { key: 'editor', name: '视频剪辑', en: 'EDITOR', desc: '多段剪切 · 变速 · 滤镜 · 字幕贴纸 · 画中画 · 配乐 · 导出',
            icon: '<svg viewBox="0 0 24 24"><rect x="3" y="5" width="18" height="14" rx="2"/><path d="M8 5v14"/><path d="M16 5v14"/><path d="M3 10h5"/><path d="M16 10h5"/><path d="M3 14h5"/><path d="M16 14h5"/></svg>' },
          { key: 'crop', name: '裁剪画幅', en: 'CROP', desc: '自由框选或按 1:1 / 16:9 / 9:16 等比例裁剪画面，去除黑边',
            icon: '<svg viewBox="0 0 24 24"><path d="M6 2v16h16"/><path d="M2 6h16v16"/></svg>' },
          { key: 'concat', name: '拼接合并', en: 'CONCAT', desc: '多个视频自由排序、逐段裁剪、静音，一键合成一个视频',
            icon: '<svg viewBox="0 0 24 24"><rect x="2" y="6" width="6" height="12" rx="1.5"/><rect x="9" y="6" width="6" height="12" rx="1.5"/><rect x="16" y="6" width="6" height="12" rx="1.5"/></svg>' },
          { key: 'watermark', name: '去水印区域', en: 'WATERMARK', desc: '框选水印区域，马赛克 / 模糊 / 抹除，支持多区域与时间段',
            icon: '<svg viewBox="0 0 24 24"><rect x="3" y="5" width="18" height="14" rx="2"/><path d="M3 15l5-4 4 3 3-2 6 4"/><circle cx="8.5" cy="9.5" r="1.3"/></svg>' }
        ]
      },
      {
        title: '转换与输出',
        desc: '压缩、转封装、提取音频、导出封面',
        items: [
          { key: 'compress', opts: { tab: 'compress' }, name: '压缩体积', en: 'COMPRESS', desc: '原画 / 720P / 480P 三档压缩，保留音轨，快速减小体积',
            icon: '<svg viewBox="0 0 24 24"><path d="M4 7V4h3"/><path d="M20 7V4h-3"/><path d="M4 17v3h3"/><path d="M20 17v3h-3"/><path d="M9 12h6"/><path d="M12 8l4 4-4 4"/></svg>' },
          { key: 'compress', opts: { tab: 'convert', format: 'mp4' }, name: '转封装', en: 'REMUX', desc: 'MP4 / FLV 无损转封装，不兼容时自动重编码',
            icon: '<svg viewBox="0 0 24 24"><path d="M4 7h11l-3-3"/><path d="M20 17H9l3 3"/></svg>' },
          { key: 'compress', opts: { tab: 'convert', format: 'm4a' }, name: '提取音频', en: 'AUDIO', desc: '仅提取视频中的音轨，导出为 M4A (AAC)',
            icon: '<svg viewBox="0 0 24 24"><path d="M9 18V6l10-2v12"/><circle cx="6.5" cy="18" r="2.5"/><circle cx="16.5" cy="16" r="2.5"/></svg>' },
          { key: 'cover', name: '导出封面', en: 'COVER', desc: '逐帧定位画面，一键截取高清 PNG 封面图',
            icon: '<svg viewBox="0 0 24 24"><rect x="3" y="5" width="18" height="14" rx="2"/><path d="M3 16l5-4 4 3 3-2 6 4"/><circle cx="8.5" cy="9.5" r="1.3"/></svg>' }
        ]
      }
    ];
    let html = '<div class="page-head"><div><h1 class="page-title">影音工具</h1>' +
      '<div class="page-desc">本地处理，视频不上传服务器 · 全部基于 ffmpeg 内核</div></div></div>';
    for (const g of GROUPS) {
      html += '<div class="card-title" style="margin:6px 0 4px">' + g.title + '</div>' +
        '<div class="muted small" style="margin-bottom:12px">' + g.desc + '</div>' +
        '<div class="tool-grid" style="margin-bottom:22px;grid-template-columns:repeat(4,1fr)">';
      for (const t of g.items) {
        html += '<button class="tool-card" data-tool="' + t.key + '" data-opts="' + YK.esc(JSON.stringify(t.opts || {})) + '">' +
          '<span class="tool-tag">' + t.en + '</span>' +
          '<div class="tool-ico">' + t.icon + '</div>' +
          '<div class="tool-name">' + t.name + '</div>' +
          '<div class="tool-desc">' + t.desc + '</div></button>';
      }
      html += '</div>';
    }
    html += '<div class="card"><div class="inline-note">' +
      '提示：处理结果默认保存在本机「输出目录」，可在「我的 → 存储」中查看或清理；处理后可直接另存到任意文件夹。</div></div>';
    root.innerHTML = html;
    YK.$$('[data-tool]').forEach((el) => {
      el.onclick = () => {
        let opts = {};
        try { opts = JSON.parse(el.getAttribute('data-opts') || '{}'); } catch (e) { opts = {}; }
        YK.openTool(el.getAttribute('data-tool'), opts);
      };
    });
  }

  /* ================= 压缩 / 转换 / 剪切 ================= */
  const C = {
    path: '', info: null, tab: 'compress',
    start: 0, end: 0, clipLen: 60,
    level: 'balanced', keepAudio: true, format: 'mp4',
    busy: false, jobId: '', pct: 0, msg: '', msgType: '', result: ''
  };

  function toolHead(title, sub) {
    return '<div class="tool-page-head"><button class="btn small ghost" id="toolBack">' + YK.icons.back + ' 返回工具</button>' +
      '<div><div class="page-title" style="font-size:21px">' + title + '</div>' +
      (sub ? '<div class="page-desc">' + sub + '</div>' : '') + '</div></div>';
  }

  function renderCompress(presetPath, opts) {
    if (opts && opts.tab) C.tab = opts.tab;
    if (opts && opts.format) C.format = opts.format;
    if (presetPath && presetPath !== C.path) loadFile(presetPath);
    const root = YK.$('#pageRoot');
    const info = C.info;
    let html = toolHead('压缩 · 转换 · 剪切', '无损剪切 / 720P·480P 压缩 / MP4·FLV·M4A 转封装');
    html += '<div class="tool-layout"><div class="col">';
    html += '<div class="card" style="padding:12px"><div class="player-box">';
    if (C.path) {
      html += '<video id="utilVideo" src="' + YK.esc(YK.fileUrl(C.path)) + '" controls preload="metadata"></video>';
    } else {
      html += '<div class="player-placeholder"><div>还没有选择视频文件</div>' +
        '<button class="btn primary" id="pickVideo">选择视频</button></div>';
    }
    html += '</div>';
    if (C.path && info && info.ok) {
      html += '<div class="row wrap" style="margin-top:12px;gap:8px">' +
        '<span class="badge neutral">' + info.displayWidth + '×' + info.displayHeight + '</span>' +
        '<span class="badge neutral">' + YK.fmtDur(info.duration) + '</span>' +
        '<span class="badge neutral">' + YK.fmtBytes(info.size) + '</span>' +
        '<span class="badge neutral">' + YK.esc(info.videoCodec || '') + (info.hasAudio ? ' + ' + YK.esc(info.audioCodec || '') : ' 无音轨') + '</span>' +
        '<span class="grow"></span><button class="btn tiny" id="pickVideo">更换视频</button></div>';
    }
    html += '</div>';
    if (C.busy || C.msg) {
      html += '<div class="card"><div class="row between"><div class="card-title" style="margin:0">处理进度</div>' +
        (C.busy ? '<button class="btn tiny danger" id="cancelJob">取消</button>' : '') + '</div>' +
        '<div class="progress-bar"><i id="utilBar" style="width:' + C.pct + '%"></i></div>' +
        '<div class="result-msg ' + (C.msgType || '') + '" id="utilMsg">' + YK.esc(C.msg || (C.busy ? ('处理中 ' + C.pct + '%') : '')) + '</div>' +
        (C.result && !C.busy ? '<div class="row" style="margin-top:10px"><button class="btn small primary" id="saveResultBtn">保存到…</button>' +
          '<button class="btn small" id="openResultBtn">打开文件夹</button></div>' : '') +
        '</div>';
    }
    html += '</div>';

    // 右侧操作区
    html += '<div class="card"><div class="option-tabs">' +
      [['compress', '压缩'], ['clip', '无损剪切'], ['convert', '格式转换']].map(([k, n]) =>
        '<button class="option-tab' + (C.tab === k ? ' active' : '') + '" data-tab="' + k + '">' + n + '</button>').join('') +
      '</div>';
    if (!C.path) {
      html += '<div class="empty" style="padding:26px 0">请先选择视频文件</div>';
    } else if (C.tab === 'compress') {
      const levels = [
        ['original', '原画', '保持原分辨率 · CRF 20 · 高质量编码'],
        ['balanced', '均衡 · 720P', '最高 720P · 约 2.2 Mbps · 体积约减半'],
        ['small', '最小 · 480P', '最高 480P · 约 0.9 Mbps · 体积最小']
      ];
      html += '<div class="col">' + levels.map(([k, n, d]) =>
        '<div class="size-option' + (C.level === k ? ' active' : '') + '" data-level="' + k + '" style="text-align:left;padding:11px 13px">' +
        '<div style="font-weight:600;font-size:13.5px">' + n + '</div><div class="inline-note">' + d + '</div></div>').join('');
      html += '<label class="row small sub" style="gap:8px;margin-top:4px"><input type="checkbox" id="keepAudio"' + (C.keepAudio ? ' checked' : '') + '> 保留音轨</label>';
      html += '<button class="btn primary" id="runUtil" ' + (C.busy ? 'disabled' : '') + '>开始压缩</button>';
      html += '</div>';
    } else if (C.tab === 'clip') {
      const dur = info ? info.duration : 0;
      const maxLen = Math.max(1, Math.min(C.clipLen, Math.max(1, dur)));
      html += '<div class="col">' +
        '<div class="field"><label>开始时间（秒）</label><input class="input" id="clipStart" type="number" min="0" step="0.1" value="' + C.start.toFixed(1) + '"></div>' +
        '<div class="field"><label>结束时间（秒）· 视频总长 ' + dur.toFixed(1) + 's</label><input class="input" id="clipEnd" type="number" min="0" step="0.1" value="' + (C.end || dur).toFixed(1) + '"></div>' +
        '<div class="row"><button class="btn tiny ghost" id="setStartHere">从当前播放位置设为起点</button></div>' +
        '<div class="inline-note">无损剪切采用流复制，起点会自动对齐到最近的关键帧，不重新编码、速度极快。</div>' +
        '<button class="btn primary" id="runUtil" ' + (C.busy ? 'disabled' : '') + '>剪切片段</button></div>';
    } else {
      const fmts = [['mp4', 'MP4', '重新封装为 MP4，无损'], ['flv', 'FLV', '转封装 FLV，不兼容时自动重编码'], ['m4a', 'M4A', '仅提取音频轨为 AAC']];
      html += '<div class="col">' + fmts.map(([k, n, d]) =>
        '<div class="size-option' + (C.format === k ? ' active' : '') + '" data-format="' + k + '" style="text-align:left;padding:11px 13px">' +
        '<div style="font-weight:600;font-size:13.5px">' + n + '</div><div class="inline-note">' + d + '</div></div>').join('');
      html += '<button class="btn primary" id="runUtil" ' + (C.busy ? 'disabled' : '') + '>开始转换</button></div>';
    }
    html += '</div></div>';
    root.innerHTML = html;
    bindCompress();
  }

  async function loadFile(filePath) {
    C.path = filePath; C.info = null; C.msg = ''; C.result = ''; C.start = 0; C.end = 0;
    if (filePath) {
      try { C.info = await window.api.invoke('media:probe', filePath); } catch (e) { C.info = { ok: false, error: e.message }; }
      if (C.info && C.info.ok) C.end = C.info.duration;
    }
    if (YK.state.page === 'tools' && YK.state.tool === 'compress') renderCompress();
  }

  function bindCompress() {
    YK.$('#toolBack') && (YK.$('#toolBack').onclick = () => YK.closeTool());
    YK.$$('#pickVideo').forEach((b) => b.onclick = async () => {
      const files = await window.api.invoke('dialog:pick', { kind: 'video', title: '选择视频文件' });
      if (files && files.length) loadFile(files[0]);
    });
    YK.$$('[data-tab]').forEach((el) => el.onclick = () => { C.tab = el.getAttribute('data-tab'); renderCompress(); });
    YK.$$('[data-level]').forEach((el) => el.onclick = () => { C.level = el.getAttribute('data-level'); renderCompress(); });
    YK.$$('[data-format]').forEach((el) => el.onclick = () => { C.format = el.getAttribute('data-format'); renderCompress(); });
    YK.$('#keepAudio') && (YK.$('#keepAudio').onchange = (e) => { C.keepAudio = e.target.checked; });
    YK.$('#setStartHere') && (YK.$('#setStartHere').onclick = () => {
      const v = YK.$('#utilVideo');
      if (v) { C.start = Math.max(0, Math.floor(v.currentTime * 10) / 10); renderCompress(); }
    });
    YK.$('#cancelJob') && (YK.$('#cancelJob').onclick = () => { if (C.jobId) YK.cancelJob(C.jobId); });
    YK.$('#saveResultBtn') && (YK.$('#saveResultBtn').onclick = async () => {
      if (!C.result) return;
      const r = await YK.saveFile(C.result, window.api.basename(C.result), false);
      if (r.ok) YK.toast('已保存到 ' + r.path, 'ok');
      else if (!r.canceled) YK.toast(r.error || '保存失败', 'err');
    });
    YK.$('#openResultBtn') && (YK.$('#openResultBtn').onclick = () => { if (C.result) window.api.invoke('shell:showItem', C.result); });
    YK.$('#runUtil') && (YK.$('#runUtil').onclick = runUtil);
  }

  async function runUtil() {
    if (!C.path || C.busy) return;
    let tool = 'compress', params = { input: C.path };
    if (C.tab === 'compress') {
      params.level = C.level; params.keepAudio = C.keepAudio;
    } else if (C.tab === 'clip') {
      const s = Number((YK.$('#clipStart') || {}).value) || 0;
      const e = Number((YK.$('#clipEnd') || {}).value) || 0;
      if (e <= s + 0.05) { YK.toast('结束时间必须大于开始时间', 'err'); return; }
      tool = 'clip'; params.start = s; params.end = Math.min(e, C.info.duration || e);
    } else {
      tool = 'convert'; params.format = C.format;
    }
    C.busy = true; C.pct = 0; C.msg = '准备处理…'; C.msgType = ''; C.result = '';
    renderCompress();
    const p = YK.runJob(tool, params, (pct) => {
      C.pct = pct;
      const bar = YK.$('#utilBar'); if (bar) bar.style.width = pct + '%';
      const m = YK.$('#utilMsg'); if (m) m.textContent = '处理中 ' + pct + '%';
    }, (id) => { C.jobId = id; });
    const r = await p;
    C.busy = false; C.jobId = '';
    if (r.ok) {
      C.pct = 100; C.msg = '处理完成 · ' + r.path; C.msgType = 'ok'; C.result = r.path;
      YK.toast('处理完成，已保存到输出目录', 'ok');
    } else if (r.cancelled) {
      C.msg = '已取消'; C.msgType = 'err';
    } else {
      C.msg = '处理失败：' + (r.error || '未知错误'); C.msgType = 'err';
    }
    if (YK.state.page === 'tools' && YK.state.tool === 'compress') renderCompress();
  }

  YK.toolHub = { render: renderHub, tools: TOOLS };
  YK.toolCompress = {
    render: renderCompress,
    dispose() { if (C.busy && C.jobId) YK.cancelJob(C.jobId); C.busy = false; C.msg = ''; C.result = ''; },
    reset() { C.path = ''; C.info = null; C.msg = ''; C.result = ''; C.busy = false; }
  };
})();