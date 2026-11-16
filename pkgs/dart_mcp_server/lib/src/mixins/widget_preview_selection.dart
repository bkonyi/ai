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
const _getSelectionMethod = 'getSelection';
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
const _setSelectionMethod = 'setSelection';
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

typedef _KnownPreviewServiceTarget = ({
  DartToolingDaemon dtd,
  Set<String> methods,
  String previewService,
});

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
    final resolvedProjectRoot = normalizedRoot;
    final updatedAt = DateTime.now().toUtc().toIso8601String();

    final acknowledgedTimestamps = resolvedProjectRoot == null
        ? const <String>{}
        : await _syncSelectionToActiveDtdSessions(
            metadataSelections: [
              for (final entry in entries) entry.dtdMetadata,
            ],
            normalizedProjectRoot: resolvedProjectRoot,
            updatedAt: updatedAt,
          );

    final snapshot = _StoredPreviewSelectionSnapshot(
      acknowledgedDtdUpdatedAtValues: acknowledgedTimestamps,
      entries: entries,
      projectRoot: resolvedProjectRoot,
      updatedAt: updatedAt,
    );
    if (resolvedProjectRoot != null) {
      final rootKey = _rootCacheKey(resolvedProjectRoot);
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
      _projectRootKey: ?resolvedProjectRoot,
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
  /// 3. Unscoped multi-root snapshot (skips DTD queries to avoid cross-project
  ///    leaks).
  Future<ReadResourceResult> _readWidgetPreviewSelectionResource(
    ReadResourceRequest request,
  ) async {
    final singleKnownRoot = await _tryResolveSingleKnownRootPath();
    final _StoredPreviewSelectionSnapshot? localSnapshot;
    final String? targetProjectRoot;
    if (singleKnownRoot != null) {
      final rootKey = _rootCacheKey(singleKnownRoot);
      localSnapshot = _selectionSnapshotsByRootKey[rootKey];
      targetProjectRoot = localSnapshot?.projectRoot ?? singleKnownRoot;
    } else if (_lastSelectionRootKey case final String rootKey) {
      localSnapshot = _selectionSnapshotsByRootKey[rootKey];
      targetProjectRoot = localSnapshot?.projectRoot;
    } else {
      localSnapshot = _unscopedSelectionSnapshot;
      targetProjectRoot = null;
    }

    final remoteSnapshot = targetProjectRoot == null
        ? null
        : await _fetchNewestKnownDtdSelectionSnapshot(
            normalizedProjectRoot: targetProjectRoot,
          );
    final selectedSnapshot =
        remoteSnapshot != null &&
            _isRemoteSnapshotNewer(
              localSnapshot: localSnapshot,
              remoteSnapshot: remoteSnapshot,
            )
        ? remoteSnapshot
        : localSnapshot;

    final entries =
        selectedSnapshot?.entries ?? const <_StoredPreviewSelectionEntry>[];
    final jsonPayload = <String, Object?>{
      _countKey: entries.length,
      _updatedAtKey: ?selectedSnapshot?.updatedAt,
      _projectRootKey: ?selectedSnapshot?.projectRoot,
      ParameterNames.selections: [
        for (final entry in entries) entry.resourceJson,
      ],
    };

    final contents = <ResourceContents>[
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
    ];
    return ReadResourceResult(contents: contents);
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
    final paths = await _approvedKnownRootPaths();
    return paths.length == 1 ? paths.single : null;
  }

  Future<List<String>> _approvedKnownRootPaths() async {
    final List<Root> currentKnownRoots;
    try {
      currentKnownRoots = await roots;
    } on Object {
      return const <String>[];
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
    return resolvedPaths;
  }

  Future<List<_KnownPreviewServiceTarget>> _knownPreviewServiceTargets({
    required String targetRootKey,
  }) async {
    final targets = <_KnownPreviewServiceTarget>[];
    for (final MapEntry(key: rootKey, value: headless)
        in _headlessSessions.entries) {
      if (headless.disposed || headless.dtd.isClosed) continue;
      if (rootKey != targetRootKey) continue;
      targets.add((
        dtd: headless.dtd,
        methods: const <String>{},
        previewService: headless.previewService,
      ));
    }

    final openDtds = [
      for (final dtd in _connectedDtds)
        if (!dtd.isClosed) dtd,
    ];
    final matchedGroups = await Future.wait(
      openDtds.map(
        (dtd) => _matchingPreviewServices(dtd, targetRootKey: targetRootKey),
      ),
    );
    for (final group in matchedGroups) {
      targets.addAll(group);
    }
    return targets;
  }

  Future<List<_KnownPreviewServiceTarget>> _matchingPreviewServices(
    DartToolingDaemon dtd, {
    required String targetRootKey,
  }) async {
    final RegisteredServicesResponse registered;
    try {
      registered = await dtd.getRegisteredServices().timeout(rpcTimeout);
    } on Object {
      return const <_KnownPreviewServiceTarget>[];
    }

    final candidates = [
      for (final service in registered.clientServices)
        if (_isWidgetPreviewServiceName(service.name)) service,
    ];
    final rootedPairs = await Future.wait(
      candidates.map(
        (service) async => (
          service,
          await _tryReadServiceProjectRoot(
            dtd,
            hasGetServiceInfo:
                service.methods.isEmpty ||
                service.methods.containsKey(_getServiceInfoMethod),
            serviceName: service.name,
          ),
        ),
      ),
    );

    return [
      for (final (service, serviceRoot) in rootedPairs)
        if (serviceRoot != null &&
            _rootCacheKey(_normalizeProjectRoot(serviceRoot)) == targetRootKey)
          (
            dtd: dtd,
            methods: service.methods.keys.toSet(),
            previewService: service.name,
          ),
    ];
  }

  Future<Set<String>> _syncSelectionToActiveDtdSessions({
    required List<Map<String, Object?>> metadataSelections,
    required String normalizedProjectRoot,
    required String updatedAt,
  }) async {
    final targetRootKey = _rootCacheKey(normalizedProjectRoot);
    final params = <String, Object?>{
      _projectRootKey: normalizedProjectRoot,
      _updatedAtKey: updatedAt,
      ParameterNames.selections: metadataSelections,
    };

    final knownTargets = await _knownPreviewServiceTargets(
      targetRootKey: targetRootKey,
    );
    if (knownTargets.isEmpty) {
      return const <String>{};
    }

    final ackResults = await Future.wait(
      knownTargets.map(
        (target) => _callSetSelectionBestEffort(
          dtd: target.dtd,
          params: params,
          previewService: target.previewService,
        ),
      ),
    );
    return ackResults.nonNulls.toSet();
  }

  Future<String?> _callSetSelectionBestEffort({
    required DartToolingDaemon dtd,
    required Map<String, Object?> params,
    required String previewService,
  }) async {
    try {
      final response = await dtd
          .call(previewService, _setSelectionMethod, params: params)
          .timeout(rpcTimeout);
      return switch (response.result[_updatedAtKey]) {
        final String ack when ack.isNotEmpty => ack,
        _ => null,
      };
    } on RpcException catch (e) {
      if (e.code != RpcErrorCodes.kMethodNotFound) {
        log(
          LoggingLevel.debug,
          '$previewService.$_setSelectionMethod failed (${e.code}): '
          '${e.message}',
        );
      }
    } on Object catch (e) {
      log(
        LoggingLevel.debug,
        '$previewService.$_setSelectionMethod failed: $e',
      );
    }
    return null;
  }

  /// Queries already-known headless and connected DTD preview sessions for
  /// [normalizedProjectRoot] without spawning subprocesses or mutating state.
  Future<_StoredPreviewSelectionSnapshot?>
  _fetchNewestKnownDtdSelectionSnapshot({
    required String normalizedProjectRoot,
  }) async {
    final targetRootKey = _rootCacheKey(normalizedProjectRoot);
    final knownTargets = await _knownPreviewServiceTargets(
      targetRootKey: targetRootKey,
    );
    if (knownTargets.isEmpty) return null;

    final candidates = await Future.wait(
      knownTargets.map((target) async {
        if (target.methods.isNotEmpty &&
            !target.methods.contains(_getSelectionMethod)) {
          return null;
        }
        return _tryReadSelectionFromService(
          dtd: target.dtd,
          normalizedProjectRoot: normalizedProjectRoot,
          previewService: target.previewService,
        );
      }),
    );

    _StoredPreviewSelectionSnapshot? newest;
    for (final candidate in candidates) {
      if (candidate != null &&
          _isRemoteSnapshotNewer(
            localSnapshot: newest,
            remoteSnapshot: candidate,
          )) {
        newest = candidate;
      }
    }
    return newest;
  }

  Future<_StoredPreviewSelectionSnapshot?> _tryReadSelectionFromService({
    required DartToolingDaemon dtd,
    required String normalizedProjectRoot,
    required String previewService,
  }) async {
    final DTDResponse response;
    try {
      response = await dtd
          .call(previewService, _getSelectionMethod)
          .timeout(rpcTimeout);
    } on RpcException {
      return null;
    } on Object catch (e) {
      log(
        LoggingLevel.debug,
        '$previewService.$_getSelectionMethod failed: $e',
      );
      return null;
    }

    final rawUpdatedAt = response.result[_updatedAtKey];
    if (rawUpdatedAt is! String || rawUpdatedAt.isEmpty) {
      return null;
    }
    if (DateTime.tryParse(rawUpdatedAt) == null) {
      return null;
    }
    final rawSelections = switch (response.result[ParameterNames.selections]) {
      final List<Object?> items => items,
      _ => const <Object?>[],
    };
    final (:entries, :errorMessage) = _parseSelectionEntries(rawSelections);
    if (errorMessage != null) {
      return null;
    }
    return _StoredPreviewSelectionSnapshot(
      entries: entries,
      projectRoot: normalizedProjectRoot,
      updatedAt: rawUpdatedAt,
    );
  }

  Future<String?> _tryReadServiceProjectRoot(
    DartToolingDaemon dtd, {
    required bool hasGetServiceInfo,
    required String serviceName,
  }) async {
    if (!hasGetServiceInfo) {
      return null;
    }
    try {
      final info = await dtd
          .call(serviceName, _getServiceInfoMethod)
          .timeout(rpcTimeout);
      final root = info.result[_projectRootKey];
      return root is String && root.isNotEmpty ? root : null;
    } on Object {
      return null;
    }
  }
}

CallToolResult _selectionArgumentError(String message) =>
    CallToolResult(content: [Content.text(text: message)], isError: true)
      ..failureReason = CallToolFailureReason.argumentError;

/// Returns `true` when [remoteSnapshot] from DTD `getSelection` supersedes
/// [localSnapshot].
///
/// `flutter_tools` `PreviewSelectionStore.updateSelections` stamps its own
/// monotonic server clock `updatedAt` and does not store PNG crop blobs.
/// Tracking the `updatedAt` token(s) acknowledged by `setSelection` ensures
/// local PNG crops remain available until an unacknowledged newer `/live`
/// selection is recorded in `PreviewSelectionStore`.
bool _isRemoteSnapshotNewer({
  required _StoredPreviewSelectionSnapshot? localSnapshot,
  required _StoredPreviewSelectionSnapshot remoteSnapshot,
}) {
  final remoteTime = DateTime.tryParse(remoteSnapshot.updatedAt)?.toUtc();
  if (remoteTime == null) return false;
  if (localSnapshot == null) return true;
  if (remoteSnapshot.updatedAt == localSnapshot.updatedAt ||
      localSnapshot.acknowledgedDtdUpdatedAtValues.contains(
        remoteSnapshot.updatedAt,
      )) {
    return false;
  }
  DateTime? latestAckTime;
  for (final ack in localSnapshot.acknowledgedDtdUpdatedAtValues) {
    final parsedAck = DateTime.tryParse(ack)?.toUtc();
    if (parsedAck != null &&
        (latestAckTime == null || parsedAck.isAfter(latestAckTime))) {
      latestAckTime = parsedAck;
    }
  }
  if (latestAckTime != null) {
    return remoteTime.isAfter(latestAckTime);
  }
  final localTime = DateTime.tryParse(localSnapshot.updatedAt)?.toUtc();
  if (localTime == null) return false;
  return remoteTime.isAfter(localTime);
}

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

    final parsedX = _extractOptionalRoundedInt(map[_xKey]);
    final parsedY = _extractOptionalRoundedInt(map[_yKey]);
    final parsedWidth = _extractOptionalNonNegativeInt(
      map[ParameterNames.width],
    );
    final parsedHeight = _extractOptionalNonNegativeInt(
      map[ParameterNames.height],
    );
    final parsedPreviewW = _extractOptionalNonNegativeInt(
      map[_previewWidthKey],
    );
    final parsedPreviewH = _extractOptionalNonNegativeInt(
      map[_previewHeightKey],
    );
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
    entries.add(
      _StoredPreviewSelectionEntry(
        brightness: brightness,
        croppedImageBase64: croppedImageBase64,
        height: kind == _pointKind ? 0 : (parsedHeight.value ?? 0),
        id: '$_selectionIdPrefix$index',
        index: index,
        kind: kind,
        previewHeight: parsedPreviewH.value ?? 0,
        previewId: previewId,
        previewName: previewName,
        previewWidth: parsedPreviewW.value ?? 0,
        textScale: parsedTextScale.value,
        widgets: widgets,
        width: kind == _pointKind ? 0 : (parsedWidth.value ?? 0),
        x: parsedX.value ?? 0,
        y: parsedY.value ?? 0,
        zoom: parsedZoom.value,
      ),
    );
  }
  return (entries: entries, errorMessage: null);
}

