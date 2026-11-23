// Copyright (c) 2026, the Dart project authors.  Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.

/// Multi-region selection, gallery selection mode, offscreen `<canvas>` PNG
/// cropping, and zero-machine-prose chat delivery for `viewer.html`.
const widgetPreviewViewerSelectionScript = r'''
  const DRAG_REGION_THRESHOLD_PX = 4, MAX_CROP_DIM_PX = 1024, MAX_SELECTIONS = 32;
  const SELECTION_RESOURCE_URI = 'widget-preview://selection/latest';
  const PNG_DATA_URL_PREFIX = 'data:image/png;base64,';

  let activeDrag = null, suppressNextStageClick = false, suppressNextGalleryCardClick = false;
  const clamp01 = (v) => Math.max(0, Math.min(1, v));

  function renumberSelections() {
    for (let i = 0; i < state.selections.length; i++) {
      state.selections[i].index = i + 1;
      state.selections[i].id = 'sel-' + (i + 1);
    }
  }

  function cropRegionToPngBase64(imgEl, x, y, width, height, previewWidth, previewHeight) {
    if (!imgEl || !(imgEl.naturalWidth > 0) || !(imgEl.naturalHeight > 0)) return null;
    if (!(previewWidth > 0) || !(previewHeight > 0) || !(width > 0) || !(height > 0)) return null;
    try {
      const nw = imgEl.naturalWidth, nh = imgEl.naturalHeight;
      const sx = Math.max(0, Math.min(nw - 1, Math.round((x / previewWidth) * nw)));
      const sy = Math.max(0, Math.min(nh - 1, Math.round((y / previewHeight) * nh)));
      const sw = Math.max(1, Math.min(nw - sx, Math.round((width / previewWidth) * nw)));
      const sh = Math.max(1, Math.min(nh - sy, Math.round((height / previewHeight) * nh)));
      const scale = Math.min(1, MAX_CROP_DIM_PX / Math.max(sw, sh));
      const outW = Math.max(1, Math.round(sw * scale)), outH = Math.max(1, Math.round(sh * scale));
      const canvas = document.createElement('canvas');
      canvas.width = outW;
      canvas.height = outH;
      const ctx = canvas.getContext('2d');
      if (!ctx) return null;
      ctx.drawImage(imgEl, sx, sy, sw, sh, 0, 0, outW, outH);
      const dataUrl = canvas.toDataURL('image/png');
      if (typeof dataUrl === 'string' && dataUrl.startsWith(PNG_DATA_URL_PREFIX)) {
        const b64 = dataUrl.substring(PNG_DATA_URL_PREFIX.length);
        return b64.length > 0 ? b64 : null;
      }
    } catch (_) {}
    return null;
  }

  function resolveLogicalPreviewSize(imgEl, rect, renderedW, renderedH, pixelRatio) {
    const dpr = pixelRatio > 0 ? pixelRatio : 1;
    const rawW = renderedW > 0 ? renderedW : (imgEl?.naturalWidth > 0 ? imgEl.naturalWidth / dpr : rect.width / (state.zoom || 1));
    const rawH = renderedH > 0 ? renderedH : (imgEl?.naturalHeight > 0 ? imgEl.naturalHeight / dpr : rect.height / (state.zoom || 1));
    return {previewWidth: Math.max(1, Math.round(rawW)), previewHeight: Math.max(1, Math.round(rawH))};
  }

  function appendSelectionFromGesture(spec, startClientX, startClientY, endClientX, endClientY, forcePoint) {
    if (state.selections.length >= MAX_SELECTIONS) {
      setStatus('Selection limit (' + MAX_SELECTIONS + ') reached. Remove or clear selections to add more.', true);
      return;
    }
    const rect = spec.imgEl.getBoundingClientRect();
    if (rect.width <= 0 || rect.height <= 0 || !spec.previewId) return;
    const {previewWidth, previewHeight} = resolveLogicalPreviewSize(
      spec.imgEl, rect, spec.renderedWidth, spec.renderedHeight, spec.pixelRatio,
    );
    const isRegion = !forcePoint &&
      Math.hypot(endClientX - startClientX, endClientY - startClientY) >= DRAG_REGION_THRESHOLD_PX;
    const index = state.selections.length + 1;
    const item = {
      id: 'sel-' + index, index, kind: isRegion ? 'region' : 'point',
      previewId: spec.previewId, ...(spec.previewName ? {previewName: spec.previewName} : {}),
      x: 0, y: 0, width: 0, height: 0, previewWidth, previewHeight,
      brightness: spec.brightness || state.brightness || 'default',
      textScale: spec.textScale ?? state.textScaleFactor ?? 1,
      zoom: state.zoom ?? 1,
    };

    if (isRegion) {
      const rx1 = clamp01((startClientX - rect.left) / rect.width), ry1 = clamp01((startClientY - rect.top) / rect.height);
      const rx2 = clamp01((endClientX - rect.left) / rect.width), ry2 = clamp01((endClientY - rect.top) / rect.height);
      const minX = Math.round(Math.min(rx1, rx2) * previewWidth), minY = Math.round(Math.min(ry1, ry2) * previewHeight);
      const maxX = Math.round(Math.max(rx1, rx2) * previewWidth), maxY = Math.round(Math.max(ry1, ry2) * previewHeight);
      item.x = Math.max(0, Math.min(previewWidth - 1, minX));
      item.y = Math.max(0, Math.min(previewHeight - 1, minY));
      item.width = Math.max(1, Math.min(previewWidth - item.x, maxX - item.x));
      item.height = Math.max(1, Math.min(previewHeight - item.y, maxY - item.y));
      const crop = cropRegionToPngBase64(spec.imgEl, item.x, item.y, item.width, item.height, previewWidth, previewHeight);
      if (crop) item.croppedImageBase64 = crop;
    } else {
      item.x = Math.max(0, Math.min(previewWidth, Math.round(clamp01((startClientX - rect.left) / rect.width) * previewWidth)));
      item.y = Math.max(0, Math.min(previewHeight, Math.round(clamp01((startClientY - rect.top) / rect.height) * previewHeight)));
    }

    state.selections.push(item);
    refreshSelectionUI();
    try { pinNoteInput.focus({preventScroll: true}); } catch (_) { pinNoteInput.focus(); }
  }

  function makeRemoveBtn(className, selIndex, parent) {
    const btn = mk('button', className, '\u00d7', parent);
    btn.type = 'button';
    btn.title = 'Remove #' + selIndex;
    btn.setAttribute('aria-label', 'Remove selection #' + selIndex);
    btn.addEventListener('pointerdown', (ev) => { ev.stopPropagation(); ev.preventDefault(); });
    btn.addEventListener('click', (ev) => {
      ev.stopPropagation();
      ev.preventDefault();
      removeSelectionAt(selIndex - 1);
    });
    return btn;
  }

  function renderSelectionOverlaysForTarget(layerEl, targetPreviewId) {
    if (!layerEl) return;
    layerEl.textContent = '';
    if (!targetPreviewId) return;
    for (const sel of state.selections) {
      if (!sel || sel.previewId !== targetPreviewId || !(sel.previewWidth > 0) || !(sel.previewHeight > 0)) continue;
      const overlay = mk('div', sel.kind === 'point' ? 'selection-point' : 'selection-box', null, layerEl);
      overlay.dataset.selectionId = sel.id;
      overlay.dataset.selectionIndex = String(sel.index);
      overlay.style.left = (sel.x / sel.previewWidth) * 100 + '%';
      overlay.style.top = (sel.y / sel.previewHeight) * 100 + '%';
      if (sel.kind === 'point') {
        mk('div', 'pin-dot', null, overlay);
      } else {
        overlay.style.width = (sel.width / sel.previewWidth) * 100 + '%';
        overlay.style.height = (sel.height / sel.previewHeight) * 100 + '%';
      }
      const badge = mk('span', 'selection-badge' + (sel.y / sel.previewHeight < 0.08 ? ' inside-top' : ''), null, overlay);
      mk('span', 'selection-badge-label', '#' + sel.index, badge);
      makeRemoveBtn('selection-remove-btn', sel.index, badge);
    }
  }

  function renderAllSelectionOverlays() {
    if (!isGalleryMode() && state.imageBase64 && state.previewId) {
      renderSelectionOverlaysForTarget(selectionLayer, state.previewId);
    } else {
      selectionLayer.textContent = '';
    }
    for (const cardCanvas of galleryRoot.querySelectorAll('.gallery-stage-canvas')) {
      renderSelectionOverlaysForTarget(cardCanvas.querySelector('.selection-layer'), cardCanvas.dataset.previewId || '');
    }
  }

  function syncSelectionActionButtons() {
    const hasSelections = state.selections.length > 0, busy = state.attaching || state.sending;
    attachBtn.disabled = pinClearBtn.disabled = busy || !hasSelections;
    askBtn.disabled = busy || !hasSelections || !pinNoteInput.value.trim();
  }

  function renderSelectionBar() {
    pinChips.textContent = '';
    pinBar.hidden = state.selections.length === 0;
    if (pinBar.hidden) {
      syncSelectionActionButtons();
      return;
    }
    const showPreviewTitle = new Set(state.selections.map((s) => s.previewId)).size > 1;
    for (const sel of state.selections) {
      const chip = mk('span', 'pin-chip', null, pinChips);
      chip.dataset.selectionId = sel.id;
      const shortTitle = sel.previewName || (sel.previewId?.includes('::') ? sel.previewId.split('::')[1] : (sel.previewId || 'Preview'));
      const coords = sel.kind === 'point' ? '(' + sel.x + ', ' + sel.y + ')' : sel.width + 'x' + sel.height;
      mk('span', '', (showPreviewTitle ? shortTitle + ' ' : '') + '#' + sel.index + ' ' + coords, chip);
      makeRemoveBtn('chip-remove-btn', sel.index, chip);
    }
    syncSelectionActionButtons();
  }

  function refreshSelectionUI() {
    renderAllSelectionOverlays();
    renderSelectionBar();
    reportSizeChanged();
  }

  function syncSelectModeUI() {
    selectModeBtn.classList.toggle('active', state.selectMode);
    selectModeBtn.setAttribute('aria-pressed', String(state.selectMode));
    galleryRoot.classList.toggle('select-mode', state.selectMode);
  }

  function setSelectMode(enabled) {
    const next = Boolean(enabled);
    if (state.selectMode === next) return;
    state.selectMode = next;
    syncSelectModeUI();
    if (state.webPreviewUri || state.livePreviewUrl) state.livePreviewUrl = computeLivePreviewUrl();
  }

  function cancelActiveDrag() {
    if (!activeDrag) return false;
    try { activeDrag.captureTarget?.releasePointerCapture(activeDrag.pointerId); } catch (_) {}
    activeDrag.marqueeEl.hidden = true;
    activeDrag = null;
    return true;
  }

  function startSelectionDrag(event, spec) {
    if (event.button !== 0 || event.target?.closest?.('.selection-remove-btn')) return;
    const rect = spec.imgEl.getBoundingClientRect();
    if (rect.width <= 0 || rect.height <= 0) return;
    event.preventDefault();
    if (spec.mode === 'gallery') event.stopPropagation();
    const captureTarget = event.currentTarget;
    try { captureTarget?.setPointerCapture(event.pointerId); } catch (_) {}
    activeDrag = {
      ...spec, captureTarget, pointerId: event.pointerId,
      startX: event.clientX, startY: event.clientY, currentX: event.clientX, currentY: event.clientY,
    };
    spec.marqueeEl.hidden = true;
  }

  window.addEventListener('pointermove', (event) => {
    if (!activeDrag || (activeDrag.pointerId !== null && event.pointerId !== activeDrag.pointerId)) return;
    activeDrag.currentX = event.clientX;
    activeDrag.currentY = event.clientY;
    if (Math.hypot(activeDrag.currentX - activeDrag.startX, activeDrag.currentY - activeDrag.startY) < DRAG_REGION_THRESHOLD_PX) {
      activeDrag.marqueeEl.hidden = true;
      return;
    }
    const rect = activeDrag.imgEl.getBoundingClientRect();
    if (rect.width <= 0 || rect.height <= 0) return;
    const rx1 = clamp01((activeDrag.startX - rect.left) / rect.width), ry1 = clamp01((activeDrag.startY - rect.top) / rect.height);
    const rx2 = clamp01((activeDrag.currentX - rect.left) / rect.width), ry2 = clamp01((activeDrag.currentY - rect.top) / rect.height);
    activeDrag.marqueeEl.style.left = Math.min(rx1, rx2) * 100 + '%';
    activeDrag.marqueeEl.style.top = Math.min(ry1, ry2) * 100 + '%';
    activeDrag.marqueeEl.style.width = Math.abs(rx2 - rx1) * 100 + '%';
    activeDrag.marqueeEl.style.height = Math.abs(ry2 - ry1) * 100 + '%';
    activeDrag.marqueeEl.hidden = false;
  });

  window.addEventListener('pointerup', (event) => {
    if (!activeDrag || (activeDrag.pointerId !== null && event.pointerId !== activeDrag.pointerId)) return;
    const drag = activeDrag;
    activeDrag = null;
    try { drag.captureTarget?.releasePointerCapture(drag.pointerId); } catch (_) {}
    drag.marqueeEl.hidden = true;
    suppressNextStageClick = true;
    setTimeout(() => { suppressNextStageClick = false; }, 0);
    if (drag.mode === 'gallery') {
      suppressNextGalleryCardClick = true;
      setTimeout(() => { suppressNextGalleryCardClick = false; }, 0);
    }
    appendSelectionFromGesture(drag, drag.startX, drag.startY, event.clientX ?? drag.currentX, event.clientY ?? drag.currentY, false);
  });
  window.addEventListener('pointercancel', cancelActiveDrag);

  const buildSingleStageSpec = () => ({
    mode: 'single', imgEl: previewImg, marqueeEl: marqueeBox,
    previewId: state.previewId || '', previewName: state.previewName || null,
    renderedWidth: state.renderedWidth, renderedHeight: state.renderedHeight,
    pixelRatio: state.pixelRatio || 1, brightness: state.brightness, textScale: state.textScaleFactor,
  });

  stageCanvas.addEventListener('pointerdown', (ev) => {
    if (!isGalleryMode() && state.imageBase64) startSelectionDrag(ev, buildSingleStageSpec());
  });
  stageCanvas.addEventListener('click', (ev) => {
    if (suppressNextStageClick || isGalleryMode() || !state.imageBase64 || ev.target?.closest?.('.selection-remove-btn')) return;
    appendSelectionFromGesture(buildSingleStageSpec(), ev.clientX, ev.clientY, ev.clientX, ev.clientY, true);
  });

  function bindGalleryCardSelection(thumbWrap, cardCanvas, imgEl, marqueeEl, item) {
    thumbWrap.addEventListener('pointerdown', (ev) => {
      if (!state.selectMode && !ev.shiftKey) return;
      startSelectionDrag(ev, {
        mode: 'gallery', imgEl, marqueeEl,
        previewId: item.previewId || item.id || '', previewName: item.name || null,
        renderedWidth: typeof item.renderedWidth === 'number' ? item.renderedWidth : (item.width ?? null),
        renderedHeight: typeof item.renderedHeight === 'number' ? item.renderedHeight : (item.height ?? null),
        pixelRatio: item.pixelRatio || state.pixelRatio || 1,
        brightness: state.brightness || item.brightness || null,
        textScale: state.textScaleFactor ?? item.textScaleFactor ?? null,
      });
    });
  }

  function findDiagnosticsForPreview(previewId) {
    if (!previewId) return [];
    if (!isGalleryMode() && state.previewId === previewId) return Array.isArray(state.diagnostics) ? state.diagnostics : [];
    const matched = state.gallerySnapshot?.items?.find((it) => it && (it.previewId || it.id) === previewId);
    return Array.isArray(matched?.diagnostics) ? matched.diagnostics : [];
  }

  function buildStructuredSelectionContext(selections) {
    const lines = ['Widget Preview Selections (' + selections.length + '):'];
    if (state.root) lines.push('Project Root: ' + state.root);
    for (const sel of selections) {
      const namePart = sel.previewName ? ' ("' + sel.previewName + '")' : '';
      const boundsPart = sel.kind === 'point'
        ? 'point {x: ' + sel.x + ', y: ' + sel.y + '}'
        : 'region {x: ' + sel.x + ', y: ' + sel.y + ', width: ' + sel.width + ', height: ' + sel.height + '}';
      const meta = [
        sel.previewWidth + 'x' + sel.previewHeight + ' logical px',
        'brightness: ' + (sel.brightness || 'default'),
        'textScale: ' + (sel.textScale ?? 1) + 'x',
        'zoom: ' + Math.round((sel.zoom ?? 1) * 100) + '%',
      ].join(', ');
      lines.push('#' + sel.index + ' [' + sel.kind + '] ' + (sel.previewId || '') + namePart + ' | ' + boundsPart + ' | ' + meta);
      for (const d of findDiagnosticsForPreview(sel.previewId)) {
        if (d && typeof d === 'object') {
          lines.push('  diagnostic [' + (d.phase || 'unknown') + '/' + (d.kind || 'error') + ']: ' + (d.summary || JSON.stringify(d)));
        }
      }
    }
    return lines.join('\n');
  }

  async function saveSelectionsBestEffort(selectionsPayload) {
    if (!state.initialized || !state.hostCapabilities?.serverTools) return false;
    const projectRoot = normalizeFileRootUri(state.root) || state.projectPath || null;
    try {
      const res = await sendRequest('tools/call', {
        name: 'save_widget_preview_selection',
        arguments: {...(projectRoot ? {projectRoot} : {}), selections: selectionsPayload},
      });
      return Boolean(res && !res.isError);
    } catch (_) {
      return false;
    }
  }

  function buildSelectionContextBlocks(selectionsSnapshot, savedOk) {
    const blocks = [{type: 'text', text: buildStructuredSelectionContext(selectionsSnapshot)}];
    if (savedOk && selectionsSnapshot.some((s) => s.croppedImageBase64?.length > 0)) {
      blocks.push({
        type: 'resource_link', uri: SELECTION_RESOURCE_URI,
        name: 'Widget Preview Selection Crops',
        description: 'Cropped PNG images and coordinates for selected widget preview regions',
        mimeType: 'application/json',
      });
    }
    return blocks;
  }

  function clearSelections({notifyHost = false} = {}) {
    cancelActiveDrag();
    const hadSelections = state.selections.length > 0, wasAttached = state.contextAttached;
    state.selections = [];
    state.contextAttached = false;
    pinNoteInput.value = '';
    refreshSelectionUI();
    if (!notifyHost) return;
    if (hadSelections) saveSelectionsBestEffort([]);
    if (wasAttached && state.hostCapabilities?.updateModelContext) {
      sendRequest('ui/update-model-context', {content: []}).catch(() => {});
    }
  }

  function removeSelectionAt(idx) {
    if (idx < 0 || idx >= state.selections.length) return;
    if (state.selections.length === 1) {
      clearSelections({notifyHost: true});
      setStatus('Cleared selection.');
      return;
    }
    state.selections.splice(idx, 1);
    renumberSelections();
    refreshSelectionUI();
    if (state.contextAttached) {
      const snapshot = state.selections.map((s) => ({...s}));
      saveSelectionsBestEffort(snapshot).then((savedOk) => {
        if (state.contextAttached && state.selections.length > 0 && state.hostCapabilities?.updateModelContext) {
          sendRequest('ui/update-model-context', {content: buildSelectionContextBlocks(snapshot, savedOk)}).catch(() => {});
        }
      });
    }
  }
''';
