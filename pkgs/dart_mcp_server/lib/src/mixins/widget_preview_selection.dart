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

extension _WidgetPreviewSelectionMethods on WidgetPreviewSupport {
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

    final String? rawProjectRoot;
    switch (args[ParameterNames.projectRoot]) {
      case final String? value:
        rawProjectRoot = value;
      default:
        return _selectionArgumentError(
          'Invalid `${ParameterNames.projectRoot}` argument: expected a string '
          'path or file URI.',
        );
    }

    final (:entries, :errorMessage) = _parseSelectionEntries(rawSelections);
    if (errorMessage != null) {
      return _selectionArgumentError(errorMessage);
    }

    final (:normalizedRoot, :errorResult) = await _resolveSelectionProjectRoot(
      rawProjectRoot,
    );
    if (errorResult != null) {
      return errorResult;
    }

    final updatedAt = DateTime.now().toUtc().toIso8601String();
    final snapshot = _StoredPreviewSelectionSnapshot(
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

    final cropCount = entries
        .where((entry) => entry.croppedImageBase64 != null)
        .length;
    final resultMap = <String, Object?>{
      _countKey: entries.length,
      _cropCountKey: cropCount,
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
    final _StoredPreviewSelectionSnapshot? snapshot;
    if (singleKnownRoot != null) {
      snapshot = _selectionSnapshotsByRootKey[_rootCacheKey(singleKnownRoot)];
    } else if (_lastSelectionRootKey case final String rootKey) {
      snapshot = _selectionSnapshotsByRootKey[rootKey];
    } else {
      snapshot = _unscopedSelectionSnapshot;
    }

    final entries = snapshot?.entries ?? const <_StoredPreviewSelectionEntry>[];
    final jsonPayload = <String, Object?>{
      _countKey: entries.length,
      _updatedAtKey: ?snapshot?.updatedAt,
      _projectRootKey: ?snapshot?.projectRoot,
      ParameterNames.selections: [
        for (final entry in entries) entry.resourceJson,
      ],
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
      kind: ResourceKind.widgetPreviewSelection,
      length: result.contents.length,
      elapsedMilliseconds: watch.elapsedMilliseconds,
    );
    return result;
  }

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
        errorResult: CallToolResult(
          content: [
            TextContent(
              text:
                  'Invalid `${ParameterNames.projectRoot}`: NUL characters '
                  'are not permitted.',
            ),
          ],
          isError: true,
        )..failureReason = CallToolFailureReason.invalidRootPath,
        normalizedRoot: null,
      );
    }
    final candidateUri = fileSystem.path.isAbsolute(trimmed)
        ? fileSystem.directory(trimmed).uri.toString()
        : trimmed;
    return switch (await _validateAndNormalizeRoot({
      ParameterNames.root: candidateUri,
    })) {
      _InvalidRootResult(:final errorResult) => (
        errorResult: errorResult,
        normalizedRoot: null,
      ),
      _ValidRootResult(:final normalizedRoot) => (
        errorResult: null,
        normalizedRoot: normalizedRoot,
      ),
    };
  }

  Future<String?> _tryResolveSingleKnownRootPath() async {
    final List<Root> currentKnownRoots;
    try {
      currentKnownRoots = await roots;
    } on Object {
      return null;
    }
    final isWindowsStyle = fileSystem.path.style == p.Style.windows;
    final resolvedPaths = <String>[];
    for (final root in currentKnownRoots) {
      final parsed = Uri.tryParse(root.uri);
      if (parsed == null) continue;
      final path = _tryConvertFileUriToPath(
        parsed,
        isWindowsStyle: isWindowsStyle,
      );
      if (path != null) {
        resolvedPaths.add(_normalizeProjectRoot(path));
      }
    }
    return resolvedPaths.length == 1 ? resolvedPaths.single : null;
  }
}

CallToolResult _selectionArgumentError(String message) =>
    CallToolResult(content: [Content.text(text: message)], isError: true)
      ..failureReason = CallToolFailureReason.argumentError;

