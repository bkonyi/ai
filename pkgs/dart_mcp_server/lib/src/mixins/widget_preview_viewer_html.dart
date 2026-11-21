// Copyright (c) 2026, the Dart project authors.  Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.

import 'dart:convert';

import 'widget_preview_viewer_script.dart';
import 'widget_preview_viewer_selection_script.dart';
import 'widget_preview_viewer_styles.dart';

/// Builds the self-contained SEP-1865 MCP App HTML document for
/// `ui://widget-preview/viewer.html`.
String buildWidgetPreviewViewerHtml({
  Map<String, Object?>? livePreviewPaneRpc,
}) {
  final encodedConfig = livePreviewPaneRpc == null
      ? 'null'
      : jsonEncode(livePreviewPaneRpc).replaceAll('</', r'<\/');
  return widgetPreviewViewerHeadStyles +
      _widgetPreviewViewerBodyPrefix +
      encodedConfig +
      _widgetPreviewViewerBodyAndCoreScript +
      widgetPreviewViewerSelectionScript +
      widgetPreviewViewerScriptTail;
}

const _widgetPreviewViewerBodyPrefix = r'''
<body>
<div id="app-root">
  <div class="header-bar">
    <div class="header-left">
      <select id="preview-select" aria-label="Select widget preview" disabled>
        <option value="">Loading previews...</option>
      </select>
      <button id="all-previews-btn" type="button" hidden>All Previews</button>
      <button id="copy-id-btn" class="ctrl-btn copy-id-btn" type="button" hidden title="Copy canonical previewId">Copy ID</button>
    </div>
    <div class="header-right">
      <button id="diag-badge" class="badge badge-clean" type="button" hidden></button>
      <button id="live-btn" class="btn-primary" type="button" disabled>Interact Live (60fps)</button>
    </div>
  </div>
  <div class="controls-bar">
    <div class="control-group" role="group" aria-label="Theme brightness">
      <div class="segmented">
        <button id="theme-light" type="button" data-brightness="light" aria-pressed="false">Light</button>
        <button id="theme-dark" type="button" data-brightness="dark" aria-pressed="false">Dark</button>
      </div>
    </div>
    <div class="control-group">
      <span class="control-label">Viewport</span>
      <select id="viewport-select" aria-label="Viewport preset">
        <option value="default">Default</option>
        <option value="375x667">Mobile 375&times;667</option>
        <option value="768x1024">Tablet 768&times;1024</option>
        <option value="1280x800">Desktop 1280&times;800</option>
        <option value="custom">Custom</option>
      </select>
      <input id="width-input" type="number" min="1" step="1" placeholder="W" aria-label="Custom width">
      <span class="dim-sep">&times;</span>
      <input id="height-input" type="number" min="1" step="1" placeholder="H" aria-label="Custom height">
    </div>
    <div class="control-group">
      <span class="control-label">Text Scale</span>
      <select id="text-scale-select" aria-label="Text scale">
        <option value="1">1x</option>
        <option value="1.3">1.3x</option>
        <option value="1.6">1.6x</option>
        <option value="2">2x</option>
      </select>
    </div>
    <div class="control-group" role="group" aria-label="Zoom">
      <span class="control-label">Zoom</span>
      <div class="segmented">
        <button id="zoom-out-btn" type="button" title="Zoom out (-)" aria-label="Zoom out">-</button>
        <button id="zoom-reset-btn" type="button" title="Reset zoom (0)" aria-label="Reset zoom">Fit</button>
        <button id="zoom-in-btn" type="button" title="Zoom in (+)" aria-label="Zoom in">+</button>
      </div>
    </div>
    <button id="select-mode-btn" class="ctrl-btn" type="button" aria-pressed="false" title="Select regions in previews (or hold Shift + drag)">Select</button>
    <button id="compare-btn" class="ctrl-btn" type="button" hidden aria-pressed="false" title="Compare previous and current render">Before/After</button>
    <button id="sync-btn" type="button">Sync Reload</button>
  </div>
  <div id="diag-drawer" class="diag-drawer" hidden></div>
  <div id="stage" class="stage">
    <div id="loading-badge" class="loading-badge" hidden>Rendering...</div>
    <div id="stage-message" class="stage-message" hidden>Waiting for widget preview result...</div>
    <div id="gallery-root" class="gallery-root" hidden></div>
    <div id="image-wrap" hidden>
      <div id="stage-canvas" class="stage-canvas">
        <div id="compare-pane-before" class="compare-pane compare-pane-before" hidden>
          <img id="preview-img-before" class="preview-img-before" alt="Previous widget preview" draggable="false" hidden>
          <span id="compare-label-before" class="compare-corner-label compare-label-before">Before</span>
        </div>
        <div id="compare-pane-after" class="compare-pane compare-pane-after">
          <img id="preview-img" alt="Rendered widget preview" draggable="false">
          <span id="compare-label-after" class="compare-corner-label compare-label-after" hidden>After</span>
        </div>
        <div id="compare-curtain" class="compare-curtain" aria-hidden="true" hidden>
          <div class="compare-handle">
            <svg width="12" height="12" viewBox="0 0 12 12"><path d="M4.2 3L1.5 6l2.7 3M7.8 3l2.7 3-2.7 3" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round"/></svg>
          </div>
        </div>
        <div id="selection-layer" class="selection-layer"></div>
        <div id="marquee-box" class="marquee-box" hidden></div>
      </div>
    </div>
  </div>
  <div id="compare-bar" class="compare-bar" hidden>
    <span class="control-label">Before</span>
    <input id="compare-slider" type="range" min="0" max="100" value="50" aria-label="Before and after split">
    <span class="control-label">After</span>
  </div>
  <div id="pin-bar" class="pin-bar" hidden>
    <div id="pin-chips" class="pin-chips"></div>
    <button id="pin-clear" type="button" title="Clear selections">Clear</button>
    <input id="pin-note" type="text" placeholder="Describe change for selected regions..." aria-label="Annotation note">
    <button id="attach-btn" type="button" hidden>Attach to Chat</button>
    <button id="ask-btn" class="btn-primary" type="button" hidden disabled>Send</button>
  </div>
  <div class="status-bar">
    <span id="status-text" class="status-text">Initializing...</span>
    <span id="meta-text" class="meta-text"></span>
  </div>
</div>

<script>
(() => {
  'use strict';

  const LIVE_PANE_RPC = ''';

