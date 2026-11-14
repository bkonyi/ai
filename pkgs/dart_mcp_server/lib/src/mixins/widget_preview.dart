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

part 'widget_preview_formatting.dart';
part 'widget_preview_headless.dart';
part 'widget_preview_roots.dart';
part 'widget_preview_session.dart';

/// Signature for connecting to a Dart Tooling Daemon WebSocket [uri].
typedef DtdConnector = Future<DartToolingDaemon> Function(Uri uri);

const _allPreviewsWildcard = '*';
const _appUrlKey = 'appUrl';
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
const _dataUriPrefix = 'data:';
const _defaultGalleryCaptureTimeout = Duration(seconds: 45);
const _defaultHeadlessStartupTimeout = Duration(seconds: 90);
const _defaultRpcTimeout = Duration(seconds: 45);
const _defaultScaffoldConnectTimeout = Duration(
  milliseconds: _defaultSyncTimeoutMs,
);
const _defaultScaffoldPollInterval = Duration(milliseconds: 50);
const _defaultStdioDrainTimeout = Duration(milliseconds: 250);
const _defaultSyncTimeoutMs = 30_000;
const _diagnosticsKey = 'diagnostics';
const _dtdCoreServiceLabel = 'DTD';
const _dtdUriKey = 'dtdUri';
const _embedFragmentParam = 'embed=1';
const _errorCountKey = 'errorCount';
const _errorMessageKey = 'errorMessage';
const _errorPreviewCountKey = 'errorPreviewCount';
const _eventKey = 'event';
const _fileScheme = 'file';
const _flutterBatExecutable = 'flutter.bat';
const _flutterExecutable = 'flutter';
const _functionNameKey = 'functionName';
const _getRegisteredServicesMethod = 'getRegisteredServices';
const _getServiceInfoMethod = 'getServiceInfo';
const _groupKey = 'group';
const _hasErrorKey = 'hasError';
const _hasErrorsKey = 'hasErrors';
const _headlessFlag = '--headless';
const _httpScheme = 'http';
const _httpsScheme = 'https';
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
const _livePreviewUrlKey = 'livePreviewUrl';
const _liveSegment = 'live';
const _liveSidecarTarget = 'flutter-widget-preview-live/live/live';
const _machineFlag = '--machine';
const _maxCollectedLogLines = 500;
const _maxInlineGalleryImageChars = 650_000;
const _mcpAppMimeType = 'text/html;profile=mcp-app';
const _minimumFlutterVersion = 'Flutter >= 3.50';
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
const _textScaleFragmentKey = 'textScale';
const _timeoutMsKey = 'timeoutMs';
const _toolingDaemonCommand = 'tooling-daemon';
const _totalCountKey = 'totalCount';
const _uiMetaKey = 'ui';
const _uriKey = 'uri';
const _urlKey = 'url';
const _webPreviewUriKey = 'webPreviewUri';
const _widgetPreviewCommand = 'widget-preview';
const _widgetPreviewDirectoryName = '.widget_preview';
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
  final _cachedExternalServices = <String, String>{};
  final _headlessSessions = <String, _HeadlessPreviewSession>{};
  final _pendingHeadlessSessions = <String, Future<_HeadlessPreviewSession>>{};
  final _startingAttempts = <String, _StartingHeadlessAttempt>{};
  bool _isShuttingDown = false;

  Iterable<DartToolingDaemon> get _connectedDtds => connectedDtds;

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

  /// Maximum duration to wait for a single DTD RPC call before treating the
  /// preview session as hung.
  @visibleForTesting
  Duration rpcTimeout = _defaultRpcTimeout;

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

  /// Parses loopback `ws://` / `wss://` DTD URIs from
  /// `dart tooling-daemon --list` human-readable or JSON output.
  @visibleForTesting
  static List<Uri> parseDtdListOutput(String output) =>
      _parseDtdListOutput(output);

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

  Future<CallToolResult> _listWidgetPreviews(CallToolRequest request) async {
    final int activeRootCount;
    final String normalizedRoot;
    switch (await _validateAndNormalizeRoot(request.arguments)) {
      case _InvalidRootResult(:final errorResult):
        return errorResult;
      case _ValidRootResult(
        activeRootCount: final rootCount,
        normalizedRoot: final resolvedRoot,
      ):
        activeRootCount = rootCount;
        normalizedRoot = resolvedRoot;
    }

    final args = request.arguments ?? const <String, Object?>{};
    final rawFileUri = args[ParameterNames.fileUri] as String?;
    final resolvedFileUri = _normalizeOptionalFileUri(
      rawFileUri,
      normalizedRoot: normalizedRoot,
    );
    final sync = args[ParameterNames.sync] as bool? ?? true;

    return _executeWithSessionRecovery(
      activeRootCount: activeRootCount,
      context: 'Failed to list widget previews',
      normalizedRoot: normalizedRoot,
      operation: (session) async {
        final response = await _callPreviewService(
          session,
          _listPreviewsMethod,
          params: {
            ParameterNames.fileUri: ?resolvedFileUri,
            ParameterNames.sync: sync,
          },
        );
        final previews = _extractMapList(response.result[_previewsKey]);
        return CallToolResult(
          content: [Content.text(text: _formatPreviewListText(previews))],
          structuredContent: {_previewsKey: previews},
        );
      },
    );
  }

  Future<CallToolResult> _renderWidgetPreview(CallToolRequest request) async {
    final int activeRootCount;
    final String normalizedRoot;
    final String rootUri;
    switch (await _validateAndNormalizeRoot(request.arguments)) {
      case _InvalidRootResult(:final errorResult):
        return errorResult;
      case _ValidRootResult(
        activeRootCount: final rootCount,
        normalizedRoot: final resolvedRoot,
        rootUri: final resolvedUri,
      ):
        activeRootCount = rootCount;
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

    return _executeWithSessionRecovery(
      activeRootCount: activeRootCount,
      context: isGallery
          ? 'Failed to render widget preview gallery'
          : 'Failed to render widget preview "$targetPreviewId"',
      normalizedRoot: normalizedRoot,
      operation: (session) async {
        if (sync) {
          final syncResponse = await _callPreviewService(
            session,
            _syncPreviewsMethod,
            params: {_timeoutMsKey: _defaultSyncTimeoutMs},
          );
          if (syncResponse.result[_compileSuccessKey] == false) {
            await _tryPopulateWebPreviewUri(session, rpcTimeout: rpcTimeout);
            final compileError =
                (syncResponse.result[_compileErrorKey] as String?) ??
                'Failed to compile widget previews.';
            final livePreviewUrl = _buildLivePreviewUrl(
              brightness: brightness,
              height: height,
              previewId: targetPreviewId,
              textScaleFactor: textScaleFactor,
              webPreviewUri: session.webPreviewUri,
              width: width,
            );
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
                _livePreviewUrlKey: ?livePreviewUrl,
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
          return _renderWidgetPreviewGallery(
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
          if (!await _isScaffoldReady(session, scaffoldConnected: true)) {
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
        await _tryPopulateWebPreviewUri(session, rpcTimeout: rpcTimeout);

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
        final livePreviewUrl = _buildLivePreviewUrl(
          brightness: resolvedBrightness,
          height: height,
          previewId: resolvedPreviewId,
          textScaleFactor: resolvedTextScaleFactor,
          webPreviewUri: session.webPreviewUri,
          width: width,
        );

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
            _livePreviewUrlKey: ?livePreviewUrl,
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
      },
    );
  }

  Future<CallToolResult> _executeWithSessionRecovery({
    required int activeRootCount,
    required String context,
    required String normalizedRoot,
    required Future<CallToolResult> Function(_ResolvedPreviewSession session)
    operation,
  }) async {
    final rootKey = _rootCacheKey(normalizedRoot);
    _ResolvedPreviewSession? session;
    try {
      session = await _resolvePreviewSession(
        normalizedRoot,
        activeRootCount: activeRootCount,
      );
      return await operation(session);
    } on _WidgetPreviewToolException catch (e) {
      if (e is _UnsupportedFlutterVersionException &&
          session != null &&
          session.ownsProcess) {
        await _evictSession(rootKey, session);
      }
      return _errorResultFromException(e, context: context);
    } on Object catch (error, stackTrace) {
      final failedSession = session;
      if (failedSession == null ||
          !_isRecoverableSessionFailure(error, failedSession.dtd)) {
        log(LoggingLevel.error, '$context: $error\n$stackTrace');
        return _errorResultFromException(error, context: context);
      }

      log(
        LoggingLevel.warning,
        '$context encountered hung or disconnected preview session '
        '(ownsProcess: ${failedSession.ownsProcess}): $error. '
        'Attempting single recovery.',
      );
      await _evictSession(rootKey, failedSession);
      session = null;

      if (failedSession.ownsProcess) {
        _ResolvedPreviewSession? respawnedSession;
        try {
          respawnedSession =
              await _tryResolveCachedHeadlessSession(rootKey) ??
              await _startOrJoinHeadlessSession(normalizedRoot);
          return await operation(respawnedSession);
        } on Object catch (retryError, retryStack) {
          if (respawnedSession != null &&
              (_isRecoverableSessionFailure(retryError, respawnedSession.dtd) ||
                  retryError is _UnsupportedFlutterVersionException)) {
            await _evictSession(rootKey, respawnedSession);
          }
          log(
            LoggingLevel.error,
            '$context failed after headless respawn retry: '
            '$retryError\n$retryStack',
          );
          return _errorResultFromException(retryError, context: context);
        } finally {
          if (respawnedSession != null && respawnedSession.ownsDtdConnection) {
            await _closeDtdQuietly(respawnedSession.dtd);
          }
        }
      }

      _ResolvedPreviewSession? reprobedSession;
      try {
        reprobedSession = await _reprobeExternalPreviewSession(
          normalizedRoot,
          activeRootCount: activeRootCount,
        );
        if (reprobedSession == null) {
          return _externalSessionUnresponsiveResult(
            cause: error,
            context: context,
            normalizedRoot: normalizedRoot,
          );
        }
        return await operation(reprobedSession);
      } on _WidgetPreviewToolException catch (e) {
        return _errorResultFromException(e, context: context);
      } on Object catch (retryError, retryStack) {
        log(
          LoggingLevel.error,
          '$context failed after external DTD re-probe: '
          '$retryError\n$retryStack',
        );
        if (reprobedSession == null ||
            _isRecoverableSessionFailure(retryError, reprobedSession.dtd)) {
          return _externalSessionUnresponsiveResult(
            cause: retryError,
            context: context,
            normalizedRoot: normalizedRoot,
          );
        }
        return _errorResultFromException(retryError, context: context);
      } finally {
        if (reprobedSession != null && reprobedSession.ownsDtdConnection) {
          await _closeDtdQuietly(reprobedSession.dtd);
        }
      }
    } finally {
      if (session != null && session.ownsDtdConnection) {
        await _closeDtdQuietly(session.dtd);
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
        if (!await _isScaffoldReady(session, scaffoldConnected: true)) {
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
      } on Object catch (error) {
        if (error is _UnsupportedFlutterVersionException ||
            _isRecoverableSessionFailure(error, session.dtd)) {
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

    await _tryPopulateWebPreviewUri(session, rpcTimeout: rpcTimeout);
    final hasErrors = errorCount > 0;
    final livePreviewUrl = _buildLivePreviewUrl(
      brightness: brightness,
      height: height,
      previewId: _allPreviewsWildcard,
      textScaleFactor: textScaleFactor,
      webPreviewUri: session.webPreviewUri,
      width: width,
    );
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
        _livePreviewUrlKey: ?livePreviewUrl,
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
      case _InvalidRootResult(:final errorResult):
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
    unawaited(_pendingHeadlessSessions.remove(rootKey));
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
    _cachedExternalServices.clear();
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
}
