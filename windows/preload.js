'use strict';
const { contextBridge, ipcRenderer } = require('electron');
const { pathToFileURL } = require('url');
const path = require('path');

const INVOKE_CHANNELS = new Set([
  'parse:run', 'clip:read', 'clip:write',
  'dl:item', 'dl:variant', 'dl:images', 'dl:collection',
  'tasks:list', 'tasks:pause', 'tasks:resume', 'tasks:pauseAll', 'tasks:resumeAll', 'tasks:remove', 'tasks:clearFinished', 'tasks:saveAs',
  'shell:showItem', 'shell:openPath',
  'settings:get', 'settings:set', 'settings:reset',
  'history:list', 'history:clear', 'history:remove',
  'parse:stats', 'parse:resetStats', 'parse:probeUrl',
  'storage:stats', 'storage:clearCache', 'storage:clearOutputs',
  'auth:login',
  'dialog:pick', 'dialog:saveFile',
  'media:probe', 'media:thumb', 'media:run', 'media:saveFrame', 'job:cancel',
  'update:check', 'update:download', 'update:install',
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
  basename(p) {
    try { return path.basename(String(p || '')); } catch (e) { return String(p || ''); }
  }
});