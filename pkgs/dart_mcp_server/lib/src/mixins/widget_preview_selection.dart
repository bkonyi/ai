// Copyright (c) 2026, the Dart project authors.  Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.

part of 'widget_preview.dart';

const _appVisibility = 'app';
const _brightnessDefault = 'default';
const _countKey = 'count';
const _cropCountKey = 'cropCount';
const _croppedImageBase64Key = 'croppedImageBase64';
const _cropUriKey = 'cropUri';
const _hasCropKey = 'hasCrop';
const _indexKey = 'index';
const _jsonMimeType = 'application/json';
const _keyKey = 'key';
const _maxSelectionCount = 32;
const _maxSingleCropBytes = 4 * 1024 * 1024;
const _maxTotalCropBytes = 16 * 1024 * 1024;
const _maxWidgetsPerSelection = 12;
const _pointKind = 'point';
const _previewHeightKey = 'previewHeight';
const _previewNameKey = 'previewName';
const _previewWidthKey = 'previewWidth';
const _regionKind = 'region';
const _selectionIdPrefix = 'sel-';
const _textKey = 'text';
const _updatedAtKey = 'updatedAt';
const _visibilityKey = 'visibility';
const _widgetKey = 'widget';
const _widgetsKey = 'widgets';
const _xKey = 'x';
const _yKey = 'y';
const _zoomKey = 'zoom';
const _pngSignatureBytes = <int>[
  0x89,
  0x50,
  0x4E,
  0x47,
  0x0D,
  0x0A,
  0x1A,
  0x0A,
];

/// Validated selection entry stored in memory for
/// [WidgetPreviewSupport.widgetPreviewSelectionUri].
typedef _StoredSelectionEntry = ({
  String? croppedImageBase64,
  int index,
  Map<String, Object?> resourceJson,
});

/// Timestamped batch of validated selection entries scoped to a project root.
typedef _StoredSelectionSnapshot = ({
  List<_StoredSelectionEntry> entries,
  String? projectRoot,
  String updatedAt,
});

/// Persistence and MCP resource serving for interactive widget preview region
/// and point selections.
extension _WidgetPreviewSelectionMethods on WidgetPreviewSupport {
  /// Validates and stores selections submitted by the MCP App viewer via
  /// [WidgetPreviewSupport.saveWidgetPreviewSelectionTool].
  Future<CallToolResult> _saveWidgetPreviewSelection(
    CallToolRequest request,
  ) async {
    final args = request.arguments ?? const <String, Object?>{};
    final rawSelections = args[ParameterNames.selections];
    if (rawSelections is! List<Object?>) {
      return _selectionArgumentError(
        'Invalid `${ParameterNames.selections}` argument: expected a list of '
        'selection objects.',
      );
    }
    if (rawSelections.length > _maxSelectionCount) {
      return _selectionArgumentError(
        '`${ParameterNames.selections}` exceeds maximum of $_maxSelectionCount '
        'entries (${rawSelections.length}).',
      );
    }
    final rawProjectRoot = args[ParameterNames.projectRoot];
    if (rawProjectRoot != null && rawProjectRoot is! String) {
      return _selectionArgumentError(
        'Invalid `${ParameterNames.projectRoot}` argument: expected a string '
        'path or file URI.',
      );
    }

    final (:entries, :errorMessage) = _parseSelectionEntries(rawSelections);
    if (errorMessage != null) return _selectionArgumentError(errorMessage);

    final (:normalizedRoot, :errorResult) = await _resolveSelectionProjectRoot(
      rawProjectRoot as String?,
    );
    if (errorResult != null) return errorResult;

    final updatedAt = DateTime.now().toUtc().toIso8601String();
    final snapshot = (
      entries: entries,
      projectRoot: normalizedRoot,
      updatedAt: updatedAt,
    );
    if (normalizedRoot != null) {
      final rootKey = _rootCacheKey(normalizedRoot);
      _selectionSnapshotsByRootKey[rootKey] = snapshot;
      _lastSelectionRootKey = rootKey;
    } else {
      _unscopedSelectionSnapshot = snapshot;
      _lastSelectionRootKey = null;
    }

    final resultMap = <String, Object?>{
      _countKey: entries.length,
      _cropCountKey: entries.where((e) => e.croppedImageBase64 != null).length,
      _updatedAtKey: updatedAt,
      _projectRootKey: ?normalizedRoot,
    };
    return CallToolResult(
      content: [Content.text(text: jsonEncode(resultMap))],
      structuredContent: resultMap,
    );
  }

