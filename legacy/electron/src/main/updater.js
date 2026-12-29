'use strict';
/**
 * 应用内更新：
 *  - 更新清单托管在 GitHub / AtomGit 仓库 main 分支的 latest.json
 *  - 安装包同时上传到两个平台的 Release，下载时自动按顺序回退
 *  - 下载完成后校验大小与 SHA256，再由独立 PowerShell 脚本
 *    在本进程退出后静默运行安装程序并重新启动新版本（兼容旧版 zip 覆盖安装）
 */
const fs = require('fs');
const os = require('os');
const path = require('path');
const crypto = require('crypto');
const { spawn } = require('child_process');

const GITHUB_REPO = 'meng587/yingke';
const ATOMGIT_REPO = 'ZhangMC666/yingke';

/** 默认清单源：AtomGit 优先（国内访问稳定），GitHub 兜底 */
const MANIFEST_SOURCES = [
  { name: 'AtomGit', url: 'https://api.atomgit.com/api/v5/repos/' + ATOMGIT_REPO + '/raw/latest.json?ref=main' },
  { name: 'GitHub', url: 'https://raw.githubusercontent.com/' + GITHUB_REPO + '/main/latest.json' }
];

function normalizeVersion(v) {
  return String(v === undefined || v === null ? '' : v).trim().replace(/^v/i, '');
}

function parseVersion(v) {
  const m = normalizeVersion(v).match(/^(\d+)(?:\.(\d+))?(?:\.(\d+))?(?:[-+].*)?$/);
  if (!m) return null;
  return [Number(m[1]), Number(m[2] || 0), Number(m[3] || 0)];
}

function compareVersions(a, b) {
  const A = parseVersion(a) || [0, 0, 0];
  const B = parseVersion(b) || [0, 0, 0];
  for (let i = 0; i < 3; i++) {
    if (A[i] > B[i]) return 1;
    if (A[i] < B[i]) return -1;
  }
  return 0;
}

