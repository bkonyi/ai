// Copyright (c) 2026, the Dart project authors.  Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.

/// A mixin that provides tools for discovering, rendering, and managing Flutter
/// widget previews via the Dart Tooling Daemon (DTD).
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io'
    show
        InternetAddress,
        Platform,
        Process,
        ProcessException,
        ProcessResult,
        ProcessStartMode;

import 'package:dart_mcp/server.dart';
import 'package:dtd/dtd.dart';
import 'package:file/file.dart';
import 'package:json_rpc_2/json_rpc_2.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:web_socket/web_socket.dart';

import '../features_configuration.dart';
import '../utils/analytics.dart';
import '../utils/cli_utils.dart';
import '../utils/file_system.dart';
import '../utils/names.dart';
import '../utils/package_uris.dart';
import '../utils/process_manager.dart';
import '../utils/sdk.dart';
import 'dtd.dart';
import 'widget_preview_viewer_html.dart';

/// Signature for connecting to a Dart Tooling Daemon WebSocket [uri].
typedef DtdConnector = Future<DartToolingDaemon> Function(Uri uri);

const _allPreviewsWildcard = '*';
const _brightnessDark = 'dark';
const _brightnessLight = 'light';
const _buildPhase = 'build';
const _capturePhase = 'capture';
const _capturePreviewMethod = 'capturePreview';
const _captureSkippedKey = 'captureSkipped';
const _compileErrorKey = 'compileError';
const _compileErrorKind = 'compile_error';
const _compilePhase = 'compile';
const _compileSuccessKey = 'compileSuccess';
const _defaultGalleryCaptureTimeout = Duration(seconds: 45);
const _defaultHeadlessStartupTimeout = Duration(seconds: 90);
const _defaultScaffoldConnectTimeout = Duration(
  milliseconds: _defaultSyncTimeoutMs,
);
const _defaultScaffoldPollInterval = Duration(milliseconds: 50);
const _defaultStdioDrainTimeout = Duration(milliseconds: 250);
const _defaultSyncTimeoutMs = 30_000;
const _diagnosticsKey = 'diagnostics';
const _dtdUriKey = 'dtdUri';
const _errorCountKey = 'errorCount';
const _errorMessageKey = 'errorMessage';
const _errorPreviewCountKey = 'errorPreviewCount';
const _eventKey = 'event';
const _fileScheme = 'file';
const _flutterBatExecutable = 'flutter.bat';
const _flutterExecutable = 'flutter';
const _functionNameKey = 'functionName';
const _getServiceInfoMethod = 'getServiceInfo';
const _groupKey = 'group';
const _hasErrorKey = 'hasError';
const _hasErrorsKey = 'hasErrors';
const _headlessFlag = '--headless';
const _idKey = 'id';
const _imageBase64Key = 'imageBase64';
const _imageDeferredKey = 'imageDeferred';
const _isGalleryKey = 'isGallery';
const _kindKey = 'kind';
const _layoutPhase = 'layout';
const _legacySidecarTarget = 'flutter_widget_preview/live';
const _legacySidecarUriKey = 'legacySidecarUri';
const _lenientUtf8Decoder = Utf8Decoder(allowMalformed: true);
const _listFlag = '--list';
const _listPreviewsMethod = 'listPreviews';
const _liveSidecarTarget = 'flutter-widget-preview-live/live/live';
const _machineFlag = '--machine';
const _maxCollectedLogLines = 500;
const _maxInlineGalleryImageChars = 650_000;
const _mcpAppMimeType = 'text/html;profile=mcp-app';
const _minRemainingGalleryImageBudget = 8_192;
const _paramsKey = 'params';
const _phaseKey = 'phase';
const _pixelRatioKey = 'pixelRatio';
const _pngMimeType = 'image/png';
const _prefersBorderKey = 'prefersBorder';
const _previewScaffoldServicePrefix = 'PreviewScaffold';
const _previewServiceKey = 'previewService';
const _previewsKey = 'previews';
const _projectRootKey = 'projectRoot';
const _renderedHeightKey = 'renderedHeight';
const _renderedWidthKey = 'renderedWidth';
const _resourceUriKey = 'resourceUri';
const _rpcErrorKind = 'rpc_error';
const _scaffoldConnectedEvent = 'Connected';
const _scaffoldConnectedKey = 'scaffoldConnected';
const _scaffoldServiceKey = 'scaffoldService';
const _scaffoldStreamKey = 'scaffoldStream';
const _sidecarUriKey = 'sidecarUri';
const _startSubcommand = 'start';
const _stoppedKey = 'stopped';
const _summaryKey = 'summary';
const _syncPreviewsMethod = 'syncPreviews';
const _taskkillExecutable = 'taskkill';
const _taskkillForceFlag = '/F';
const _taskkillPidFlag = '/PID';
const _taskkillTreeFlag = '/T';
const _timeoutMsKey = 'timeoutMs';
const _toolingDaemonCommand = 'tooling-daemon';
const _totalCountKey = 'totalCount';
const _uiMetaKey = 'ui';
const _uriKey = 'uri';
const _urlKey = 'url';
const _webPreviewUriKey = 'webPreviewUri';
const _widgetPreviewCommand = 'widget-preview';
const _widgetPreviewInitializingEvent = 'widget_preview.initializing';
const _widgetPreviewScaffoldStreamPrefix = 'WidgetPreviewScaffold';
const _widgetPreviewServicePrefix = 'widget-preview';
const _widgetPreviewStartedEvent = 'widget_preview.started';
const _wsScheme = 'ws';
const _wssScheme = 'wss';
const _wsUriKey = 'wsUri';

final _dtdListWsUriPattern = RegExp(
  r'^\s*WS URI:\s*(\S+)\s*$',
  multiLine: true,
);