  /// Reads the latest saved widget preview selection JSON and crop PNG blobs.
  ///
  /// Root lookup order:
  /// 1. Single active workspace root (if `roots` has length 1).
  /// 2. Last explicitly saved project root.
  /// 3. Unscoped multi-root snapshot.
  Future<ReadResourceResult> _readWidgetPreviewSelectionResource(
    ReadResourceRequest request,
  ) async {
    final watch = Stopwatch()..start();
    final singleKnownRoot = await _tryResolveSingleKnownRootPath();
    final _StoredSelectionSnapshot? snapshot;
    if (singleKnownRoot != null) {
      snapshot = _selectionSnapshotsByRootKey[_rootCacheKey(singleKnownRoot)];
    } else if (_lastSelectionRootKey case final String rootKey) {
      snapshot = _selectionSnapshotsByRootKey[rootKey];
    } else {
      snapshot = _unscopedSelectionSnapshot;
    }

    final entries = snapshot?.entries ?? const <_StoredSelectionEntry>[];
    final jsonPayload = <String, Object?>{
      _countKey: entries.length,
      _updatedAtKey: ?snapshot?.updatedAt,
      _projectRootKey: ?snapshot?.projectRoot,
      ParameterNames.selections: [for (final e in entries) e.resourceJson],
    };

    final result = ReadResourceResult(
      contents: [
        TextResourceContents(
          uri: WidgetPreviewSupport.widgetPreviewSelectionUri,
          mimeType: _jsonMimeType,
          text: jsonEncode(jsonPayload),
        ),
        for (final entry in entries)
          if (entry.croppedImageBase64 case final String cropBlob)
            BlobResourceContents(
              uri:
                  '${WidgetPreviewSupport.widgetPreviewSelectionUri}'
                  '#crop-${entry.index}',
              mimeType: _pngMimeType,
              blob: cropBlob,
            ),
      ],
    );
    watch.stop();
    _trySendReadResourceAnalytics(
      kind: .widgetPreviewSelection,
      length: result.contents.length,
      elapsedMilliseconds: watch.elapsedMilliseconds,
    );
    return result;
  }

  /// Resolves an optional `projectRoot` argument (or falls back to a single
  /// active workspace root) when storing selection snapshots.
  Future<({CallToolResult? errorResult, String? normalizedRoot})>
  _resolveSelectionProjectRoot(String? rawRoot) async {
    final trimmed = rawRoot?.trim();
    if (trimmed == null || trimmed.isEmpty) {
      return (
        errorResult: null,
        normalizedRoot: await _tryResolveSingleKnownRootPath(),
      );
    }
    if (trimmed.contains('\x00')) {
      return (
        errorResult: _rootError(
          'Invalid `${ParameterNames.projectRoot}`: NUL characters '
          'are not permitted.',
        ),
        normalizedRoot: null,
      );
    }
    final candidateUri = fileSystem.path.isAbsolute(trimmed)
        ? fileSystem.directory(trimmed).uri.toString()
        : trimmed;
    final validated = await _validateAndNormalizeRoot({
      ParameterNames.root: candidateUri,
    });
    return validated.errorResult != null
        ? (errorResult: validated.errorResult, normalizedRoot: null)
        : (errorResult: null, normalizedRoot: validated.normalizedRoot);
  }

