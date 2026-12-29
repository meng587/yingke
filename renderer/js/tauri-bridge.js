/* Tauri 2 兼容桥：把现有 Electron preload 的 window.api 映射到 Tauri 后端的类型化 IPC 命令。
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

  function text(v) { return typeof v === 'string' ? v : ''; }
  function obj(v) { return v && typeof v === 'object' && !Array.isArray(v) ? v : {}; }
  function value(v) { return v === undefined ? null : v; }
  function numOrNull(v) { return typeof v === 'number' && Number.isFinite(v) ? v : null; }
  function strOrNull(v) { return typeof v === 'string' ? v : null; }

  /* channel -> [Tauri command, (...args) => command args] */
  const routes = {
    'app:info': ['ipc_app_info', () => ({})],
    'clip:read': ['ipc_clip_read', () => ({})],
    'clip:write': ['ipc_clip_write', (textVal) => ({ text: text(textVal) })],

    'dialog:pick': ['ipc_dialog_pick', (raw) => {
      const o = obj(raw);
      return { opts: { kind: text(o.kind) || 'video', title: text(o.title) || '选择文件', multi: o.multi === true } };
    }],
    'dialog:saveFile': ['ipc_dialog_save_file', (raw) => {
      const o = obj(raw);
      return { opts: { srcPath: text(o.srcPath), defaultName: text(o.defaultName), asFolder: o.asFolder === true } };
    }],
    'shell:showItem': ['ipc_shell_show_item', (p) => ({ path: text(p) })],
    'shell:openPath': ['ipc_shell_open_path', (p) => ({ path: text(p) })],

    'settings:get': ['ipc_settings_get', () => ({})],
    'settings:set': ['ipc_settings_set', (patch) => ({ patch: value(patch) })],
    'settings:reset': ['ipc_settings_reset', () => ({})],

    'history:list': ['ipc_history_list', () => ({})],
    'history:remove': ['ipc_history_remove', (id) => ({ id: text(id) })],
    'history:clear': ['ipc_history_clear', () => ({})],
    'storage:stats': ['ipc_storage_stats', () => ({})],
    'storage:clearCache': ['ipc_storage_clear_cache', () => ({})],
    'storage:clearOutputs': ['ipc_storage_clear_outputs', () => ({})],

    'exports:list': ['ipc_exports_list', () => ({})],
    'exports:add': ['ipc_exports_add', (raw) => {
      const o = obj(raw);
      return { opts: { path: text(o.path), tool: text(o.tool) } };
    }],
    'exports:remove': ['ipc_exports_remove', (p) => ({ path: text(p) })],
    'exports:clear': ['ipc_exports_clear', () => ({})],
    'exports:reveal': ['ipc_exports_reveal', (p) => ({ path: text(p) })],
    'exports:open': ['ipc_exports_open', (p) => ({ path: text(p) })],
    'exports:resume': ['ipc_exports_resume', () => ({})],
    'exports:dropResume': ['ipc_exports_drop_resume', (key) => ({ key: text(key) })],

    'tasks:list': ['ipc_tasks_list', () => ({})],
    'tasks:pause': ['ipc_tasks_pause', (id) => ({ id: text(id) })],
    'tasks:resume': ['ipc_tasks_resume', (id) => ({ id: text(id) })],
    'tasks:remove': ['ipc_tasks_remove', (id) => ({ id: text(id) })],
    'tasks:pauseAll': ['ipc_tasks_pause_all', () => ({})],
    'tasks:resumeAll': ['ipc_tasks_resume_all', () => ({})],
    'tasks:clearFinished': ['ipc_tasks_clear_finished', () => ({})],
    'tasks:saveAs': ['ipc_tasks_save_as', (id) => ({ id: text(id) })],

    'dl:item': ['ipc_dl_item', (item, vi) => ({
      item: value(item),
      vi: typeof vi === 'number' && Number.isFinite(vi) && vi >= 0 ? Math.trunc(vi) : 0,
    })],
    'dl:variant': ['ipc_dl_variant', (item, vi) => ({
      item: value(item),
      vi: typeof vi === 'number' && Number.isFinite(vi) && vi >= 0 ? Math.trunc(vi) : 0,
    })],
    'dl:images': ['ipc_dl_images', (item, only) => {
      const payload = { item: value(item), only: null };
      if (Array.isArray(only)) {
        payload.only = only.filter((n) => typeof n === 'number' && Number.isInteger(n) && n >= 0);
      }
      return { opts: payload };
    }],
    'dl:text': ['ipc_dl_text', (item, kind) => ({
      item: value(item),
      kind: typeof kind === 'string' ? kind : null,
    })],
    'dl:collection': ['ipc_dl_collection', (raw) => {
      const o = obj(raw);
      return { opts: { part: value(o.part), platform: text(o.platform), parent: value(o.parent) } };
    }],

    'parse:run': ['ipc_parse_run', (input) => ({ text: text(input) })],
    'parse:stats': ['ipc_parse_stats', () => ({})],
    'parse:diag': ['ipc_parse_diag', () => ({})],
    'parse:resetStats': ['ipc_parse_reset_stats', () => ({})],
    'parse:probeUrl': ['ipc_parse_probe_url', (raw) => {
      const o = obj(raw);
      return { opts: { url: text(o.url), referer: text(o.referer), cookie: text(o.cookie) } };
    }],
    'auth:login': ['ipc_auth_login', (platform) => ({ platform: text(platform) })],
    'rules:status': ['ipc_rules_status', () => ({})],
    'rules:check': ['ipc_rules_check', () => ({})],

    'media:probe': ['ipc_media_probe', (file) => ({ file: text(file) })],
    'media:previewFrame': ['ipc_media_preview_frame', (raw) => {
      const o = obj(raw);
      return { opts: {
        filePath: text(o.filePath),
        timeSec: numOrNull(o.timeSec),
        key: strOrNull(o.key),
        transfer: strOrNull(o.transfer),
      } };
    }],
    'media:thumb': ['ipc_media_thumb', (file, timeSec, key) => ({ opts: {
      file: text(file),
      timeSec: numOrNull(timeSec),
      key: strOrNull(key),
    } })],
    'media:saveFrame': ['ipc_media_save_frame', (raw) => {
      const o = obj(raw);
      return { opts: { filePath: text(o.filePath), timeSec: numOrNull(o.timeSec), name: strOrNull(o.name) } };
    }],
    'media:parseSub': ['ipc_media_parse_sub', (file) => ({ file: text(file) })],
    'subtitle:save': ['ipc_subtitle_save', (raw) => {
      const o = obj(raw);
      const cues = Array.isArray(o.cues) ? o.cues.map((c) => {
        const cue = obj(c);
        return { t0Ms: numOrNull(cue.t0Ms), t1Ms: numOrNull(cue.t1Ms), text: text(cue.text) };
      }) : [];
      return { opts: {
        format: text(o.format) || 'srt',
        cues,
        name: strOrNull(o.name),
        fontSize: numOrNull(o.fontSize),
        posRatio: numOrNull(o.posRatio),
      } };
    }],
    'media:run': ['ipc_media_run', (raw) => {
      const o = obj(raw);
      const payload = {
        tool: text(o.tool),
        jobId: strOrNull(o.jobId),
        params: o.params === undefined ? {} : o.params,
      };
      return { payload };
    }],
    'job:cancel': ['ipc_job_cancel', (id) => ({ id: text(id) })],

    'update:check': ['ipc_update_check', () => ({})],
    'update:download': ['ipc_update_download', (asset) => ({ asset: value(asset) })],
    'update:install': ['ipc_update_install', (raw) => {
      const o = obj(raw);
      return { opts: {
        zipPath: text(o.zipPath),
        sha256: text(o.sha256),
        size: typeof o.size === 'number' && Number.isInteger(o.size) && o.size >= 0 ? o.size : null,
      } };
    }],

    'window:setTheme': ['ipc_window_set_theme', (theme) => ({ theme: text(theme) })],
    'window:setProgress': ['ipc_window_set_progress', (raw) => {
      const o = obj(raw);
      return { opts: { status: text(o.status) || 'none', value: numOrNull(o.value) } };
    }],
    'window:attention': ['ipc_window_attention', (on) => ({ on: on === true })],
    'notify:send': ['ipc_notify_send', (raw) => {
      const o = obj(raw);
      return { opts: { title: strOrNull(o.title), body: strOrNull(o.body) } };
    }],
  };

  window.__YK_TAURI_MODE__ = true;
  window.api = {
    invoke(channel, ...args) {
      const name = String(channel || '');
      const route = routes[name];
      if (!route) return Promise.reject(new Error('未知调用: ' + name));
      return T.core.invoke(route[0], route[1](...args));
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