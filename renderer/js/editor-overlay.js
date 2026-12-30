/* 编辑器预览叠加层：文本 / 画中画定位、缩放、时间段可见性与同步播放 */
(function () {
  const YK = window.YK;

  function create(ctx) {
    const E = ctx.E;
    const K = ctx.K;

      function overlaySize() {
        const stage = YK.$('#edStage');
        if (!stage) return { w: 0, h: 0 };
        const r = stage.getBoundingClientRect();
        return { w: r.width, h: r.height };
      }
      function pipHFrac(pp, sc) { return K.pipHFrac(E.info, pp, sc); }

      function renderOverlay() {
        const layer = YK.$('#edOverlay');
        if (!layer) return;
        const { w, h } = overlaySize();
        let html = '';
        E.pips.forEach((pp, pi) => {
          const scale = pp.scale;
          const hFrac = pipHFrac(pp, scale);
          const left = pp.x * (1 - scale) * 100;
          const top = pp.y * Math.max(0, 1 - hFrac) * 100;
          html += '<div class="overlay-pip' + (E.tab === 'audio' && E.selPip === pi ? ' active' : '') + '" data-pip="' + pi + '" style="left:' + left + '%;top:' + top + '%;width:' + (scale * 100) + '%">' +
            '<video src="' + YK.esc(YK.fileUrl(pp.path)) + '" muted loop playsinline preload="auto"></video>' +
            '<span class="ov-resize pip" data-pip-resize="' + pi + '">⤡</span></div>';
        });
        E.texts.forEach((t, i) => {
          const px = Math.max(9, Math.round(t.size * (w || 600)));
          const cls = 'overlay-text' + (i === E.selText ? ' active' : '') + (t.outline === false ? ' no-outline' : '') + (t.bgOn ? ' bg-on' : '');
          html += '<div class="' + cls + '" data-text="' + i + '" style="left:' +
            (t.x * 100) + '%;top:' + (t.y * 100) + '%;font-size:' + px + 'px;color:' + t.color + ';transform:translate(-50%,-50%)' + (t.rot ? ' rotate(' + t.rot + 'deg)' : '') +
            ';font-weight:' + (t.kind === 'sticker' ? '400' : '700') + '">' + YK.esc(t.text) +
            (i === E.selText ? '<span class="ov-resize" data-text-resize="' + i + '">⤡</span>' : '') + '</div>';
        });
        layer.innerHTML = html;
        YK.$$('.overlay-text', layer).forEach((el) => {
          el.onmousedown = (ev) => {
            if (E.busy) return;
            ev.preventDefault();
            ev.stopPropagation();
            const i = Number(el.getAttribute('data-text'));
            const t = E.texts[i];
            if (!t) return;
            const handleEl = ev.target.closest ? ev.target.closest('[data-text-resize]') : null;
            const stage = YK.$('#edStage').getBoundingClientRect();
            if (handleEl) {
              // 选中框右下角拖拽缩放：改字号
              const startX = ev.clientX, startY = ev.clientY;
              const orig = t.size;
              let pushed = false;
              const move = (me) => {
                if (E.busy) return;
                if (!pushed) { pushed = true; ctx.pushUndo(); }
                const delta = ((me.clientX - startX) + (me.clientY - startY)) / Math.max(120, stage.width) * 1.6;
                t.size = Math.max(0.02, Math.min(0.24, orig + delta));
                el.style.fontSize = Math.round(t.size * (stage.width || 600)) + 'px';
                const lbl = YK.$('#edSizeVal'); if (lbl) lbl.textContent = Math.round(t.size * 100) + '%';
                const sl = YK.$('#edTextSize'); if (sl && document.activeElement !== sl) sl.value = Math.round(t.size * 100);
              };
              const up = () => {
                window.removeEventListener('mousemove', move);
                window.removeEventListener('mouseup', up);
                if (E.tab === 'text') ctx.renderPanel();
              };
              window.addEventListener('mousemove', move);
              window.addEventListener('mouseup', up);
              return;
            }
            E.selText = i;
            YK.$$('.overlay-text', layer).forEach((o) => o.classList.toggle('active', Number(o.getAttribute('data-text')) === i));
            ctx.updateTimeline();
            let movedUndo = false;
            const move = (me) => {
              if (E.busy) return;
              if (!movedUndo) { movedUndo = true; ctx.pushUndo(); }
              t.x = Math.max(0, Math.min(1, (me.clientX - stage.left) / stage.width));
              t.y = Math.max(0, Math.min(1, (me.clientY - stage.top) / stage.height));
              el.style.left = (t.x * 100) + '%';
              el.style.top = (t.y * 100) + '%';
            };
            const up = () => {
              window.removeEventListener('mousemove', move);
              window.removeEventListener('mouseup', up);
              if (E.tab === 'text') ctx.renderPanel();
            };
            window.addEventListener('mousemove', move);
            window.addEventListener('mouseup', up);
            if (E.tab === 'text') ctx.renderPanel();
          };
        });
        YK.$$('.overlay-pip', layer).forEach((pipEl) => {
          const pi = Number(pipEl.getAttribute('data-pip'));
          pipEl.onmousedown = (ev) => {
            if (E.busy) return;
            ev.preventDefault();
            ev.stopPropagation();
            const pp = E.pips[pi]; if (!pp) return;
            E.selPip = pi;
            const handleEl = ev.target.closest ? ev.target.closest('[data-pip-resize]') : null;
            const stage = YK.$('#edStage').getBoundingClientRect();
            if (handleEl) {
              const startX = ev.clientX, startY = ev.clientY;
              const orig = pp.scale;
              let pushed = false;
              const move = (me) => {
                if (E.busy) return;
                if (!pushed) { pushed = true; ctx.pushUndo(); }
                const delta = ((me.clientX - startX) + (me.clientY - startY)) / Math.max(160, stage.width) * 1.3;
                pp.scale = Math.max(0.1, Math.min(0.9, orig + delta));
                const sc = pp.scale, hf = pipHFrac(pp, sc);
                pipEl.style.width = (sc * 100) + '%';
                pipEl.style.left = (pp.x * (1 - sc) * 100) + '%';
                pipEl.style.top = (pp.y * Math.max(0, 1 - hf) * 100) + '%';
                const lbl = YK.$('#edPipScaleVal'); if (lbl) lbl.textContent = Math.round(sc * 100) + '%';
                const sl = YK.$('#edPipScale'); if (sl) sl.value = Math.round(sc * 100);
              };
              const up = () => {
                window.removeEventListener('mousemove', move);
                window.removeEventListener('mouseup', up);
                if (E.tab === 'audio') ctx.renderPanel();
              };
              window.addEventListener('mousemove', move);
              window.addEventListener('mouseup', up);
              return;
            }
            const scale = pp.scale;
            const hFrac = pipHFrac(pp, scale);
            let movedUndo = false;
            const move = (me) => {
              if (E.busy) return;
              if (!movedUndo) { movedUndo = true; ctx.pushUndo(); }
              const rx = (me.clientX - stage.left) / stage.width - scale / 2;
              const ry = (me.clientY - stage.top) / stage.height - hFrac / 2;
              pp.x = Math.max(0, Math.min(1, rx / Math.max(0.01, 1 - scale)));
              pp.y = Math.max(0, Math.min(1, ry / Math.max(0.01, 1 - hFrac)));
              pipEl.style.left = (pp.x * (1 - scale) * 100) + '%';
              pipEl.style.top = (pp.y * Math.max(0, 1 - hFrac) * 100) + '%';
            };
            const up = () => {
              window.removeEventListener('mousemove', move);
              window.removeEventListener('mouseup', up);
              if (E.tab === 'audio') ctx.renderPanel();
            };
            window.addEventListener('mousemove', move);
            window.addEventListener('mouseup', up);
            if (E.tab === 'audio') ctx.renderPanel();
          };
        });
        updateOverlayVisibility();
      }
      function updateOverlay() { renderOverlay(); }
      function updateOverlayVisibility() {
        // 文本 / 画中画按时间段（输出时间）隐藏
        const layer = YK.$('#edOverlay');
        if (!layer) return;
        const outSec = ctx.outputTimeOf(E.curTime);
        YK.$$('.overlay-text', layer).forEach((el) => {
          const i = Number(el.getAttribute('data-text'));
          const t = E.texts[i];
          if (!t) return;
          const t0 = (t.startMs || 0) / 1000, t1 = (t.endMs || 0) / 1000;
          const visible = (t0 <= 0.001 || outSec >= t0 - 0.02) && (t1 <= 0 || outSec <= t1 + 0.02);
          el.classList.toggle('out-time', !visible);
        });
        YK.$$('.overlay-pip', layer).forEach((pipEl) => {
          const pp = E.pips[Number(pipEl.getAttribute('data-pip'))];
          if (!pp) return;
          const p0 = (pp.startMs || 0) / 1000, p1 = (pp.endMs || 0) / 1000;
          const visible = (p0 <= 0.001 || outSec >= p0 - 0.02) && (p1 <= 0 || outSec <= p1 + 0.02);
          pipEl.style.visibility = visible ? 'visible' : 'hidden';
        });
        syncPipPlayback();
      }
      /** 画中画预览：跟随主播放器播放/暂停、倍速与时间位置，不再各自循环 */
      function syncPipPlayback() {
        const layer = YK.$('#edOverlay');
        if (!layer) return;
        const outSec = ctx.outputTimeOf(E.curTime);
        YK.$$('.overlay-pip', layer).forEach((pipEl) => {
          const pp = E.pips[Number(pipEl.getAttribute('data-pip'))];
          const v = pipEl.querySelector('video');
          if (!pp || !v) return;
          const p0 = (pp.startMs || 0) / 1000, p1 = (pp.endMs || 0) / 1000;
          const visible = (p0 <= 0.001 || outSec >= p0 - 0.02) && (p1 <= 0 || outSec <= p1 + 0.02);
          if (!visible) {
            if (!v.paused) { try { v.pause(); } catch (e) { /* ignore */ } }
            return;
          }
          const elapsed = Math.max(0, outSec - (p0 > 0.001 ? p0 : 0));
          const dur = (Number.isFinite(v.duration) && v.duration > 0.05) ? v.duration : 0;
          const want = dur > 0 ? (elapsed % dur) : elapsed;
          try { v.playbackRate = K.clampRate(E.speed); v.volume = 0; } catch (e) { /* ignore */ }
          if (E.playing) {
            if (v.paused) {
              try { v.currentTime = want; } catch (e) { /* ignore */ }
              v.play().catch(() => {});
            } else if (Math.abs(v.currentTime - want) > 0.35) {
              try { v.currentTime = want; } catch (e) { /* ignore */ }
            }
          } else {
            if (!v.paused) { try { v.pause(); } catch (e) { /* ignore */ } }
            if (Math.abs(v.currentTime - want) > 0.05) { try { v.currentTime = want; } catch (e) { /* ignore */ } }
          }
        });
      }

    return { renderOverlay, updateOverlay, updateOverlayVisibility, syncPipPlayback };
  }

  window.YK.editorOverlay = { create };
})();
