/* 应用入口：主题 / 路由 / 初始化 */
(function () {
  const YK = window.YK;
  const STYLES = {
    night: {
      bg: '#0B0E15', bg2: '#070910', card: '#161B24', card2: '#1B2230', line: '#242C38', line2: '#333C4A', input: '#10141C',
      text: '#F2F3F7', sub: '#969CAD', dim: '#767E8E', dim2: '#5C6373', green: '#2ED3A0', amber: '#FF8A3D', red: '#FF5A5A', onAccent: '#0B0E15'
    },
    mag: {
      bg: '#F6F3EC', bg2: '#EFE8DA', card: '#FFFFFF', card2: '#FBF7EE', line: '#E6DBC6', line2: '#D9C9A8', input: '#F1EADC',
      text: '#1C2B24', sub: '#4F5D55', dim: '#5E6C63', dim2: '#6E7C74', green: '#2F6B4F', amber: '#A9761F', red: '#B23A2E', onAccent: '#F6F3EC',
      accent: '#1C2B24', accent2: '#2F463B'
    },
    paper: {
      bg: '#F3EDE1', bg2: '#E9DCC4', card: '#FDF9F0', card2: '#F7F0E1', line: '#E0D2B8', line2: '#CBB48C', input: '#EFE4CE',
      text: '#2A2118', sub: '#5E4F3E', dim: '#6E5F4B', dim2: '#7C6C55', green: '#4A6B4F', amber: '#B0762A', red: '#A8322A', onAccent: '#FDF6E9',
      accent: '#A8322A', accent2: '#C2543F'
    },
    amber: {
      bg: '#14100C', bg2: '#0E0B08', card: '#1E1813', card2: '#241C15', line: '#33281D', line2: '#46382A', input: '#191410',
      text: '#F3EADC', sub: '#B6A48D', dim: '#8C7C68', dim2: '#6D6053', green: '#4FA97E', amber: '#D9A24A', red: '#E0614A', onAccent: '#1A1206',
      accent: '#D9A24A', accent2: '#E8C079'
    }
  };
  const ACCENTS = {
    gold: ['#F0A93B', '#FFC766'], teal: ['#1FC7A6', '#5FE3C6'],
    blue: ['#3B7BF6', '#78A5FF'], mag: ['#FF2C55', '#FF5C7C']
  };

  function hexToRgba(hex, a) {
    const h = String(hex || '#F0A93B').replace('#', '');
    const r = parseInt(h.slice(0, 2), 16), g = parseInt(h.slice(2, 4), 16), b = parseInt(h.slice(4, 6), 16);
    return 'rgba(' + r + ',' + g + ',' + b + ',' + a + ')';
  }

  YK.applyTheme = () => {
    const s = YK.state.settings || {};
    const st = STYLES[s.styleKey] || STYLES.night;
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
  };

  YK.disposeTool = () => {
    const key = YK.state.tool;
    if (!key) return;
    const map = {
      editor: YK.toolEditor, compress: YK.toolCompress, concat: YK.toolConcat,
      watermark: YK.toolWatermark, crop: YK.toolCrop, cover: YK.toolCover
    };
    const mod = map[key];
    if (mod && mod.dispose) { try { mod.dispose(); } catch (e) { /* ignore */ } }
  };

  YK.closeTool = () => {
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
        if (key === 'editor') YK.toolEditor.render(opts.presetPath);
        else if (key === 'compress') YK.toolCompress.render(opts.presetPath, opts);
        else if (key === 'concat') YK.toolConcat.render(opts.presetPaths);
        else if (key === 'watermark') YK.toolWatermark.render(opts.presetPath);
        else if (key === 'crop') YK.toolCrop.render(opts.presetPath);
        else if (key === 'cover') YK.toolCover.render(opts.presetPath);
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

  function navigate(page) {
    if (YK.state.page === 'tools' && page !== 'tools') YK.disposeTool();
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

  async function init() {
    YK.state.settings = await window.api.invoke('settings:get');
    YK.state.tasks = await window.api.invoke('tasks:list');
    YK.state.history = await window.api.invoke('history:list');
    YK.applyTheme();
    updateBadge();
    YK.$$('.nav-item').forEach((el) => {
      el.onclick = () => navigate(el.getAttribute('data-page'));
    });
    // 任务更新（进度节流由主进程控制）
    window.api.on('tasks:update', (tasks) => {
      YK.state.tasks = tasks || [];
      updateBadge();
    });
    window.api.on('job:progress', ({ jobId, pct }) => {
      const cb = YK.jobs.get(jobId);
      if (cb) { try { cb(pct); } catch (e) { /* ignore */ } }
    });
    await YK.minePage.init();
    await YK.refreshSideStorage();
    renderPage();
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