/* 工具 Hub + 压缩 / 转换 / 无损剪切（对应 ToolView） */
(function () {
  const YK = window.YK;

  /* 工具中心（方案 A 工作台式） */
  const HUB_EDITOR = {
    key: 'editor', icon: 'editor', name: '视频剪辑', en: 'EDITOR',
    desc: '多段剪切、变速、滤镜调色、字幕贴纸、画中画与配乐，草稿自动保存。',
    feats: ['多段剪切', '变速', '滤镜调色', '字幕贴纸', '画中画', '配乐'],
    alias: 'jianji jianpian bianji jj 剪辑 视频剪辑 编辑 editor video edit 变速 滤镜 字幕 贴纸 画中画 配乐'
  };
  const HUB_MINI = [
    { key: 'crop', icon: 'crop', name: '裁剪画幅', desc: '比例预设、自由框选，旋转后自动适配画幅',
      chips: ['比例裁剪', '自由框选', '旋转 90°'], alias: 'caijian cj 裁剪 画幅 旋转 比例 黑边 crop' },
    { key: 'concat', icon: 'concat', name: '拼接合并', desc: '多段视频自由排序，逐段裁剪与静音',
      chips: ['自由排序', '逐段裁剪', '输出规格'], alias: 'pinjie pj 拼接 合并 concat 排序 静音' },
    { key: 'watermark', icon: 'watermark', name: '去水印', desc: '框选水印区域，多种抹除方式可叠加',
      chips: ['多区域', '时间段', '马赛克 / 模糊'], alias: 'qushuiyin qsy 去水印 水印 马赛克 模糊 watermark' },
    { key: 'cover', icon: 'cover', name: '视频封面', desc: '逐帧定位画面，预览并另存高清封面',
      chips: ['逐帧定位', 'PNG / JPG', '另存'], alias: 'fengmian fm 封面 截帧 抽帧 cover' }
  ];
  const HUB_CONVERT = [
    { key: 'compress', opts: { tab: 'compress' }, icon: 'compress', name: '压缩体积', desc: '原画 / 720P / 480P / 目标大小',
      alias: 'yasuo ys 压缩 瘦身 compress 体积 720p 480p' },
    { key: 'compress', opts: { tab: 'convert', format: 'mp4' }, icon: 'remux', name: '转封装', desc: 'MP4 / FLV 无损转换',
      alias: 'zhuanfengzhuang zfz remux 转封装 转换 mp4 flv convert' },
    { key: 'compress', opts: { tab: 'convert', format: 'm4a' }, icon: 'extract', name: '提取音频', desc: '仅导出音轨，M4A / WAV',
      alias: 'tiqyin tqy tiquyinpin 提取音频 音轨 音频 m4a wav extract' }
  ];
  const HUB_BATCH = [
    { key: 'batch', icon: 'batch', name: '批量处理', desc: '多文件排队，可停止与续跑',
      alias: 'piliang pl batch 批量 队列 多文件' },
    { key: 'subtitle', icon: 'subtitle', name: '字幕烧录', desc: 'SRT / ASS 烧进画面，可带入剪辑',
      alias: 'zimu zm subtitle 字幕 烧录 srt ass' },
    { key: 'audio', icon: 'audio', name: '音频增强', desc: '响度标准化 -16 LUFS / 降噪',
      alias: 'yinpin yp audio 音频 响度 降噪 增强' }
  ];
  const HUB_FLAT = [HUB_EDITOR].concat(HUB_MINI, HUB_CONVERT, HUB_BATCH);

  const TOOL_NAME = {
    editor: '视频剪辑', clip: '无损剪切', compress: '压缩体积', compressResume: '压缩续跑',
    convert: '转封装', extractAudio: '提取音频', crop: '裁剪画幅', concat: '拼接合并',
    watermark: '去水印', cover: '视频封面', subtitle: '字幕烧录', audioEnhance: '音频增强'
  };

  const RECENT_KEY = 'yk.recentTools';
  let hubKeyHandler = null;

  const esc = (v) => YK.esc(v == null ? '' : String(v));
  const optsAttr = (it) => esc(JSON.stringify((it && it.opts) || {}));
  const sigOf = (opts) => JSON.stringify(opts || {});
  const searchOf = (it) => [it.name, it.desc || '', (it.chips || []).join(' '), it.alias || '', it.en || ''].join(' ').toLowerCase();

  function readRecent() {
    let raw = [];
    try { raw = JSON.parse(localStorage.getItem(RECENT_KEY) || '[]') || []; } catch (e) { raw = []; }
    const out = [];
    for (const r of raw) {
      if (!r || !r.key) continue;
      const sig = sigOf(r.opts || {});
      const hit = HUB_FLAT.find((it) => it.key === r.key && sigOf(it.opts || {}) === sig);
      if (hit && !out.some((x) => x.key === hit.key && sigOf(x.opts || {}) === sig)) out.push(hit);
    }
    return out.slice(0, 4);
  }

  function pushRecent(item) {
    if (!item || !item.key) return;
    let arr = [];
    try { arr = JSON.parse(localStorage.getItem(RECENT_KEY) || '[]') || []; } catch (e) { arr = []; }
    const sig = sigOf(item.opts || {});
    arr = arr.filter((r) => !(r && r.key === item.key && sigOf(r.opts || {}) === sig));
    arr.unshift({ key: item.key, opts: item.opts || {} });
    try { localStorage.setItem(RECENT_KEY, JSON.stringify(arr.slice(0, 8))); } catch (e) { /* ignore */ }
  }

  function openHubTool(key, opts) {
    pushRecent({ key, opts: opts || {} });
    YK.openTool(key, opts || {});
  }

  function iconEl(key, cls) {
    return '<span class="th-ico' + (cls ? (' ' + cls) : '') + '">' + YK.toolIconSvg(key) + '</span>';
  }

  function listRow(it) {
    return '<button class="th-row" data-tool="' + esc(it.key) + '" data-opts="' + optsAttr(it) + '" data-search="' + esc(searchOf(it)) + '">' +
      iconEl(it.icon, 'th-ico-sm') +
      '<span class="th-row-txt"><span class="th-row-name">' + esc(it.name) + '</span><span class="th-row-desc">' + esc(it.desc) + '</span></span>' +
      '<span class="th-row-arr">›</span></button>';
  }

  function timelineHtml() {
    return '<div class="th-tl" aria-hidden="true">' +
      '<div class="th-tl-play"></div>' +
      '<div class="th-tl-row"><span>视频</span><div class="th-tl-track"><i style="width:34%"></i><i class="soft" style="width:22%"></i><i style="width:28%"></i></div></div>' +
      '<div class="th-tl-row"><span>字幕</span><div class="th-tl-track"><i class="line" style="width:18%"></i><i style="width:12%;opacity:.65"></i><i class="line" style="width:24%"></i></div></div>' +
      '<div class="th-tl-row"><span>配乐</span><div class="th-tl-track"><i class="soft" style="width:72%"></i></div></div>' +
      '<div class="th-tl-row"><span>画中画</span><div class="th-tl-track"><i style="width:24%;margin-left:30%"></i></div></div>' +
      '</div>';
  }

  function renderHub() {
    const root = YK.$('#pageRoot');
    if (!root) return;
    const recent = readRecent();
    const recentChips = recent.length
      ? recent.map((it) => '<button class="th-rchip" data-tool="' + esc(it.key) + '" data-opts="' + optsAttr(it) + '">' +
        esc(it.name) + '</button>').join('')
      : '<span class="th-recent-empty">暂无最近使用</span>';

    const editorSearch = searchOf(HUB_EDITOR);
    let html = '<div class="page-head th-head"><div><h1 class="page-title">影音工具</h1>' +
      '<div class="page-desc">剪辑、压缩、字幕与音频，一处完成</div></div>' +
      '<div class="page-actions"><button class="btn small" id="thOpenOut">' + YK.icons.folder + ' 打开输出目录</button></div></div>';

    html += '<div class="th-hero">' +
      '<div class="th-search"><span class="th-search-ico"><svg viewBox="0 0 24 24"><circle cx="11" cy="11" r="7"/><path d="M20 20l-4-4"/></svg></span>' +
      '<input class="th-search-input" id="toolSearch" placeholder="搜索工具、格式或用途，如：压缩 / 字幕 / 封面" autocomplete="off">' +
      '<span class="th-kbd">' + YK.modKey() + ' K</span></div>' +
      '<div class="th-drop">' +
      '<span class="th-drop-ico"><svg viewBox="0 0 24 24"><path d="M12 16V4"/><path d="M7 9l5-5 5 5"/><path d="M4 20h16"/></svg></span>' +
      '<span class="th-drop-txt">把视频拖到这里<small>自动推荐压缩 / 剪辑 / 封面 / 字幕</small></span>' +
      '<button class="btn primary small" id="thPickVideo">选择视频</button>' +
      '</div></div>';

    html += '<div class="th-quick" id="thQuick">' +
      '<div class="th-recent-tools"><span class="th-lbl">最近使用</span>' + recentChips + '</div>' +
      '<div class="th-last" id="thLast"><span class="th-lbl">最近处理</span><span class="th-recent-empty">读取中…</span></div>' +
      '</div>';

    html += '<div class="th-empty hidden" id="toolEmpty"><div class="th-empty-ico">⌕</div>' +
      '<div class="th-empty-title">没有找到匹配的工具</div>' +
      '<div class="th-empty-sub">试试「压缩 / 字幕 / 封面 / 音频」或拼音首字母</div></div>';

    html += '<div class="th-bento" id="thBento">';

    /* 左栏：创作编辑 */
    html += '<section class="th-left" id="thLeft">' +
      '<div class="th-sec-head"><h2>创作编辑</h2><span>从素材到成片</span><i></i></div>' +
      '<button class="th-editor" data-tool="editor" data-opts="{}" data-search="' + esc(editorSearch) + '">' +
      '<div class="th-ed-top"><span class="th-ed-badge"><i></i>主推工具</span><span class="th-ed-tag">EDITOR</span></div>' +
      timelineHtml() +
      '<div class="th-ed-body">' +
      '<div class="th-ed-title">' + iconEl('editor', 'th-ed-ico') + '<h3>视频剪辑</h3></div>' +
      '<div class="th-ed-desc">' + esc(HUB_EDITOR.desc) + '</div>' +
      '</div>' +
      '<div class="th-ed-foot"><div class="th-ed-pills">' + HUB_EDITOR.feats.map((f) => '<span class="th-pill">' + esc(f) + '</span>').join('') + '</div>' +
      '<span class="th-ed-go">开始剪辑 →</span></div>' +
      '</button>' +
      '<div class="th-mini-grid" id="thMini">' +
      HUB_MINI.map((it) => '<button class="card th-mini" data-tool="' + esc(it.key) + '" data-opts="{}" data-search="' + esc(searchOf(it)) + '">' +
        iconEl(it.icon) +
        '<span class="th-mini-txt"><span class="th-mini-name">' + esc(it.name) + '</span>' +
        '<span class="th-mini-desc">' + esc(it.desc) + '</span>' +
        '<span class="th-chips">' + it.chips.map((c) => '<span>' + esc(c) + '</span>').join('') + '</span></span>' +
        '<span class="th-go">打开 ›</span></button>').join('') +
      '</div></section>';

    /* 右栏：压缩与转换 / 批量与音频 */
    html += '<aside class="th-right">' +
      '<div class="th-group" data-th-group>' +
      '<div class="th-sec-head"><h2>压缩与转换</h2><span>输出成片</span><i></i></div>' +
      '<div class="card th-list">' + HUB_CONVERT.map(listRow).join('') + '</div>' +
      '</div>' +
      '<div class="th-group" data-th-group>' +
      '<div class="th-sec-head"><h2>批量与音频</h2><span>批量任务与声音处理</span><i></i></div>' +
      '<div class="card th-list">' + HUB_BATCH.map(listRow).join('') + '</div>' +
      '</div></aside>';

    html += '</div>';

    html += '<div class="th-tip"><div>处理结果默认保存到本机「输出目录」 · 可在 <b>我的 → 存储</b> 中查看或清理</div>' +
      '<button class="th-tip-link" id="thManageRecent">管理最近处理 →</button></div>';

    root.innerHTML = html;

    /* 打开工具卡片 / 最近使用 / 推荐弹层统一记录最近使用 */
    YK.$$('#pageRoot [data-tool]').forEach((el) => {
      el.onclick = () => {
        let opts = {};
        try { opts = JSON.parse(el.getAttribute('data-opts') || '{}'); } catch (e) { opts = {}; }
        openHubTool(el.getAttribute('data-tool'), opts);
      };
    });

    const search = YK.$('#toolSearch');
    const applyFilter = () => {
      const q = (search ? search.value : '').trim().toLowerCase();
      const quick = YK.$('#thQuick');
      if (quick) quick.style.display = q ? 'none' : '';
      let any = false;
      YK.$$('#thBento [data-search]').forEach((el) => {
        const hit = !q || (el.getAttribute('data-search') || '').indexOf(q) >= 0;
        el.classList.toggle('hidden', !hit);
        if (hit) any = true;
      });
      const mini = YK.$('#thMini');
      if (mini) mini.classList.toggle('hidden', !mini.querySelector('.th-mini:not(.hidden)'));
      YK.$$('#thBento [data-th-group]').forEach((g) => {
        g.classList.toggle('hidden', !g.querySelector('[data-search]:not(.hidden)'));
      });
      const left = YK.$('#thLeft');
      if (left) left.classList.toggle('hidden', !left.querySelector('[data-search]:not(.hidden)'));
      const bento = YK.$('#thBento');
      if (bento) bento.classList.toggle('hidden', !any);
      const empty = YK.$('#toolEmpty');
      if (empty) empty.classList.toggle('hidden', any || !q);
    };
    if (search) search.oninput = applyFilter;

    const pickBtn = YK.$('#thPickVideo');
    if (pickBtn) pickBtn.onclick = async () => {
      const files = await window.api.invoke('dialog:pick', { kind: 'video', title: '选择视频' });
      if (files && files.length) recommendVideo(files[0], window.api.basename(files[0]));
    };

    const manage = YK.$('#thManageRecent');
    if (manage) manage.onclick = () => YK.navigate('mine');

    /* ⌘K / Ctrl+K 聚焦搜索 */
    if (hubKeyHandler) document.removeEventListener('keydown', hubKeyHandler);
    hubKeyHandler = (e) => {
      if (!(e.metaKey || e.ctrlKey) || String(e.key || '').toLowerCase() !== 'k') return;
      const inp = YK.$('#toolSearch');
      if (!inp) return;
      e.preventDefault();
      inp.focus();
      if (inp.select) inp.select();
    };
    document.addEventListener('keydown', hubKeyHandler);

    hydrateHub();
  }

  async function hydrateHub() {
    const root = YK.$('#pageRoot');
    const box = YK.$('#thLast');
    if (!root || !box) return;

    /* 打开输出目录 */
    let outDir = (YK.state.appInfo && YK.state.appInfo.outputDir) || (YK.state.settings && YK.state.settings.outputDir) || '';
    if (!outDir) {
      try {
        const info = await window.api.invoke('app:info');
        if (info) { YK.state.appInfo = Object.assign({}, YK.state.appInfo || {}, info); outDir = info.outputDir || ''; }
      } catch (e) { /* ignore */ }
    }
    const outBtn = YK.$('#thOpenOut');
    if (outBtn && document.body.contains(outBtn)) {
      outBtn.onclick = async () => {
        if (!outDir) { YK.toast('尚未配置输出目录', 'err'); return; }
        const r = await window.api.invoke('shell:openPath', outDir);
        if (r) YK.toast('无法打开输出目录', 'err');
      };
    }

    /* 最近处理（来自导出台账） */
    let exps = [];
    try { exps = (await window.api.invoke('exports:list')) || []; } catch (e) { exps = []; }
    if (!YK.$('#thLast') || !document.body.contains(YK.$('#thLast'))) return;
    const target = YK.$('#thLast');
    const last = Array.isArray(exps) ? exps[0] : null;
    if (!last) {
      target.innerHTML = '<span class="th-lbl">最近处理</span><span class="th-recent-empty">暂无处理记录</span>';
      return;
    }
    const fname = last.name || window.api.basename(last.path || '');
    const toolName = TOOL_NAME[last.tool] || last.tool || '影音处理';
    target.innerHTML = '<span class="th-lbl">最近处理</span>' +
      '<span class="th-last-name" title="' + esc(last.path || '') + '">' + esc(fname) + '</span>' +
      '<span class="th-last-meta">· ' + esc(toolName) + ' · ' + esc(YK.fmtWhen(last.at)) + '</span>' +
      '<button class="th-linkbtn" id="thLastOpen">打开</button>' +
      '<button class="th-linkbtn" id="thLastReveal">文件夹</button>';
    const bOpen = YK.$('#thLastOpen');
    if (bOpen) bOpen.onclick = async () => {
      const r = await window.api.invoke('exports:open', last.path);
      if (!r || !r.ok) YK.toast('打开失败，文件可能已被移动', 'err');
    };
    const bReveal = YK.$('#thLastReveal');
    if (bReveal) bReveal.onclick = () => window.api.invoke('exports:reveal', last.path);
  }

  /** 拖入 / 选择视频后的快捷推荐弹层 */
  function recommendVideo(filePath, name) {
    if (!filePath) return;
    const root = YK.$('#modalRoot');
    if (!root) return;
    const fname = name || window.api.basename(filePath);
    const choices = [
      { key: 'editor', icon: 'editor', name: '视频剪辑', desc: '剪切、变速、滤镜、字幕与配乐' },
      { key: 'compress', icon: 'compress', name: '压缩体积', desc: '720P / 480P / 按目标大小压缩', opts: { tab: 'compress' } },
      { key: 'cover', icon: 'cover', name: '视频封面', desc: '逐帧定位并保存高清封面' },
      { key: 'subtitle', icon: 'subtitle', name: '字幕烧录', desc: '导入 SRT / ASS 烧进画面' }
    ];
    root.innerHTML = '<div class="modal-mask"><div class="modal th-rec-modal">' +
      '<h3>选择处理方式</h3>' +
      '<div class="th-rec-file">' + esc(fname) + '</div>' +
      '<div class="th-rec-grid">' +
      choices.map((c) => '<button class="th-rec-btn" data-th-rec="' + c.key + '" data-opts="' + optsAttr(c) + '">' +
        iconEl(c.icon) + '<span class="th-rec-txt"><b>' + esc(c.name) + '</b><small>' + esc(c.desc) + '</small></span>' +
        '<span class="th-row-arr">›</span></button>').join('') +
      '</div>' +
      '<div class="modal-actions"><button class="btn small" id="mCancel">取消</button></div></div></div>';
    const close = () => { root.innerHTML = ''; };
    YK.$('#mCancel').onclick = close;
    const mask = YK.$('.modal-mask', root);
    if (mask) mask.onclick = (e) => { if (e.target.classList.contains('modal-mask')) close(); };
    YK.$$('[data-th-rec]', root).forEach((btn) => {
      btn.onclick = () => {
        let opts = {};
        try { opts = JSON.parse(btn.getAttribute('data-opts') || '{}'); } catch (e) { opts = {}; }
        opts.presetPath = filePath;
        const key = btn.getAttribute('data-th-rec');
        close();
        openHubTool(key, opts);
      };
    });
  }


  /* ================= 压缩 / 转换 / 剪切 ================= */
  const C = {
    path: '', info: null, tab: 'compress', curTime: 0,
    start: 0, end: 0, clipLen: 60,
    level: 'balanced', keepAudio: true, hevc: false, targetMb: 30, format: 'mp4',
    busy: false, jobId: '', pct: 0, msg: '', msgType: '', result: ''
  };

  function toolHead(title, sub, opts) {
    opts = opts || {};
    return YK.toolHead({
      group: '压缩与转换', icon: 'compress', badge: opts.badge || '压缩 / 剪切 / 转换',
      title: title, sub: sub, actions: opts.actions || ''
    });
  }
  function isAudioOut(p) { return /\.(m4a|wav|mp3|aac|flac|ogg)$/i.test(String(p || '')); }
  function resultTitleOf() {
    if (C.tab === 'clip') return '剪切片段';
    if (C.tab === 'convert') return (C.format === 'm4a' || C.format === 'wav') ? '提取音频' : '转封装成片';
    return '压缩成片';
  }

  function estimateCompress(info, level, targetMb) {
    if (!info || !info.ok) return { bytes: 0, sec: 0 };
    const dur = Number(info.duration) || 0;
    let bytes;
    if (level === 'target') bytes = Math.round(Math.min(2048, Math.max(1, Number(targetMb) || 30)) * 1024 * 1024);
    else if (level === 'original') bytes = Math.round((Number(info.bitrate) || 0) * dur / 8 * 0.92);
    else if (level === 'small') bytes = Math.round((900000 + 96000) * dur / 8);
    else bytes = Math.round((2200000 + 128000) * dur / 8);
    const speed = level === 'small' ? 5.5 : (level === 'balanced' ? 4.2 : (level === 'target' ? 4.2 : 1.8));
    return { bytes, sec: dur > 0 ? Math.max(3, Math.round(dur / speed)) : 0 };
  }

  function renderCompress(presetPath, opts) {
    if (opts && opts.tab) C.tab = opts.tab;
    if (opts && opts.format) C.format = opts.format;
    if (presetPath && presetPath !== C.path) loadFile(presetPath);
    const root = YK.$('#pageRoot');
    const info = C.info;
    if (!C.path) {
      const html0 = toolHead('压缩 · 转换 · 剪切', '无损剪切 / 720P·480P·按目标大小压缩（H.265 优先）/ MP4·FLV·M4A·WAV 转换', { badge: '压缩 / 剪切 / 转换' });
      root.innerHTML = html0 + YK.toolEmpty({
        icon: 'compress', title: '选择一个视频开始处理',
        desc: '无损剪切、压缩体积、转封装与提取音频，都在同一页完成。',
        feats: ['原画 / 720P / 480P / 目标大小', '无损剪切', 'MP4 / FLV 转封装', 'M4A / WAV 提取音频'],
        btnId: 'pickVideo'
      });
      bindCompress();
      return;
    }
    const fname = window.api.basename(C.path);
    const curTitle = C.tab === 'clip' ? '无损剪切' : (C.tab === 'convert' ? (C.format === 'm4a' || C.format === 'wav' ? '提取音频' : '格式转换') : '压缩体积');
    const curBadge = C.tab === 'clip' ? '无损剪切' : (C.tab === 'convert' ? (C.format === 'm4a' || C.format === 'wav' ? '提取音频' : '转封装') : '压缩体积');
    let html = toolHead(curTitle, '<span class="mono" title="' + YK.esc(C.path) + '">' + YK.esc(fname) + '</span>', {
      badge: curBadge,
      actions: '<button class="btn small" id="pickVideoHead"' + (C.busy ? ' disabled' : '') + '>更换视频</button>'
    });
    const resAudio = isAudioOut(C.result);
    const resHtml = (!C.busy && C.result) ? YK.toolResult({
      path: C.result, kind: resAudio ? 'audio' : 'video', title: resultTitleOf(),
      actions: resAudio ? ['save', 'reveal', 'play', 'compare'] : ['save', 'reveal', 'play', 'edit', 'compare'],
      compareLabel: '播放原片'
    }) : '';
    html += '<div id="utilResSlot">' + resHtml + '</div>';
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
        '</div>';
    }
    html += '</div>';
    if (C.busy || (C.msg && !C.result)) {
      html += '<div class="card"><div class="row between"><div class="card-title" style="margin:0">处理进度</div>' +
        (C.busy ? '<button class="btn tiny danger" id="cancelJob">取消</button>' : '') + '</div>' +
        '<div class="progress-bar"><i id="utilBar" style="width:' + C.pct + '%"></i></div>' +
        '<div class="result-msg ' + (C.msgType || '') + '" id="utilMsg">' + YK.esc(C.msg || (C.busy ? ('处理中 ' + C.pct + '%') : '')) + '</div>' +
        '</div>';
    }
    html += '</div>';

    // 右侧操作区（方案 B：深墨分段胶囊 + 纸白参数卡 + 大号预估）
    const tabs = [['compress', '压缩'], ['clip', '无损剪切'], ['convert', '格式转换']];
    html += '<div class="card tb-panel"><div class="tb-seg tb-seg-3">' +
      tabs.map(([k, n]) => '<button class="tb-seg-btn' + (C.tab === k ? ' active' : '') + '" data-tab="' + k + '"' + (C.busy ? ' disabled' : '') + '>' + n + '</button>').join('') +
      '</div>';
    if (!C.path) {
      html += '<div class="empty" style="padding:36px 0">请先选择视频文件</div>';
    } else if (C.tab === 'compress') {
      const levels = [
        ['original', '原画', '保持原分辨率 · CRF 20 · 高质量编码'],
        ['balanced', '均衡 · 720P', '最高 720P · 约 2.2 Mbps · 体积约减半'],
        ['small', '最小 · 480P', '最高 480P · 约 0.9 Mbps · 体积最小'],
        ['target', '按目标大小', '指定输出 MB，自动折算码率并压低分辨率档']
      ];
      html += '<div class="tb-sec-title">压缩目标</div>' +
        '<div class="tb-opt-grid">' + levels.map(([k, n, d]) =>
          '<button class="tb-opt' + (C.level === k ? ' active' : '') + '" data-level="' + k + '"' + (C.busy ? ' disabled' : '') + '>' +
          '<div class="tb-opt-name">' + n + '</div><div class="tb-opt-desc">' + d + '</div></button>').join('') + '</div>';
      if (C.level === 'target') {
        html += '<div class="field" style="margin-top:10px"><label>目标体积（MB，1–2048）</label>' +
          '<input class="input" id="targetMb" type="number" min="1" max="2048" step="1" value="' + (Number(C.targetMb) || 30) + '"' + (C.busy ? ' disabled' : '') + '></div>';
      }
      const est = estimateCompress(info, C.level, C.targetMb);
      const srcSize = (info && info.size) || 0;
      const savePct = srcSize > 0 ? Math.round((1 - est.bytes / srcSize) * 100) : 0;
      html += '<div class="tb-est" id="targetEst">' +
        '<div class="tb-est-k">OUTPUT ESTIMATE</div>' +
        '<div class="tb-est-row"><div class="tb-est-big">≈ ' + YK.fmtBytes(est.bytes) + '</div>' +
        '<span class="tb-est-pill">' + (savePct > 0 ? ('节省 ' + savePct + '%') : '预计体积') + '</span></div>' +
        '<div class="tb-est-sub">原文件 ' + YK.fmtBytes(srcSize) + ' · 预计耗时约 ' + YK.fmtDur(est.sec) + '</div></div>';
      html += '<div class="tb-sec-title">更多选项</div>' +
        '<div class="tb-checks">' +
        '<label class="tb-check"><input type="checkbox" id="keepAudio"' + (C.keepAudio ? ' checked' : '') + (C.busy ? ' disabled' : '') + '><span>保留原声</span></label>' +
        '<label class="tb-check"><input type="checkbox" id="codecHevc"' + (C.hevc ? ' checked' : '') + (C.busy ? ' disabled' : '') + '><span>H.265 优先</span></label>' +
        '</div>' +
        '<div class="tb-hint">H.265 在硬件不可用时会自动回退 H.264；取消保留原声将移除音轨。</div>' +
        '<button class="btn primary tb-run" id="runUtil" ' + (C.busy ? 'disabled' : '') + '>开始压缩</button>';
    } else if (C.tab === 'clip') {
      const dur = info ? info.duration : 0;
      html += '<div class="tb-sec-title">剪取范围</div>' +
        '<div class="tb-kv"><div class="field"><label>开始时间（秒）</label><input class="input" id="clipStart" type="number" min="0" step="0.1" value="' + C.start.toFixed(1) + '"' + (C.busy ? ' disabled' : '') + '></div>' +
        '<div class="field"><label>结束时间（秒）· 总长 ' + dur.toFixed(1) + 's</label><input class="input" id="clipEnd" type="number" min="0" step="0.1" value="' + (C.end || dur).toFixed(1) + '"' + (C.busy ? ' disabled' : '') + '></div></div>' +
        '<div class="row" style="margin-top:8px"><button class="btn tiny" id="setStartHere"' + (C.busy ? ' disabled' : '') + '>从当前播放位置设为起点</button></div>' +
        '<div class="tb-hint">无损剪切采用流复制，起点自动对齐最近关键帧，不重新编码、速度极快。</div>' +
        '<button class="btn primary tb-run" id="runUtil" ' + (C.busy ? 'disabled' : '') + '>剪切片段</button>';
    } else {
      const fmts = [['mp4', 'MP4', '重新封装为 MP4，无损'], ['flv', 'FLV', '转封装 FLV，不兼容自动重编码'], ['m4a', 'M4A', '仅提取音频轨为 AAC'], ['wav', 'WAV', '仅提取音频轨为 PCM 无损']];
      const fmt = fmts.find((x) => x[0] === C.format) || fmts[0];
      html += '<div class="tb-sec-title">输出格式</div>' +
        '<div class="tb-seg tb-seg-4">' + fmts.map(([k, n]) =>
          '<button class="tb-seg-btn' + (C.format === k ? ' active' : '') + '" data-format="' + k + '"' + (C.busy ? ' disabled' : '') + '>' + n + '</button>').join('') + '</div>' +
        '<div class="tb-kv-list" style="margin-top:14px">' +
        '<div><span>输出文件</span><b>' + fmt[1] + '</b></div>' +
        '<div><span>封装方式</span><b>' + (C.format === 'mp4' || C.format === 'flv' ? '流复制优先，必要时重编码' : '仅处理音轨') + '</b></div>' +
        '<div><span>画面规格</span><b>' + (C.format === 'm4a' || C.format === 'wav' ? '不输出画面' : ((info && info.displayWidth) ? info.displayWidth + '×' + info.displayHeight : '与原视频一致')) + '</b></div>' +
        '<div><span>音轨规格</span><b>' + (C.format === 'wav' ? 'PCM 16-bit 无损' : (C.format === 'mp4' ? 'AAC 原码率复制' : 'AAC 128kbps')) + '</b></div></div>' +
        '<div class="tb-hint mint">✓ ' + fmt[2] + '</div>' +
        '<button class="btn primary tb-run" id="runUtil" ' + (C.busy ? 'disabled' : '') + '>开始转换</button>';
    }
    html += '</div></div>';
    root.innerHTML = html;
    bindCompress();
    if (resHtml) YK.bindToolResult(YK.$('#utilResSlot'), {
      path: C.result, title: resultTitleOf(), original: C.path, kind: isAudioOut(C.result) ? 'audio' : 'video'
    });
  }
  function invalidateResult() {
    if (!C.result && !C.msg) return;
    C.result = ''; C.msg = ''; C.msgType = '';
    const slot = YK.$('#utilResSlot'); if (slot) slot.innerHTML = '';
  }

  async function loadFile(filePath) {
    C.path = filePath; C.info = null; C.msg = ''; C.result = ''; C.start = 0; C.end = 0; C.curTime = 0;
    if (filePath) {
      try { C.info = await window.api.invoke('media:probe', filePath); } catch (e) { C.info = { ok: false, error: e.message }; }
      if (C.info && C.info.ok) C.end = C.info.duration;
    }
    if (YK.state.page === 'tools' && YK.state.tool === 'compress') renderCompress();
  }

  function bindCompress() {
    YK.$('#toolBack') && (YK.$('#toolBack').onclick = () => YK.closeTool());
    const pick = async () => {
      if (C.busy) { YK.toast('请等待处理完成或取消', 'err'); return; }
      const files = await window.api.invoke('dialog:pick', { kind: 'video', title: '选择视频文件' });
      if (files && files.length) loadFile(files[0]);
    };
    YK.$$('#pickVideo').forEach((b) => b.onclick = pick);
    YK.$('#pickVideoHead') && (YK.$('#pickVideoHead').onclick = pick);
    const v = YK.$('#utilVideo');
    if (v) {
      v.ontimeupdate = () => { C.curTime = v.currentTime || 0; };
      v.onseeked = () => { C.curTime = v.currentTime || 0; };
      if (C.curTime > 0.01) {
        v.onloadedmetadata = () => { try { v.currentTime = Math.min(C.curTime, (C.info && C.info.duration) || 0); } catch (e) { /* ignore */ } };
      }
    }
    YK.$$('[data-tab]').forEach((el) => el.onclick = () => { if (C.busy) return; C.tab = el.getAttribute('data-tab'); invalidateResult(); renderCompress(); });
    YK.$$('[data-level]').forEach((el) => el.onclick = () => { if (C.busy) return; C.level = el.getAttribute('data-level'); invalidateResult(); renderCompress(); });
    YK.$$('[data-format]').forEach((el) => el.onclick = () => { if (C.busy) return; C.format = el.getAttribute('data-format'); invalidateResult(); renderCompress(); });
    YK.$('#keepAudio') && (YK.$('#keepAudio').onchange = (e) => { if (C.busy) return; C.keepAudio = e.target.checked; invalidateResult(); });
    YK.$('#codecHevc') && (YK.$('#codecHevc').onchange = (e) => { if (C.busy) return; C.hevc = e.target.checked; invalidateResult(); });
    YK.$('#clipStart') && (YK.$('#clipStart').oninput = (e) => { if (C.busy) return; C.start = Math.max(0, Number(e.target.value) || 0); invalidateResult(); });
    YK.$('#clipEnd') && (YK.$('#clipEnd').oninput = (e) => { if (C.busy) return; C.end = Math.max(0, Number(e.target.value) || 0); invalidateResult(); });
    YK.$('#targetMb') && (YK.$('#targetMb').oninput = (e) => {
      if (C.busy) return;
      C.targetMb = Math.min(2048, Math.max(1, Number(e.target.value) || 30)); invalidateResult();
      if (C.level === 'target' && C.info && C.info.ok) {
        const est = estimateCompress(C.info, 'target', C.targetMb);
        const box = YK.$('#targetEst');
        const srcSize = C.info.size || 0;
        const savePct = srcSize > 0 ? Math.round((1 - est.bytes / srcSize) * 100) : 0;
        if (box) box.innerHTML = '<div class="tb-est-k">OUTPUT ESTIMATE</div>' +
          '<div class="tb-est-row"><div class="tb-est-big">≈ ' + YK.fmtBytes(est.bytes) + '</div>' +
          '<span class="tb-est-pill">' + (savePct > 0 ? ('节省 ' + savePct + '%') : '预计体积') + '</span></div>' +
          '<div class="tb-est-sub">原文件 ' + YK.fmtBytes(srcSize) + ' · 预计耗时约 ' + YK.fmtDur(est.sec) + '</div>';
      }
    });
    YK.$('#setStartHere') && (YK.$('#setStartHere').onclick = () => {
      if (C.busy) return;
      const v = YK.$('#utilVideo');
      if (v) { C.start = Math.max(0, Math.floor(v.currentTime * 10) / 10); invalidateResult(); renderCompress(); }
    });
    YK.$('#cancelJob') && (YK.$('#cancelJob').onclick = () => { if (C.jobId) YK.cancelJob(C.jobId); });
    YK.$('#runUtil') && (YK.$('#runUtil').onclick = runUtil);
  }

  async function runUtil() {
    if (!C.path || C.busy) return;
    let tool = 'compress', params = { input: C.path };
    if (C.tab === 'compress') {
      params.level = C.level; params.keepAudio = C.keepAudio; params.hevc = C.hevc;
      if (C.level === 'target') {
        const mb = Number((YK.$('#targetMb') || {}).value) || C.targetMb || 30;
        if (!(mb >= 1 && mb <= 2048)) { YK.toast('目标体积需在 1–2048 MB 之间', 'err'); return; }
        if (!(C.info && C.info.duration > 0)) { YK.toast('无法读取视频时长，不能按目标大小压缩', 'err'); return; }
        C.targetMb = mb; params.targetMb = mb;
      }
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

  YK.toolHub = { render: renderHub, recommendVideo: recommendVideo, tools: HUB_FLAT };
  YK.toolCompress = {
    render: renderCompress,
    dispose() { if (C.busy && C.jobId) YK.cancelJob(C.jobId); C.busy = false; C.msg = ''; C.result = ''; },
    reset() { C.path = ''; C.info = null; C.msg = ''; C.result = ''; C.busy = false; }
  };
})();