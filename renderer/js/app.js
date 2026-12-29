/* 应用入口：主题 / 路由 / 初始化 */
(function () {
  const YK = window.YK;
  // 视觉令牌统一由 shared/design-tokens.json 生成到 tokens.gen.js（node shared/gen-tokens.mjs）
  const TOKENS = window.YK_TOKENS || { styles: {}, accents: {} };
  const STYLES = TOKENS.styles;
  const ACCENTS = TOKENS.accents;

  function hexToRgba(hex, a) {
    const h = String(hex || '#FFB020').replace('#', '');
    const r = parseInt(h.slice(0, 2), 16), g = parseInt(h.slice(2, 4), 16), b = parseInt(h.slice(4, 6), 16);
    return 'rgba(' + r + ',' + g + ',' + b + ',' + a + ')';
  }

  YK.applyTheme = () => {
    const s = YK.state.settings || {};
    const st = STYLES[s.styleKey] || STYLES.mist || STYLES.night;
    const root = document.documentElement;
    const map = {
      bg: st.bg, bg2: st.bg2, card: st.card, card2: st.card2, line: st.line, line2: st.line2, input: st.input,
      text: st.text, sub: st.sub, dim: st.dim, dim2: st.dim2, green: st.green, amber: st.amber, red: st.red
    };
    let accent, accent2;
    if (st.accent) { accent = st.accent; accent2 = st.accent2; }
    else {
      const a = ACCENTS[s.themeKey] || ACCENTS.gold;
      accent = a[0]; accent2 = a[1];
    }
    map['accent'] = accent; map['accent2'] = accent2; map['on-accent'] = st.onAccent;
    map['accent-soft'] = hexToRgba(accent, 0.14); map['accent-line'] = hexToRgba(accent, 0.45);
    for (const k of Object.keys(map)) root.style.setProperty('--' + k, map[k]);
    document.body.style.background = st.bg;
    // 原生标题栏 / 菜单跟随当前风格深浅色（仅 Tauri 桌面端）
    if (window.__YK_TAURI_MODE__ && window.api) {
      const dark = s.styleKey === 'night' || s.styleKey === 'amber';
      try {
        const r = window.api.invoke('window:setTheme', dark ? 'dark' : 'light');
        if (r && r.catch) r.catch(() => {});
      } catch (e) { /* ignore */ }
    }
  };

  YK.disposeTool = () => {
    const key = YK.state.tool;
    if (!key) return;
    const map = {
      editor: YK.toolEditor, compress: YK.toolCompress, concat: YK.toolConcat,
      watermark: YK.toolWatermark, crop: YK.toolCrop, cover: YK.toolCover,
      batch: YK.toolBatch, audio: YK.toolAudio, subtitle: YK.toolSubtitle
    };
    const mod = map[key];
    if (mod && mod.dispose) { try { mod.dispose(); } catch (e) { /* ignore */ } }
  };

  async function guardToolLeave() {
    const key = YK.state.tool;
    if (!key) return true;
    const map = { editor: YK.toolEditor };
    const mod = map[key];
    if (mod && mod.guardLeave) {
      try { return await mod.guardLeave(); } catch (e) { return true; }
    }
    return true;
  }

  YK.closeTool = async () => {
    if (!(await guardToolLeave())) return;
    YK.disposeTool();
    YK.state.tool = null;
    YK.state.toolOpts = null;
    renderPage();
  };

  YK.openTool = (key, opts) => {
    YK.disposeTool();
    YK.state.page = 'tools';
    YK.state.tool = key;
    YK.state.toolOpts = opts || {};
    updateNav();
    renderPage();
  };

  function renderPage() {
    if (YK.hideContextMenu) YK.hideContextMenu();
    const page = YK.state.page;
    const root = YK.$('#pageRoot');
    const main = YK.$('#main');
    if (page === 'parse') {
      YK.parsePage.render();
    } else if (page === 'tasks') {
      YK.tasksPage.render();
    } else if (page === 'tools') {
      const key = YK.state.tool;
      if (!key) {
        YK.toolHub.render();
      } else {
        const opts = YK.state.toolOpts || {};
        if (key === 'editor') YK.toolEditor.render(opts.presetPath, opts);
        else if (key === 'compress') YK.toolCompress.render(opts.presetPath, opts);
        else if (key === 'concat') YK.toolConcat.render(opts.presetPaths);
        else if (key === 'watermark') YK.toolWatermark.render(opts.presetPath);
        else if (key === 'crop') YK.toolCrop.render(opts.presetPath);
        else if (key === 'cover') YK.toolCover.render(opts.presetPath);
        else if (key === 'batch') YK.toolBatch.render(opts.presetPath);
        else if (key === 'audio') YK.toolAudio.render(opts.presetPath);
        else if (key === 'subtitle') YK.toolSubtitle.render(opts.presetPath, opts);
      }
    } else if (page === 'mine') {
      YK.minePage.render();
    }
    if (main) main.scrollTop = 0;
  }

  function updateNav() {
    YK.$$('.nav-item').forEach((el) => {
      el.classList.toggle('active', el.getAttribute('data-page') === YK.state.page);
    });
  }

  async function navigate(page) {
    if (YK.state.page === 'tools' && YK.state.tool) {
      if (!(await guardToolLeave())) return;
      YK.disposeTool();
      YK.state.tool = null;
      YK.state.toolOpts = null;
    }
    if (page !== 'tools') YK.state.tool = null;
    YK.state.page = page;
    updateNav();
    renderPage();
  }
  YK.navigate = navigate;

  function updateBadge() {
    const badge = YK.$('#navBadge');
    const running = (YK.state.tasks || []).filter((t) => ['waiting', 'downloading', 'muxing'].includes(t.status)).length;
    if (badge) {
      if (running > 0) { badge.textContent = String(running); badge.classList.remove('hidden'); }
      else badge.classList.add('hidden');
    }
  }

  const VIDEO_RE = /\.(mp4|mov|mkv|avi|flv|ts|m4v|webm|wmv|3gp|mpg|mpeg)$/i;
  const SUB_RE = /\.(srt|ass|ssa|vtt)$/i;
  const VIDEO_TOOLS = new Set(['editor', 'compress', 'watermark', 'crop', 'cover', 'batch', 'audio', 'subtitle']);

  function handleDroppedPath(p, name) {
    if (!p) { YK.toast('无法读取拖入文件的路径', 'err'); return; }
    if (VIDEO_RE.test(p)) {
      const onHub = YK.state.page === 'tools' && !YK.state.tool;
      if (onHub && YK.toolHub && YK.toolHub.recommendVideo) {
        YK.toolHub.recommendVideo(p, name);
        return;
      }
      const cur = YK.state.page === 'tools' ? YK.state.tool : null;
      if (cur && VIDEO_TOOLS.has(cur)) {
        const prev = YK.state.toolOpts || {};
        YK.openTool(cur, Object.assign({}, prev, { presetPath: p }));
        YK.toast('已载入视频：' + name);
      } else {
        YK.openTool('compress', { presetPath: p, tab: 'compress' });
        YK.toast('已载入视频：' + name + '，可压缩或切换上方工具');
      }
    } else if (SUB_RE.test(p)) {
      const prev = (YK.state.page === 'tools' && YK.state.tool === 'subtitle') ? (YK.state.toolOpts || {}) : {};
      YK.openTool('subtitle', Object.assign({}, prev, { presetSub: p }));
      YK.toast('已载入字幕：' + name);
    } else {
      YK.toast('暂不支持拖入该类型文件，可拖入视频或 SRT/ASS/SSA/VTT 字幕', 'err');
    }
  }

  function bindGlobalInteractions() {
    const dropMask = YK.$('#dropMask');
    let dragDepth = 0;
    const hasFiles = (e) => {
      const dt = e && e.dataTransfer;
      if (!dt) return false;
      if (dt.types) {
        for (let i = 0; i < dt.types.length; i++) if (dt.types[i] === 'Files') return true;
      }
      return false;
    };
    const hideMask = () => { dragDepth = 0; if (dropMask) dropMask.classList.add('hidden'); };
    window.addEventListener('dragenter', (e) => {
      if (!hasFiles(e)) return;
      e.preventDefault();
      dragDepth++;
      if (dropMask) dropMask.classList.remove('hidden');
    });
    window.addEventListener('dragover', (e) => {
      if (!hasFiles(e)) return;
      e.preventDefault();
      try { e.dataTransfer.dropEffect = 'copy'; } catch (err) { /* ignore */ }
    });
    window.addEventListener('dragleave', (e) => {
      if (!hasFiles(e)) return;
      dragDepth = Math.max(0, dragDepth - 1);
      if (dragDepth === 0) hideMask();
    });
    window.addEventListener('drop', async (e) => {
      const files = e.dataTransfer && e.dataTransfer.files;
      if (!files || !files.length) { hideMask(); return; }
      e.preventDefault();
      hideMask();
      const f = files[0];
      let p = '';
      try { p = window.api.pathForFile ? window.api.pathForFile(f) : (f.path || ''); } catch (err) { p = ''; }
      handleDroppedPath(p, f.name || (p ? window.api.basename(p) : '文件'));
      if (files.length > 1) YK.toast('一次识别一个文件，已载入第一个');
    });
    // Tauri：HTML5 拖放拿不到本地路径，改由 Rust 原生拖放事件提供
    if (window.api && window.api.onNativeDrop) {
      window.api.onNativeDrop((paths) => {
        if (!paths || !paths.length) return;
        const p = String(paths[0] || '');
        if (!p) return;
        hideMask();
        handleDroppedPath(p, window.api.basename(p));
        if (paths.length > 1) YK.toast('一次识别一个文件，已载入第一个');
      });
    }

    // 全局 Ctrl/Cmd+V：非输入状态粘贴含链接的剪贴板内容，自动进入解析页并开始解析
    window.addEventListener('paste', (e) => {
      const t = e.target;
      const tag = t && t.tagName ? String(t.tagName).toUpperCase() : '';
      if (tag === 'INPUT' || tag === 'TEXTAREA' || (t && t.isContentEditable)) return;
      const modal = YK.$('#modalRoot');
      if (modal && modal.innerHTML.trim()) return;
      const text = e.clipboardData ? e.clipboardData.getData('text/plain') : '';
      if (!/https?:\/\//i.test(text)) return;
      e.preventDefault();
      if (YK.parseState && (YK.parseState.parsing || (YK.parseState.batch && YK.parseState.batch.running))) {
        YK.toast('正在解析中，请稍候', 'err');
        return;
      }
      if (YK.state.page !== 'parse') navigate('parse');
      if (YK.parsePage && YK.parsePage.pasteAndParse) YK.parsePage.pasteAndParse(text);
    });

    // Esc：优先关弹窗/播放器，其次取消正在运行的任务（强制更新弹窗无关闭按钮时不会关闭）
    window.addEventListener('keydown', (e) => {
      if (e.key !== 'Escape' || e.defaultPrevented) return;
      const t = e.target;
      const tag = t && t.tagName ? String(t.tagName).toUpperCase() : '';
      if (tag === 'INPUT' || tag === 'TEXTAREA' || (t && t.isContentEditable)) return;
      const modal = YK.$('#modalRoot');
      if (modal && modal.innerHTML.trim()) {
        const ids = ['updClose', 'updLater', 'mCancel', 'mpCancel'];
        for (const id of ids) {
          const b = YK.$('#' + id);
          if (b && !b.disabled) { b.click(); e.preventDefault(); return; }
        }
        return;
      }
      const player = YK.$('#playerRoot');
      if (player && player.innerHTML.trim()) {
        const pc = YK.$('#playerClose');
        if (pc) { pc.click(); e.preventDefault(); return; }
      }
      if (YK.jobs && YK.jobs.size > 0) {
        const ids = Array.from(YK.jobs.keys());
        ids.forEach((id) => YK.cancelJob(id));
        YK.toast('已取消当前任务');
        e.preventDefault();
      }
    });

    bindContextMenus();
    bindListKeyboard();
  }

  async function handleMenuAction(id) {
    if (id === 'app.settings' || id === 'help.about') {
      await navigate('mine');
      if (id === 'help.about') {
        setTimeout(() => {
          const card = document.querySelector('.about-card');
          if (card && card.scrollIntoView) card.scrollIntoView({ behavior: 'smooth', block: 'center' });
        }, 180);
      }
      return;
    }
    if (id.indexOf('page.') === 0) { await navigate(id.slice(5)); return; }
    if (id === 'file.openVideo') {
      const files = await window.api.invoke('dialog:pick', { kind: 'video', title: '选择要剪辑的视频' });
      if (files && files.length) YK.openTool('editor', { presetPath: files[0] });
      return;
    }
    if (id === 'file.openDownloads' || id === 'file.openOutputs') {
      let info = YK.state.appInfo || {};
      if (!info.downloadDir || !info.outputDir) {
        try { info = await window.api.invoke('app:info'); YK.state.appInfo = info; } catch (e) { info = {}; }
      }
      const dir = id === 'file.openDownloads' ? info.downloadDir : info.outputDir;
      if (dir) await window.api.invoke('shell:openPath', dir);
      return;
    }
    if (id === 'help.checkUpdate') {
      if (YK.update && YK.update.runCheck) YK.update.runCheck(false);
      return;
    }
    if (id === 'help.checkRules') {
      let r;
      try { r = await window.api.invoke('rules:check'); } catch (e) { r = { ok: false, error: (e && e.message) || String(e) }; }
      if (r && r.ok) YK.toast(r.updated ? ('解析规则已更新至 ' + r.version) : '解析规则已是最新', 'ok');
      else YK.toast((r && r.error) || '规则更新失败', 'err');
    }
  }

  /* ==================== 桌面右键菜单 ==================== */
  function fireInput(el) {
    try { el.dispatchEvent(new Event('input', { bubbles: true })); } catch (e) { /* ignore */ }
  }
  function inputSelectionSupported(el) {
    if (!el) return false;
    if (el.tagName === 'TEXTAREA') return true;
    try { return typeof el.selectionStart === 'number'; } catch (e) { return false; }
  }
  function replaceInputRange(el, start, end, text) {
    let done = false;
    if (typeof el.setRangeText === 'function' && inputSelectionSupported(el)) {
      try { el.setRangeText(text, start, end, 'end'); done = true; } catch (e) { done = false; }
    }
    if (!done) {
      const v = String(el.value || '');
      el.value = v.slice(0, start) + text + v.slice(end);
    }
    fireInput(el);
  }
  async function cutInputSelection(el) {
    if (!inputSelectionSupported(el)) return;
    const start = el.selectionStart || 0, end = el.selectionEnd || 0;
    if (start === end) return;
    const sel = String(el.value || '').slice(start, end);
    await YK.copyText(sel, '已剪切');
    replaceInputRange(el, start, end, '');
    el.focus();
  }
  function copyInputSelection(el) {
    if (!inputSelectionSupported(el)) return YK.copyText(String(el.value || ''), '已复制');
    const start = el.selectionStart || 0, end = el.selectionEnd || 0;
    if (start === end) return;
    return YK.copyText(String(el.value || '').slice(start, end), '已复制');
  }
  async function pasteIntoInput(el) {
    if (!el || el.disabled || el.readOnly) return;
    let txt;
    try { txt = await window.api.invoke('clip:read'); } catch (e) { YK.toast('读取剪贴板失败', 'err'); return; }
    if (!txt || !String(txt).trim()) { YK.toast('剪贴板是空的', 'err'); return; }
    const raw = String(txt);
    const val = el.tagName === 'INPUT' ? raw.replace(/\r?\n/g, ' ') : raw;
    const v = String(el.value || '');
    const selectable = inputSelectionSupported(el);
    const start = selectable ? (el.selectionStart != null ? el.selectionStart : v.length) : 0;
    const end = selectable ? (el.selectionEnd != null ? el.selectionEnd : start) : v.length;
    el.focus();
    replaceInputRange(el, start, end, val);
  }

  function pushSep(items) {
    if (items.length && items[items.length - 1].type !== 'sep') items.push({ type: 'sep' });
  }
  function clickInside(el, sel) {
    const b = el && el.querySelector(sel);
    if (b && !b.disabled) { b.click(); return true; }
    return false;
  }

  function buildContextMenu(target) {
    if (!target || !target.closest) return null;
    const mod = YK.modKey();
    const delHint = YK.isMac() ? '⌫' : 'Delete';

    /* 输入框 / 文本域：剪切、复制、粘贴、全选（解析框额外提供「粘贴并解析」） */
    const input = target.closest('input, textarea');
    if (input) {
      const type = String(input.type || 'text').toLowerCase();
      if (['checkbox', 'radio', 'button', 'submit', 'file', 'range', 'color', 'date', 'time', 'hidden'].includes(type)) return null;
      const selectable = inputSelectionSupported(input);
      const start = selectable && input.selectionStart != null ? input.selectionStart : 0;
      const end = selectable && input.selectionEnd != null ? input.selectionEnd : start;
      const hasSel = end > start;
      const value = String(input.value || '');
      const editable = !input.disabled && !input.readOnly;
      const items = [];
      if (input.id === 'parseInput' && editable) {
        const pasteBtn = YK.$('#pasteBtn');
        items.push({
          label: '粘贴并解析', hint: mod + '+Enter', disabled: !pasteBtn || !!pasteBtn.disabled,
          action: () => { if (pasteBtn && !pasteBtn.disabled) pasteBtn.click(); }
        });
        pushSep(items);
      }
      if (editable) items.push({ label: '剪切', hint: mod + '+X', disabled: !hasSel, action: () => cutInputSelection(input) });
      items.push({
        label: '复制', hint: mod + '+C', disabled: selectable ? !hasSel : !value,
        action: () => (selectable ? copyInputSelection(input) : YK.copyText(input.value, '已复制'))
      });
      if (editable) items.push({ label: '粘贴', hint: mod + '+V', action: () => pasteIntoInput(input) });
      pushSep(items);
      items.push({ label: '全选', hint: mod + '+A', action: () => { input.focus(); try { if (input.select) input.select(); } catch (e) { /* ignore */ } } });
      return { title: input.id === 'parseInput' ? '解析输入框' : '编辑', items };
    }

    /* 已选中文本：提供复制（保留原始空白与换行） */
    const selRaw = window.getSelection ? String(window.getSelection().toString() || '') : '';
    if (selRaw.trim()) {
      return { title: '文本', items: [{ label: '复制', hint: mod + '+C', action: () => YK.copyText(selRaw, '已复制') }] };
    }

    /* 最近解析记录 */
    const hist = target.closest('.history-item');
    if (hist) {
      const url = hist.getAttribute('data-url') || '';
      const isBusy = () => !!(YK.parseState && YK.parseState.batch && YK.parseState.batch.running);
      const busy = isBusy();
      const items = [
        { label: '填入输入框', hint: 'Enter', disabled: busy, action: () => { if (!isBusy()) hist.click(); } },
        { label: '复制链接', action: () => YK.copyText(url, '解析地址已复制') }
      ];
      pushSep(items);
      items.push({ label: '删除记录', hint: delHint, danger: true, disabled: busy, action: () => { if (!isBusy()) clickInside(hist, '[data-del]'); } });
      if ((YK.state.history || []).length > 1) {
        pushSep(items);
        items.push({
          label: '清空全部记录…', danger: true, disabled: busy, action: async () => {
            if (isBusy()) return;
            const ok = await YK.confirm('清空解析记录', '将清空最近解析过的链接记录（不影响下载任务与 Cookie）。', '清空');
            if (!ok) return;
            await window.api.invoke('history:clear');
            YK.state.history = [];
            if (YK.parsePage && YK.parsePage.render) YK.parsePage.render();
          }
        });
      }
      return { title: '最近解析', items };
    }

    /* 下载任务卡片 */
    const taskCard = target.closest('.task-card');
    if (taskCard) {
      const id = taskCard.getAttribute('data-task-id') || '';
      const t = (YK.state.tasks || []).find((x) => String(x.id) === String(id));
      if (!t) return null;
      const items = [];
      const status = t.status;
      if (status === 'done') {
        items.push({ label: t.kind === 'image' ? '打开图片' : '播放', hint: 'Enter', action: () => clickInside(taskCard, '[data-act="play"]') });
      } else if (status === 'paused') {
        items.push({ label: '继续下载', hint: 'Enter', action: () => clickInside(taskCard, '[data-act="resume"]') });
      } else if (status === 'failed') {
        items.push({ label: '重试下载', hint: 'Enter', action: () => clickInside(taskCard, '[data-act="resume"]') });
      } else {
        items.push({ label: '暂停下载', hint: 'Enter', action: () => clickInside(taskCard, '[data-act="pause"]') });
      }
      if (status === 'done' && t.kind !== 'image') items.push({ label: '带入剪辑', action: () => clickInside(taskCard, '[data-act="edit"]') });
      if (status === 'done') items.push({ label: '导出到…', action: () => clickInside(taskCard, '[data-act="saveAs"]') });
      if (['done', 'paused', 'failed'].includes(status) && t.filePath) {
        items.push({ label: '打开所在文件夹', action: () => window.api.invoke('shell:showItem', t.filePath) });
      }
      if (t.title) items.push({ label: '复制标题', action: () => YK.copyText(t.title, '标题已复制') });
      if (t.filePath) items.push({ label: '复制文件路径', action: () => YK.copyText(t.filePath, '路径已复制') });
      pushSep(items);
      items.push({ label: '删除任务…', hint: delHint, danger: true, action: () => clickInside(taskCard, '[data-act="remove"]') });
      return { title: '下载任务', items };
    }

    /* 解析结果卡片（含失败态） */
    const resultCard = target.closest('.result-card');
    if (resultCard) {
      const items = [];
      const isErr = !!resultCard.querySelector('#retryParseBtn');
      if (isErr) {
        items.push({ label: '重试解析', hint: 'Enter', action: () => clickInside(resultCard, '#retryParseBtn') });
        if (resultCard.querySelector('#loginParseBtn')) {
          const b = resultCard.querySelector('#loginParseBtn');
          items.push({ label: (b.textContent || '登录').trim(), action: () => clickInside(resultCard, '#loginParseBtn') });
        }
        if (resultCard.querySelector('#copyErrBtn')) items.push({ label: '复制错误信息', action: () => clickInside(resultCard, '#copyErrBtn') });
        if (resultCard.querySelector('#goMineBtn')) { pushSep(items); items.push({ label: '打开解析设置', action: () => clickInside(resultCard, '#goMineBtn') }); }
        return { title: '解析失败', items };
      }
      if (resultCard.querySelector('#dlBtn')) items.push({ label: '下载到本地', action: () => clickInside(resultCard, '#dlBtn') });
      if (resultCard.querySelector('#copyUrlBtn')) items.push({ label: '复制视频直链', action: () => clickInside(resultCard, '#copyUrlBtn') });
      if (resultCard.querySelector('#copySourceBtn')) items.push({ label: '复制原链接', action: () => clickInside(resultCard, '#copySourceBtn') });
      if (resultCard.querySelector('#loginParseBtn')) {
        const b = resultCard.querySelector('#loginParseBtn');
        items.push({ label: (b.textContent || '登录').trim(), action: () => clickInside(resultCard, '#loginParseBtn') });
      }
      if (resultCard.querySelector('#dlDocText') || resultCard.querySelector('#copyDocText')) {
        pushSep(items);
        if (resultCard.querySelector('#copyDocText')) items.push({ label: '复制文档全文', action: () => clickInside(resultCard, '#copyDocText') });
        if (resultCard.querySelector('#dlDocText')) items.push({ label: '保存 TXT', action: () => clickInside(resultCard, '#dlDocText') });
        if (resultCard.querySelector('#dlDocMd')) items.push({ label: '保存 Markdown', action: () => clickInside(resultCard, '#dlDocMd') });
      }
      if (resultCard.querySelector('#reparseBtn')) { pushSep(items); items.push({ label: '重新解析', action: () => clickInside(resultCard, '#reparseBtn') }); }
      if (!items.length) return null;
      return { title: '解析结果', items };
    }

    /* 工具页统一结果卡 */
    const resCard = target.closest('.res-card');
    if (resCard) {
      const path = resCard.getAttribute('data-res-path') || '';
      const kind = resCard.getAttribute('data-res-kind') || 'video';
      const has = (act) => !!resCard.querySelector('[data-res-act="' + act + '"]');
      const items = [];
      if (has('play')) items.push({ label: kind === 'audio' ? '播放音频' : '播放成片', hint: 'Enter', action: () => clickInside(resCard, '[data-res-act="play"]') });
      if (has('open')) items.push({ label: kind === 'image' ? '查看图片' : '打开文件', hint: 'Enter', action: () => clickInside(resCard, '[data-res-act="open"]') });
      if (has('reveal')) items.push({ label: '打开所在文件夹', action: () => clickInside(resCard, '[data-res-act="reveal"]') });
      if (has('save')) items.push({ label: '保存到…', action: () => clickInside(resCard, '[data-res-act="save"]') });
      if (has('edit')) items.push({ label: '带入剪辑', action: () => clickInside(resCard, '[data-res-act="edit"]') });
      if (has('compare')) items.push({ label: '播放原片', action: () => clickInside(resCard, '[data-res-act="compare"]') });
      if (has('again')) items.push({ label: '再处理一次', action: () => clickInside(resCard, '[data-res-act="again"]') });
      if (path) {
        pushSep(items);
        items.push({ label: '复制文件路径', action: () => YK.copyText(path, '路径已复制') });
        items.push({ label: '复制文件名', action: () => YK.copyText(window.api.basename(path), '文件名已复制') });
      }
      return items.length ? { title: '处理结果', items } : null;
    }

    /* 我的 · 最近导出 */
    const expRow = target.closest('[data-exp-row]');
    if (expRow) {
      const path = expRow.getAttribute('data-exp-path') || '';
      const items = [
        { label: '打开', hint: 'Enter', action: () => clickInside(expRow, '[data-exp-open]') },
        { label: '打开所在文件夹', action: () => clickInside(expRow, '[data-exp-reveal]') }
      ];
      if (path) {
        pushSep(items);
        items.push({ label: '复制文件路径', action: () => YK.copyText(path, '路径已复制') });
        items.push({ label: '复制文件名', action: () => YK.copyText(window.api.basename(path), '文件名已复制') });
      }
      pushSep(items);
      items.push({ label: '移除导出记录', hint: delHint, danger: true, action: () => clickInside(expRow, '[data-exp-del]') });
      return { title: '最近导出', items };
    }

    /* 批量处理文件行 */
    const batchRow = target.closest('[data-batch-row]');
    if (batchRow) {
      const src = batchRow.getAttribute('data-batch-path') || '';
      const playBtn = batchRow.querySelector('[data-play]');
      const out = playBtn ? (playBtn.getAttribute('data-play') || '') : '';
      const items = [];
      if (playBtn) items.push({ label: '播放结果', hint: 'Enter', action: () => playBtn.click() });
      if (batchRow.querySelector('[data-reveal]')) items.push({ label: '打开输出文件夹', action: () => clickInside(batchRow, '[data-reveal]') });
      if (batchRow.querySelector('[data-retry]')) items.push({ label: '重跑', hint: items.length ? '' : 'Enter', action: () => clickInside(batchRow, '[data-retry]') });
      if (batchRow.querySelector('[data-del]')) {
        pushSep(items);
        items.push({ label: '从列表移除', hint: delHint, danger: true, action: () => clickInside(batchRow, '[data-del]') });
      }
      if (out || src) {
        pushSep(items);
        if (out) items.push({ label: '复制输出路径', action: () => YK.copyText(out, '输出路径已复制') });
        if (src) items.push({ label: '复制源文件路径', action: () => YK.copyText(src, '源文件路径已复制') });
      }
      return items.length ? { title: '批量文件', items } : null;
    }

    return null;
  }

  function bindContextMenus() {
    window.addEventListener('contextmenu', (e) => {
      const target = e.target && e.target.closest ? e.target : (e.target && e.target.parentElement);
      if (!target) return;
      const info = buildContextMenu(target);
      if (!info || !info.items || !info.items.length) return;
      e.preventDefault();
      YK.contextMenu(info.items, e.clientX, e.clientY, { title: info.title });
    });
  }

  /* ==================== 桌面键盘列表操作 ==================== */
  function listItemsFor(el) {
    let sel = '';
    if (el.matches('.task-card')) sel = '.task-card';
    else if (el.matches('.history-item')) sel = '.history-item';
    else if (el.matches('[data-exp-row]')) sel = '[data-exp-row]';
    else if (el.matches('[data-batch-row]')) sel = '[data-batch-row]';
    else if (el.matches('.res-card')) sel = '.res-card';
    if (!sel) return [];
    return YK.$$(sel).filter((x) => !x.closest('.hidden') && x.offsetParent !== null);
  }

  function activateListItem(item) {
    if (item.matches('.history-item')) {
      item.click();
      const inp = YK.$('#parseInput');
      if (inp) setTimeout(() => { try { inp.focus(); } catch (e) { /* ignore */ } }, 20);
      return;
    }
    if (item.matches('.task-card')) {
      const b = item.querySelector('[data-act="play"], [data-act="resume"], [data-act="pause"]');
      if (b && !b.disabled) b.click();
      return;
    }
    if (item.matches('[data-exp-row]')) {
      clickInside(item, '[data-exp-open]');
      return;
    }
    if (item.matches('[data-batch-row]')) {
      if (!clickInside(item, '[data-play]')) clickInside(item, '[data-retry]');
      return;
    }
    if (item.matches('.res-card')) {
      for (const act of ['play', 'open', 'save']) {
        if (clickInside(item, '[data-res-act="' + act + '"]')) return;
      }
    }
  }

  function deleteListItem(item) {
    if (item.matches('.history-item')) return clickInside(item, '[data-del]');
    if (item.matches('.task-card')) return clickInside(item, '[data-act="remove"]');
    if (item.matches('[data-exp-row]')) return clickInside(item, '[data-exp-del]');
    if (item.matches('[data-batch-row]')) return clickInside(item, '[data-del]');
    return false;
  }

  function bindListKeyboard() {
    window.addEventListener('keydown', (e) => {
      if (e.defaultPrevented || e.ctrlKey || e.metaKey || e.altKey) return;
      const modal = YK.$('#modalRoot');
      if (modal && modal.innerHTML.trim()) return;
      const player = YK.$('#playerRoot');
      if (player && player.innerHTML.trim()) return;
      const ctxRoot = YK.$('#ctxRoot');
      if (ctxRoot && ctxRoot.innerHTML.trim()) return;
      const active = document.activeElement;
      if (!active || !active.closest) return;
      if (active.closest('input, textarea, select, [contenteditable="true"]')) return;

      // 工具中心：方向键切换工具卡片
      if (YK.state.page === 'tools' && !YK.state.tool && active.matches('#pageRoot [data-tool]')) {
        if (['ArrowDown', 'ArrowRight', 'ArrowUp', 'ArrowLeft'].includes(e.key)) {
          const all = YK.$$('#pageRoot [data-tool]').filter((el) => !el.closest('.hidden') && el.offsetParent !== null);
          const idx = all.indexOf(active);
          if (idx < 0 || !all.length) return;
          let n = idx + ((e.key === 'ArrowDown' || e.key === 'ArrowRight') ? 1 : -1);
          if (n < 0) n = all.length - 1;
          if (n >= all.length) n = 0;
          all[n].focus();
          all[n].scrollIntoView({ block: 'nearest' });
          e.preventDefault();
        }
        return;
      }

      const item = active.closest('.task-card, .history-item, [data-exp-row], [data-batch-row], .res-card');
      if (!item || active !== item) return;
      const all = listItemsFor(item);
      const idx = all.indexOf(item);
      if (['ArrowDown', 'ArrowUp', 'Home', 'End'].includes(e.key)) {
        if (idx < 0 || !all.length) return;
        let n = idx;
        if (e.key === 'ArrowDown') n = Math.min(all.length - 1, idx + 1);
        else if (e.key === 'ArrowUp') n = Math.max(0, idx - 1);
        else if (e.key === 'Home') n = 0;
        else if (e.key === 'End') n = all.length - 1;
        if (n !== idx) {
          all[n].focus();
          all[n].scrollIntoView({ block: 'nearest' });
        }
        e.preventDefault();
        return;
      }
      if (e.key === 'Enter') {
        e.preventDefault();
        activateListItem(item);
        return;
      }
      if (e.key === 'Delete' || (e.key === 'Backspace' && YK.isMac())) {
        const handled = deleteListItem(item);
        if (handled) e.preventDefault();
      }
    });
  }

  async function init() {
    YK.state.settings = await window.api.invoke('settings:get');
    YK.state.tasks = await window.api.invoke('tasks:list');
    YK.state.history = await window.api.invoke('history:list');
    YK.applyTheme();
    updateBadge();
    if (YK.desktop) YK.desktop.seedTasks(YK.state.tasks);
    if (window.__YK_TAURI_MODE__ && window.api.on) {
      window.api.on('yk:menu', (id) => {
        handleMenuAction(String(id || '')).catch((e) => { YK.toast('操作失败：' + ((e && e.message) || e), 'err'); });
      });
    }
    YK.$$('.nav-item').forEach((el) => {
      el.onclick = () => navigate(el.getAttribute('data-page'));
    });
    // 任务更新（进度节流由主进程控制）
    window.api.on('tasks:update', (tasks) => {
      YK.state.tasks = tasks || [];
      updateBadge();
      if (YK.desktop) YK.desktop.onTasksUpdate(YK.state.tasks);
    });
    window.api.on('job:progress', ({ jobId, pct }) => {
      if (YK.desktop) YK.desktop.setJobPct(jobId, pct);
      const cb = YK.jobs.get(jobId);
      if (cb) { try { cb(pct); } catch (e) { /* ignore */ } }
    });
    await YK.minePage.init();
    YK.applyPlatformLabels();
    await YK.refreshSideStorage();
    renderPage();
    bindGlobalInteractions();
    if (YK.state.appInfo && YK.state.appInfo.justUpdated) {
      YK.toast('已更新到 v' + (YK.state.appInfo.version || ''), 'ok');
    }
    if (YK.update && YK.update.autoCheck) YK.update.autoCheck();
  }

  document.addEventListener('DOMContentLoaded', () => {
    init().catch((e) => {
      console.error(e);
      const root = YK.$('#pageRoot');
      if (root) root.innerHTML = '<div class="card"><div class="card-title">启动失败</div><div class="muted">' + YK.esc(e && e.message || String(e)) + '</div></div>';
    });
  });
})();