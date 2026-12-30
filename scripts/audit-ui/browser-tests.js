/* 映刻桌面端 UI 回归测试（在真实 renderer 页面上下文执行）
 * 覆盖：右键菜单（输入框/文本/历史/任务/解析结果/工具结果/最近导出/批量行）、
 * 键盘列表操作（方向键/Home/End/Enter/Delete/Backspace）、菜单关闭条件与禁用态。 */
window.__runAudit = async function () {
  const YK = window.YK;
  const A = window.__AUDIT__;
  const results = [];
  const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

  function assert(cond, msg) {
    if (!cond) throw new Error(msg || '断言失败');
  }
  function eq(actual, expected, msg) {
    if (actual !== expected) throw new Error((msg || '值不相等') + ': 期望 ' + JSON.stringify(expected) + '，实际 ' + JSON.stringify(actual));
  }
  async function test(name, fn) {
    try {
      await fn();
      results.push({ name, ok: true });
    } catch (e) {
      results.push({ name, ok: false, detail: (e && e.message) || String(e) });
    }
  }
  async function waitFor(fn, timeout) {
    const end = Date.now() + (timeout || 800);
    while (Date.now() < end) {
      try { if (fn()) return true; } catch (e) { /* ignore */ }
      await sleep(15);
    }
    return false;
  }
  function temp(html, tag) {
    const el = document.createElement(tag || 'div');
    el.setAttribute('data-audit-temp', '1');
    if (html) el.innerHTML = html;
    document.querySelector('#pageRoot').appendChild(el);
    return el;
  }
  async function reset() {
    YK.hideContextMenu();
    document.querySelector('#modalRoot').innerHTML = '';
    document.querySelector('#playerRoot').innerHTML = '';
    document.querySelectorAll('[data-audit-temp]').forEach((n) => n.remove());
    if (window.getSelection) window.getSelection().removeAllRanges();
    A.reset();
    YK.parseState.batch.running = false;
    YK.parseState.parsing = false;
    YK.parseState.item = null;
    YK.parseState.error = '';
    YK.parseState.errorMeta = null;
    YK.parseState.batch.note = '';
    YK.parseState.text = '';
    YK.taskTab = 'active';
    YK.state.tool = null;
    YK.state.toolOpts = null;
    YK.state.settings = await window.api.invoke('settings:get');
    YK.state.tasks = await window.api.invoke('tasks:list');
    YK.state.history = await window.api.invoke('history:list');
    await YK.navigate('parse');
    await sleep(15);
    A.calls.length = 0;
  }
  function parseInput() { return YK.$('#parseInput'); }
  function setInput(el, value, s, e) {
    el.value = value;
    el.dispatchEvent(new Event('input', { bubbles: true }));
    el.focus();
    if (s != null) {
      try { el.setSelectionRange(s, e == null ? s : e); } catch (err) { /* number input */ }
    }
    return el;
  }
  function ctxOn(el, x, y) {
    if (el.scrollIntoView) { try { el.scrollIntoView({ block: 'center', inline: 'nearest' }); } catch (e) { /* ignore */ } }
    const r = el.getBoundingClientRect();
    const cx = x != null ? x : Math.round(r.left + Math.min(Math.max(r.width / 2, 4), 40));
    const cy = y != null ? y : Math.round(r.top + Math.min(Math.max(r.height / 2, 4), 14));
    const ev = new MouseEvent('contextmenu', { bubbles: true, cancelable: true, clientX: cx, clientY: cy, button: 2 });
    el.dispatchEvent(ev);
    return ev;
  }
  function items() {
    return YK.$$('#ctxRoot .ctx-item').map((b) => ({
      btn: b,
      label: (b.querySelector('.ctx-label') || {}).textContent || '',
      hint: (b.querySelector('.ctx-key') || {}).textContent || '',
      disabled: !!b.disabled,
      danger: b.classList.contains('danger'),
      active: b.classList.contains('active')
    }));
  }
  function labels() { return items().map((x) => x.label); }
  function item(label) {
    const it = items().find((x) => x.label === label);
    assert(it, '未找到菜单项「' + label + '」，当前：' + labels().join(' / '));
    return it;
  }
  function clickItem(label) {
    const it = item(label);
    assert(!it.disabled, '菜单项被禁用：' + label);
    it.btn.click();
  }
  function press(target, key, opts) {
    const ev = new KeyboardEvent('keydown', Object.assign({ key, bubbles: true, cancelable: true }, opts || {}));
    (target || window).dispatchEvent(ev);
    return ev;
  }
  function activeCtxLabel() {
    const el = YK.$('#ctxRoot .ctx-item.active .ctx-label');
    return el ? el.textContent : '';
  }
  function calls(channel) { return A.calls.filter((c) => c.channel === channel); }
  function called(channel, arg0) {
    return calls(channel).some((c) => arg0 === undefined || c.args[0] === arg0);
  }
  const isMac = (YK.state.appInfo && YK.state.appInfo.platform) === 'darwin';

  /* 1. 解析输入框右键菜单：结构 + 复制选区 */
  await test('解析输入框右键菜单提供粘贴并解析/剪切/复制/粘贴/全选', async () => {
    await reset();
    const ta = setInput(parseInput(), 'hello world', 0, 5);
    ctxOn(ta);
    const ls = labels();
    assert(ls.includes('粘贴并解析') && ls.includes('剪切') && ls.includes('复制') && ls.includes('粘贴') && ls.includes('全选'), '菜单项不完整: ' + ls.join(','));
    assert(!item('复制').disabled && !item('剪切').disabled, '存在选区时复制/剪切应可用');
    clickItem('复制');
    await sleep(20);
    eq(A.clipboard, 'hello', '复制选区内容错误');
    assert(!YK.$('#ctxRoot .ctx-item'), '点击菜单项后应关闭菜单');
  });

  /* 2. 剪切替换选区并触发 input 事件 */
  await test('解析输入框剪切选区后内容与状态同步', async () => {
    await reset();
    const ta = setInput(parseInput(), 'abcdef', 1, 3);
    ctxOn(ta);
    clickItem('剪切');
    await sleep(20);
    eq(A.clipboard, 'bc', '剪切内容错误');
    eq(ta.value, 'adef', '剪切后输入框内容错误');
    eq(YK.parseState.text, 'adef', '剪切后未同步输入状态');
  });

  /* 3. 粘贴替换选区 */
  await test('解析输入框粘贴替换选区并同步状态', async () => {
    await reset();
    A.clipboard = 'Hi';
    const ta = setInput(parseInput(), 'hello world', 0, 5);
    ctxOn(ta);
    clickItem('粘贴');
    await sleep(20);
    eq(ta.value, 'Hi world', '粘贴后输入框内容错误');
    eq(YK.parseState.text, 'Hi world', '粘贴后未同步输入状态');
  });

  /* 4. 粘贴并解析按钮禁用态联动与动作触发 */
  await test('粘贴并解析菜单项受按钮禁用态控制并可触发按钮', async () => {
    await reset();
    const ta = setInput(parseInput(), '', null);
    const btn = YK.$('#pasteBtn');
    btn.disabled = true;
    ctxOn(ta);
    assert(item('粘贴并解析').disabled, '粘贴按钮禁用时菜单项应禁用');
    item('粘贴并解析').btn.click();
    eq(A.pasteClicks || 0, 0, '禁用项不应触发动作');
    assert(YK.$('#ctxRoot .ctx-item'), '点击禁用项不应关闭菜单');
    YK.hideContextMenu();
    btn.disabled = false;
    btn.onclick = () => { A.pasteClicks++; };
    ctxOn(ta);
    clickItem('粘贴并解析');
    await sleep(15);
    eq(A.pasteClicks, 1, '点击粘贴并解析应触发粘贴按钮');
  });

  /* 5. 数字输入框：整值复制 / 整值粘贴且不抛错 */
  await test('数字输入框支持右键整值复制与粘贴', async () => {
    await reset();
    const wrap = temp('<input type="number" value="42" style="width:120px;height:30px">');
    const inp = wrap.querySelector('input');
    let inputEvents = 0;
    inp.addEventListener('input', () => { inputEvents++; });
    ctxOn(inp);
    assert(!item('复制').disabled, '数字输入框有值时复制应可用');
    clickItem('复制');
    await sleep(20);
    eq(A.clipboard, '42', '数字输入框复制整值失败');
    A.clipboard = '99';
    ctxOn(inp);
    clickItem('粘贴');
    await sleep(20);
    eq(inp.value, '99', '数字输入框粘贴整值失败');
    assert(inputEvents >= 1, '数字输入框粘贴后应触发 input 事件');
  });

  /* 6. 只读输入框不显示剪切/粘贴 */
  await test('只读输入框菜单仅保留复制与全选', async () => {
    await reset();
    const wrap = temp('<input type="text" readonly value="readonly" style="width:160px;height:30px">');
    const inp = wrap.querySelector('input');
    inp.focus();
    inp.setSelectionRange(0, 4);
    ctxOn(inp);
    const ls = labels();
    assert(!ls.includes('剪切') && !ls.includes('粘贴'), '只读输入框不应出现剪切/粘贴: ' + ls.join(','));
    assert(ls.includes('复制') && ls.includes('全选'), '只读输入框应保留复制/全选');
    clickItem('复制');
    await sleep(20);
    eq(A.clipboard, 'read', '只读输入框复制选区失败');
  });

  /* 7. 选中文本复制保留首尾空白与换行 */
  await test('页面选中文本复制保留首尾空格和换行', async () => {
    await reset();
    const raw = '  spaced text \nsecond line  ';
    const div = temp('', 'div');
    div.textContent = raw;
    div.setAttribute('tabindex', '-1');
    div.style.cssText = 'white-space:pre;padding:4px;user-select:text;-webkit-user-select:text;';
    div.focus();
    const range = document.createRange();
    range.selectNodeContents(div);
    const sel = window.getSelection();
    sel.removeAllRanges();
    sel.addRange(range);
    ctxOn(div);
    assert(labels().length === 1 && labels()[0] === '复制', '选中文本菜单应只有复制: ' + labels().join(','));
    clickItem('复制');
    await sleep(20);
    eq(A.clipboard, raw, '选中文本应保留原始空白');
  });

  /* 8. 菜单键盘导航（↑↓/Home/End/Enter/Esc） */
  await test('右键菜单支持键盘上下/Home/End 选择与 Enter 执行', async () => {
    await reset();
    const ta = setInput(parseInput(), 'abc', 0, 1);
    ctxOn(ta);
    press(window, 'ArrowDown');
    eq(activeCtxLabel(), '粘贴并解析', '第一次 ArrowDown 应选中首个可用项');
    press(window, 'ArrowDown');
    eq(activeCtxLabel(), '剪切', '第二次 ArrowDown 应移到下一项');
    press(window, 'End');
    eq(activeCtxLabel(), '全选', 'End 应跳到末项');
    press(window, 'Home');
    eq(activeCtxLabel(), '粘贴并解析', 'Home 应跳到首项');
    YK.hideContextMenu();
    // 用键盘执行「全选」以外的一个安全项：移动到全选确认聚焦/选择
    ctxOn(ta);
    press(window, 'End');
    press(window, 'Enter');
    await sleep(15);
    assert(!YK.$('#ctxRoot .ctx-item'), 'Enter 执行后菜单应关闭');
    eq(document.activeElement, ta, '全选动作应让输入框保持焦点');
    // Esc 关闭
    ctxOn(ta);
    press(window, 'Escape');
    assert(!YK.$('#ctxRoot .ctx-item'), 'Esc 应关闭菜单');
  });

  /* 9. 菜单关闭条件：Tab/字符/滚轮/滚动/点击外部/blur */
  await test('右键菜单在 Tab/字符/滚轮/滚动/外部点击/失焦时关闭且不吞默认行为', async () => {
    await reset();
    const ta = setInput(parseInput(), 'abc', 0, 1);
    ctxOn(ta);
    let ev = press(window, 'Tab');
    assert(!YK.$('#ctxRoot .ctx-item'), 'Tab 应关闭菜单');
    assert(ev.defaultPrevented === false, 'Tab 不应被 preventDefault');
    ctxOn(ta);
    ev = press(window, 'x');
    assert(!YK.$('#ctxRoot .ctx-item'), '字符键应关闭菜单');
    assert(ev.defaultPrevented === false, '字符键不应被 preventDefault');
    ctxOn(ta);
    window.dispatchEvent(new WheelEvent('wheel', { bubbles: true, deltaY: 10 }));
    assert(!YK.$('#ctxRoot .ctx-item'), '滚轮应关闭菜单');
    ctxOn(ta);
    window.dispatchEvent(new Event('scroll'));
    assert(!YK.$('#ctxRoot .ctx-item'), '滚动应关闭菜单');
    ctxOn(ta);
    document.querySelector('.brand').dispatchEvent(new MouseEvent('mousedown', { bubbles: true }));
    assert(!YK.$('#ctxRoot .ctx-item'), '点击菜单外部应关闭菜单');
    ctxOn(ta);
    window.dispatchEvent(new Event('blur'));
    assert(!YK.$('#ctxRoot .ctx-item'), '窗口失焦应关闭菜单');
  });

  /* 10. 视口边缘自动避让 */
  await test('右键菜单在视口边缘自动避让', async () => {
    await reset();
    YK.contextMenu(Array.from({ length: 10 }, (_, i) => ({ label: '菜单项 ' + i })), window.innerWidth - 1, window.innerHeight - 1, { title: '边缘测试' });
    const r = YK.$('#ctxRoot .ctx-menu').getBoundingClientRect();
    assert(r.right <= window.innerWidth - 8 + 0.5, '菜单右边超出视口: ' + r.right + ' / ' + window.innerWidth);
    assert(r.bottom <= window.innerHeight - 8 + 0.5, '菜单底边超出视口: ' + r.bottom + ' / ' + window.innerHeight);
    assert(r.left >= 8 - 0.5 && r.top >= 8 - 0.5, '菜单应保留 8px 边距: ' + r.left + ',' + r.top);
    YK.hideContextMenu();
  });

  /* 11. 最近解析记录菜单：填入/复制/删除/清空确认 */
  await test('最近解析记录右键菜单与操作', async () => {
    await reset();
    let hist = YK.$$('.history-item');
    eq(hist.length, 2, '应渲染两条最近解析记录');
    ctxOn(hist[0]);
    const ls = labels();
    ['填入输入框', '复制链接', '删除记录', '清空全部记录…'].forEach((x) => assert(ls.includes(x), '缺少菜单项 ' + x + ': ' + ls.join(',')));
    clickItem('填入输入框');
    await sleep(20);
    eq(parseInput().value, A.history[0], '填入输入框应写入解析框');
    ctxOn(YK.$$('.history-item')[0]);
    clickItem('复制链接');
    await sleep(20);
    eq(A.clipboard, A.history[0], '复制链接内容错误');
    ctxOn(YK.$$('.history-item')[0]);
    clickItem('清空全部记录…');
    await sleep(20);
    assert(YK.$('#modalRoot #mOk'), '清空记录应弹出确认框');
    YK.$('#mOk').click();
    await sleep(40);
    assert(called('history:clear'), '确认后应调用 history:clear');
    eq(YK.$$('.history-item').length, 0, '清空后不应残留历史记录');
    // 删除单条记录
    await reset();
    ctxOn(YK.$$('.history-item')[0]);
    clickItem('删除记录');
    await sleep(40);
    assert(called('history:remove', 'https://v.douyin.com/audit1/'), '应调用 history:remove');
    eq(YK.$$('.history-item').length, 1, '删除后应剩一条记录');
    ctxOn(YK.$$('.history-item')[0]);
    assert(!labels().includes('清空全部记录…'), '仅剩一条记录时不应显示清空全部');
    YK.hideContextMenu();
  });

  /* 12. 批量解析中历史记录菜单禁用 */
  await test('批量解析中最近解析菜单禁填/删/清空且不执行', async () => {
    await reset();
    YK.parseState.batch.running = true;
    const box = YK.$$('.history-item')[0];
    ctxOn(box);
    assert(item('填入输入框').disabled, '批量解析中应禁用填入输入框');
    assert(item('删除记录').disabled, '批量解析中应禁用删除记录');
    assert(item('清空全部记录…').disabled, '批量解析中应禁用清空全部记录');
    const before = parseInput().value;
    item('填入输入框').btn.click();
    await sleep(20);
    eq(parseInput().value, before, '禁用项不应修改输入框');
    assert(!called('history:remove') && !called('history:clear'), '禁用项不应调用后端');
    YK.parseState.batch.running = false;
  });

  /* 13. 历史列表键盘操作 */
  await test('历史记录支持方向键/Home/End/Enter/Delete 操作', async () => {
    await reset();
    const hist = YK.$$('.history-item');
    eq(hist.length, 2);
    hist[0].focus();
    press(hist[0], 'ArrowDown');
    eq(document.activeElement, YK.$$('.history-item')[1], 'ArrowDown 应聚焦下一条');
    press(document.activeElement, 'Home');
    eq(document.activeElement, YK.$$('.history-item')[0], 'Home 应回到首条');
    press(document.activeElement, 'End');
    eq(document.activeElement, YK.$$('.history-item')[1], 'End 应跳到末条');
    press(document.activeElement, 'Enter');
    await sleep(30);
    eq(parseInput().value, A.history[1], 'Enter 应把历史链接填入输入框');
    eq(document.activeElement, parseInput(), 'Enter 后应聚焦解析输入框');
    const target = YK.$$('.history-item')[0];
    const expectRemoved = target.getAttribute('data-url');
    target.focus();
    press(target, 'Delete');
    await sleep(40);
    assert(called('history:remove', expectRemoved), 'Delete 应调用 history:remove');
    eq(YK.$$('.history-item').length, 1, 'Delete 后历史记录应减少');
  });

  /* 14. 任务卡片右键菜单：暂停/继续/已完成 */
  await test('下载任务卡右键菜单按状态提供操作', async () => {
    await reset();
    await YK.navigate('tasks');
    await sleep(20);
    const paused = YK.$('.task-card[data-task-id="t2"]');
    assert(paused, '应渲染暂停任务卡 t2');
    ctxOn(paused);
    const ls = labels();
    ['继续下载', '复制标题', '复制文件路径', '删除任务…'].forEach((x) => assert(ls.includes(x), '暂停任务缺少菜单项 ' + x + ': ' + ls.join(',')));
    eq(item('删除任务…').hint, isMac ? '⌫' : 'Delete', '删除快捷键提示应与平台一致');
    assert(item('删除任务…').danger, '删除项应为危险项');
    clickItem('继续下载');
    await sleep(30);
    assert(called('tasks:resume', 't2'), '继续下载应调用 tasks:resume t2');
    // 已完成任务
    YK.$('.tab[data-tab="done"]').click();
    await sleep(20);
    const done = YK.$('.task-card[data-task-id="t1"]');
    assert(done, '应渲染已完成任务卡 t1');
    ctxOn(done);
    const ls2 = labels();
    ['播放', '带入剪辑', '导出到…', '打开所在文件夹', '复制标题', '复制文件路径', '删除任务…'].forEach((x) => assert(ls2.includes(x), '完成任务缺少菜单项 ' + x + ': ' + ls2.join(',')));
    clickItem('复制标题');
    await sleep(20);
    eq(A.clipboard, '已完成视频', '复制任务标题失败');
  });

  /* 15. 任务列表键盘导航、Enter 执行与 Delete/Backspace 删除确认 */
  await test('下载任务卡支持键盘导航、Enter 执行与删除确认', async () => {
    await reset();
    await YK.navigate('tasks');
    await sleep(20);
    let cards = YK.$$('.task-card');
    eq(cards.length, 3, '进行中/暂停/失败任务应显示 3 条');
    cards[0].focus();
    press(cards[0], 'ArrowDown');
    eq(document.activeElement, YK.$$('.task-card')[1], 'ArrowDown 应移到下一张任务卡');
    press(document.activeElement, 'End');
    eq(document.activeElement, YK.$$('.task-card')[2], 'End 应跳到末张任务卡');
    press(document.activeElement, 'Home');
    eq(document.activeElement, YK.$$('.task-card')[0], 'Home 应回到首张任务卡');
    // 聚焦暂停任务 t2 后 Enter 触发继续
    const paused = YK.$('.task-card[data-task-id="t2"]');
    paused.focus();
    press(paused, 'Enter');
    await sleep(30);
    assert(called('tasks:resume', 't2'), 'Enter 应触发继续下载');
    // Delete 打开确认框，取消不删除
    YK.$('.task-card[data-task-id="t2"]').focus();
    press(document.activeElement, 'Delete');
    await sleep(20);
    assert(YK.$('#modalRoot #mOk'), 'Delete 应弹出删除确认框');
    YK.$('#mCancel').click();
    await sleep(20);
    assert(!called('tasks:remove', 't2'), '取消后不应删除任务');
    // 再次 Delete 并确认
    YK.$('.task-card[data-task-id="t2"]').focus();
    press(document.activeElement, 'Delete');
    await sleep(20);
    YK.$('#mOk').click();
    await sleep(40);
    assert(called('tasks:remove', 't2'), '确认后应调用 tasks:remove t2');
    // Mac 上 Backspace 也应触发删除
    if (isMac) {
      YK.$('.task-card[data-task-id="t3"]').focus();
      press(document.activeElement, 'Backspace');
      await sleep(20);
      assert(YK.$('#modalRoot #mOk'), 'Mac 上 Backspace 应触发删除确认');
      YK.$('#mCancel').click();
    }
  });

  /* 16. 任务进度刷新重渲染时关闭旧右键菜单 */
  await test('任务列表刷新后旧右键菜单自动关闭', async () => {
    await reset();
    await YK.navigate('tasks');
    await sleep(20);
    ctxOn(YK.$('.task-card[data-task-id="t4"]'));
    assert(YK.$('#ctxRoot .ctx-item'), '右键菜单应打开');
    const snapshot = JSON.parse(JSON.stringify(YK.state.tasks));
    A.emit('tasks:update', snapshot);
    await sleep(20);
    assert(!YK.$('#ctxRoot .ctx-item'), '任务列表刷新后菜单应关闭');
  });

  /* 17. 页面切换关闭菜单 */
  await test('切换页面时关闭右键菜单', async () => {
    await reset();
    ctxOn(parseInput());
    assert(YK.$('#ctxRoot .ctx-item'), '右键菜单应打开');
    await YK.navigate('tasks');
    await sleep(20);
    assert(!YK.$('#ctxRoot .ctx-item'), '切换页面后菜单应关闭');
  });

  /* 18. 解析结果/失败结果右键菜单 */
  await test('解析结果与失败结果卡片右键菜单', async () => {
    await reset();
    const hits = [];
    const w1 = temp('<div class="result-card card"><button id="dlBtn">下载</button><button id="copyUrlBtn">复制直链</button><button id="copySourceBtn">复制原链</button><button id="reparseBtn">重解析</button></div>');
    w1.querySelector('#dlBtn').onclick = () => hits.push('dl');
    w1.querySelector('#copyUrlBtn').onclick = () => hits.push('copyUrl');
    w1.querySelector('#copySourceBtn').onclick = () => hits.push('copySource');
    w1.querySelector('#reparseBtn').onclick = () => hits.push('reparse');
    ctxOn(w1.querySelector('.result-card'));
    const ls = labels();
    ['下载到本地', '复制视频直链', '复制原链接', '重新解析'].forEach((x) => assert(ls.includes(x), '成功结果缺少菜单项 ' + x + ': ' + ls.join(',')));
    clickItem('复制原链接');
    await sleep(20);
    eq(hits[0], 'copySource', '点击复制原链接应触发对应按钮');
    const w2 = temp('<div class="result-card card"><button id="retryParseBtn">重试</button><button id="loginParseBtn">登录 B站</button><button id="copyErrBtn">复制错误</button><button id="goMineBtn">去设置</button></div>');
    ctxOn(w2.querySelector('.result-card'));
    const ls2 = labels();
    ['重试解析', '登录 B站', '复制错误信息', '打开解析设置'].forEach((x) => assert(ls2.includes(x), '失败结果缺少菜单项 ' + x + ': ' + ls2.join(',')));
  });

  /* 19. 工具结果卡右键 + Enter 主操作 */
  await test('工具结果卡右键菜单与 Enter 执行首个可用操作', async () => {
    await reset();
    const wrap = temp('<div>' + YK.toolResult({ path: '/tmp/out/result.mp4', kind: 'video', actions: ['play', 'open', 'save', 'edit'] }) + '</div>');
    const card = wrap.querySelector('.res-card');
    assert(card, '应渲染工具结果卡');
    eq(card.getAttribute('tabindex'), '0', '工具结果卡应可聚焦');
    const hits = {};
    ['play', 'open', 'save', 'edit'].forEach((a) => {
      const b = card.querySelector('[data-res-act="' + a + '"]');
      b.onclick = () => { hits[a] = (hits[a] || 0) + 1; };
    });
    card.focus();
    press(card, 'Enter');
    await sleep(15);
    eq(hits.play, 1, 'Enter 应触发播放成片');
    ctxOn(card);
    const ls = labels();
    ['播放成片', '打开文件', '保存到…', '带入剪辑', '复制文件路径', '复制文件名'].forEach((x) => assert(ls.includes(x), '工具结果缺少菜单项 ' + x + ': ' + ls.join(',')));
    clickItem('复制文件名');
    await sleep(20);
    eq(A.clipboard, 'result.mp4', '复制文件名失败');
  });

  /* 20. 我的 · 最近导出：右键 + Enter/Delete */
  await test('最近导出列表支持右键菜单与 Enter/Delete', async () => {
    await reset();
    await YK.navigate('mine');
    assert(await waitFor(() => YK.$('[data-exp-row]'), 800), '我的页面应渲染最近导出');
    const row = YK.$('[data-exp-row]');
    const p = row.getAttribute('data-exp-path');
    row.focus();
    press(row, 'Enter');
    await sleep(30);
    assert(called('exports:open', p), 'Enter 应调用 exports:open');
    ctxOn(YK.$('[data-exp-row]'));
    const ls = labels();
    ['打开', '打开所在文件夹', '复制文件路径', '复制文件名', '移除导出记录'].forEach((x) => assert(ls.includes(x), '最近导出缺少菜单项 ' + x + ': ' + ls.join(',')));
    clickItem('复制文件路径');
    await sleep(20);
    eq(A.clipboard, p, '复制导出路径失败');
    YK.$('[data-exp-row]').focus();
    press(document.activeElement, 'Delete');
    await sleep(40);
    assert(called('exports:remove', p), 'Delete 应调用 exports:remove');
    assert(await waitFor(() => !YK.$('[data-exp-row]'), 800), '移除后应刷新列表');
  });

  /* 21. 批量文件行右键 + Enter/Delete */
  await test('批量文件行支持右键菜单与 Enter/Delete', async () => {
    await reset();
    const wrap = temp('<div data-batch-row tabindex="0" data-batch-path="/tmp/in.mp4" style="position:absolute;left:20px;top:80px;width:260px;height:36px;display:block"><button data-play="/tmp/out/x.mp4">播放</button><button data-reveal="/tmp/out/x.mp4">定位</button><button data-retry>重跑</button><button data-del>移除</button></div>');
    const row = wrap.querySelector('[data-batch-row]');
    const hits = {};
    row.querySelector('[data-play]').onclick = () => { hits.play = (hits.play || 0) + 1; };
    row.querySelector('[data-del]').onclick = () => { hits.del = (hits.del || 0) + 1; };
    row.focus();
    press(row, 'Enter');
    await sleep(15);
    eq(hits.play, 1, 'Enter 应优先播放结果');
    ctxOn(row);
    const ls = labels();
    ['播放结果', '打开输出文件夹', '重跑', '从列表移除', '复制输出路径', '复制源文件路径'].forEach((x) => assert(ls.includes(x), '批量行缺少菜单项 ' + x + ': ' + ls.join(',')));
    clickItem('复制源文件路径');
    await sleep(20);
    eq(A.clipboard, '/tmp/in.mp4', '复制源文件路径失败');
    row.focus();
    press(row, 'Delete');
    await sleep(20);
    eq(hits.del, 1, 'Delete 应触发移除按钮');
  });

  /* 22. 工具中心方向键切换 */
  await test('工具中心卡片支持方向键循环切换', async () => {
    await reset();
    await YK.navigate('tools');
    await sleep(30);
    const cards = YK.$$('#pageRoot [data-tool]');
    assert(cards.length >= 3, '工具中心应渲染工具卡片');
    cards[0].focus();
    press(cards[0], 'ArrowRight');
    eq(document.activeElement, cards[1], 'ArrowRight 应切到下一张工具卡');
    press(cards[1], 'ArrowLeft');
    eq(document.activeElement, cards[0], 'ArrowLeft 应切回上一张');
    press(cards[0], 'ArrowUp');
    eq(document.activeElement, cards[cards.length - 1], '首张按 ArrowUp 应循环到末张');
    press(cards[cards.length - 1], 'ArrowDown');
    eq(document.activeElement, cards[0], '末张按 ArrowDown 应循环到首张');
  });

  /* 23. 菜单标题/分隔线/禁用态/快捷键渲染 */
  await test('右键菜单支持标题/分隔线/禁用项/快捷键渲染', async () => {
    await reset();
    YK.contextMenu([
      { label: '可用项', hint: 'Enter' },
      { type: 'sep' },
      { label: '禁用项', disabled: true },
      { label: '危险项', danger: true }
    ], 50, 50, { title: '标题测试' });
    eq((YK.$('#ctxRoot .ctx-head') || {}).textContent, '标题测试', '标题渲染错误');
    assert(YK.$('#ctxRoot .ctx-sep'), '应渲染分隔线');
    assert(item('禁用项').disabled, '禁用项应为 disabled');
    assert(item('危险项').danger, '危险项样式缺失');
    eq(item('可用项').hint, 'Enter', '快捷键提示错误');
    YK.hideContextMenu();
  });

  /* 24. 空白处右键不弹自定义菜单 */
  await test('空白区域右键不弹出自定义菜单', async () => {
    await reset();
    if (window.getSelection) window.getSelection().removeAllRanges();
    const before = YK.$('#ctxRoot').innerHTML;
    const ev = new MouseEvent('contextmenu', { bubbles: true, cancelable: true, clientX: 2, clientY: 2, button: 2 });
    document.body.dispatchEvent(ev);
    await sleep(15);
    assert(!YK.$('#ctxRoot .ctx-menu') && before === '', '空白区域不应弹自定义菜单');
  });

  /* 25. 剪辑器面板与预览叠层模块 */
  await test('剪辑器面板可渲染、切换标签并添加文字图层', async () => {
    await reset();
    YK.openTool('editor', { presetPath: '/tmp/audit/demo.mp4' });
    assert(await waitFor(() => YK.$('#edPanel .option-tabs') && YK.$('#edOverlay'), 1500), '剪辑器工作区未渲染');
    const tabs = YK.$$('#edPanel .option-tab').map((el) => el.getAttribute('data-etab'));
    eq(tabs.join(','), 'edit,visual,text,audio,export', '剪辑器标签页不正确');
    YK.$('#edPanel [data-speed="2"]').click();
    assert(await waitFor(() => YK.$('#edPanel [data-speed="2"].active'), 500), '变速档位切换未生效');
    YK.$('#edPanel [data-etab="text"]').click();
    assert(await waitFor(() => YK.$('#edAddText'), 500), '文本标签页未渲染');
    YK.$('#edAddText').click();
    assert(await waitFor(() => YK.$('#edOverlay .overlay-text') && YK.$('#edTextVal'), 500), '添加文字后预览叠层或文本面板未更新');
    assert(YK.$('#edOverlay .overlay-text').textContent.includes('默认文字'), '预览叠层未显示新增文字');
    YK.$('#edPanel [data-etab="export"]').click();
    assert(await waitFor(() => YK.$('#edExport'), 500), '导出标签页未渲染');
    YK.disposeTool();
    YK.toolEditor.reset();
    await reset();
  });

  return results;
};