  /// Returns the normalized path of the sole registered workspace root when
  /// exactly one valid local root is active, or `null` otherwise.
  Future<String?> _tryResolveSingleKnownRootPath() async {
    final List<Root> currentKnownRoots;
    try {
      currentKnownRoots = await roots;
    } on Object {
      return null;
    }
    final isWindowsStyle = fileSystem.path.style == p.Style.windows;
    final resolvedPaths = <String>[
      for (final root in currentKnownRoots)
        if (Uri.tryParse(root.uri) case final parsed?)
          if (_tryConvertFileUriToPath(parsed, isWindowsStyle: isWindowsStyle)
              case final path?)
            _normalizeProjectRoot(path),
    ];
    return resolvedPaths.length == 1 ? resolvedPaths.single : null;
  }
}

/// Builds an argument-validation error [CallToolResult] for selection tools.
CallToolResult _selectionArgumentError(String message) =>
    CallToolResult(content: [Content.text(text: message)], isError: true)
      ..failureReason = .argumentError;

/// Parses and validates raw selection objects, including PNG crop headers and
/// per-crop / total byte limits.
({List<_StoredSelectionEntry> entries, String? errorMessage})
_parseSelectionEntries(List<Object?> rawSelections) {
  final entries = <_StoredSelectionEntry>[];
  var totalCropBytes = 0;
  ({List<_StoredSelectionEntry> entries, String? errorMessage}) fail(
    String message,
  ) => (entries: const <_StoredSelectionEntry>[], errorMessage: message);

  for (var i = 0; i < rawSelections.length; i++) {
    final rawItem = rawSelections[i];
    if (rawItem is! Map<Object?, Object?>) {
      return fail('Invalid selection at index $i: expected an object.');
    }
    final map = <String, Object?>{
      for (final MapEntry(:key, :value) in rawItem.entries)
        if (key is String) key: value,
    };

    final kind = switch (map[_kindKey]) {
      null || _regionKind => _regionKind,
      _pointKind => _pointKind,
      _ => null,
    };
    if (kind == null) {
      return fail(
        'Invalid `$_kindKey` at selection index $i: expected "$_regionKind" or '
        '"$_pointKind".',
      );
    }

    final rawPreviewId = map[ParameterNames.previewId];
    if (rawPreviewId != null && rawPreviewId is! String) {
      return fail(
        'Invalid `${ParameterNames.previewId}` at selection index $i: '
        'expected a string.',
      );
    }
    final rawPreviewName = map[_previewNameKey];
    if (rawPreviewName != null && rawPreviewName is! String) {
      return fail(
        'Invalid `$_previewNameKey` at selection index $i: expected a string.',
      );
    }

    final parsedX = _extractOptionalInt(map[_xKey]);
    final parsedY = _extractOptionalInt(map[_yKey]);
    final parsedWidth = _extractOptionalInt(map[ParameterNames.width], min: 0);
    final parsedHeight = _extractOptionalInt(
      map[ParameterNames.height],
      min: 0,
    );
    final parsedPreviewW = _extractOptionalInt(map[_previewWidthKey], min: 0);
    final parsedPreviewH = _extractOptionalInt(map[_previewHeightKey], min: 0);
    if (!parsedX.valid ||
        !parsedY.valid ||
        !parsedWidth.valid ||
        !parsedHeight.valid ||
        !parsedPreviewW.valid ||
        !parsedPreviewH.valid) {
      return fail(
        'Invalid numeric coordinate field at selection index $i: expected '
        'finite numbers (and non-negative dimensions).',
      );
    }

    final rawBrightness = map[ParameterNames.brightness];
    if (rawBrightness != null &&
        rawBrightness != _brightnessLight &&
        rawBrightness != _brightnessDark &&
        rawBrightness != _brightnessDefault &&
        rawBrightness != '') {
      return fail(
        'Invalid `${ParameterNames.brightness}` at selection index $i: '
        'expected "$_brightnessLight", "$_brightnessDark", or '
        '"$_brightnessDefault".',
      );
    }
    final brightness = switch (rawBrightness) {
      _brightnessLight => _brightnessLight,
      _brightnessDark => _brightnessDark,
      _ => null,
    };

    final parsedTextScale = _extractOptionalPositiveDouble(
      map[_textScaleFragmentKey] ?? map[ParameterNames.textScaleFactor],
    );
    final parsedZoom = _extractOptionalPositiveDouble(map[_zoomKey]);
    if (!parsedTextScale.valid || !parsedZoom.valid) {
      return fail(
        'Invalid scale or zoom field at selection index $i: expected positive '
        'finite numbers.',
      );
    }

    final (items: widgets, errorMessage: widgetError) =
        _parseOptionalSelectedWidgets(map[_widgetsKey], selectionIndex: i);
    if (widgetError != null) return fail(widgetError);

    final rawCrop = map[_croppedImageBase64Key];
    String? croppedImageBase64;
    if (rawCrop != null) {
      if (rawCrop is! String) {
        return fail(
          'Invalid `$_croppedImageBase64Key` at selection index $i: expected '
          'a base64 string.',
        );
      }
      if (kind != _regionKind) {
        return fail(
          'Invalid `$_croppedImageBase64Key` at selection index $i: only '
          '"$_regionKind" selections may include a cropped image.',
        );
      }
      final validatedPng = _validatePngBase64(rawCrop);
      if (validatedPng == null) {
        return fail(
          'Invalid `$_croppedImageBase64Key` at selection index $i: '
          'expected valid base64-encoded PNG bytes.',
        );
      }
      final (:base64Data, :byteLength) = validatedPng;
      if (byteLength > _maxSingleCropBytes) {
        return fail(
          'Cropped PNG at selection index $i exceeds '
          '$_maxSingleCropBytes bytes ($byteLength bytes).',
        );
      }
      if (totalCropBytes + byteLength > _maxTotalCropBytes) {
        return fail(
          'Total cropped PNG payload exceeds $_maxTotalCropBytes bytes.',
        );
      }
      totalCropBytes += byteLength;
      croppedImageBase64 = base64Data;
    }

    final index = entries.length + 1;
    entries.add((
      croppedImageBase64: croppedImageBase64,
      index: index,
      resourceJson: <String, Object?>{
        _idKey: '$_selectionIdPrefix$index',
        _indexKey: index,
        _kindKey: kind,
        ParameterNames.previewId: rawPreviewId is String ? rawPreviewId : '',
        if (rawPreviewName is String && rawPreviewName.isNotEmpty)
          _previewNameKey: rawPreviewName,
        _xKey: parsedX.value ?? 0,
        _yKey: parsedY.value ?? 0,
        ParameterNames.width: kind == _pointKind ? 0 : (parsedWidth.value ?? 0),
        ParameterNames.height: kind == _pointKind
            ? 0
            : (parsedHeight.value ?? 0),
        _previewWidthKey: parsedPreviewW.value ?? 0,
        _previewHeightKey: parsedPreviewH.value ?? 0,
        ParameterNames.brightness: ?brightness,
        _textScaleFragmentKey: ?parsedTextScale.value,
        _zoomKey: ?parsedZoom.value,
        _widgetsKey: ?widgets,
        if (croppedImageBase64 != null) ...{
          _hasCropKey: true,
          _cropUriKey:
              '${WidgetPreviewSupport.widgetPreviewSelectionUri}#crop-$index',
        },
      },
    ));
  }
  return (entries: entries, errorMessage: null);
}

