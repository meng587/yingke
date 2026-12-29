/* 应用内更新：检查版本 → 下载校验 → 静默安装并重启 */
(function () {
  const YK = window.YK;
  const U = {
    info: null,
    phase: 'idle', // idle | checking | latest | available | downloading | unpacking | restarting | error
    error: '',
    retryMode: 'check',
    percent: 0,
    received: 0,
    total: 0,
    rate: 0,
    lastTime: 0,
    lastBytes: 0,
    modalOpen: false,
    dismissed: false,
    checking: false
  };

  function fmtMB(n) { return (Number(n || 0) / 1048576).toFixed(1) + ' MB'; }
  function fmtSpeed(bps) {
    bps = Number(bps) || 0;
    if (bps >= 1048576) return (bps / 1048576).toFixed(1) + ' MB/s';
    if (bps >= 1024) return (bps / 1024).toFixed(0) + ' KB/s';
    return Math.max(0, Math.round(bps)) + ' B/s';
  }

  function renderBanner() {
    const el = document.getElementById('updateBanner');
    if (!el) return;
    const info = U.info;
    if (!info || !info.hasUpdate || (U.dismissed && !info.required)) {
      el.classList.add('hidden');
      el.innerHTML = '';
      return;
    }
    el.classList.remove('hidden');
    el.innerHTML = '<div class="update-banner-main"><span class="update-dot"></span>' +
      '<span>' + (info.required ? '当前版本过低，需要更新到 <b>v' + YK.esc(info.latest) + '</b>' : '发现新版本 <b>v' + YK.esc(info.latest) + '</b>') +
      (info.notes ? '<span class="muted"> · ' + YK.esc(String(info.notes).split(/\r?\n/).filter(Boolean)[0] || '') + '</span>' : '') +
      '</span></div>' +
      '<div class="update-banner-actions">' +
      '<button class="btn tiny primary" id="ubGo">立即更新</button>' +
      (info.required ? '' : '<button class="btn tiny ghost" id="ubLater">稍后</button>') + '</div>';
    const go = document.getElementById('ubGo');
    if (go) go.onclick = () => { U.dismissed = false; showDialog(); };
    const later = document.getElementById('ubLater');
    if (later) later.onclick = () => { U.dismissed = true; renderBanner(); };
  }

  function closeModal() {
    U.modalOpen = false;
    const root = document.getElementById('modalRoot');
    if (root) root.innerHTML = '';
  }

  function renderModal() {
    if (!U.modalOpen) return;
    const root = document.getElementById('modalRoot');
    if (!root) return;
    const info = U.info || {};
    const ver = 'v' + (info.latest || '');
    let title = '软件更新';
    let body = '';
    let actions = '';
    let closable = false;

    if (U.phase === 'checking') {
      title = '检查更新';
      body = '<div class="update-progress-text"><span class="update-spinner"></span>正在检查最新版本…</div>';
    } else if (U.phase === 'latest') {
      title = '已是最新版本';
      body = '<p>当前版本 <b>v' + YK.esc(info.current || '') + '</b>，已是最新版本，无需更新。</p>';
      actions = '<button class="btn small primary" id="updOk">知道了</button>';
      closable = true;
    } else if (U.phase === 'available') {
      title = (info.required ? '需要更新到 ' : '发现新版本 ') + ver;
      const a = info.asset || {};
      const meta = '当前 v' + YK.esc(info.current || '') + ' → 最新 ' + YK.esc(ver) +
        (info.minVersion ? ' · 最低要求 v' + YK.esc(info.minVersion) : '') +
        (a.size ? ' · 安装包 ' + fmtMB(a.size) : '') +
        (info.source ? ' · 来源 ' + YK.esc(info.source) : '');
      const notes = String(info.notes || '优化体验并修复已知问题。');
      body = '<div class="update-meta">' + meta + '</div>' +
        (info.required ? '<div class="inline-note" style="margin-top:8px;color:var(--amber)">当前版本低于最低要求，请先更新后继续使用。</div>' : '') +
        '<div class="update-notes">' + YK.esc(notes) + '</div>' +
        '<div class="inline-note" style="margin-top:8px">下载完成后会自动校验 SHA256 并运行安装程序，程序将关闭几秒钟，下载/导出目录与设置不受影响。</div>';
      actions = (info.required ? '' : '<button class="btn small ghost" id="updLater">稍后再说</button>') +
        '<button class="btn small primary" id="updStart">立即更新</button>';
      closable = !info.required;
    } else if (U.phase === 'downloading') {
      title = '正在下载更新 ' + ver;
      const pct = Math.max(0, Math.min(100, Number(U.percent) || 0));
      const total = U.total || (info.asset && info.asset.size) || 0;
      const line = '正在下载… ' + pct.toFixed(0) + '%' +
        (total ? ' · ' + fmtMB(U.received) + ' / ' + fmtMB(total) : '') +
        (U.rate > 0 ? ' · ' + fmtSpeed(U.rate) : '');
      body = '<div class="update-progress"><div class="progress-bar"><i style="width:' + pct + '%"></i></div>' +
        '<div class="update-progress-text">' + YK.esc(line) + '</div></div>' +
        '<div class="inline-note" style="margin-top:10px">请保持网络连接，下载完成后将自动校验并安装。</div>';
      actions = '<button class="btn small ghost" id="updHide">隐藏进度（后台继续下载）</button>';
      closable = true;
    } else if (U.phase === 'unpacking') {
      title = '正在安装更新 ' + ver;
      body = '<div class="update-progress"><div class="progress-bar indeterminate"><i></i></div>' +
        '<div class="update-progress-text">下载完成，正在启动安装程序…</div></div>' +
        '<div class="inline-note" style="margin-top:10px">安装完成后会自动重启应用，请稍候。</div>';
      closable = false;
    } else if (U.phase === 'restarting') {
      title = '即将重启完成更新';
      body = '<div class="update-progress-text">更新已就绪，映刻将自动关闭并重新启动到 ' + YK.esc(ver) + '…</div>';
      closable = false;
    } else if (U.phase === 'error') {
      title = U.retryMode === 'download' ? '更新失败' : '检查更新失败';
      body = '<p class="update-error">' + YK.esc(U.error || '未知错误') + '</p>' +
        '<div class="inline-note">可稍后重试；如果一直失败，可以前往发布页手动下载新版本。</div>';
      const forceRetry = !!(info.required && U.retryMode === 'download');
      actions = (forceRetry ? '' : '<button class="btn small ghost" id="updClose">关闭</button>') +
        '<button class="btn small primary" id="updRetry">重试</button>';
      closable = !forceRetry;
    }

    root.innerHTML = '<div class="modal-mask"><div class="modal update-modal">' +
      '<h3>' + YK.esc(title) + '</h3>' + body +
      (actions ? '<div class="modal-actions" style="margin-top:16px">' + actions + '</div>' : '') +
      '</div></div>';

    if (closable && U.phase !== 'downloading') {
      const mask = root.querySelector('.modal-mask');
      if (mask) mask.onclick = (e) => { if (e.target.classList.contains('modal-mask')) closeModal(); };
    }
    const bind = (id, fn) => { const el = root.querySelector('#' + id); if (el) el.onclick = fn; };
    bind('updOk', closeModal);
    bind('updLater', closeModal);
    bind('updClose', closeModal);
    bind('updHide', () => { U.dismissed = true; closeModal(); });
    bind('updStart', () => startUpdate());
    bind('updRetry', () => {
      if (U.retryMode === 'download' && U.info && U.info.hasUpdate) startUpdate();
      else runCheck(false);
    });
  }

  function showDialog() {
    U.modalOpen = true;
    if (U.info && U.info.hasUpdate && (U.phase === 'idle' || U.phase === 'latest' || U.phase === 'available')) U.phase = 'available';
    renderModal();
  }

  async function runCheck(silent) {
    if (U.checking) return;
    U.checking = true;
    U.error = '';
    if (!silent) {
      U.phase = 'checking';
      U.modalOpen = true;
      renderModal();
    }
    let r;
    try { r = await window.api.invoke('update:check'); }
    catch (e) { r = { ok: false, error: (e && e.message) || String(e) }; }
    U.checking = false;
    if (r && r.ok) {
      U.info = r;
      YK.state.updateInfo = r;
      if (r.hasUpdate) {
        U.dismissed = false;
        renderBanner();
        if (!silent || r.required) {
          U.phase = 'available';
          U.modalOpen = true;
          renderModal();
        }
      } else {
        U.info = r;
        renderBanner();
        if (!silent) {
          U.phase = 'latest';
          U.modalOpen = true;
          renderModal();
        }
      }
      if (YK.state.page === 'mine' && YK.minePage && YK.minePage.refreshUpdateUi) YK.minePage.refreshUpdateUi();
    } else {
      if (!silent) {
        U.retryMode = 'check';
        U.phase = 'error';
        U.error = (r && r.error) || '无法连接更新服务器';
        U.modalOpen = true;
        renderModal();
      }
    }
  }

  async function startUpdate() {
    const info = U.info;
    if (!info || !info.hasUpdate || !info.asset) {
      U.retryMode = 'check';
      U.phase = 'error';
      U.error = '没有可用的更新包信息';
      U.modalOpen = true;
      renderModal();
      return;
    }
    U.retryMode = 'download';
    U.phase = 'downloading';
    U.percent = 0;
    U.received = 0;
    U.total = Number(info.asset.size) || 0;
    U.rate = 0;
    U.lastTime = Date.now();
    U.lastBytes = 0;
    U.error = '';
    U.dismissed = false;
    renderBanner();
    U.modalOpen = true;
    renderModal();

    let r;
    try { r = await window.api.invoke('update:download', info.asset); }
    catch (e) { r = { ok: false, error: (e && e.message) || String(e) }; }
    if (!r || !r.ok) {
      U.phase = 'error';
      U.retryMode = 'download';
      U.error = (r && r.error) || '下载更新失败';
      U.modalOpen = true;
      renderModal();
      return;
    }

    U.phase = 'unpacking';
    U.percent = 100;
    renderModal();
    await YK.sleep(120);
    let ri;
    try {
      ri = await window.api.invoke('update:install', {
        zipPath: r.zipPath,
        sha256: r.sha256 || (info.asset && info.asset.sha256) || '',
        size: r.bytes || (info.asset && info.asset.size) || 0
      });
    }
    catch (e) { ri = { ok: false, error: (e && e.message) || String(e) }; }
    if (!ri || !ri.ok) {
      U.phase = 'error';
      U.retryMode = 'download';
      U.error = (ri && ri.error) || '安装更新失败';
      U.modalOpen = true;
      renderModal();
      return;
    }
    U.phase = 'restarting';
    renderModal();
  }

  window.api.on('update:progress', (p) => {
    if (!p || p.phase !== 'downloading') return;
    const now = Date.now();
    const rec = Number(p.received) || 0;
    if (U.phase !== 'downloading') {
      U.phase = 'downloading';
      U.modalOpen = true;
    }
    if (now - U.lastTime >= 500) {
      const dt = (now - U.lastTime) / 1000;
      if (dt > 0) U.rate = Math.max(0, (rec - U.lastBytes) / dt);
      U.lastTime = now;
      U.lastBytes = rec;
    }
    U.received = rec;
    U.total = Number(p.total) || U.total || 0;
    U.percent = Number(p.percent) || 0;
    if (U.modalOpen) renderModal();
  });

  YK.update = {
    runCheck,
    showDialog,
    renderBanner,
    state: U,
    /** 启动时的静默检查 */
    autoCheck() {
      setTimeout(() => { if (!U.info) runCheck(true); }, 1400);
    }
  };
})();