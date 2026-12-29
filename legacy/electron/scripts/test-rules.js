'use strict';
/* 解析规则热更新单测：不依赖外网，起本机 HTTP 服务验证域名路由与规则提取 */
const http = require('http');
const assert = require('assert');
const Rules = require('../src/main/rules');
const { Parser } = require('../src/main/parsers');

function ok(name, cond, detail) {
  if (!cond) {
    console.log('FAIL ' + name + (detail ? ' :: ' + detail : ''));
    process.exitCode = 1;
  } else {
    console.log('PASS ' + name);
  }
}

(async () => {
  let threw = false;
  try { Rules.normalizePack({ schema: 2, platforms: {} }); } catch (e) { threw = true; }
  ok('拒绝错误 schema', threw);

  let msg = '';
  try { Rules.normalizePack('not json'); } catch (e) { msg = String(e && e.message); }
  ok('拒绝非法 JSON', !!msg);

  const pack = Rules.applyRaw({
    schema: 1,
    version: '2099.01.01.1',
    platforms: {
      demo: {
        name: '短视频',
        zh: '示例站',
        hosts: ['example.test'],
        title: ['"custom_title"\\s*:\\s*"([^"]+)"'],
        author: ['"custom_author"\\s*:\\s*"([^"]+)"'],
        cover: ['"custom_cover"\\s*:\\s*"([^"]+)"'],
        video: ['"custom_video"\\s*:\\s*"([^"]+)"'],
        images: ['"custom_img"\\s*:\\s*"([^"]+)"'],
        excludeVideo: ['/ad/'],
        excludeImage: ['avatar']
      },
      broken: { title: ['([unclosed'] }
    }
  }, '单测');
  ok('规则包解析', pack.version === '2099.01.01.1');
  ok('非法正则被忽略', !!Rules.platform('broken') === false);
  ok('域名路由（子域名）', Parser.detect('https://v.example.test/p/1') === 'demo');
  ok('平台名称覆写', Parser.platformName('demo') === '短视频' && Parser.platformZh('demo') === '示例站');
  ok('规则提取', Rules.pick('{"custom_title":"标题A"}', 'demo', 'title') === '标题A');
  ok('排除规则', Rules.isExcluded('https://cdn.test/ad/a.mp4', 'demo', 'excludeVideo'));

  const html = '<html><head><title>旧标题</title></head><body>' +
    '"custom_title":"规则标题","custom_author":"规则作者","custom_cover":"https://img.test/c.jpg",' +
    '"custom_video":"https://cdn.test/v/main.mp4",' +
    '"custom_img":"https://img.test/p1.jpg","custom_img":"https://img.test/avatar.jpg",' +
    'https://cdn.test/ad/bad.mp4' +
    '</body></html>';
  const srv = http.createServer((req, res) => {
    res.writeHead(200, { 'Content-Type': 'text/html; charset=utf-8' });
    res.end(html);
  });
  await new Promise((resolve) => srv.listen(0, '127.0.0.1', resolve));
  const port = srv.address().port;
  try {
    const it = await Parser.parseByPage('http://127.0.0.1:' + port + '/p/1', 'demo', '');
    ok('parseByPage 标题规则优先', it && it.title === '规则标题', it && it.title);
    ok('parseByPage 作者规则优先', it && it.author === '规则作者', it && it.author);
    ok('parseByPage 封面规则优先', it && it.cover === 'https://img.test/c.jpg', it && it.cover);
    ok('parseByPage 视频规则优先且排除广告后缀', it && it.videoUrl === 'https://cdn.test/v/main.mp4', it && it.videoUrl);
    ok('parseByPage 无视频时图集规则才生效', it && it.images.length === 0, it && JSON.stringify(it.images));
  } finally {
    srv.close();
  }

  // 图集分支：页面没有可用视频时，规则图集优先并过滤 avatar
  Rules.applyRaw({
    schema: 1, version: '2099.01.01.2',
    platforms: { demo: pack.platforms.demo ? undefined : undefined }
  }, '单测');
  const imgPack = Rules.applyRaw({
    schema: 1, version: '2099.01.01.3',
    platforms: {
      demo: {
        hosts: ['example.test'],
        images: ['"pic"\\s*:\\s*"([^"]+)"'],
        excludeImage: ['avatar']
      }
    }
  }, '单测');
  const html2 = '<html><body>"pic":"https://img.test/a.jpg","pic":"https://img.test/avatar.jpg"</body></html>';
  const srv2 = http.createServer((req, res) => { res.writeHead(200, { 'Content-Type': 'text/html' }); res.end(html2); });
  await new Promise((resolve) => srv2.listen(0, '127.0.0.1', resolve));
  try {
    const it = await Parser.parseByPage('http://127.0.0.1:' + srv2.address().port + '/p/2', 'demo', '');
    ok('parseByPage 图集规则提取并排除头像', it && it.images.length === 1 && it.images[0] === 'https://img.test/a.jpg', it && JSON.stringify(it.images));
  } finally {
    srv2.close();
  }
  console.log('RESULTS ' + (process.exitCode ? 'FAIL' : 'PASS'));
})();