/// Parses and validates the optional `widgets` metadata list attached to a
/// selection entry.
({String? errorMessage, List<Map<String, Object?>>? items})
_parseOptionalSelectedWidgets(
  Object? rawWidgets, {
  required int selectionIndex,
}) {
  if (rawWidgets == null) return (errorMessage: null, items: null);
  if (rawWidgets is! List<Object?>) {
    return (
      errorMessage:
          'Invalid `$_widgetsKey` at selection index $selectionIndex: '
          'expected a list of widget objects.',
      items: null,
    );
  }
  if (rawWidgets.length > _maxWidgetsPerSelection) {
    return (
      errorMessage:
          '`$_widgetsKey` at selection index $selectionIndex exceeds maximum '
          'of $_maxWidgetsPerSelection entries.',
      items: null,
    );
  }
  final parsed = <Map<String, Object?>>[];
  for (var j = 0; j < rawWidgets.length; j++) {
    final rawWidget = rawWidgets[j];
    if (rawWidget is! Map<Object?, Object?>) {
      return (
        errorMessage:
            'Invalid widget entry $j at selection index $selectionIndex: '
            'expected an object.',
        items: null,
      );
    }
    final widgetName = rawWidget[_widgetKey];
    final keyVal = rawWidget[_keyKey];
    final textVal = rawWidget[_textKey];
    final x = _extractOptionalInt(rawWidget[_xKey]).value;
    final y = _extractOptionalInt(rawWidget[_yKey]).value;
    final width = _extractOptionalInt(
      rawWidget[ParameterNames.width],
      min: 0,
    ).value;
    final height = _extractOptionalInt(
      rawWidget[ParameterNames.height],
      min: 0,
    ).value;
    if (widgetName is! String ||
        widgetName.isEmpty ||
        (keyVal != null && keyVal is! String) ||
        (textVal != null && textVal is! String) ||
        x == null ||
        y == null ||
        width == null ||
        height == null) {
      return (
        errorMessage:
            'Invalid widget entry $j at selection index $selectionIndex.',
        items: null,
      );
    }
    parsed.add({
      _widgetKey: widgetName,
      if (keyVal is String && keyVal.isNotEmpty) _keyKey: keyVal,
      if (textVal is String && textVal.isNotEmpty) _textKey: textVal,
      _xKey: x,
      _yKey: y,
      ParameterNames.width: width,
      ParameterNames.height: height,
    });
  }
  return (errorMessage: null, items: parsed);
}

