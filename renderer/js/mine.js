/* 我的：外观 / 存储 / 解析设置 / Cookie / 关于（对应最新鸿蒙 MineView.ets） */
(function () {
  const YK = window.YK;
  const STYLES = [
    ['mist', '晨雾浅色', ['#F3EEE4', '#FFFDF8', '#E9791E']],
    ['night', '深蓝夜', ['#0B0F14', '#151D28', '#FFB020']],
    ['mag', '杂志米白', ['#F6F3EC', '#1C2B24', '#2F6B4F']],
    ['paper', '宣纸朱红', ['#F3EDE1', '#A8322A', '#2B2118']],
    ['amber', '深色暖金', ['#14100C', '#1E1813', '#D9A24A']]
  ];
  const ACCENTS = [['gold', '琥珀金', '#FFB020'], ['teal', '青竹', '#1FC7A6'], ['blue', '电蓝', '#3B7BF6'], ['mag', '品红', '#FF2C55']];
  const M = { stats: null, info: null, storageKey: 0, adv: false, verTaps: 0, parseStats: null, exports: [], resume: [] };

  function setS(patch) {
    return window.api.invoke('settings:set', patch).then((s) => {
      YK.state.settings = s;
      return s;
    });
  }

  async function refreshStats() {
    try { M.stats = await window.api.invoke('storage:stats'); } catch (e) { M.stats = null; }
    const side = YK.$('#sideStorage');
    if (side && M.stats) {
      side.innerHTML = '已占用 <b>' + YK.fmtBytes(M.stats.usedBytes) + '</b><br>进行中 <b>' + (YK.state.tasks || []).filter((t) => ['waiting', 'downloading', 'muxing'].includes(t.status)).length + '</b> · 已完成 <b>' + M.stats.doneCount + '</b>';
    }
  }
  YK.refreshSideStorage = refreshStats;

  function showDetailModal(title, text) {
    const root = YK.$('#modalRoot');
    root.innerHTML = '<div class="modal-mask"><div class="modal" style="max-width:560px">' +
      '<h3>' + YK.esc(title) + '</h3>' +
      '<div class="mono small" style="white-space:pre-wrap;line-height:1.8;max-height:50vh;overflow:auto;color:var(--sub);user-select:text">' +
      YK.esc(text || '暂无记录') + '</div>' +
      '<div class="modal-actions"><button class="btn small primary" id="mdClose">知道了</button></div></div></div>';
    YK.$('#mdClose').onclick = () => { root.innerHTML = ''; };
    YK.$('.modal-mask').onclick = (e) => { if (e.target.classList.contains('modal-mask')) root.innerHTML = ''; };
  }

  async function render() {
    const root = YK.$('#pageRoot');
    await refreshStats();
    try { M.parseStats = await window.api.invoke('parse:stats'); } catch (e) { M.parseStats = null; }
    try { M.exports = await window.api.invoke('exports:list'); } catch (e) { M.exports = []; }
    try { M.resume = await window.api.invoke('exports:resume'); } catch (e) { M.resume = []; }
    const s = YK.state.settings || {};
    const st = M.stats || { usedBytes: 0, outputBytes: 0, cacheBytes: 0, cacheFiles: 0, doneCount: 0 };
    const info = M.info || {};
    const styleKey = s.styleKey || 'mist';
    const accentKey = s.themeKey || 'gold';
    const accentLocked = !!((window.YK_TOKENS || {}).styles || {})[styleKey] && !!window.YK_TOKENS.styles[styleKey].accent;
    const histCount = (YK.state.history || []).length;
    const ps = M.parseStats || { total: 0, summary: '暂无记录，解析时自动学习', detail: '' };
    const hasCustomApi = !!(s.customApi || '').trim();
    const showAdv = M.adv || hasCustomApi;

    let html = '<div class="page-head"><div><h1 class="page-title">我的</h1>' +
      '<div class="page-desc">外观主题、存储清理、解析设置与登录 Cookie</div></div></div>';

    let colLeft = '';
    let colRight = '';

    /* 存储 */
    colLeft += '<div class="card"><div class="card-title">存储与清理 <span class="hint">本地文件，不上传云端</span></div>' +
      '<div class="storage-bars">' +
      '<div class="storage-cell"><b>' + YK.fmtBytes(st.usedBytes) + '</b><span class="muted small">已占用</span></div>' +
      '<div class="storage-cell"><b>' + YK.fmtBytes(st.outputBytes) + '</b><span class="muted small">历史导出</span></div>' +
      '<div class="storage-cell"><b>' + YK.fmtBytes(st.cacheBytes) + '</b><span class="muted small">下载缓存 ' + (st.cacheFiles || 0) + ' 项</span></div>' +
      '</div>' +
      '<div class="set-row"><div><div class="set-label">自动清理过期导出</div><div class="set-desc">启动时自动清理 7 天前的导出与孤立下载分片</div></div>' +
      '<span class="switch' + (s.autoClean !== false ? ' on' : '') + '" id="mineAutoClean"></span></div>' +
      '<div class="row wrap" style="margin-top:12px;gap:8px">' +
      '<button class="btn small" id="mineClearCache">清理下载缓存</button>' +
      '<button class="btn small" id="mineClearOutputs">清理历史导出</button>' +
      '<button class="btn small ghost" id="mineRefresh">重新统计</button>' +
      '</div>' +
      '<div class="inline-note" style="margin-top:10px">下载目录：<span class="mono" style="user-select:text">' + YK.esc(info.downloadDir || '') + '</span><br>' +
      '输出目录：<span class="mono" style="user-select:text">' + YK.esc(info.outputDir || '') + '</span></div>' +
      '<div class="row wrap" style="margin-top:8px;gap:8px">' +
      '<button class="btn tiny ghost" id="mineOpenDl">打开下载目录</button>' +
      '<button class="btn tiny ghost" id="mineOpenOut">打开输出目录</button>' +
      '</div></div>';

    /* 最近导出 */
    const exps = M.exports || [];
    const resumables = M.resume || [];
    colLeft += '<div class="card"><div class="card-title">最近导出 <span class="hint">' + exps.length + ' 项 · 本机成片</span></div>';
    if (!exps.length) {
      colLeft += '<div class="muted small">暂无导出记录，处理完成的结果会自动出现在这里。</div>';
    } else {
      colLeft += '<div style="max-height:280px;overflow:auto">' + exps.slice(0, 20).map((x, i) =>
        '<div class="set-row" tabindex="0" data-exp-row data-exp-path="' + YK.esc(x.path) + '"><div style="min-width:0"><div style="overflow:hidden;text-overflow:ellipsis;white-space:nowrap">' +
        YK.esc(x.name || window.api.basename(x.path)) + '</div>' +
        '<div class="muted small">' + YK.fmtBytes(x.size || 0) + ' · ' + YK.fmtWhen(x.at) + (x.tool ? (' · ' + YK.esc(x.tool)) : '') + '</div></div>' +
        '<div class="row" style="gap:6px;flex:0 0 auto">' +
        '<button class="btn tiny" data-exp-open="' + YK.esc(x.path) + '">打开</button>' +
        '<button class="btn tiny ghost" data-exp-reveal="' + YK.esc(x.path) + '">定位</button>' +
        '<button class="btn tiny ghost" data-exp-del="' + YK.esc(x.path) + '">移除</button></div></div>').join('') + '</div>';
    }
    if (resumables.length) {
      colLeft += '<div class="inline-note" style="margin-top:10px">有 ' + resumables.length + ' 个未完成的分片压缩任务（' + YK.fmtBytes(resumables.reduce((a, b) => a + (b.bytes || 0), 0)) +
        '），回到「批量处理」用相同参数即可续跑。</div>' +
        '<div class="row wrap" style="margin-top:8px;gap:8px">' + resumables.map((r) =>
          '<button class="btn tiny ghost" data-exp-drop="' + YK.esc(r.key) + '">丢弃分片 ' + YK.esc(r.key.slice(0, 6)) + '</button>').join('') + '</div>';
    }
    colLeft += '<div class="row wrap" style="margin-top:10px;gap:8px">' +
      '<button class="btn tiny ghost" id="mineRefreshExports">刷新</button>' +
      (exps.length ? '<button class="btn tiny ghost" id="mineClearExports">清空记录</button>' : '') + '</div></div>';

    /* 外观 */
    colRight += '<div class="card"><div class="card-title">外观风格</div>' +
      '<div class="style-grid">' + STYLES.map(([k, n, cols]) =>
        '<div class="style-card' + (styleKey === k ? ' active' : '') + '" data-style="' + k + '">' +
        '<div class="style-swatch"><i style="background:' + cols[0] + '"></i><i style="background:' + cols[1] + '"></i><i style="background:' + cols[2] + '"></i></div>' +
        '<div class="style-name">' + n + '</div></div>').join('') + '</div>' +
      '<div class="row" style="margin-top:12px;justify-content:space-between"><span class="small sub">主色' + (accentLocked ? '（当前风格使用固定主色）' : '') + '</span></div>' +
      '<div class="accent-row">' + ACCENTS.map(([k, n, c]) =>
        '<div class="accent-dot' + (accentKey === k && !accentLocked ? ' active' : '') + '" data-accent="' + k + '" title="' + n + '" ' +
        'style="background:' + c + ';' + (accentLocked ? 'opacity:.35;cursor:not-allowed' : '') + '">' + (!accentLocked && accentKey === k ? '✓' : '') + '</div>').join('') + '</div>' +
      '<div class="inline-note" style="margin-top:10px">五套风格：晨雾浅色 / 深蓝夜 / 杂志米白 / 宣纸朱红 / 深色暖金。当前为 ' + YK.desktopLabel() + ' 布局。</div></div>';

    /* 桌面体验 */
    colRight += '<div class="card"><div class="card-title">桌面体验 <span class="hint">任务栏 / Dock</span></div>' +
      '<div class="set-row"><div><div class="set-label">完成时发送系统通知</div><div class="set-desc">下载或影音处理完成时提醒；窗口在前台时不打扰</div></div>' +
      '<span class="switch' + (s.notifyOnDone !== false ? ' on' : '') + '" id="mineNotifyDone"></span></div>' +
      '<div class="inline-note" style="margin-top:10px">下载与影音处理期间会在任务栏 / Dock 显示整体进度，全部结束后自动隐藏。</div></div>';

    /* 解析设置 */
    colLeft += '<div class="card"><div class="card-title">解析设置 <span class="hint">本地学习，不联网上报</span></div>' +
      '<div class="set-row"><div><div class="set-label">解析自动优化</div><div class="set-desc">' + YK.esc(ps.summary) + '</div></div>' +
      '<button class="btn tiny" id="mineStrategyDetail">查看评分</button></div>' +
      '<div class="set-row"><div><div class="set-label">解析诊断记录</div><div class="set-desc">最近 30 次解析的通道、耗时、域名与失败原因，仅存本机</div></div>' +
      '<button class="btn tiny" id="mineParseDiag">查看记录</button></div>' +
      '<div class="set-row"><div><div class="set-label">解析记录</div><div class="set-desc">最近解析过的链接保留 5 条，仅存在本机</div></div>' +
      '<button class="btn tiny" id="mineClearHistory" ' + (histCount === 0 ? 'disabled' : '') + '>清空记录' + (histCount ? ('（' + histCount + '）') : '') + '</button></div>' +
      '<div class="set-row"><div><div class="set-label">同时下载数</div><div class="set-desc">1-6 个任务并行，默认 2</div></div>' +
      '<select class="input" id="mineConcurrency" style="width:92px">' + [1, 2, 3, 4, 5, 6].map((n) =>
        '<option value="' + n + '"' + ((Number(s.concurrency) || 2) === n ? ' selected' : '') + '>' + n + ' 个</option>').join('') + '</select></div>' +
      '<div class="set-row"><div><div class="set-label">无水印优先</div><div class="set-desc">抖音等平台优先请求无水印原链</div></div>' +
      '<span class="switch' + (s.preferNoWatermark !== false ? ' on' : '') + '" id="minePrefer"></span></div>' +
      (showAdv ?
        '<div class="field" style="margin-top:12px"><label>自建解析接口（高级通道，可选，支持 {url} 占位符）</label>' +
        '<input class="input" id="mineCustomApi" placeholder="https://your-api.example.com/parse?url={url}" value="' + YK.esc(s.customApi || '') + '"></div>' +
        '<div class="inline-note" style="margin-top:6px">自建接口会与内置接口按成功率自动排序；失败时仍会回退内置通道。</div>'
        : '<div class="inline-note" style="margin-top:10px">高级解析通道：连续点击下方版本号 7 次解锁（也可在解析失败时通过「我的 · 解析设置」跳转）</div>') +
      '<div class="row" style="margin-top:12px;gap:8px"><button class="btn small primary" id="mineSaveParse">保存解析设置</button>' +
      '<button class="btn small ghost" id="mineReset">恢复默认设置</button></div></div>';

    /* Cookie 与登录 */
    colRight += '<div class="card"><div class="card-title">平台 Cookie 与登录 <span class="hint">用于高清档位 / 付费课程 / 风控兜底</span></div>' +
      '<div class="cookie-grid">' +
      cookieRow('cookieDouyin', '抖音 Cookie', '登录窗口', 'douyin') +
      cookieRow('cookieXhs', '小红书 Cookie', '登录窗口', 'xhs') +
      cookieRow('cookieKuaishou', '快手 Cookie', '', '') +
      cookieRow('cookieWeibo', '微博 Cookie', '登录窗口', 'weibo') +
      cookieRow('cookieXigua', '西瓜 Cookie', '登录窗口', 'xigua') +
      cookieRow('cookieBilibili', 'B站 Cookie', '登录窗口', 'bilibili') +
      cookieRow('cookieYoutube', 'YouTube Cookie', '登录窗口', 'youtube') +
      cookieRow('cookieCsdn', 'CSDN Cookie', '', '') +
      cookieRow('cookieBaidu', '百度文库 Cookie', '登录/验证', 'baidu') +
      '</div>' +
      '<div class="row wrap" style="margin-top:12px;gap:8px"><button class="btn small primary" id="mineSaveCookie">保存 Cookie</button>' +
      '<button class="btn small ghost" id="mineClearCookie">清空全部 Cookie</button></div>' +
      '<div class="inline-note" style="margin-top:8px">「登录窗口」会打开对应平台官方登录页，登录后关闭窗口即可自动抓取会话 Cookie 并回填。解析成功后也会自动复用会话登录态。</div></div>';

    html += '<div class="mine-grid">' +
      '<div class="mine-col">' + colLeft + '</div>' +
      '<div class="mine-col">' + colRight + '</div>';

    /* 关于 */
    html += '<div class="about-card" style="grid-column:1/-1"><div class="about-logo">映</div>' +
      '<div class="grow"><div style="font-size:16px;font-weight:650">映刻 · ' + YK.desktopLabel() + '</div>' +
      '<div class="inline-note" style="margin-top:4px">由最新鸿蒙版 tvjiexi 同步升级：支持 30+ 平台链接解析（抖音/快手/小红书/B站/微博/西瓜/YouTube/CSDN/百度文库/X(推特)/Tumblr/Instagram/TikTok/腾讯视频/Vimeo/AcFun/好看/头条等）+ 批量解析 + 影音工具箱（剪辑/压缩转换/拼接/去水印/裁剪/封面）。' +
      '<span id="mineVersion" style="cursor:pointer;user-select:none">版本 v' + (info.version || '1.0.28') + '</span> · ' + (window.__YK_TAURI_MODE__ ? 'Tauri (Rust) + ffmpeg 内核' : 'Electron + ffmpeg 内核') + '</div></div>' +
      '<div class="about-side"><button class="btn small primary" id="mineCheckUpdate">检查更新</button>' +
      '<div class="inline-note" id="mineUpdateHint" style="margin-top:6px;text-align:center">' + '支持应用内下载并自动安装' + '</div>' +
      '<button class="btn small" id="mineCheckRules" style="margin-top:10px">更新解析规则</button>' +
      '<div class="inline-note" id="mineRulesHint" style="margin-top:6px;text-align:center">规则加载中…</div></div></div>';

    html += '</div>';
    root.innerHTML = html;
    bind();
  }

  function cookieRow(key, label, btnLabel, platform) {
    const s = YK.state.settings || {};
    return '<div class="cookie-item"><label>' + label + '</label>' +
      '<input class="input" data-ckey="' + key + '" value="' + YK.esc(s[key] || '') + '" placeholder="可直接粘贴 Cookie 字符串">' +
      (btnLabel ? '<button class="btn small" data-login="' + platform + '">' + btnLabel + '</button>' : '') + '</div>';
  }

  function refreshUpdateUi() {
    const hint = YK.$('#mineUpdateHint');
    const btn = YK.$('#mineCheckUpdate');
    if (!hint) return;
    const u = YK.state.updateInfo;
    if (u && u.hasUpdate) {
      hint.innerHTML = '发现新版本 <b style="color:var(--accent2)">v' + YK.esc(u.latest) + '</b>';
      if (btn) btn.textContent = '立即更新';
    } else {
      hint.textContent = '应用内检查并一键安装';
      if (btn) btn.textContent = '检查更新';
    }
  }

  async function refreshRulesUi() {
    const hint = YK.$('#mineRulesHint');
    if (!hint) return;
    let st;
    try { st = await window.api.invoke('rules:status'); } catch (e) { st = null; }
    if (!st) { hint.textContent = '规则状态读取失败'; return; }
    const cnt = (st.platformCount || 0) + ' 平台 · ' + (st.patternCount || 0) + ' 条提取规则';
    hint.textContent = '规则 v' + (st.version || '内置') + ' · ' + cnt + (st.source ? ' · ' + st.source : '');
  }

  function bind() {
    YK.$$('[data-exp-open]').forEach((el) => {
      el.onclick = async () => {
        const r = await window.api.invoke('exports:open', el.getAttribute('data-exp-open'));
        if (!r || !r.ok) YK.toast('打开失败，文件可能已被移动', 'err');
      };
    });
    YK.$$('[data-exp-reveal]').forEach((el) => {
      el.onclick = () => window.api.invoke('exports:reveal', el.getAttribute('data-exp-reveal'));
    });
    YK.$$('[data-exp-del]').forEach((el) => {
      el.onclick = async () => { await window.api.invoke('exports:remove', el.getAttribute('data-exp-del')); render(); };
    });
    YK.$$('[data-exp-drop]').forEach((el) => {
      el.onclick = async () => {
        const k = el.getAttribute('data-exp-drop');
        const ok = await YK.confirm('丢弃分片', '将删除该任务已完成的分片，之后无法续跑（不影响已导出的成片）。', '丢弃');
        if (!ok) return;
        await window.api.invoke('exports:dropResume', k);
        render();
      };
    });
    const rexp = YK.$('#mineRefreshExports');
    if (rexp) rexp.onclick = () => render();
    const cexp = YK.$('#mineClearExports');
    if (cexp) cexp.onclick = async () => {
      const ok = await YK.confirm('清空导出记录', '只清空列表记录，不删除任何文件。', '清空');
      if (!ok) return;
      await window.api.invoke('exports:clear');
      render();
    };
    YK.$('#mineRefresh').onclick = () => render();
    YK.$('#mineClearCache').onclick = async () => {
      const st = M.stats || {};
      const ok = await YK.confirm('清理下载缓存', '将清理未被任务引用的下载分片与临时文件（约 ' + YK.fmtBytes(st.cacheBytes || 0) + '，' + (st.cacheFiles || 0) + ' 项），不影响已完成的任务。', '清理');
      if (!ok) return;
      const r = await window.api.invoke('storage:clearCache');
      YK.toast('已清理下载缓存，释放 ' + YK.fmtBytes(r.freed || 0), 'ok');
      render();
    };
    YK.$('#mineClearOutputs').onclick = async () => {
      const st = M.stats || {};
      const ok = await YK.confirm('清理历史导出', '将删除「输出目录」中所有工具处理结果文件（约 ' + YK.fmtBytes(st.outputBytes || 0) + '），不影响已下载的视频。', '清空');
      if (!ok) return;
      const r = await window.api.invoke('storage:clearOutputs');
      YK.toast('已清理历史导出，释放 ' + YK.fmtBytes(r.freed || 0), 'ok');
      render();
    };
    YK.$('#mineOpenDl').onclick = () => window.api.invoke('shell:openPath', (M.info || {}).downloadDir || '');
    YK.$('#mineOpenOut').onclick = () => window.api.invoke('shell:openPath', (M.info || {}).outputDir || '');

    YK.$('#mineStrategyDetail').onclick = async () => {
      let ps;
      try { ps = await window.api.invoke('parse:stats'); } catch (e) { ps = { detail: '', total: 0 }; }
      if (!ps.total) { showDetailModal('解析自动优化', '还没有解析记录。\n每次解析会按平台记录各通道的成功/失败并打分（成功 +2，失败 -1），下一次解析优先尝试评分高的通道，失败会自动回退其他通道。'); return; }
      const root = YK.$('#modalRoot');
      root.innerHTML = '<div class="modal-mask"><div class="modal" style="max-width:560px">' +
        '<h3>解析策略评分</h3>' +
        '<div class="mono small" style="white-space:pre-wrap;line-height:1.9;max-height:46vh;overflow:auto;color:var(--sub);user-select:text">' + YK.esc(ps.detail || '暂无') + '</div>' +
        '<div class="modal-actions"><button class="btn small ghost" id="mdReset">重置评分</button>' +
        '<button class="btn small primary" id="mdClose">关闭</button></div></div></div>';
      YK.$('#mdClose').onclick = () => { root.innerHTML = ''; };
      YK.$('#mdReset').onclick = async () => {
        await window.api.invoke('parse:resetStats');
        root.innerHTML = '';
        YK.toast('已重置解析评分', 'ok');
        render();
      };
      YK.$('.modal-mask').onclick = (e) => { if (e.target.classList.contains('modal-mask')) root.innerHTML = ''; };
    };
    YK.$('#mineParseDiag').onclick = async () => {
      let lines = [];
      try { lines = await window.api.invoke('parse:diag'); } catch (e) { lines = []; }
      if (!lines || !lines.length) {
        showDetailModal('解析诊断记录', '还没有诊断记录。\n每次解析会记录使用的通道、耗时、域名和失败原因（只保留最近 30 条），用于判断是接口改版、登录失效还是网络问题。');
        return;
      }
      const root = YK.$('#modalRoot');
      root.innerHTML = '<div class="modal-mask"><div class="modal" style="max-width:600px">' +
        '<h3>解析诊断记录（最近 ' + lines.length + ' 次）</h3>' +
        '<div class="mono small" style="white-space:pre-wrap;line-height:1.9;max-height:46vh;overflow:auto;color:var(--sub);user-select:text">' + YK.esc(lines.join('\n')) + '</div>' +
        '<div class="modal-actions"><button class="btn small primary" id="mdClose">关闭</button></div></div></div>';
      YK.$('#mdClose').onclick = () => { root.innerHTML = ''; };
      YK.$('.modal-mask').onclick = (e) => { if (e.target.classList.contains('modal-mask')) root.innerHTML = ''; };
    };
    YK.$('#mineClearHistory').onclick = async () => {
      const ok = await YK.confirm('清空解析记录', '将清空最近解析过的链接记录（不影响下载任务与 Cookie）。', '清空');
      if (!ok) return;
      await window.api.invoke('history:clear');
      YK.state.history = [];
      YK.toast('解析记录已清空', 'ok');
      render();
    };

    YK.$$('[data-style]').forEach((el) => el.onclick = async () => {
      const k = el.getAttribute('data-style');
      await setS({ styleKey: k });
      if (YK.applyTheme) YK.applyTheme();
      render();
    });
    YK.$$('[data-accent]').forEach((el) => el.onclick = async () => {
      const s = YK.state.settings || {};
      if (!!((window.YK_TOKENS || {}).styles || {})[s.styleKey || 'mist'] && !!window.YK_TOKENS.styles[s.styleKey || 'mist'].accent) { YK.toast('当前风格使用固定主色，切换到「深蓝夜」可自定义主色', 'err'); return; }
      await setS({ themeKey: el.getAttribute('data-accent') });
      if (YK.applyTheme) YK.applyTheme();
      render();
    });

    YK.$('#mineSaveParse').onclick = async () => {
      const patch = { concurrency: Number(YK.$('#mineConcurrency').value) || 2 };
      const apiEl = YK.$('#mineCustomApi');
      if (apiEl) patch.customApi = (apiEl.value || '').trim();
      await setS(patch);
      YK.toast('解析设置已保存', 'ok');
    };
    YK.$('#minePrefer').onclick = async () => {
      const cur = YK.state.settings.preferNoWatermark !== false;
      await setS({ preferNoWatermark: !cur });
      render();
    };
    YK.$('#mineAutoClean').onclick = async () => {
      const cur = YK.state.settings.autoClean !== false;
      await setS({ autoClean: !cur });
      render();
    };
    const notifySw = YK.$('#mineNotifyDone');
    if (notifySw) notifySw.onclick = async () => {
      const cur = YK.state.settings.notifyOnDone !== false;
      await setS({ notifyOnDone: !cur });
      render();
    };
    YK.$('#mineReset').onclick = async () => {
      const ok = await YK.confirm('恢复默认设置', '将重置外观、解析设置与 Cookie（不改动下载任务和文件）。', '重置');
      if (!ok) return;
      YK.state.settings = await window.api.invoke('settings:reset');
      if (YK.applyTheme) YK.applyTheme();
      YK.toast('已恢复默认设置', 'ok');
      render();
    };

    YK.$('#mineSaveCookie').onclick = async () => {
      const patch = {};
      YK.$$('[data-ckey]').forEach((el) => { patch[el.getAttribute('data-ckey')] = (el.value || '').trim(); });
      await setS(patch);
      YK.toast('Cookie 已保存', 'ok');
    };
    YK.$('#mineClearCookie').onclick = async () => {
      await setS({ cookieDouyin: '', cookieXhs: '', cookieKuaishou: '', cookieWeibo: '', cookieXigua: '', cookieBilibili: '', cookieCsdn: '', cookieYoutube: '', cookieBaidu: '' });
      render();
      YK.toast('已清空全部 Cookie', 'ok');
    };
    YK.$$('[data-login]').forEach((el) => el.onclick = async () => {
      const platform = el.getAttribute('data-login');
      el.disabled = true; el.textContent = '请在弹出的窗口登录…';
      const r = await window.api.invoke('auth:login', platform);
      if (r && r.ok) {
        YK.state.settings = await window.api.invoke('settings:get');
        YK.toast('登录 Cookie 已获取并保存', 'ok');
      } else {
        YK.toast((r && r.error) || '未获取到 Cookie', 'err');
      }
      render();
    });
    refreshUpdateUi();
    const checkBtn = YK.$('#mineCheckUpdate');
    if (checkBtn) checkBtn.onclick = () => {
      if (YK.update && YK.update.runCheck) YK.update.runCheck(false);
    };
    const rulesBtn = YK.$('#mineCheckRules');
    if (rulesBtn) rulesBtn.onclick = async () => {
      rulesBtn.disabled = true;
      const oldText = rulesBtn.textContent;
      rulesBtn.textContent = '检查中…';
      let r;
      try { r = await window.api.invoke('rules:check'); } catch (e) { r = { ok: false, error: (e && e.message) || String(e) }; }
      rulesBtn.disabled = false;
      rulesBtn.textContent = oldText;
      if (r && r.ok) {
        YK.toast(r.updated ? ('解析规则已更新至 ' + r.version) : '解析规则已是最新', 'ok');
      } else {
        YK.toast((r && r.error) || '规则更新失败', 'err');
      }
      refreshRulesUi();
    };
    refreshRulesUi();
    const ver = YK.$('#mineVersion');
    if (ver) ver.onclick = () => {
      if (M.adv) return;
      M.verTaps++;
      if (M.verTaps >= 7) {
        M.adv = true;
        YK.toast('已解锁高级解析通道', 'ok');
        render();
      } else {
        YK.toast('再点击 ' + (7 - M.verTaps) + ' 次解锁高级解析通道', 'ok');
      }
    };
  }

  YK.minePage = {
    render,
    refreshUpdateUi,
    async init() {
      try { M.info = await window.api.invoke('app:info'); } catch (e) { M.info = {}; }
      YK.state.appInfo = M.info;
    }
  };
})();