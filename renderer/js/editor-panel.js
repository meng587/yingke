/* 编辑器右侧面板：结果展示、五个标签页渲染与事件绑定 */
(function () {
  const YK = window.YK;

  function create(ctx) {
    const E = ctx.E;
    const K = ctx.K;
    const { FILTERS, EMOJIS, COLORS } = K;
    const lastTxtStyle = ctx.lastTxtStyle;
    const fmt = ctx.fmt;
    const snapState = ctx.snapState;
    const invalidateResult = ctx.invalidateResult;
    const applyPreviewVisual = ctx.applyPreviewVisual;
    const canOrigDirect = ctx.canOrigDirect;
    const totalGapSec = ctx.totalGapSec;
    const outDurSec = ctx.outDurSec;
    const estSizeMB = ctx.estSizeMB;
    const totalSegDur = ctx.totalSegDur;
    const pushUndo = ctx.pushUndo;
    const undoableInput = ctx.undoableInput;
    const video = ctx.video;
    const updateTimeLabel = ctx.updateTimeLabel;
    const updateTimeline = ctx.updateTimeline;
    const renderOverlay = ctx.renderOverlay;
    const updateOverlayVisibility = ctx.updateOverlayVisibility;
    const syncPipPlayback = ctx.syncPipPlayback;
    const syncBusyUi = ctx.syncBusyUi;
    const clampRate = ctx.clampRate;
    const syncBgmSource = ctx.syncBgmSource;
    const tickBgmPreview = ctx.tickBgmPreview;
    const addTextOverlay = ctx.addTextOverlay;
    const duplicateTextOverlay = ctx.duplicateTextOverlay;
    const splitTextOverlay = ctx.splitTextOverlay;
    const deleteTextOverlay = ctx.deleteTextOverlay;
    const pickSubtitleIntoEditor = ctx.pickSubtitleIntoEditor;
    const removeSelectedPip = ctx.removeSelectedPip;
    const extractAudio = ctx.extractAudio;
    const runExport = ctx.runExport;
    const saveCurrentFrame = ctx.saveCurrentFrame;
    const outputTimeOf = ctx.outputTimeOf;

      function renderEdResult() {
        const slot = YK.$('#edResSlot');
        if (!slot) return;
        if (E.busy || !E.result) { slot.innerHTML = ''; return; }
        slot.innerHTML = YK.toolResult({
          path: E.result, kind: 'video', title: '剪辑成片',
          actions: ['save', 'reveal', 'play']
        });
        YK.bindToolResult(slot, { path: E.result, title: E.name || '剪辑成片', kind: 'video' });
      }

      function renderPanel() {
        const panel = YK.$('#edPanel');
        if (!panel) return;
        if (E.result && E.resultState && snapState() !== E.resultState) invalidateResult();
        renderEdResult();
        const tabs = [['edit', '剪辑'], ['visual', '画面'], ['text', '文本'], ['audio', '配乐与画中画'], ['export', '导出']];
        let html = '<div class="option-tabs">' + tabs.map(([k, n]) =>
          '<button class="option-tab' + (E.tab === k ? ' active' : '') + '" data-etab="' + k + '">' + n + '</button>').join('') + '</div>';
        if (E.busy || (E.msg && !E.result)) {
          html += '<div class="progress-panel"><div class="row between"><span class="small sub">' + (E.busy ? '正在导出…' : '导出结果') + '</span>' +
            '<div class="row"><b class="mono ed-pct" id="edPct">' + Math.round(E.pct || 0) + '%</b>' +
            (E.busy ? '<button class="btn tiny danger" id="edCancel">取消</button>' : '') + '</div></div>' +
            '<div class="progress-bar"><i id="edBar" style="width:' + (E.pct || 0) + '%"></i></div>' +
            '<div class="result-msg ' + (E.msgType || '') + '">' + YK.esc(E.msg || '') + '</div>' +
            '</div>';
        }
        html += '<div class="option-pane active"' + (E.busy ? ' style="pointer-events:none;opacity:.55"' : '') + '>';
        if (E.tab === 'edit') {
          html += '<div class="col">';
          html += '<div class="field"><label>播放速度</label><div class="chips">' +
            [0.25, 0.5, 0.75, 1, 1.25, 1.5, 2, 3, 4].map((r) =>
              '<button class="chip click' + (E.speed === r ? ' active' : '') + '" data-speed="' + r + '">' + r + 'x</button>').join('') + '</div></div>';
          html += '<div class="field"><label>成片时长</label><div class="row"><span class="badge neutral">' + fmt(totalSegDur()) + ' → ' + fmt(outDurSec()) + '</span>' +
            '<span class="muted small">共 ' + E.segs.length + ' 段</span></div></div>';
          {
            const sg = E.segs[E.sel] ? Math.max(0, E.segs[E.sel].gapBeforeMs || 0) : 0;
            html += '<div class="field"><label>段前留缝（黑场）</label><div class="row wrap">' +
              '<span class="small ' + (sg > 0 ? 'sub' : 'muted') + '">' + (E.sel === 0 ? '首段不可留缝' : (sg > 0 ? sg / 1000 + ' 秒（导出为黑场，去原音）' : '未留缝')) + '</span>' +
              '<button class="btn tiny" data-gap="-">−0.5s</button><button class="btn tiny" data-gap="+">+0.5s</button><button class="btn tiny" data-gap="clear">清除</button></div></div>';
          }
          html += '<div class="inline-note">• 点击时间轴定位播放位置，点「分割」切成多段<br>• 选中片段后可删除 / 复制 / 仅保留 / 前后移动<br>• 拖动选中片段两端的手柄裁剪起止点<br>• 撤销 / 重做可回退片段、文字、配乐与画面调整</div>';
          html += '<div class="field"><label>输出文件名</label><input class="input" id="edName" value="' + YK.esc(E.name) + '"></div>';
          html += '<button class="btn primary" id="edGoExport">下一步：导出设置 →</button>';
          html += '</div>';
        } else if (E.tab === 'visual') {
          html += '<div class="col">';
          html += '<div class="field"><label>画幅比例（居中裁剪）</label><div class="chips">' +
            [['', '原画幅'], ['1:1', '1:1'], ['4:3', '4:3'], ['16:9', '16:9'], ['9:16', '9:16'], ['3:4', '3:4'], ['21:9', '21:9']].map(([k, n]) =>
              '<button class="chip click' + (E.cropRatio === k ? ' active' : '') + '" data-ratio="' + k + '">' + n + '</button>').join('') + '</div></div>';
          html += '<div class="field"><label>旋转 / 镜像</label><div class="row wrap">' +
            '<button class="btn small" id="edRotL">↺ 左转 90°</button><button class="btn small" id="edRotR">↻ 右转 90°</button>' +
            '<button class="btn small" id="edRot180">旋转 180°</button>' +
            '<button class="btn small' + (E.mirror ? ' active' : '') + '" id="edMirror">水平镜像</button>' +
            '<span class="badge neutral">当前 ' + E.rotate + '°</span></div></div>';
          html += '<div class="field"><label>滤镜</label><div class="chips">' +
            FILTERS.map(([k, n]) => '<button class="chip click' + (E.filterKey === k ? ' active' : '') + '" data-filter="' + k + '">' + n + '</button>').join('') + '</div></div>';
          if (E.filterKey !== 'original') {
            html += '<div class="field"><label>滤镜强度 <b id="edFSVal">' + E.filterStrength + '%</b></label>' +
              '<input type="range" id="edFS" min="0" max="100" value="' + E.filterStrength + '" style="accent-color:var(--accent)"></div>';
          }
          html += '<div class="field"><div class="row between"><label style="margin:0">画面调色</label><button class="btn tiny ghost" id="edAdjReset">恢复默认</button></div>' +
            '<div class="adj-row"><span>亮度</span><input type="range" id="edBright" min="-50" max="50" step="1" value="' + (E.brightness || 0) + '"><b id="edBrightVal">' + (E.brightness > 0 ? '+' : '') + (E.brightness || 0) + '</b></div>' +
            '<div class="adj-row"><span>对比度</span><input type="range" id="edContrast" min="-50" max="50" step="1" value="' + (E.contrast || 0) + '"><b id="edContrastVal">' + (E.contrast > 0 ? '+' : '') + (E.contrast || 0) + '</b></div>' +
            '<div class="adj-row"><span>饱和度</span><input type="range" id="edSat" min="-50" max="50" step="1" value="' + (E.saturation || 0) + '"><b id="edSatVal">' + (E.saturation > 0 ? '+' : '') + (E.saturation || 0) + '</b></div>' +
            '<div class="inline-note">预览实时生效；导出时由 FFmpeg 按相同数值精确处理。</div></div>';
          html += '<div class="field"><label>成片分辨率</label><div class="size-options">' +
            [['source', '跟随源片 ' + E.info.displayWidth + '×' + E.info.displayHeight], ['2160', '4K · 2160P'], ['1440', '2K · 1440P'], ['1080', '1080P'], ['720', '720P'], ['480', '480P']].map(([k, n]) =>
              '<div class="size-option' + (E.resolution === k ? ' active' : '') + '" data-res="' + k + '">' + n + '</div>').join('') + '</div>' +
            '<label class="row small sub" style="gap:8px;margin-top:2px"><input type="checkbox" id="edAllowUp"' + (E.allowUpscale ? ' checked' : '') + '> 源片小于目标分辨率时放大到目标（较慢）</label></div>';
          html += '</div>';
        } else if (E.tab === 'text') {
          html += '<div class="col">';
          html += '<div class="row wrap"><button class="btn small primary" id="edAddText">' + YK.icons.plus + ' 添加文字</button>' +
            '<button class="btn small" id="edImportSub" title="导入 SRT / ASS / VTT 为文字图层，导出即烧录">导入字幕</button>' +
            '<span class="muted small">贴纸：</span>' + EMOJIS.map((e) => '<button class="btn tiny ghost" data-emoji="' + e + '">' + e + '</button>').join('') + '</div>';
          if (E.texts.length === 0) {
            html += '<div class="inline-note">还没有文字或贴纸。添加后可直接在预览画面上拖动到任意位置。</div>';
          } else {
            html += '<div class="list-scroll">' + E.texts.map((t, i) =>
              '<div class="list-item' + (i === E.selText ? ' active' : '') + '" data-seltext="' + i + '">' +
              '<span class="li-title">' + (t.kind === 'sticker' ? '贴纸 ' : '文字 ') + YK.esc(t.text) + '</span>' +
              '<button class="btn tiny danger" data-deltext="' + i + '">删</button></div>').join('') + '</div>';
          }
          if (E.selText >= 0 && E.texts[E.selText]) {
            const t = E.texts[E.selText];
            html += '<div class="card soft" style="padding:12px"><div class="col">';
            html += '<div class="row wrap"><button class="btn tiny" id="edDupText">复制图层</button>' +
              '<button class="btn tiny" id="edSplitText">播放头处分割</button>' +
              '<button class="btn tiny danger" id="edDelText">删除图层</button></div>';
            if (t.kind !== 'sticker') {
              html += '<div class="field"><label>文字内容</label><textarea class="input" id="edTextVal" style="min-height:52px">' + YK.esc(t.text) + '</textarea></div>';
            }
            html += '<div class="field"><label>字号（占画面宽度 <b id="edSizeVal">' + Math.round(t.size * 100) + '%</b>）</label>' +
              '<input type="range" id="edTextSize" min="2" max="20" value="' + Math.round(t.size * 100) + '" style="accent-color:var(--accent)"></div>';
            if (t.kind !== 'sticker') {
              html += '<div class="field"><label>旋转 <b id="edRotVal">' + (t.rot || 0) + '°</b></label>' +
                '<input type="range" id="edTextRot" min="-180" max="180" step="1" value="' + (t.rot || 0) + '" style="accent-color:var(--accent)">' +
                '<div class="row"><button class="btn tiny" data-trot="0">0°</button><button class="btn tiny" data-trot="-15">-15°</button><button class="btn tiny" data-trot="15">+15°</button><button class="btn tiny" data-trot="-90">-90°</button><button class="btn tiny" data-trot="90">+90°</button></div></div>';
              html += '<div class="field"><label>颜色</label><div class="swatch-row">' +
                COLORS.map((c) => '<div class="swatch' + (t.color.toUpperCase() === c.toUpperCase() ? ' active' : '') + '" data-tcolor="' + c + '" style="background:' + c + '"></div>').join('') + '</div></div>';
              html += '<div class="field"><label>文字样式</label><div class="chips">' +
                '<button class="chip click' + (t.outline !== false ? ' active' : '') + '" id="edTxtOutline">黑边描边</button>' +
                '<button class="chip click' + (t.bgOn ? ' active' : '') + '" id="edTxtBg">半透明底衬</button>' +
                '</div></div>';
            }
            html += '<div class="field"><label>出现时间段（输出时间，秒；结束留空或 0 表示到片尾）</label><div class="row">' +
              '<input class="input" id="edTStart" type="number" min="0" step="0.1" placeholder="开始秒" value="' + (t.startMs > 0 ? (t.startMs / 1000).toFixed(1) : '') + '">' +
              '<input class="input" id="edTEnd" type="number" min="0" step="0.1" placeholder="结束秒" value="' + (t.endMs > 0 ? (t.endMs / 1000).toFixed(1) : '') + '">' +
              '<button class="btn tiny" id="edTSetStart">起点</button><button class="btn tiny" id="edTSetEnd">终点</button></div></div>';
            html += '<div class="inline-note">在预览画面里直接拖动文字调整位置，拖右下角 ⤡ 缩放；也可拖时间轴对应图层块两端裁剪时间段。</div>';
            html += '</div></div>';
          }
          html += '</div>';
        } else if (E.tab === 'audio') {
          html += '<div class="col">';
          html += '<div class="field"><label>原声</label><div class="row wrap">' +
            '<label class="row small sub" style="gap:8px"><input type="checkbox" id="edMuted"' + (E.muted ? ' checked' : '') + '> 静音</label>' +
            '<span class="small sub">音量 <b id="edVolVal">' + Math.round(E.volume * 100) + '%</b></span></div>' +
            '<input type="range" id="edVol" min="0" max="200" value="' + Math.round(E.volume * 100) + '" style="accent-color:var(--accent)"' + (E.muted ? ' disabled' : '') + '>' +
            (E.muted ? '<div class="inline-note" style="margin-top:6px">' + (E.bgmPath ? '原声已静音，导出时仅保留背景音乐。' : '原声已静音，成片将不包含音频。') + '</div>' : '') +
            '</div>';
          html += '<div class="field"><label>背景音乐（BGM）</label><div class="row wrap">' +
            '<button class="btn small" id="edPickBgm">' + (E.bgmPath ? '更换配乐' : '选择配乐') + '</button>' +
            (E.bgmPath ? '<span class="badge neutral" style="max-width:150px;overflow:hidden;text-overflow:ellipsis">' + YK.esc(E.bgmName) + '</span><button class="btn small danger" id="edClearBgm">移除</button>' : '') +
            '</div>' +
            (E.bgmPath ? '<div class="row"><span class="small sub">配乐音量 <b id="edBgmVolVal">' + Math.round(E.bgmVol * 100) + '%</b></span></div>' +
              '<input type="range" id="edBgmVol" min="0" max="200" value="' + Math.round(E.bgmVol * 100) + '" style="accent-color:var(--accent)">' +
              '<div class="field" style="margin-top:4px"><label>配乐淡入 / 淡出（点按循环 关 / 1 / 2 / 3 秒）</label><div class="row wrap">' +
              '<button class="btn small' + (E.bgmFadeIn > 0 ? ' active' : '') + '" data-fade="in">淡入 ' + (E.bgmFadeIn > 0 ? E.bgmFadeIn + ' 秒' : '关') + '</button>' +
              '<button class="btn small' + (E.bgmFadeOut > 0 ? ' active' : '') + '" data-fade="out">淡出 ' + (E.bgmFadeOut > 0 ? E.bgmFadeOut + ' 秒' : '关') + '</button>' +
              '</div>' +
              '<label class="row small sub" style="gap:8px;margin-top:10px"><input type="checkbox" id="edBgmDuck"' + (E.bgmDuck !== false ? ' checked' : '') + '> 自动闪避（原声出现时自动压低配乐）</label>' +
              '<div class="inline-note">配乐会循环铺满成片；淡入从开头生效，淡出在片尾结束前生效。</div></div>' : '') +
            '</div>';
          {
            html += '<div class="field"><label>画中画（最多 4 路）</label><div class="row wrap">' +
              '<button class="btn small" id="edPickPip">' + (E.pips.length ? '添加画中画' : '选择画中画视频') + '</button>' +
              '<span class="muted small">已添加 ' + E.pips.length + '/4</span></div>';
            if (E.pips.length) {
              html += '<div class="list-scroll" style="margin-top:6px">' + E.pips.map((pp, i) =>
                '<div class="list-item' + (i === E.selPip ? ' active' : '') + '" data-selpip="' + i + '">' +
                '<span class="li-title">画中画 ' + (i + 1) + ' · ' + YK.esc(pp.name || '') + '</span></div>').join('') + '</div>';
              const sp = E.pips[E.selPip];
              if (sp) {
                html += '<div class="row"><span class="small sub">画中画大小 <b id="edPipScaleVal">' + Math.round(sp.scale * 100) + '%</b></span></div>' +
                  '<input type="range" id="edPipScale" min="10" max="90" value="' + Math.round(sp.scale * 100) + '" style="accent-color:var(--accent)">' +
                  '<div class="field" style="margin-top:4px"><label>出现时间段（输出时间，秒；结束留空或 0 表示到片尾）</label><div class="row">' +
                  '<input class="input" id="edPStart" type="number" min="0" step="0.1" placeholder="开始秒" value="' + (sp.startMs > 0 ? (sp.startMs / 1000).toFixed(1) : '') + '">' +
                  '<input class="input" id="edPEnd" type="number" min="0" step="0.1" placeholder="结束秒" value="' + (sp.endMs > 0 ? (sp.endMs / 1000).toFixed(1) : '') + '">' +
                  '<button class="btn tiny" id="edPSetStart">起点</button><button class="btn tiny" id="edPSetEnd">终点</button>' +
                  '<button class="btn tiny danger" id="edClearPip">移除</button></div></div>';
              }
              html += '<div class="inline-note">在预览画面拖动小窗调整位置、拖右下角 ⤡ 缩放；可拖时间轴对应「画中画 N」图层块裁剪时间段（小窗音频不混入成片）。</div>';
            }
            html += '</div>';
          }
          html += '<div class="field"><label>提取音频</label><div class="row wrap">' +
            '<button class="btn small" id="edExtractAudio" ' + (E.audioBusy ? 'disabled' : '') + '>' + (E.audioBusy ? '提取中…' : '提取源视频音频为 M4A') + '</button>' +
            '</div></div>';
          html += '</div>';
        } else if (E.tab === 'export') {
          html += '<div class="col">';
          html += '<div class="field"><label>输出文件名</label><input class="input" id="edName" value="' + YK.esc(E.name) + '"></div>';
          html += '<div class="field"><label>分辨率</label><div class="size-options">' +
            [['source', '跟随源片'], ['2160', '4K · 2160P'], ['1440', '2K · 1440P'], ['1080', '1080P'], ['720', '720P'], ['480', '480P']].map(([k, n]) =>
              '<div class="size-option' + (E.resolution === k ? ' active' : '') + '" data-res="' + k + '">' + n + '</div>').join('') + '</div>' +
            '<label class="row small sub" style="gap:8px;margin-top:2px"><input type="checkbox" id="edAllowUp"' + (E.allowUpscale ? ' checked' : '') + '> 源片小于目标分辨率时放大到目标（较慢）</label>' +
            '<label class="row small sub" style="gap:8px;margin-top:4px"><input type="checkbox" id="edOrigDirect"' + (E.origDirect ? ' checked' : '') + '> 原画直出（不重编码，仅整段无编辑时生效，画质无损且最快）</label>' +
            (E.origDirect && !canOrigDirect() ? '<div class="inline-note">当前存在剪辑/滤镜/文本/配乐或参数变更，将自动改为常规重编码导出。</div>' : '') + '</div>';
          html += '<div class="field"><label>帧率</label><div class="chips">' +
            [[0, '跟随源片'], [24, '24 fps'], [25, '25 fps'], [30, '30 fps'], [50, '50 fps'], [60, '60 fps']].map(([k, n]) =>
              '<button class="chip click' + (E.fps === k ? ' active' : '') + '" data-fps="' + k + '">' + n + '</button>').join('') + '</div></div>';
          html += '<div class="field"><label>画质</label><div class="chips">' +
            [['low', '较低 · 文件小'], ['mid', '推荐 · 均衡'], ['high', '较高 · 更清晰']].map(([k, n]) =>
              '<button class="chip click' + (E.bitrate === k ? ' active' : '') + '" data-br="' + k + '">' + n + '</button>').join('') + '</div></div>';
          html += '<div class="field"><label>配置预览</label><div class="row wrap">' +
            '<span class="badge neutral">' + E.segs.length + ' 段</span>' +
            '<span class="badge neutral">时长 ' + fmt(outDurSec()) + '</span>' +
            '<span class="badge neutral">' + E.speed + 'x</span>' +
            (E.cropRatio ? '<span class="badge neutral">画幅 ' + E.cropRatio + '</span>' : '') +
            (E.rotate ? '<span class="badge neutral">旋转 ' + E.rotate + '°</span>' : '') +
            (E.mirror ? '<span class="badge neutral">镜像</span>' : '') +
            (E.filterKey !== 'original' ? '<span class="badge neutral">滤镜</span>' : '') +
            ((E.brightness || E.contrast || E.saturation) ? '<span class="badge neutral">调色</span>' : '') +
            (E.texts.length ? '<span class="badge neutral">' + E.texts.length + ' 文本</span>' : '') +
            (E.bgmPath ? '<span class="badge neutral">配乐' + ((E.bgmFadeIn > 0 || E.bgmFadeOut > 0) ? ' · 淡入' + E.bgmFadeIn + 's/淡出' + E.bgmFadeOut + 's' : '') + (E.bgmDuck === false ? ' · 不闪避' : '') + '</span>' : '') +
            (E.pips.length ? '<span class="badge neutral">画中画 ×' + E.pips.length + '</span>' : '') +
            (totalGapSec() > 0 ? '<span class="badge neutral">留缝 ' + totalGapSec().toFixed(1) + 's</span>' : '') +
            (E.allowUpscale && E.resolution !== 'source' ? '<span class="badge neutral">允许放大</span>' : '') +
            (E.origDirect ? '<span class="badge neutral">' + (canOrigDirect() ? '原画直出' : '原画直出(将回退重编码)') + '</span>' : '') +
            (E.muted ? '<span class="badge neutral">静音</span>' : '') +
            '<span class="badge neutral">预计体积 ' + (E.origDirect && canOrigDirect() ? '≈ 源文件大小' : '约 ' + estSizeMB().toFixed(1) + ' MB') + '</span>' +
            '</div></div>';
          html += '<div class="row wrap"><button class="btn primary" id="edExport" ' + (E.busy ? 'disabled' : '') + '>' + (E.busy ? '导出中…' : '导出成片') + '</button>' +
            '<button class="btn small" id="edSaveFrame" ' + (E.busy ? 'disabled' : '') + '>导出当前帧 PNG</button></div>';
          html += '<div class="inline-note">「导出当前帧」按播放头位置输出原始分辨率 PNG 截图，不受滤镜/文字/配乐影响。</div>';
          html += '</div>';
        }
        html += '</div>';

        panel.innerHTML = html;
        bindPanel();
        applyPreviewVisual();
        syncBusyUi();
      }

      function bindPanel() {
        const panel = YK.$('#edPanel');
        YK.$$('[data-etab]', panel).forEach((el) => el.onclick = () => { E.tab = el.getAttribute('data-etab'); renderPanel(); });
        const nameEl = YK.$('#edName', panel);
        if (nameEl) nameEl.oninput = () => { E.name = nameEl.value; invalidateResult(); };
        YK.$$('[data-speed]', panel).forEach((el) => el.onclick = () => {
          if (E.busy) return;
          const r = Number(el.getAttribute('data-speed'));
          if (E.speed === r) return;
          pushUndo();
          E.speed = r;
          const v = video(); if (v) v.playbackRate = clampRate(E.speed);
          renderPanel(); updateTimeLabel(); syncPipPlayback();
        });
        YK.$$('[data-gap]', panel).forEach((el) => el.onclick = () => {
          if (E.busy) return;
          const seg = E.segs[E.sel]; if (!seg) return;
          if (E.sel === 0) { YK.toast('首段前不能留缝', 'err'); return; }
          const a = el.getAttribute('data-gap');
          const cur = Math.max(0, seg.gapBeforeMs || 0);
          const next = a === 'clear' ? 0 : Math.max(0, Math.min(10000, cur + (a === '+' ? 500 : -500)));
          if (next === cur) return;
          pushUndo();
          seg.gapBeforeMs = next;
          renderPanel(); updateTimeline(); updateTimeLabel();
        });
        YK.$('#edGoExport', panel) && (YK.$('#edGoExport').onclick = () => { E.tab = 'export'; renderPanel(); });
        YK.$$('[data-ratio]', panel).forEach((el) => el.onclick = () => {
          if (E.busy) return;
          const k = el.getAttribute("data-ratio");
          if (E.cropRatio === k) return;
          pushUndo();
          E.cropRatio = k; renderPanel(); renderOverlay();
        });
        const rotateBy = (deg) => {
          if (E.busy) return;
          pushUndo();
          E.rotate = (E.rotate + deg) % 360; renderPanel(); renderOverlay();
        };
        YK.$('#edRotL', panel) && (YK.$('#edRotL').onclick = () => rotateBy(270));
        YK.$('#edRotR', panel) && (YK.$('#edRotR').onclick = () => rotateBy(90));
        YK.$('#edRot180', panel) && (YK.$('#edRot180').onclick = () => rotateBy(180));
        YK.$('#edMirror', panel) && (YK.$('#edMirror').onclick = () => { if (E.busy) return; pushUndo(); E.mirror = !E.mirror; renderPanel(); renderOverlay(); });
        YK.$$('[data-filter]', panel).forEach((el) => el.onclick = () => {
          if (E.busy) return;
          const k = el.getAttribute('data-filter');
          if (E.filterKey === k) return;
          pushUndo();
          E.filterKey = k; renderPanel(); renderOverlay();
        });
        const fs = YK.$('#edFS', panel);
        if (fs) {
          fs.oninput = () => { E.filterStrength = Number(fs.value); const v = YK.$('#edFSVal'); if (v) v.textContent = E.filterStrength + '%'; applyPreviewVisual(); };
          undoableInput(fs);
        }
        const bindAdj = (id, key, valId) => {
          const el = YK.$(id, panel); if (!el) return;
          el.oninput = () => {
            E[key] = Number(el.value);
            const lbl = YK.$(valId); if (lbl) lbl.textContent = (E[key] > 0 ? '+' : '') + E[key];
            applyPreviewVisual();
          };
          undoableInput(el);
        };
        bindAdj('#edBright', 'brightness', '#edBrightVal');
        bindAdj('#edContrast', 'contrast', '#edContrastVal');
        bindAdj('#edSat', 'saturation', '#edSatVal');
        YK.$('#edAdjReset', panel) && (YK.$('#edAdjReset').onclick = () => {
          if (E.busy) return;
          if (!E.brightness && !E.contrast && !E.saturation) return;
          pushUndo();
          E.brightness = 0; E.contrast = 0; E.saturation = 0; renderPanel(); renderOverlay();
        });
        YK.$$('[data-res]', panel).forEach((el) => el.onclick = () => {
          if (E.busy) return;
          const k = el.getAttribute('data-res');
          if (E.resolution === k) return;
          pushUndo(); E.resolution = k; renderPanel();
        });
        const allowUp = YK.$('#edAllowUp', panel);
        if (allowUp) allowUp.onchange = () => { if (allowUp.checked === E.allowUpscale) return; pushUndo(); E.allowUpscale = allowUp.checked; };
        const origDir = YK.$('#edOrigDirect', panel);
        if (origDir) origDir.onchange = () => { if (origDir.checked === E.origDirect) return; pushUndo(); E.origDirect = origDir.checked; renderPanel(); };
        YK.$$('[data-fps]', panel).forEach((el) => el.onclick = () => {
          if (E.busy) return;
          const k = Number(el.getAttribute('data-fps'));
          if (E.fps === k) return;
          pushUndo(); E.fps = k; renderPanel();
        });
        YK.$$('[data-br]', panel).forEach((el) => el.onclick = () => {
          if (E.busy) return;
          const k = el.getAttribute('data-br');
          if (E.bitrate === k) return;
          pushUndo(); E.bitrate = k; renderPanel();
        });

        // 文本
        YK.$('#edAddText', panel) && (YK.$('#edAddText').onclick = () => addTextOverlay('默认文字', 'text', 0.07));
        YK.$('#edImportSub', panel) && (YK.$('#edImportSub').onclick = pickSubtitleIntoEditor);
        YK.$$('[data-emoji]', panel).forEach((el) => el.onclick = () => addTextOverlay(el.getAttribute('data-emoji'), 'sticker', 0.14));
        YK.$('#edDupText', panel) && (YK.$('#edDupText').onclick = duplicateTextOverlay);
        YK.$('#edSplitText', panel) && (YK.$('#edSplitText').onclick = splitTextOverlay);
        YK.$('#edDelText', panel) && (YK.$('#edDelText').onclick = deleteTextOverlay);
        YK.$('#edTxtOutline', panel) && (YK.$('#edTxtOutline').onclick = () => {
          if (E.busy) return;
          const t = E.texts[E.selText]; if (!t) return;
          pushUndo();
          t.outline = t.outline === false;
          lastTxtStyle.outline = t.outline;
          renderPanel(); renderOverlay();
        });
        YK.$('#edTxtBg', panel) && (YK.$('#edTxtBg').onclick = () => {
          if (E.busy) return;
          const t = E.texts[E.selText]; if (!t) return;
          pushUndo();
          t.bgOn = !t.bgOn;
          lastTxtStyle.bgOn = t.bgOn;
          renderPanel(); renderOverlay();
        });
        YK.$$('[data-seltext]', panel).forEach((el) => el.onclick = (e) => {
          if (e.target.getAttribute('data-deltext') !== null) return;
          E.selText = Number(el.getAttribute('data-seltext')); renderPanel(); renderOverlay();
        });
        YK.$$('[data-deltext]', panel).forEach((el) => el.onclick = (e) => {
          e.stopPropagation();
          if (E.busy) return;
          const i = Number(el.getAttribute('data-deltext'));
          if (!E.texts[i]) return;
          pushUndo();
          E.texts.splice(i, 1);
          if (E.selText >= E.texts.length) E.selText = E.texts.length - 1;
          renderPanel(); renderOverlay(); updateTimeline();
        });
        const tv = YK.$('#edTextVal', panel);
        if (tv) {
          let textArmed = true;
          tv.oninput = () => {
            if (E.busy) return;
            const t = E.texts[E.selText]; if (!t) return;
            if (textArmed) { textArmed = false; pushUndo(); }
            t.text = tv.value;
            renderOverlay();
            const li = panel.querySelector('[data-seltext="' + E.selText + '"] .li-title');
            if (li) li.textContent = (t.kind === 'sticker' ? '贴纸 ' : '文字 ') + tv.value;
            const lab = YK.$('.ov-block[data-ov="text:' + E.selText + '"] .ov-label');
            if (lab) {
              const raw = String(tv.value || '').replace(/\s+/g, ' ');
              lab.textContent = '文字 ' + (raw.length > 8 ? raw.slice(0, 8) + '…' : raw);
            }
          };
          tv.addEventListener('change', () => { textArmed = true; });
        }
        const tr = YK.$('#edTextRot', panel);
        if (tr) {
          tr.oninput = () => {
            const t = E.texts[E.selText]; if (!t) return;
            t.rot = Number(tr.value);
            const lbl = YK.$('#edRotVal'); if (lbl) lbl.textContent = t.rot + '°';
            renderOverlay();
          };
          undoableInput(tr);
        }
        YK.$$('[data-trot]', panel).forEach((el) => el.onclick = () => {
          if (E.busy) return;
          const t = E.texts[E.selText]; if (!t) return;
          const r = Number(el.getAttribute('data-trot'));
          if (Number(t.rot) === r) return;
          pushUndo();
          t.rot = r;
          renderPanel(); renderOverlay();
        });
        const ts = YK.$('#edTextSize', panel);
        if (ts) {
          ts.oninput = () => {
            const t = E.texts[E.selText]; if (!t) return;
            t.size = Number(ts.value) / 100;
            const lbl = YK.$('#edSizeVal'); if (lbl) lbl.textContent = ts.value + '%';
            renderOverlay();
          };
          undoableInput(ts);
        }
        YK.$$('[data-tcolor]', panel).forEach((el) => el.onclick = () => {
          if (E.busy) return;
          const t = E.texts[E.selText]; if (!t) return;
          const c = el.getAttribute('data-tcolor');
          if (String(t.color).toUpperCase() === String(c).toUpperCase()) return;
          pushUndo();
          t.color = c; renderPanel(); renderOverlay();
        });
        const tS = YK.$('#edTStart', panel), tE = YK.$('#edTEnd', panel);
        const applyTimeRange = () => {
          if (E.busy) return;
          const t = E.texts[E.selText]; if (!t) return;
          const s0 = Math.max(0, Math.round((Number(tS && tS.value) || 0) * 1000));
          let e0 = Math.round((Number(tE && tE.value) || 0) * 1000);
          if (e0 > 0 && e0 <= s0 + 50) { e0 = s0 + 100; if (tE) tE.value = (e0 / 1000).toFixed(1); }
          if (t.startMs === s0 && t.endMs === e0) return;
          pushUndo();
          t.startMs = s0; t.endMs = e0;
          updateOverlayVisibility(); updateTimeline();
        };
        if (tS) tS.onchange = applyTimeRange;
        if (tE) tE.onchange = applyTimeRange;
        YK.$('#edTSetStart', panel) && (YK.$('#edTSetStart').onclick = () => {
          if (E.busy) return;
          const t = E.texts[E.selText]; if (!t) return;
          const ns = Math.round(outputTimeOf(E.curTime) * 1000);
          if (t.startMs === ns) return;
          pushUndo();
          t.startMs = ns;
          const v = YK.$('#edTStart'); if (v) v.value = (t.startMs / 1000).toFixed(1);
          updateOverlayVisibility(); updateTimeline();
        });
        YK.$('#edTSetEnd', panel) && (YK.$('#edTSetEnd').onclick = () => {
          if (E.busy) return;
          const t = E.texts[E.selText]; if (!t) return;
          const ne = Math.round(outputTimeOf(E.curTime) * 1000);
          if (t.endMs === ne) return;
          pushUndo();
          t.endMs = ne;
          const v = YK.$('#edTEnd'); if (v) v.value = (t.endMs / 1000).toFixed(1);
          updateOverlayVisibility(); updateTimeline();
        });

        // 音频
        const mu = YK.$('#edMuted', panel);
        if (mu) mu.onchange = () => {
          if (E.busy) return;
          if (E.muted === mu.checked) return;
          pushUndo();
          E.muted = mu.checked; const v = video(); if (v) v.volume = E.muted ? 0 : Math.min(1, E.volume); renderPanel();
        };
        const vol = YK.$('#edVol', panel);
        if (vol) {
          vol.oninput = () => { E.volume = Number(vol.value) / 100; const l = YK.$('#edVolVal'); if (l) l.textContent = vol.value + '%'; const v = video(); if (v) v.volume = E.muted ? 0 : Math.min(1, E.volume); };
          undoableInput(vol);
        }
        YK.$('#edPickBgm', panel) && (YK.$('#edPickBgm').onclick = async () => {
          if (E.busy) return;
          const files = await window.api.invoke('dialog:pick', { kind: 'audio', title: '选择背景音乐' });
          if (!files || !files.length) return;
          pushUndo();
          E.bgmPath = files[0]; E.bgmName = window.api.basename(files[0]);
          try { E.bgmInfo = await window.api.invoke('media:probe', E.bgmPath); } catch (e) { E.bgmInfo = null; }
          syncBgmSource();
          renderPanel();
        });
        YK.$('#edClearBgm', panel) && (YK.$('#edClearBgm').onclick = () => {
          if (E.busy || !E.bgmPath) return;
          pushUndo();
          E.bgmPath = ''; E.bgmName = ''; E.bgmInfo = null; syncBgmSource(); renderPanel();
        });
        const bv = YK.$('#edBgmVol', panel);
        if (bv) {
          bv.oninput = () => { E.bgmVol = Number(bv.value) / 100; const l = YK.$('#edBgmVolVal'); if (l) l.textContent = bv.value + '%'; tickBgmPreview(); };
          undoableInput(bv);
        }
        YK.$$('[data-fade]', panel).forEach((el) => el.onclick = () => {
          if (E.busy) return;
          pushUndo();
          if (el.getAttribute('data-fade') === 'in') E.bgmFadeIn = (E.bgmFadeIn + 1) % 4;
          else E.bgmFadeOut = (E.bgmFadeOut + 1) % 4;
          renderPanel(); tickBgmPreview();
        });
        const duckEl = YK.$('#edBgmDuck', panel);
        if (duckEl) duckEl.onchange = () => {
          if (E.busy) return;
          if ((E.bgmDuck !== false) === duckEl.checked) return;
          pushUndo();
          E.bgmDuck = duckEl.checked;
          renderPanel();
        };
        YK.$$('[data-selpip]', panel).forEach((el) => el.onclick = () => {
          E.selPip = Number(el.getAttribute('data-selpip'));
          renderPanel(); renderOverlay(); updateTimeline();
        });
        YK.$('#edPickPip', panel) && (YK.$('#edPickPip').onclick = async () => {
          if (E.busy) return;
          if (E.pips.length >= 4) { YK.toast('最多 4 路画中画', 'err'); return; }
          const files = await window.api.invoke('dialog:pick', { kind: 'video', title: '选择画中画视频' });
          if (!files || !files.length) return;
          let pi = null;
          try { pi = await window.api.invoke('media:probe', files[0]); } catch (e) { pi = null; }
          pushUndo();
          const k = E.pips.length;
          const asp = (pi && pi.displayWidth && pi.displayHeight) ? (pi.displayWidth / pi.displayHeight) : (16 / 9);
          E.pips.push({
            path: files[0], name: window.api.basename(files[0]),
            x: k % 2 === 0 ? 0.34 : 0.64, y: k < 2 ? 0.06 : 0.62,
            scale: Math.max(0.12, 0.32 - k * 0.04), startMs: 0, endMs: 0, aspect: asp
          });
          E.selPip = E.pips.length - 1;
          renderPanel(); renderOverlay(); updateTimeline();
        });
        YK.$('#edClearPip', panel) && (YK.$('#edClearPip').onclick = removeSelectedPip);
        const curPip = () => E.pips[E.selPip] || null;
        const ps = YK.$('#edPipScale', panel);
        if (ps) {
          ps.oninput = () => {
            const pp = curPip(); if (!pp) return;
            pp.scale = Number(ps.value) / 100;
            const l = YK.$('#edPipScaleVal'); if (l) l.textContent = ps.value + '%';
            renderOverlay();
          };
          undoableInput(ps);
        }
        const pS = YK.$('#edPStart', panel), pE = YK.$('#edPEnd', panel);
        const applyPipRange = () => {
          if (E.busy) return;
          const pp = curPip(); if (!pp) return;
          const s0 = Math.max(0, Math.round((Number(pS && pS.value) || 0) * 1000));
          let e0 = Math.round((Number(pE && pE.value) || 0) * 1000);
          if (e0 > 0 && e0 <= s0 + 50) { e0 = s0 + 100; if (pE) pE.value = (e0 / 1000).toFixed(1); }
          if (pp.startMs === s0 && pp.endMs === e0) return;
          pushUndo();
          pp.startMs = s0; pp.endMs = e0;
          updateOverlayVisibility(); updateTimeline();
        };
        if (pS) pS.onchange = applyPipRange;
        if (pE) pE.onchange = applyPipRange;
        YK.$('#edPSetStart', panel) && (YK.$('#edPSetStart').onclick = () => {
          if (E.busy) return;
          const pp = curPip(); if (!pp) return;
          const ns = Math.round(outputTimeOf(E.curTime) * 1000);
          if (pp.startMs === ns) return;
          pushUndo();
          pp.startMs = ns;
          const v = YK.$('#edPStart'); if (v) v.value = (pp.startMs / 1000).toFixed(1);
          updateOverlayVisibility(); updateTimeline();
        });
        YK.$('#edPSetEnd', panel) && (YK.$('#edPSetEnd').onclick = () => {
          if (E.busy) return;
          const pp = curPip(); if (!pp) return;
          const ne = Math.round(outputTimeOf(E.curTime) * 1000);
          if (pp.endMs === ne) return;
          pushUndo();
          pp.endMs = ne;
          const v = YK.$('#edPEnd'); if (v) v.value = (pp.endMs / 1000).toFixed(1);
          updateOverlayVisibility(); updateTimeline();
        });
        YK.$('#edExtractAudio', panel) && (YK.$('#edExtractAudio').onclick = extractAudio);

        // 导出
        YK.$('#edExport', panel) && (YK.$('#edExport').onclick = runExport);
        YK.$('#edSaveFrame', panel) && (YK.$('#edSaveFrame').onclick = saveCurrentFrame);
        YK.$('#edCancel', panel) && (YK.$('#edCancel').onclick = () => { if (E.jobId) YK.cancelJob(E.jobId); });
      }

    return { renderPanel };
  }

  window.YK.editorPanel = { create };
})();
