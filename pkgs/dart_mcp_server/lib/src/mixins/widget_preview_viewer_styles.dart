// Copyright (c) 2026, the Dart project authors.  Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.

/// Default minimum column width in pixels for the gallery grid at 100% zoom.
const galleryBaseColMinPx = 210;

/// Lower bound in pixels on gallery grid column width when zoomed out.
const galleryMinColMinPx = 96;

/// Default minimum thumbnail height in pixels for gallery cards at 100% zoom.
const galleryBaseThumbMinHeightPx = 84;

/// Lower bound in pixels on gallery card minimum thumbnail height when zoomed
/// out.
const galleryMinThumbMinHeightPx = 36;

/// Default maximum thumbnail height in pixels for gallery cards at 100% zoom.
const galleryBaseThumbMaxHeightPx = 185;

/// Lower bound in pixels on gallery card maximum thumbnail height when zoomed
/// out.
const galleryMinThumbMaxHeightPx = 48;

/// Document `<head>` and adaptive CSS styles for `ui://widget-preview/viewer.html`.
const widgetPreviewViewerHeadStyles =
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
  .ctrl-btn.active, .ctrl-btn[aria-pressed="true"] { background: var(--wp-accent); border-color: var(--wp-accent); color: #ffffff; }
  .ctrl-btn.active:hover:not(:disabled), .ctrl-btn[aria-pressed="true"]:hover:not(:disabled) { filter: brightness(1.08); background: var(--wp-accent); }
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
  .compile-error { margin: 0; padding: 8px; border-radius: 6px; background: var(--wp-danger-bg); border-color: var(--wp-danger-border); border-style: solid; border-width: 1px; color: var(--wp-danger-text); font-family: var(--wp-font-mono); font-size: 11px; white-space: pre-wrap; word-break: break-word; }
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
    '${galleryBaseColMinPx}px), 1fr)); gap: 10px; width: 100%; }'
    r'''
  .gallery-card { display: flex; flex-direction: column; gap: 6px; padding: 8px; border-radius: 8px; border: 1px solid var(--wp-border-primary); background: var(--wp-bg-secondary); cursor: pointer; transition: border-color 0.12s ease; min-width: 0; }
  .gallery-card:hover { border-color: var(--wp-accent); }
  .gallery-root.select-mode .gallery-card, .gallery-root.select-mode .gallery-stage-canvas { cursor: crosshair; user-select: none; }
  .gallery-card-header { display: flex; align-items: center; justify-content: space-between; gap: 6px; min-width: 0; }
  .gallery-card-title { font-size: 12px; font-weight: 600; color: var(--wp-text-primary); overflow: hidden; text-overflow: ellipsis; white-space: nowrap; min-width: 0; flex: 1 1 auto; }
  .gallery-card-badge { font-size: 10px; font-weight: 600; padding: 1px 6px; border-radius: 999px; white-space: nowrap; flex-shrink: 0; border: 1px solid var(--wp-border-primary); }
  .gallery-thumb-wrap {'''
    '\n    position: relative; width: 100%; '
    'min-height: var(--wp-gallery-thumb-min-h, '
    '${galleryBaseThumbMinHeightPx}px); '
    'max-height: var(--wp-gallery-thumb-max-h, '
    '${galleryBaseThumbMaxHeightPx}px); overflow: hidden;'
    r'''
    border-radius: 6px; border: 1px solid var(--wp-border-primary); display: flex; align-items: center; justify-content: center; background-color: var(--wp-bg-primary);
    background-image: linear-gradient(45deg, var(--wp-checker) 25%, transparent 25%), linear-gradient(-45deg, var(--wp-checker) 25%, transparent 25%), linear-gradient(45deg, transparent 75%, var(--wp-checker) 75%), linear-gradient(-45deg, transparent 75%, var(--wp-checker) 75%);
    background-size: 14px 14px; background-position: 0 0, 0 7px, 7px -7px, -7px 0;
  }
  .gallery-stage-canvas { position: relative; display: inline-block; max-width: 100%; line-height: 0; user-select: none; }'''
    '\n  .gallery-thumb-img { display: block; max-width: 100%; '
    'max-height: calc(var(--wp-gallery-thumb-max-h, '
    '${galleryBaseThumbMaxHeightPx}px) - 2px); '
    'width: auto; height: auto; object-fit: contain; user-select: none; }'
    r'''
  .gallery-thumb-note { padding: 8px; font-size: 11px; color: var(--wp-text-secondary); text-align: center; word-break: break-word; overflow: hidden; max-height: 100%; }
  .gallery-thumb-note.error { color: var(--wp-danger-text); font-family: var(--wp-font-mono); font-size: 10px; text-align: left; }
  #image-wrap { position: relative; display: inline-block; margin: auto; flex-shrink: 0; line-height: 0; border: 1px solid var(--wp-border-primary); border-radius: 4px; box-shadow: 0 2px 10px rgba(0, 0, 0, 0.08); cursor: crosshair; user-select: none; }
  .stage-canvas { position: relative; display: block; width: 100%; height: 100%; line-height: 0; user-select: none; touch-action: none; }
  #preview-img { display: block; max-width: 100%; max-height: 382px; width: auto; height: auto; user-select: none; }
  .selection-layer { position: absolute; inset: 0; pointer-events: none; z-index: 2; }
  .selection-box { position: absolute; border: 2px solid var(--wp-accent); background: rgba(37, 99, 235, 0.14); border-radius: 3px; box-shadow: 0 0 0 1px rgba(255, 255, 255, 0.65); pointer-events: none; }
  .selection-point { position: absolute; width: 0; height: 0; pointer-events: none; }
  .pin-dot { position: absolute; left: 0; top: 0; transform: translate(-50%, -50%); width: 14px; height: 14px; border-radius: 50%; background: #ef4444; border: 2px solid #ffffff; box-shadow: 0 1px 4px rgba(0, 0, 0, 0.45); pointer-events: none; }
  .selection-badge { position: absolute; left: 0; top: -21px; display: inline-flex; align-items: center; gap: 3px; background: #18181b; color: #ffffff; font-family: var(--wp-font-mono); font-size: 10px; font-weight: 600; line-height: 1.2; padding: 1px 4px 1px 5px; border-radius: 4px; white-space: nowrap; box-shadow: 0 1px 3px rgba(0, 0, 0, 0.35); pointer-events: auto; z-index: 3; }
  .selection-point .selection-badge { left: 8px; top: -18px; }
  .selection-badge.inside-top { top: 2px; left: 2px; }
  .selection-remove-btn, .chip-remove-btn { border: 0; background: transparent; color: inherit; width: 14px; height: 14px; padding: 0; font-size: 12px; line-height: 1; border-radius: 3px; cursor: pointer; opacity: 0.85; }
  .selection-remove-btn:hover, .chip-remove-btn:hover { opacity: 1; background: rgba(255, 255, 255, 0.2); }
  .chip-remove-btn:hover { background: var(--wp-bg-tertiary); }
  .marquee-box { position: absolute; border: 1.5px dashed var(--wp-accent); background: rgba(37, 99, 235, 0.16); border-radius: 2px; pointer-events: none; z-index: 4; }
  .stage-message { max-width: min(520px, 100%); margin: auto; flex-shrink: 0; padding: 12px 14px; border-radius: 8px; background: var(--wp-bg-secondary); border: 1px solid var(--wp-border-primary); color: var(--wp-text-secondary); text-align: center; white-space: pre-wrap; word-break: break-word; }
  .stage-message.error { background: var(--wp-danger-bg); border-color: var(--wp-danger-border); color: var(--wp-danger-text); text-align: left; font-family: var(--wp-font-mono); font-size: 11px; }
  .loading-badge { position: absolute; top: 8px; right: 8px; padding: 3px 8px; border-radius: 999px; background: var(--wp-bg-secondary); border: 1px solid var(--wp-border-primary); color: var(--wp-text-secondary); font-size: 11px; z-index: 5; }
  .pin-chips { display: flex; align-items: center; gap: 5px; flex-wrap: wrap; max-width: 100%; }
  .pin-chip { display: inline-flex; align-items: center; gap: 4px; font-family: var(--wp-font-mono); font-size: 11px; font-weight: 600; padding: 2px 5px 2px 7px; border-radius: 999px; background: var(--wp-bg-primary); border: 1px solid var(--wp-border-primary); white-space: nowrap; }
  #pin-clear { height: 24px; padding: 0 7px; font-size: 11px; }
  #pin-note { flex: 1 1 180px; min-width: 120px; }
  .status-bar { border-bottom: 0; border-top: 1px solid var(--wp-border-primary); justify-content: space-between; font-size: 11px; color: var(--wp-text-secondary); padding: 6px 10px; }
  .status-text.error { color: var(--wp-danger-text); }
  .status-link { color: var(--wp-accent); font-family: var(--wp-font-mono); text-decoration: underline; word-break: break-all; user-select: all; }
  .meta-text { font-family: var(--wp-font-mono); font-size: 11px; color: var(--wp-text-secondary); }
  .copy-id-btn { max-width: 200px; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; font-family: var(--wp-font-mono); font-size: 11px; }
  .compare-pane-after { display: block; width: 100%; height: 100%; }
  .stage-canvas.compare-active .compare-pane { position: absolute; inset: 0; width: 100%; height: 100%; overflow: hidden; pointer-events: none; z-index: 1; }
  .preview-img-before { display: block; pointer-events: none; user-select: none; }
  .compare-corner-label { position: absolute; top: 6px; padding: 1px 6px; border-radius: 4px; background: rgba(24, 24, 27, 0.72); color: #ffffff; font-size: 10px; font-weight: 600; line-height: 1.4; pointer-events: none; user-select: none; z-index: 2; }
  .compare-label-before { left: 6px; }
  .compare-label-after { right: 6px; }
  .compare-curtain { position: absolute; top: 0; bottom: 0; width: 24px; transform: translateX(-50%); display: flex; align-items: center; justify-content: center; cursor: ew-resize; touch-action: none; user-select: none; z-index: 3; }
  .compare-curtain::before { content: ""; position: absolute; top: 0; bottom: 0; left: 50%; width: 2px; transform: translateX(-50%); background: var(--wp-accent); box-shadow: 0 0 0 1px rgba(255, 255, 255, 0.85); pointer-events: none; }
  .compare-handle { position: relative; width: 22px; height: 22px; border-radius: 50%; background: var(--wp-bg-primary); color: var(--wp-accent); border: 2px solid var(--wp-accent); box-shadow: 0 1px 4px rgba(0, 0, 0, 0.28); display: flex; align-items: center; justify-content: center; pointer-events: none; }
  .compare-bar { display: flex; align-items: center; gap: 8px; padding: 5px 10px; border-top: 1px solid var(--wp-border-primary); background: var(--wp-bg-secondary); font-size: 11px; }
  #compare-slider { flex: 1 1 auto; accent-color: var(--wp-accent); cursor: ew-resize; }
</style>
</head>
''';
