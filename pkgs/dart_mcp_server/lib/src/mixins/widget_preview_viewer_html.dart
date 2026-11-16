// Copyright (c) 2026, the Dart project authors.  Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.

import 'widget_preview_viewer_script.dart';

/// Self-contained SEP-1865 MCP App HTML document for `ui://widget-preview/viewer.html`.
const widgetPreviewViewerHtml =
    _widgetPreviewViewerHeadAndDom + widgetPreviewViewerScriptTail;

const _galleryBaseColMinPx = 210;
const _galleryMinColMinPx = 96;
const _galleryBaseThumbMinHeightPx = 84;
const _galleryMinThumbMinHeightPx = 36;
const _galleryBaseThumbMaxHeightPx = 185;
const _galleryMinThumbMaxHeightPx = 48;

const _widgetPreviewViewerHeadAndDom =
    '''<!DOCTYPE html>
<html lang="en">'''
    r'''
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Flutter Widget Preview</title>
<style>
  :root {
    --wp-bg-primary: var(--color-background-primary, #ffffff);
    --wp-bg-secondary: var(--color-background-secondary, #f4f4f5);
    --wp-bg-tertiary: var(--color-background-tertiary, #e4e4e7);
    --wp-text-primary: var(--color-text-primary, #18181b);
    --wp-text-secondary: var(--color-text-secondary, #52525b);
    --wp-border-primary: var(--color-border-primary, #d4d4d8);
    --wp-danger-bg: var(--color-background-danger, rgba(239, 68, 68, 0.14));
    --wp-danger-text: var(--color-text-danger, #dc2626);
    --wp-danger-border: var(--color-border-danger, rgba(239, 68, 68, 0.45));
    --wp-success-bg: var(--color-background-success, rgba(34, 197, 94, 0.14));
    --wp-success-text: var(--color-text-success, #16a34a);
    --wp-success-border: var(--color-border-success, rgba(34, 197, 94, 0.4));
    --wp-accent: var(--color-ring-primary, #2563eb);
    --wp-font-sans: var(--font-sans, system-ui, -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif);
    --wp-font-mono: var(--font-mono, ui-monospace, SFMono-Regular, Menlo, Monaco, Consolas, monospace);
    --wp-checker: rgba(0, 0, 0, 0.045);
  }
  :root[data-theme="dark"] {
    --wp-bg-primary: var(--color-background-primary, #18181b);
    --wp-bg-secondary: var(--color-background-secondary, #27272a);
    --wp-bg-tertiary: var(--color-background-tertiary, #3f3f46);
    --wp-text-primary: var(--color-text-primary, #f4f4f5);
    --wp-text-secondary: var(--color-text-secondary, #a1a1aa);
    --wp-border-primary: var(--color-border-primary, #3f3f46);
    --wp-danger-bg: var(--color-background-danger, rgba(248, 113, 113, 0.16));
    --wp-danger-text: var(--color-text-danger, #f87171);
    --wp-danger-border: var(--color-border-danger, rgba(248, 113, 113, 0.45));
    --wp-success-bg: var(--color-background-success, rgba(74, 222, 128, 0.16));
    --wp-success-text: var(--color-text-success, #4ade80);
    --wp-success-border: var(--color-border-success, rgba(74, 222, 128, 0.4));
    --wp-accent: var(--color-ring-primary, #60a5fa);
    --wp-checker: rgba(255, 255, 255, 0.055);
  }
  * { box-sizing: border-box; }
  html, body { margin: 0; padding: 0; background: transparent; color: var(--wp-text-primary); font-family: var(--wp-font-sans); font-size: 12px; line-height: 1.4; }
  [hidden] { display: none !important; }
  #app-root { display: flex; flex-direction: column; width: 100%; max-height: 680px; overflow: hidden; background: var(--wp-bg-primary); color: var(--wp-text-primary); border: 1px solid var(--wp-border-primary); border-radius: 10px; }
  .header-bar, .controls-bar, .pin-bar, .status-bar { display: flex; align-items: center; gap: 8px; padding: 7px 10px; border-bottom: 1px solid var(--wp-border-primary); background: var(--wp-bg-secondary); flex-wrap: wrap; }
  .header-bar { justify-content: space-between; }
  .header-left, .header-right, .control-group { display: flex; align-items: center; gap: 6px; min-width: 0; }
  .header-left { flex: 1 1 200px; }
  .control-label, .dim-sep { font-size: 11px; color: var(--wp-text-secondary); white-space: nowrap; }
  select, input[type="number"], input[type="text"], button { font-family: inherit; font-size: 12px; color: var(--wp-text-primary); background: var(--wp-bg-primary); border: 1px solid var(--wp-border-primary); border-radius: 6px; height: 28px; padding: 0 8px; }
  select:focus, input:focus, button:focus-visible, .gallery-card:focus-visible { outline: 2px solid var(--wp-accent); outline-offset: -1px; }
  button { cursor: pointer; display: inline-flex; align-items: center; justify-content: center; gap: 4px; white-space: nowrap; font-weight: 500; }
  button:hover:not(:disabled) { background: var(--wp-bg-tertiary); }
  button:disabled, select:disabled, input:disabled { opacity: 0.55; cursor: not-allowed; }
  #preview-select { flex: 1 1 auto; min-width: 140px; max-width: 100%; }
  #all-previews-btn { flex-shrink: 0; font-size: 11px; padding: 0 8px; }
  .segmented { display: inline-flex; border: 1px solid var(--wp-border-primary); border-radius: 6px; overflow: hidden; background: var(--wp-bg-primary); }
  .segmented button { border: 0; border-radius: 0; height: 26px; padding: 0 9px; font-size: 11px; color: var(--wp-text-secondary); background: transparent; }
  .segmented button + button { border-left: 1px solid var(--wp-border-primary); }
  .segmented button.active { background: var(--wp-accent); color: #ffffff; }
  #zoom-out-btn, #zoom-in-btn { padding: 0 8px; }
  #zoom-reset-btn { min-width: 44px; font-variant-numeric: tabular-nums; }
  input[type="number"] { width: 62px; padding: 0 6px; font-family: var(--wp-font-mono); font-size: 11px; }
  .btn-primary { background: var(--wp-accent); border-color: var(--wp-accent); color: #ffffff; }
  .btn-primary:hover:not(:disabled) { filter: brightness(1.08); background: var(--wp-accent); }
  .badge { border-radius: 999px; padding: 0 10px; height: 26px; font-size: 11px; font-weight: 600; border: 1px solid var(--wp-border-primary); }
  .badge-clean { background: var(--wp-success-bg); color: var(--wp-success-text); border-color: var(--wp-success-border); }
  .badge-error { background: var(--wp-danger-bg); color: var(--wp-danger-text); border-color: var(--wp-danger-border); }
  .diag-drawer { background: var(--wp-bg-primary); border-bottom: 1px solid var(--wp-border-primary); padding: 8px 10px; max-height: 150px; overflow-y: auto; display: flex; flex-direction: column; gap: 6px; }
  .diag-item { border: 1px solid var(--wp-danger-border); background: var(--wp-danger-bg); border-radius: 6px; padding: 6px 8px; display: flex; flex-direction: column; gap: 4px; }
  .diag-item-header { display: flex; align-items: center; gap: 6px; flex-wrap: wrap; }
  .diag-pill { font-family: var(--wp-font-mono); font-size: 10px; font-weight: 600; padding: 1px 6px; border-radius: 4px; background: var(--wp-bg-primary); color: var(--wp-danger-text); border: 1px solid var(--wp-danger-border); }
  .diag-meta-chip { font-family: var(--wp-font-mono); font-size: 10px; padding: 1px 5px; border-radius: 4px; background: var(--wp-bg-secondary); color: var(--wp-text-secondary); border: 1px solid var(--wp-border-primary); }
  .diag-summary { font-size: 12px; color: var(--wp-text-primary); white-space: pre-wrap; word-break: break-word; }
  .compile-error { margin: 0; padding: 8px; border-radius: 6px; background: var(--wp-danger-bg); border: 1px solid var(--wp-danger-border); color: var(--wp-danger-text); font-family: var(--wp-font-mono); font-size: 11px; white-space: pre-wrap; word-break: break-word; }
  .stage {
    position: relative; flex: 1 1 auto; min-height: 180px; max-height: 410px; overflow: auto;
    display: flex; align-items: flex-start; justify-content: flex-start; padding: 12px; background-color: var(--wp-bg-primary);
    background-image: linear-gradient(45deg, var(--wp-checker) 25%, transparent 25%), linear-gradient(-45deg, var(--wp-checker) 25%, transparent 25%), linear-gradient(45deg, transparent 75%, var(--wp-checker) 75%), linear-gradient(-45deg, transparent 75%, var(--wp-checker) 75%);
    background-size: 16px 16px; background-position: 0 0, 0 8px, 8px -8px, -8px 0;
  }
  .stage.gallery-mode { max-height: 500px; overflow-y: auto; align-items: flex-start; justify-content: flex-start; background-image: none; background-color: var(--wp-bg-primary); }
  .gallery-root { width: 100%; display: flex; flex-direction: column; gap: 12px; }
  .gallery-group { display: flex; flex-direction: column; gap: 6px; }
  .gallery-group-title { font-size: 11px; font-weight: 600; color: var(--wp-text-secondary); }'''
    '\n  .gallery-grid { display: grid; grid-template-columns: '
    'repeat(auto-fill, minmax(var(--wp-gallery-col-min, '
    '${_galleryBaseColMinPx}px), 1fr)); gap: 10px; width: 100%; }'
    r'''
  .gallery-card { display: flex; flex-direction: column; gap: 6px; padding: 8px; border-radius: 8px; border: 1px solid var(--wp-border-primary); background: var(--wp-bg-secondary); cursor: pointer; transition: border-color 0.12s ease; min-width: 0; }
  .gallery-card:hover { border-color: var(--wp-accent); }
  .gallery-card-header { display: flex; align-items: center; justify-content: space-between; gap: 6px; min-width: 0; }
  .gallery-card-title { font-size: 12px; font-weight: 600; color: var(--wp-text-primary); overflow: hidden; text-overflow: ellipsis; white-space: nowrap; min-width: 0; flex: 1 1 auto; }
  .gallery-card-badge { font-size: 10px; font-weight: 600; padding: 1px 6px; border-radius: 999px; white-space: nowrap; flex-shrink: 0; border: 1px solid var(--wp-border-primary); }
  .gallery-thumb-wrap {'''
    '\n    position: relative; width: 100%; '
    'min-height: var(--wp-gallery-thumb-min-h, '
    '${_galleryBaseThumbMinHeightPx}px); '
    'max-height: var(--wp-gallery-thumb-max-h, '
    '${_galleryBaseThumbMaxHeightPx}px); overflow: hidden;'
    r'''
    border-radius: 6px; border: 1px solid var(--wp-border-primary); display: flex; align-items: center; justify-content: center; background-color: var(--wp-bg-primary);
    background-image: linear-gradient(45deg, var(--wp-checker) 25%, transparent 25%), linear-gradient(-45deg, var(--wp-checker) 25%, transparent 25%), linear-gradient(45deg, transparent 75%, var(--wp-checker) 75%), linear-gradient(-45deg, transparent 75%, var(--wp-checker) 75%);
    background-size: 14px 14px; background-position: 0 0, 0 7px, 7px -7px, -7px 0;
  }
  .gallery-thumb-img { display: block; max-width: 100%; max-height: 100%; width: auto; height: auto; object-fit: contain; }
  .gallery-thumb-note { padding: 8px; font-size: 11px; color: var(--wp-text-secondary); text-align: center; word-break: break-word; overflow: hidden; max-height: 100%; }
  .gallery-thumb-note.error { color: var(--wp-danger-text); font-family: var(--wp-font-mono); font-size: 10px; text-align: left; }
  #image-wrap { position: relative; display: inline-block; margin: auto; flex-shrink: 0; line-height: 0; border: 1px solid var(--wp-border-primary); border-radius: 4px; box-shadow: 0 2px 10px rgba(0, 0, 0, 0.08); cursor: crosshair; user-select: none; }
  #preview-img { display: block; max-width: 100%; max-height: 382px; width: auto; height: auto; }
  #pin-marker { position: absolute; transform: translate(-50%, -50%); pointer-events: none; z-index: 2; }
  .pin-dot { width: 14px; height: 14px; border-radius: 50%; background: #ef4444; border: 2px solid #ffffff; box-shadow: 0 1px 4px rgba(0, 0, 0, 0.45); }
  .pin-tag { position: absolute; left: 10px; top: -18px; background: #18181b; color: #ffffff; font-family: var(--wp-font-mono); font-size: 10px; line-height: 1.2; padding: 2px 5px; border-radius: 4px; white-space: nowrap; box-shadow: 0 1px 3px rgba(0, 0, 0, 0.3); }
  .stage-message { max-width: min(520px, 100%); margin: auto; flex-shrink: 0; padding: 12px 14px; border-radius: 8px; background: var(--wp-bg-secondary); border: 1px solid var(--wp-border-primary); color: var(--wp-text-secondary); text-align: center; white-space: pre-wrap; word-break: break-word; }
  .stage-message.error { background: var(--wp-danger-bg); border-color: var(--wp-danger-border); color: var(--wp-danger-text); text-align: left; font-family: var(--wp-font-mono); font-size: 11px; }
  .loading-badge { position: absolute; top: 8px; right: 8px; padding: 3px 8px; border-radius: 999px; background: var(--wp-bg-secondary); border: 1px solid var(--wp-border-primary); color: var(--wp-text-secondary); font-size: 11px; z-index: 3; }
  .pin-coords { font-family: var(--wp-font-mono); font-size: 11px; font-weight: 600; padding: 2px 6px; border-radius: 4px; background: var(--wp-bg-primary); border: 1px solid var(--wp-border-primary); white-space: nowrap; }
  #pin-note { flex: 1 1 180px; min-width: 120px; }
  #clear-pin-btn { width: 24px; height: 24px; padding: 0; font-size: 14px; line-height: 1; }
  .status-bar { border-bottom: 0; border-top: 1px solid var(--wp-border-primary); justify-content: space-between; font-size: 11px; color: var(--wp-text-secondary); padding: 6px 10px; }
  .status-text.error { color: var(--wp-danger-text); }
  .status-link { color: var(--wp-accent); font-family: var(--wp-font-mono); text-decoration: underline; word-break: break-all; user-select: all; }
  .meta-text { font-family: var(--wp-font-mono); font-size: 11px; color: var(--wp-text-secondary); }
</style>
</head>
<body>
<div id="app-root">
  <div class="header-bar">
    <div class="header-left">
      <select id="preview-select" aria-label="Select widget preview" disabled>
        <option value="">Loading previews...</option>
      </select>
      <button id="all-previews-btn" type="button" hidden>All Previews</button>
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
    <button id="sync-btn" type="button">Sync Reload</button>
  </div>
  <div id="diag-drawer" class="diag-drawer" hidden></div>
  <div id="stage" class="stage">
    <div id="loading-badge" class="loading-badge" hidden>Rendering...</div>
    <div id="stage-message" class="stage-message" hidden>Waiting for widget preview result...</div>
    <div id="gallery-root" class="gallery-root" hidden></div>
    <div id="image-wrap" hidden>
      <img id="preview-img" alt="Rendered widget preview">
      <div id="pin-marker" hidden>
        <div class="pin-dot"></div>
        <div id="pin-tag" class="pin-tag"></div>
      </div>
    </div>
  </div>
  <div id="pin-bar" class="pin-bar" hidden>
    <span id="pin-coords" class="pin-coords"></span>
    <input id="pin-note" type="text" placeholder="Describe feedback at this point..." aria-label="Annotation note">
    <button id="attach-btn" type="button" hidden>Attach to Prompt</button>
    <button id="ask-btn" class="btn-primary" type="button" hidden>Ask Agent</button>
    <button id="clear-pin-btn" type="button" title="Clear pin" aria-label="Clear pin">&times;</button>
  </div>
  <div class="status-bar">
    <span id="status-text" class="status-text">Initializing...</span>
    <span id="meta-text" class="meta-text"></span>
  </div>
</div>

<script>
(() => {
  'use strict';

  const PROTOCOL_VERSION = '2026-01-26', ALL_PREVIEWS_ID = '*';
  const MAX_INLINE_HEIGHT_PX = 680, MAX_PREVIEW_IMAGE_HEIGHT_PX = 382, INITIAL_RESULT_FALLBACK_MS = 120;
  const MIN_ZOOM = 0.25, MAX_ZOOM = 4.0, ZOOM_STEP = 0.25, ZOOM_EPSILON = 1e-6;
  const WHEEL_ZOOM_THRESHOLD_PX = 36, WHEEL_ZOOM_RESET_MS = 250;'''
    '\n  const GALLERY_BASE_COL_MIN_PX = $_galleryBaseColMinPx, '
    'GALLERY_MIN_COL_MIN_PX = $_galleryMinColMinPx;'
    '\n  const GALLERY_BASE_THUMB_MAX_H_PX = $_galleryBaseThumbMaxHeightPx, '
    'GALLERY_MIN_THUMB_MAX_H_PX = $_galleryMinThumbMaxHeightPx;'
    '\n  const GALLERY_BASE_THUMB_MIN_H_PX = $_galleryBaseThumbMinHeightPx, '
    'GALLERY_MIN_THUMB_MIN_H_PX = $_galleryMinThumbMinHeightPx;'
    r'''
  const VIEWPORT_PRESETS = {'375x667': {width: 375, height: 667}, '768x1024': {width: 768, height: 1024}, '1280x800': {width: 1280, height: 800}};

  const el = (id) => document.getElementById(id);
  const appRoot = el('app-root'), previewSelect = el('preview-select'), allPreviewsBtn = el('all-previews-btn');
  const diagBadge = el('diag-badge'), liveBtn = el('live-btn');
  const themeLightBtn = el('theme-light'), themeDarkBtn = el('theme-dark');
  const viewportSelect = el('viewport-select'), widthInput = el('width-input'), heightInput = el('height-input');
  const textScaleSelect = el('text-scale-select'), syncBtn = el('sync-btn'), diagDrawer = el('diag-drawer');
  const zoomOutBtn = el('zoom-out-btn'), zoomResetBtn = el('zoom-reset-btn'), zoomInBtn = el('zoom-in-btn');
  const stageEl = el('stage'), loadingBadge = el('loading-badge'), stageMessage = el('stage-message');
  const galleryRoot = el('gallery-root'), imageWrap = el('image-wrap'), previewImg = el('preview-img');
  const pinMarker = el('pin-marker'), pinTag = el('pin-tag'), pinBar = el('pin-bar'), pinCoords = el('pin-coords');
  const pinNoteInput = el('pin-note'), attachBtn = el('attach-btn'), askBtn = el('ask-btn');
  const clearPinBtn = el('clear-pin-btn'), statusText = el('status-text'), metaText = el('meta-text');

  const state = {
    initialized: false, hostCapabilities: {}, hostContext: {},
    root: null, sidecarRoot: null, previewId: null, previewName: null, previews: [], loadedPreviewsForRoot: null,
    width: null, height: null, devicePixelRatio: null, brightness: null, textScaleFactor: null, zoom: null,
    renderedWidth: null, renderedHeight: null, pixelRatio: 1, imageBase64: null,
    hasErrors: false, diagnostics: [], compileError: null, diagnosticsExpanded: false,
    webPreviewUri: null, livePreviewUrl: null, sidecarUri: null, legacySidecarUri: null, pin: null,
    gallerySnapshot: null, renderedGallerySnapshotId: 0, galleryLazyEpoch: 0,
    renderSeq: 0, rendering: false, toolResultReceived: false, sizeReportingReady: false,
    imageDecodeSeq: 0, imageDecodePending: false, pendingSrc: null, lastCommittedSrc: null,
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
    liveBtn.disabled = !(state.livePreviewUrl || state.webPreviewUri || state.sidecarUri || state.legacySidecarUri || state.root);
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

  function applyPreviewImageDimensions(width, height) {
    if (typeof width === 'number' && width > 0 && typeof height === 'number' && height > 0) {
      const w = Math.round(width), h = Math.round(height);
      const ratio = w + ' / ' + h;
      previewImg.width = w;
      previewImg.height = h;
      previewImg.style.aspectRatio = ratio;
      imageWrap.style.aspectRatio = ratio;
      if (state.zoom !== null) {
        const scaledW = Math.max(1, Math.round(w * state.zoom));
        const scaledH = Math.max(1, Math.round(h * state.zoom));
        imageWrap.style.width = scaledW + 'px';
        imageWrap.style.height = scaledH + 'px';
        previewImg.style.width = '100%';
        previewImg.style.height = '100%';
        previewImg.style.maxWidth = 'none';
        previewImg.style.maxHeight = 'none';
      } else {
        const fittedW = Math.max(1, Math.round(w * Math.min(1, MAX_PREVIEW_IMAGE_HEIGHT_PX / h)));
        imageWrap.style.width = 'min(100%, ' + fittedW + 'px)';
        imageWrap.style.removeProperty('height');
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
      imageWrap.style.removeProperty('width');
      imageWrap.style.removeProperty('height');
      imageWrap.style.removeProperty('aspect-ratio');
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
    applyPreviewImageDimensions(state.renderedWidth, state.renderedHeight);
    previewImg.src = nextSrc;
    state.lastCommittedSrc = nextSrc;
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
      const img = document.createElement('img');
      img.className = 'gallery-thumb-img';
      img.alt = shortPreviewLabel(item);
      if (typeof item.renderedWidth === 'number' && item.renderedWidth > 0 &&
          typeof item.renderedHeight === 'number' && item.renderedHeight > 0) {
        img.width = Math.round(item.renderedWidth);
        img.height = Math.round(item.renderedHeight);
      }
      img.src = predecodedSrc;
      thumbWrap.appendChild(img);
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
          const activate = () => selectPreviewTarget(itemId);
          card.addEventListener('click', activate);
          card.addEventListener('keydown', (ev) => {
            if (ev.key === 'Enter' || ev.key === ' ') {
              ev.preventDefault();
              activate();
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
    loadingBadge.hidden = !state.rendering;
    const galleryMode = isGalleryMode();
    stageEl.classList.toggle('gallery-mode', galleryMode);

    if (galleryMode) {
      state.pendingSrc = null;
      state.lastCommittedSrc = null;
      previewImg.removeAttribute('src');
      applyPreviewImageDimensions(null, null);
      imageWrap.hidden = true;
      pinMarker.hidden = true;
      pinBar.hidden = true;
      applyGalleryZoomStyles();

      const snapshot = state.gallerySnapshot;
      if (snapshot && snapshot.items.length > 0 && !state.compileError) {
        stageMessage.hidden = true;
        galleryRoot.hidden = false;
        if (state.renderedGallerySnapshotId !== snapshot.id) {
          renderGalleryDom(snapshot);
        } else {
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
        state.sizeReportingReady = true;
      }
    } else {
      state.imageDecodeSeq++;
      state.imageDecodePending = false;
      state.pendingSrc = null;
      state.lastCommittedSrc = null;
      previewImg.removeAttribute('src');
      applyPreviewImageDimensions(null, null);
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

    if (state.pin && state.imageBase64) {
      pinMarker.hidden = false;
      pinMarker.style.left = state.pin.relX * 100 + '%';
      pinMarker.style.top = state.pin.relY * 100 + '%';
      pinTag.textContent = '(' + state.pin.x + ', ' + state.pin.y + ')';
      pinCoords.textContent = 'Pin (' + state.pin.x + ', ' + state.pin.y + ')';
      pinBar.hidden = false;
    } else {
      pinMarker.hidden = true;
      pinBar.hidden = true;
    }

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

  function clearPin() {
    state.pin = null;
    pinNoteInput.value = '';
    renderStage();
  }
''';
