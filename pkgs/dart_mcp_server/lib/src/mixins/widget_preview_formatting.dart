// Copyright (c) 2026, the Dart project authors.  Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.

part of 'widget_preview.dart';

/// Zero-cost typed view over a widget preview diagnostic JSON object.
extension type const _PreviewDiagnostic.fromMap(Map<String, Object?> _value)
    implements Map<String, Object?> {
  factory _PreviewDiagnostic({
    required String kind,
    required String phase,
    required String summary,
    String? severity,
  }) => _PreviewDiagnostic.fromMap({
    _phaseKey: phase,
    _kindKey: kind,
    _severityKey: ?severity,
    _summaryKey: summary,
  });

  /// Diagnostic phase (for example, `compile`, `build`, `layout`, or `paint`).
  String? get phase => _value[_phaseKey] as String?;

  /// Diagnostic classification within [phase].
  String? get kind => _value[_kindKey] as String?;

  /// Diagnostic severity (`error` or `warning`), if explicitly specified.
  String? get severity => _value[_severityKey] as String?;

  /// Human-readable diagnostic summary message.
  String? get summary => _value[_summaryKey] as String?;

  /// Whether this diagnostic occurred during `build` or `layout`, preventing a
  /// meaningful paint snapshot.
  bool get isBlockingBuildOrLayout =>
      phase == _buildPhase || phase == _layoutPhase;

  /// Whether this diagnostic represents an error (defaulting to `error` when
  /// [severity] is omitted).
  bool get isError => (severity ?? _severityError) == _severityError;

  /// Whether this diagnostic has non-fatal `warning` severity.
  bool get isWarning => severity == _severityWarning;

  /// Returns a copy tagged with [variant] and a `[variant]` summary prefix.
  _PreviewDiagnostic withVariant(String variant) => _PreviewDiagnostic.fromMap({
    ..._value,
    _variantKey: variant,
    _summaryKey: '[$variant] ${summary ?? jsonEncode(_value)}',
  });
}

/// Zero-cost typed view over a preview metadata entry returned by
/// `listPreviews`.
extension type const _PreviewEntry.fromMap(Map<String, Object?> _value)
    implements Map<String, Object?> {
  /// Primary `id` field reported by `listPreviews`.
  String? get id => _value[_idKey] as String?;

  /// Canonical preview identifier resolved from `id` or `previewId`.
  ///
  /// `listPreviews` entries key canonical IDs under `id`, falling back to
  /// `previewId` when present.
  String? get resolvedId =>
      (_value[_idKey] as String?) ??
      (_value[ParameterNames.previewId] as String?);

  /// Optional display name from `@Preview(name: ...)`.
  String? get name => _value[ParameterNames.name] as String?;

  /// Optional preview group name from `@Preview(group: ...)`.
  String? get group => _value[_groupKey] as String?;

  /// Source top-level or static function name declaring the preview.
  String? get functionName => _value[_functionNameKey] as String?;

  /// Configured logical width from `@Preview(size: ...)`, if any.
  num? get width => _value[ParameterNames.width] as num?;

  /// Configured logical height from `@Preview(size: ...)`, if any.
  num? get height => _value[ParameterNames.height] as num?;

  /// Configured brightness override (`light` or `dark`), if any.
  String? get brightness => _value[ParameterNames.brightness] as String?;

  /// Configured text scale factor from `@Preview(textScaleFactor: ...)`, if
  /// any.
  double? get textScaleFactor =>
      (_value[ParameterNames.textScaleFactor] as num?)?.toDouble();

  /// Whether this preview declaration failed to compile.
  bool get hasError => _value[_hasErrorKey] == true;

  /// Compile error message associated with this preview, if [hasError] is true.
  String? get errorMessage => _value[_errorMessageKey] as String?;
}

