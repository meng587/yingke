/* 无 Electron 依赖的 Tauri bridge 单元测试：
 * 校验旧 channel -> 新类型化命令路由表覆盖所有后端通道，并验证关键参数构造。 */
const fs = require('fs');
const path = require('path');
const vm = require('vm');
const assert = require('assert');

const repo = path.resolve(__dirname, '..', '..');
const bridgeSrc = fs.readFileSync(path.join(repo, 'renderer/js/tauri-bridge.js'), 'utf8');
const mainRs = fs.readFileSync(path.join(repo, 'src-tauri/src/main.rs'), 'utf8');

const calls = [];
const sandbox = {
  window: {
    __TAURI__: {
      core: {
        invoke(cmd, args) { calls.push({ cmd, args }); return Promise.resolve({ cmd, args }); },
        convertFileSrc(p) { return 'tauri://localhost/' + encodeURIComponent(p); },
      },
    },
  },
};
sandbox.window.window = sandbox.window;
vm.createContext(sandbox);
vm.runInContext(bridgeSrc, sandbox);
const api = sandbox.window.api;
assert(api && typeof api.invoke === 'function', 'bridge should install window.api');
assert(sandbox.window.__YK_TAURI_MODE__ === true);

const handlerBlock = mainRs.match(/\.invoke_handler\(tauri::generate_handler!\[([\s\S]*?)\]\)/);
assert(handlerBlock, 'invoke_handler block exists');
const backendCmds = [...handlerBlock[1].matchAll(/ipc::(ipc_[a-z0-9_]+)/g)].map((m) => m[1]);
assert.strictEqual(backendCmds.length, 60, 'expected 60 typed commands');

function plain(v) { return JSON.parse(JSON.stringify(v)); }

async function call(channel, ...args) {
  calls.length = 0;
  await api.invoke(channel, ...args);
  assert.strictEqual(calls.length, 1, 'one invoke per api.invoke for ' + channel);
  return plain(calls[0]);
}

(async () => {
  const channels = [
    'app:info', 'clip:read', 'clip:write', 'dialog:pick', 'dialog:saveFile', 'shell:showItem', 'shell:openPath',
    'settings:get', 'settings:set', 'settings:reset', 'history:list', 'history:remove', 'history:clear',
    'storage:stats', 'storage:clearCache', 'storage:clearOutputs',
    'exports:list', 'exports:add', 'exports:remove', 'exports:clear', 'exports:reveal', 'exports:open',
    'exports:resume', 'exports:dropResume',
    'tasks:list', 'tasks:pause', 'tasks:resume', 'tasks:remove', 'tasks:pauseAll', 'tasks:resumeAll',
    'tasks:clearFinished', 'tasks:saveAs',
    'dl:item', 'dl:variant', 'dl:images', 'dl:text', 'dl:collection',
    'parse:run', 'parse:stats', 'parse:diag', 'parse:resetStats', 'parse:probeUrl', 'auth:login',
    'rules:status', 'rules:check',
    'media:probe', 'media:previewFrame', 'media:thumb', 'media:saveFrame', 'media:parseSub', 'subtitle:save',
    'media:run', 'job:cancel',
    'update:check', 'update:download', 'update:install',
    'window:setTheme', 'window:setProgress', 'window:attention', 'notify:send',
  ];
  assert.strictEqual(channels.length, 60);
  const seen = new Set();
  for (const ch of channels) {
    calls.length = 0;
    await api.invoke(ch);
    assert.strictEqual(calls.length, 1, 'route exists for ' + ch);
    const cmd = calls[0].cmd;
    assert(backendCmds.includes(cmd), `${ch} maps to registered backend command (${cmd})`);
    assert(!seen.has(cmd), `${cmd} not duplicated`);
    seen.add(cmd);
    assert(calls[0].args && typeof calls[0].args === 'object' && !Array.isArray(calls[0].args), `${ch} sends object args`);
  }
  assert.strictEqual(seen.size, 60, 'all 60 routes covered uniquely');

  let c = await call('dialog:pick', { kind: 'subtitle', title: '选择字幕', multi: true });
  assert.deepStrictEqual(c, { cmd: 'ipc_dialog_pick', args: { opts: { kind: 'subtitle', title: '选择字幕', multi: true } } });

  c = await call('clip:write', 'hello');
  assert.deepStrictEqual(c.args, { text: 'hello' });

  c = await call('dl:images', { title: 'x' }, [2, 0]);
  assert.deepStrictEqual(c.args, { opts: { item: { title: 'x' }, only: [2, 0] } });

  c = await call('dl:images', { title: 'x' });
  assert.strictEqual(c.args.opts.item.title, 'x');
  assert.strictEqual(c.args.opts.only, null);

  c = await call('dl:text', { title: 'doc' });
  assert.deepStrictEqual(c.args, { item: { title: 'doc' }, kind: null });
  c = await call('dl:text', { title: 'doc' }, 'md');
  assert.deepStrictEqual(c.args, { item: { title: 'doc' }, kind: 'md' });

  c = await call('subtitle:save', {
    format: 'ass', name: '字幕', fontSize: 28, posRatio: 0.3,
    cues: [{ t0Ms: 0, t1Ms: 1200, text: '你好', dirty: true }],
  });
  assert.strictEqual(c.cmd, 'ipc_subtitle_save');
  assert.deepStrictEqual(c.args.opts, {
    format: 'ass', cues: [{ t0Ms: 0, t1Ms: 1200, text: '你好' }], name: '字幕', fontSize: 28, posRatio: 0.3,
  });

  c = await call('media:run', { tool: 'trim', jobId: 'job1', params: { start: 1, end: 2 } });
  assert.deepStrictEqual(c, { cmd: 'ipc_media_run', args: { payload: { tool: 'trim', jobId: 'job1', params: { start: 1, end: 2 } } } });

  c = await call('media:previewFrame', { filePath: '/tmp/a.mp4', timeSec: 1.25, key: 'k1', transfer: 'hlg' });
  assert.deepStrictEqual(c.args, { opts: { filePath: '/tmp/a.mp4', timeSec: 1.25, key: 'k1', transfer: 'hlg' } });

  c = await call('media:thumb', '/tmp/a.mp4', 0.5, 'th1');
  assert.deepStrictEqual(c.args, { opts: { file: '/tmp/a.mp4', timeSec: 0.5, key: 'th1' } });

  c = await call('update:install', { zipPath: 'z.zip', sha256: 'abc', size: 1024 });
  assert.deepStrictEqual(c.args, { opts: { zipPath: 'z.zip', sha256: 'abc', size: 1024 } });

  c = await call('window:attention', true);
  assert.deepStrictEqual(c.args, { on: true });

  let rejected = false;
  try { await api.invoke('unknown:channel'); } catch (e) { rejected = /未知调用/.test(e.message); }
  assert(rejected, 'unknown channel rejects');

  console.log(`bridge tests passed: ${seen.size} channels mapped to 60 typed commands`);
})().catch((e) => { console.error(e); process.exit(1); });