/// Extracts an optional finite number rounded to an `int` (enforcing [min]
/// when provided), marking non-numeric or out-of-range values invalid.
({bool valid, int? value}) _extractOptionalInt(Object? raw, {int? min}) =>
    switch (raw) {
      null => (valid: true, value: null),
      final num v when v.isFinite && (min == null || v.round() >= min) => (
        valid: true,
        value: v.round(),
      ),
      _ => (valid: false, value: null),
    };

/// Extracts an optional positive finite `double`, marking non-numeric or
/// non-positive values invalid.
({bool valid, double? value}) _extractOptionalPositiveDouble(Object? raw) =>
    switch (raw) {
      null => (valid: true, value: null),
      final num v when v.isFinite && v > 0 => (
        valid: true,
        value: v.toDouble(),
      ),
      _ => (valid: false, value: null),
    };

/// Decodes [rawBase64] (after stripping any `data:` prefix), verifies the
/// 8-byte PNG header signature, and returns normalized base64 plus byte length.
({String base64Data, int byteLength})? _validatePngBase64(String rawBase64) {
  final stripped = _stripDataUriPrefix(rawBase64)?.trim();
  if (stripped == null || stripped.isEmpty) return null;
  try {
    final decoded = base64.decode(stripped);
    if (decoded.length < _pngSignatureBytes.length) return null;
    for (var i = 0; i < _pngSignatureBytes.length; i++) {
      if (decoded[i] != _pngSignatureBytes[i]) return null;
    }
    return (base64Data: base64Encode(decoded), byteLength: decoded.length);
  } on FormatException {
    return null;
  }
}