const _widgetPreviewViewerBodyAndCoreScript =
    r''';

  const PROTOCOL_VERSION = '2026-01-26', ALL_PREVIEWS_ID = '*';
  const MAX_INLINE_HEIGHT_PX = 680, MAX_PREVIEW_IMAGE_HEIGHT_PX = 382, INITIAL_RESULT_FALLBACK_MS = 120;
  const MIN_ZOOM = 0.25, MAX_ZOOM = 4.0, ZOOM_STEP = 0.25, ZOOM_EPSILON = 1e-6;
  const WHEEL_ZOOM_THRESHOLD_PX = 36, WHEEL_ZOOM_RESET_MS = 250;'''
    '\n  const GALLERY_BASE_COL_MIN_PX = $galleryBaseColMinPx, '
    'GALLERY_MIN_COL_MIN_PX = $galleryMinColMinPx;'
    '\n  const GALLERY_BASE_THUMB_MAX_H_PX = $galleryBaseThumbMaxHeightPx, '
    'GALLERY_MIN_THUMB_MAX_H_PX = $galleryMinThumbMaxHeightPx;'
    '\n  const GALLERY_BASE_THUMB_MIN_H_PX = $galleryBaseThumbMinHeightPx, '
    'GALLERY_MIN_THUMB_MIN_H_PX = $galleryMinThumbMinHeightPx;'
    r'''
  const VIEWPORT_PRESETS = {'375x667': {width: 375, height: 667}, '768x1024': {width: 768, height: 1024}, '1280x800': {width: 1280, height: 800}};

  const el = (id) => document.getElementById(id);
  const appRoot = el('app-root'), previewSelect = el('preview-select'), allPreviewsBtn = el('all-previews-btn'), copyIdBtn = el('copy-id-btn');
  const diagBadge = el('diag-badge'), liveBtn = el('live-btn');
  const themeLightBtn = el('theme-light'), themeDarkBtn = el('theme-dark');
  const viewportSelect = el('viewport-select'), widthInput = el('width-input'), heightInput = el('height-input');
  const textScaleSelect = el('text-scale-select'), selectModeBtn = el('select-mode-btn'), compareBtn = el('compare-btn'), syncBtn = el('sync-btn');
  const diagDrawer = el('diag-drawer');
  const zoomOutBtn = el('zoom-out-btn'), zoomResetBtn = el('zoom-reset-btn'), zoomInBtn = el('zoom-in-btn');
  const stageEl = el('stage'), loadingBadge = el('loading-badge'), stageMessage = el('stage-message');
  const galleryRoot = el('gallery-root'), imageWrap = el('image-wrap'), stageCanvas = el('stage-canvas');
  const comparePaneBefore = el('compare-pane-before'), comparePaneAfter = el('compare-pane-after'), compareLabelAfter = el('compare-label-after');
  const previewImgBefore = el('preview-img-before'), previewImg = el('preview-img'), compareCurtain = el('compare-curtain');
  const compareBar = el('compare-bar'), compareSlider = el('compare-slider');
  const selectionLayer = el('selection-layer'), marqueeBox = el('marquee-box');
  const pinBar = el('pin-bar'), pinChips = el('pin-chips'), pinClearBtn = el('pin-clear');
  const pinNoteInput = el('pin-note'), attachBtn = el('attach-btn'), askBtn = el('ask-btn');
  const statusText = el('status-text'), metaText = el('meta-text');

  const state = {
    initialized: false, hostCapabilities: {}, hostContext: {},
    root: null, projectPath: null, previewId: null, previewName: null, previews: [], loadedPreviewsForRoot: null,
    width: null, height: null, devicePixelRatio: null, brightness: null, textScaleFactor: null, zoom: null,
    renderedWidth: null, renderedHeight: null, pixelRatio: 1, imageBase64: null,
    hasErrors: false, diagnostics: [], compileError: null, diagnosticsExpanded: false,
    webPreviewUri: null, livePreviewUrl: null,
    selections: [], selectMode: false, contextAttached: false, attaching: false, sending: false,
    gallerySnapshot: null, renderedGallerySnapshotId: 0, galleryLazyEpoch: 0,
    renderSeq: 0, rendering: false, syncing: false, toolResultReceived: false, sizeReportingReady: false,
    imageDecodeSeq: 0, imageDecodePending: false, pendingSrc: null,
    lastCommittedSrc: null, lastCommittedPreviewId: null, lastCommittedWidth: null, lastCommittedHeight: null,
    previousPreviewId: null, previousSrc: null, previousWidth: null, previousHeight: null,
    compareMode: false, comparePercent: 50,
  };

  let nextRequestId = 1, nextGallerySnapshotId = 1, lastReportedWidth = 0, lastReportedHeight = 0, resizeRaf = 0, initialResultTimer = 0;
  const pendingRequests = new Map();

  function clearInitialResultTimer() {
    if (!initialResultTimer) return;
    clearTimeout(initialResultTimer);
    initialResultTimer = 0;
  }

  function postToParent(payload) {
    if (window.parent && typeof window.parent.postMessage === 'function') window.parent.postMessage(payload, '*');
  }

  function sendNotification(method, params) {
    postToParent({jsonrpc: '2.0', method, params: params ?? {}});
  }

  function sendRequest(method, params) {
    const id = nextRequestId++;
    return new Promise((resolve, reject) => {
      pendingRequests.set(id, {resolve, reject});
      postToParent({jsonrpc: '2.0', id, method, params: params ?? {}});
    });
  }

  const sendResponse = (id, result) => postToParent({jsonrpc: '2.0', id, result});
  const sendErrorResponse = (id, code, message) => postToParent({jsonrpc: '2.0', id, error: {code, message}});
  const isGalleryMode = () => state.previewId === ALL_PREVIEWS_ID;

  function setStatus(message, isError = false) {
    statusText.textContent = message;
    statusText.classList.toggle('error', Boolean(isError));
  }

  function setStatusWithUrl(prefix, url, isError = false) {
    statusText.textContent = '';
    statusText.classList.toggle('error', Boolean(isError));
    if (typeof url !== 'string' || !/^https?:/i.test(url)) {
      statusText.textContent = (prefix || '') + (url || '');
      return;
    }
    statusText.appendChild(document.createTextNode(prefix));
    const link = document.createElement('a');
    link.className = 'status-link';
    link.href = url;
    link.target = '_blank';
    link.rel = 'noopener noreferrer';
    link.textContent = url;
    statusText.appendChild(link);
  }

  function currentOverrideKey() {
    return [normalizeFileRootUri(state.root) || '', state.width ?? '', state.height ?? '', state.devicePixelRatio ?? '', state.brightness || '', state.textScaleFactor ?? ''].join('|');
  }

  function shortPreviewLabel(item) {
    if (!item || typeof item !== 'object') return '';
    const id = typeof item.previewId === 'string' && item.previewId ? item.previewId : (typeof item.id === 'string' ? item.id : '');
    const shortId = id.includes('::') ? id.split('::')[1] : id;
    return typeof item.name === 'string' && item.name ? item.name : (shortId || 'Preview');
  }

  function getTotalPreviewCount() {
    return Math.max(Array.isArray(state.previews) ? state.previews.length : 0, state.gallerySnapshot ? state.gallerySnapshot.totalCount : 0);
  }

  function reportSizeChanged() {
    if (!state.initialized || !state.sizeReportingReady || state.imageDecodePending || resizeRaf) return;
    resizeRaf = requestAnimationFrame(() => {
      resizeRaf = 0;
      if (!state.initialized || !state.sizeReportingReady || state.imageDecodePending) return;
      const rect = appRoot.getBoundingClientRect();
      const width = Math.ceil(window.innerWidth || rect.width);
      const height = Math.min(Math.ceil(rect.height), MAX_INLINE_HEIGHT_PX);
      if (height <= 0) return;
      if (width !== lastReportedWidth || height !== lastReportedHeight) {
        lastReportedWidth = width;
        lastReportedHeight = height;
        sendNotification('ui/notifications/size-changed', {width, height});
      }
    });
  }

  const resizeObserver = new ResizeObserver(reportSizeChanged);
  resizeObserver.observe(appRoot);

  function applyHostContext(ctx) {
    if (!ctx || typeof ctx !== 'object') return;
    state.hostContext = {...state.hostContext, ...ctx};
    if (ctx.theme === 'dark' || ctx.theme === 'light') {
      document.documentElement.dataset.theme = ctx.theme;
      document.documentElement.style.colorScheme = ctx.theme;
    }
    const vars = ctx.styles && ctx.styles.variables;
    if (vars && typeof vars === 'object') {
      for (const [key, value] of Object.entries(vars)) {
        if (typeof value === 'string' && value.length > 0 && key.startsWith('--')) {
          document.documentElement.style.setProperty(key, value);
        }
      }
    }
    const fonts = ctx.styles && ctx.styles.css && ctx.styles.css.fonts;
    if (typeof fonts === 'string' && fonts.trim().length > 0) {
      let fontStyle = el('host-fonts-style');
      if (!fontStyle) {
        fontStyle = document.createElement('style');
        fontStyle.id = 'host-fonts-style';
        document.head.appendChild(fontStyle);
      }
      fontStyle.textContent = fonts;
    }
    reportSizeChanged();
  }

  const hasNonDefaultZoom = () => state.zoom !== null && Math.abs(state.zoom - 1) > ZOOM_EPSILON;

  function canZoomStage() {
    return isGalleryMode()
      ? Boolean(state.gallerySnapshot && state.gallerySnapshot.items.length > 0)
      : Boolean(state.imageBase64);
  }

  function syncZoomUI() {
    const gallery = isGalleryMode();
    if (state.zoom !== null) {
      zoomResetBtn.textContent = Math.round(state.zoom * 100) + '%';
      zoomResetBtn.classList.toggle('active', gallery ? hasNonDefaultZoom() : true);
      zoomResetBtn.title = 'Reset zoom (0)';
    } else {
      zoomResetBtn.textContent = gallery ? '100%' : 'Fit';
      zoomResetBtn.classList.remove('active');
      zoomResetBtn.title = gallery ? 'Reset zoom (0)' : 'Actual size 100% (0)';
    }
  }

  function applyGalleryZoomStyles() {
    const z = state.zoom ?? 1;
    galleryRoot.style.setProperty(
      '--wp-gallery-col-min',
      'min(100%, ' + Math.max(GALLERY_MIN_COL_MIN_PX, Math.round(GALLERY_BASE_COL_MIN_PX * z)) + 'px)',
    );
    galleryRoot.style.setProperty(
      '--wp-gallery-thumb-max-h',
      Math.max(GALLERY_MIN_THUMB_MAX_H_PX, Math.round(GALLERY_BASE_THUMB_MAX_H_PX * z)) + 'px',
    );
    galleryRoot.style.setProperty(
      '--wp-gallery-thumb-min-h',
      Math.max(GALLERY_MIN_THUMB_MIN_H_PX, Math.round(GALLERY_BASE_THUMB_MIN_H_PX * z)) + 'px',
    );
  }

  function updateCapabilityUI() {
    const caps = state.hostCapabilities || {};
    attachBtn.hidden = !caps.updateModelContext;
    askBtn.hidden = !caps.message;
    syncSelectionActionButtons();
    const canCallTools = Boolean(caps.serverTools);
    const hasTarget = Boolean(state.root && state.previewId);
    const totalPreviews = getTotalPreviewCount();
    const canRestoreGallery = Boolean(state.gallerySnapshot && state.gallerySnapshot.overrideKey === currentOverrideKey());
    const zoomAvailable = canZoomStage();
    previewSelect.disabled = (!canCallTools && !canRestoreGallery) || (totalPreviews === 0 && !state.previewId);
    allPreviewsBtn.hidden = !(state.previewId && !isGalleryMode() && totalPreviews > 1);
    allPreviewsBtn.disabled = !canCallTools && !canRestoreGallery;
    themeLightBtn.disabled = !canCallTools || !hasTarget;
    themeDarkBtn.disabled = !canCallTools || !hasTarget;
    viewportSelect.disabled = !canCallTools || !hasTarget;
    widthInput.disabled = !canCallTools || !hasTarget;
    heightInput.disabled = !canCallTools || !hasTarget;
    textScaleSelect.disabled = !canCallTools || !hasTarget;
    zoomOutBtn.disabled = !zoomAvailable || (state.zoom !== null && state.zoom <= MIN_ZOOM + ZOOM_EPSILON);
    zoomResetBtn.disabled = !zoomAvailable;
    zoomInBtn.disabled = !zoomAvailable || (state.zoom !== null && state.zoom >= MAX_ZOOM - ZOOM_EPSILON);
    syncBtn.disabled = !canCallTools || !hasTarget || state.rendering;
    liveBtn.disabled = !(state.livePreviewUrl || state.webPreviewUri || (LIVE_PANE_RPC && state.root));
  }

  function parsePositiveNumber(raw) {
    if (raw === null || raw === undefined || raw === '') return null;
    const n = Number(raw);
    return Number.isFinite(n) && n > 0 ? n : null;
  }

  function syncControlsFromState() {
    themeLightBtn.classList.toggle('active', state.brightness === 'light');
    themeLightBtn.setAttribute('aria-pressed', String(state.brightness === 'light'));
    themeDarkBtn.classList.toggle('active', state.brightness === 'dark');
    themeDarkBtn.setAttribute('aria-pressed', String(state.brightness === 'dark'));

    widthInput.value = state.width !== null ? String(state.width) : '';
    heightInput.value = state.height !== null ? String(state.height) : '';
    widthInput.placeholder = !isGalleryMode() && state.renderedWidth !== null ? String(Math.round(state.renderedWidth)) : 'W';
    heightInput.placeholder = !isGalleryMode() && state.renderedHeight !== null ? String(Math.round(state.renderedHeight)) : 'H';

    if (state.width === null && state.height === null) {
      viewportSelect.value = 'default';
    } else {
      const presetKey = state.width + 'x' + state.height;
      viewportSelect.value = Object.prototype.hasOwnProperty.call(VIEWPORT_PRESETS, presetKey) ? presetKey : 'custom';
    }

    const scaleValue = state.textScaleFactor !== null ? String(state.textScaleFactor) : '1';
    if (!Array.from(textScaleSelect.options).some((opt) => opt.value === scaleValue) && state.textScaleFactor !== null) {
      const extra = document.createElement('option');
      extra.value = scaleValue;
      extra.textContent = scaleValue + 'x';
      textScaleSelect.appendChild(extra);
    }
    textScaleSelect.value = scaleValue;

    syncZoomUI();
    syncSelectModeUI();
    renderPreviewDropdownOptions();
    updateCapabilityUI();
  }

  function renderPreviewDropdownOptions() {
    const prevValue = state.previewId || '';
    previewSelect.textContent = '';

    const entries = Array.isArray(state.previews) ? [...state.previews] : [];
    if (prevValue && prevValue !== ALL_PREVIEWS_ID && !entries.some((item) => item && item.id === prevValue)) {
      entries.unshift({id: prevValue, name: state.previewName || prevValue});
    }
    if (entries.length === 0 && prevValue !== ALL_PREVIEWS_ID) {
      const placeholder = document.createElement('option');
      placeholder.value = '';
      placeholder.textContent = state.root ? 'No previews found' : 'Waiting for preview...';
      previewSelect.appendChild(placeholder);
      return;
    }

    const totalCount = Math.max(entries.length, state.gallerySnapshot ? state.gallerySnapshot.totalCount : 0);
    const allOption = document.createElement('option');
    allOption.value = ALL_PREVIEWS_ID;
    allOption.textContent = totalCount > 0 || state.toolResultReceived ? 'All Previews (' + totalCount + ')' : 'All Previews';
    previewSelect.appendChild(allOption);

    for (const item of entries) {
      if (!item || typeof item.id !== 'string' || item.id === ALL_PREVIEWS_ID) continue;
      const option = document.createElement('option');
      option.value = item.id;
      const shortId = item.id.includes('::') ? item.id.split('::')[1] : item.id;
      option.textContent = item.name && item.name !== shortId ? item.name + ' (' + shortId + ')' : (item.name || shortId);
      if (item.hasError) option.textContent += ' [error]';
      previewSelect.appendChild(option);
    }
    if (prevValue) previewSelect.value = prevValue;
  }

  function appendChip(parent, className, text) {
    const chip = document.createElement('span');
    chip.className = className;
    chip.textContent = text;
    parent.appendChild(chip);
  }

  function renderDiagnostics() {
    const count = state.diagnostics.length;
    const gallerySnap = isGalleryMode() ? state.gallerySnapshot : null;
    const galleryErrCount = gallerySnap ? gallerySnap.errorCount : 0;
    const hasIssues = state.hasErrors || count > 0 || galleryErrCount > 0 || Boolean(state.compileError);

    if (!state.toolResultReceived && !hasIssues && state.renderedWidth === null && !gallerySnap) {
      diagBadge.hidden = true;
      diagDrawer.hidden = true;
      return;
    }

    diagBadge.hidden = false;
    diagBadge.classList.toggle('badge-error', hasIssues);
    diagBadge.classList.toggle('badge-clean', !hasIssues);

    const arrow = state.diagnosticsExpanded ? ' \u25b4' : ' \u25be';
    if (state.compileError && count === 0) {
      diagBadge.textContent = 'Compile Error' + arrow;
    } else if (isGalleryMode() && gallerySnap) {
      diagBadge.textContent = hasIssues
        ? galleryErrCount + ' / ' + gallerySnap.totalCount + (galleryErrCount === 1 ? ' Issue' : ' Issues') + arrow
        : 'All Clean (' + gallerySnap.totalCount + ')';
    } else if (hasIssues) {
      diagBadge.textContent = (count > 0 ? count + (count === 1 ? ' Issue' : ' Issues') : 'Error') + arrow;
    } else {
      const dims = state.renderedWidth !== null && state.renderedHeight !== null
        ? ' (' + Math.round(state.renderedWidth) + '\u00d7' + Math.round(state.renderedHeight) + ')'
        : '';
      diagBadge.textContent = 'Clean' + dims;
    }

    diagDrawer.textContent = '';
    const showDrawer = state.diagnosticsExpanded && (count > 0 || Boolean(state.compileError));
    diagDrawer.hidden = !showDrawer;
    if (showDrawer) {
      for (const diag of state.diagnostics) {
        if (!diag || typeof diag !== 'object') continue;
        const card = document.createElement('div');
        card.className = 'diag-item';
        const header = document.createElement('div');
        header.className = 'diag-item-header';
        if (typeof diag._previewLabel === 'string' && diag._previewLabel) appendChip(header, 'diag-meta-chip', diag._previewLabel);
        appendChip(header, 'diag-pill', (diag.phase || 'unknown') + ' / ' + (diag.kind || 'error'));
        if (typeof diag.targetType === 'string' && diag.targetType) appendChip(header, 'diag-meta-chip', diag.targetType);
        if (typeof diag.overflowPixels === 'number') appendChip(header, 'diag-meta-chip', diag.overflowPixels + 'px');
        if (typeof diag.overflowSide === 'string' && diag.overflowSide) appendChip(header, 'diag-meta-chip', 'side: ' + diag.overflowSide);
        if (typeof diag.overflowAxis === 'string' && diag.overflowAxis) appendChip(header, 'diag-meta-chip', diag.overflowAxis);
        card.appendChild(header);
        const summary = document.createElement('div');
        summary.className = 'diag-summary';
        summary.textContent = typeof diag.summary === 'string' && diag.summary ? diag.summary : JSON.stringify(diag);
        card.appendChild(summary);
        diagDrawer.appendChild(card);
      }
      if (state.compileError && count === 0) {
        const pre = document.createElement('pre');
        pre.className = 'compile-error';
        pre.textContent = state.compileError;
        diagDrawer.appendChild(pre);
      }
    }
    reportSizeChanged();
  }

  function applyImageWrapDimensions(width, height) {
    if (typeof width === 'number' && width > 0 && typeof height === 'number' && height > 0) {
      const w = Math.round(width), h = Math.round(height);
      imageWrap.style.aspectRatio = w + ' / ' + h;
      if (state.zoom !== null) {
        imageWrap.style.width = Math.max(1, Math.round(w * state.zoom)) + 'px';
        imageWrap.style.height = Math.max(1, Math.round(h * state.zoom)) + 'px';
      } else {
        const fittedW = Math.max(1, Math.round(w * Math.min(1, MAX_PREVIEW_IMAGE_HEIGHT_PX / h)));
        imageWrap.style.width = 'min(100%, ' + fittedW + 'px)';
        imageWrap.style.removeProperty('height');
      }
      return {w, h};
    }
    imageWrap.style.removeProperty('width');
    imageWrap.style.removeProperty('height');
    imageWrap.style.removeProperty('aspect-ratio');
    return null;
  }

  function applyPreviewImageDimensions(width, height) {
    const dims = applyImageWrapDimensions(width, height);
    if (dims) {
      previewImg.width = dims.w;
      previewImg.height = dims.h;
      previewImg.style.aspectRatio = dims.w + ' / ' + dims.h;
      if (state.zoom !== null) {
        previewImg.style.width = '100%';
        previewImg.style.height = '100%';
        previewImg.style.maxWidth = 'none';
        previewImg.style.maxHeight = 'none';
      } else {
        previewImg.style.removeProperty('width');
        previewImg.style.removeProperty('height');
        previewImg.style.removeProperty('max-width');
        previewImg.style.removeProperty('max-height');
      }
    } else {
      previewImg.removeAttribute('width');
      previewImg.removeAttribute('height');
      previewImg.style.removeProperty('aspect-ratio');
      previewImg.style.removeProperty('width');
      previewImg.style.removeProperty('height');
      previewImg.style.removeProperty('max-width');
      previewImg.style.removeProperty('max-height');
    }
  }

  async function swapPreviewImage(nextSrc) {
    const seq = ++state.imageDecodeSeq;
    state.imageDecodePending = true;
    state.pendingSrc = nextSrc;
    if (!state.lastCommittedSrc) applyPreviewImageDimensions(state.renderedWidth, state.renderedHeight);
    const img = new Image();
    img.src = nextSrc;
    if (typeof img.decode === 'function') await img.decode().catch(() => {});
    if (seq !== state.imageDecodeSeq) return;
    state.imageDecodePending = false;
    state.pendingSrc = null;
    if (!state.imageBase64 || isGalleryMode()) return;
    const dpr = state.pixelRatio > 0 ? state.pixelRatio : 1;
    const nextW = typeof state.renderedWidth === 'number' && state.renderedWidth > 0
      ? state.renderedWidth
      : (img.naturalWidth > 0 ? img.naturalWidth / dpr : null);
    const nextH = typeof state.renderedHeight === 'number' && state.renderedHeight > 0
      ? state.renderedHeight
      : (img.naturalHeight > 0 ? img.naturalHeight / dpr : null);
    if (state.lastCommittedSrc &&
        state.lastCommittedSrc !== nextSrc &&
        state.lastCommittedPreviewId === state.previewId &&
        state.previewId &&
        state.previewId !== ALL_PREVIEWS_ID) {
      state.previousPreviewId = state.previewId;
      state.previousSrc = state.lastCommittedSrc;
      state.previousWidth = state.lastCommittedWidth;
      state.previousHeight = state.lastCommittedHeight;
    } else if (state.previousPreviewId !== state.previewId) {
      state.previousPreviewId = null;
      state.previousSrc = null;
      state.previousWidth = null;
      state.previousHeight = null;
    }
    applyPreviewImageDimensions(state.renderedWidth, state.renderedHeight);
    previewImg.src = nextSrc;
    state.lastCommittedSrc = nextSrc;
    state.lastCommittedPreviewId = state.previewId;
    state.lastCommittedWidth = nextW;
    state.lastCommittedHeight = nextH;
    syncCompareUI();
    renderSelectionOverlaysForTarget(selectionLayer, state.previewId);
    state.sizeReportingReady = true;
    reportSizeChanged();
  }

  function applyThumbAspectRatio(thumbWrap, item) {
    const w = typeof item.renderedWidth === 'number' && item.renderedWidth > 0 ? item.renderedWidth
      : (typeof item.width === 'number' && item.width > 0 ? item.width : null);
    const h = typeof item.renderedHeight === 'number' && item.renderedHeight > 0 ? item.renderedHeight
      : (typeof item.height === 'number' && item.height > 0 ? item.height : null);
    thumbWrap.style.aspectRatio = w && h ? Math.max(1, Math.round(w)) + ' / ' + Math.max(1, Math.round(h)) : '16 / 10';
  }

  function populateThumbElement(thumbWrap, item, predecodedSrc) {
    thumbWrap.textContent = '';
    applyThumbAspectRatio(thumbWrap, item);
    if (predecodedSrc) {
      const itemId = item.previewId || item.id || '';
      const cardCanvas = document.createElement('div');
      cardCanvas.className = 'gallery-stage-canvas';
      cardCanvas.dataset.previewId = itemId;

      const img = document.createElement('img');
      img.className = 'gallery-thumb-img';
      img.draggable = false;
      img.alt = shortPreviewLabel(item);
      if (typeof item.renderedWidth === 'number' && item.renderedWidth > 0 &&
          typeof item.renderedHeight === 'number' && item.renderedHeight > 0) {
        img.width = Math.round(item.renderedWidth);
        img.height = Math.round(item.renderedHeight);
      }
      img.src = predecodedSrc;

      const layer = document.createElement('div');
      layer.className = 'selection-layer';
      const marquee = document.createElement('div');
      marquee.className = 'marquee-box';
      marquee.hidden = true;

      cardCanvas.appendChild(img);
      cardCanvas.appendChild(layer);
      cardCanvas.appendChild(marquee);
      bindGalleryCardSelection(thumbWrap, cardCanvas, img, marquee, item);
      renderSelectionOverlaysForTarget(layer, itemId);
      thumbWrap.appendChild(cardCanvas);
      return;
    }
    const note = document.createElement('div');
    if (item.imageDeferred) {
      note.className = 'gallery-thumb-note';
      note.textContent = state.hostCapabilities?.serverTools
        ? 'Loading thumbnail...'
        : 'Thumbnail unavailable (server tools disabled).';
    } else if (item.captureSkipped) {
      note.className = 'gallery-thumb-note';
      note.textContent = state.hostCapabilities?.serverTools
        ? 'Capturing preview...'
        : 'Not captured (time budget exceeded).';
    } else if (item.thumbnailFetchError) {
      note.className = 'gallery-thumb-note error';
      note.textContent = 'Thumbnail failed: ' + item.thumbnailFetchError;
    } else if (item.hasErrors || item.hasError) {
      note.className = 'gallery-thumb-note error';
      note.textContent = item.errorMessage || (item.diagnostics && item.diagnostics[0]?.summary) || 'Preview failed to render.';
    } else {
      note.className = 'gallery-thumb-note';
      note.textContent = state.hostCapabilities?.serverTools ? 'No image' : 'Thumbnail unavailable';
    }
    thumbWrap.appendChild(note);
  }

  function updateGalleryCardBadge(badge, item) {
    if (!badge || !item) return;
    if (item.captureSkipped) {
      badge.className = 'gallery-card-badge';
      badge.textContent = 'Pending';
      return;
    }
    const diagCount = Array.isArray(item.diagnostics) ? item.diagnostics.length : 0;
    const itemHasErr = Boolean(item.hasErrors || item.hasError || diagCount > 0 || item.thumbnailFetchError);
    badge.className = 'gallery-card-badge ' + (itemHasErr ? 'badge-error' : 'badge-clean');
    if (itemHasErr) {
      badge.textContent = diagCount > 0 ? 'Error \u00b7 ' + diagCount + (diagCount === 1 ? ' Issue' : ' Issues') : 'Error';
    } else {
      const dims = typeof item.renderedWidth === 'number' && typeof item.renderedHeight === 'number'
        ? ' ' + Math.round(item.renderedWidth) + '\u00d7' + Math.round(item.renderedHeight)
        : '';
      badge.textContent = 'Clean' + dims;
    }
  }

  async function renderGalleryDom(snapshot) {
    state.renderedGallerySnapshotId = snapshot.id;
    state.imageDecodePending = false;
    const seq = ++state.imageDecodeSeq, lazyEpoch = ++state.galleryLazyEpoch;
    galleryRoot.textContent = '';

    const groups = new Map();
    for (const item of snapshot.items) {
      if (!item || typeof item !== 'object') continue;
      const groupName = typeof item.group === 'string' && item.group.trim() ? item.group.trim() : 'Default';
      if (!groups.has(groupName)) groups.set(groupName, []);
      groups.get(groupName).push(item);
    }

    const cardThumbMap = new Map(), cardBadgeMap = new Map(), inlineDecodes = [];
    for (const [groupName, items] of groups.entries()) {
      const section = document.createElement('div');
      section.className = 'gallery-group';
      const heading = document.createElement('div');
      heading.className = 'gallery-group-title';
      heading.textContent = groupName + ' (' + items.length + ')';
      section.appendChild(heading);

      const grid = document.createElement('div');
      grid.className = 'gallery-grid';
      for (const item of items) {
        const itemId = item.previewId || item.id || '';
        const card = document.createElement('div');
        card.className = 'gallery-card';
        card.tabIndex = 0;
        card.setAttribute('role', 'button');
        card.dataset.previewId = itemId;

        const header = document.createElement('div');
        header.className = 'gallery-card-header';
        const title = document.createElement('span');
        title.className = 'gallery-card-title';
        title.textContent = shortPreviewLabel(item);
        title.title = itemId ? title.textContent + ' (' + itemId + ')' : title.textContent;
        header.appendChild(title);

        const badge = document.createElement('span');
        updateGalleryCardBadge(badge, item);
        header.appendChild(badge);
        card.appendChild(header);

        const thumbWrap = document.createElement('div');
        thumbWrap.className = 'gallery-thumb-wrap';
        applyThumbAspectRatio(thumbWrap, item);
        if (typeof item.imageBase64 === 'string' && item.imageBase64.length > 0) {
          const src = 'data:image/png;base64,' + item.imageBase64;
          inlineDecodes.push((async () => {
            const pre = new Image();
            pre.src = src;
            if (typeof pre.decode === 'function') await pre.decode().catch(() => {});
            return {thumbWrap, item, src};
          })());
        } else {
          populateThumbElement(thumbWrap, item, null);
        }
        card.appendChild(thumbWrap);
        if (itemId) {
          cardThumbMap.set(itemId, thumbWrap);
          cardBadgeMap.set(itemId, badge);
          const activate = (ev) => {
            if (state.selectMode || suppressNextGalleryCardClick || (ev && ev.shiftKey)) return;
            if (ev && ev.target && typeof ev.target.closest === 'function' &&
                ev.target.closest('.selection-remove-btn')) {
              return;
            }
            selectPreviewTarget(itemId);
          };
          card.addEventListener('click', activate);
          card.addEventListener('keydown', (ev) => {
            if (ev.key === 'Enter' || ev.key === ' ') {
              ev.preventDefault();
              if (!state.selectMode) selectPreviewTarget(itemId);
            }
          });
        }
        grid.appendChild(card);
      }
      section.appendChild(grid);
      galleryRoot.appendChild(section);
    }

    if (inlineDecodes.length > 0) {
      state.imageDecodePending = true;
      const decodedList = await Promise.all(inlineDecodes);
      if (seq !== state.imageDecodeSeq) return;
      for (const entry of decodedList) populateThumbElement(entry.thumbWrap, entry.item, entry.src);
      state.imageDecodePending = false;
    }
    state.sizeReportingReady = true;
    reportSizeChanged();

    const deferredItems = snapshot.items.filter(
      (it) => it && (it.imageDeferred || it.captureSkipped) && !it.imageBase64 && (it.previewId || it.id),
    );
    if (deferredItems.length > 0) lazyFetchDeferredThumbnails(snapshot, deferredItems, cardThumbMap, cardBadgeMap, lazyEpoch);
  }

  function refreshGalleryDiagnosticsFromSnapshot(snapshot) {
    snapshot.errorCount = snapshot.items.filter((p) => p && (p.hasErrors || p.hasError)).length;
    for (const p of snapshot.items) {
      const id = p && (p.id || p.previewId);
      const listEntry = id ? state.previews.find((e) => e && e.id === id) : null;
      if (listEntry) listEntry.hasError = Boolean(p.hasError || p.hasErrors);
    }
    if (isGalleryMode() && state.gallerySnapshot === snapshot) {
      state.diagnostics = collectGalleryDiagnostics(snapshot.items);
      state.hasErrors = snapshot.errorCount > 0;
      renderPreviewDropdownOptions();
      renderDiagnostics();
    }
  }

  async function lazyFetchDeferredThumbnails(snapshot, deferredItems, cardThumbMap, cardBadgeMap, lazyEpoch) {
    if (!state.initialized || !state.hostCapabilities?.serverTools) return;
    const targetRoot = normalizeFileRootUri(state.root);
    if (!targetRoot) return;
    for (const item of deferredItems) {
      if (lazyEpoch !== state.galleryLazyEpoch || snapshot !== state.gallerySnapshot) return;
      const itemId = item.previewId || item.id;
      try {
        const res = await sendRequest('tools/call', {
          name: 'render_widget_preview',
          arguments: buildRenderArguments(targetRoot, itemId, false),
        });
        if (lazyEpoch !== state.galleryLazyEpoch || snapshot !== state.gallerySnapshot) return;
        const sc = res && typeof res.structuredContent === 'object' ? res.structuredContent : {};
        const base64 = typeof sc.imageBase64 === 'string' && sc.imageBase64.length > 0
          ? sc.imageBase64
          : extractImageBase64FromContent(res?.content);
        item.imageDeferred = false;
        item.captureSkipped = false;
        item.thumbnailFetchError = null;
        if (typeof sc.renderedWidth === 'number') item.renderedWidth = sc.renderedWidth;
        if (typeof sc.renderedHeight === 'number') item.renderedHeight = sc.renderedHeight;
        if (typeof sc.pixelRatio === 'number' && sc.pixelRatio > 0) item.pixelRatio = sc.pixelRatio;
        if (Array.isArray(sc.diagnostics)) item.diagnostics = sc.diagnostics;
        item.hasErrors = Boolean(sc.hasErrors ?? res?.isError);
        let decodedSrc = null;
        if (base64) {
          item.imageBase64 = base64;
          decodedSrc = 'data:image/png;base64,' + base64;
          const pre = new Image();
          pre.src = decodedSrc;
          if (typeof pre.decode === 'function') await pre.decode().catch(() => {});
          if (lazyEpoch !== state.galleryLazyEpoch) return;
        } else if (res?.isError && (!Array.isArray(item.diagnostics) || item.diagnostics.length === 0)) {
          item.thumbnailFetchError = extractTextBlocks(res?.content) || 'Preview render failed.';
        }
        refreshGalleryDiagnosticsFromSnapshot(snapshot);
        if (isGalleryMode()) {
          updateGalleryCardBadge(cardBadgeMap.get(itemId), item);
          const thumbWrap = cardThumbMap.get(itemId);
          if (thumbWrap) populateThumbElement(thumbWrap, item, decodedSrc);
        }
      } catch (err) {
        if (lazyEpoch !== state.galleryLazyEpoch) return;
        item.imageDeferred = false;
        item.captureSkipped = false;
        item.hasErrors = true;
        item.thumbnailFetchError = err?.message || String(err);
        refreshGalleryDiagnosticsFromSnapshot(snapshot);
        if (isGalleryMode()) {
          updateGalleryCardBadge(cardBadgeMap.get(itemId), item);
          const thumbWrap = cardThumbMap.get(itemId);
          if (thumbWrap) populateThumbElement(thumbWrap, item, null);
        }
      }
    }
  }

  function renderStage() {
    loadingBadge.textContent = state.syncing ? 'Syncing...' : 'Rendering...';
    loadingBadge.hidden = !state.rendering;
    const galleryMode = isGalleryMode();
    stageEl.classList.toggle('gallery-mode', galleryMode);
    syncCopyIdUI();

    if (galleryMode) {
      state.pendingSrc = null;
      state.lastCommittedSrc = state.lastCommittedPreviewId = state.lastCommittedWidth = state.lastCommittedHeight = null;
      previewImg.removeAttribute('src');
      applyPreviewImageDimensions(null, null);
      syncCompareUI();
      selectionLayer.textContent = '';
      marqueeBox.hidden = true;
      imageWrap.hidden = true;
      applyGalleryZoomStyles();
      syncSelectModeUI();

      const snapshot = state.gallerySnapshot;
      if (snapshot && snapshot.items.length > 0 && !state.compileError) {
        stageMessage.hidden = true;
        galleryRoot.hidden = false;
        if (state.renderedGallerySnapshotId !== snapshot.id) {
          renderGalleryDom(snapshot);
        } else {
          renderAllSelectionOverlays();
          state.sizeReportingReady = true;
        }
      } else {
        state.imageDecodeSeq++;
        state.imageDecodePending = false;
        state.renderedGallerySnapshotId = 0;
        galleryRoot.hidden = true;
        galleryRoot.textContent = '';
        const showPlaceholder =
          state.toolResultReceived || state.rendering || Boolean(state.compileError) || state.sizeReportingReady;
        stageMessage.hidden = !showPlaceholder;
        if (state.compileError) {
          stageMessage.className = 'stage-message error';
          stageMessage.textContent = state.compileError;
        } else if (state.toolResultReceived && snapshot && snapshot.items.length === 0) {
          stageMessage.className = 'stage-message';
          stageMessage.textContent = 'No widget previews found.';
        } else if (showPlaceholder) {
          stageMessage.className = 'stage-message';
          stageMessage.textContent = state.rendering ? 'Rendering widget previews...' : 'Waiting for widget preview result...';
        }
        if (showPlaceholder) state.sizeReportingReady = true;
      }

      renderSelectionBar();
      const metaParts = [];
      if (snapshot) metaParts.push(snapshot.totalCount + (snapshot.totalCount === 1 ? ' preview' : ' previews'));
      if (state.width !== null && state.height !== null) metaParts.push(Math.round(state.width) + '\u00d7' + Math.round(state.height));
      if (state.brightness) metaParts.push(state.brightness);
      if (state.textScaleFactor !== null) metaParts.push(state.textScaleFactor + 'x text');
      if (hasNonDefaultZoom()) metaParts.push(Math.round(state.zoom * 100) + '% zoom');
      metaText.textContent = metaParts.join(' | ');
      reportSizeChanged();
      return;
    }

    galleryRoot.hidden = true;
    if (state.imageBase64) {
      stageMessage.hidden = true;
      imageWrap.hidden = false;
      const nextSrc = 'data:image/png;base64,' + state.imageBase64;
      if (state.lastCommittedSrc !== nextSrc || previewImg.getAttribute('src') !== nextSrc) {
        if (state.pendingSrc !== nextSrc) swapPreviewImage(nextSrc);
      } else {
        applyPreviewImageDimensions(state.renderedWidth, state.renderedHeight);
        syncCompareUI();
        renderSelectionOverlaysForTarget(selectionLayer, state.previewId);
        state.sizeReportingReady = true;
      }
    } else {
      state.imageDecodeSeq++;
      state.imageDecodePending = false;
      state.pendingSrc = null;
      state.lastCommittedSrc = state.lastCommittedPreviewId = state.lastCommittedWidth = state.lastCommittedHeight = null;
      previewImg.removeAttribute('src');
      applyPreviewImageDimensions(null, null);
      syncCompareUI();
      selectionLayer.textContent = '';
      marqueeBox.hidden = true;
      imageWrap.hidden = true;
      const showPlaceholder =
        state.toolResultReceived || state.rendering || Boolean(state.compileError) || state.sizeReportingReady;
      stageMessage.hidden = !showPlaceholder;
      if (state.compileError) {
        stageMessage.className = 'stage-message error';
        stageMessage.textContent = state.compileError;
      } else if (state.toolResultReceived && state.hasErrors && state.diagnostics.length > 0) {
        stageMessage.className = 'stage-message error';
        stageMessage.textContent = state.diagnostics[0].summary || 'Preview failed with diagnostics.';
      } else if (state.toolResultReceived) {
        stageMessage.className = 'stage-message';
        stageMessage.textContent = state.hostCapabilities?.serverTools
          ? 'No image returned for this preview render.'
          : 'Thumbnail unavailable (server tools disabled in this host).';
      } else if (showPlaceholder) {
        stageMessage.className = 'stage-message';
        stageMessage.textContent = state.rendering ? 'Rendering widget preview...' : 'Waiting for widget preview result...';
      }
      if (showPlaceholder) state.sizeReportingReady = true;
    }

    renderSelectionBar();
    const metaParts = [];
    if (state.renderedWidth !== null && state.renderedHeight !== null) {
      metaParts.push(Math.round(state.renderedWidth) + '\u00d7' + Math.round(state.renderedHeight) + ' @ ' + (state.pixelRatio || 1) + 'x');
    }
    if (state.brightness) metaParts.push(state.brightness);
    if (state.textScaleFactor !== null) metaParts.push(state.textScaleFactor + 'x text');
    if (state.zoom !== null) metaParts.push(Math.round(state.zoom * 100) + '% zoom');
    metaText.textContent = metaParts.join(' | ');
    reportSizeChanged();
  }
''';
