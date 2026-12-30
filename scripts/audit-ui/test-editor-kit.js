/* 剪辑器纯计算模块离线单测（无 Electron 依赖） */
const fs = require('fs');
const path = require('path');
const vm = require('vm');
const assert = require('assert');

const repo = path.resolve(__dirname, '..', '..');
const kitSrc = fs.readFileSync(path.join(repo, 'renderer/js/editor-kit.js'), 'utf8');
const sandbox = { window: { YK: {} } };
sandbox.window.window = sandbox.window;
vm.createContext(sandbox);
vm.runInContext(kitSrc, sandbox);
const K = sandbox.window.YK.editorKit;
assert(K, 'editorKit should be installed on YK');
assert.strictEqual(K.FILTERS.length, 10);
assert.strictEqual(K.EMOJIS.length, 12);
assert.strictEqual(K.COLORS.length, 8);

const segs = [{ s: 0, e: 10 }, { s: 20, e: 30, gapBeforeMs: 500 }];
const base = {
  info: { duration: 30, width: 1920, height: 1080, displayWidth: 1920, displayHeight: 1080, fps: 30 },
  segs: [{ s: 0, e: 30 }], speed: 1, cropRatio: '', rotate: 0, mirror: false,
  filterKey: 'original', filterStrength: 100, brightness: 0, contrast: 0, saturation: 0,
  texts: [], pips: [], bgmPath: '', muted: false, volume: 1, resolution: 'source', fps: 0, bitrate: 'mid'
};
assert.strictEqual(K.totalSegDur(segs), 20);
assert.strictEqual(K.totalGapSec(segs), 0.5);
assert(Math.abs(K.outDurSec({ segs, speed: 2 }) - 10.5) < 1e-9);
assert.strictEqual(K.canOrigDirect(base), true);
assert.strictEqual(K.canOrigDirect({ ...base, filterKey: 'warm' }), false);
assert.strictEqual(K.canOrigDirect({ ...base, texts: [{ text: 'a' }] }), false);
assert(K.estSizeMB(base) > 0);
assert(K.estSizeMB({ ...base, resolution: '720' }) < K.estSizeMB(base));
assert.strictEqual(K.filterCss({ ...base, filterStrength: 0 }), 'none');
assert.strictEqual(
  K.filterCss({ ...base, filterKey: 'warm', filterStrength: 100 }),
  'sepia(0.220) saturate(1.180) contrast(1.060) brightness(1.020)'
);
assert.strictEqual(K.filterCss({ ...base, filterKey: 'original', brightness: 10 }), 'brightness(1.100)');
assert.strictEqual(K.clampRate(0.1), 0.25);
assert.strictEqual(K.clampRate(9), 4);
assert(Math.abs(K.mapSrcSecToOut(segs, 2, 25) - 8) < 1e-9);
assert(Math.abs(K.mapSrcSecToOut(segs, 2, 5) - 2.5) < 1e-9);
assert(Math.abs(K.mapSrcSecToOut(segs, 2, 99) - 10.5) < 1e-9);
assert(Math.abs(K.srcTimeToOutput(segs, 2, 25) - 8) < 1e-9);
assert(Math.abs(K.outputTimeOf(segs, 2, 25) - 8) < 1e-9);
assert(Math.abs(K.pipHFrac(base.info, { aspect: 16 / 9 }, 0.3) - 0.3) < 1e-9);
assert.strictEqual(K.pipHFrac(null, {}, 0.4), 0.4);
console.log('editor-kit tests passed: 22 assertions');
