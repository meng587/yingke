/* Tauri 2 兼容桥：把现有 Electron preload 的 window.api 映射到 Tauri 后端。
 * Electron 环境（window.api 已存在）或普通浏览器预览下直接跳过。 */
(function () {
  if (window.api) return;
  const T = window.__TAURI__;
  if (!T || !T.core || !T.core.invoke) return;

  function toFileUrl(p) {
    if (!p) return '';
    try {
      if (T.core.convertFileSrc) return T.core.convertFileSrc(String(p));
    } catch (e) { /* fall through */ }
    const norm = String(p).replace(/\\/g, '/');
    return 'asset://localhost/' + encodeURIComponent(norm);
  }

  window.__YK_TAURI_MODE__ = true;
  window.api = {
    invoke(channel, ...args) {
      return T.core.invoke('api_invoke', { channel: String(channel || ''), args: args });
    },
    on(channel, cb) {
      let unlisten = null;
      let disposed = false;
      if (!T.event || !T.event.listen) return () => {};
      T.event.listen(String(channel || ''), (ev) => {
        try { cb(ev && ev.payload); } catch (e) { /* ignore */ }
      }).then((u) => {
        if (disposed) { try { u(); } catch (e) { /* ignore */ } }
        else unlisten = u;
      }).catch(() => {});
      return () => { disposed = true; if (unlisten) { try { unlisten(); } catch (e) { /* ignore */ } } };
    },
    toFileUrl,
    /* Tauri 原生拖放事件（Rust 发 yk:drop，携带真实文件路径） */
    onNativeDrop(cb) {
      if (!T.event || !T.event.listen || typeof cb !== 'function') return () => {};
      let unlisten = null;
      let disposed = false;
      T.event.listen('yk:drop', (ev) => {
        try { cb((ev && ev.payload) || []); } catch (e) { /* ignore */ }
      }).then((u) => {
        if (disposed) { try { u(); } catch (e) { /* ignore */ } }
        else unlisten = u;
      }).catch(() => {});
      return () => { disposed = true; if (unlisten) { try { unlisten(); } catch (e) { /* ignore */ } } };
    },
    /* Tauri 的 HTML5 拖放不暴露真实路径，由 onNativeDrop 接收后端拖放事件 */
    pathForFile(file) {
      if (!file) return '';
      return file.__ykPath || file.path || '';
    },
    basename(p) {
      return String(p || '').replace(/\\/g, '/').split('/').filter(Boolean).pop() || '';
    }
  };
})();