/// Zero-cost typed view over a rendered or skipped item in gallery mode.
extension type const _GalleryPreviewItem.fromMap(Map<String, Object?> _value)
    implements Map<String, Object?> {
  /// Creates an error gallery item for a preview that failed compilation or
  /// capture.
  factory _GalleryPreviewItem.error({
    required String id,
    required String kind,
    required String phase,
    required String summary,
    String? errorMessage,
    String? functionName,
    String? group,
    bool hasCompileError = false,
    double? height,
    String? name,
    double? width,
  }) => _GalleryPreviewItem.fromMap({
    if (id.isNotEmpty) _idKey: id,
    ParameterNames.previewId: id,
    ParameterNames.name: ?name,
    _groupKey: ?group,
    _functionNameKey: ?functionName,
    ParameterNames.width: ?width,
    ParameterNames.height: ?height,
    if (hasCompileError) _hasErrorKey: true,
    _errorMessageKey: ?errorMessage,
    _hasErrorsKey: true,
    _diagnosticsKey: <_PreviewDiagnostic>[
      _PreviewDiagnostic(kind: kind, phase: phase, summary: summary),
    ],
  });

  /// Creates a gallery placeholder item when `galleryCaptureTimeout` expires
  /// before capturing remaining previews.
  factory _GalleryPreviewItem.skipped({
    required String id,
    required bool includeImage,
    String? functionName,
    String? group,
    double? height,
    String? name,
    double? width,
  }) => _GalleryPreviewItem.fromMap({
    _idKey: id,
    ParameterNames.previewId: id,
    ParameterNames.name: ?name,
    _groupKey: ?group,
    _functionNameKey: ?functionName,
    ParameterNames.width: ?width,
    ParameterNames.height: ?height,
    _captureSkippedKey: true,
    if (includeImage) _imageDeferredKey: true,
    _hasErrorsKey: false,
    _diagnosticsKey: const <_PreviewDiagnostic>[],
  });

  /// Canonical preview identifier for this gallery entry.
  ///
  /// Gallery items always populate `previewId` (even when `id` is omitted on
  /// empty-ID errors), falling back to `id`.
  String? get previewId =>
      (_value[ParameterNames.previewId] as String?) ??
      (_value[_idKey] as String?);

  /// Optional display name for this preview.
  String? get name => _value[ParameterNames.name] as String?;

  /// Optional group label for this preview.
  String? get group => _value[_groupKey] as String?;

  /// Rendered logical width, if captured.
  num? get renderedWidth => _value[_renderedWidthKey] as num?;

  /// Rendered logical height, if captured.
  num? get renderedHeight => _value[_renderedHeightKey] as num?;

  /// Whether capture was skipped because the gallery time budget expired.
  bool get captureSkipped => _value[_captureSkippedKey] == true;

  /// Whether this gallery item reported any error-severity diagnostics.
  bool get hasErrors => _value[_hasErrorsKey] == true;

  /// Extracts structured diagnostics recorded for this gallery item.
  List<_PreviewDiagnostic> extractDiagnostics() =>
      _extractDiagnostics(_value[_diagnosticsKey]);
}

/// Builds the embed URL resolved against [webPreviewUri] with encoded
/// fragment parameters (`embed=1`, `previewId`, and optional display
/// overrides).
String? _buildLivePreviewUrl({
  required String previewId,
  required String? webPreviewUri,
  String? brightness,
  double? height,
  double? textScaleFactor,
  double? width,
}) {
  if (webPreviewUri == null || webPreviewUri.isEmpty) return null;
  final parsedWebUri = Uri.tryParse(webPreviewUri);
  if (parsedWebUri == null ||
      !parsedWebUri.hasAuthority ||
      (parsedWebUri.scheme != _httpScheme &&
          parsedWebUri.scheme != _httpsScheme)) {
    return null;
  }
  final rawPath = parsedWebUri.path;
  final livePath =
      rawPath.endsWith('/$_liveSegment') || rawPath.endsWith('/$_liveSegment/')
      ? rawPath
      : '${rawPath.endsWith('/') ? rawPath : '$rawPath/'}$_liveSegment';
  final baseUri = Uri(
    scheme: parsedWebUri.scheme,
    userInfo: parsedWebUri.userInfo,
    host: parsedWebUri.host,
    port: parsedWebUri.hasPort ? parsedWebUri.port : null,
    path: livePath,
  );
  String fmtNum(double v) => v == v.toInt() ? '${v.toInt()}' : '$v';
  final fragmentParts = <String>[
    _embedFragmentParam,
    '${ParameterNames.previewId}=${Uri.encodeComponent(previewId)}',
    if (brightness == _brightnessLight || brightness == _brightnessDark)
      '${ParameterNames.brightness}=${Uri.encodeComponent(brightness!)}',
    if (width != null && width.isFinite && width > 0)
      '${ParameterNames.width}=${fmtNum(width)}',
    if (height != null && height.isFinite && height > 0)
      '${ParameterNames.height}=${fmtNum(height)}',
    if (textScaleFactor != null &&
        textScaleFactor.isFinite &&
        textScaleFactor > 0)
      '$_textScaleFragmentKey=${fmtNum(textScaleFactor)}',
  ];
  return '$baseUri#${fragmentParts.join('&')}';
}

