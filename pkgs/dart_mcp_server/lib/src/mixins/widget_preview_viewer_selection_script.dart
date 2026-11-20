// Copyright (c) 2026, the Dart project authors.  Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.

/// Multi-region selection, gallery selection mode, offscreen `<canvas>` PNG
/// cropping, and zero-machine-prose chat delivery for `viewer.html`.
const widgetPreviewViewerSelectionScript = r'''
  const DRAG_REGION_THRESHOLD_PX = 4, MAX_CROP_DIM_PX = 1024, MAX_SELECTIONS = 32;
  const SELECTION_RESOURCE_URI = 'widget-preview://selection/latest';
  const PNG_DATA_URL_PREFIX = 'data:image/png;base64,';

  let activeDrag = null, lastPointerDownMs = 0;
  let suppressNextStageClick = false, suppressNextGalleryCardClick = false;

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
      const outW = Math.max(1, Math.round(sw * scale));
      const outH = Math.max(1, Math.round(sh * scale));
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
    const rawW = typeof renderedW === 'number' && renderedW > 0
      ? renderedW
      : (imgEl && imgEl.naturalWidth > 0 ? imgEl.naturalWidth / dpr : rect.width / (state.zoom || 1));
    const rawH = typeof renderedH === 'number' && renderedH > 0
      ? renderedH
      : (imgEl && imgEl.naturalHeight > 0 ? imgEl.naturalHeight / dpr : rect.height / (state.zoom || 1));
    return {
      previewWidth: Math.max(1, Math.round(rawW)),
      previewHeight: Math.max(1, Math.round(rawH)),
    };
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
      id: 'sel-' + index,
      index,
      kind: isRegion ? 'region' : 'point',
      previewId: spec.previewId,
      ...(spec.previewName ? {previewName: spec.previewName} : {}),
      x: 0,
      y: 0,
      width: 0,
      height: 0,
      previewWidth,
      previewHeight,
      brightness: spec.brightness || state.brightness || 'default',
      textScale: spec.textScale ?? state.textScaleFactor ?? 1,
      zoom: state.zoom ?? 1,
    };

    if (isRegion) {
      const rx1 = clamp01((startClientX - rect.left) / rect.width);
      const ry1 = clamp01((startClientY - rect.top) / rect.height);
      const rx2 = clamp01((endClientX - rect.left) / rect.width);
      const ry2 = clamp01((endClientY - rect.top) / rect.height);
      const minX = Math.round(Math.min(rx1, rx2) * previewWidth);
      const minY = Math.round(Math.min(ry1, ry2) * previewHeight);
      const maxX = Math.round(Math.max(rx1, rx2) * previewWidth);
      const maxY = Math.round(Math.max(ry1, ry2) * previewHeight);
      item.x = Math.max(0, Math.min(previewWidth - 1, minX));
      item.y = Math.max(0, Math.min(previewHeight - 1, minY));
      item.width = Math.max(1, Math.min(previewWidth - item.x, maxX - item.x));
      item.height = Math.max(1, Math.min(previewHeight - item.y, maxY - item.y));
      const crop = cropRegionToPngBase64(
        spec.imgEl, item.x, item.y, item.width, item.height, previewWidth, previewHeight,
      );
      if (crop) item.croppedImageBase64 = crop;
    } else {
      const rx = clamp01((startClientX - rect.left) / rect.width);
      const ry = clamp01((startClientY - rect.top) / rect.height);
      item.x = Math.max(0, Math.min(previewWidth, Math.round(rx * previewWidth)));
      item.y = Math.max(0, Math.min(previewHeight, Math.round(ry * previewHeight)));
    }

    state.selections.push(item);
    refreshSelectionUI();
    try {
      pinNoteInput.focus({preventScroll: true});
    } catch (_) {
      pinNoteInput.focus();
    }
  }

  function createOverlayBadge(sel) {
    const badge = document.createElement('span');
    badge.className = 'selection-badge' + (sel.previewHeight > 0 && sel.y / sel.previewHeight < 0.08 ? ' inside-top' : '');
    const label = document.createElement('span');
    label.className = 'selection-badge-label';
    label.textContent = '#' + sel.index;
    badge.appendChild(label);
    const removeBtn = document.createElement('button');
    removeBtn.type = 'button';
    removeBtn.className = 'selection-remove-btn';
    removeBtn.title = 'Remove #' + sel.index;
    removeBtn.setAttribute('aria-label', 'Remove selection #' + sel.index);
    removeBtn.textContent = '\u00d7';
    const stopOnly = (ev) => {
      ev.stopPropagation();
      ev.preventDefault();
    };
    removeBtn.addEventListener('pointerdown', stopOnly);
    removeBtn.addEventListener('mousedown', stopOnly);
    removeBtn.addEventListener('click', (ev) => {
      ev.stopPropagation();
      ev.preventDefault();
      removeSelectionAt(sel.index - 1);
    });
    badge.appendChild(removeBtn);
    return badge;
  }

  function renderSelectionOverlaysForTarget(layerEl, targetPreviewId) {
    if (!layerEl) return;
    layerEl.textContent = '';
    if (!targetPreviewId) return;
    for (const sel of state.selections) {
      if (!sel || sel.previewId !== targetPreviewId || !(sel.previewWidth > 0) || !(sel.previewHeight > 0)) continue;
      if (sel.kind === 'point') {
        const pin = document.createElement('div');
        pin.className = 'selection-point';
        pin.dataset.selectionId = sel.id;
        pin.dataset.selectionIndex = String(sel.index);
        pin.style.left = (sel.x / sel.previewWidth) * 100 + '%';
        pin.style.top = (sel.y / sel.previewHeight) * 100 + '%';
        const dot = document.createElement('div');
        dot.className = 'pin-dot';
        pin.appendChild(dot);
        pin.appendChild(createOverlayBadge(sel));
        layerEl.appendChild(pin);
      } else {
        const box = document.createElement('div');
        box.className = 'selection-box';
        box.dataset.selectionId = sel.id;
        box.dataset.selectionIndex = String(sel.index);
        box.style.left = (sel.x / sel.previewWidth) * 100 + '%';
        box.style.top = (sel.y / sel.previewHeight) * 100 + '%';
        box.style.width = (sel.width / sel.previewWidth) * 100 + '%';
        box.style.height = (sel.height / sel.previewHeight) * 100 + '%';
        box.appendChild(createOverlayBadge(sel));
        layerEl.appendChild(box);
      }
    }
  }

  function renderAllSelectionOverlays() {
    if (!isGalleryMode() && state.imageBase64 && state.previewId) {
      renderSelectionOverlaysForTarget(selectionLayer, state.previewId);
    } else {
      selectionLayer.textContent = '';
    }
    const cardCanvases = galleryRoot.querySelectorAll('.gallery-stage-canvas');
    for (const cardCanvas of cardCanvases) {
      const layer = cardCanvas.querySelector('.selection-layer');
      renderSelectionOverlaysForTarget(layer, cardCanvas.dataset.previewId || '');
    }
  }

  function syncSelectionActionButtons() {
    const hasSelections = state.selections.length > 0;
    const busy = state.attaching || state.sending;
    attachBtn.disabled = busy || !hasSelections;
    askBtn.disabled = busy || !hasSelections || !pinNoteInput.value.trim();
    pinClearBtn.disabled = busy || !hasSelections;
  }

  function shortSelectionPreviewTitle(sel) {
    if (sel.previewName) return sel.previewName;
    const id = sel.previewId || '';
    return id.includes('::') ? id.split('::')[1] : (id || 'Preview');
  }

  function renderSelectionBar() {
    if (state.selections.length === 0) {
      pinChips.textContent = '';
      pinBar.hidden = true;
      syncSelectionActionButtons();
      return;
    }
    pinBar.hidden = false;
    pinChips.textContent = '';
    const distinctPreviews = new Set(state.selections.map((s) => s.previewId));
    const showPreviewTitle = distinctPreviews.size > 1;

    for (const sel of state.selections) {
      const chip = document.createElement('span');
      chip.className = 'pin-chip';
      chip.dataset.selectionId = sel.id;
      const prefix = showPreviewTitle ? shortSelectionPreviewTitle(sel) + ' ' : '';
      const coordsText = sel.kind === 'point'
        ? '(' + sel.x + ', ' + sel.y + ')'
        : sel.width + 'x' + sel.height;
      const textSpan = document.createElement('span');
      textSpan.textContent = prefix + '#' + sel.index + ' ' + coordsText;
      chip.appendChild(textSpan);

      const removeBtn = document.createElement('button');
      removeBtn.type = 'button';
      removeBtn.className = 'chip-remove-btn';
      removeBtn.title = 'Remove #' + sel.index;
      removeBtn.setAttribute('aria-label', 'Remove selection #' + sel.index);
      removeBtn.textContent = '\u00d7';
      removeBtn.addEventListener('click', (ev) => {
        ev.stopPropagation();
        ev.preventDefault();
        removeSelectionAt(sel.index - 1);
      });
      chip.appendChild(removeBtn);
      pinChips.appendChild(chip);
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
    if (state.webPreviewUri || state.livePreviewUrl) {
      state.livePreviewUrl = computeLivePreviewUrl();
    }
  }

  function cancelActiveDrag() {
    if (!activeDrag) return false;
    try { activeDrag.captureTarget?.releasePointerCapture(activeDrag.pointerId); } catch (_) {}
    activeDrag.marqueeEl.hidden = true;
    activeDrag = null;
    return true;
  }

  function updateActiveMarquee() {
    if (!activeDrag) return;
    const dx = activeDrag.currentX - activeDrag.startX;
    const dy = activeDrag.currentY - activeDrag.startY;
    if (Math.hypot(dx, dy) < DRAG_REGION_THRESHOLD_PX) {
      activeDrag.marqueeEl.hidden = true;
      return;
    }
    const rect = activeDrag.imgEl.getBoundingClientRect();
    if (rect.width <= 0 || rect.height <= 0) return;
    const rx1 = clamp01((activeDrag.startX - rect.left) / rect.width);
    const ry1 = clamp01((activeDrag.startY - rect.top) / rect.height);
    const rx2 = clamp01((activeDrag.currentX - rect.left) / rect.width);
    const ry2 = clamp01((activeDrag.currentY - rect.top) / rect.height);
    const left = Math.min(rx1, rx2) * 100;
    const top = Math.min(ry1, ry2) * 100;
    const width = Math.abs(rx2 - rx1) * 100;
    const height = Math.abs(ry2 - ry1) * 100;
    activeDrag.marqueeEl.style.left = left + '%';
    activeDrag.marqueeEl.style.top = top + '%';
    activeDrag.marqueeEl.style.width = width + '%';
    activeDrag.marqueeEl.style.height = height + '%';
    activeDrag.marqueeEl.hidden = false;
  }

  function startSelectionDrag(event, spec, isPointerEvent) {
    if (typeof event.button === 'number' && event.button !== 0) return;
    if (event.target && typeof event.target.closest === 'function' &&
        event.target.closest('.selection-remove-btn')) {
      return;
    }
    const rect = spec.imgEl.getBoundingClientRect();
    if (rect.width <= 0 || rect.height <= 0) return;
    event.preventDefault();
    if (spec.mode === 'gallery') event.stopPropagation();
    const captureTarget = isPointerEvent ? event.currentTarget : null;
    try { captureTarget?.setPointerCapture(event.pointerId); } catch (_) {}
    activeDrag = {
      ...spec,
      captureTarget,
      pointerType: isPointerEvent ? 'pointer' : 'mouse',
      pointerId: isPointerEvent ? event.pointerId : null,
      startX: event.clientX,
      startY: event.clientY,
      currentX: event.clientX,
      currentY: event.clientY,
    };
    spec.marqueeEl.hidden = true;
  }

  function handleGlobalMove(event, isPointerEvent) {
    if (!activeDrag) return;
    if (isPointerEvent && activeDrag.pointerType !== 'pointer') return;
    if (!isPointerEvent && activeDrag.pointerType !== 'mouse') return;
    if (isPointerEvent && activeDrag.pointerId !== null && event.pointerId !== activeDrag.pointerId) return;
    activeDrag.currentX = event.clientX;
    activeDrag.currentY = event.clientY;
    updateActiveMarquee();
  }

  function handleGlobalUp(event, isPointerEvent) {
    if (!activeDrag) return;
    if (isPointerEvent && activeDrag.pointerType !== 'pointer') return;
    if (!isPointerEvent && activeDrag.pointerType !== 'mouse') return;
    if (isPointerEvent && activeDrag.pointerId !== null && event.pointerId !== activeDrag.pointerId) return;
    const drag = activeDrag;
    activeDrag = null;
    try { drag.captureTarget?.releasePointerCapture(drag.pointerId); } catch (_) {}
    drag.marqueeEl.hidden = true;
    const endX = typeof event.clientX === 'number' ? event.clientX : drag.currentX;
    const endY = typeof event.clientY === 'number' ? event.clientY : drag.currentY;
    suppressNextStageClick = true;
    setTimeout(() => { suppressNextStageClick = false; }, 0);
    if (drag.mode === 'gallery') {
      suppressNextGalleryCardClick = true;
      setTimeout(() => { suppressNextGalleryCardClick = false; }, 0);
    }
    appendSelectionFromGesture(drag, drag.startX, drag.startY, endX, endY, false);
  }

  window.addEventListener('pointermove', (ev) => handleGlobalMove(ev, true));
  window.addEventListener('mousemove', (ev) => handleGlobalMove(ev, false));
  window.addEventListener('pointerup', (ev) => handleGlobalUp(ev, true));
  window.addEventListener('mouseup', (ev) => handleGlobalUp(ev, false));
  window.addEventListener('pointercancel', () => cancelActiveDrag());

  function buildSingleStageSpec() {
    return {
      mode: 'single',
      imgEl: previewImg,
      marqueeEl: marqueeBox,
      previewId: state.previewId || '',
      previewName: state.previewName || null,
      renderedWidth: state.renderedWidth,
      renderedHeight: state.renderedHeight,
      pixelRatio: state.pixelRatio || 1,
      brightness: state.brightness,
      textScale: state.textScaleFactor,
    };
  }

  stageCanvas.addEventListener('pointerdown', (ev) => {
    if (isGalleryMode() || !state.imageBase64) return;
    lastPointerDownMs = Date.now();
    startSelectionDrag(ev, buildSingleStageSpec(), true);
  });
  stageCanvas.addEventListener('mousedown', (ev) => {
    if (isGalleryMode() || !state.imageBase64) return;
    if (activeDrag || Date.now() - lastPointerDownMs < 60) return;
    startSelectionDrag(ev, buildSingleStageSpec(), false);
  });
  stageCanvas.addEventListener('click', (ev) => {
    if (suppressNextStageClick || isGalleryMode() || !state.imageBase64) return;
    if (ev.target && typeof ev.target.closest === 'function' &&
        ev.target.closest('.selection-remove-btn')) {
      return;
    }
    appendSelectionFromGesture(buildSingleStageSpec(), ev.clientX, ev.clientY, ev.clientX, ev.clientY, true);
  });

  function bindGalleryCardSelection(thumbWrap, cardCanvas, imgEl, marqueeEl, item) {
    const makeSpec = () => ({
      mode: 'gallery',
      imgEl,
      marqueeEl,
      previewId: item.previewId || item.id || '',
      previewName: typeof item.name === 'string' && item.name ? item.name : null,
      renderedWidth: typeof item.renderedWidth === 'number' ? item.renderedWidth : (item.width ?? null),
      renderedHeight: typeof item.renderedHeight === 'number' ? item.renderedHeight : (item.height ?? null),
      pixelRatio: item.pixelRatio || state.pixelRatio || 1,
      brightness: state.brightness || item.brightness || null,
      textScale: state.textScaleFactor ?? item.textScaleFactor ?? null,
    });
    const onDown = (ev, isPointer) => {
      if (!state.selectMode && !ev.shiftKey) return;
      if (isPointer) lastPointerDownMs = Date.now();
      else if (activeDrag || Date.now() - lastPointerDownMs < 60) return;
      startSelectionDrag(ev, makeSpec(), isPointer);
    };
    thumbWrap.addEventListener('pointerdown', (ev) => onDown(ev, true));
    thumbWrap.addEventListener('mousedown', (ev) => onDown(ev, false));
  }

  function findDiagnosticsForPreview(previewId) {
    if (!previewId) return [];
    if (!isGalleryMode() && state.previewId === previewId) {
      return Array.isArray(state.diagnostics) ? state.diagnostics : [];
    }
    if (state.gallerySnapshot && Array.isArray(state.gallerySnapshot.items)) {
      const matched = state.gallerySnapshot.items.find((it) => it && (it.previewId || it.id) === previewId);
      if (matched && Array.isArray(matched.diagnostics)) return matched.diagnostics;
    }
    return [];
  }

  function buildStructuredSelectionContext(selections) {
    const lines = ['Widget Preview Selections (' + selections.length + '):'];
    if (state.root) lines.push('Project Root: ' + state.root);
    for (const sel of selections) {
      const namePart = sel.previewName ? ' ("' + sel.previewName + '")' : '';
      const boundsPart = sel.kind === 'point'
        ? 'point {x: ' + sel.x + ', y: ' + sel.y + '}'
        : 'region {x: ' + sel.x + ', y: ' + sel.y + ', width: ' + sel.width + ', height: ' + sel.height + '}';
      const metaParts = [
        sel.previewWidth + 'x' + sel.previewHeight + ' logical px',
        'brightness: ' + (sel.brightness || 'default'),
        'textScale: ' + (sel.textScale ?? 1) + 'x',
        'zoom: ' + Math.round((sel.zoom ?? 1) * 100) + '%',
      ];
      lines.push(
        '#' + sel.index + ' [' + sel.kind + '] ' + (sel.previewId || '') + namePart +
        ' | ' + boundsPart + ' | ' + metaParts.join(', '),
      );
      for (const d of findDiagnosticsForPreview(sel.previewId)) {
        if (!d || typeof d !== 'object') continue;
        const summary = typeof d.summary === 'string' && d.summary ? d.summary : JSON.stringify(d);
        lines.push('  diagnostic [' + (d.phase || 'unknown') + '/' + (d.kind || 'error') + ']: ' + summary);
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
        arguments: {
          ...(projectRoot ? {projectRoot} : {}),
          selections: selectionsPayload,
        },
      });
      return Boolean(res && !res.isError);
    } catch (_) {
      return false;
    }
  }

  function buildSelectionContextBlocks(selectionsSnapshot, savedOk) {
    const blocks = [{type: 'text', text: buildStructuredSelectionContext(selectionsSnapshot)}];
    const hasCrops = selectionsSnapshot.some(
      (s) => typeof s.croppedImageBase64 === 'string' && s.croppedImageBase64.length > 0,
    );
    if (savedOk && hasCrops) {
      blocks.push({
        type: 'resource_link',
        uri: SELECTION_RESOURCE_URI,
        name: 'Widget Preview Selection Crops',
        description: 'Cropped PNG images and coordinates for selected widget preview regions',
        mimeType: 'application/json',
      });
    }
    return blocks;
  }

  function clearSelections({notifyHost = false} = {}) {
    cancelActiveDrag();
    const hadSelections = state.selections.length > 0;
    const wasAttached = state.contextAttached;
    state.selections = [];
    state.contextAttached = false;
    pinNoteInput.value = '';
    refreshSelectionUI();
    if (!notifyHost) return;
    if (hadSelections) {
      saveSelectionsBestEffort([]);
    }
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
      (async () => {
        const savedOk = await saveSelectionsBestEffort(snapshot);
        if (state.contextAttached && state.selections.length > 0 && state.hostCapabilities?.updateModelContext) {
          await sendRequest('ui/update-model-context', {
            content: buildSelectionContextBlocks(snapshot, savedOk),
          }).catch(() => {});
        }
      })();
    }
  }
''';
