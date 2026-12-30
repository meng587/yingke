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
  YK.isMac = () => (YK.state.appInfo && YK.state.appInfo.platform) === 'darwin';
  YK.modKey = () => (YK.isMac() ? '⌘' : 'Ctrl');
  YK.desktopLabel = () => {
    const p = YK.state.appInfo && YK.state.appInfo.platform;
    if (p === 'darwin') return 'macOS 桌面版';
    if (p === 'win32') return 'Windows 桌面版';
    return '桌面版';
  };
  YK.applyPlatformLabels = () => {
    const sub = YK.$('.brand-sub');
    if (sub) sub.textContent = YK.isMac() ? 'YINGKE · MACOS' : 'YINGKE · WINDOWS';
    const ver = YK.$('.side-ver');
    if (ver) ver.textContent = 'v' + ((YK.state.appInfo && YK.state.appInfo.version) || '1.0.28') + ' · ' + YK.desktopLabel();
  };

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
  /** 短视频时长（<60s 保留一位小数，否则 mm:ss） */
  YK.fmtShortDur = (sec) => {
    const d = Math.max(0, Number(sec) || 0);
    if (d < 60) return (Math.round(d * 10) / 10).toFixed(1) + 's';
    return YK.fmtDur(d);
  };
  /** 固定以 MB 显示（更新下载大小等场景） */
  YK.fmtMB = (n) => (Number(n || 0) / 1048576).toFixed(1) + ' MB';
  YK.fmtSpeed = (bps) => {
    bps = Number(bps) || 0;
    if (bps >= 1048576) return (bps / 1048576).toFixed(1) + ' MB/s';
    if (bps >= 1024) return (bps / 1024).toFixed(0) + ' KB/s';
    return Math.max(0, Math.round(bps)) + ' B/s';
  };
  /** 毫秒 → mm:ss.d（padMin=true 时分钟补零，用于字幕播放时间/条目起始时间） */
  YK.fmtClockMs = (ms, padMin) => {
    const v = Math.max(0, Math.round(Number(ms) || 0));
    const p2 = (n) => String(n).padStart(2, '0');
    const mm = padMin ? p2(Math.floor(v / 60000)) : String(Math.floor(v / 60000));
    return mm + ':' + p2(Math.floor(v / 1000) % 60) + '.' + Math.floor((v % 1000) / 100);
  };
  /** 时间戳 → 相对时间（刚刚 / 5 分钟前 / 昨天 14:03） */
  YK.fmtWhen = (ts) => {
    const t = Number(ts) || 0;
    if (!t) return '—';
    const diff = Date.now() - t;
    if (diff < 0) return '刚刚';
    if (diff < 60000) return '刚刚';
    if (diff < 3600000) return Math.floor(diff / 60000) + ' 分钟前';
    const d = new Date(t);
    const p2 = (x) => String(x).padStart(2, '0');
    const hm = p2(d.getHours()) + ':' + p2(d.getMinutes());
    const today = new Date();
    if (d.toDateString() === today.toDateString()) return '今天 ' + hm;
    const y = new Date(today.getTime() - 86400000);
    if (d.toDateString() === y.toDateString()) return '昨天 ' + hm;
    return (d.getMonth() + 1) + '-' + p2(d.getDate()) + ' ' + hm;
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
    '51cto': '#E64340', wenku: '#2B6DE5', doc88: '#F26B1D', direct: '#6B7280'
  }[key] || '#FF2C55');
  YK.platformLabel = (item) => {
    if (item && item.platform === 'wenku') return '百度文库';
    if (item && item.platform === 'doc88') return '道客巴巴';
    if (item && item.images && item.images.length > 0 && !(item.videoUrl)) return '图文';
    const map = {
      douyin: '抖音', xhs: '小红书', kuaishou: '快手', bilibili: 'B站', xigua: '西瓜',
      weibo: '微博', youtube: 'YouTube', csdn: 'CSDN 学院', twitter: 'X', tumblr: 'Tumblr',
      instagram: 'Instagram', tiktok: 'TikTok', facebook: 'Facebook', vimeo: 'Vimeo',
      acfun: 'AcFun', tencent: '腾讯视频', haokan: '好看视频', toutiao: '今日头条',
      wechat: '公众号', pipix: '皮皮虾', zhihu: '知乎', mgtv: '芒果TV', youku: '优酷',
      iqiyi: '爱奇艺', sohu: '搜狐视频', ifeng: '凤凰视频', netease: '网易视频',
      thepaper: '澎湃视频', pear: '梨视频', '51cto': '51CTO', wenku: '百度文库', doc88: '道客巴巴', direct: '直链'
    };
    return map[item.platform] || item.platformName || '网页';
  };

  let toastTimerSeq = 0;
  YK.toast = (msg, type) => {
    const root = YK.$('#toastRoot');
    if (!root) return;
    const text = String(msg == null ? '' : msg);
    // 相同文案正在显示时不重复堆叠
    for (let i = 0; i < root.children.length; i++) {
      const c = root.children[i];
      if (c.textContent === text) return;
    }
    while (root.children.length >= 3) root.removeChild(root.firstElementChild);
    const el = document.createElement('div');
    el.className = 'toast ' + (type || '');
    el.textContent = text;
    root.appendChild(el);
    ++toastTimerSeq;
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

  /** 复制文本到剪贴板（统一走主进程，桌面双端一致） */
  YK.copyText = async (text, okMsg) => {
    const s = String(text == null ? '' : text);
    if (!s) { YK.toast('没有可复制的内容', 'err'); return false; }
    try {
      await window.api.invoke('clip:write', s);
      if (okMsg) YK.toast(okMsg, 'ok');
      return true;
    } catch (e) {
      YK.toast('复制失败', 'err');
      return false;
    }
  };

  /** 桌面右键菜单：支持标题、分隔线、禁用项、危险项、键盘上下选择 / Enter / Esc */
  const CTX = { items: [], index: -1, onKey: null, onDown: null, onDismiss: null };
  function ensureCtxRoot() {
    let root = YK.$('#ctxRoot');
    if (!root) { root = document.createElement('div'); root.id = 'ctxRoot'; document.body.appendChild(root); }
    return root;
  }
  function ctxEnabled() {
    const ids = [];
    CTX.items.forEach((it, i) => { if (it && it.type !== 'sep' && !it.disabled) ids.push(i); });
    return ids;
  }
  function ctxSetActive(i) {
    CTX.index = i;
    const root = YK.$('#ctxRoot');
    if (!root) return;
    YK.$$('.ctx-item', root).forEach((el) => {
      const on = Number(el.getAttribute('data-ctx')) === i;
      el.classList.toggle('active', on);
      if (on && el.scrollIntoView) el.scrollIntoView({ block: 'nearest' });
    });
  }
  function ctxMove(delta) {
    const ids = ctxEnabled();
    if (!ids.length) return;
    let pos = ids.indexOf(CTX.index);
    if (pos < 0) pos = delta > 0 ? 0 : ids.length - 1;
    else pos = Math.max(0, Math.min(ids.length - 1, pos + delta));
    ctxSetActive(ids[pos]);
  }
  YK.hideContextMenu = () => {
    const root = YK.$('#ctxRoot');
    if (root) root.innerHTML = '';
    CTX.items = []; CTX.index = -1;
    if (CTX.onKey) { window.removeEventListener('keydown', CTX.onKey, true); CTX.onKey = null; }
    if (CTX.onDown) { window.removeEventListener('mousedown', CTX.onDown, true); CTX.onDown = null; }
    if (CTX.onDismiss) {
      window.removeEventListener('blur', CTX.onDismiss);
      window.removeEventListener('resize', CTX.onDismiss);
      window.removeEventListener('wheel', CTX.onDismiss, true);
      window.removeEventListener('scroll', CTX.onDismiss, true);
      CTX.onDismiss = null;
    }
  };
  YK.contextMenu = (items, x, y, opts) => {
    if (!Array.isArray(items) || !items.length) return;
    YK.hideContextMenu();
    const root = ensureCtxRoot();
    CTX.items = items.slice();
    CTX.index = -1;
    const title = opts && opts.title ? String(opts.title) : '';
    let html = '<div class="ctx-menu" role="menu">';
    if (title) html += '<div class="ctx-head">' + YK.esc(title) + '</div>';
    CTX.items.forEach((it, i) => {
      if (!it) return;
      if (it.type === 'sep') { html += '<div class="ctx-sep" role="separator"></div>'; return; }
      html += '<button type="button" class="ctx-item' + (it.danger ? ' danger' : '') + '" data-ctx="' + i + '" role="menuitem"' +
        (it.disabled ? ' disabled' : '') + '><span class="ctx-label">' + YK.esc(it.label || '') + '</span>' +
        (it.hint ? '<span class="ctx-key">' + YK.esc(it.hint) + '</span>' : '') + '</button>';
    });
    html += '</div>';
    root.innerHTML = html;
    const menu = root.firstElementChild;
    menu.style.visibility = 'hidden';
    menu.style.left = '0px'; menu.style.top = '0px';
    const mr = menu.getBoundingClientRect();
    const pad = 8;
    let left = Number(x) || 0, top = Number(y) || 0;
    if (left + mr.width > window.innerWidth - pad) left = window.innerWidth - mr.width - pad;
    if (top + mr.height > window.innerHeight - pad) top = window.innerHeight - mr.height - pad;
    left = Math.max(pad, left); top = Math.max(pad, top);
    menu.style.left = left + 'px'; menu.style.top = top + 'px';
    menu.style.visibility = '';

    // 保留输入框焦点与选区，避免右键菜单拿走光标
    menu.addEventListener('mousedown', (e) => { if (e.target.closest('.ctx-item')) e.preventDefault(); });
    menu.addEventListener('mousemove', (e) => {
      const btn = e.target.closest('.ctx-item');
      if (!btn || btn.disabled) return;
      ctxSetActive(Number(btn.getAttribute('data-ctx')));
    });
    menu.addEventListener('click', (e) => {
      const btn = e.target.closest('.ctx-item');
      if (!btn || btn.disabled) return;
      const it = CTX.items[Number(btn.getAttribute('data-ctx'))];
      YK.hideContextMenu();
      if (it && typeof it.action === 'function') {
        try {
          const r = it.action();
          if (r && r.catch) r.catch((err) => YK.toast('操作失败：' + ((err && err.message) || err), 'err'));
        } catch (err) { YK.toast('操作失败：' + ((err && err.message) || err), 'err'); }
      }
    });

    CTX.onKey = (e) => {
      if (e.key === 'Escape') { e.preventDefault(); e.stopPropagation(); YK.hideContextMenu(); return; }
      if (e.key === 'Tab') { YK.hideContextMenu(); return; }
      if (!e.ctrlKey && !e.metaKey && !e.altKey && e.key && e.key.length === 1) { YK.hideContextMenu(); return; }
      if (e.key === 'ArrowDown' || e.key === 'ArrowUp') { e.preventDefault(); e.stopPropagation(); ctxMove(e.key === 'ArrowDown' ? 1 : -1); return; }
      if (e.key === 'Home' || e.key === 'End') {
        e.preventDefault(); e.stopPropagation();
        const ids = ctxEnabled(); if (ids.length) ctxSetActive(e.key === 'Home' ? ids[0] : ids[ids.length - 1]);
        return;
      }
      if (e.key === 'Enter' || e.key === ' ') {
        e.preventDefault(); e.stopPropagation();
        if (CTX.index < 0) { ctxMove(1); return; }
        const btn = menu.querySelector('.ctx-item[data-ctx="' + CTX.index + '"]');
        if (btn && !btn.disabled) btn.click();
      }
    };
    CTX.onDown = (e) => { if (!root.contains(e.target)) YK.hideContextMenu(); };
    CTX.onDismiss = () => YK.hideContextMenu();
    window.addEventListener('keydown', CTX.onKey, true);
    window.addEventListener('mousedown', CTX.onDown, true);
    window.addEventListener('blur', CTX.onDismiss);
    window.addEventListener('resize', CTX.onDismiss);
    window.addEventListener('wheel', CTX.onDismiss, true);
    window.addEventListener('scroll', CTX.onDismiss, true);
  };

  /** 播放器浮层 */
  YK.playVideo = (filePath, title) => {
    const root = YK.$('#playerRoot');
    const url = YK.fileUrl(filePath);
    const isAudio = /\.(m4a|mp3|wav|aac|flac|ogg|opus)$/i.test(String(filePath || ''));
    const player = isAudio
      ? '<audio class="player-audio" src="' + YK.esc(url) + '" controls autoplay></audio>'
      : '<video src="' + YK.esc(url) + '" controls autoplay></video>';
    root.innerHTML = '<div class="player-mask"><button class="btn small player-close" id="playerClose">关闭</button>' +
      '<div class="player-title">' + YK.esc(title || '') + '</div>' + player + '</div>';
    const close = () => { root.innerHTML = ''; };
    YK.$('#playerClose').onclick = close;
    YK.$('.player-mask').onclick = (e) => { if (e.target.classList.contains('player-mask')) close(); };
  };

  /** 桌面系统集成：任务栏/Dock 进度、完成通知与窗口注意提醒 */
  const DESKTOP_TOOL_LABELS = {
    clip: '视频剪辑', compress: '视频压缩', compressResume: '批量压缩', audioEnhance: '音频增强',
    subtitle: '字幕烧录', convert: '格式转换', crop: '画面裁剪', cover: '封面提取',
    concat: '视频拼接', watermark: '去水印', editor: '视频导出', extractAudio: '提取音频'
  };
  const DESK = { jobs: new Map(), taskStatus: new Map(), timer: 0, lastKey: '' };
  const desktopIpc = () => !!(window.__YK_TAURI_MODE__ && window.api && window.api.invoke);
  const clampPct = (v) => Math.max(0, Math.min(100, Math.round(Number(v) || 0)));
  function desktopTaskPct(t) {
    if (t.status === 'muxing') return 99;
    if (t.totalBytes > 0) return clampPct((t.downloadedBytes || 0) / t.totalBytes * 100);
    if (t.segTotal > 0) return clampPct((t.segDone || 0) / t.segTotal * 100);
    return 0;
  }
  function flushDesktopProgress() {
    DESK.timer = 0;
    if (!desktopIpc()) return;
    const vals = [];
    for (const t of (YK.state.tasks || [])) {
      if (['waiting', 'downloading', 'muxing'].includes(t.status)) vals.push(desktopTaskPct(t));
    }
    for (const j of DESK.jobs.values()) vals.push(clampPct(j.pct));
    let payload;
    if (!vals.length) payload = { status: 'none' };
    else payload = { status: 'normal', value: clampPct(vals.reduce((a, b) => a + b, 0) / vals.length) };
    const key = payload.status === 'none' ? 'none' : (payload.status + ':' + payload.value);
    if (key === DESK.lastKey) return;
    DESK.lastKey = key;
    try {
      const r = window.api.invoke('window:setProgress', payload);
      if (r && r.catch) r.catch(() => {});
    } catch (e) { /* ignore */ }
  }
  YK.desktop = {
    notificationsEnabled() { return !YK.state.settings || YK.state.settings.notifyOnDone !== false; },
    toolLabel(tool) { return DESKTOP_TOOL_LABELS[tool] || '影音处理'; },
    scheduleProgress() {
      if (!desktopIpc() || DESK.timer) return;
      DESK.timer = setTimeout(flushDesktopProgress, 120);
    },
    addJob(jobId, tool) {
      if (!desktopIpc()) return;
      DESK.jobs.set(jobId, { tool, pct: 0 });
      this.scheduleProgress();
    },
    setJobPct(jobId, pct) {
      const j = DESK.jobs.get(jobId);
      if (!j) return;
      const v = clampPct(pct);
      if (j.pct === v) return;
      j.pct = v;
      this.scheduleProgress();
    },
    finishJob(jobId, tool, out, opts) {
      const existed = DESK.jobs.delete(jobId);
      if (existed) this.scheduleProgress();
      if ((opts && opts.silent) || !out || out.cancelled) return;
      const label = this.toolLabel(tool);
      if (out.ok) {
        const name = out.path ? (window.api.basename ? window.api.basename(out.path) : '') : '';
        this.notify('映刻 · ' + label + '完成', name || '处理已完成，结果已保存到输出目录');
      } else {
        this.notify('映刻 · ' + label + '失败', out.error || '处理失败');
      }
    },
    seedTasks(tasks) {
      DESK.taskStatus.clear();
      for (const t of (tasks || [])) { if (t && t.id) DESK.taskStatus.set(String(t.id), t.status || ''); }
      this.scheduleProgress();
    },
    onTasksUpdate(tasks) {
      const seen = new Set();
      for (const t of (tasks || [])) {
        if (!t || !t.id) continue;
        const id = String(t.id), next = t.status || '';
        seen.add(id);
        const prev = DESK.taskStatus.get(id);
        if (prev && prev !== next) {
          if (next === 'done' && ['waiting', 'downloading', 'muxing'].includes(prev)) {
            this.notify('映刻 · 下载完成', t.title || '文件已下载完成');
          } else if (next === 'failed' && ['waiting', 'downloading', 'muxing'].includes(prev)) {
            this.notify('映刻 · 下载失败', (t.title || '下载任务') + (t.error ? ('：' + t.error) : ''));
          }
        }
        DESK.taskStatus.set(id, next);
      }
      for (const id of Array.from(DESK.taskStatus.keys())) {
        if (!seen.has(id)) DESK.taskStatus.delete(id);
      }
      this.scheduleProgress();
    },
    notify(title, body) {
      if (!desktopIpc() || !this.notificationsEnabled() || document.hasFocus()) return;
      try {
        const a = window.api.invoke('window:attention', true);
        if (a && a.catch) a.catch(() => {});
      } catch (e) { /* ignore */ }
      try {
        const r = window.api.invoke('notify:send', { title: String(title || '映刻'), body: String(body || '') });
        if (r && r.catch) r.catch(() => {});
      } catch (e) { /* ignore */ }
    }
  };

  /** 运行媒体任务（带进度回调），返回 {ok,path,error,cancelled} */
  YK.runJob = async (tool, params, onProgress, onStart, opts) => {
    const jobId = YK.uid('job');
    if (onProgress) YK.jobs.set(jobId, onProgress);
    if (YK.desktop) YK.desktop.addJob(jobId, tool);
    if (onStart) onStart(jobId);
    let out;
    try {
      const r = await window.api.invoke('media:run', { tool, jobId, params });
      out = Object.assign({ jobId }, r || { ok: false, error: '无响应' });
    } catch (e) {
      out = { ok: false, error: e && e.message ? e.message : String(e), jobId };
    }
    YK.jobs.delete(jobId);
    if (YK.desktop) YK.desktop.finishJob(jobId, tool, out, opts);
    return out;
  };
  YK.cancelJob = (jobId) => { try { window.api.invoke('job:cancel', jobId); } catch (e) { /* ignore */ } };

  YK.saveFile = async (srcPath, defaultName, asFolder) => {
    return window.api.invoke('dialog:saveFile', { srcPath, defaultName, asFolder });
  };

  /** 二级工具页统一页头：返回 + 分类胶囊 + 图标 + 标题 + 说明，右侧放状态/操作 */
  const TOOL_ICONS = {
    editor: '<svg viewBox="0 0 24 24"><rect x="3" y="5" width="18" height="14" rx="2"/><path d="M8 5v14"/><path d="M16 5v14"/><path d="M3 10h5"/><path d="M16 10h5"/><path d="M3 14h5"/><path d="M16 14h5"/></svg>',
    crop: '<svg viewBox="0 0 24 24"><path d="M6 2v16h16"/><path d="M2 6h16v16"/></svg>',
    concat: '<svg viewBox="0 0 24 24"><rect x="2" y="6" width="6" height="12" rx="1.5"/><rect x="9" y="6" width="6" height="12" rx="1.5"/><rect x="16" y="6" width="6" height="12" rx="1.5"/></svg>',
    watermark: '<svg viewBox="0 0 24 24"><rect x="3" y="5" width="18" height="14" rx="2"/><path d="M3 15l5-4 4 3 3-2 6 4"/><circle cx="8.5" cy="9.5" r="1.3"/></svg>',
    cover: '<svg viewBox="0 0 24 24"><rect x="3" y="5" width="18" height="14" rx="2"/><path d="M8 11l2.5 2.5L15 9"/><path d="M7 17h10"/></svg>',
    compress: '<svg viewBox="0 0 24 24"><path d="M4 7V4h3"/><path d="M20 7V4h-3"/><path d="M4 17v3h3"/><path d="M20 17v3h-3"/><path d="M9 12h6"/><path d="M12 8l4 4-4 4"/></svg>',
    remux: '<svg viewBox="0 0 24 24"><path d="M4 7h11l-3-3"/><path d="M20 17H9l3 3"/></svg>',
    extract: '<svg viewBox="0 0 24 24"><path d="M9 18V6l10-2v12"/><circle cx="6.5" cy="18" r="2.5"/><circle cx="16.5" cy="16" r="2.5"/></svg>',
    batch: '<svg viewBox="0 0 24 24"><rect x="3" y="4" width="13" height="9" rx="2"/><rect x="8" y="11" width="13" height="9" rx="2"/></svg>',
    subtitle: '<svg viewBox="0 0 24 24"><rect x="3" y="5" width="18" height="14" rx="2"/><path d="M7 14h4"/><path d="M13 14h4"/><path d="M7 10h10"/></svg>',
    audio: '<svg viewBox="0 0 24 24"><path d="M4 12h2l2-6 3 12 3-9 2 3h4"/></svg>'
  };
  YK.toolIconSvg = (key) => TOOL_ICONS[key] || '';

  YK.toolHead = (o) => {
    o = o || {};
    const badge = (o.badge ? '<span class="tb-badge">' + YK.esc(o.badge) + '</span>' : '') + (o.actions || '');
    const group = o.group ? '<span class="tb-group"><i></i>' + YK.esc(o.group) + '</span>' : '';
    const icon = o.icon ? '<div class="tb-icon">' + YK.toolIconSvg(o.icon) + '</div>' : '';
    return '<div class="tool-page-head tb-head">' +
      '<div class="tb-top"><button class="tb-back" id="toolBack" aria-label="返回工具">' + (YK.icons && YK.icons.back ? YK.icons.back : '‹') + '</button>' +
      group + '<span class="tb-spacer"></span>' + badge + '</div>' +
      '<div class="tb-main">' + icon +
      '<div class="tb-text"><div class="tb-title">' + o.title + '</div>' +
      (o.sub ? '<div class="page-desc tb-sub">' + o.sub + '</div>' : '') +
      '</div></div></div>';
  };

  /** 二级工具页统一空态：图标 + 标题 + 说明 + 能力标签 + 主按钮 */
  YK.toolEmpty = (o) => {
    o = o || {};
    const feats = (o.feats && o.feats.length)
      ? '<div class="tool-empty-feats">' + o.feats.map((f) => '<span>' + YK.esc(f) + '</span>').join('') + '</div>' : '';
    const btn = o.btnId
      ? '<div class="tool-empty-actions"><button class="btn primary" id="' + YK.esc(o.btnId) + '">' + YK.esc(o.btnText || '选择视频') + '</button>' + (o.extraHtml || '') + '</div>' : '';
    const ico = TOOL_ICONS[o.icon] ? YK.toolIconSvg(o.icon) : (o.icon || '🎬');
    return '<div class="card tool-empty-card"><div class="tool-empty">' +
      '<div class="tool-empty-ico">' + ico + '</div>' +
      '<div class="tool-empty-title">' + YK.esc(o.title || '选择一个视频开始') + '</div>' +
      (o.desc ? '<div class="tool-empty-desc">' + YK.esc(o.desc) + '</div>' : '') +
      feats + btn + '</div></div>';
  };

  /** 二级工具页统一结果卡：文件名 + 操作按钮；支持图片大预览 */
  YK.toolResult = (o) => {
    o = o || {};
    if (!o.path) return '';
    const path = String(o.path);
    const name = o.name || (window.api && window.api.basename ? window.api.basename(path) : path);
    const kind = o.kind || 'video';
    const acts = Array.isArray(o.actions) && o.actions.length
      ? o.actions
      : (kind === 'image' ? ['save', 'reveal', 'open'] : ['save', 'reveal', 'play', 'edit']);
    const labels = {
      save: '保存到…', reveal: '打开文件夹', play: o.playLabel || (kind === 'audio' ? '播放音频' : '播放成片'),
      edit: '带入剪辑', compare: o.compareLabel || '播放原片', open: '查看图片', again: '再处理一次'
    };
    const btns = acts.map((a) => '<button class="btn small res-btn' + (a === 'save' ? ' primary' : '') +
      '" data-res-act="' + YK.esc(a) + '">' + YK.esc(labels[a] || a) + '</button>').join('');
    const preview = kind === 'image'
      ? '<div class="res-preview"><img src="' + YK.esc(YK.fileUrl(path)) + '?t=' + Date.now() + '" alt=""></div>' : '';
    return '<div class="res-card" data-res-card tabindex="0" data-res-path="' + YK.esc(path) + '" data-res-kind="' + YK.esc(kind) + '" data-res-title="' + YK.esc(o.title || '') + '">' +
      '<div class="res-head">' +
      '<div class="res-ico">' + (kind === 'image'
        ? YK.toolIconSvg('cover')
        : '<svg viewBox="0 0 24 24"><path d="M5 12l5 5 9-10"/></svg>') + '</div>' +
      '<div class="res-main">' +
      '<div class="res-kicker"><i></i>' + YK.esc(o.kicker || '处理完成') + '</div>' +
      '<div class="res-name" title="' + YK.esc(name) + '">' + YK.esc(name) + '</div>' +
      '<div class="res-path" title="' + YK.esc(path) + '">' + YK.esc(path) + '</div>' +
      '</div>' +
      '<div class="res-actions">' + btns + '</div>' +
      '</div>' + preview + '</div>';
  };

  /** 绑定统一结果卡操作：保存/定位/播放/带入剪辑/原片对比/再次处理 */
  YK.bindToolResult = (root, o) => {
    if (!root) return;
    o = o || {};
    const path = String(o.path || '');
    const q = (act) => root.querySelector ? root.querySelector('[data-res-act="' + act + '"]') : null;
    const on = (act, fn) => { const el = q(act); if (el) el.onclick = fn; };
    on('save', async () => {
      if (!path) return;
      const r = await YK.saveFile(path, window.api.basename(path), false);
      if (r && r.ok) YK.toast('已保存到 ' + r.path, 'ok');
      else if (r && !r.canceled) YK.toast((r && r.error) || '保存失败', 'err');
    });
    on('reveal', () => { if (path) window.api.invoke('shell:showItem', path); });
    on('play', () => { if (path) YK.playVideo(path, o.title || (o.kind === 'audio' ? '音频处理结果' : '处理成片')); });
    on('edit', () => {
      if (!path) return;
      if (typeof o.onEdit === 'function') o.onEdit(path);
      else YK.openTool('editor', { presetPath: path });
    });
    on('compare', () => { if (o.original) YK.playVideo(o.original, o.compareTitle || '原片'); });
    on('open', async () => {
      if (!path) return;
      try {
        const r = await window.api.invoke('exports:open', path);
        if (r && r.ok === false) YK.toast(r.error || '无法打开该文件', 'err');
      } catch (e) { YK.toast('无法打开该文件', 'err'); }
    });
    on('again', () => { if (typeof o.onAgain === 'function') o.onAgain(); });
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