function normalizeAsset(a) {
  if (!a || typeof a !== 'object') return null;
  let urls = Array.isArray(a.urls) ? a.urls.slice() : [];
  if (!urls.length && a.url) urls = [a.url];
  urls = urls.map((u) => String(u || '').trim()).filter((u) => /^https?:\/\//i.test(u));
  if (!urls.length) return null;
  return {
    file: String(a.file || a.name || 'yingke-update.zip'),
    size: Number(a.size) || 0,
    sha256: String(a.sha256 || '').toLowerCase(),
    urls
  };
}

function normalizeManifest(raw) {
  const m = typeof raw === 'string' ? JSON.parse(raw) : raw;
  if (!m || typeof m !== 'object') throw new Error('更新清单格式无效');
  const version = normalizeVersion(m.version);
  if (!parseVersion(version)) throw new Error('更新清单版本号无效');
  if (!m.assets || typeof m.assets !== 'object') throw new Error('更新清单缺少安装包信息');
  const minRaw = normalizeVersion(m.minVersion || m.min_version || '');
  if (minRaw && !parseVersion(minRaw)) throw new Error('更新清单 minVersion 无效');
  return {
    version,
    minVersion: minRaw,
    notes: String(m.notes || m.body || ''),
    publishedAt: String(m.publishedAt || m.pubDate || ''),
    assets: m.assets
  };
}

function pickAsset(manifest, platform, arch) {
  if (!manifest || !manifest.assets) return null;
  const p = platform || process.platform;
  const a = arch || process.arch;
  const assets = manifest.assets;
  if (Array.isArray(assets)) {
    const hit = assets.find((x) => x && (!x.platform || x.platform === p) && (!x.arch || x.arch === a));
    return normalizeAsset(hit);
  }
  return normalizeAsset(assets[p + '-' + a] || assets[p] || null);
}

function netGetText(url, timeoutMs) {
  const { net } = require('electron');
  return new Promise((resolve, reject) => {
    let req = null;
    let settled = false;
    let timer = null;
    const finish = (err, val) => {
      if (settled) return;
      settled = true;
      if (timer) clearTimeout(timer);
      if (err) reject(err); else resolve(val);
    };
    try {
      req = net.request({ method: 'GET', url, redirect: 'follow', useSessionCookies: false });
    } catch (e) {
      return finish(e);
    }
    req.setHeader('User-Agent', 'yingke-updater/1.0');
    req.setHeader('Cache-Control', 'no-cache');
    timer = setTimeout(() => {
      try { req.abort(); } catch (e) { /* ignore */ }
      finish(new Error('请求超时'));
    }, timeoutMs || 8000);
    req.on('response', (res) => {
      if (res.statusCode < 200 || res.statusCode >= 300) {
        res.on('data', () => {});
        try { req.abort(); } catch (e) { /* ignore */ }
        return finish(new Error('HTTP ' + res.statusCode));
      }
      const chunks = [];
      let total = 0;
      res.on('data', (c) => {
        const buf = Buffer.isBuffer(c) ? c : Buffer.from(c);
        total += buf.length;
        if (total > 2 * 1024 * 1024) {
          try { req.abort(); } catch (e) { /* ignore */ }
          return finish(new Error('更新清单过大'));
        }
        chunks.push(buf);
      });
      res.on('end', () => finish(null, Buffer.concat(chunks).toString('utf8')));
      res.on('error', (e) => finish(e));
    });
    req.on('error', (e) => finish(e));
    req.on('abort', () => finish(new Error('请求已中断')));
    req.end();
  });
}

/** 读取更新清单（可用 YINGKE_UPDATE_MANIFEST 覆盖，便于测试） */
async function loadManifest(sources) {
  const override = String(process.env.YINGKE_UPDATE_MANIFEST || '').trim();
  let list = Array.isArray(sources) && sources.length ? sources : MANIFEST_SOURCES;
  if (override) list = [{ name: /^https?:/i.test(override) ? '自定义源' : '本地文件', url: override }];
  const errors = [];
  for (const src of list) {
    try {
      let text;
      if (/^https?:/i.test(src.url)) text = await netGetText(src.url, 8000);
      else {
        const p = src.url.replace(/^file:\/\//i, '');
        text = fs.readFileSync(p, 'utf8');
      }
      const manifest = normalizeManifest(text);
      return { manifest, source: src.name, manifestUrl: src.url };
    } catch (e) {
      errors.push(src.name + ': ' + ((e && e.message) || String(e)));
    }
  }
  throw new Error('无法获取更新信息（' + errors.join('；') + '）');
}

async function checkForUpdate(opts) {
  opts = opts || {};
  const electron = require('electron');
  const current = normalizeVersion(opts.currentVersion || (electron.app && electron.app.getVersion ? electron.app.getVersion() : '0.0.0'));
  const platform = opts.platform || process.platform;
  const arch = opts.arch || process.arch;
  const { manifest, source } = await loadManifest(opts.sources);
  const hasUpdate = compareVersions(manifest.version, current) > 0;
  const required = !!(manifest.minVersion && compareVersions(current, manifest.minVersion) < 0);
  const asset = pickAsset(manifest, platform, arch);
  if ((hasUpdate || required) && !asset) {
    return { ok: false, current, latest: manifest.version, error: '新版本暂未提供适配当前系统的安装包（' + platform + '-' + arch + '）' };
  }
  if (asset && hasUpdate && !/^[a-f0-9]{64}$/i.test(String(asset.sha256 || ''))) {
    return { ok: false, current, latest: manifest.version, error: '更新清单缺少安装包 SHA256 校验值，已拒绝更新' };
  }
  return {
    ok: true,
    current,
    latest: manifest.version,
    minVersion: manifest.minVersion || '',
    required: required,
    hasUpdate: hasUpdate || required,
    notes: manifest.notes,
    publishedAt: manifest.publishedAt,
    asset,
    source
  };
}

function downloadOnce(url, partPath, asset, onProgress) {
  const { net } = require('electron');
  return new Promise((resolve, reject) => {
    let req = null;
    let ws = null;
    let settled = false;
    let timer = null;
    const hash = crypto.createHash('sha256');
    let received = 0;
    let total = Number(asset.size) || 0;
    let lastEmit = 0;

    const cleanup = () => {
      if (timer) clearTimeout(timer);
      try { if (ws) ws.destroy(); } catch (e) { /* ignore */ }
    };
    const fail = (err) => {
      if (settled) return;
      settled = true;
      cleanup();
      try { req.abort(); } catch (e) { /* ignore */ }
      try { fs.unlinkSync(partPath); } catch (e) { /* ignore */ }
      reject(err);
    };

    try {
      req = net.request({ method: 'GET', url, redirect: 'follow', useSessionCookies: false });
    } catch (e) {
      return fail(e);
    }
    req.setHeader('User-Agent', 'yingke-updater/1.0');
    timer = setTimeout(() => fail(new Error('下载超时')), 30 * 60 * 1000);

    req.on('response', (res) => {
      if (res.statusCode < 200 || res.statusCode >= 300) {
        res.on('data', () => {});
        return fail(new Error('HTTP ' + res.statusCode));
      }
      const cl = Number(res.headers['content-length'] || 0) || 0;
      if (cl > 0) total = cl;
      try { fs.unlinkSync(partPath); } catch (e) { /* ignore */ }
      ws = fs.createWriteStream(partPath);
      ws.on('error', fail);
      res.on('data', (chunk) => {
        if (settled) return;
        const buf = Buffer.isBuffer(chunk) ? chunk : Buffer.from(chunk);
        hash.update(buf);
        received += buf.length;
        if (!ws.write(buf)) { try { res.pause(); } catch (e) { /* ignore */ } ws.once('drain', () => { try { res.resume(); } catch (e) { /* ignore */ } }); }
        const now = Date.now();
        if (now - lastEmit > 160) {
          lastEmit = now;
          onProgress({ received, total: total || received, percent: total ? Math.min(100, received / total * 100) : 0, url });
        }
      });
      res.on('end', () => {
        if (settled) return;
        ws.end(() => {
          if (settled) return;
          settled = true;
          if (timer) clearTimeout(timer);
          onProgress({ received, total: total || received, percent: 100, url });
          if (asset.size && Math.abs(received - Number(asset.size)) > 1024) return reject(new Error('更新包大小不符'));
          const sha = hash.digest('hex').toLowerCase();
          const wantSha = String(asset.sha256 || '').trim().toLowerCase();
          if (!/^[a-f0-9]{64}$/.test(wantSha)) return reject(new Error('缺少更新包 SHA256 校验值，已拒绝下载'));
          if (sha !== wantSha) return reject(new Error('更新包 SHA256 校验失败'));
          resolve({ bytes: received, sha256: sha, url });
        });
      });
      res.on('error', fail);
      res.on('aborted', () => fail(new Error('连接中断')));
    });
    req.on('error', fail);
    req.on('abort', () => fail(new Error('下载已中断')));
    req.end();
  });
}

let lastVerified = null;

/** 校验本地文件 SHA256（同步流式读取，避免大包占用内存） */
function verifyFileSha256(filePath, expectedSha, expectedSize) {
  const st = fs.statSync(filePath);
  if (expectedSize && Math.abs(st.size - Number(expectedSize)) > 1024) return { ok: false, error: '更新包大小不符，已拒绝安装' };
  const hash = crypto.createHash('sha256');
  const fd = fs.openSync(filePath, 'r');
  try {
    const buf = Buffer.allocUnsafe(1024 * 1024);
    let n;
    while ((n = fs.readSync(fd, buf, 0, buf.length, null)) > 0) hash.update(buf.subarray(0, n));
  } finally {
    fs.closeSync(fd);
  }
  const got = hash.digest('hex').toLowerCase();
  if (got !== String(expectedSha || '').trim().toLowerCase()) return { ok: false, error: '更新包 SHA256 校验失败，已拒绝安装' };
  return { ok: true, sha256: got };
}

/** 依次尝试清单中的下载源，成功后落到临时目录并校验 */
async function downloadUpdate(asset, opts) {
  opts = opts || {};
  const onProgress = typeof opts.onProgress === 'function' ? opts.onProgress : () => {};
  if (!asset || !Array.isArray(asset.urls) || !asset.urls.length) return { ok: false, error: '没有可用的下载地址' };
  if (!/^[a-f0-9]{64}$/i.test(String(asset.sha256 || ''))) return { ok: false, error: '更新清单缺少安装包 SHA256 校验值，已拒绝更新' };
  const dir = path.join(opts.tempDir || os.tmpdir(), 'yingke-update');
  fs.mkdirSync(dir, { recursive: true });
  const safeName = String(asset.file || 'yingke-update.zip').replace(/[\\/:*?"<>|]/g, '_');
  const finalPath = path.join(dir, safeName);
  const partPath = finalPath + '.part';
  const errors = [];
  for (const url of asset.urls) {
    if (!/^https?:\/\//i.test(url)) continue;
    try {
      const r = await downloadOnce(url, partPath, asset, onProgress);
      try { fs.unlinkSync(finalPath); } catch (e) { /* ignore */ }
      fs.renameSync(partPath, finalPath);
      lastVerified = { zipPath: finalPath, bytes: r.bytes, sha256: r.sha256 };
      return { ok: true, zipPath: finalPath, bytes: r.bytes, sha256: r.sha256, url };
    } catch (e) {
      errors.push(((e && e.message) || String(e)));
    }
  }
  return { ok: false, error: '下载更新失败：' + (errors.length ? errors.join('；') : '无效的下载地址') };
}

/** 运行 PowerShell 脚本文件，等待结束 */
function runPowerShellFile(scriptPath, args, timeoutMs) {
  return new Promise((resolve) => {
    let stdout = '';
    let stderr = '';
    let settled = false;
    const ps = spawn('powershell.exe', [
      '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass',
      '-File', scriptPath
    ].concat(args || []), { windowsHide: true });
    const timer = setTimeout(() => {
      if (settled) return;
      try { ps.kill(); } catch (e) { /* ignore */ }
      if (!settled) { settled = true; resolve({ ok: false, error: '操作超时' }); }
    }, timeoutMs || 180000);
    ps.stdout.on('data', (d) => { stdout += String(d || ''); });
    ps.stderr.on('data', (d) => { stderr += String(d || ''); });
    ps.on('error', (e) => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      resolve({ ok: false, error: (e && e.message) || String(e) });
    });
    ps.on('close', (code) => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      resolve({ ok: code === 0, code, error: code === 0 ? '' : (stderr || stdout || ('退出码 ' + code)).slice(-500) });
    });
  });
}

const EXTRACT_SCRIPT = [
  'param([string]$Zip, [string]$Dest)',
  "$ErrorActionPreference = 'Stop'",
  'if (Test-Path -LiteralPath $Dest) { Remove-Item -LiteralPath $Dest -Recurse -Force }',
  'New-Item -ItemType Directory -Force -Path $Dest | Out-Null',
  'Expand-Archive -LiteralPath $Zip -DestinationPath $Dest -Force'
].join('\r\n');

function buildInstallScript() {
  return [
    'param(',
    '  [int]$WaitPid,',
    '  [string]$SourceDir,',
    '  [string]$TargetDir,',
    '  [string]$ExeName,',
    '  [string]$LogPath',
    ')',
    "$ErrorActionPreference = 'Stop'",
    'function Write-Log([string]$m) {',
    '  try { Add-Content -LiteralPath $LogPath -Value ("[" + (Get-Date -Format "yyyy-MM-dd HH:mm:ss") + "] " + $m) -Encoding UTF8 } catch {}',
    '}',
    'Write-Log ("start waitPid=" + $WaitPid + " source=" + $SourceDir + " target=" + $TargetDir)',
    'try {',
    '  $deadline = (Get-Date).AddSeconds(45)',
    '  while ((Get-Date) -lt $deadline) {',
    '    $p = Get-Process -Id $WaitPid -ErrorAction SilentlyContinue',
    '    if (-not $p) { break }',
    '    Start-Sleep -Milliseconds 400',
    '  }',
    '  Start-Sleep -Milliseconds 1200',
    '  $rc = Start-Process -FilePath "robocopy.exe" -ArgumentList @("`"$SourceDir`"", "`"$TargetDir`"", "/E", "/R:6", "/W:1", "/NFL", "/NDL", "/NJH", "/NJS", "/NP") -Wait -PassThru -WindowStyle Hidden',
    '  Write-Log ("robocopy exit=" + $rc.ExitCode)',
    '  if ($rc.ExitCode -ge 8) { throw ("robocopy failed: " + $rc.ExitCode) }',
    '  $exe = Join-Path $TargetDir $ExeName',
    '  if (-not (Test-Path -LiteralPath $exe)) { throw ("exe not found: " + $exe) }',
    '  Start-Process -FilePath $exe -ArgumentList "--updated" -WorkingDirectory $TargetDir',
    '  Write-Log "relaunched"',
    '} catch {',
    '  Write-Log ("ERROR " + $_.Exception.Message)',
    '  try { $exe = Join-Path $TargetDir $ExeName; if (Test-Path -LiteralPath $exe) { Start-Process -FilePath $exe -WorkingDirectory $TargetDir } } catch {}',
    '}'
  ].join('\r\n');
}

function buildExeInstallScript() {
  return [
    'param(',
    '  [int]$WaitPid,',
    '  [string]$Installer,',
    '  [string]$TargetDir,',
    '  [string]$ExeName,',
    '  [string]$LogPath',
    ')',
    "$ErrorActionPreference = 'Stop'",
    'function Write-Log([string]$m) {',
    '  try { Add-Content -LiteralPath $LogPath -Value ("[" + (Get-Date -Format "yyyy-MM-dd HH:mm:ss") + "] " + $m) -Encoding UTF8 } catch {}',
    '}',
    'Write-Log ("installer start waitPid=" + $WaitPid + " installer=" + $Installer)',
    'try {',
    '  $deadline = (Get-Date).AddSeconds(45)',
    '  while ((Get-Date) -lt $deadline) {',
    '    $p = Get-Process -Id $WaitPid -ErrorAction SilentlyContinue',
    '    if (-not $p) { break }',
    '    Start-Sleep -Milliseconds 400',
    '  }',
    '  Start-Sleep -Milliseconds 1200',
    '  $proc = Start-Process -FilePath $Installer -ArgumentList @("/S") -Wait -PassThru -WindowStyle Hidden',
    '  Write-Log ("installer exit=" + $proc.ExitCode)',
    '  $dirs = @()',
    '  try { $loc = (Get-ItemProperty -Path "HKCU:\\Software\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\映刻" -ErrorAction SilentlyContinue).InstallLocation; if ($loc) { $dirs += $loc } } catch {}',
    '  if ($env:LOCALAPPDATA) { $dirs += (Join-Path $env:LOCALAPPDATA ("Programs\\映刻")) }',
    '  if ($TargetDir) { $dirs += $TargetDir }',
    '  $exe = $null',
    '  foreach ($d in $dirs) { if (-not $d) { continue }; $c = Join-Path $d $ExeName; if (Test-Path -LiteralPath $c) { $exe = $c; break } }',
    '  if (-not $exe) { throw "exe not found after install" }',
    '  Start-Process -FilePath $exe -ArgumentList "--updated" -WorkingDirectory (Split-Path -Parent $exe)',
    '  Write-Log ("relaunched " + $exe)',
    '} catch {',
    '  Write-Log ("ERROR " + $_.Exception.Message)',
    '}'
  ].join('\r\n');
}

/** 在解压目录里定位应用根目录（包含 映刻.exe 的那一层） */
function findAppRoot(stageDir, exeName) {
  const want = String(exeName || '映刻.exe').toLowerCase();
  const root = String(stageDir || '');
  if (!root || !fs.existsSync(root)) return '';
  if (fs.existsSync(path.join(root, want))) return root;
  try {
    for (const name of fs.readdirSync(root)) {
      const p = path.join(root, name);
      if (fs.statSync(p).isDirectory() && fs.existsSync(path.join(p, want))) return p;
    }
  } catch (e) { /* ignore */ }
  return '';
}

function psSingleQuote(s) {
  return "'" + String(s).replace(/'/g, "''") + "'";
}

/** 生成启动脚本：用 Start-Process 拉起安装脚本，保证主程序退出后安装进程仍在运行 */
function buildLauncherScript(psExe, args) {
  const argLine = (args || []).map((a) => '"' + String(a).replace(/"/g, '\\"') + '"').join(' ');
  return [
    "$ErrorActionPreference = 'Stop'",
    'Start-Process -FilePath ' + psSingleQuote(psExe) + ' -ArgumentList ' + psSingleQuote(argLine) + ' -WindowStyle Hidden'
  ].join('\r\n');
}

/**
 * 解压更新包并启动安装脚本；调用方随后退出应用即可完成覆盖重启
 */
async function applyUpdate(packagePath, opts) {
  opts = opts || {};
  const electron = require('electron');
  if (process.platform !== 'win32') return { ok: false, error: '应用内自动安装目前仅支持 Windows 版本' };
  if (!electron.app.isPackaged && !opts.allowDev) return { ok: false, error: '开发模式不支持自动更新，请使用打包后的版本' };
  if (!packagePath || !fs.existsSync(packagePath)) return { ok: false, error: '更新包不存在，请重新下载' };

  // 安装前再次校验：优先使用下载阶段记下的指纹，其次使用调用方传入的清单指纹
  const remembered = lastVerified && lastVerified.zipPath === packagePath ? lastVerified : null;
  const expectedSha = String(opts.expectedSha256 || (remembered && remembered.sha256) || '').trim().toLowerCase();
  const expectedSize = Number(opts.expectedSize || (remembered && remembered.bytes) || 0) || 0;
  if (!/^[a-f0-9]{64}$/.test(expectedSha)) return { ok: false, error: '缺少更新包 SHA256 校验值，已拒绝安装' };
  const vr = verifyFileSha256(packagePath, expectedSha, expectedSize);
  if (!vr.ok) return { ok: false, error: vr.error };

  const exePath = opts.exePath || process.execPath;
  const installDir = path.dirname(exePath);
  const exeName = path.basename(exePath);
  const tempRoot = path.join(opts.tempDir || os.tmpdir(), 'yingke-update');
  fs.mkdirSync(tempRoot, { recursive: true });

  let psExe = path.join(process.env.SystemRoot || 'C:\\Windows', 'System32', 'WindowsPowerShell', 'v1.0', 'powershell.exe');
  if (!fs.existsSync(psExe)) psExe = 'powershell.exe';
  const logPath = path.join(tempRoot, 'apply-update.log');
  try { fs.unlinkSync(logPath); } catch (e) { /* ignore */ }

  const ext = path.extname(packagePath).toLowerCase();
  if (ext === '.exe') {
    const scriptPath = path.join(tempRoot, 'apply-installer.ps1');
    fs.writeFileSync(scriptPath, '\ufeff' + buildExeInstallScript(), 'utf8');
    const psArgs = [
      '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden',
      '-File', scriptPath,
      '-WaitPid', String(process.pid),
      '-Installer', packagePath,
      '-TargetDir', installDir,
      '-ExeName', exeName,
      '-LogPath', logPath
    ];
    const launcherPath = path.join(tempRoot, 'launch-update.ps1');
    fs.writeFileSync(launcherPath, '\ufeff' + buildLauncherScript(psExe, psArgs), 'utf8');
    const lr = await runPowerShellFile(launcherPath, [], 20000);
    if (!lr.ok) return { ok: false, error: '启动更新安装程序失败：' + lr.error };
    return { ok: true, installDir, installerPath: packagePath, logPath, scriptPath, launcherPath };
  }

  // 兼容旧版 zip 更新包：解压后覆盖安装
  const probe = path.join(installDir, '.yk-write-test-' + process.pid);
  try {
    fs.writeFileSync(probe, 'ok');
    fs.unlinkSync(probe);
  } catch (e) {
    return { ok: false, error: '当前安装目录没有写入权限，请重新安装映刻后重试' };
  }
  const stageDir = path.join(tempRoot, 'stage-' + Date.now());
  const extractScript = path.join(tempRoot, 'extract-update.ps1');
  fs.writeFileSync(extractScript, '\ufeff' + EXTRACT_SCRIPT, 'utf8');
  const er = await runPowerShellFile(extractScript, ['-Zip', packagePath, '-Dest', stageDir], 180000);
  if (!er.ok) {
    try { fs.rmSync(stageDir, { recursive: true, force: true }); } catch (e) { /* ignore */ }
    return { ok: false, error: '解压更新包失败：' + er.error };
  }
  const sourceDir = findAppRoot(stageDir, exeName);
  if (!sourceDir) {
    try { fs.rmSync(stageDir, { recursive: true, force: true }); } catch (e) { /* ignore */ }
    return { ok: false, error: '更新包结构异常（未找到 ' + exeName + '）' };
  }

  const scriptPath = path.join(tempRoot, 'apply-update.ps1');
  fs.writeFileSync(scriptPath, '\ufeff' + buildInstallScript(), 'utf8');
  const psArgs = [
    '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden',
    '-File', scriptPath,
    '-WaitPid', String(process.pid),
    '-SourceDir', sourceDir,
    '-TargetDir', installDir,
    '-ExeName', exeName,
    '-LogPath', logPath
  ];
  // 由短生命周期的启动脚本通过 Start-Process 拉起安装脚本：
  // 直接 spawn powershell 并 detached 时，子进程会立即退出，导致安装脚本不执行
  const launcherPath = path.join(tempRoot, 'launch-update.ps1');
  fs.writeFileSync(launcherPath, '\ufeff' + buildLauncherScript(psExe, psArgs), 'utf8');
  const lr = await runPowerShellFile(launcherPath, [], 20000);
  if (!lr.ok) return { ok: false, error: '启动更新安装程序失败：' + lr.error };
  return { ok: true, installDir, sourceDir, logPath, scriptPath, launcherPath };
}

module.exports = {
  MANIFEST_SOURCES,
  normalizeVersion,
  parseVersion,
  compareVersions,
  normalizeManifest,
  pickAsset,
  loadManifest,
  checkForUpdate,
  downloadUpdate,
  applyUpdate,
  buildInstallScript,
  buildExeInstallScript,
  buildLauncherScript,
  findAppRoot,
  verifyFileSha256,
  EXTRACT_SCRIPT
};