/// Adds tools for listing, rendering, and stopping Flutter widget previews.
base mixin WidgetPreviewSupport
    on
        ToolsSupport,
        LoggingSupport,
        ResourcesSupport,
        RootsTrackingSupport,
        DartToolingDaemonSupport
    implements ProcessManagerSupport, SdkSupport, FileSystemSupport {
  final _headlessSessions = <String, _HeadlessPreviewSession>{};
  final _pendingHeadlessSessions = <String, Future<_HeadlessPreviewSession>>{};
  final _startingAttempts = <String, _StartingHeadlessAttempt>{};
  bool _isShuttingDown = false;

  /// Connects to a DTD WebSocket URI. Overridable for testing.
  @visibleForTesting
  DtdConnector dtdConnector = DartToolingDaemon.connect;

  /// Whether the host platform uses Windows process semantics. Overridable for
  /// testing.
  @visibleForTesting
  bool isWindows = Platform.isWindows;

  /// Maximum total duration to spend sequentially capturing gallery previews
  /// before deferring remaining thumbnails to the MCP App viewer.
  @visibleForTesting
  Duration galleryCaptureTimeout = _defaultGalleryCaptureTimeout;

  /// Maximum duration to wait for `flutter widget-preview start --headless` to
  /// emit `widget_preview.started`.
  @visibleForTesting
  Duration headlessStartupTimeout = _defaultHeadlessStartupTimeout;

  /// Maximum duration to wait for the widget preview scaffold to connect to DTD
  /// and register `capturePreview`.
  @visibleForTesting
  Duration scaffoldConnectTimeout = _defaultScaffoldConnectTimeout;

  /// Polling interval used alongside DTD stream events while waiting for the
  /// widget preview scaffold to connect.
  @visibleForTesting
  Duration scaffoldPollInterval = _defaultScaffoldPollInterval;

  /// Maximum duration to wait for child `stdout`/`stderr` pipes to close after
  /// `flutter widget-preview start --headless` exits.
  @visibleForTesting
  Duration stdioDrainTimeout = _defaultStdioDrainTimeout;

  @override
  FutureOr<InitializeResult> initialize(InitializeRequest request) {
    registerTool(listWidgetPreviewsTool, _listWidgetPreviews);
    registerTool(renderWidgetPreviewTool, _renderWidgetPreview);
    registerTool(stopWidgetPreviewTool, _stopWidgetPreview);
    addResource(widgetPreviewViewerResource, _readWidgetPreviewViewerResource);
    return super.initialize(request);
  }

  /// Resource URI for the interactive MCP App widget preview viewer.
  @visibleForTesting
  static const widgetPreviewViewerUri = 'ui://widget-preview/viewer.html';

  /// MCP App UI resource registered for [renderWidgetPreviewTool].
  @visibleForTesting
  static final widgetPreviewViewerResource = Resource(
    uri: widgetPreviewViewerUri,
    name: 'Flutter Widget Preview Viewer',
    description:
        'Interactive MCP App UI for inspecting, resizing, theming, '
        'annotating, and opening live Flutter widget previews.',
    mimeType: _mcpAppMimeType,
    meta: Meta.fromMap(const {
      _uiMetaKey: {_prefersBorderKey: false},
    }),
  );

  @visibleForTesting
  static final allTools = <Tool>[
    listWidgetPreviewsTool,
    renderWidgetPreviewTool,
    stopWidgetPreviewTool,
  ];

  /// Tool to list `@Preview` and `@MultiPreview` entries in a Flutter project.
  @visibleForTesting
  static final listWidgetPreviewsTool = Tool(
    name: ToolNames.listWidgetPreviews.name,
    description:
        'Lists Flutter `@Preview` and `@MultiPreview` declarations in the '
        'given project root, attaching to a running `flutter widget-preview` '
        'session when available or starting a warm headless session.',
    annotations: ToolAnnotations(
      title: 'List widget previews',
      readOnlyHint: true,
    ),
    inputSchema: Schema.object(
      properties: {
        ParameterNames.root: rootSchema,
        ParameterNames.fileUri: Schema.string(
          description:
              'Optional file or package URI (for example, '
              '"file:///path/to/lib/card.dart" or "package:my_app/card.dart") '
              'used to filter previews.',
        ),
        ParameterNames.sync: Schema.bool(
          description:
              'Whether to sync on-disk source edits before listing previews. '
              'Defaults to true.',
        ),
      },
      required: [ParameterNames.root],
      additionalProperties: false,
    ),
  )..categories = [FeatureCategory.flutter];

  /// Tool to render a Flutter `@Preview` off-screen and capture diagnostics and
  /// a PNG snapshot, or render all previews in an interactive gallery.
  @visibleForTesting
  static final renderWidgetPreviewTool = Tool(
    name: ToolNames.renderWidgetPreview.name,
    description:
        'Renders a Flutter widget preview by ID or unique preview name, or '
        'renders all previews in the project in an interactive gallery view '
        'when `previewId` is omitted or set to "*". Returns structured '
        'build/layout/paint diagnostics and PNG snapshots.',
    annotations: ToolAnnotations(
      title: 'Render widget preview',
      readOnlyHint: true,
    ),
    meta: Meta.fromMap(const {
      _uiMetaKey: {_resourceUriKey: widgetPreviewViewerUri},
    }),
    inputSchema: Schema.object(
      properties: {
        ParameterNames.root: rootSchema,
        ParameterNames.previewId: Schema.string(
          description:
              'Optional canonical preview ID (e.g. '
              '"package:my_app/card.dart::cardPreview" or '
              '"package:my_app/card.dart::cardPreviews#0"), unique preview '
              'name, or "*". Omit or pass "*" to render all previews in the '
              'project in an interactive gallery view.',
        ),
        ParameterNames.width: Schema.num(
          description: 'Optional logical viewport width override.',
          exclusiveMinimum: 0,
        ),
        ParameterNames.height: Schema.num(
          description: 'Optional logical viewport height override.',
          exclusiveMinimum: 0,
        ),
        ParameterNames.devicePixelRatio: Schema.num(
          description: 'Optional device pixel ratio override (e.g. 1.0, 2.0).',
          exclusiveMinimum: 0,
        ),
        ParameterNames.brightness: EnumSchema.untitledSingleSelect(
          description:
              'Optional theme brightness override ("light" or "dark").',
          values: [_brightnessLight, _brightnessDark],
        ),
        ParameterNames.textScaleFactor: Schema.num(
          description: 'Optional text scale factor override.',
          exclusiveMinimum: 0,
        ),
        ParameterNames.includeImage: Schema.bool(
          description:
              'Whether to include the rendered PNG image in the response. '
              'Defaults to true.',
        ),
        ParameterNames.sync: Schema.bool(
          description:
              'Whether to sync and hot-reload on-disk `.dart` edits before '
              'rendering. Defaults to true.',
        ),
      },
      required: [ParameterNames.root],
      additionalProperties: false,
    ),
  )..categories = [FeatureCategory.flutter];

  /// Tool to stop any warm headless widget preview session spawned for `root`.
  @visibleForTesting
  static final stopWidgetPreviewTool = Tool(
    name: ToolNames.stopWidgetPreview.name,
    description:
        'Stops any headless `flutter widget-preview` session spawned by this '
        'server for the given project root.',
    annotations: ToolAnnotations(
      title: 'Stop widget preview',
      destructiveHint: true,
      idempotentHint: true,
    ),
    inputSchema: Schema.object(
      properties: {ParameterNames.root: rootSchema},
      required: [ParameterNames.root],
      additionalProperties: false,
    ),
  )..categories = [FeatureCategory.flutter];

  Future<CallToolResult> _listWidgetPreviews(CallToolRequest request) async {
    final String normalizedRoot;
    switch (await _validateAndNormalizeRoot(request.arguments)) {
      case _InvalidRootResult(errorResult: final errorResult):
        return errorResult;
      case _ValidRootResult(normalizedRoot: final resolvedRoot):
        normalizedRoot = resolvedRoot;
    }

    final args = request.arguments ?? const <String, Object?>{};
    final rawFileUri = args[ParameterNames.fileUri] as String?;
    final resolvedFileUri = _normalizeOptionalFileUri(
      rawFileUri,
      normalizedRoot: normalizedRoot,
    );
    final sync = args[ParameterNames.sync] as bool? ?? true;

    _ResolvedPreviewSession? session;
    try {
      session = await _resolvePreviewSession(normalizedRoot);
      final response = await _callPreviewService(
        session,
        _listPreviewsMethod,
        params: {
          ParameterNames.fileUri: ?resolvedFileUri,
          ParameterNames.sync: sync,
        },
      );

      final previews = _extractMapList(response.result[_previewsKey]);

      final text = _formatPreviewListText(previews);
      return CallToolResult(
        content: [Content.text(text: text)],
        structuredContent: {_previewsKey: previews},
      );
    } catch (e, s) {
      log(LoggingLevel.error, 'Error listing widget previews: $e\n$s');
      return _errorResultFromException(
        e,
        context: 'Failed to list widget previews',
      );
    } finally {
      if (session != null && session.ownsDtdConnection) {
        try {
          await session.dtd.close();
        } catch (_) {}
      }
    }
  }

  ReadResourceResult _readWidgetPreviewViewerResource(
    ReadResourceRequest request,
  ) => ReadResourceResult(
    contents: [
      TextResourceContents(
        uri: request.uri,
        text: widgetPreviewViewerHtml,
        mimeType: _mcpAppMimeType,
        meta: Meta.fromMap(const {
          _uiMetaKey: {_prefersBorderKey: false},
        }),
      ),
    ],
  );

  Future<CallToolResult> _renderWidgetPreview(CallToolRequest request) async {
    final String normalizedRoot;
    final String rootUri;
    switch (await _validateAndNormalizeRoot(request.arguments)) {
      case _InvalidRootResult(errorResult: final errorResult):
        return errorResult;
      case _ValidRootResult(
        normalizedRoot: final resolvedRoot,
        rootUri: final resolvedUri,
      ):
        normalizedRoot = resolvedRoot;
        rootUri = resolvedUri;
    }

    final args = request.arguments ?? const <String, Object?>{};
    final rawPreviewId = args[ParameterNames.previewId] as String?;
    final trimmedPreviewId = rawPreviewId?.trim();
    final isGallery =
        trimmedPreviewId == null ||
        trimmedPreviewId.isEmpty ||
        trimmedPreviewId == _allPreviewsWildcard;
    final targetPreviewId = isGallery ? _allPreviewsWildcard : rawPreviewId!;
    final width = (args[ParameterNames.width] as num?)?.toDouble();
    final height = (args[ParameterNames.height] as num?)?.toDouble();
    final devicePixelRatio = (args[ParameterNames.devicePixelRatio] as num?)
        ?.toDouble();
    final brightness = args[ParameterNames.brightness] as String?;
    final textScaleFactor = (args[ParameterNames.textScaleFactor] as num?)
        ?.toDouble();
    final includeImage = args[ParameterNames.includeImage] as bool? ?? true;
    final sync = args[ParameterNames.sync] as bool? ?? true;

    _ResolvedPreviewSession? session;
    try {
      session = await _resolvePreviewSession(normalizedRoot);
      if (sync) {
        final syncResponse = await _callPreviewService(
          session,
          _syncPreviewsMethod,
          params: {_timeoutMsKey: _defaultSyncTimeoutMs},
        );
        if (syncResponse.result[_compileSuccessKey] == false) {
          await _tryPopulateWebPreviewUri(session);
          final compileError =
              (syncResponse.result[_compileErrorKey] as String?) ??
              'Failed to compile widget previews.';
          return CallToolResult(
            isError: true,
            content: [Content.text(text: compileError)],
            structuredContent: {
              ParameterNames.root: rootUri,
              ParameterNames.previewId: targetPreviewId,
              if (isGallery) _isGalleryKey: true,
              ParameterNames.width: ?(isGallery ? width : null),
              ParameterNames.height: ?(isGallery ? height : null),
              _pixelRatioKey: ?(isGallery ? devicePixelRatio : null),
              ParameterNames.brightness: ?brightness,
              ParameterNames.textScaleFactor: ?textScaleFactor,
              _compileSuccessKey: false,
              _compileErrorKey: compileError,
              if (syncResponse.result[_errorPreviewCountKey]
                  case final int count)
                _errorPreviewCountKey: count,
              _hasErrorsKey: true,
              _diagnosticsKey: [
                {
                  _phaseKey: _compilePhase,
                  _kindKey: _compileErrorKind,
                  _summaryKey: compileError,
                },
              ],
              _webPreviewUriKey: ?session.webPreviewUri,
              ..._buildSidecarUriFields(
                brightness: brightness,
                previewId: targetPreviewId,
                root: normalizedRoot,
              ),
            },
          )..failureReason = CallToolFailureReason.wrappedServiceIssue;
        }
      }

      if (isGallery) {
        return await _renderWidgetPreviewGallery(
          brightness: brightness,
          devicePixelRatio: devicePixelRatio,
          height: height,
          includeImage: includeImage,
          normalizedRoot: normalizedRoot,
          rootUri: rootUri,
          session: session,
          sync: sync,
          textScaleFactor: textScaleFactor,
          width: width,
        );
      }

      if (sync) {
        if (!await _isCapturePreviewRegistered(session)) {
          await _ensureScaffoldConnected(session);
        }
      } else {
        await _ensureScaffoldConnected(session);
      }

      final captureResponse = await _callScaffoldService(
        session,
        _capturePreviewMethod,
        params: {
          ParameterNames.previewId: targetPreviewId,
          ParameterNames.width: ?width,
          ParameterNames.height: ?height,
          _pixelRatioKey: ?devicePixelRatio,
          ParameterNames.brightness: ?brightness,
          ParameterNames.textScaleFactor: ?textScaleFactor,
          ParameterNames.includeImage: includeImage,
        },
      );
      await _tryPopulateWebPreviewUri(session);

      final result = captureResponse.result;
      final resolvedPreviewId =
          (result[ParameterNames.previewId] as String?) ?? targetPreviewId;
      final name = result[ParameterNames.name] as String?;
      final renderedWidth = (result[_renderedWidthKey] as num?)?.toDouble();
      final renderedHeight = (result[_renderedHeightKey] as num?)?.toDouble();
      final pixelRatio = (result[_pixelRatioKey] as num?)?.toDouble();
      final resolvedBrightness =
          (result[ParameterNames.brightness] as String?) ?? brightness;
      final resolvedTextScaleFactor =
          (result[ParameterNames.textScaleFactor] as num?)?.toDouble() ??
          textScaleFactor;
      final rawImageBase64 = result[_imageBase64Key] as String?;
      final cleanBase64 = _stripDataUriPrefix(rawImageBase64);
      final resolvedImageBase64 =
          includeImage && cleanBase64 != null && cleanBase64.isNotEmpty
          ? cleanBase64
          : null;
      final diagnostics = _extractMapList(result[_diagnosticsKey]);
      final hasErrors =
          (result[_hasErrorsKey] as bool?) ?? diagnostics.isNotEmpty;

      final summaryText = _formatCaptureSummaryText(
        diagnostics: diagnostics,
        hasErrors: hasErrors,
        name: name,
        pixelRatio: pixelRatio,
        previewId: resolvedPreviewId,
        renderedHeight: renderedHeight,
        renderedWidth: renderedWidth,
      );

      final content = <Content>[
        Content.text(text: summaryText),
        if (resolvedImageBase64 != null)
          Content.image(data: resolvedImageBase64, mimeType: _pngMimeType),
      ];

      final toolResult = CallToolResult(
        content: content,
        isError: hasErrors,
        structuredContent: {
          ParameterNames.root: rootUri,
          ParameterNames.previewId: resolvedPreviewId,
          ParameterNames.name: ?name,
          _renderedWidthKey: ?renderedWidth,
          _renderedHeightKey: ?renderedHeight,
          _pixelRatioKey: ?pixelRatio,
          ParameterNames.brightness: ?resolvedBrightness,
          ParameterNames.textScaleFactor: ?resolvedTextScaleFactor,
          _imageBase64Key: ?resolvedImageBase64,
          _hasErrorsKey: hasErrors,
          _diagnosticsKey: diagnostics,
          _webPreviewUriKey: ?session.webPreviewUri,
          ..._buildSidecarUriFields(
            brightness: resolvedBrightness,
            previewId: resolvedPreviewId,
            root: normalizedRoot,
          ),
        },
      );
      if (hasErrors) {
        toolResult.failureReason = CallToolFailureReason.wrappedServiceIssue;
      }
      return toolResult;
    } catch (e, s) {
      log(LoggingLevel.error, 'Error rendering widget preview: $e\n$s');
      return _errorResultFromException(
        e,
        context: isGallery
            ? 'Failed to render widget preview gallery'
            : 'Failed to render widget preview "$targetPreviewId"',
      );
    } finally {
      if (session != null && session.ownsDtdConnection) {
        try {
          await session.dtd.close();
        } catch (_) {}
      }
    }
  }

  Future<CallToolResult> _renderWidgetPreviewGallery({
    required String? brightness,
    required double? devicePixelRatio,
    required double? height,
    required bool includeImage,
    required String normalizedRoot,
    required String rootUri,
    required _ResolvedPreviewSession session,
    required bool sync,
    required double? textScaleFactor,
    required double? width,
  }) async {
    final listResponse = await _callPreviewService(
      session,
      _listPreviewsMethod,
      params: {ParameterNames.sync: false},
    );
    final previews = _extractMapList(listResponse.result[_previewsKey]);
    final hasCapturablePreviews = previews.any(
      (entry) => entry[_hasErrorKey] != true,
    );
    if (hasCapturablePreviews) {
      if (sync) {
        if (!await _isCapturePreviewRegistered(session)) {
          await _ensureScaffoldConnected(session);
        }
      } else {
        await _ensureScaffoldConnected(session);
      }
    }

    final galleryItems = <Map<String, Object?>>[];
    final galleryStopwatch = Stopwatch()..start();
    var errorCount = 0;
    var deferredCount = 0;
    var skippedCount = 0;
    var totalInlineImageChars = 0;
    var imageBudgetExhausted = false;
    var hasRpcError = false;

    for (final entry in previews) {
      final entryId =
          (entry[_idKey] as String?) ??
          (entry[ParameterNames.previewId] as String?) ??
          '';
      final entryName = entry[ParameterNames.name] as String?;
      final group = entry[_groupKey] as String?;
      final functionName = entry[_functionNameKey] as String?;
      final entryWidth = (entry[ParameterNames.width] as num?)?.toDouble();
      final entryHeight = (entry[ParameterNames.height] as num?)?.toDouble();

      if (entry[_hasErrorKey] == true) {
        errorCount++;
        final errorMessage =
            (entry[_errorMessageKey] as String?) ??
            'Preview has a compile error.';
        galleryItems.add(
          _buildGalleryErrorItem(
            errorMessage: errorMessage,
            functionName: functionName,
            group: group,
            hasCompileError: true,
            height: entryHeight,
            id: entryId,
            kind: _compileErrorKind,
            name: entryName,
            phase: _compilePhase,
            summary: errorMessage,
            width: entryWidth,
          ),
        );
        continue;
      }

      if (entryId.isEmpty) {
        errorCount++;
        hasRpcError = true;
        const missingIdSummary = 'Preview entry is missing an ID.';
        galleryItems.add(
          _buildGalleryErrorItem(
            functionName: functionName,
            group: group,
            id: '',
            kind: _rpcErrorKind,
            name: entryName,
            phase: _capturePhase,
            summary: missingIdSummary,
          ),
        );
        continue;
      }

      if (galleryStopwatch.elapsed >= galleryCaptureTimeout) {
        skippedCount++;
        if (includeImage) {
          deferredCount++;
        }
        galleryItems.add({
          _idKey: entryId,
          ParameterNames.previewId: entryId,
          ParameterNames.name: ?entryName,
          _groupKey: ?group,
          _functionNameKey: ?functionName,
          ParameterNames.width: ?entryWidth,
          ParameterNames.height: ?entryHeight,
          _captureSkippedKey: true,
          if (includeImage) _imageDeferredKey: true,
          _hasErrorsKey: false,
          _diagnosticsKey: const <Map<String, Object?>>[],
        });
        continue;
      }

      try {
        final shouldRequestImage = includeImage && !imageBudgetExhausted;
        final captureResponse = await _callScaffoldService(
          session,
          _capturePreviewMethod,
          params: {
            ParameterNames.previewId: entryId,
            ParameterNames.width: ?width,
            ParameterNames.height: ?height,
            _pixelRatioKey: ?devicePixelRatio,
            ParameterNames.brightness: ?brightness,
            ParameterNames.textScaleFactor: ?textScaleFactor,
            ParameterNames.includeImage: shouldRequestImage,
          },
        );
        final result = captureResponse.result;
        final resolvedPreviewId =
            (result[ParameterNames.previewId] as String?) ?? entryId;
        final name = (result[ParameterNames.name] as String?) ?? entryName;
        final renderedWidth = (result[_renderedWidthKey] as num?)?.toDouble();
        final renderedHeight = (result[_renderedHeightKey] as num?)?.toDouble();
        final pixelRatio = (result[_pixelRatioKey] as num?)?.toDouble();
        final resolvedBrightness =
            (result[ParameterNames.brightness] as String?) ??
            brightness ??
            (entry[ParameterNames.brightness] as String?);
        final resolvedTextScaleFactor =
            (result[ParameterNames.textScaleFactor] as num?)?.toDouble() ??
            textScaleFactor ??
            (entry[ParameterNames.textScaleFactor] as num?)?.toDouble();
        final diagnostics = _extractMapList(result[_diagnosticsKey]);
        final itemHasErrors =
            (result[_hasErrorsKey] as bool?) ?? diagnostics.isNotEmpty;
        if (itemHasErrors) {
          errorCount++;
        }

        String? inlineImageBase64;
        var imageDeferred = false;
        if (shouldRequestImage) {
          final cleanBase64 = _stripDataUriPrefix(
            result[_imageBase64Key] as String?,
          );
          if (cleanBase64 != null && cleanBase64.isNotEmpty) {
            if (totalInlineImageChars + cleanBase64.length <=
                _maxInlineGalleryImageChars) {
              inlineImageBase64 = cleanBase64;
              totalInlineImageChars += cleanBase64.length;
              if (_maxInlineGalleryImageChars - totalInlineImageChars <
                  _minRemainingGalleryImageBudget) {
                imageBudgetExhausted = true;
              }
            } else {
              imageDeferred = true;
              deferredCount++;
              imageBudgetExhausted = true;
            }
          }
        } else if (includeImage &&
            (renderedWidth ?? 0) > 0 &&
            (renderedHeight ?? 0) > 0 &&
            !_hasBlockingBuildOrLayoutError(diagnostics)) {
          imageDeferred = true;
          deferredCount++;
        }

        galleryItems.add({
          _idKey: resolvedPreviewId,
          ParameterNames.previewId: resolvedPreviewId,
          ParameterNames.name: ?name,
          _groupKey: ?group,
          _functionNameKey: ?functionName,
          _renderedWidthKey: ?renderedWidth,
          _renderedHeightKey: ?renderedHeight,
          _pixelRatioKey: ?pixelRatio,
          ParameterNames.brightness: ?resolvedBrightness,
          ParameterNames.textScaleFactor: ?resolvedTextScaleFactor,
          _imageBase64Key: ?inlineImageBase64,
          if (imageDeferred) _imageDeferredKey: true,
          _hasErrorsKey: itemHasErrors,
          _diagnosticsKey: diagnostics,
        });
      } catch (error) {
        if (_isDtdTransportFailure(error, session.dtd) ||
            (error is RpcException &&
                (error.code == RpcErrorCodes.kServiceDisappeared ||
                    error.code == RpcErrorCodes.kConnectionFailed))) {
          rethrow;
        }
        errorCount++;
        hasRpcError = true;
        final summary = switch (error) {
          final RpcException rpcError =>
            'RPC error (${rpcError.code}): ${rpcError.message}',
          _ => '$error',
        };
        galleryItems.add(
          _buildGalleryErrorItem(
            functionName: functionName,
            group: group,
            height: entryHeight,
            id: entryId,
            kind: _rpcErrorKind,
            name: entryName,
            phase: _capturePhase,
            summary: summary,
            width: entryWidth,
          ),
        );
      }
    }

    await _tryPopulateWebPreviewUri(session);
    final hasErrors = errorCount > 0;
    final summaryText = _formatGallerySummaryText(
      deferredCount: deferredCount,
      errorCount: errorCount,
      items: galleryItems,
      skippedCount: skippedCount,
    );

    final toolResult = CallToolResult(
      content: [Content.text(text: summaryText)],
      isError: hasErrors,
      structuredContent: {
        ParameterNames.root: rootUri,
        ParameterNames.previewId: _allPreviewsWildcard,
        _isGalleryKey: true,
        _totalCountKey: galleryItems.length,
        _errorCountKey: errorCount,
        ParameterNames.width: ?width,
        ParameterNames.height: ?height,
        _pixelRatioKey: ?devicePixelRatio,
        ParameterNames.brightness: ?brightness,
        ParameterNames.textScaleFactor: ?textScaleFactor,
        _hasErrorsKey: hasErrors,
        _previewsKey: galleryItems,
        _webPreviewUriKey: ?session.webPreviewUri,
        ..._buildSidecarUriFields(
          brightness: brightness,
          previewId: _allPreviewsWildcard,
          root: normalizedRoot,
        ),
      },
    );
    if (hasRpcError) {
      toolResult.failureReason = CallToolFailureReason.wrappedServiceIssue;
    }
    return toolResult;
  }

  Future<CallToolResult> _stopWidgetPreview(CallToolRequest request) async {
    final String normalizedRoot;
    switch (await _validateAndNormalizeRoot(request.arguments)) {
      case _InvalidRootResult(errorResult: final errorResult):
        return errorResult;
      case _ValidRootResult(normalizedRoot: final resolvedRoot):
        normalizedRoot = resolvedRoot;
    }

    final rootKey = _rootCacheKey(normalizedRoot);
    final session = _headlessSessions.remove(rootKey);
    if (session != null) {
      final reportedPid = session.toolPid ?? session.process.pid;
      final killed = await _disposeHeadlessSession(session);
      return CallToolResult(
        content: [
          Content.text(
            text: killed
                ? 'Stopped headless widget preview session for '
                      '$normalizedRoot (PID $reportedPid).'
                : 'Failed to stop headless widget preview session for '
                      '$normalizedRoot (PID $reportedPid).',
          ),
        ],
        isError: !killed,
        structuredContent: {
          _stoppedKey: killed,
          ParameterNames.pid: reportedPid,
        },
      );
    }

    final startingAttempt = _startingAttempts.remove(rootKey);
    _pendingHeadlessSessions.removeWhere((key, _) => key == rootKey);
    if (startingAttempt != null) {
      final pid = startingAttempt.toolPid ?? startingAttempt.process?.pid;
      final killed = await startingAttempt.cancel(_terminateProcessGroup);
      final pidSuffix = pid != null ? ' (PID $pid)' : '';
      return CallToolResult(
        content: [
          Content.text(
            text: killed
                ? 'Stopped starting headless widget preview session for '
                      '$normalizedRoot$pidSuffix.'
                : 'Failed to stop starting headless widget preview session '
                      'for $normalizedRoot$pidSuffix.',
          ),
        ],
        isError: !killed,
        structuredContent: {_stoppedKey: killed, ParameterNames.pid: ?pid},
      );
    }

    return CallToolResult(
      content: [
        Content.text(
          text:
              'No headless widget preview session is running for '
              '$normalizedRoot.',
        ),
      ],
      structuredContent: {_stoppedKey: false},
    );
  }

  @override
  Future<void> shutdown() async {
    _isShuttingDown = true;
    final attempts = _startingAttempts.values.toList();
    _startingAttempts.clear();
    _pendingHeadlessSessions.clear();
    for (final attempt in attempts) {
      await attempt.cancel(_terminateProcessGroup);
    }
    final sessions = _headlessSessions.values.toList();
    _headlessSessions.clear();
    for (final session in sessions) {
      await _disposeHeadlessSession(session);
    }
    await super.shutdown();
  }

  Future<bool> _disposeHeadlessSession(_HeadlessPreviewSession session) async {
    if (session.disposed) return true;
    session.disposed = true;
    try {
      if (!session.dtd.isClosed) {
        await session.dtd.close();
      }
    } catch (_) {}
    return _terminateProcessGroup(
      processPid: session.process.pid,
      toolPid: session.toolPid,
    );
  }

  Future<void> _evictHeadlessSession(
    String rootKey,
    _HeadlessPreviewSession session,
  ) async {
    if (_headlessSessions[rootKey] == session) {
      _headlessSessions.remove(rootKey);
    }
    await _disposeHeadlessSession(session);
  }

  Future<bool> _terminateProcessGroup({
    required int? processPid,
    required int? toolPid,
  }) async {
    final targetPids = <int>[
      if (toolPid != null && toolPid > 0 && toolPid != processPid) toolPid,
      if (processPid != null && processPid > 0) processPid,
    ];
    if (targetPids.isEmpty) return true;

    var anyKilled = false;
    for (final pid in targetPids) {
      if (await _terminateSinglePid(pid)) {
        anyKilled = true;
      }
    }
    return anyKilled;
  }

  Future<bool> _terminateSinglePid(int pid) async {
    if (isWindows) {
      try {
        final result = await processManager.run([
          _taskkillExecutable,
          _taskkillForceFlag,
          _taskkillTreeFlag,
          _taskkillPidFlag,
          '$pid',
        ]);
        if (result.exitCode == 0) {
          return true;
        }
      } catch (_) {
        // Fall back to killPid when taskkill cannot be executed.
      }
    }
    return processManager.killPid(pid);
  }

  Future<DTDResponse> _callPreviewService(
    _ResolvedPreviewSession session,
    String method, {
    Map<String, Object?>? params,
  }) => _runWithSessionEviction(
    session,
    action: () =>
        session.dtd.call(session.previewService, method, params: params),
    isPreviewServiceCall: true,
  );

  Future<DTDResponse> _callScaffoldService(
    _ResolvedPreviewSession session,
    String method, {
    Map<String, Object?>? params,
  }) async {
    try {
      return await _runWithSessionEviction(
        session,
        action: () =>
            session.dtd.call(session.scaffoldService, method, params: params),
        isPreviewServiceCall: false,
      );
    } on RpcException catch (e) {
      if (session case _ResolvedPreviewSession(
        :final headlessRootKey?,
        :final headlessSession?,
      )) {
        if (e.code == RpcErrorCodes.kServiceDisappeared ||
            e.code == RpcErrorCodes.kConnectionFailed) {
          try {
            await session.dtd.call(
              session.previewService,
              _getServiceInfoMethod,
            );
          } catch (probeError) {
            if (_isPreviewServiceOrTransportFailure(probeError, session.dtd)) {
              await _evictHeadlessSession(headlessRootKey, headlessSession);
            }
          }
        }
      }
      rethrow;
    }
  }

  Future<T> _runWithSessionEviction<T>(
    _ResolvedPreviewSession session, {
    required Future<T> Function() action,
    required bool isPreviewServiceCall,
  }) async {
    try {
      return await action();
    } catch (error) {
      if (session case _ResolvedPreviewSession(
        :final headlessRootKey?,
        :final headlessSession?,
      )) {
        final shouldEvict = isPreviewServiceCall
            ? _isPreviewServiceOrTransportFailure(error, session.dtd)
            : _isDtdTransportFailure(error, session.dtd);
        if (shouldEvict) {
          await _evictHeadlessSession(headlessRootKey, headlessSession);
        }
      }
      rethrow;
    }
  }

  static bool _isDtdTransportFailure(Object error, DartToolingDaemon dtd) =>
      dtd.isClosed || error is WebSocketException || error is StateError;

  static bool _isPreviewServiceOrTransportFailure(
    Object error,
    DartToolingDaemon dtd,
  ) {
    if (_isDtdTransportFailure(error, dtd)) return true;
    if (error is RpcException) {
      return error.code == RpcErrorCodes.kServiceDisappeared ||
          error.code == RpcErrorCodes.kMethodNotFound ||
          error.code == RpcErrorCodes.kConnectionFailed;
    }
    return false;
  }

  Future<bool> _isCapturePreviewRegistered(
    _ResolvedPreviewSession session,
  ) async {
    final registered = await _runWithSessionEviction(
      session,
      action: session.dtd.getRegisteredServices,
      isPreviewServiceCall: false,
    );
    return registered.clientServices.any(
      (service) =>
          service.name == session.scaffoldService &&
          service.methods.containsKey(_capturePreviewMethod),
    );
  }

  Future<void> _ensureScaffoldConnected(_ResolvedPreviewSession session) async {
    final initialInfo = await _callPreviewService(
      session,
      _getServiceInfoMethod,
    );
    final initialResult = initialInfo.result;
    _updateWebPreviewUri(session, initialResult);
    final initialConnected =
        initialResult[_scaffoldConnectedKey] as bool? ?? false;
    if (initialConnected && await _isCapturePreviewRegistered(session)) {
      return;
    }

    final scaffoldStream =
        (initialResult[_scaffoldStreamKey] as String?) ??
        _deriveScaffoldStreamName(session.previewService);
    var wakeSignal = Completer<void>();
    void notifyWake() {
      if (!wakeSignal.isCompleted) {
        wakeSignal.complete();
      }
    }

    final subscriptions = <StreamSubscription<DTDEvent>>[];
    final subscribedStreams = <String>[];
    Future<void> listenStream(
      String streamId,
      bool Function(DTDEvent) predicate,
    ) async {
      final subscription = session.dtd.onEvent(streamId).listen((event) {
        if (predicate(event)) {
          notifyWake();
        }
      });
      subscriptions.add(subscription);
      try {
        await session.dtd.streamListen(streamId);
        subscribedStreams.add(streamId);
      } on RpcException catch (e) {
        if (e.code != RpcErrorCodes.kStreamAlreadySubscribed) {
          log(
            LoggingLevel.debug,
            'Failed listening to DTD stream $streamId: $e',
          );
        }
      }
    }

    final stopwatch = Stopwatch()..start();
    try {
      await listenStream(
        scaffoldStream,
        (event) => event.kind == _scaffoldConnectedEvent,
      );
      await listenStream(
        CoreDtdServiceConstants.servicesStreamId,
        (event) => event.kind == CoreDtdServiceConstants.serviceRegisteredKind,
      );

      while (true) {
        final info = await _callPreviewService(session, _getServiceInfoMethod);
        _updateWebPreviewUri(session, info.result);
        final connected = info.result[_scaffoldConnectedKey] as bool? ?? false;
        if (connected && await _isCapturePreviewRegistered(session)) {
          return;
        }
        final remaining = scaffoldConnectTimeout - stopwatch.elapsed;
        if (remaining <= Duration.zero) {
          throw TimeoutException(
            'Timed out waiting for widget preview scaffold '
            '(${session.scaffoldService}) to connect.',
            scaffoldConnectTimeout,
          );
        }
        final waitDuration = remaining < scaffoldPollInterval
            ? remaining
            : scaffoldPollInterval;
        await wakeSignal.future.timeout(waitDuration, onTimeout: () {});
        if (wakeSignal.isCompleted) {
          wakeSignal = Completer<void>();
        }
      }
    } finally {
      for (final subscription in subscriptions) {
        try {
          await subscription.cancel();
        } catch (_) {}
      }
      for (final streamId in subscribedStreams) {
        try {
          if (!session.dtd.isClosed) {
            await session.dtd.streamCancel(streamId);
          }
        } catch (_) {}
      }
    }
  }

  Future<_RootValidationResult> _validateAndNormalizeRoot(
    Map<String, Object?>? arguments,
  ) async {
    final rawRoot = arguments?[ParameterNames.root];
    if (rawRoot != null && rawRoot is! String) {
      return _InvalidRootResult(
        CallToolResult(
          content: [
            TextContent(
              text: 'Invalid root configuration: `root` must be a string URI.',
            ),
          ],
          isError: true,
        )..failureReason = CallToolFailureReason.argumentError,
      );
    }
    if (rawRoot is String && rawRoot.contains('\x00')) {
      return _InvalidRootResult(
        CallToolResult(
          content: [
            TextContent(
              text: 'Invalid root: NUL characters are not permitted.',
            ),
          ],
          isError: true,
        )..failureReason = CallToolFailureReason.invalidRootPath,
      );
    }

    final List<Root> currentKnownRoots;
    try {
      currentKnownRoots = await roots;
    } catch (e) {
      return _InvalidRootResult(
        CallToolResult(
          content: [TextContent(text: 'Failed to retrieve project roots: $e')],
          isError: true,
        )..failureReason = CallToolFailureReason.unhandledError,
      );
    }

    final isWindowsStyle = fileSystem.path.style == p.Style.windows;
    if (rawRoot is String) {
      final parsedRootUri = Uri.tryParse(rawRoot);
      if (parsedRootUri == null) {
        return _InvalidRootResult(
          CallToolResult(
            content: [TextContent(text: 'Invalid root URI: $rawRoot')],
            isError: true,
          )..failureReason = CallToolFailureReason.invalidRootPath,
        );
      }
      if (parsedRootUri.scheme == _fileScheme &&
          _tryConvertFileUriToPath(
                parsedRootUri,
                isWindowsStyle: isWindowsStyle,
              ) ==
              null) {
        return _InvalidRootResult(
          CallToolResult(
            content: [
              TextContent(
                text:
                    'Invalid file root URI "$rawRoot": must be an absolute '
                    'local file URI without query or fragment.',
              ),
            ],
            isError: true,
          )..failureReason = CallToolFailureReason.invalidRootPath,
        );
      }
    }

    try {
      final validation = validateRootConfig(
        arguments,
        fileSystem: fileSystem,
        knownRoots: currentKnownRoots,
      );
      if (validation.errorResult case final error?) {
        return _InvalidRootResult(error);
      }
      final root = validation.root!;
      final parsedValidatedUri = Uri.tryParse(root.uri);
      final convertedPath = parsedValidatedUri == null
          ? null
          : _tryConvertFileUriToPath(
              parsedValidatedUri,
              isWindowsStyle: isWindowsStyle,
            );
      if (convertedPath == null) {
        return _InvalidRootResult(
          CallToolResult(
            content: [TextContent(text: 'Invalid root URI: ${root.uri}')],
            isError: true,
          )..failureReason = CallToolFailureReason.invalidRootPath,
        );
      }
      final rawPath = fileSystem.directory(convertedPath).path;

      var withinApprovedRoot = false;
      for (final knownRoot in currentKnownRoots) {
        if (!isUnderRoot(knownRoot, root.uri, fileSystem)) continue;
        final parsedKnownRootUri = Uri.tryParse(knownRoot.uri);
        if (parsedKnownRootUri == null) continue;
        final knownRootPath = _tryConvertFileUriToPath(
          parsedKnownRootUri,
          isWindowsStyle: isWindowsStyle,
        );
        if (knownRootPath == null) continue;
        try {
          if (await resolvesWithinPackageRoot(
            fileSystem.directory(knownRootPath),
            rawPath,
            fileSystem,
          )) {
            withinApprovedRoot = true;
            break;
          }
        } on FileSystemException {
          continue;
        }
      }
      if (!withinApprovedRoot) {
        return _InvalidRootResult(
          CallToolResult(
            content: [
              TextContent(
                text:
                    'Invalid root ${root.uri}, must resolve within one of the '
                    'registered project roots:\n\n'
                    '${currentKnownRoots.join('\n')}',
              ),
            ],
            isError: true,
          )..failureReason = CallToolFailureReason.invalidRootPath,
        );
      }
      return _ValidRootResult(
        normalizedRoot: _normalizeProjectRoot(rawPath),
        rootUri: root.uri,
      );
    } on FormatException catch (e) {
      return _InvalidRootResult(
        CallToolResult(
          content: [TextContent(text: 'Invalid root URI "$rawRoot": $e')],
          isError: true,
        )..failureReason = CallToolFailureReason.invalidRootPath,
      );
    }
  }

  String _normalizeProjectRoot(String path) {
    final normalized = fileSystem.path.normalize(path);
    try {
      final directory = fileSystem.directory(normalized);
      if (directory.existsSync()) {
        return fileSystem.path.normalize(directory.resolveSymbolicLinksSync());
      }
    } on FileSystemException {
      // Fall back to normalized path when symlink resolution is unavailable.
    }
    return normalized;
  }

  String _rootCacheKey(String normalizedRoot) =>
      fileSystem.path.canonicalize(normalizedRoot);

  String? _normalizeOptionalFileUri(
    String? fileUri, {
    required String normalizedRoot,
  }) {
    if (fileUri == null || fileUri.isEmpty) return null;
    if (fileSystem.path.isAbsolute(fileUri)) {
      return fileSystem
          .file(_resolveFilesystemFilePath(fileUri))
          .uri
          .toString();
    }
    final parsed = Uri.tryParse(fileUri);
    if (parsed != null && parsed.hasScheme && parsed.scheme.length > 1) {
      if (parsed.scheme != _fileScheme) {
        return fileUri;
      }
      final targetPath = _tryConvertFileUriToPath(
        parsed,
        isWindowsStyle: fileSystem.path.style == p.Style.windows,
      );
      if (targetPath == null) {
        return fileUri;
      }
      return fileSystem
          .file(_resolveFilesystemFilePath(targetPath))
          .uri
          .toString();
    }
    return fileSystem
        .file(
          _resolveFilesystemFilePath(
            fileSystem.path.join(normalizedRoot, fileUri),
          ),
        )
        .uri
        .toString();
  }

  String _resolveFilesystemFilePath(String path) {
    try {
      final directType = fileSystem.typeSync(path, followLinks: true);
      if (directType == FileSystemEntityType.file) {
        return fileSystem.path.normalize(
          fileSystem.file(path).resolveSymbolicLinksSync(),
        );
      }
      if (directType == FileSystemEntityType.directory) {
        return fileSystem.path.normalize(
          fileSystem.directory(path).resolveSymbolicLinksSync(),
        );
      }
    } on FileSystemException {
      // Fall through to ancestor resolution below.
    }

    final normalized = fileSystem.path.normalize(path);
    final remainingSegments = <String>[];
    var current = normalized;
    while (true) {
      try {
        final type = fileSystem.typeSync(current, followLinks: true);
        if (type != FileSystemEntityType.notFound) {
          final resolvedCurrent = type == FileSystemEntityType.directory
              ? fileSystem.directory(current).resolveSymbolicLinksSync()
              : fileSystem.file(current).resolveSymbolicLinksSync();
          return fileSystem.path.normalize(
            fileSystem.path.joinAll([
              resolvedCurrent,
              ...remainingSegments.reversed,
            ]),
          );
        }
      } on FileSystemException {
        return normalized;
      }
      final parent = fileSystem.path.dirname(current);
      if (parent == current) {
        return normalized;
      }
      remainingSegments.add(fileSystem.path.basename(current));
      current = parent;
    }
  }

  Future<_ResolvedPreviewSession> _resolvePreviewSession(
    String normalizedRoot,
  ) async {
    // 1. Check already-connected DTD instances from DartToolingDaemonSupport.
    for (final dtd in connectedDtds) {
      if (dtd.isClosed) continue;
      final match = await _findPreviewServiceOnDtd(
        dtd: dtd,
        normalizedRoot: normalizedRoot,
        ownsDtdConnection: false,
      );
      if (match != null) return match;
    }

    // 2. Check cached warm headless session or in-flight startup for this root.
    final rootKey = _rootCacheKey(normalizedRoot);
    if (await _tryResolveCachedHeadlessSession(rootKey) case final cached?) {
      return cached;
    }
    if (_pendingHeadlessSessions[rootKey] case final inFlight?) {
      final headless = await inFlight;
      return _ResolvedPreviewSession(
        dtd: headless.dtd,
        headlessRootKey: rootKey,
        headlessSession: headless,
        ownsDtdConnection: false,
        previewService: headless.previewService,
        scaffoldService: headless.scaffoldService,
        webPreviewUri: headless.webPreviewUri,
      );
    }

    // 3. Scan active DTD instances reported by `dart tooling-daemon --list`.
    final discoveredUris = await _discoverActiveDtdUris();
    for (final uri in discoveredUris) {
      DartToolingDaemon? dtd;
      try {
        dtd = await dtdConnector(uri);
        final match = await _findPreviewServiceOnDtd(
          dtd: dtd,
          normalizedRoot: normalizedRoot,
          ownsDtdConnection: true,
        );
        if (match != null) {
          final resolved = match;
          dtd = null;
          return resolved;
        }
      } catch (e) {
        log(
          LoggingLevel.debug,
          'Failed probing DTD at $uri for widget preview service: $e',
        );
      } finally {
        if (dtd != null) {
          try {
            await dtd.close();
          } catch (_) {}
        }
      }
    }

    // Re-check cached session in case another caller finished starting a
    // headless session while `_discoverActiveDtdUris()` was suspended.
    if (await _tryResolveCachedHeadlessSession(rootKey) case final cached?) {
      return cached;
    }

    // 4. Spawn a warm headless session for `normalizedRoot`.
    late final Future<_HeadlessPreviewSession> pendingFuture;
    pendingFuture = _pendingHeadlessSessions[rootKey] ??=
        _startHeadlessSession(normalizedRoot).whenComplete(() {
          if (_pendingHeadlessSessions[rootKey] == pendingFuture) {
            _pendingHeadlessSessions.remove(rootKey);
          }
        });
    final headless = await pendingFuture;
    return _ResolvedPreviewSession(
      dtd: headless.dtd,
      headlessRootKey: rootKey,
      headlessSession: headless,
      ownsDtdConnection: false,
      previewService: headless.previewService,
      scaffoldService: headless.scaffoldService,
      webPreviewUri: headless.webPreviewUri,
    );
  }

  Future<_ResolvedPreviewSession?> _tryResolveCachedHeadlessSession(
    String rootKey,
  ) async {
    if (_headlessSessions[rootKey] case final cached?) {
      if (!cached.dtd.isClosed) {
        return _ResolvedPreviewSession(
          dtd: cached.dtd,
          headlessRootKey: rootKey,
          headlessSession: cached,
          ownsDtdConnection: false,
          previewService: cached.previewService,
          scaffoldService: cached.scaffoldService,
          webPreviewUri: cached.webPreviewUri,
        );
      }
      await _evictHeadlessSession(rootKey, cached);
    }
    return null;
  }

  Future<_ResolvedPreviewSession?> _findPreviewServiceOnDtd({
    required DartToolingDaemon dtd,
    required String normalizedRoot,
    required bool ownsDtdConnection,
  }) async {
    final RegisteredServicesResponse registered;
    try {
      registered = await dtd.getRegisteredServices();
    } catch (e) {
      log(LoggingLevel.debug, 'getRegisteredServices failed on DTD: $e');
      return null;
    }

    for (final service in registered.clientServices) {
      if (!_isWidgetPreviewServiceName(service.name)) continue;
      if (!service.methods.containsKey(_getServiceInfoMethod)) continue;
      try {
        final info = await dtd.call(service.name, _getServiceInfoMethod);
        final serviceRoot = info.result[_projectRootKey] as String?;
        if (serviceRoot == null) continue;
        if (_rootCacheKey(_normalizeProjectRoot(serviceRoot)) !=
            _rootCacheKey(normalizedRoot)) {
          continue;
        }
        final previewService =
            (info.result[_previewServiceKey] as String?) ?? service.name;
        final scaffoldService =
            (info.result[_scaffoldServiceKey] as String?) ??
            _deriveScaffoldServiceName(previewService);
        final webPreviewUri = switch (info.result[_webPreviewUriKey]) {
          final String uri when uri.isNotEmpty => uri,
          _ => null,
        };
        return _ResolvedPreviewSession(
          dtd: dtd,
          ownsDtdConnection: ownsDtdConnection,
          previewService: previewService,
          scaffoldService: scaffoldService,
          webPreviewUri: webPreviewUri,
        );
      } catch (e) {
        log(
          LoggingLevel.debug,
          'getServiceInfo failed for ${service.name}: $e',
        );
      }
    }
    return null;
  }

  Future<List<Uri>> _discoverActiveDtdUris() async {
    if (sdk.dartSdkPath == null) return const <Uri>[];
    final ProcessResult result;
    try {
      result = await processManager.run([
        sdk.dartExecutablePath,
        _toolingDaemonCommand,
        _listFlag,
      ]);
    } catch (e) {
      log(LoggingLevel.debug, 'dart tooling-daemon --list failed: $e');
      return const <Uri>[];
    }
    if (result.exitCode != 0) {
      log(
        LoggingLevel.debug,
        'dart tooling-daemon --list exited with ${result.exitCode}: '
        '${result.stderr}',
      );
      return const <Uri>[];
    }
    final stdout = result.stdout;
    if (stdout is! String || stdout.trim().isEmpty) {
      return const <Uri>[];
    }
    final headlessUris = {
      for (final session in _headlessSessions.values) session.dtdUri,
    };
    return [
      for (final uri in parseDtdListOutput(stdout))
        if (!headlessUris.contains(uri)) uri,
    ];
  }

  Future<_HeadlessPreviewSession> _startHeadlessSession(
    String normalizedRoot,
  ) async {
    if (_isShuttingDown) {
      throw _HeadlessStartupException(
        'Server shut down before starting widget preview.',
      );
    }
    final flutterExecutable = _resolveFlutterExecutable();
    final rootKey = _rootCacheKey(normalizedRoot);
    final attempt = _StartingHeadlessAttempt();
    _startingAttempts[rootKey] = attempt;
    DartToolingDaemon? dtd;
    try {
      final process = await processManager.start(
        [
          flutterExecutable,
          _widgetPreviewCommand,
          _startSubcommand,
          _headlessFlag,
          _machineFlag,
        ],
        workingDirectory: normalizedRoot,
        runInShell: isWindows && flutterExecutable.endsWith('.bat'),
        mode: ProcessStartMode.normal,
      );
      attempt.process = process;
      if (_isShuttingDown || attempt.cancelled) {
        throw _HeadlessStartupException(
          'Headless widget preview startup was cancelled.',
        );
      }

      final logs = <String>[];
      final stdoutDone = Completer<void>();
      final stderrDone = Completer<void>();
      final startedCompleter =
          Completer<
            ({
              Uri dtdUri,
              String? previewService,
              String? scaffoldService,
              String? webPreviewUri,
            })
          >();
      attempt.onCancel = () {
        if (!startedCompleter.isCompleted) {
          startedCompleter.completeError(
            _HeadlessStartupException(
              'Headless widget preview startup was cancelled.',
            ),
          );
        }
      };

      void handleLine(String line, {required bool isError}) {
        if (startedCompleter.isCompleted) return;
        _appendBoundedLog(logs, '[${isError ? 'stderr' : 'stdout'}] $line');
        final events = _decodeMachineEventObjects(line);
        if (events.isEmpty) return;
        if (_tryParseInitializingPid(events) case final pid?) {
          attempt.toolPid = pid;
        }
        if (_tryParseStartedEvent(events) case final started?) {
          startedCompleter.complete(started);
        }
      }

      final stdoutSubscription = process.stdout
          .transform(_lenientUtf8Decoder)
          .transform(const LineSplitter())
          .listen(
            (line) {
              log(
                LoggingLevel.debug,
                '[widget-preview stdout ${process.pid}]: $line',
              );
              handleLine(line, isError: false);
            },
            onDone: () {
              if (!stdoutDone.isCompleted) {
                stdoutDone.complete();
              }
            },
            onError: (Object error, StackTrace stackTrace) {
              log(
                LoggingLevel.warning,
                '[widget-preview stdout error ${process.pid}]: '
                '$error\n$stackTrace',
              );
            },
          );

      final stderrSubscription = process.stderr
          .transform(_lenientUtf8Decoder)
          .transform(const LineSplitter())
          .listen(
            (line) {
              log(
                LoggingLevel.warning,
                '[widget-preview stderr ${process.pid}]: $line',
              );
              handleLine(line, isError: true);
            },
            onDone: () {
              if (!stderrDone.isCompleted) {
                stderrDone.complete();
              }
            },
            onError: (Object error, StackTrace stackTrace) {
              log(
                LoggingLevel.warning,
                '[widget-preview stderr error ${process.pid}]: '
                '$error\n$stackTrace',
              );
            },
          );

      _HeadlessPreviewSession? createdSession;
      int? exitedCode;
      unawaited(
        process.exitCode.then((exitCode) async {
          exitedCode = exitCode;
          if (createdSession != null &&
              _headlessSessions[rootKey] == createdSession) {
            _headlessSessions.remove(rootKey);
            final distinctToolPid = createdSession.toolPid;
            createdSession.disposed = true;
            try {
              if (!createdSession.dtd.isClosed) {
                await createdSession.dtd.close();
              }
            } catch (_) {}
            if (distinctToolPid != null &&
                distinctToolPid > 0 &&
                distinctToolPid != process.pid) {
              await _terminateSinglePid(distinctToolPid);
            }
          }
          await Future.wait([
            stdoutDone.future,
            stderrDone.future,
          ]).timeout(stdioDrainTimeout, onTimeout: () => const <void>[]);
          if (!startedCompleter.isCompleted) {
            final logSuffix = logs.isEmpty ? '' : '\n${logs.join('\n')}';
            startedCompleter.completeError(
              _HeadlessStartupException(
                'Headless widget preview exited with code $exitCode before '
                'emitting $_widgetPreviewStartedEvent.$logSuffix',
              ),
            );
          }
          await stdoutSubscription.cancel();
          await stderrSubscription.cancel();
        }),
      );

      final started = await startedCompleter.future.timeout(
        headlessStartupTimeout,
      );
      dtd = await dtdConnector(started.dtdUri);

      String previewService;
      String scaffoldService;
      var webPreviewUri = started.webPreviewUri;
      if (started.previewService case final explicitPreviewService?) {
        previewService = explicitPreviewService;
        scaffoldService =
            started.scaffoldService ??
            _deriveScaffoldServiceName(explicitPreviewService);
      } else {
        final discovered = await _findPreviewServiceOnDtd(
          dtd: dtd,
          normalizedRoot: normalizedRoot,
          ownsDtdConnection: false,
        );
        previewService =
            discovered?.previewService ?? _widgetPreviewServicePrefix;
        scaffoldService =
            started.scaffoldService ??
            discovered?.scaffoldService ??
            _deriveScaffoldServiceName(previewService);
        webPreviewUri ??= discovered?.webPreviewUri;
      }

      final session = _HeadlessPreviewSession(
        dtd: dtd,
        dtdUri: started.dtdUri,
        previewService: previewService,
        process: process,
        scaffoldService: scaffoldService,
        toolPid: attempt.toolPid,
        webPreviewUri: webPreviewUri,
      );

      if (_isShuttingDown || attempt.cancelled || exitedCode != null) {
        try {
          if (!session.dtd.isClosed) {
            await session.dtd.close();
          }
        } catch (_) {}
        await attempt.killIfNotKilled(_terminateProcessGroup);
        throw _HeadlessStartupException(
          exitedCode != null
              ? 'Headless widget preview exited with code $exitedCode '
                    'during startup.'
              : 'Headless widget preview startup was cancelled.',
        );
      }

      final displaced = _headlessSessions[rootKey];
      createdSession = session;
      _headlessSessions[rootKey] = session;
      if (displaced != null && displaced != session) {
        await _disposeHeadlessSession(displaced);
      }
      unawaited(
        dtd.done.then((_) {
          if (_headlessSessions[rootKey] == session) {
            unawaited(_evictHeadlessSession(rootKey, session));
          }
        }),
      );
      return session;
    } catch (_) {
      if (dtd != null) {
        try {
          if (!dtd.isClosed) {
            await dtd.close();
          }
        } catch (_) {}
      }
      await attempt.killIfNotKilled(_terminateProcessGroup);
      rethrow;
    } finally {
      if (_startingAttempts[rootKey] == attempt) {
        _startingAttempts.remove(rootKey);
      }
    }
  }

  String _resolveFlutterExecutable() {
    if (sdk.flutterSdkPath != null) {
      return sdk.flutterExecutablePath;
    }
    final fallback = isWindows ? _flutterBatExecutable : _flutterExecutable;
    if (processManager.canRun(fallback)) {
      return fallback;
    }
    return sdk.flutterExecutablePath;
  }

  static CallToolResult _errorResultFromException(
    Object error, {
    required String context,
  }) {
    if (error is RpcException) {
      return CallToolResult(
        isError: true,
        content: [
          Content.text(text: 'RPC error (${error.code}): ${error.message}'),
        ],
      )..failureReason = CallToolFailureReason.rpcError;
    }
    final reason = switch (error) {
      TimeoutException() => CallToolFailureReason.timeout,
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

  /// Parses loopback `ws://` / `wss://` DTD URIs from `dart tooling-daemon --list`
  /// human-readable or JSON output.
  @visibleForTesting
  static List<Uri> parseDtdListOutput(String output) {
    final trimmed = output.trim();
    if (trimmed.isEmpty) return const <Uri>[];

    final uris = <Uri>[];
    final seen = <Uri>{};

    void addCandidate(String? rawUri) {
      if (rawUri == null || rawUri.isEmpty) return;
      final uri = Uri.tryParse(rawUri);
      if (uri != null && _isAllowedDtdUri(uri) && seen.add(uri)) {
        uris.add(uri);
      }
    }

    if (trimmed.startsWith('[')) {
      try {
        final decoded = jsonDecode(trimmed);
        if (decoded is List<Object?>) {
          for (final entry in decoded) {
            if (entry is Map<String, Object?>) {
              addCandidate(
                (entry[_wsUriKey] as String?) ?? (entry[_uriKey] as String?),
              );
            }
          }
          return uris;
        }
      } on FormatException {
        // Fall through to human-readable output parsing.
      }
    }

    for (final match in _dtdListWsUriPattern.allMatches(trimmed)) {
      addCandidate(match.group(1));
    }
    return uris;
  }

  static String? _tryConvertFileUriToPath(
    Uri uri, {
    required bool isWindowsStyle,
  }) {
    if (uri.scheme != _fileScheme) return null;
    if (uri.hasQuery || uri.hasFragment) return null;
    if (!uri.hasAbsolutePath || uri.path.isEmpty) return null;
    if (!isWindowsStyle && uri.authority.isNotEmpty) return null;
    return uri.toFilePath(windows: isWindowsStyle);
  }

  static List<Map<String, Object?>> _decodeMachineEventObjects(String line) {
    final trimmed = line.trim();
    if (!trimmed.startsWith('[') && !trimmed.startsWith('{')) {
      return const <Map<String, Object?>>[];
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(trimmed);
    } on FormatException {
      return const <Map<String, Object?>>[];
    }
    return switch (decoded) {
      final List<Object?> list => [
        for (final item in list)
          if (item is Map<String, Object?>) item,
      ],
      final Map<String, Object?> map => <Map<String, Object?>>[map],
      _ => const <Map<String, Object?>>[],
    };
  }

  static int? _tryParseInitializingPid(List<Map<String, Object?>> events) {
    for (final item in events) {
      if (item case {
        _eventKey: _widgetPreviewInitializingEvent,
        _paramsKey: {ParameterNames.pid: final int pid},
      } when pid > 0) {
        return pid;
      }
    }
    return null;
  }

  static ({
    Uri dtdUri,
    String? previewService,
    String? scaffoldService,
    String? webPreviewUri,
  })?
  _tryParseStartedEvent(List<Map<String, Object?>> events) {
    for (final item in events) {
      if (item case {
        _eventKey: _widgetPreviewStartedEvent,
        _paramsKey: final Map<String, Object?> params,
      }) {
        final dtdUriString = params[_dtdUriKey] as String?;
        if (dtdUriString == null) continue;
        final dtdUri = Uri.tryParse(dtdUriString);
        if (dtdUri == null || !_isAllowedDtdUri(dtdUri)) continue;
        final webPreviewUri = switch (params[_urlKey]) {
          final String url when url.isNotEmpty => url,
          _ => null,
        };
        return (
          dtdUri: dtdUri,
          previewService: params[_previewServiceKey] as String?,
          scaffoldService: params[_scaffoldServiceKey] as String?,
          webPreviewUri: webPreviewUri,
        );
      }
    }
    return null;
  }

  Future<void> _tryPopulateWebPreviewUri(
    _ResolvedPreviewSession session,
  ) async {
    if (session.webPreviewUri != null || session.dtd.isClosed) return;
    try {
      final info = await session.dtd.call(
        session.previewService,
        _getServiceInfoMethod,
      );
      _updateWebPreviewUri(session, info.result);
    } on RpcException {
      // Best-effort metadata lookup; leave webPreviewUri unset if unavailable.
    } catch (error) {
      if (!_isDtdTransportFailure(error, session.dtd)) rethrow;
      // Best-effort metadata lookup; leave webPreviewUri unset if unavailable.
    }
  }

  static void _updateWebPreviewUri(
    _ResolvedPreviewSession session,
    Map<String, Object?> serviceInfo,
  ) {
    if (serviceInfo[_webPreviewUriKey] case final String uri
        when uri.isNotEmpty) {
      session.webPreviewUri = uri;
      session.headlessSession?.webPreviewUri = uri;
    }
  }

  static Map<String, String> _buildSidecarUriFields({
    required String previewId,
    required String root,
    String? brightness,
  }) => {
    _sidecarUriKey: _buildSidecarUri(
      authorityAndPath: _liveSidecarTarget,
      brightness: brightness,
      previewId: previewId,
      root: root,
    ),
    _legacySidecarUriKey: _buildSidecarUri(
      authorityAndPath: _legacySidecarTarget,
      brightness: brightness,
      previewId: previewId,
      root: root,
    ),
  };

  static String _buildSidecarUri({
    required String authorityAndPath,
    required String previewId,
    required String root,
    String? brightness,
  }) {
    final query = [
      '${ParameterNames.root}=${Uri.encodeComponent(root)}',
      '${ParameterNames.previewId}=${Uri.encodeComponent(previewId)}',
      '${ParameterNames.brightness}=${Uri.encodeComponent(brightness ?? '')}',
    ].join('&');
    return 'sidecar://$authorityAndPath?$query';
  }

  static bool _isAllowedDtdUri(Uri uri) {
    if (uri.scheme != _wsScheme && uri.scheme != _wssScheme) return false;
    final host = uri.host;
    if (host.isEmpty) return false;
    if (host == 'localhost') return true;
    final address = InternetAddress.tryParse(host);
    return address != null && address.isLoopback;
  }

  static bool _isWidgetPreviewServiceName(String name) =>
      name == _widgetPreviewServicePrefix ||
      name.startsWith('$_widgetPreviewServicePrefix-');

  static String _deriveScaffoldServiceName(String previewService) {
    const prefixWithDash = '$_widgetPreviewServicePrefix-';
    if (previewService.startsWith(prefixWithDash)) {
      final suffix = previewService.substring(prefixWithDash.length);
      return '$_previewScaffoldServicePrefix-$suffix';
    }
    return _previewScaffoldServicePrefix;
  }

  static String _deriveScaffoldStreamName(String previewService) {
    const prefixWithDash = '$_widgetPreviewServicePrefix-';
    if (previewService.startsWith(prefixWithDash)) {
      final suffix = previewService.substring(prefixWithDash.length);
      return '$_widgetPreviewScaffoldStreamPrefix-$suffix';
    }
    return _widgetPreviewScaffoldStreamPrefix;
  }

  static String? _stripDataUriPrefix(String? imageBase64) {
    if (imageBase64 == null) return null;
    final commaIndex = imageBase64.indexOf(',');
    if (commaIndex != -1 && imageBase64.startsWith('data:')) {
      return imageBase64.substring(commaIndex + 1);
    }
    return imageBase64;
  }

  static bool _hasBlockingBuildOrLayoutError(
    List<Map<String, Object?>> diagnostics,
  ) => diagnostics.any((diagnostic) {
    final phase = diagnostic[_phaseKey];
    return phase == _buildPhase || phase == _layoutPhase;
  });

  static Map<String, Object?> _buildGalleryErrorItem({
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

  static List<Map<String, Object?>> _extractMapList(Object? rawList) =>
      switch (rawList) {
        final List<Object?> items => [
          for (final item in items)
            if (item is Map<String, Object?>) item,
        ],
        _ => <Map<String, Object?>>[],
      };

  static String _formatGallerySummaryText({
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

  static String _formatGalleryItemLine(Map<String, Object?> item) {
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
      return '- `$previewId`$metaSuffix: ok';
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

  static String _formatPreviewListText(List<Map<String, Object?>> previews) {
    if (previews.isEmpty) {
      return 'No widget previews found.';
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

  static String _formatPreviewEntryLine(Map<String, Object?> preview) {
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

  static String _formatCaptureSummaryText({
    required List<Map<String, Object?>> diagnostics,
    required bool hasErrors,
    required String? name,
    required double? pixelRatio,
    required String previewId,
    required double? renderedHeight,
    required double? renderedWidth,
  }) {
    final nameSuffix = name != null && name.isNotEmpty ? ' ($name)' : '';
    final lines = <String>[
      'Preview: `$previewId`$nameSuffix',
      if (renderedWidth != null && renderedHeight != null)
        'Size: ${renderedWidth}x$renderedHeight'
            '${pixelRatio != null ? ' @ ${pixelRatio}x' : ''}',
      'Status: '
          '${hasErrors ? 'error (${diagnostics.length} diagnostic(s))' : 'ok'}',
      if (diagnostics.isNotEmpty) ...[
        'Diagnostics:',
        for (final diagnostic in diagnostics)
          '- [${diagnostic[_phaseKey] ?? 'unknown'}/'
              '${diagnostic[_kindKey] ?? 'unknown'}] '
              '${diagnostic[_summaryKey] ?? jsonEncode(diagnostic)}',
        jsonEncode(diagnostics),
      ],
    ];
    return lines.join('\n');
  }

  static void _appendBoundedLog(List<String> logs, String entry) {
    if (logs.length >= _maxCollectedLogLines) {
      logs.removeAt(0);
    }
    logs.add(entry);
  }
}

typedef _ProcessGroupTerminator =
    Future<bool> Function({required int? processPid, required int? toolPid});

final class _ResolvedPreviewSession {
  _ResolvedPreviewSession({
    required this.dtd,
    required this.ownsDtdConnection,
    required this.previewService,
    required this.scaffoldService,
    this.headlessRootKey,
    this.headlessSession,
    this.webPreviewUri,
  });

  final DartToolingDaemon dtd;
  final String? headlessRootKey;
  final _HeadlessPreviewSession? headlessSession;
  final bool ownsDtdConnection;
  final String previewService;
  final String scaffoldService;
  String? webPreviewUri;
}

final class _HeadlessPreviewSession {
  _HeadlessPreviewSession({
    required this.dtd,
    required this.dtdUri,
    required this.previewService,
    required this.process,
    required this.scaffoldService,
    this.toolPid,
    this.webPreviewUri,
  });

  final DartToolingDaemon dtd;
  final Uri dtdUri;
  final String previewService;
  final Process process;
  final String scaffoldService;
  final int? toolPid;
  String? webPreviewUri;
  bool disposed = false;
}

final class _StartingHeadlessAttempt {
  bool cancelled = false;
  bool _killed = false;
  Process? process;
  int? toolPid;
  void Function()? onCancel;

  Future<bool> cancel(_ProcessGroupTerminator terminator) async {
    cancelled = true;
    onCancel?.call();
    final activeProcess = process;
    if ((activeProcess == null && toolPid == null) || _killed) {
      return true;
    }
    _killed = true;
    return terminator(processPid: activeProcess?.pid, toolPid: toolPid);
  }

  Future<void> killIfNotKilled(_ProcessGroupTerminator terminator) async {
    final activeProcess = process;
    if ((activeProcess != null || toolPid != null) && !_killed) {
      _killed = true;
      await terminator(processPid: activeProcess?.pid, toolPid: toolPid);
    }
  }
}

final class _HeadlessStartupException implements Exception {
  _HeadlessStartupException(this.message);

  final String message;

  @override
  String toString() => message;
}

sealed class _RootValidationResult {
  const _RootValidationResult();
}

final class _ValidRootResult extends _RootValidationResult {
  const _ValidRootResult({required this.normalizedRoot, required this.rootUri});

  final String normalizedRoot;
  final String rootUri;
}

final class _InvalidRootResult extends _RootValidationResult {
  const _InvalidRootResult(this.errorResult);

  final CallToolResult errorResult;
}