({String? errorMessage, List<_SelectedWidget>? items})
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
  final parsed = <_SelectedWidget>[];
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
    final x = _extractOptionalRoundedInt(rawWidget[_xKey]);
    final y = _extractOptionalRoundedInt(rawWidget[_yKey]);
    final width = _extractOptionalNonNegativeInt(
      rawWidget[ParameterNames.width],
    );
    final height = _extractOptionalNonNegativeInt(
      rawWidget[ParameterNames.height],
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
    parsed.add(
      _SelectedWidget(
        height: height.value!,
        key: keyVal is String && keyVal.isNotEmpty ? keyVal : null,
        text: textVal is String && textVal.isNotEmpty ? textVal : null,
        widget: widgetName,
        width: width.value!,
        x: x.value!,
        y: y.value!,
      ),
    );
  }
  return (errorMessage: null, items: parsed);
}

({bool valid, int? value}) _extractOptionalRoundedInt(Object? raw) =>
    switch (raw) {
      null => (valid: true, value: null),
      final num value when value.isFinite => (
        valid: true,
        value: value.round(),
      ),
      _ => (valid: false, value: null),
    };

({bool valid, int? value}) _extractOptionalNonNegativeInt(Object? raw) =>
    switch (raw) {
      null => (valid: true, value: null),
      final num value when value.isFinite && value.round() >= 0 => (
        valid: true,
        value: value.round(),
      ),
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
    this.acknowledgedDtdUpdatedAtValues = const <String>{},
    this.projectRoot,
  });

  final Set<String> acknowledgedDtdUpdatedAtValues;
  final List<_StoredPreviewSelectionEntry> entries;
  final String? projectRoot;
  final String updatedAt;
}