({List<_StoredPreviewSelectionEntry> entries, String? errorMessage})
_parseSelectionEntries(List<Object?> rawSelections) {
  final entries = <_StoredPreviewSelectionEntry>[];
  var totalCropBytes = 0;

  ({List<_StoredPreviewSelectionEntry> entries, String? errorMessage}) fail(
    String message,
  ) => (entries: const <_StoredPreviewSelectionEntry>[], errorMessage: message);

  for (var i = 0; i < rawSelections.length; i++) {
    final rawItem = rawSelections[i];
    if (rawItem is! Map<Object?, Object?>) {
      return fail('Invalid selection at index $i: expected an object.');
    }
    final map = <String, Object?>{
      for (final MapEntry(:key, :value) in rawItem.entries)
        if (key is String) key: value,
    };

    final rawKind = map[_kindKey];
    if (rawKind != null && rawKind != _regionKind && rawKind != _pointKind) {
      return fail(
        'Invalid `$_kindKey` at selection index $i: expected "$_regionKind" or '
        '"$_pointKind".',
      );
    }
    final kind = rawKind == _pointKind ? _pointKind : _regionKind;

    final rawPreviewId = map[ParameterNames.previewId];
    if (rawPreviewId != null && rawPreviewId is! String) {
      return fail(
        'Invalid `${ParameterNames.previewId}` at selection index $i: '
        'expected a string.',
      );
    }
    final previewId = rawPreviewId is String ? rawPreviewId : '';

    final rawPreviewName = map[_previewNameKey];
    if (rawPreviewName != null && rawPreviewName is! String) {
      return fail(
        'Invalid `$_previewNameKey` at selection index $i: expected a string.',
      );
    }
    final previewName = rawPreviewName is String && rawPreviewName.isNotEmpty
        ? rawPreviewName
        : null;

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
    if (widgetError != null) {
      return fail(widgetError);
    }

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
    final resourceJson = <String, Object?>{
      _idKey: '$_selectionIdPrefix$index',
      _indexKey: index,
      _kindKey: kind,
      ParameterNames.previewId: previewId,
      _previewNameKey: ?previewName,
      _xKey: parsedX.value ?? 0,
      _yKey: parsedY.value ?? 0,
      ParameterNames.width: kind == _pointKind ? 0 : (parsedWidth.value ?? 0),
      ParameterNames.height: kind == _pointKind ? 0 : (parsedHeight.value ?? 0),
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
    };
    entries.add(
      _StoredPreviewSelectionEntry(
        croppedImageBase64: croppedImageBase64,
        index: index,
        resourceJson: resourceJson,
      ),
    );
  }
  return (entries: entries, errorMessage: null);
}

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
    final x = _extractOptionalInt(rawWidget[_xKey]);
    final y = _extractOptionalInt(rawWidget[_yKey]);
    final width = _extractOptionalInt(rawWidget[ParameterNames.width], min: 0);
    final height = _extractOptionalInt(
      rawWidget[ParameterNames.height],
      min: 0,
    );
    if (widgetName is! String ||
        widgetName.isEmpty ||
        (keyVal != null && keyVal is! String) ||
        (textVal != null && textVal is! String) ||
        !x.valid ||
        x.value == null ||
        !y.valid ||
        y.value == null ||
        !width.valid ||
        width.value == null ||
        !height.valid ||
        height.value == null) {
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
      _xKey: x.value!,
      _yKey: y.value!,
      ParameterNames.width: width.value!,
      ParameterNames.height: height.value!,
    });
  }
  return (errorMessage: null, items: parsed);
}

({bool valid, int? value}) _extractOptionalInt(Object? raw, {int? min}) =>
    switch (raw) {
      null => (valid: true, value: null),
      final num value when value.isFinite => switch (value.round()) {
        final int rounded when min == null || rounded >= min => (
          valid: true,
          value: rounded,
        ),
        _ => (valid: false, value: null),
      },
      _ => (valid: false, value: null),
    };

({bool valid, double? value}) _extractOptionalPositiveDouble(Object? raw) =>
    switch (raw) {
      null => (valid: true, value: null),
      final num value when value.isFinite && value > 0 => (
        valid: true,
        value: value.toDouble(),
      ),
      _ => (valid: false, value: null),
    };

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

final class _StoredPreviewSelectionSnapshot {
  const _StoredPreviewSelectionSnapshot({
    required this.entries,
    required this.updatedAt,
    this.projectRoot,
  });

  final List<_StoredPreviewSelectionEntry> entries;
  final String? projectRoot;
  final String updatedAt;
}

final class _StoredPreviewSelectionEntry {
  const _StoredPreviewSelectionEntry({
    required this.index,
    required this.resourceJson,
    this.croppedImageBase64,
  });

  final String? croppedImageBase64;
  final int index;
  final Map<String, Object?> resourceJson;
}
