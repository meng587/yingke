/* 公共 UI 工具与状态 */
(function () {
  const YK = window.YK = window.YK || {};
  YK.state = { page: 'parse', tasks: [], settings: {}, history: [], appInfo: {}, tool: null };
  YK.jobs = new Map();

  YK.$ = (sel, root) => (root || document).querySelector(sel);
  YK.$$ = (sel, root) => Array.from((root || document).querySelectorAll(sel));
  YK.esc = (s) => String(s === undefined || s === null ? '' : s)
    .replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;').replace(/'/g, '&#39;');
  YK.uid = (p) => (p || 'j') + Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
  YK.fileUrl = (p) => (window.api && p ? window.api.toFileUrl(p) : '');
  YK.sleep = (ms) => new Promise((r) => setTimeout(r, ms));

  YK.fmtBytes = (n) => {
    n = Number(n) || 0;
    if (n <= 0) return '0 B';
    if (n < 1024) return n + ' B';
    if (n < 1048576) return (n / 1024).toFixed(1) + ' KB';
    if (n < 1073741824) return (n / 1048576).toFixed(1) + ' MB';
    return (n / 1073741824).toFixed(2) + ' GB';
  };
  YK.fmtDur = (sec) => {
    sec = Math.max(0, Math.floor(Number(sec) || 0));
    const h = Math.floor(sec / 3600), m = Math.floor((sec % 3600) / 60), s = sec % 60;
    const p2 = (x) => String(x).padStart(2, '0');
    return h > 0 ? (h + ':' + p2(m) + ':' + p2(s)) : (m + ':' + p2(s));
  };
  YK.fmtDurMs = (ms) => {
    const sec = Math.max(0, Math.floor((Number(ms) || 0) / 1000));
    const m = Math.floor(sec / 60), s = sec % 60;
    return String(m).padStart(2, '0') + ':' + String(s).padStart(2, '0');
  };
  YK.parseTimeText = (txt) => {
    const parts = String(txt || '').trim().split(':').map((x) => Number(x));
    if (parts.some((x) => Number.isNaN(x))) return 0;
    let sec = 0;
    for (const p of parts) sec = sec * 60 + p;
    return sec;
  };
  YK.platformColor = (key) => ({
    douyin: '#FF2C55', xhs: '#FF2442', kuaishou: '#F2681C', bilibili: '#FB7299',
    xigua: '#D9822B', weibo: '#22C55E', youtube: '#FF0033', csdn: '#FC5531', generic: '#FF2C55',
    twitter: '#1D9BF0', tumblr: '#36465D', instagram: '#E1306C', tiktok: '#00A8A8',
    facebook: '#1877F2', vimeo: '#17A3F2', acfun: '#FD4C5D', tencent: '#FF7A00',
    haokan: '#2E6BE6', toutiao: '#F04142', wechat: '#07C160', pipix: '#F04142',
    zhihu: '#0066FF', mgtv: '#FF5F00', youku: '#1A9CFF', iqiyi: '#00BE06',
    sohu: '#F60', ifeng: '#E60012', netease: '#E60012', thepaper: '#D8342A', pear: '#F5B800',
    '51cto': '#E64340', direct: '#6B7280'
  }[key] || '#FF2C55');
  YK.platformLabel = (item) => {
    if (item && item.images && item.images.length > 0 && !(item.videoUrl)) return '图文';
    const map = {
      douyin: '抖音', xhs: '小红书', kuaishou: '快手', bilibili: 'B站', xigua: '西瓜',
      weibo: '微博', youtube: 'YouTube', csdn: 'CSDN 学院', twitter: 'X', tumblr: 'Tumblr',
      instagram: 'Instagram', tiktok: 'TikTok', facebook: 'Facebook', vimeo: 'Vimeo',
      acfun: 'AcFun', tencent: '腾讯视频', haokan: '好看视频', toutiao: '今日头条',
      wechat: '公众号', pipix: '皮皮虾', zhihu: '知乎', mgtv: '芒果TV', youku: '优酷',
      iqiyi: '爱奇艺', sohu: '搜狐视频', ifeng: '凤凰视频', netease: '网易视频',
      thepaper: '澎湃视频', pear: '梨视频', '51cto': '51CTO', direct: '直链'
    };
    return map[item.platform] || item.platformName || '网页';
  };

  let toastTimerSeq = 0;
  YK.toast = (msg, type) => {
    const root = YK.$('#toastRoot');
    if (!root) return;
    const el = document.createElement('div');
    el.className = 'toast ' + (type || '');
    el.textContent = msg;
    root.appendChild(el);
    const id = ++toastTimerSeq;
    setTimeout(() => { try { el.remove(); } catch (e) { /* ignore */ } }, 3200);
  };

  YK.confirm = (title, text, okLabel) => new Promise((resolve) => {
    const root = YK.$('#modalRoot');
    root.innerHTML = '<div class="modal-mask"><div class="modal"><h3>' + YK.esc(title) + '</h3><p>' +
      YK.esc(text || '') + '</p><div class="modal-actions"><button class="btn small" id="mCancel">取消</button>' +
      '<button class="btn small primary" id="mOk">' + YK.esc(okLabel || '确定') + '</button></div></div></div>';
    const close = (v) => { root.innerHTML = ''; resolve(v); };
    YK.$('#mCancel').onclick = () => close(false);
    YK.$('#mOk').onclick = () => close(true);
    YK.$('.modal-mask').onclick = (e) => { if (e.target.classList.contains('modal-mask')) close(false); };
  });

  /** 弹出提示输入（仅一个字段） */
  YK.promptInput = (title, label, defaultValue) => new Promise((resolve) => {
    const root = YK.$('#modalRoot');
    root.innerHTML = '<div class="modal-mask"><div class="modal"><h3>' + YK.esc(title) + '</h3>' +
      '<div class="field"><label>' + YK.esc(label || '') + '</label><input class="input" id="mpInput" value="' +
      YK.esc(defaultValue || '') + '"></div>' +
      '<div class="modal-actions" style="margin-top:16px"><button class="btn small" id="mpCancel">取消</button>' +
      '<button class="btn small primary" id="mpOk">确定</button></div></div></div>';
    const inp = YK.$('#mpInput');
    setTimeout(() => { inp.focus(); inp.select(); }, 30);
    const close = (v) => { root.innerHTML = ''; resolve(v); };
    YK.$('#mpCancel').onclick = () => close(null);
    YK.$('#mpOk').onclick = () => close(inp.value);
    inp.onkeydown = (e) => { if (e.key === 'Enter') close(inp.value); if (e.key === 'Escape') close(null); };
  });

  /** 播放器浮层 */
  YK.playVideo = (filePath, title) => {
    const root = YK.$('#playerRoot');
    const url = YK.fileUrl(filePath);
    root.innerHTML = '<div class="player-mask"><button class="btn small player-close" id="playerClose">关闭</button>' +
      '<div class="player-title">' + YK.esc(title || '') + '</div>' +
      '<video src="' + YK.esc(url) + '" controls autoplay></video></div>';
    const close = () => { root.innerHTML = ''; };
    YK.$('#playerClose').onclick = close;
    YK.$('.player-mask').onclick = (e) => { if (e.target.classList.contains('player-mask')) close(); };
  };

  /** 运行媒体任务（带进度回调），返回 {ok,path,error,cancelled} */
  YK.runJob = async (tool, params, onProgress, onStart) => {
    const jobId = YK.uid('job');
    if (onProgress) YK.jobs.set(jobId, onProgress);
    if (onStart) onStart(jobId);
    try {
      const r = await window.api.invoke('media:run', { tool, jobId, params });
      return Object.assign({ jobId }, r || { ok: false, error: '无响应' });
    } catch (e) {
      return { ok: false, error: e && e.message ? e.message : String(e), jobId };
    } finally {
      YK.jobs.delete(jobId);
    }
  };
  YK.cancelJob = (jobId) => { try { window.api.invoke('job:cancel', jobId); } catch (e) { /* ignore */ } };

  YK.saveFile = async (srcPath, defaultName, asFolder) => {
    return window.api.invoke('dialog:saveFile', { srcPath, defaultName, asFolder });
  };

  YK.icons = {
    back: '<svg viewBox="0 0 24 24"><path d="M15 18l-6-6 6-6"/></svg>',
    play: '<svg viewBox="0 0 24 24"><polygon points="6 4 20 12 6 20 6 4" fill="currentColor" stroke="none"/></svg>',
    pause: '<svg viewBox="0 0 24 24"><rect x="6" y="4" width="4" height="16" rx="1" fill="currentColor" stroke="none"/><rect x="14" y="4" width="4" height="16" rx="1" fill="currentColor" stroke="none"/></svg>',
    download: '<svg viewBox="0 0 24 24"><path d="M12 3v12"/><path d="M7 10l5 5 5-5"/><path d="M4 20h16"/></svg>',
    copy: '<svg viewBox="0 0 24 24"><rect x="9" y="9" width="12" height="12" rx="2"/><path d="M5 15V5a2 2 0 0 1 2-2h10"/></svg>',
    trash: '<svg viewBox="0 0 24 24"><path d="M4 7h16"/><path d="M9 7V4h6v3"/><path d="M6 7l1 13h10l1-13"/></svg>',
    folder: '<svg viewBox="0 0 24 24"><path d="M3 7a2 2 0 0 1 2-2h5l2 2h7a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2z"/></svg>',
    edit: '<svg viewBox="0 0 24 24"><path d="M4 20h4l10-10-4-4L4 16z"/><path d="M14 6l4 4"/></svg>',
    export: '<svg viewBox="0 0 24 24"><path d="M12 15V3"/><path d="M7 8l5-5 5 5"/><path d="M4 20h16"/></svg>',
    plus: '<svg viewBox="0 0 24 24"><path d="M12 5v14"/><path d="M5 12h14"/></svg>',
    paste: '<svg viewBox="0 0 24 24"><rect x="6" y="4" width="12" height="16" rx="2"/><path d="M9 4V3h6v1"/></svg>',
    clear: '<svg viewBox="0 0 24 24"><path d="M6 6l12 12"/><path d="M18 6L6 18"/></svg>',
    check: '<svg viewBox="0 0 24 24"><path d="M5 12l5 5 9-10"/></svg>',
    scissors: '<svg viewBox="0 0 24 24"><circle cx="6" cy="6" r="3"/><circle cx="6" cy="18" r="3"/><path d="M8.1 8.1L20 20"/><path d="M8.1 15.9L20 4"/></svg>',
    link: '<svg viewBox="0 0 24 24"><path d="M10 13a5 5 0 0 0 7 0l3-3a5 5 0 0 0-7-7l-1 1"/><path d="M14 11a5 5 0 0 0-7 0l-3 3a5 5 0 0 0 7 7l1-1"/></svg>'
  };
})();