// Copyright (c) 2026, the Dart project authors.  Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.

part of 'widget_preview.dart';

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
  if (webPreviewUri == null || webPreviewUri.isEmpty) {
    return null;
  }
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
  final fragmentParts = <String>[
    _embedFragmentParam,
    '${ParameterNames.previewId}=${Uri.encodeComponent(previewId)}',
    if (brightness == _brightnessLight || brightness == _brightnessDark)
      '${ParameterNames.brightness}=${Uri.encodeComponent(brightness!)}',
    if (width != null && width.isFinite && width > 0)
      '${ParameterNames.width}=${_formatCompactDouble(width)}',
    if (height != null && height.isFinite && height > 0)
      '${ParameterNames.height}=${_formatCompactDouble(height)}',
    if (textScaleFactor != null &&
        textScaleFactor.isFinite &&
        textScaleFactor > 0)
      '$_textScaleFragmentKey=${_formatCompactDouble(textScaleFactor)}',
  ];
  return '$baseUri#${fragmentParts.join('&')}';
}

String _formatCompactDouble(double value) {
  final intValue = value.toInt();
  return value == intValue ? '$intValue' : '$value';
}

String? _stripDataUriPrefix(String? imageBase64) {
  if (imageBase64 == null) return null;
  final commaIndex = imageBase64.indexOf(',');
  if (commaIndex != -1 && imageBase64.startsWith(_dataUriPrefix)) {
    return imageBase64.substring(commaIndex + 1);
  }
  return imageBase64;
}

bool _hasBlockingBuildOrLayoutError(List<Map<String, Object?>> diagnostics) =>
    diagnostics.any((diagnostic) {
      final phase = diagnostic[_phaseKey];
      return phase == _buildPhase || phase == _layoutPhase;
    });

bool _diagnosticsHaveErrors(List<Map<String, Object?>> diagnostics) =>
    diagnostics.any(
      (diagnostic) =>
          (diagnostic[_severityKey] as String? ?? _severityError) ==
          _severityError,
    );

Map<String, Object?> _buildGalleryErrorItem({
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
}) => {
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
  _diagnosticsKey: <Map<String, Object?>>[
    {_phaseKey: phase, _kindKey: kind, _summaryKey: summary},
  ],
};

List<Map<String, Object?>> _extractMapList(Object? rawList) =>
    switch (rawList) {
      final List<Object?> items => [
        for (final item in items)
          if (item is Map<String, Object?>) item,
      ],
      _ => <Map<String, Object?>>[],
    };

String _formatGallerySummaryText({
  required int deferredCount,
  required int errorCount,
  required List<Map<String, Object?>> items,
  required int skippedCount,
}) {
  if (items.isEmpty) {
    return 'No widget previews found.';
  }
  final cleanCount = items.length - errorCount - skippedCount;
  final skippedSuffix = skippedCount > 0 ? ', $skippedCount skipped' : '';
  final deferredSuffix = deferredCount > 0
      ? ', $deferredCount thumbnail(s) deferred to viewer'
      : '';
  final lines = <String>[
    'Rendered ${items.length} widget '
        'preview${items.length == 1 ? '' : 's'} '
        '($cleanCount clean, $errorCount with errors'
        '$skippedSuffix$deferredSuffix):',
    for (final item in items) _formatGalleryItemLine(item),
  ];
  return lines.join('\n');
}

String _formatGalleryItemLine(Map<String, Object?> item) {
  final previewId =
      (item[ParameterNames.previewId] as String?) ??
      (item[_idKey] as String?) ??
      '<unknown>';
  final name = item[ParameterNames.name] as String?;
  final group = item[_groupKey] as String?;
  final renderedWidth = item[_renderedWidthKey] as num?;
  final renderedHeight = item[_renderedHeightKey] as num?;
  final captureSkipped = item[_captureSkippedKey] as bool? ?? false;
  final hasErrors = item[_hasErrorsKey] as bool? ?? false;
  final diagnostics = _extractMapList(item[_diagnosticsKey]);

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
  if (!hasErrors) {
    if (diagnostics.isEmpty) {
      return '- `$previewId`$metaSuffix: ok';
    }
    final firstSummary = diagnostics.first[_summaryKey] as String?;
    final detail = firstSummary != null && firstSummary.isNotEmpty
        ? ' - $firstSummary'
        : '';
    return '- `$previewId`$metaSuffix: ok '
        '(${diagnostics.length} warning(s))$detail';
  }
  final firstSummary = diagnostics.isNotEmpty
      ? diagnostics.first[_summaryKey] as String?
      : null;
  final detail = firstSummary != null && firstSummary.isNotEmpty
      ? ' - $firstSummary'
      : '';
  return '- `$previewId`$metaSuffix: error '
      '(${diagnostics.length} diagnostic(s))$detail';
}

