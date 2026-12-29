'use strict';

/** 单条解析诊断记录：只保留最近若干条，方便排查是接口改版、登录失效还是网络问题 */
class ParseDiag {
  constructor() {
    this.list = [];
    this.MAX = 30;
  }

  load(raw) {
    this.list = [];
    try {
      const arr = Array.isArray(raw) ? raw : (typeof raw === 'string' && raw.length > 2 ? JSON.parse(raw) : []);
      if (!Array.isArray(arr)) return;
      for (const it of arr) {
        if (it && typeof it === 'object') this.list.push(it);
      }
      while (this.list.length > this.MAX) this.list.shift();
    } catch (e) { this.list = []; }
  }

  dump() { return this.list.slice(); }

  add(platform, strategy, ok, ms, err, link) {
    const e = {
      at: Date.now(),
      platform: String(platform || ''),
      strategy: String(strategy || ''),
      ok: !!ok,
      ms: Math.max(0, Number(ms) || 0),
      err: '',
      host: ''
    };
    try {
      const s = String(link || '');
      const p = s.indexOf('://');
      const rest = p >= 0 ? s.slice(p + 3) : s;
      const slash = rest.indexOf('/');
      let host = slash >= 0 ? rest.slice(0, slash) : rest;
      if (host.length > 40) host = host.slice(0, 40);
      e.host = host;
    } catch (e2) { e.host = ''; }
    const msg = String(err || '');
    e.err = msg.length > 120 ? msg.slice(0, 120) : msg;
    this.list.push(e);
    while (this.list.length > this.MAX) this.list.shift();
  }

  lines(max) {
    const out = [];
    const n = this.list.length;
    const start = n > max ? n - max : 0;
    for (let i = n - 1; i >= start; i--) {
      const e = this.list[i] || {};
      const d = new Date(Number(e.at) || Date.now());
      const hh = d.getHours() < 10 ? '0' + d.getHours() : '' + d.getHours();
      const mm = d.getMinutes() < 10 ? '0' + d.getMinutes() : '' + d.getMinutes();
      let ln = hh + ':' + mm + ' ' + (e.platform || '') + '/' + (e.strategy || '') + ' ' +
        (e.ok ? '成功' : '失败') + ' ' + (Number(e.ms) || 0) + 'ms';
      if (e.host) ln += ' ' + e.host;
      if (!e.ok && e.err) ln += ' · ' + e.err;
      out.push(ln);
    }
    return out;
  }

  clear() { this.list = []; }
}

module.exports = { ParseDiag };