/// Strips any leading `data:...;base64,` prefix from [imageBase64].
String? _stripDataUriPrefix(String? imageBase64) {
  if (imageBase64 == null) return null;
  final commaIndex = imageBase64.indexOf(',');
  return commaIndex != -1 && imageBase64.startsWith(_dataUriPrefix)
      ? imageBase64.substring(commaIndex + 1)
      : imageBase64;
}

/// Extracts valid JSON object maps from [rawList] as [_PreviewEntry] views.
List<_PreviewEntry> _extractPreviewEntries(Object? rawList) =>
    switch (rawList) {
      final List<Object?> items => [
        for (final item in items)
          if (item is Map<String, Object?>) _PreviewEntry.fromMap(item),
      ],
      _ => <_PreviewEntry>[],
    };

/// Extracts valid JSON object maps from [rawList] as [_PreviewDiagnostic]
/// views.
List<_PreviewDiagnostic> _extractDiagnostics(Object? rawList) =>
    switch (rawList) {
      final List<Object?> items => [
        for (final item in items)
          if (item is Map<String, Object?>) _PreviewDiagnostic.fromMap(item),
      ],
      _ => <_PreviewDiagnostic>[],
    };

/// Formats the human-readable summary text for a gallery render tool result.
String _formatGallerySummaryText({
  required int deferredCount,
  required int errorCount,
  required List<_GalleryPreviewItem> items,
  required int skippedCount,
}) {
  if (items.isEmpty) return 'No widget previews found.';
  final cleanCount = items.length - errorCount - skippedCount;
  final skippedSuffix = skippedCount > 0 ? ', $skippedCount skipped' : '';
  final deferredSuffix = deferredCount > 0
      ? ', $deferredCount thumbnail(s) deferred to viewer'
      : '';
  return [
    'Rendered ${items.length} widget preview${items.length == 1 ? '' : 's'} '
        '($cleanCount clean, $errorCount with errors'
        '$skippedSuffix$deferredSuffix):',
    for (final item in items) _formatGalleryItemLine(item),
  ].join('\n');
}

/// Formats a single bullet line in [_formatGallerySummaryText].
String _formatGalleryItemLine(_GalleryPreviewItem item) {
  final _GalleryPreviewItem(
    :captureSkipped,
    :group,
    :hasErrors,
    :name,
    previewId: rawPreviewId,
    :renderedHeight,
    :renderedWidth,
  ) = item;
  final previewId = rawPreviewId ?? '<unknown>';
  final diagnostics = item.extractDiagnostics();
  final meta = <String>[
    if (name != null && name.isNotEmpty) '"$name"',
    if (group != null && group.isNotEmpty) 'group: $group',
    if (renderedWidth != null && renderedHeight != null)
      '${renderedWidth}x$renderedHeight',
  ];
  final metaSuffix = meta.isEmpty ? '' : ' (${meta.join(', ')})';
  if (captureSkipped) {
    return '- `$previewId`$metaSuffix: not captured '
        '(gallery time budget exceeded; render individually)';
  }
  final firstSummary = diagnostics.firstOrNull?.summary;
  final detail = firstSummary != null && firstSummary.isNotEmpty
      ? ' - $firstSummary'
      : '';
  if (hasErrors) {
    return '- `$previewId`$metaSuffix: error '
        '(${diagnostics.length} diagnostic(s))$detail';
  }
  return diagnostics.isEmpty
      ? '- `$previewId`$metaSuffix: ok'
      : '- `$previewId`$metaSuffix: ok '
            '(${diagnostics.length} warning(s))$detail';
}

/// Formats the human-readable list output and trailing JSON block for
/// [WidgetPreviewSupport.listWidgetPreviewsTool].
String _formatPreviewListText(List<_PreviewEntry> previews) {
  if (previews.isEmpty) {
    return '''
No widget previews found.
Add a top-level public `@Preview` function to any Dart file under `lib/`:

```dart
import 'package:flutter/widget_previews.dart';

@Preview(name: 'My Widget')
Widget previewMyWidget() => const MyWidget();
```''';
  }
  return [
    'Found ${previews.length} widget '
        'preview${previews.length == 1 ? '' : 's'}:',
    for (final preview in previews) _formatPreviewEntryLine(preview),
    '',
    jsonEncode({_previewsKey: previews}),
  ].join('\n');
}