String _formatPreviewListText(List<Map<String, Object?>> previews) {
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
  final lines = <String>[
    'Found ${previews.length} widget '
        'preview${previews.length == 1 ? '' : 's'}:',
    for (final preview in previews) _formatPreviewEntryLine(preview),
    '',
    jsonEncode({_previewsKey: previews}),
  ];
  return lines.join('\n');
}

String _formatPreviewEntryLine(Map<String, Object?> preview) {
  final id = preview[_idKey] as String? ?? '<unknown>';
  final name = preview[ParameterNames.name] as String?;
  final group = preview[_groupKey] as String?;
  final width = preview[ParameterNames.width] as num?;
  final height = preview[ParameterNames.height] as num?;
  final brightness = preview[ParameterNames.brightness] as String?;
  final hasError = preview[_hasErrorKey] as bool? ?? false;
  final errorMessage = preview[_errorMessageKey] as String?;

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
  final suffix = details.isEmpty ? '' : ' (${details.join(', ')})';
  return '- `$id`$suffix';
}

String _formatCaptureSummaryText({
  required List<Map<String, Object?>> diagnostics,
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
  final lines = <String>[
    'Preview: `$previewId`$nameSuffix',
    if (renderedWidth != null && renderedHeight != null)
      'Size: ${renderedWidth}x$renderedHeight'
          '${pixelRatio != null ? ' @ ${pixelRatio}x' : ''}',
    'Status: $statusText',
    if (unchangedFromPrevious == true) 'Visual: unchanged from previous render',
    if (diagnostics.isNotEmpty) ...[
      'Diagnostics:',
      for (final diagnostic in diagnostics)
        '- [${diagnostic[_phaseKey] ?? 'unknown'}/'
            '${diagnostic[_kindKey] ?? 'unknown'}'
            '${diagnostic[_severityKey] == _severityWarning ? ' (warning)' //
                  : ''}'
            '] ${diagnostic[_summaryKey] ?? jsonEncode(diagnostic)}',
      jsonEncode(diagnostics),
    ],
  ];
  return lines.join('\n');
}

CallToolResult _errorResultFromException(
  Object error, {
  required String context,
}) {
  switch (error) {
    case _UnsupportedFlutterVersionException() ||
        _LegacySessionCollisionException():
      return CallToolResult(
        isError: true,
        content: [Content.text(text: '$error')],
      )..failureReason = CallToolFailureReason.wrappedServiceIssue;
    case _TransientScaffoldDisappearedException(:final cause) ||
        _DisappearedServiceRpcException(:final cause):
      return CallToolResult(
        isError: true,
        content: [
          Content.text(text: 'RPC error (${cause.code}): ${cause.message}'),
        ],
      )..failureReason = CallToolFailureReason.rpcError;
    case final RpcException rpcError:
      return CallToolResult(
        isError: true,
        content: [
          Content.text(
            text: 'RPC error (${rpcError.code}): ${rpcError.message}',
          ),
        ],
      )..failureReason = CallToolFailureReason.rpcError;
    default:
      final reason = switch (error) {
        TimeoutException() ||
        _ScaffoldConnectTimeoutException() => CallToolFailureReason.timeout,
        ProcessException() => CallToolFailureReason.processException,
        WebSocketException() => CallToolFailureReason.webSocketException,
        ArgumentError() => CallToolFailureReason.argumentError,
        _HeadlessStartupException() => CallToolFailureReason.nonZeroExitCode,
        _ => CallToolFailureReason.unhandledError,
      };
      return CallToolResult(
        isError: true,
        content: [Content.text(text: '$context: $error')],
      )..failureReason = reason;
  }
}

CallToolResult _externalSessionUnresponsiveResult({
  required Object cause,
  required String context,
  required String normalizedRoot,
}) {
  final reason = switch (cause) {
    TimeoutException() => CallToolFailureReason.timeout,
    RpcException() => CallToolFailureReason.rpcError,
    WebSocketException() => CallToolFailureReason.webSocketException,
    _ => CallToolFailureReason.wrappedServiceIssue,
  };
  return CallToolResult(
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
  )..failureReason = reason;
}
