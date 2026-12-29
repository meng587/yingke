/* 解析下载页 */
(function () {
  const YK = window.YK;
  const P = YK.parseState = {
    text: '', parsing: false, tip: '', item: null, selVariant: 0,
    selImages: new Set(), selParts: new Set(), error: '', errorMeta: null,
    batch: { running: false, total: 0, done: 0, ok: 0, fail: 0, stop: false, note: '' },
    failedLinks: [], probes: {}, probeToken: 0
  };
  const MAX_BATCH = 20;
  const PLAT_DESC = '支持抖音 / 快手 / 小红书 / B站 / 微博 / YouTube / 百度文库 / TikTok 等 30+ 平台 · 多链接可批量解析';

  function allUrls(text) {
    const out = [];
    const re = /https?:\/\/[A-Za-z0-9\-._~:/?#\[\]@!$&'()*+,;=%]+/g;
    let m;
    while ((m = re.exec(String(text || ''))) !== null) {
      let u = m[0].replace(/[),.;，。；！!）】\]}>'"”’]+$/g, '');
      if (u.length > 10 && out.indexOf(u) < 0) out.push(u);
    }
    return out;
  }

  function cookieFor(platform) {
    const s = YK.state.settings || {};
    if (platform === 'douyin') return s.cookieDouyin || '';
    if (platform === 'xhs') return s.cookieXhs || '';
    if (platform === 'kuaishou') return s.cookieKuaishou || '';
    if (platform === 'bilibili') return s.cookieBilibili || '';
    if (platform === 'csdn') return s.cookieCsdn || '';
    if (platform === 'weibo') return s.cookieWeibo || '';
    if (platform === 'xigua') return s.cookieXigua || '';
    if (platform === 'wenku') return s.cookieBaidu || '';
    return '';
  }

  function clearResult() {
    P.item = null; P.selVariant = 0; P.selImages = new Set(); P.selParts = new Set();
    P.error = ''; P.errorMeta = null; P.probes = {};
  }

  function fillFromHistory(link) {
    P.text = link;
    clearResult();
    render();
  }

  function renderGuide() {
    if (P.item || P.parsing || P.batch.running) return '';
    return '<div class="guide-strip">' +
      '<div class="guide-item"><span class="guide-no">01</span><div class="guide-text"><b>粘贴链接或分享文案</b><span>自动识别平台，支持最多 20 条批量解析</span></div></div>' +
      '<div class="guide-item"><span class="guide-no">02</span><div class="guide-text"><b>选择清晰度与资源</b><span>视频、图文、无水印原链与分片按需选择</span></div></div>' +
      '<div class="guide-item"><span class="guide-no">03</span><div class="guide-text"><b>下载并继续创作</b><span>下载后可直接剪辑、去水印、压缩导出</span></div></div>' +
      '</div>';
  }

  function renderHistory() {
    const list = YK.state.history || [];
    if (!list.length) return '';
    return '<div class="history">' +
      '<div class="row between" style="margin-bottom:8px"><div class="muted small">最近解析</div>' +
      '<button class="btn tiny ghost" id="historyClear">清空记录</button></div>' +
      list.slice(0, 5).map((u) => '<div class="history-item" tabindex="0" data-url="' + YK.esc(u) + '">' +
        '<span class="mono">' + YK.esc(u) + '</span>' +
        '<button class="btn tiny ghost" data-copy="' + YK.esc(u) + '" title="复制解析地址" style="padding:2px 7px;flex:0 0 auto">复制</button>' +
        '<button class="btn tiny ghost" data-del="' + YK.esc(u) + '" title="删除这条记录" style="padding:2px 7px;flex:0 0 auto">✕</button></div>').join('') + '</div>';
  }

  function renderDoc(item) {
    if (!item.docText) return '';
    const text = String(item.docText);
    const limit = P.docExpanded ? text.length : 1800;
    const preview = text.length > limit ? (text.slice(0, limit) + '\n…') : text;
    const fs = P.docFont || 15;
    return '<div class="doc-preview">' +
      '<div class="row between" style="margin-bottom:8px;gap:10px;flex-wrap:wrap"><div class="card-title" style="margin:0">文档正文预览 <span class="hint">共 ' +
      text.replace(/\s+/g, '').length + ' 字' + (!P.docExpanded && text.length > 1800 ? '，以下为前 1800 字' : '') + '</span></div>' +
      '<div class="doc-toolbar">' +
      '<button class="btn small ghost" id="docFontDown" title="缩小字号">A-</button>' +
      '<span class="muted small" style="min-width:28px;text-align:center">' + fs + '</span>' +
      '<button class="btn small ghost" id="docFontUp" title="放大字号">A+</button>' +
      (text.length > 1800 ? '<button class="btn small ghost" id="docExpand">' + (P.docExpanded ? '收起' : '展开全文') + '</button>' : '') +
      '<button class="btn small ghost" id="copyDocText">复制全文</button>' +
      '<button class="btn small primary" id="dlDocText">' + YK.icons.download + ' 保存 TXT</button>' +
      '<button class="btn small primary" id="dlDocMd">' + YK.icons.download + ' 保存 MD</button>' +
      '</div></div>' +
      '<pre class="doc-text" id="docTextPre" style="font-size:' + fs + 'px;line-height:' + (fs + 9) + 'px;max-height:' + (P.docExpanded ? '560px' : '300px') + '">' + YK.esc(preview) + '</pre></div>';
  }

  function renderImages(item) {
    if (!item.images || !item.images.length) return '';
    const cells = item.images.map((u, i) => {
      const sel = P.selImages.has(i);
      return '<div class="img-cell' + (sel ? ' selected' : '') + '" data-img="' + i + '">' +
        '<img src="' + YK.esc(u) + '" referrerpolicy="no-referrer" onerror="this.style.opacity=0.15">' +
        '<div class="img-check">' + (sel ? '✓' : '') + '</div></div>';
    }).join('');
    const imgTitle = item.platform === 'wenku' ? '文档页面图片' : (item.platform === 'doc88' ? '道客巴巴试读页图片' : '图文图片');
    return '<div class="row between" style="margin-top:16px"><div class="card-title" style="margin:0">' + imgTitle + ' <span class="hint">' +
      item.images.length + ' 张，点击勾选</span></div>' +
      '<button class="btn small primary" id="dlImages" ' + (P.selImages.size === 0 ? 'disabled' : '') + '>' +
      YK.icons.download + ' 下载所选图片（' + P.selImages.size + '）</button></div>' +
      '<div class="img-grid">' + cells + '</div>';
  }

  function renderCollection(item) {
    if (!item.collection || item.collection.length <= 1) return '';
    const rows = item.collection.map((part, i) => {
      const sel = P.selParts.has(i);
      return '<div class="collect-item">' +
        '<div class="img-check" data-part-check="' + i + '" style="width:18px;height:18px;border-radius:5px;border:1.5px solid ' +
        (sel ? 'var(--accent)' : 'var(--line2)') + ';background:' + (sel ? 'var(--accent)' : 'transparent') +
        ';display:grid;place-items:center;color:var(--on-accent);font-size:11px;cursor:pointer;flex:0 0 18px">' + (sel ? '✓' : '') + '</div>' +
        '<div class="c-idx">' + (i + 1) + '</div>' +
        '<div class="c-title" title="' + YK.esc(part.title) + '">' + YK.esc(part.title || ('第 ' + (i + 1) + ' 集')) + '</div>' +
        '<div class="c-dur">' + (part.durationSec ? YK.fmtDur(part.durationSec) : (part.page ? ('P' + part.page) : '')) + '</div>' +
        '<button class="btn tiny" data-part-dl="' + i + '">下载</button></div>';
    }).join('');
    const allSel = P.selParts.size === item.collection.length;
    return '<div class="collect-head"><div class="card-title" style="margin:0">' +
      YK.esc(item.collectionTitle || '合集') + ' <span class="hint">共 ' + item.collection.length + ' 集</span></div>' +
      '<div class="row"><button class="btn tiny ghost" id="toggleAllParts">' + (allSel ? '取消全选' : '全选') + '</button>' +
      '<button class="btn small" id="dlPartsAll" ' + (P.batchBusy ? 'disabled' : '') + '>' +
      (P.batchBusy ? '正在加入…' : ('全部下载（' + item.collection.length + '）')) + '</button>' +
      '<button class="btn small primary" id="dlParts" ' + (P.batchBusy || P.selParts.size === 0 ? 'disabled' : '') + '>' +
      (P.batchBusy ? '正在加入…' : ('下载所选（' + P.selParts.size + '）')) + '</button></div></div>' +
      '<div class="muted small" style="margin:6px 0 8px">选集可一次加入下载队列；每集将自动解析当前可用的最高画质</div>' +
      '<div class="collect-list">' + rows + '</div>';
  }

  function renderError() {
    const meta = P.errorMeta || {};
    const plat = meta.platform && meta.platform !== 'generic' ? YK.platformLabel({ platform: meta.platform }) : '';
    let html = '<div class="card result-card" style="border-color:rgba(255,90,90,.35)">' +
      '<div class="row wrap" style="gap:10px">' +
      '<span class="badge red">解析失败</span>' +
      (plat ? '<span class="badge neutral">' + YK.esc(plat) + '</span>' : '') +
      '</div><div style="margin-top:10px;color:var(--sub);font-size:13px;line-height:1.7;user-select:text">' +
      YK.esc(P.error) + '</div>' +
      '<div class="result-actions" style="margin-top:14px">';
    html += '<button class="btn small primary" id="retryParseBtn">重试解析</button>';
    if (meta.canLogin) {
      const loginText = meta.platform === 'wenku'
        ? (meta.hasCookie ? '重新验证/登录' : '弹出页面验证/登录')
        : (meta.hasCookie ? '重新登录' : '弹出页面登录');
      html += '<button class="btn small" id="loginParseBtn">' + loginText + '</button>';
    }
    html += '<button class="btn small" id="goMineBtn">我的 · 解析设置</button>';
    if (meta.raw) html += '<button class="btn small ghost" id="copyErrBtn">复制错误信息</button>';
    html += '</div></div>';
    return html;
  }

  function renderFailedLinks() {
    if (!P.failedLinks.length || P.batch.running) return '';
    let html = '<div class="card" style="margin-top:14px;border-color:rgba(255,138,61,.35)">' +
      '<div class="row between"><div class="card-title" style="margin:0">未完成的链接 <span class="hint">' + P.failedLinks.length + ' 条</span></div>' +
      '<button class="btn small primary" id="retryFailedBtn">仅重试失败 ' + P.failedLinks.length + ' 条</button></div>' +
      '<div style="margin-top:10px">';
    P.failedLinks.slice(0, 8).forEach((f) => {
      html += '<div style="padding:6px 0;border-bottom:1px solid var(--line)">' +
        '<div class="mono small" style="word-break:break-all">' + YK.esc(f.url) + '</div>' +
        '<div class="muted small" style="margin-top:2px">' + YK.esc(f.error || '解析失败') + '</div></div>';
    });
    if (P.failedLinks.length > 8) html += '<div class="muted small" style="margin-top:6px">其余 ' + (P.failedLinks.length - 8) + ' 条已填回输入框</div>';
    html += '</div></div>';
    return html;
  }

  function renderResult() {
    if (P.error) return renderError();
    const item = P.item;
    if (!item) return '';
    const color = YK.platformColor(item.platform);
    let html = '<div class="card result-card">';
    html += '<div class="result-hero">';
    html += '<div class="result-cover" style="' + (item.cover ? "background-image:url('" + YK.esc(item.cover) + "')" : '') + '">';
    if (item.cover) html += '<img src="' + YK.esc(item.cover) + '" referrerpolicy="no-referrer" onerror="this.style.display=\'none\'">';
    html += '<span class="badge cover-badge" style="background:' + color + ';border-color:' + color + ';color:#fff">' +
      YK.esc(YK.platformLabel(item)) + '</span>';
    if (item.durationSec > 0) html += '<span class="cover-dur">' + YK.fmtDur(item.durationSec) + '</span>';
    html += '</div><div class="grow">';
    html += '<div class="result-title">' + YK.esc(item.title || '未命名视频') + '</div>';
    const metaLabel = (item.platform === 'wenku' || item.platform === 'doc88') ? (item.platformName || (item.platform === 'wenku' ? '百度文库文档' : '道客巴巴文档')) : ((item.images && item.images.length > 0 && !item.videoUrl) ? '图文' : (item.platformName || ''));
    html += '<div class="result-meta">' + (item.author ? ('作者：' + YK.esc(item.author) + ' · ') : '') +
      YK.esc(metaLabel) + (item.rawHint ? (' · ' + YK.esc(item.rawHint)) : '') + '</div>';
    html += '<div class="row wrap" style="margin-top:10px">';
    if (item.noWatermark) html += '<span class="badge green">已去水印</span>';
    if (item.variants && item.variants.length) html += '<span class="badge neutral">' + item.variants.length + ' 个清晰度可选</span>';
    if (item.docText) html += '<span class="badge">文档 · ' + String(item.docText).replace(/\s+/g, '').length + ' 字</span>';
    if (item.images && item.images.length) html += '<span class="badge">' + ((item.platform === 'wenku' || item.platform === 'doc88') ? '页面图片 · ' : '图文 · ') + item.images.length + ' 张</span>';
    if (item.videoUrl) html += '<span class="badge neutral mono" id="copyUrlBtn" style="cursor:pointer" title="点击复制直链">复制直链</span>';
    html += '</div></div></div>';

    if (item.variants && item.variants.length) {
      html += '<div class="variant-list">';
      item.variants.forEach((v, i) => {
        const pr = P.probes[i];
        const probe = pr ? (' · ' + YK.fmtBytes(pr.size) + (pr.width && pr.height ? (' · ' + pr.width + '×' + pr.height) : '')) : '';
        html += '<div class="variant-item' + (i === P.selVariant ? ' active' : '') + '" data-variant="' + i + '">' +
          '<div class="variant-radio"></div><div class="variant-label">' + YK.esc(v.label) +
          '<span class="muted small" id="varProbe' + i + '">' + YK.esc(probe) + '</span></div>' +
          '<div class="variant-tag">' + (i === 0 ? '推荐' : '') + '</div></div>';
      });
      html += '</div>';
    }

    if (item.hint) {
      html += '<div class="card" style="margin-top:12px;border-color:rgba(255,168,60,.35);display:flex;align-items:center;gap:12px;justify-content:space-between">' +
        '<div style="font-size:13px;line-height:1.6;color:var(--sub)">' + YK.esc(item.hint) + '</div>' +
        '<button class="btn small primary" id="loginParseBtn" style="flex:none">登录 B 站</button></div>';
    }
    html += renderDoc(item);
    html += renderImages(item);
    html += renderCollection(item);

    html += '<div class="result-actions">';
    if (item.videoUrl || (item.variants && item.variants.length)) {
      html += '<button class="btn primary" id="dlBtn">' + YK.icons.download + ' 下载到本地</button>';
    }
    html += '<button class="btn" id="copySourceBtn">' + YK.icons.copy + ' 复制原链接</button>';
    html += '<button class="btn ghost" id="reparseBtn">重新解析</button>';
    html += '</div></div>';
    return html;
  }

  function renderBatchBar() {
    const b = P.batch;
    if (!b.running && !b.note) return '';
    const pct = b.total > 0 ? Math.round(b.done / b.total * 100) : 0;
    return '<div class="parse-progress" style="display:block">' +
      '<div class="row between" style="gap:12px">' +
      '<div class="row" style="gap:10px"><span class="spinner"></span><span id="batchNoteText">' +
      YK.esc(b.note || ('批量解析 ' + b.done + '/' + b.total)) + '</span></div>' +
      (b.running ? '<button class="btn tiny" id="stopBatchBtn">停止</button>' : '') +
      '</div>' +
      '<div style="height:4px;background:var(--line);border-radius:99px;margin-top:10px;overflow:hidden">' +
      '<div style="height:100%;width:' + pct + '%;background:var(--accent);transition:width .2s"></div></div>' +
      '<div class="muted small" style="margin-top:6px">成功 ' + b.ok + ' · 失败 ' + b.fail + ' · 共 ' + b.total + ' 条</div>' +
      '</div>';
  }

  function render() {
    const settings = YK.state.settings || {};
    const prefer = settings.preferNoWatermark !== false;
    const urls = allUrls(P.text);
    const multi = urls.length >= 2 && !P.parsing;
    const root = YK.$('#pageRoot');
    root.innerHTML = '<div class="page-head"><div><h1 class="page-title">解析下载</h1>' +
      '<div class="page-desc">' + PLAT_DESC + '</div></div>' +
      '<div class="page-actions"><span class="badge neutral">' + YK.desktopLabel() + '</span></div></div>' +

      '<div class="parse-box">' +
      '<textarea class="parse-input" id="parseInput" placeholder="在这里粘贴分享链接或分享文案…&#10;可一次粘贴多条链接（最多 20 条）批量解析；例如：https://v.douyin.com/xxxxx/ 复制此链接，打开抖音搜索…">' + YK.esc(P.text) + '</textarea>' +
      (urls.length >= 2 ? '<div class="muted small" style="margin:8px 2px 0">检测到 ' + Math.min(urls.length, MAX_BATCH) + ' 条链接' + (urls.length > MAX_BATCH ? ('（超出 ' + MAX_BATCH + ' 条的部分请分批处理）') : '') + '，将依次解析并自动加入下载</div>' : '') +
      '<div class="parse-foot">' +
      '<div class="row" style="gap:14px">' +
      '<button class="btn small" id="pasteBtn" ' + (P.batch.running ? 'disabled' : '') + '>' + YK.icons.paste + ' 粘贴</button>' +
      '<button class="btn small ghost" id="clearBtn" ' + (P.batch.running ? 'disabled' : '') + '>' + YK.icons.clear + ' 清空</button>' +
      '<div class="paste-tip"><span class="switch' + (prefer ? ' on' : '') + '" id="preferSwitch"></span>无水印优先</div>' +
      '<span class="paste-tip" style="opacity:.7">' + (YK.isMac() ? '⌘ + Enter 快速解析' : 'Ctrl + Enter 快速解析') + '</span>' +
      '</div>' +
      '<button class="btn primary" id="parseBtn" ' + (P.parsing ? 'disabled' : '') + ' style="height:42px;padding:0 28px">' +
      (P.parsing ? '<span class="spinner" style="width:15px;height:15px;border-width:2px"></span>' + (P.batch.running ? ('批量解析 ' + P.batch.done + '/' + P.batch.total + '…') : '解析中…') :
        (multi ? ('批量解析 ' + Math.min(urls.length, MAX_BATCH) + ' 条') : '开始解析')) + '</button>' +
      '</div></div>' +

      (P.parsing && !P.batch.running ? '<div class="parse-progress"><span class="spinner"></span><span id="parseTip">' + YK.esc(P.tip || '正在解析链接…') + '</span></div>' : '') +
      renderBatchBar() +
      renderResult() +
      renderFailedLinks() +
      renderGuide() +
      renderHistory();

    const ta = YK.$('#parseInput');
    if (ta) {
      ta.addEventListener('input', () => {
        P.text = ta.value;
        const btn = YK.$('#parseBtn');
        if (btn && !P.parsing) {
          const n = allUrls(P.text).length;
          btn.textContent = n >= 2 ? ('批量解析 ' + Math.min(n, MAX_BATCH) + ' 条') : '开始解析';
        }
      });
      ta.addEventListener('keydown', (e) => {
        if ((e.ctrlKey || e.metaKey) && e.key === 'Enter') startParse();
      });
    }
    YK.$('#pasteBtn') && (YK.$('#pasteBtn').onclick = async () => {
      if (P.batch.running) return;
      try {
        const txt = await window.api.invoke('clip:read');
        if (!txt || !txt.trim()) { YK.toast('剪贴板是空的', 'err'); return; }
        P.text = txt.trim();
        clearResult(); P.failedLinks = [];
        render();
        startParse();
      } catch (e) { YK.toast('读取剪贴板失败', 'err'); }
    });
    YK.$('#clearBtn') && (YK.$('#clearBtn').onclick = () => {
      if (P.batch.running) return;
      P.text = ''; clearResult(); P.failedLinks = []; P.batch.note = '';
      render();
      const t = YK.$('#parseInput'); if (t) t.focus();
    });
    YK.$('#preferSwitch') && (YK.$('#preferSwitch').onclick = async () => {
      const cur = YK.state.settings.preferNoWatermark !== false;
      YK.state.settings = await window.api.invoke('settings:set', { preferNoWatermark: !cur });
      render();
    });
    YK.$('#parseBtn') && (YK.$('#parseBtn').onclick = () => startParse());
    YK.$('#stopBatchBtn') && (YK.$('#stopBatchBtn').onclick = () => {
      P.batch.stop = true;
      P.batch.note = '将在当前链接完成后停止…';
      const el = YK.$('#batchNoteText'); if (el) el.textContent = P.batch.note;
    });

    // 结果交互
    YK.$$('[data-variant]').forEach((el) => {
      el.onclick = () => { P.selVariant = Number(el.getAttribute('data-variant')); render(); };
    });
    YK.$$('[data-img]').forEach((el) => {
      el.onclick = () => {
        const i = Number(el.getAttribute('data-img'));
        if (P.selImages.has(i)) P.selImages.delete(i); else P.selImages.add(i);
        render();
      };
    });
    YK.$$('[data-part-check]').forEach((el) => {
      el.onclick = (e) => {
        e.stopPropagation();
        const i = Number(el.getAttribute('data-part-check'));
        if (P.selParts.has(i)) P.selParts.delete(i); else P.selParts.add(i);
        render();
      };
    });
    YK.$$('[data-part-dl]').forEach((el) => {
      el.onclick = async () => {
        const i = Number(el.getAttribute('data-part-dl'));
        await downloadPart(i);
      };
    });
    YK.$('#toggleAllParts') && (YK.$('#toggleAllParts').onclick = () => {
      const n = P.item.collection.length;
      if (P.selParts.size === n) P.selParts = new Set(); else P.selParts = new Set(Array.from({ length: n }, (_, i) => i));
      render();
    });
    const batchParts = async (indices) => {
      if (P.batchBusy) return;
      P.batchBusy = true;
      render();
      let ok = 0, fail = 0;
      for (let k = 0; k < indices.length; k++) {
        const btn = YK.$('#dlParts');
        if (btn) btn.textContent = '正在加入 ' + (k + 1) + '/' + indices.length + '…';
        const r = await downloadPart(indices[k], true);
        if (r && r.ok) ok++; else fail++;
      }
      P.batchBusy = false;
      render();
      YK.toast('已加入 ' + ok + ' 集' + (fail ? ('，' + fail + ' 集解析失败') : ''), fail ? 'err' : 'ok');
    };
    YK.$('#dlParts') && (YK.$('#dlParts').onclick = () => {
      const indices = Array.from(P.selParts).sort((a, b) => a - b);
      batchParts(indices);
    });
    YK.$('#dlPartsAll') && (YK.$('#dlPartsAll').onclick = () => {
      const indices = P.item.collection.map((_, i) => i);
      batchParts(indices);
    });
    YK.$('#dlBtn') && (YK.$('#dlBtn').onclick = async () => {
      const btn = YK.$('#dlBtn');
      if (btn && btn.disabled) return;
      if (btn) { btn.disabled = true; btn.style.opacity = '.6'; }
      try {
        const r = await window.api.invoke('dl:variant', P.item, P.selVariant);
        if (r && r.ok) {
          YK.toast('已加入下载队列', 'ok');
          if (YK.navigate) YK.navigate('tasks'); else render();
        } else {
          YK.toast((r && r.error) || '创建任务失败', 'err');
          if (btn) { btn.disabled = false; btn.style.opacity = ''; }
        }
      } catch (e) {
        YK.toast('创建下载任务失败：' + (e && e.message ? e.message : String(e)), 'err');
        if (btn) { btn.disabled = false; btn.style.opacity = ''; }
      }
    });
    YK.$('#dlImages') && (YK.$('#dlImages').onclick = async () => {
      const btn = YK.$('#dlImages');
      if (btn && btn.disabled) return;
      const idxs = Array.from(P.selImages).sort((a, b) => a - b);
      try {
        const r = await window.api.invoke('dl:images', P.item, idxs);
        if (r && r.ok && r.count > 0) {
          YK.toast('已加入 ' + r.count + ' 张图片下载', 'ok');
          if (YK.navigate) YK.navigate('tasks'); else render();
        } else {
          YK.toast((r && r.error) || '请先勾选要下载的图片', 'err');
        }
      } catch (e) {
        YK.toast('下载图片失败：' + (e && e.message ? e.message : String(e)), 'err');
      }
    });
    const saveDoc = async (kind) => {
      if (!P.item) return;
      const r = await window.api.invoke('dl:text', P.item, kind);
      if (r && r.ok) YK.toast((kind === 'md' ? 'Markdown ' : 'TXT ') + '已保存到下载目录：' + (r.fileName || ''), 'ok');
      else YK.toast((r && r.error) || '保存失败', 'err');
    };
    YK.$('#dlDocText') && (YK.$('#dlDocText').onclick = () => saveDoc('txt'));
    YK.$('#dlDocMd') && (YK.$('#dlDocMd').onclick = () => saveDoc('md'));
    YK.$('#copyDocText') && (YK.$('#copyDocText').onclick = async () => {
      if (!P.item || !P.item.docText) return;
      await window.api.invoke('clip:write', String(P.item.docText));
      YK.toast('全文已复制', 'ok');
    });
    YK.$('#docFontUp') && (YK.$('#docFontUp').onclick = () => {
      P.docFont = Math.min(22, (P.docFont || 15) + 1); render();
    });
    YK.$('#docFontDown') && (YK.$('#docFontDown').onclick = () => {
      P.docFont = Math.max(12, (P.docFont || 15) - 1); render();
    });
    YK.$('#docExpand') && (YK.$('#docExpand').onclick = () => {
      P.docExpanded = !P.docExpanded; render();
    });
    YK.$('#copyUrlBtn') && (YK.$('#copyUrlBtn').onclick = async () => {
      if (!P.item || !P.item.videoUrl) return;
      await window.api.invoke('clip:write', P.item.videoUrl);
      YK.toast('直链已复制', 'ok');
    });
    YK.$('#copySourceBtn') && (YK.$('#copySourceBtn').onclick = async () => {
      if (!P.item) return;
      await window.api.invoke('clip:write', P.item.sourceUrl || P.text);
      YK.toast('原链接已复制', 'ok');
    });
    YK.$('#reparseBtn') && (YK.$('#reparseBtn').onclick = () => startParse());
    YK.$('#retryParseBtn') && (YK.$('#retryParseBtn').onclick = () => startParse());
    YK.$('#loginParseBtn') && (YK.$('#loginParseBtn').onclick = async () => {
      const meta = P.errorMeta || {};
      const loginPlatform = meta.platform || (P.item && P.item.platform) || '';
      if (!loginPlatform) return;
      YK.toast('请在弹出的窗口中登录，登录成功后关闭窗口');
      try {
        const r = await window.api.invoke('auth:login', loginPlatform);
        if (r && r.ok) {
          YK.state.settings = await window.api.invoke('settings:get');
          YK.toast('登录成功，正在重试解析…', 'ok');
          startParse();
        } else {
          YK.toast((r && r.error) || '未获取到登录信息', 'err');
        }
      } catch (e) { YK.toast('登录窗口打开失败', 'err'); }
    });
    YK.$('#goMineBtn') && (YK.$('#goMineBtn').onclick = () => { if (YK.navigate) YK.navigate('mine'); });
    YK.$('#copyErrBtn') && (YK.$('#copyErrBtn').onclick = async () => {
      const meta = P.errorMeta || {};
      await window.api.invoke('clip:write', (meta.raw || P.error || ''));
      YK.toast('错误信息已复制', 'ok');
    });
    YK.$('#retryFailedBtn') && (YK.$('#retryFailedBtn').onclick = () => {
      const urls2 = P.failedLinks.map((f) => f.url).slice(0, MAX_BATCH);
      P.text = urls2.join('\n');
      P.failedLinks = [];
      startBatch(urls2);
    });
    YK.$$('[data-copy]').forEach((el) => {
      el.onclick = async (e) => {
        e.stopPropagation();
        const link = el.getAttribute('data-copy');
        try { await window.api.invoke('clip:write', link); YK.toast('解析地址已复制', 'ok'); } catch (err) { YK.toast('复制失败', 'err'); }
      };
    });
    YK.$$('.history-item').forEach((el) => {
      el.onclick = (e) => {
        if (e.target && e.target.getAttribute && (e.target.getAttribute('data-del') || e.target.getAttribute('data-copy'))) return;
        if (P.batch.running) return;
        fillFromHistory(el.getAttribute('data-url'));
      };
    });
    YK.$$('[data-del]').forEach((el) => {
      el.onclick = async (e) => {
        e.stopPropagation();
        if (P.batch.running) return;
        const link = el.getAttribute('data-del');
        try {
          YK.state.history = await window.api.invoke('history:remove', link);
        } catch (err) { /* ignore */ }
        render();
      };
    });
    YK.$('#historyClear') && (YK.$('#historyClear').onclick = async () => {
      if (P.batch.running) return;
      await window.api.invoke('history:clear');
      YK.state.history = [];
      render();
    });
  }

  async function downloadPart(i, silent) {
    const item = P.item;
    const part = item.collection[i];
    if (!part) return { ok: false };
    const r = await window.api.invoke('dl:collection', { part, platform: item.platform, parent: item });
    if (!silent) {
      if (r.ok) YK.toast('已加入下载队列', 'ok');
      else YK.toast(r.error || '该分集解析失败', 'err');
    }
    return r;
  }

  function startProbing(item) {
    const token = ++P.probeToken;
    P.probes = {};
    const variants = item.variants || [];
    if (!variants.length) return;
    const referer = item.referer || item.sourceUrl || '';
    let cookie = cookieFor(item.platform);
    if (item.platform === 'bilibili' && (YK.state.settings.cookieBilibili || '')) cookie = YK.state.settings.cookieBilibili;
    // 只探测前 6 档，避免过多请求
    const jobs = variants.slice(0, 6).map((v, i) => async () => {
      try {
        const r = await window.api.invoke('parse:probeUrl', { url: v.url, referer, cookie });
        if (token !== P.probeToken) return;
        if (r && (r.size > 0 || r.width > 0)) {
          P.probes[i] = r;
          const el = YK.$('#varProbe' + i);
          if (el) el.textContent = ' · ' + YK.fmtBytes(r.size) + (r.width && r.height ? (' · ' + r.width + '×' + r.height) : '');
        }
      } catch (e) { /* ignore */ }
    });
    (async () => {
      for (const job of jobs) { if (token !== P.probeToken) break; await job(); }
    })();
  }

  function fixToutiaoItem(it) {
    if (!it || it.platform !== 'toutiao') return it;
    if (!it.author) {
      const title = String(it.title || '');
      let cut = title.indexOf('：');
      if (cut < 0) cut = title.indexOf(':');
      if (cut >= 2 && cut <= 12) {
        const prefix = title.slice(0, cut).trim();
        if (prefix.length >= 2 && prefix.indexOf(' ') < 0 && prefix.indexOf('，') < 0) it.author = prefix;
      }
    }
    return it;
  }

  function applySingleResult(res) {
    if (res && res.ok && res.item) {
      const item = fixToutiaoItem(res.item);
      P.item = item;
      P.selVariant = 0;
      P.selImages = new Set((item.images || []).map((_, i) => i));
      P.selParts = new Set((item.collection || []).length > 1 ? item.collection.map((_, i) => i) : []);
      P.error = ''; P.errorMeta = null; P.failedLinks = [];
      YK.toast('解析成功' + (item.variants && item.variants.length ? (' · ' + item.variants.length + ' 个清晰度') : (item.images && item.images.length ? (' · ' + item.images.length + ' 张图') : (item.docText ? ' · 文档正文' : ''))), 'ok');
      startProbing(item);
    } else {
      P.item = null;
      P.error = (res && res.error) || '解析失败，请稍后重试';
      P.errorMeta = {
        platform: res && res.platform, raw: res && res.raw, hasCookie: res && res.hasCookie,
        canLogin: res && res.canLogin
      };
    }
  }

  async function startParse(textArg) {
    if (P.parsing) return;
    const text = (textArg !== undefined ? textArg : (YK.$('#parseInput') ? YK.$('#parseInput').value : P.text || '')).trim();
    P.text = text;
    if (!text) { YK.toast('请先粘贴分享链接或文案', 'err'); return; }
    const urls = allUrls(text);
    if (urls.length >= 2) {
      if (urls.length > MAX_BATCH) YK.toast('单次最多批量解析 ' + MAX_BATCH + ' 条，将先处理前 ' + MAX_BATCH + ' 条');
      await startBatch(urls.slice(0, MAX_BATCH));
      return;
    }
    P.parsing = true; P.tip = '正在解析链接…'; P.error = ''; P.errorMeta = null; P.item = null;
    P.selImages = new Set(); P.selParts = new Set(); P.probes = {}; P.failedLinks = [];
    render();
    let res;
    try {
      res = await window.api.invoke('parse:run', text);
    } catch (e) {
      res = { ok: false, error: e && e.message ? e.message : String(e) };
    }
    P.parsing = false;
    applySingleResult(res);
    try { YK.state.history = await window.api.invoke('history:list'); } catch (e) { /* ignore */ }
    if (YK.state.page === 'parse') render();
  }

  async function startBatch(urls) {
    if (P.parsing) return;
    P.parsing = true; P.batch.running = true; P.batch.stop = false;
    P.batch.total = urls.length; P.batch.done = 0; P.batch.ok = 0; P.batch.fail = 0;
    P.batch.note = '准备批量解析 ' + urls.length + ' 条链接…';
    clearResult(); P.failedLinks = [];
    render();
    // 普通平台 3 路并发预解析；B站/YouTube/道客巴巴依赖共享页面或人工验证，保持顺序
    const isSeq = (u) => /(?:bilibili\.com|b23\.tv|youtube\.com|youtu\.be|doc88\.com)/i.test(String(u || ''));
    const pre = new Map();
    const genIdx = [];
    for (let i = 0; i < urls.length; i++) if (!isSeq(urls[i])) genIdx.push(i);
    let genDone = 0;
    for (let g = 0; g < genIdx.length; g += 3) {
      if (P.batch.stop) break;
      const batch = genIdx.slice(g, g + 3);
      P.batch.note = '正在批量解析 ' + Math.min(urls.length, genDone + batch.length) + '/' + urls.length + ' · 并发解析 ' + batch.length + ' 条…';
      const nt0 = YK.$('#batchNoteText'); if (nt0) nt0.textContent = P.batch.note;
      const rs = await Promise.all(batch.map(async (idx) => {
        try { return await window.api.invoke('parse:run', urls[idx]); }
        catch (e) { return { ok: false, error: e && e.message ? e.message : String(e) }; }
      }));
      for (let k = 0; k < batch.length; k++) pre.set(batch[k], rs[k]);
      genDone += batch.length;
    }
    let stoppedAt = -1;
    for (let i = 0; i < urls.length; i++) {
      if (P.batch.stop) { stoppedAt = i; break; }
      const url = urls[i];
      P.batch.note = '正在解析 ' + (i + 1) + '/' + urls.length + '：' + url;
      const nt = YK.$('#batchNoteText'); if (nt) nt.textContent = P.batch.note;
      let res;
      if (pre.has(i)) {
        res = pre.get(i);
      } else {
        try {
          res = await window.api.invoke('parse:run', url);
        } catch (e) {
          res = { ok: false, error: e && e.message ? e.message : String(e) };
        }
      }
      if (res && res.ok && res.item) {
        const it = fixToutiaoItem(res.item);
        let queued = false;
        try {
          if (it.platform === 'wenku' && it.docText && String(it.docText).trim().length > 0) {
            const r = await window.api.invoke('dl:text', it);
            queued = !!(r && r.ok);
          }
          if (it.variants && it.variants.length > 0) {
            const r = await window.api.invoke('dl:variant', it, 0);
            queued = queued || !!(r && r.ok);
          } else if (it.images && it.images.length > 0) {
            const r = await window.api.invoke('dl:images', it, it.images.map((_, k) => k));
            queued = queued || !!(r && r.ok);
          } else if (it.docText && String(it.docText).trim().length > 0) {
            const r = await window.api.invoke('dl:text', it);
            queued = queued || !!(r && r.ok);
          }
        } catch (e) { queued = false; }
        if (queued) P.batch.ok++;
        else {
          P.batch.fail++;
          P.failedLinks.push({ url, error: '解析成功但加入下载队列失败' });
        }
      } else {
        P.batch.fail++;
        P.failedLinks.push({ url, error: (res && res.error) || '解析失败' });
      }
      P.batch.done = i + 1;
      const nt2 = YK.$('#batchNoteText');
      if (nt2) nt2.textContent = P.batch.note;
    }
    if (stoppedAt >= 0) {
      for (let k = stoppedAt; k < urls.length; k++) P.failedLinks.push({ url: urls[k], error: '已停止，未解析' });
      P.batch.note = '已停止批量解析（成功 ' + P.batch.ok + ' 条，未完成 ' + (urls.length - stoppedAt) + ' 条）';
    } else {
      P.batch.note = '批量解析完成：成功 ' + P.batch.ok + ' 条，失败 ' + P.batch.fail + ' 条';
    }
    P.batch.running = false;
    P.parsing = false;
    try { YK.state.history = await window.api.invoke('history:list'); } catch (e) { /* ignore */ }
    const remains = P.failedLinks.map((f) => f.url);
    P.text = remains.slice(0, MAX_BATCH).join('\n');
    if (P.batch.ok > 0 && P.batch.fail === 0) {
      P.batch.note = '';
      YK.toast('已解析并加入下载 ' + P.batch.ok + ' 条', 'ok');
      if (YK.navigate) YK.navigate('tasks'); else render();
    } else {
      if (P.batch.ok > 0) YK.toast('已加入下载 ' + P.batch.ok + ' 条，' + P.batch.fail + ' 条未完成可重试', P.batch.fail ? 'err' : 'ok');
      else YK.toast('批量解析未成功，请查看失败原因', 'err');
      if (YK.state.page === 'parse') render();
    }
  }

  window.api.on('parse:tip', (tip) => {
    if (!P.parsing) return;
    P.tip = tip;
    const el = YK.$('#parseTip');
    if (el) el.textContent = tip;
  });

  async function pasteAndParse(text) {
    const raw = String(text || '').trim();
    if (!raw) return;
    if (P.parsing || P.batch.running) { YK.toast('正在解析中，请稍候', 'err'); return; }
    P.text = raw;
    clearResult();
    P.failedLinks = [];
    render();
    if (YK.state.page === 'parse' && YK.$('#parseInput')) YK.$('#parseInput').value = raw;
    await startParse(raw);
  }

  YK.parsePage = {
    render,
    pasteAndParse,
    reset() { P.error = ''; P.errorMeta = null; }
  };
})();