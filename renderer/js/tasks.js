/* 下载任务页 */
(function () {
  const YK = window.YK;
  YK.taskTab = 'active';

  function isActive(t) {
    return ['waiting', 'downloading', 'muxing', 'paused', 'failed'].includes(t.status);
  }

  function taskPercent(t) {
    if (t.status === 'done') return 100;
    if (t.totalBytes > 0) return Math.max(0, Math.min(100, Math.round((t.downloadedBytes || 0) / t.totalBytes * 100)));
    if (t.segTotal > 0) return Math.round((t.segDone || 0) / t.segTotal * 100);
    return 0;
  }

  function statusBadge(t) {
    if (t.status === 'done') return '<span class="badge green">已完成</span>';
    if (t.status === 'failed') return '<span class="badge red">失败</span>';
    if (t.status === 'paused') return '<span class="badge neutral">已暂停</span>';
    if (t.status === 'muxing') return '<span class="badge">合并中</span>';
    if (t.status === 'downloading') return '<span class="badge">下载中</span>';
    return '<span class="badge neutral">排队中</span>';
  }

  function renderCard(t) {
    const pct = taskPercent(t);
    const cover = t.cover || (t.kind === 'image' ? (t.status === 'done' ? YK.fileUrl(t.filePath) : t.url) : '');
    const pColor = YK.platformColor(t.platform);
    let thumb;
    if (cover) thumb = '<img src="' + YK.esc(cover) + '" referrerpolicy="no-referrer" onerror="this.style.opacity=0.12">';
    else if (t.kind === 'image') thumb = '🖼';
    else thumb = '🎬';
    const sizeTxt = t.totalBytes > 0 ? (YK.fmtBytes(t.downloadedBytes) + ' / ' + YK.fmtBytes(t.totalBytes)) : (t.downloadedBytes > 0 ? YK.fmtBytes(t.downloadedBytes) : '');
    let stage = '<span>' + YK.esc(t.stage || '') + '</span><span class="mono">' + YK.esc(sizeTxt) + '</span>';
    if (t.status === 'failed' && t.error) stage = '<span class="err">' + YK.esc(t.error) + '</span>';
    const actions = [];
    if (t.status === 'waiting' || t.status === 'downloading' || t.status === 'muxing') {
      actions.push('<button class="btn small" data-act="pause" data-id="' + t.id + '">' + YK.icons.pause + '暂停</button>');
    } else if (t.status === 'paused' || t.status === 'failed') {
      actions.push('<button class="btn small" data-act="resume" data-id="' + t.id + '">' + YK.icons.play + (t.status === 'failed' ? '重试' : '继续') + '</button>');
    } else if (t.status === 'done') {
      actions.push('<button class="btn small primary" data-act="play" data-id="' + t.id + '">' + YK.icons.play + '播放</button>');
      if (t.kind !== 'image') actions.push('<button class="btn small" data-act="edit" data-id="' + t.id + '">' + YK.icons.scissors + '剪辑</button>');
    }
    if (t.status === 'done') actions.push('<button class="btn small" data-act="saveAs" data-id="' + t.id + '">导出</button>');
    if (t.status === 'done' || t.status === 'paused' || t.status === 'failed') {
      actions.push('<button class="btn small ghost" data-act="folder" data-id="' + t.id + '">文件夹</button>');
    }
    actions.push('<button class="btn small danger" data-act="remove" data-id="' + t.id + '">删除</button>');
    return '<div class="task-card ' + t.status + '" tabindex="0" data-task-id="' + YK.esc(t.id) + '">' +
      '<div class="task-thumb">' + thumb + '</div>' +
      '<div class="task-body">' +
      '<div class="task-title" title="' + YK.esc(t.title) + '">' + YK.esc(t.title || '未命名') + '</div>' +
      '<div class="task-meta"><span class="badge" style="background:' + pColor + '22;border-color:' + pColor + '66;color:' + pColor + '">' +
      YK.esc(YK.platformLabel(t)) + '</span>' + statusBadge(t) +
      '<span>' + YK.fmtBytes(t.totalBytes || t.downloadedBytes || 0) + '</span>' +
      '<span>' + new Date(t.createdAt).toLocaleString('zh-CN', { hour12: false }) + '</span></div>' +
      (t.status === 'done' ? '' : '<div class="task-progress ' + t.status + '"><i style="width:' + pct + '%"></i></div>') +
      '<div class="task-stage">' + stage + '</div>' +
      '</div>' +
      '<div class="task-actions">' + actions.join('') + '</div></div>';
  }

  function render() {
    if (YK.hideContextMenu) YK.hideContextMenu();
    const tasks = YK.state.tasks || [];
    const root = YK.$('#pageRoot');
    const running = tasks.filter((t) => ['waiting', 'downloading', 'muxing'].includes(t.status)).length;
    const paused = tasks.filter((t) => t.status === 'paused').length;
    const failed = tasks.filter((t) => t.status === 'failed').length;
    const doneList = tasks.filter((t) => t.status === 'done');
    const done = doneList.length;
    const activeList = tasks.filter(isActive);
    let bytes = 0;
    for (const t of tasks) bytes += (t.totalBytes || t.downloadedBytes || 0);
    let doneBytes = 0;
    for (const t of doneList) doneBytes += (t.totalBytes || t.downloadedBytes || 0);
    const fmtSplit = (n) => {
      const txt = YK.fmtBytes(n);
      const m = /^([0-9.]+)\s*(.*)$/.exec(txt);
      return m ? (m[1] + '<span class="stat-unit"> ' + m[2] + '</span>') : txt;
    };

    const list = YK.taskTab === 'done' ? doneList : activeList;

    let html = '<div class="page-head"><div><h1 class="page-title">下载任务</h1>' +
      '<div class="page-desc">可随时暂停、继续或直接进入剪辑；下载完成后可播放或导出到任意目录</div></div>' +
      '<div class="page-actions">' +
      '<button class="btn small" id="localEditBtn">' + YK.icons.folder + ' 本地视频剪辑</button>' +
      '<button class="btn small" id="pauseAllBtn" ' + (running === 0 ? 'disabled' : '') + '>' + YK.icons.pause + '全部暂停</button>' +
      '<button class="btn small" id="resumeAllBtn" ' + (paused === 0 ? 'disabled' : '') + '>' + YK.icons.play + '全部继续</button>' +
      '<button class="btn small danger" id="clearFinishedBtn" ' + (done === 0 ? 'disabled' : '') + '>' + YK.icons.trash + '清空已完成</button>' +
      '</div></div>';

    html += '<div class="stat-row">' +
      '<div class="stat-card"><div class="stat-num" style="color:var(--accent2)">' + (running + paused + failed) + '</div><div class="stat-label">进行中' + (paused ? (' · ' + paused + ' 暂停') : '') + (failed ? (' · ' + failed + ' 失败') : '') + '</div></div>' +
      '<div class="stat-card"><div class="stat-num" style="color:var(--green)">' + done + '</div><div class="stat-label">已完成</div></div>' +
      '<div class="stat-card"><div class="stat-num">' + fmtSplit(bytes) + '</div><div class="stat-label">占用空间</div></div>' +
      '<div class="stat-card"><div class="stat-num" style="color:var(--sub)">' + fmtSplit(doneBytes) + '</div><div class="stat-label">已完成体积</div></div>' +
      '</div>';

    html += '<div class="tabs" style="margin-bottom:14px">' +
      '<button class="tab ' + (YK.taskTab === 'active' ? 'active' : '') + '" data-tab="active">进行中</button>' +
      '<button class="tab ' + (YK.taskTab === 'done' ? 'active' : '') + '" data-tab="done">已完成</button>' +
      '</div>';

    if (list.length === 0) {
      html += '<div class="card"><div class="empty"><div class="empty-icon">📥</div>' +
        (YK.taskTab === 'done' ? '还没有已完成的任务' : (tasks.length === 0 ? '还没有下载任务，去「解析下载」粘贴一个链接，或点「本地视频剪辑」处理已有视频' : '当前没有进行中的任务')) +
        '</div></div>';
    } else {
      html += '<div class="task-list">' + list.slice().sort((a, b) => (b.createdAt || 0) - (a.createdAt || 0)).map(renderCard).join('') + '</div>';
    }
    root.innerHTML = html;

    YK.$$('[data-tab]').forEach((el) => {
      el.onclick = () => { YK.taskTab = el.getAttribute('data-tab'); render(); };
    });
    YK.$('#localEditBtn') && (YK.$('#localEditBtn').onclick = async () => {
      try {
        const files = await window.api.invoke('dialog:pick', { kind: 'video', title: '选择要剪辑的视频' });
        if (files && files.length) YK.openTool('editor', { presetPath: files[0] });
      } catch (e) { YK.toast('打开文件选择失败', 'err'); }
    });
    YK.$('#pauseAllBtn') && (YK.$('#pauseAllBtn').onclick = async () => {
      await window.api.invoke('tasks:pauseAll');
      YK.state.tasks = await window.api.invoke('tasks:list');
      YK.toast('已暂停全部进行中的任务', 'ok');
      render();
    });
    YK.$('#resumeAllBtn') && (YK.$('#resumeAllBtn').onclick = async () => {
      await window.api.invoke('tasks:resumeAll');
      YK.state.tasks = await window.api.invoke('tasks:list');
      YK.toast('已恢复全部暂停的任务', 'ok');
      render();
    });
    YK.$('#clearFinishedBtn') && (YK.$('#clearFinishedBtn').onclick = async () => {
      const ok = await YK.confirm('清空已完成任务', '将删除 ' + done + ' 个已完成任务记录及对应本地文件（约 ' + YK.fmtBytes(doneBytes) + '），操作不可恢复。', '清空');
      if (!ok) return;
      const n = await window.api.invoke('tasks:clearFinished');
      YK.state.tasks = await window.api.invoke('tasks:list');
      YK.toast('已清理 ' + n + ' 个任务', 'ok');
      render();
    });

    YK.$$('[data-act]').forEach((el) => {
      el.onclick = async () => {
        const act = el.getAttribute('data-act');
        const id = el.getAttribute('data-id');
        const t = (YK.state.tasks || []).find((x) => x.id === id);
        if (!t) return;
        if (act === 'pause') {
          await window.api.invoke('tasks:pause', id);
          YK.state.tasks = await window.api.invoke('tasks:list');
          render();
        } else if (act === 'resume') {
          await window.api.invoke('tasks:resume', id);
          YK.state.tasks = await window.api.invoke('tasks:list');
          render();
        } else if (act === 'remove') {
          const ok = await YK.confirm('删除任务', '将从列表移除任务并删除已下载的文件：\n' + t.title, '删除');
          if (!ok) return;
          await window.api.invoke('tasks:remove', id);
          YK.state.tasks = await window.api.invoke('tasks:list');
          render();
        } else if (act === 'play') {
          if (t.kind === 'image') window.api.invoke('shell:openPath', t.filePath);
          else YK.playVideo(t.filePath, t.title);
        } else if (act === 'edit') {
          if (window.YK.openTool) YK.openTool('editor', { presetPath: t.filePath });
        } else if (act === 'saveAs') {
          const r = await window.api.invoke('tasks:saveAs', id);
          if (r.ok) YK.toast('已导出到 ' + r.path, 'ok');
          else if (!r.canceled) YK.toast(r.error || '导出失败', 'err');
        } else if (act === 'folder') {
          window.api.invoke('shell:showItem', t.filePath);
        }
      };
    });
  }

  window.api.on('tasks:update', (tasks) => {
    YK.state.tasks = tasks || [];
    const running = YK.state.tasks.filter((t) => ['waiting', 'downloading', 'muxing'].includes(t.status)).length;
    const badge = YK.$('#navBadge');
    if (badge) {
      if (running > 0) { badge.textContent = String(running); badge.classList.remove('hidden'); }
      else badge.classList.add('hidden');
    }
    if (YK.state.page === 'tasks') render();
  });

  YK.tasksPage = { render };
})();