/// Formats a single preview declaration line in [_formatPreviewListText].
String _formatPreviewEntryLine(_PreviewEntry preview) {
  final _PreviewEntry(
    :brightness,
    :errorMessage,
    :group,
    :hasError,
    :height,
    id: rawId,
    :name,
    :width,
  ) = preview;
  final id = rawId ?? '<unknown>';
  final details = <String>[
    if (name != null && name.isNotEmpty) '"$name"',
    if (group != null && group.isNotEmpty) 'group: $group',
    if (width != null && height != null) '${width}x$height',
    if (brightness != null && brightness.isNotEmpty) brightness,
    if (hasError)
      errorMessage != null && errorMessage.isNotEmpty
          ? 'ERROR: $errorMessage'
          : 'ERROR',
  ];
  return details.isEmpty ? '- `$id`' : '- `$id` (${details.join(', ')})';
}

/// Formats the human-readable summary block for a single-preview capture.
String _formatCaptureSummaryText({
  required List<_PreviewDiagnostic> diagnostics,
  required bool hasErrors,
  required String? name,
  required double? pixelRatio,
  required String previewId,
  required double? renderedHeight,
  required double? renderedWidth,
  bool? unchangedFromPrevious,
}) {
  final nameSuffix = name != null && name.isNotEmpty ? ' ($name)' : '';
  final statusText = hasErrors
      ? 'error (${diagnostics.length} diagnostic(s))'
      : diagnostics.isNotEmpty
      ? 'ok (${diagnostics.length} warning(s))'
      : 'ok';
  return <String>[
    'Preview: `$previewId`$nameSuffix',
    if (renderedWidth != null && renderedHeight != null)
      'Size: ${renderedWidth}x$renderedHeight'
          '${pixelRatio != null ? ' @ ${pixelRatio}x' : ''}',
    'Status: $statusText',
    if (unchangedFromPrevious == true) 'Visual: unchanged from previous render',
    if (diagnostics.isNotEmpty) ...[
      'Diagnostics:',
      for (final d in diagnostics)
        '- [${d.phase ?? 'unknown'}/${d.kind ?? 'unknown'}'
            '${d.isWarning ? ' (warning)' : ''}] '
            '${d.summary ?? jsonEncode(d)}',
      jsonEncode(diagnostics),
    ],
  ].join('\n');
}

/// Maps [error] into an error [CallToolResult] tagged with an analytics
/// [CallToolFailureReason].
CallToolResult _errorResultFromException(
  Object error, {
  required String context,
}) {
  if (error is _UnsupportedFlutterVersionException) {
    return CallToolResult(
      isError: true,
      content: [Content.text(text: '$error')],
    )..failureReason = .wrappedServiceIssue;
  }
  final rpcCause = switch (error) {
    _ServiceDisappearedException(:final cause) => cause,
    final RpcException rpcError => rpcError,
    _ => null,
  };
  if (rpcCause != null) {
    return CallToolResult(
      isError: true,
      content: [
        Content.text(text: 'RPC error (${rpcCause.code}): ${rpcCause.message}'),
      ],
    )..failureReason = .rpcError;
  }
  return CallToolResult(
      isError: true,
      content: [Content.text(text: '$context: $error')],
    )
    ..failureReason = switch (error) {
      TimeoutException() || _ScaffoldConnectTimeoutException() => .timeout,
      ProcessException() => .processException,
      WebSocketException() => .webSocketException,
      ArgumentError() => .argumentError,
      _HeadlessStartupException() => .nonZeroExitCode,
      _ => .unhandledError,
    };
}

/// Builds an actionable error [CallToolResult] when an external IDE or browser
/// widget preview session is hung or disconnected.
CallToolResult _externalSessionUnresponsiveResult({
  required Object cause,
  required String context,
  required String normalizedRoot,
}) =>
    CallToolResult(
        isError: true,
        content: [
          Content.text(
            text:
                '$context: attached Flutter Widget Preview session for '
                '"$normalizedRoot" is unresponsive or disconnected ($cause). '
                'Reload or restart the Widget Previewer tab in your IDE or '
                'browser, or close it so dart_mcp_server can start a fresh '
                'headless session.',
          ),
        ],
      )
      ..failureReason = switch (cause) {
        TimeoutException() => .timeout,
        RpcException() => .rpcError,
        WebSocketException() => .webSocketException,
        _ => .wrappedServiceIssue,
      };
