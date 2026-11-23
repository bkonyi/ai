// Copyright (c) 2026, the Dart project authors.  Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.

part of 'widget_preview.dart';

/// Zero-cost typed view over a preview metadata entry returned by
/// `listPreviews`.
extension type const _PreviewEntry.fromMap(Map<String, Object?> _value)
    implements Map<String, Object?> {
  /// Primary `id` field reported by `listPreviews`.
  String? get id => _value[_idKey] as String?;

  /// Optional display name from `@Preview(name: ...)`.
  String? get name => _value[ParameterNames.name] as String?;

  /// Optional preview group name from `@Preview(group: ...)`.
  String? get group => _value[_groupKey] as String?;

  /// Configured logical width from `@Preview(size: ...)`, if any.
  num? get width => _value[ParameterNames.width] as num?;

  /// Configured logical height from `@Preview(size: ...)`, if any.
  num? get height => _value[ParameterNames.height] as num?;

  /// Configured brightness override (`light` or `dark`), if any.
  String? get brightness => _value[ParameterNames.brightness] as String?;

  /// Whether this preview declaration failed to compile.
  bool get hasError => _value[_hasErrorKey] == true;

  /// Compile error message associated with this preview, if [hasError] is true.
  String? get errorMessage => _value[_errorMessageKey] as String?;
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
