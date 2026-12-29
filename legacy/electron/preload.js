'use strict';
const { contextBridge, ipcRenderer, webUtils } = require('electron');
const { pathToFileURL } = require('url');
const path = require('path');

const INVOKE_CHANNELS = new Set([
  'parse:run', 'clip:read', 'clip:write',
  'dl:item', 'dl:variant', 'dl:images', 'dl:collection', 'dl:text',
  'tasks:list', 'tasks:pause', 'tasks:resume', 'tasks:pauseAll', 'tasks:resumeAll', 'tasks:remove', 'tasks:clearFinished', 'tasks:saveAs',
  'shell:showItem', 'shell:openPath',
  'settings:get', 'settings:set', 'settings:reset',
  'history:list', 'history:clear', 'history:remove',
  'parse:stats', 'parse:resetStats', 'parse:probeUrl',
  'storage:stats', 'storage:clearCache', 'storage:clearOutputs',
  'exports:list', 'exports:add', 'exports:remove', 'exports:clear', 'exports:reveal', 'exports:open', 'exports:resume', 'exports:dropResume',
  'auth:login',
  'dialog:pick', 'dialog:saveFile',
  'media:probe', 'media:thumb', 'media:previewFrame', 'media:parseSub', 'subtitle:save', 'media:run', 'media:saveFrame', 'job:cancel',
  'update:check', 'update:download', 'update:install',
  'rules:status', 'rules:check',
  'app:info'
]);

const EVENTS = new Set(['tasks:update', 'parse:tip', 'job:progress', 'update:progress']);

contextBridge.exposeInMainWorld('api', {
  invoke(channel, ...args) {
    if (!INVOKE_CHANNELS.has(channel)) return Promise.reject(new Error('未知调用: ' + channel));
    return ipcRenderer.invoke(channel, ...args);
  },
  on(channel, cb) {
    if (!EVENTS.has(channel)) return () => {};
    const listener = (_e, ...args) => cb(...args);
    ipcRenderer.on(channel, listener);
    return () => ipcRenderer.removeListener(channel, listener);
  },
  toFileUrl(p) {
    if (!p) return '';
    try { return pathToFileURL(p).href; } catch (e) { return ''; }
  },
  /** 拖入文件的绝对路径（Electron 32+ 只能用 webUtils 取真实路径） */
  pathForFile(file) {
    if (!file) return '';
    try { return webUtils.getPathForFile(file) || ''; } catch (e) { return ''; }
  },
  basename(p) {
    try { return path.basename(String(p || '')); } catch (e) { return String(p || ''); }
  }
});