final class _StoredPreviewSelectionEntry {
  const _StoredPreviewSelectionEntry({
    required this.height,
    required this.id,
    required this.index,
    required this.kind,
    required this.previewHeight,
    required this.previewId,
    required this.previewWidth,
    required this.width,
    required this.x,
    required this.y,
    this.brightness,
    this.croppedImageBase64,
    this.previewName,
    this.textScale,
    this.widgets,
    this.zoom,
  });

  final String? brightness;
  final String? croppedImageBase64;
  final int height;
  final String id;
  final int index;
  final String kind;
  final int previewHeight;
  final String previewId;
  final String? previewName;
  final int previewWidth;
  final double? textScale;
  final List<_SelectedWidget>? widgets;
  final int width;
  final int x;
  final int y;
  final double? zoom;

  Map<String, Object?> get dtdMetadata => {
    _idKey: id,
    _indexKey: index,
    _kindKey: kind,
    ParameterNames.previewId: previewId,
    _previewNameKey: ?previewName,
    _xKey: x,
    _yKey: y,
    ParameterNames.width: width,
    ParameterNames.height: height,
    _previewWidthKey: previewWidth,
    _previewHeightKey: previewHeight,
    ParameterNames.brightness: ?brightness,
    _textScaleFragmentKey: ?textScale,
    _zoomKey: ?zoom,
    if (widgets case final List<_SelectedWidget> selectedWidgets)
      _widgetsKey: [for (final w in selectedWidgets) w.toJson()],
  };

  Map<String, Object?> get resourceJson => {
    ...dtdMetadata,
    if (croppedImageBase64 != null) ...{
      _hasCropKey: true,
      _cropUriKey:
          '${WidgetPreviewSupport.widgetPreviewSelectionUri}#crop-$index',
    },
  };
}

final class _SelectedWidget {
  const _SelectedWidget({
    required this.height,
    required this.widget,
    required this.width,
    required this.x,
    required this.y,
    this.key,
    this.text,
  });

  final int height;
  final String? key;
  final String? text;
  final String widget;
  final int width;
  final int x;
  final int y;

  Map<String, Object?> toJson() => {
    _widgetKey: widget,
    _keyKey: ?key,
    _textKey: ?text,
    _xKey: x,
    _yKey: y,
    ParameterNames.width: width,
    ParameterNames.height: height,
  };
}
