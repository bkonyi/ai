// Copyright (c) 2026, the Dart project authors.  Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.

/// Interactive protocol, state synchronization, and action handlers for
/// `ui://widget-preview/viewer.html`.
const widgetPreviewViewerScriptTail = r'''
  const encodePathSegments = (pathStr) => pathStr.split('/').map((seg) => encodeURIComponent(seg)).join('/');

  function normalizeFileRootUri(raw) {
    if (typeof raw !== 'string') return null;
    const trimmed = raw.trim();
    if (!trimmed) return null;
    if (/^file:/i.test(trimmed)) return trimmed;
    const slashNormalized = trimmed.replace(/\\/g, '/');
    if (/^[A-Za-z]:\//.test(slashNormalized)) {
      return 'file:///' + slashNormalized.substring(0, 2) + encodePathSegments(slashNormalized.substring(2));
    }
    if (slashNormalized.startsWith('//')) return 'file://' + encodePathSegments(slashNormalized.substring(2));
    if (slashNormalized.startsWith('/')) return 'file://' + encodePathSegments(slashNormalized);
    return trimmed;
  }

  function fileUriToPath(raw) {
    if (typeof raw !== 'string' || !raw) return null;
    if (!/^file:/i.test(raw)) return raw;
    try {
      const parsed = new URL(raw);
      if (parsed.protocol !== 'file:') return raw;
      let filePath = decodeURIComponent(parsed.pathname || '');
      if (/^\/[A-Za-z]:/.test(filePath)) filePath = filePath.substring(1);
      if (filePath.length > 1 && !/^[A-Za-z]:\/$/.test(filePath) && filePath.endsWith('/')) {
        filePath = filePath.substring(0, filePath.length - 1);
      }
      return filePath || null;
    } catch (_) {
      return raw;
    }
  }

  const formatEmbedZoom = (val) => String(Math.round(val * 10000) / 10000);
  const MANAGED_LIVE_HASH_KEYS = new Set([
    'embed', 'previewId', 'brightness', 'width', 'height', 'textScale', 'zoom', 'select',
  ]);

  function buildLivePaneUri(baseUri) {
    const projectPath = state.projectPath || fileUriToPath(state.root);
    if (!baseUri || !projectPath) return null;
    const params = [
      'root=' + encodeURIComponent(projectPath),
      'previewId=' + encodeURIComponent(state.previewId || ALL_PREVIEWS_ID),
      'brightness=' + encodeURIComponent(state.brightness || ''),
    ];
    if (hasNonDefaultZoom()) {
      params.push('zoom=' + encodeURIComponent(formatEmbedZoom(state.zoom)));
    }
    if (state.selectMode) {
      params.push('select=1');
    }
    const sep = baseUri.includes('?') ? (baseUri.endsWith('?') || baseUri.endsWith('&') ? '' : '&') : '?';
    return baseUri + sep + params.join('&');
  }

  function computeLivePreviewUrl() {
    const base = state.webPreviewUri || state.livePreviewUrl;
    if (!base) return null;
    try {
      const url = new URL(base);
      if (!url.pathname.endsWith('/live') && !url.pathname.endsWith('/live/')) {
        url.pathname = (url.pathname.endsWith('/') ? url.pathname : url.pathname + '/') + 'live';
      }
      url.search = '';
      const extraHashParts = [];
      const hashSource = state.livePreviewUrl || base;
      const hashIdx = typeof hashSource === 'string' ? hashSource.indexOf('#') : -1;
      if (hashIdx >= 0) {
        for (const rawPair of hashSource.substring(hashIdx + 1).split('&')) {
          if (!rawPair) continue;
          const eqIdx = rawPair.indexOf('=');
          const rawKey = eqIdx >= 0 ? rawPair.substring(0, eqIdx) : rawPair;
          let key = rawKey;
          try {
            key = decodeURIComponent(rawKey);
          } catch (_) {}
          if (!MANAGED_LIVE_HASH_KEYS.has(key)) extraHashParts.push(rawPair);
        }
      }
      const parts = [
        'embed=1',
        'previewId=' + encodeURIComponent(state.previewId || ALL_PREVIEWS_ID),
      ];
      if (state.brightness === 'light' || state.brightness === 'dark') {
        parts.push('brightness=' + encodeURIComponent(state.brightness));
      }
      if (state.width !== null && state.width > 0) {
        parts.push('width=' + encodeURIComponent(String(state.width)));
      }
      if (state.height !== null && state.height > 0) {
        parts.push('height=' + encodeURIComponent(String(state.height)));
      }
      if (state.textScaleFactor !== null && state.textScaleFactor > 0) {
        parts.push('textScale=' + encodeURIComponent(String(state.textScaleFactor)));
      }
      if (hasNonDefaultZoom()) {
        parts.push('zoom=' + encodeURIComponent(formatEmbedZoom(state.zoom)));
      }
      if (state.selectMode) {
        parts.push('select=1');
      }
      parts.push(...extraHashParts);
      url.hash = parts.join('&');
      return url.toString();
    } catch (_) {
      return state.livePreviewUrl || state.webPreviewUri;
    }
  }

  function refreshLivePreviewUrlAfterToolResult(sc) {
    if ((!sc.livePreviewUrl && state.webPreviewUri) ||
        ((hasNonDefaultZoom() || state.selectMode) && (state.webPreviewUri || state.livePreviewUrl))) {
      state.livePreviewUrl = computeLivePreviewUrl();
    }
  }

  function extractTextBlocks(content) {
    if (!Array.isArray(content)) return '';
    return content.filter((b) => b && b.type === 'text' && typeof b.text === 'string').map((b) => b.text).join('\n');
  }

  function extractImageBase64FromContent(content) {
    if (!Array.isArray(content)) return null;
    const imgBlock = content.find((b) => b && b.type === 'image' && typeof b.data === 'string' && b.data.length > 0);
    return imgBlock ? imgBlock.data : null;
  }

  function collectGalleryDiagnostics(items) {
    const out = [];
    for (const item of items) {
      if (!item || !Array.isArray(item.diagnostics)) continue;
      const label = shortPreviewLabel(item);
      for (const diag of item.diagnostics) {
        if (diag && typeof diag === 'object') out.push({...diag, _previewLabel: label});
      }
    }
    return out;
  }

  function applyToolInput(params) {
    const args = params && typeof params === 'object'
      ? (params.arguments && typeof params.arguments === 'object' ? params.arguments : params)
      : {};
    if (typeof args.root === 'string' && args.root) {
      const normalized = normalizeFileRootUri(args.root);
      if (normalized && state.root && normalized !== state.root) {
        clearSelections({notifyHost: false});
      }
      if (normalized) state.root = normalized;
      state.projectPath = fileUriToPath(args.root);
    }
    if (typeof args.previewId === 'string' && args.previewId.trim() && args.previewId.trim() !== ALL_PREVIEWS_ID) {
      state.previewId = args.previewId;
    } else if (args.previewId !== undefined || (args.root && !state.previewId)) {
      state.previewId = ALL_PREVIEWS_ID;
    }
    if (parsePositiveNumber(args.width) !== null) state.width = parsePositiveNumber(args.width);
    if (parsePositiveNumber(args.height) !== null) state.height = parsePositiveNumber(args.height);
    if (parsePositiveNumber(args.devicePixelRatio) !== null) state.devicePixelRatio = parsePositiveNumber(args.devicePixelRatio);
    if (args.brightness === 'light' || args.brightness === 'dark') state.brightness = args.brightness;
    if (parsePositiveNumber(args.textScaleFactor) !== null) state.textScaleFactor = parsePositiveNumber(args.textScaleFactor);
    syncControlsFromState();
    maybeLoadPreviewList();
  }

  function applyToolResult(result) {
    if (!result || typeof result !== 'object') return;
    clearInitialResultTimer();
    state.toolResultReceived = true;
    const sc = result.structuredContent && typeof result.structuredContent === 'object' ? result.structuredContent : {};

    if (typeof sc.root === 'string' && sc.root) {
      const nextRoot = normalizeFileRootUri(sc.root);
      if (nextRoot && state.root && nextRoot !== state.root) {
        clearSelections({notifyHost: false});
      }
      if (/^file:/i.test(sc.root) || !state.root) state.root = nextRoot;
    } else if (state.root) {
      state.root = normalizeFileRootUri(state.root);
    }

    if (typeof sc.root === 'string' && sc.root && !/^file:/i.test(sc.root)) state.projectPath = sc.root;
    else if (state.root && !state.projectPath) state.projectPath = fileUriToPath(state.root);

    if (typeof sc.webPreviewUri === 'string' && sc.webPreviewUri) state.webPreviewUri = sc.webPreviewUri;
    if (typeof sc.livePreviewUrl === 'string' && sc.livePreviewUrl) state.livePreviewUrl = sc.livePreviewUrl;
    if (sc.brightness === 'light' || sc.brightness === 'dark') state.brightness = sc.brightness;
    if (typeof sc.textScaleFactor === 'number' && sc.textScaleFactor > 0) state.textScaleFactor = sc.textScaleFactor;

    const isGalleryResult = Boolean(sc.isGallery) || (sc.previewId === ALL_PREVIEWS_ID && Array.isArray(sc.previews));
    if (isGalleryResult) {
      state.previewId = ALL_PREVIEWS_ID;
      state.previewName = null;
      state.renderedWidth = null;
      state.renderedHeight = null;
      state.imageBase64 = null;
      if (typeof sc.width === 'number' && sc.width > 0) state.width = sc.width;
      if (typeof sc.height === 'number' && sc.height > 0) state.height = sc.height;
      if (typeof sc.pixelRatio === 'number' && sc.pixelRatio > 0) {
        state.pixelRatio = sc.pixelRatio;
        state.devicePixelRatio = sc.pixelRatio;
      }

      if (typeof sc.compileError === 'string' && sc.compileError) {
        state.compileError = sc.compileError;
        state.gallerySnapshot = null;
        state.diagnostics = Array.isArray(sc.diagnostics) ? sc.diagnostics : [];
        state.hasErrors = true;
        state.diagnosticsExpanded = true;
      } else {
        state.compileError = null;
        const galleryItems = Array.isArray(sc.previews)
          ? sc.previews.filter((p) => p && typeof p === 'object').map((p) => ({...p}))
          : [];
        const totalCount = typeof sc.totalCount === 'number' ? sc.totalCount : galleryItems.length;
        const errorCount = typeof sc.errorCount === 'number'
          ? sc.errorCount
          : galleryItems.filter((p) => p.hasErrors || p.hasError).length;
        state.gallerySnapshot = {id: nextGallerySnapshotId++, overrideKey: currentOverrideKey(), items: galleryItems, totalCount, errorCount};
        state.previews = galleryItems
          .filter((p) => typeof (p.id || p.previewId) === 'string' && (p.id || p.previewId))
          .map((p) => ({id: p.id || p.previewId, name: p.name, group: p.group, hasError: Boolean(p.hasError || p.hasErrors)}));
        if (state.root) state.loadedPreviewsForRoot = normalizeFileRootUri(state.root);
        state.diagnostics = collectGalleryDiagnostics(galleryItems);
        state.hasErrors = Boolean(sc.hasErrors ?? (errorCount > 0 || result.isError));
        state.diagnosticsExpanded = false;
      }

      refreshLivePreviewUrlAfterToolResult(sc);
      syncControlsFromState();
      renderDiagnostics();
      renderStage();
      if (state.compileError) setStatus('Compile error in widget previews.', true);
      else if (!state.gallerySnapshot || state.gallerySnapshot.items.length === 0) setStatus('No widget previews found.');
      else if (state.hasErrors) {
        setStatus('Rendered ' + state.gallerySnapshot.totalCount + ' previews (' + state.gallerySnapshot.errorCount + ' with issues). Click any card to inspect.');
      } else {
        setStatus('Showing all ' + state.gallerySnapshot.totalCount + ' previews. Click any card to inspect.');
      }
      if (state.compileError) maybeLoadPreviewList();
      return;
    }

    const prevPreviewId = state.previewId;
    if (typeof sc.previewId === 'string' && sc.previewId) state.previewId = sc.previewId;
    if (typeof sc.name === 'string') state.previewName = sc.name;
    else if (state.previewId !== prevPreviewId) state.previewName = null;
    state.renderedWidth = typeof sc.renderedWidth === 'number' ? sc.renderedWidth : null;
    state.renderedHeight = typeof sc.renderedHeight === 'number' ? sc.renderedHeight : null;
    state.pixelRatio = typeof sc.pixelRatio === 'number' && sc.pixelRatio > 0 ? sc.pixelRatio : 1;

    const base64 = typeof sc.imageBase64 === 'string' && sc.imageBase64.length > 0
      ? sc.imageBase64
      : extractImageBase64FromContent(result.content);
    state.imageBase64 = base64 || null;

    state.diagnostics = Array.isArray(sc.diagnostics) ? sc.diagnostics : [];
    state.hasErrors = Boolean(sc.hasErrors ?? result.isError);
    if (typeof sc.compileError === 'string' && sc.compileError) {
      state.compileError = sc.compileError;
    } else if (result.isError && !state.imageBase64 && state.diagnostics.length === 0) {
      state.compileError = extractTextBlocks(result.content) || 'Failed to render widget preview.';
    } else {
      state.compileError = null;
    }

    if (state.gallerySnapshot && state.gallerySnapshot.overrideKey === currentOverrideKey() && !state.compileError) {
      const cached = state.gallerySnapshot.items.find((it) => (it.previewId || it.id) === state.previewId);
      if (cached) {
        cached.imageDeferred = false;
        cached.captureSkipped = false;
        if (state.imageBase64) cached.imageBase64 = state.imageBase64;
        if (state.renderedWidth !== null) cached.renderedWidth = state.renderedWidth;
        if (state.renderedHeight !== null) cached.renderedHeight = state.renderedHeight;
        cached.pixelRatio = state.pixelRatio;
        cached.diagnostics = state.diagnostics;
        cached.hasErrors = state.hasErrors;
        state.gallerySnapshot.errorCount = state.gallerySnapshot.items.filter(
          (p) => p && (p.hasErrors || p.hasError),
        ).length;
        state.gallerySnapshot.id = nextGallerySnapshotId++;
      }
    }

    refreshLivePreviewUrlAfterToolResult(sc);
    state.diagnosticsExpanded = Boolean(state.hasErrors && (state.diagnostics.length > 0 || state.compileError));
    syncControlsFromState();
    renderDiagnostics();
    renderStage();
    setStatus(
      state.hasErrors ? 'Rendered with issues.' : 'Drag to select regions or click to pin points.',
      state.hasErrors && !state.imageBase64,
    );
    maybeLoadPreviewList();
  }

  function restoreGalleryFromSnapshot() {
    const snap = state.gallerySnapshot;
    if (!snap) return;
    state.previewId = ALL_PREVIEWS_ID;
    state.previewName = null;
    state.renderedWidth = null;
    state.renderedHeight = null;
    state.imageBase64 = null;
    state.compileError = null;
    state.diagnostics = collectGalleryDiagnostics(snap.items);
    state.hasErrors = snap.errorCount > 0;
    state.diagnosticsExpanded = false;
    if (snap.items.some((it) => it && (it.imageDeferred || it.captureSkipped) && !it.imageBase64)) {
      state.renderedGallerySnapshotId = 0;
    }
    if (state.webPreviewUri || state.livePreviewUrl) state.livePreviewUrl = computeLivePreviewUrl();
    syncControlsFromState();
    renderDiagnostics();
    renderStage();
    setStatus(
      state.hasErrors
        ? 'Showing all ' + snap.totalCount + ' previews (' + snap.errorCount + ' with issues). Click any card to inspect.'
        : 'Showing all ' + snap.totalCount + ' previews. Click any card to inspect.',
    );
  }

  function focusCachedGalleryItem(cached) {
    state.previewId = cached.previewId || cached.id;
    state.previewName = typeof cached.name === 'string' ? cached.name : null;
    state.renderedWidth = typeof cached.renderedWidth === 'number' ? cached.renderedWidth : null;
    state.renderedHeight = typeof cached.renderedHeight === 'number' ? cached.renderedHeight : null;
    state.pixelRatio = typeof cached.pixelRatio === 'number' && cached.pixelRatio > 0 ? cached.pixelRatio : 1;
    state.imageBase64 = typeof cached.imageBase64 === 'string' && cached.imageBase64 ? cached.imageBase64 : null;
    state.diagnostics = Array.isArray(cached.diagnostics) ? cached.diagnostics : [];
    state.hasErrors = Boolean(cached.hasErrors || cached.hasError);
    state.compileError = null;
    state.diagnosticsExpanded = Boolean(state.hasErrors && state.diagnostics.length > 0);
    if (state.webPreviewUri || state.livePreviewUrl) state.livePreviewUrl = computeLivePreviewUrl();
    syncControlsFromState();
    renderDiagnostics();
    renderStage();
    setStatus(
      state.hasErrors
        ? 'Rendered with issues. Click "All Previews" to return to gallery.'
        : 'Drag to select regions or click "All Previews" for gallery.',
      state.hasErrors && !state.imageBase64,
    );
  }

  function selectPreviewTarget(nextPreviewId) {
    if (!nextPreviewId || nextPreviewId === state.previewId) return;
    cancelActiveDrag();
    if (nextPreviewId === ALL_PREVIEWS_ID) {
      if (state.gallerySnapshot && state.gallerySnapshot.overrideKey === currentOverrideKey()) {
        restoreGalleryFromSnapshot();
        return;
      }
      state.previewId = ALL_PREVIEWS_ID;
      state.previewName = null;
      rerenderPreview({sync: false});
      return;
    }
    state.galleryLazyEpoch++;
    if (state.gallerySnapshot && state.gallerySnapshot.overrideKey === currentOverrideKey()) {
      const cached = state.gallerySnapshot.items.find((it) => (it.previewId || it.id) === nextPreviewId);
      const canUseCached = cached && !cached.imageDeferred && !cached.captureSkipped &&
        (Boolean(cached.imageBase64) || Boolean(cached.hasErrors || cached.hasError) || !state.hostCapabilities?.serverTools);
      if (canUseCached || (cached && !state.hostCapabilities?.serverTools)) {
        focusCachedGalleryItem(cached);
        return;
      }
    }
    state.previewId = nextPreviewId;
    const matched = state.previews.find((p) => p && p.id === nextPreviewId);
    state.previewName = matched && typeof matched.name === 'string' ? matched.name : null;
    rerenderPreview({sync: false});
  }

  async function maybeLoadPreviewList() {
    if (!state.initialized || !state.hostCapabilities?.serverTools) return;
    if (isGalleryMode() && !state.toolResultReceived) return;
    const targetRoot = normalizeFileRootUri(state.root);
    if (!targetRoot || state.loadedPreviewsForRoot === targetRoot) return;

    state.loadedPreviewsForRoot = targetRoot;
    try {
      const result = await sendRequest('tools/call', {
        name: 'list_widget_previews',
        arguments: {root: targetRoot, sync: false},
      });
      if (normalizeFileRootUri(state.root) !== targetRoot) return;
      let previews = result?.structuredContent?.previews;
      if (!Array.isArray(previews) && Array.isArray(result?.content)) {
        const lastLine = extractTextBlocks(result.content).trim().split('\n').pop();
        if (lastLine && lastLine.startsWith('{')) {
          try {
            const parsed = JSON.parse(lastLine);
            if (Array.isArray(parsed?.previews)) previews = parsed.previews;
          } catch (_) {}
        }
      }
      if (Array.isArray(previews)) {
        state.previews = previews;
        syncControlsFromState();
      }
    } catch (_) {
      if (state.loadedPreviewsForRoot === targetRoot) state.loadedPreviewsForRoot = null;
    }
  }

  function buildRenderArguments(targetRoot, previewId, sync) {
    const args = {root: targetRoot, previewId, includeImage: true, sync: Boolean(sync)};
    if (state.width !== null && state.width > 0) args.width = state.width;
    if (state.height !== null && state.height > 0) args.height = state.height;
    if (state.devicePixelRatio !== null && state.devicePixelRatio > 0) args.devicePixelRatio = state.devicePixelRatio;
    if (state.brightness === 'light' || state.brightness === 'dark') args.brightness = state.brightness;
    if (state.textScaleFactor !== null && state.textScaleFactor > 0) args.textScaleFactor = state.textScaleFactor;
    return args;
  }

  async function rerenderPreview({sync = false} = {}) {
    const targetRoot = normalizeFileRootUri(state.root);
    if (!state.initialized || !state.hostCapabilities?.serverTools || !targetRoot || !state.previewId) return;

    const seq = ++state.renderSeq;
    if (isGalleryMode() || sync) state.galleryLazyEpoch++;
    state.rendering = true;
    state.syncing = Boolean(sync);
    syncControlsFromState();
    renderStage();
    setStatus(sync ? 'Syncing and reloading previews...' : (isGalleryMode() ? 'Rendering all previews...' : 'Rendering preview...'));

    const args = buildRenderArguments(targetRoot, state.previewId, sync);
    try {
      const result = await sendRequest('tools/call', {name: 'render_widget_preview', arguments: args});
      if (seq !== state.renderSeq) return;
      state.rendering = false;
      state.syncing = false;
      applyToolResult(result);
    } catch (err) {
      if (seq !== state.renderSeq) return;
      state.rendering = false;
      state.syncing = false;
      syncControlsFromState();
      renderStage();
      setStatus('Render failed: ' + (err?.message || String(err)), true);
    }
  }

  previewSelect.addEventListener('change', () => selectPreviewTarget(previewSelect.value));
  allPreviewsBtn.addEventListener('click', () => selectPreviewTarget(ALL_PREVIEWS_ID));

  function selectBrightness(nextBrightness) {
    if (state.brightness === nextBrightness) return;
    state.brightness = nextBrightness;
    clearSelections({notifyHost: true});
    rerenderPreview({sync: false});
  }
  themeLightBtn.addEventListener('click', () => selectBrightness('light'));
  themeDarkBtn.addEventListener('click', () => selectBrightness('dark'));

  viewportSelect.addEventListener('change', () => {
    const val = viewportSelect.value;
    if (val === 'default') {
      state.width = null;
      state.height = null;
      clearSelections({notifyHost: true});
      rerenderPreview({sync: false});
    } else if (Object.prototype.hasOwnProperty.call(VIEWPORT_PRESETS, val)) {
      state.width = VIEWPORT_PRESETS[val].width;
      state.height = VIEWPORT_PRESETS[val].height;
      clearSelections({notifyHost: true});
      rerenderPreview({sync: false});
    } else {
      widthInput.focus();
    }
  });

  function applyCustomDimensions() {
    const w = parsePositiveNumber(widthInput.value), h = parsePositiveNumber(heightInput.value);
    if (w === state.width && h === state.height) return;
    state.width = w;
    state.height = h;
    clearSelections({notifyHost: true});
    rerenderPreview({sync: false});
  }
  widthInput.addEventListener('change', applyCustomDimensions);
  heightInput.addEventListener('change', applyCustomDimensions);
  for (const input of [widthInput, heightInput]) {
    input.addEventListener('keydown', (event) => {
      if (event.key === 'Enter') {
        event.preventDefault();
        applyCustomDimensions();
      }
    });
  }

  textScaleSelect.addEventListener('change', () => {
    const scale = parsePositiveNumber(textScaleSelect.value);
    if (scale === state.textScaleFactor) return;
    state.textScaleFactor = scale;
    clearSelections({notifyHost: true});
    rerenderPreview({sync: false});
  });

  function applyZoom(nextZoom) {
    const normalized = typeof nextZoom === 'number' && Number.isFinite(nextZoom)
      ? Math.round(Math.max(MIN_ZOOM, Math.min(MAX_ZOOM, nextZoom)) * 10000) / 10000
      : null;
    if (state.zoom === normalized) return;
    state.zoom = normalized;
    if (state.webPreviewUri || state.livePreviewUrl) {
      state.livePreviewUrl = computeLivePreviewUrl();
    }
    syncZoomUI();
    updateCapabilityUI();
    renderStage();
  }

  function resetZoom() {
    if (!canZoomStage()) return;
    if (isGalleryMode()) {
      applyZoom(null);
    } else if (state.zoom === null) {
      applyZoom(1);
    } else {
      applyZoom(null);
    }
  }

  function stepZoom(direction) {
    if (!canZoomStage()) return;
    let base;
    if (state.zoom !== null) {
      base = state.zoom;
    } else if (isGalleryMode()) {
      base = 1.0;
    } else {
      const wrapRect = imageWrap.getBoundingClientRect();
      const rect = previewImg.getBoundingClientRect();
      const boxWidth = rect.width > 0 ? rect.width : wrapRect.width;
      if (boxWidth > 0 && typeof state.renderedWidth === 'number' && state.renderedWidth > 0) {
        base = boxWidth / state.renderedWidth;
      } else if (typeof state.renderedHeight === 'number' && state.renderedHeight > 0) {
        base = Math.min(1, MAX_PREVIEW_IMAGE_HEIGHT_PX / state.renderedHeight);
      } else {
        base = 1.0;
      }
    }
    const next = direction > 0
      ? Math.floor(base / ZOOM_STEP + ZOOM_EPSILON) * ZOOM_STEP + ZOOM_STEP
      : Math.ceil(base / ZOOM_STEP - ZOOM_EPSILON) * ZOOM_STEP - ZOOM_STEP;
    applyZoom(Math.max(MIN_ZOOM, Math.min(MAX_ZOOM, next)));
  }

  zoomOutBtn.addEventListener('click', () => stepZoom(-1));
  zoomResetBtn.addEventListener('click', resetZoom);
  zoomInBtn.addEventListener('click', () => stepZoom(1));

  selectModeBtn.addEventListener('click', () => {
    setSelectMode(!state.selectMode);
    setStatus(state.selectMode ? 'Selection mode enabled. Drag on previews to select regions.' : 'Selection mode disabled.');
  });

  let wheelZoomDelta = 0, lastWheelZoomMs = 0;
  stageEl.addEventListener('wheel', (event) => {
    if (!event.ctrlKey && !event.metaKey) return;
    if (!canZoomStage()) return;
    event.preventDefault();
    if (event.deltaY === 0) return;
    const now = Date.now();
    const dy = event.deltaMode === 1
      ? event.deltaY * WHEEL_ZOOM_THRESHOLD_PX
      : (event.deltaMode === 2 ? event.deltaY * 100 : event.deltaY);
    if (now - lastWheelZoomMs > WHEEL_ZOOM_RESET_MS ||
        (wheelZoomDelta !== 0 && Math.sign(dy) !== Math.sign(wheelZoomDelta))) {
      wheelZoomDelta = 0;
    }
    lastWheelZoomMs = now;
    wheelZoomDelta += dy;
    if (Math.abs(wheelZoomDelta) >= WHEEL_ZOOM_THRESHOLD_PX) {
      stepZoom(wheelZoomDelta < 0 ? 1 : -1);
      wheelZoomDelta = 0;
    }
  }, {passive: false});

  window.addEventListener('keydown', (event) => {
    if (event.key === 'Escape') {
      if (cancelActiveDrag()) {
        event.preventDefault();
        return;
      }
      if (state.selectMode) {
        event.preventDefault();
        setSelectMode(false);
        setStatus('Selection mode disabled.');
        return;
      }
      if (state.selections.length > 0) {
        event.preventDefault();
        clearSelections({notifyHost: true});
        setStatus('Cleared selections.');
        return;
      }
      return;
    }
    if (event.altKey) return;
    const target = event.target;
    if (target && typeof target === 'object') {
      const tag = typeof target.tagName === 'string' ? target.tagName.toUpperCase() : '';
      if (tag === 'INPUT' || tag === 'TEXTAREA' || tag === 'SELECT' || target.isContentEditable) return;
    }
    if (!canZoomStage()) return;
    if (event.key === '+' || event.key === '=') {
      event.preventDefault();
      stepZoom(1);
    } else if (event.key === '-' || event.key === '_') {
      event.preventDefault();
      stepZoom(-1);
    } else if (event.key === '0') {
      event.preventDefault();
      resetZoom();
    }
  });

  syncBtn.addEventListener('click', async () => {
    clearSelections({notifyHost: true});
    if (state.root) state.loadedPreviewsForRoot = null;
    await rerenderPreview({sync: true});
    if (state.root && !state.rendering && state.loadedPreviewsForRoot !== normalizeFileRootUri(state.root)) {
      await maybeLoadPreviewList();
    }
  });

  diagBadge.addEventListener('click', () => {
    if (state.diagnostics.length === 0 && !state.compileError) return;
    state.diagnosticsExpanded = !state.diagnosticsExpanded;
    renderDiagnostics();
  });

  previewImg.addEventListener('load', reportSizeChanged);
  previewImg.addEventListener('error', () => {
    if (!state.imageBase64 || isGalleryMode()) return;
    imageWrap.hidden = true;
    stageMessage.hidden = false;
    stageMessage.className = 'stage-message error';
    stageMessage.textContent = 'Failed to decode widget preview image.';
    state.sizeReportingReady = true;
    reportSizeChanged();
  });

  pinNoteInput.addEventListener('input', syncSelectionActionButtons);
  pinNoteInput.addEventListener('change', syncSelectionActionButtons);
  pinNoteInput.addEventListener('keydown', (event) => {
    if (event.key !== 'Enter') return;
    event.preventDefault();
    if (!pinNoteInput.value.trim()) return;
    submitSelectionMessage();
  });

  pinClearBtn.addEventListener('click', () => {
    clearSelections({notifyHost: true});
    setStatus('Cleared selections.');
  });

  attachBtn.addEventListener('click', async () => {
    if (state.selections.length === 0 || !state.hostCapabilities?.updateModelContext || state.attaching || state.sending) return;
    const selectionsSnapshot = state.selections.map((s) => ({...s}));
    state.attaching = true;
    syncSelectionActionButtons();
    try {
      const savedOk = await saveSelectionsBestEffort(selectionsSnapshot);
      const contextBlocks = buildSelectionContextBlocks(selectionsSnapshot, savedOk);
      await sendRequest('ui/update-model-context', {content: contextBlocks});
      state.contextAttached = true;
      const rangeLabel = selectionsSnapshot.length === 1 ? '#1' : '#1..#' + selectionsSnapshot.length;
      if (state.hostCapabilities?.serverTools && !savedOk) {
        setStatus('Attached ' + rangeLabel + ' text only (failed to save selection resource).', true);
      } else {
        setStatus('Attached ' + rangeLabel + ' to chat');
      }
    } catch (err) {
      setStatus('Failed to attach context: ' + (err?.message || String(err)), true);
    } finally {
      state.attaching = false;
      syncSelectionActionButtons();
    }
  });

  async function submitSelectionMessage() {
    const userNote = pinNoteInput.value.trim();
    if (!userNote || state.selections.length === 0 || !state.hostCapabilities?.message || state.sending || state.attaching) return;
    const selectionsSnapshot = state.selections.map((s) => ({...s}));
    state.sending = true;
    syncSelectionActionButtons();
    try {
      const savedOk = await saveSelectionsBestEffort(selectionsSnapshot);
      if (state.hostCapabilities?.updateModelContext) {
        const contextBlocks = buildSelectionContextBlocks(selectionsSnapshot, savedOk);
        await sendRequest('ui/update-model-context', {content: contextBlocks});
        state.contextAttached = true;
      }
      const res = await sendRequest('ui/message', {
        role: 'user',
        content: [{type: 'text', text: userNote}],
      });
      if (!res?.isError) {
        state.selections = [];
        state.contextAttached = false;
        pinNoteInput.value = '';
        refreshSelectionUI();
        setStatus('Sent message to chat.');
      } else {
        setStatus('Host rejected message.', true);
      }
    } catch (err) {
      setStatus('Failed to send message: ' + (err?.message || String(err)), true);
    } finally {
      state.sending = false;
      syncSelectionActionButtons();
    }
  }
  askBtn.addEventListener('click', submitSelectionMessage);

  function isUnsupportedMethodError(err) {
    if (!err) return false;
    if (err.code === -32601) return true;
    const msg = typeof err.message === 'string' ? err.message : String(err);
    return /method not found|not supported|unsupported|unknown method/i.test(msg);
  }

  async function openLiveUrl() {
    const targetLiveUrl = state.livePreviewUrl || state.webPreviewUri;
    if (!targetLiveUrl) {
      setStatus('Live preview URL unavailable.', true);
      return;
    }
    try {
      const linkResult = await sendRequest('ui/open-link', {url: targetLiveUrl});
      if (!linkResult?.isError) {
        setStatus('Opened live preview in browser.');
        return;
      }
    } catch (_) {}
    setStatusWithUrl('Live preview: ', targetLiveUrl, false);
  }

  async function openLivePreview() {
    liveBtn.disabled = true;
    try {
      if (LIVE_PANE_RPC) {
        const paneUri = buildLivePaneUri(LIVE_PANE_RPC.uri);
        if (paneUri) {
          try {
            const result = await sendRequest(LIVE_PANE_RPC.method, {
              ...(LIVE_PANE_RPC.params || {}),
              uri: paneUri,
            });
            if (!result?.isError) {
              setStatus('Opened live 60fps preview.');
              return;
            }
          } catch (err) {
            if (!isUnsupportedMethodError(err)) {
              setStatus('Failed to open live preview: ' + (err?.message || String(err)), true);
              return;
            }
          }
        }
      }
      await openLiveUrl();
    } finally {
      updateCapabilityUI();
    }
  }
  liveBtn.addEventListener('click', openLivePreview);

  window.addEventListener('message', (event) => {
    if (window.parent && window.parent !== window && event.source && event.source !== window.parent) return;
    const msg = event.data;
    if (!msg || typeof msg !== 'object' || msg.jsonrpc !== '2.0') return;

    if (msg.id !== undefined && msg.id !== null && !msg.method) {
      const pending = pendingRequests.get(msg.id);
      if (!pending) return;
      pendingRequests.delete(msg.id);
      if (msg.error) {
        const err = new Error(msg.error.message || 'JSON-RPC error');
        err.code = msg.error.code;
        err.data = msg.error.data;
        pending.reject(err);
      } else {
        pending.resolve(msg.result);
      }
      return;
    }

    if (typeof msg.method !== 'string') return;
    if (msg.id !== undefined && msg.id !== null) {
      switch (msg.method) {
        case 'ping':
          sendResponse(msg.id, {});
          break;
        case 'ui/resource-teardown':
          clearInitialResultTimer();
          state.galleryLazyEpoch++;
          resizeObserver.disconnect();
          if (resizeRaf) {
            cancelAnimationFrame(resizeRaf);
            resizeRaf = 0;
          }
          sendResponse(msg.id, {});
          break;
        default:
          sendErrorResponse(msg.id, -32601, 'Method not found: ' + msg.method);
          break;
      }
      return;
    }

    switch (msg.method) {
      case 'ui/notifications/host-context-changed':
        applyHostContext(msg.params);
        break;
      case 'ui/notifications/tool-input':
        applyToolInput(msg.params);
        break;
      case 'ui/notifications/tool-result':
        applyToolResult(msg.params);
        break;
      case 'ui/notifications/tool-cancelled':
        clearInitialResultTimer();
        state.renderSeq++;
        state.galleryLazyEpoch++;
        state.sizeReportingReady = true;
        state.rendering = false;
        state.syncing = false;
        syncControlsFromState();
        renderStage();
        setStatus(msg.params?.reason ? 'Preview cancelled: ' + msg.params.reason : 'Preview cancelled.', true);
        break;
      default:
        break;
    }
  });

  async function init() {
    try {
      const result = await sendRequest('ui/initialize', {
        appInfo: {name: 'dart-mcp-widget-preview-viewer', version: '1.0.0'},
        appCapabilities: {},
        protocolVersion: PROTOCOL_VERSION,
      });
      state.hostCapabilities = (result && result.hostCapabilities) || {};
      if (result && result.hostContext) applyHostContext(result.hostContext);
      state.initialized = true;
      sendNotification('ui/notifications/initialized', {});
      updateCapabilityUI();
      setStatus(state.toolResultReceived ? statusText.textContent : 'Ready.');
      if (state.toolResultReceived || state.sizeReportingReady) {
        reportSizeChanged();
      } else {
        clearInitialResultTimer();
        initialResultTimer = setTimeout(() => {
          initialResultTimer = 0;
          if (!state.toolResultReceived) {
            state.sizeReportingReady = true;
            renderStage();
            reportSizeChanged();
          }
        }, INITIAL_RESULT_FALLBACK_MS);
      }
      maybeLoadPreviewList();
    } catch (err) {
      state.sizeReportingReady = true;
      renderStage();
      setStatus('Initialization failed: ' + (err?.message || String(err)), true);
      reportSizeChanged();
    }
  }

  let copyIdTimer = 0;
  function syncCopyIdUI() {
    const canCopy = !isGalleryMode() && Boolean(state.previewId && state.previewId !== ALL_PREVIEWS_ID);
    copyIdBtn.hidden = !canCopy;
    if (!canCopy) return;
    if (!copyIdTimer) {
      const shortName = state.previewId.split('::').pop() || state.previewId;
      copyIdBtn.textContent = shortName;
      copyIdBtn.title = 'Copy previewId: ' + state.previewId;
    }
  }

  let activeCurtainPointerId = null;
  function syncCompareUI() {
    const prevSrc = !isGalleryMode() &&
      state.previewId &&
      state.previewId !== ALL_PREVIEWS_ID &&
      state.previousPreviewId === state.previewId
      ? state.previousSrc
      : null;
    const hasPrev = Boolean(prevSrc && state.imageBase64);
    compareBtn.hidden = !hasPrev;
    if (!hasPrev) {
      state.compareMode = false;
    }
    const active = hasPrev && state.compareMode;
    compareBtn.classList.toggle('active', active);
    compareBtn.setAttribute('aria-pressed', active ? 'true' : 'false');
    stageCanvas.classList.toggle('compare-active', active);
    compareBar.hidden = !active;
    comparePaneBefore.hidden = !active;
    previewImgBefore.hidden = !active;
    compareLabelAfter.hidden = !active;
    compareCurtain.hidden = !active;
    if (active) {
      if (previewImgBefore.getAttribute('src') !== prevSrc) previewImgBefore.src = prevSrc;
      const afterW = state.lastCommittedWidth || 0, afterH = state.lastCommittedHeight || 0;
      const prevW = state.previousWidth || afterW, prevH = state.previousHeight || afterH;
      const compW = Math.max(afterW, prevW), compH = Math.max(afterH, prevH);
      if (compW > 0 && compH > 0) {
        const dims = applyImageWrapDimensions(compW, compH);
        if (dims && state.zoom === null) {
          stageCanvas.style.height = 'auto';
          stageCanvas.style.aspectRatio = dims.w + ' / ' + dims.h;
        } else {
          stageCanvas.style.removeProperty('height');
          stageCanvas.style.removeProperty('aspect-ratio');
        }
        previewImgBefore.style.width = (prevW / compW) * 100 + '%';
        previewImgBefore.style.height = (prevH / compH) * 100 + '%';
        const afterWidthPct = (afterW / compW) * 100 + '%';
        const afterHeightPct = (afterH / compH) * 100 + '%';
        previewImg.style.width = afterWidthPct;
        previewImg.style.height = afterHeightPct;
        previewImg.style.maxWidth = 'none';
        previewImg.style.maxHeight = 'none';
        previewImg.style.removeProperty('aspect-ratio');
        selectionLayer.style.right = 'auto';
        selectionLayer.style.bottom = 'auto';
        selectionLayer.style.width = afterWidthPct;
        selectionLayer.style.height = afterHeightPct;
      }
      const pct = Math.round(Math.max(0, Math.min(100, state.comparePercent)) * 100) / 100;
      const rightInset = Math.round((100 - pct) * 100) / 100;
      comparePaneBefore.style.clipPath = 'inset(0 ' + rightInset + '% 0 0)';
      comparePaneAfter.style.clipPath = 'inset(0 0 0 ' + pct + '%)';
      compareCurtain.style.left = pct + '%';
      compareSlider.value = String(pct);
    } else {
      activeCurtainPointerId = null;
      stageCanvas.style.removeProperty('height');
      stageCanvas.style.removeProperty('aspect-ratio');
      comparePaneBefore.style.removeProperty('clip-path');
      comparePaneAfter.style.removeProperty('clip-path');
      previewImgBefore.removeAttribute('src');
      previewImgBefore.style.removeProperty('width');
      previewImgBefore.style.removeProperty('height');
      selectionLayer.style.removeProperty('right');
      selectionLayer.style.removeProperty('bottom');
      selectionLayer.style.removeProperty('width');
      selectionLayer.style.removeProperty('height');
      if (!isGalleryMode() && state.imageBase64) {
        applyPreviewImageDimensions(state.renderedWidth, state.renderedHeight);
      }
    }
  }

  function setComparePercentFromClientX(clientX) {
    const rect = stageCanvas.getBoundingClientRect();
    if (rect.width <= 0) return;
    state.comparePercent = ((clientX - rect.left) / rect.width) * 100;
    syncCompareUI();
  }

  compareCurtain.addEventListener('pointerdown', (ev) => {
    if (!state.compareMode || ev.button !== 0) return;
    ev.preventDefault();
    ev.stopPropagation();
    activeCurtainPointerId = ev.pointerId;
    setComparePercentFromClientX(ev.clientX);
  });
  compareCurtain.addEventListener('mousedown', (ev) => ev.stopPropagation());
  compareCurtain.addEventListener('click', (ev) => {
    ev.preventDefault();
    ev.stopPropagation();
  });
  window.addEventListener('pointermove', (ev) => {
    if (activeCurtainPointerId === null || ev.pointerId !== activeCurtainPointerId) return;
    if (ev.buttons === 0) {
      endCurtainDrag(ev);
      return;
    }
    setComparePercentFromClientX(ev.clientX);
  });
  function endCurtainDrag(ev) {
    if (activeCurtainPointerId === null || ev.pointerId !== activeCurtainPointerId) return;
    activeCurtainPointerId = null;
    suppressNextStageClick = true;
    setTimeout(() => { suppressNextStageClick = false; }, 0);
  }
  window.addEventListener('pointerup', endCurtainDrag);
  window.addEventListener('pointercancel', endCurtainDrag);

  copyIdBtn.addEventListener('click', () => {
    if (!state.previewId || state.previewId === ALL_PREVIEWS_ID) return;
    navigator.clipboard?.writeText(state.previewId).catch(() => {});
    clearTimeout(copyIdTimer);
    copyIdBtn.textContent = 'Copied!';
    copyIdTimer = setTimeout(() => {
      copyIdTimer = 0;
      syncCopyIdUI();
    }, 1200);
  });

  compareBtn.addEventListener('click', () => {
    state.compareMode = !state.compareMode;
    syncCompareUI();
    reportSizeChanged();
  });

  compareSlider.addEventListener('input', () => {
    state.comparePercent = Number(compareSlider.value);
    syncCompareUI();
  });

  syncZoomUI();
  syncSelectModeUI();
  syncCopyIdUI();
  syncCompareUI();
  updateCapabilityUI();
  init();
})();
</script>
</body>
</html>
''';
