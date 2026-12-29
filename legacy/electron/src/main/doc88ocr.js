'use strict';
/**
 * 道客巴巴试读页 OCR（对应鸿蒙 Doc88Ocr / CoreVisionKit）。
 * Windows 使用系统内置 Windows.Media.Ocr（PowerShell WinRT），无需额外安装依赖；
 * 非 Windows 或系统缺少中文 OCR 语言包时返回空串，由上游降级为试读页图片。
 */
const fs = require('fs');
const os = require('os');
const path = require('path');
const { spawn } = require('child_process');

const PS_SCRIPT = [
  "$ErrorActionPreference='Stop'",
  '$OutputEncoding=[System.Text.Encoding]::UTF8',
  '[Console]::OutputEncoding=[System.Text.Encoding]::UTF8',
  "$raw=[Console]::In.ReadToEnd()",
  '$paths=$raw | ConvertFrom-Json',
  'Add-Type -AssemblyName System.Runtime.WindowsRuntime',
  '$asTaskGeneric=([System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object { $_.Name -eq "AsTask" -and $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq "IAsyncOperation``1" })[0]',
  'function Await($op,$type){$m=$asTaskGeneric.MakeGenericMethod($type);$t=$m.Invoke($null,@($op));$t.Wait(-1)|Out-Null;$t.Result}',
  '[Windows.Storage.StorageFile,Windows.Storage,ContentType=WindowsRuntime] | Out-Null',
  '[Windows.Storage.Streams.IRandomAccessStream,Windows.Storage.Streams,ContentType=WindowsRuntime] | Out-Null',
  '[Windows.Graphics.Imaging.BitmapDecoder,Windows.Graphics.Imaging,ContentType=WindowsRuntime] | Out-Null',
  '[Windows.Graphics.Imaging.SoftwareBitmap,Windows.Graphics.Imaging,ContentType=WindowsRuntime] | Out-Null',
  '[Windows.Media.Ocr.OcrEngine,Windows.Foundation,ContentType=WindowsRuntime] | Out-Null',
  '[Windows.Media.Ocr.OcrResult,Windows.Foundation,ContentType=WindowsRuntime] | Out-Null',
  '$engine=$null',
  '[Windows.Globalization.Language,Windows.Foundation,ContentType=WindowsRuntime] | Out-Null',
  'try{ $zh=New-Object Windows.Globalization.Language("zh-Hans-CN"); $engine=[Windows.Media.Ocr.OcrEngine]::TryCreateFromLanguage($zh) }catch{}',
  'if($null -eq $engine){ $engine=[Windows.Media.Ocr.OcrEngine]::TryCreateFromUserProfileLanguages() }',
  'if($null -eq $engine){ exit 3 }',
  '$out=@()',
  'foreach($p in $paths){',
  '  try{',
  '    $file=Await ([Windows.Storage.StorageFile]::GetFileFromPathAsync($p)) ([Windows.Storage.StorageFile])',
  '    $stream=Await ($file.OpenAsync([Windows.Storage.FileAccessMode]::Read)) ([Windows.Storage.Streams.IRandomAccessStream])',
  '    $decoder=Await ([Windows.Graphics.Imaging.BitmapDecoder]::CreateAsync($stream)) ([Windows.Graphics.Imaging.BitmapDecoder])',
  '    $bitmap=Await ($decoder.GetSoftwareBitmapAsync()) ([Windows.Graphics.Imaging.SoftwareBitmap])',
  '    $res=Await ($engine.RecognizeAsync($bitmap)) ([Windows.Media.Ocr.OcrResult])',
  '    $out += $res.Text',
  '    $stream.Dispose()',
  '  }catch{$out += ""}',
  '}',
  '$out | ConvertTo-Json -Compress'
].join('\r\n');

function recognizeViaWinOcr(filePaths) {
  return new Promise((resolve) => {
    if (process.platform !== 'win32') { resolve([]); return; }
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'yk-doc88-'));
    const ps1 = path.join(dir, 'ocr.ps1');
    try { fs.writeFileSync(ps1, PS_SCRIPT, 'utf8'); } catch (e) { resolve([]); return; }
    let child;
    try {
      child = spawn('powershell.exe', ['-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', ps1], {
        stdio: ['pipe', 'pipe', 'pipe'], windowsHide: true
      });
    } catch (e) {
      try { fs.rmSync(dir, { recursive: true, force: true }); } catch (e2) { /* ignore */ }
      resolve([]);
      return;
    }
    let out = '';
    let settled = false;
    const finish = (arr) => {
      if (settled) return;
      settled = true;
      try { fs.rmSync(dir, { recursive: true, force: true }); } catch (e) { /* ignore */ }
      resolve(Array.isArray(arr) ? arr : []);
    };
    child.stdout.on('data', (d) => { out += d.toString('utf8'); });
    child.on('error', () => finish([]));
    child.on('close', () => {
      try {
        const j = JSON.parse(out.trim());
        if (Array.isArray(j)) finish(j);
        else if (typeof j === 'string' && j) finish([j]);
        else finish([]);
      } catch (e) { finish([]); }
    });
    const timer = setTimeout(() => { try { child.kill(); } catch (e) { /* ignore */ } finish([]); }, 90000);
    timer.unref && timer.unref();
    try {
      child.stdin.write(JSON.stringify(filePaths));
      child.stdin.end();
    } catch (e) { finish([]); }
  });
}

/** 识别 dataUrl 数组，返回按页拼接的正文（识别失败返回空串） */
async function recognizePages(dataUrls) {
  if (!Array.isArray(dataUrls) || dataUrls.length === 0) return '';
  if (process.platform !== 'win32') return '';
  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), 'yk-doc88img-'));
  try {
    const files = [];
    for (let i = 0; i < dataUrls.length && i < 8; i++) {
      const m = /^data:image\/(png|jpe?g);base64,(.+)$/i.exec(String(dataUrls[i] || ''));
      if (!m) continue;
      const ext = m[1].toLowerCase().indexOf('png') === 0 ? '.png' : '.jpg';
      const fp = path.join(tmpDir, 'page' + i + ext);
      try {
        fs.writeFileSync(fp, Buffer.from(m[2], 'base64'));
        files.push(fp);
      } catch (e) { /* ignore */ }
    }
    if (files.length === 0) return '';
    const pages = await recognizeViaWinOcr(files);
    return pages.map((t) => String(t || '').trim()
      .replace(/([\u4e00-\u9fff])\s+(?=[\u4e00-\u9fff，。！？；：、）》】”’])/g, '$1'))
      .filter((t) => t.length > 0).join('\n').trim();
  } catch (e) {
    return '';
  } finally {
    try { fs.rmSync(tmpDir, { recursive: true, force: true }); } catch (e) { /* ignore */ }
  }
}

module.exports = { recognizePages };
