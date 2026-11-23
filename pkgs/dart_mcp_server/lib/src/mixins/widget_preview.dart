// Copyright (c) 2026, the Dart project authors.  Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.

/// A mixin that provides tools for discovering, rendering, and managing Flutter
/// widget previews via the Dart Tooling Daemon (DTD).
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io'
    show InternetAddress, Platform, Process, ProcessException, ProcessResult;

import 'package:dart_mcp/server.dart';
import 'package:dtd/dtd.dart';
import 'package:file/file.dart';
import 'package:json_rpc_2/json_rpc_2.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:web_socket/web_socket.dart';
import 'package:yaml/yaml.dart';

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
part 'widget_preview_render.dart';
part 'widget_preview_roots.dart';
part 'widget_preview_selection.dart';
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
const _defaultHeadlessIdleTimeout = Duration(minutes: 15);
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
const _largeTextVariant = 'large_text';
const _largeTextScaleFactor = 2.0;
const _layoutPhase = 'layout';
const _lenientUtf8Decoder = Utf8Decoder(allowMalformed: true);
const _listFlag = '--list';
const _listPreviewsMethod = 'listPreviews';
const _livePreviewPaneEnvVar = 'DART_MCP_LIVE_PREVIEW_PANE';
const _livePreviewUrlKey = 'livePreviewUrl';
const _liveSegment = 'live';
const _machineFlag = '--machine';
const _maxCollectedLogLines = 500;
const _maxInlineGalleryImageChars = 650_000;
const _maxPumpMs = 2_000;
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
const _severityError = 'error';
const _severityKey = 'severity';
const _severityWarning = 'warning';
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
const _unchangedFromPreviousKey = 'unchangedFromPrevious';
const _uriKey = 'uri';
const _urlKey = 'url';
const _variantKey = 'variant';
const _variantsKey = 'variants';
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
  /// Active warm headless sessions keyed by canonicalized project root path.
  final _headlessSessions = <String, _HeadlessPreviewSession>{};

  /// In-flight headless startup futures keyed by canonicalized project root.
  final _pendingHeadlessSessions = <String, Future<_HeadlessPreviewSession>>{};

  /// Latest saved selection snapshots keyed by canonicalized project root.
  final _selectionSnapshotsByRootKey = <String, _StoredSelectionSnapshot>{};

  /// Active startup attempts keyed by canonicalized project root for
  /// cancellation before a session finishes initializing.
  final _startingAttempts = <String, _StartingHeadlessAttempt>{};

  /// Previous single-preview PNG `(length, hashCode)` signatures keyed by
  /// root, preview ID, and display overrides to detect unchanged renders.
  final _previousImageSignatures = <String, (int length, int hash)>{};

  /// Canonicalized root key of the most recently saved scoped selection.
  String? _lastSelectionRootKey;

  /// Latest saved selection snapshot when no single project root was resolved.
  _StoredSelectionSnapshot? _unscopedSelectionSnapshot;

  bool _isShuttingDown = false;

  /// Bridges `@protected` [connectedDtds] for part-file extension methods.
  Iterable<DartToolingDaemon> get _connectedDtds => connectedDtds;

  /// Optional host IDE live-preview pane RPC configuration parsed from
  /// `DART_MCP_LIVE_PREVIEW_PANE`.
  late final Map<String, Object?>? _livePreviewPaneRpc =
      parseLivePreviewPaneEnv(Platform.environment[_livePreviewPaneEnvVar]);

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

  /// Maximum duration an idle owned headless daemon stays warm before automatic
  /// disposal, or `null` to disable idle reaping.
  @visibleForTesting
  Duration? headlessIdleTimeout = _defaultHeadlessIdleTimeout;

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
    registerTool(saveWidgetPreviewSelectionTool, _saveWidgetPreviewSelection);
    registerTool(stopWidgetPreviewTool, _stopWidgetPreview);
    addResource(widgetPreviewViewerResource, _readWidgetPreviewViewerResource);
    addResource(
      widgetPreviewSelectionResource,
      _readWidgetPreviewSelectionResource,
    );
    return super.initialize(request);
  }

  /// Resource URI for the interactive MCP App widget preview viewer.
  @visibleForTesting
  static const widgetPreviewViewerUri = 'ui://widget-preview/viewer.html';

  /// Resource URI for the latest widget preview region selections and crops.
  @visibleForTesting
  static const widgetPreviewSelectionUri = 'widget-preview://selection/latest';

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

  /// MCP resource exposing JSON selection coordinates and cropped PNG blobs.
  @visibleForTesting
  static final widgetPreviewSelectionResource = Resource(
    uri: widgetPreviewSelectionUri,
    name: 'Widget Preview Selection Crops',
    description:
        'Cropped PNG images and logical coordinates for the latest selected '
        'widget preview regions and points.',
    mimeType: _jsonMimeType,
  );

  /// All MCP tools exposed by [WidgetPreviewSupport].
  @visibleForTesting
  static final allTools = <Tool>[
    listWidgetPreviewsTool,
    renderWidgetPreviewTool,
    saveWidgetPreviewSelectionTool,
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
  )..categories = [.flutter];

  /// Tool to render a Flutter `@Preview` off-screen and capture diagnostics and
  /// a PNG snapshot, or render all previews in an interactive gallery.
  @visibleForTesting
  static final renderWidgetPreviewTool = Tool(
    name: ToolNames.renderWidgetPreview.name,
    description:
        'Renders a Flutter widget preview by ID or unique preview name, or '
        'renders all previews in the project in an interactive gallery view '
        'when `previewId` is omitted or set to "*". Returns structured '
        'build/layout/paint diagnostics and PNG snapshots. Use proactively '
        'after creating or modifying Flutter widgets or UI to verify layout, '
        'overflow, and visual appearance without launching a full app.',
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
        ParameterNames.pumpMs: Schema.int(
          description:
              'Optional settle delay in milliseconds (0-2000) before '
              'capturing, useful for FutureBuilder or animations.',
          minimum: 0,
          maximum: _maxPumpMs,
        ),
        ParameterNames.variants: Schema.list(
          description:
              'Optional appearance/accessibility variants to capture in one '
              'call ("light", "dark", "large_text").',
          items: Schema.string(
            enumValues: [_brightnessLight, _brightnessDark, _largeTextVariant],
          ),
        ),
      },
      required: [ParameterNames.root],
      additionalProperties: false,
    ),
  )..categories = [.flutter];

  /// MCP App-scoped tool for persisting interactive widget preview selections
  /// and cropped region images.
  @visibleForTesting
  static final saveWidgetPreviewSelectionTool = Tool(
    name: ToolNames.saveWidgetPreviewSelection.name,
    description:
        'Saves selected widget preview regions, points, and cropped PNG '
        'images from the interactive widget preview viewer.',
    annotations: ToolAnnotations(
      title: 'Save widget preview selection',
      idempotentHint: true,
    ),
    meta: Meta.fromMap(const {
      _uiMetaKey: {
        _visibilityKey: [_appVisibility],
      },
    }),
    inputSchema: Schema.object(
      properties: {
        ParameterNames.projectRoot: Schema.string(
          description:
              'Optional Flutter project root URI or path associated with the '
              'selected widget previews.',
        ),
        ParameterNames.selections: Schema.list(
          description:
              'Selected widget preview regions and points ordered 1..N.',
          items: Schema.object(
            properties: {
              _kindKey: Schema.string(
                description: 'Selection kind ("region" or "point").',
                enumValues: [_regionKind, _pointKind],
              ),
              ParameterNames.previewId: Schema.string(
                description: 'Canonical preview identifier.',
              ),
              _previewNameKey: Schema.string(
                description: 'Display name of the preview.',
              ),
              _xKey: Schema.num(description: 'Logical X coordinate.'),
              _yKey: Schema.num(description: 'Logical Y coordinate.'),
              ParameterNames.width: Schema.num(
                description: 'Logical selection width (0 for points).',
              ),
              ParameterNames.height: Schema.num(
                description: 'Logical selection height (0 for points).',
              ),
              _previewWidthKey: Schema.num(
                description: 'Logical preview width.',
              ),
              _previewHeightKey: Schema.num(
                description: 'Logical preview height.',
              ),
              ParameterNames.brightness: Schema.string(
                description: 'Preview brightness ("light", "dark", "default").',
              ),
              _textScaleFragmentKey: Schema.num(
                description: 'Text scale factor.',
              ),
              _zoomKey: Schema.num(description: 'Viewer zoom level.'),
              _croppedImageBase64Key: Schema.string(
                description: 'Optional base64-encoded PNG crop for regions.',
              ),
              _widgetsKey: Schema.list(
                description: 'Optional matched widget metadata entries.',
                items: Schema.object(),
              ),
            },
          ),
        ),
      },
      required: [ParameterNames.selections],
      additionalProperties: false,
    ),
  )..categories = [.flutter];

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
  )..categories = [.flutter];

  /// Parses loopback `ws://` / `wss://` DTD URIs from
  /// `dart tooling-daemon --list` human-readable or JSON output.
  @visibleForTesting
  static List<Uri> parseDtdListOutput(String output) =>
      _parseDtdListOutput(output);

  /// Serves the self-contained MCP App viewer HTML for
  /// [widgetPreviewViewerUri] and records resource-read analytics.
  ReadResourceResult _readWidgetPreviewViewerResource(
    ReadResourceRequest request,
  ) {
    final watch = Stopwatch()..start();
    final html = buildWidgetPreviewViewerHtml(
      livePreviewPaneRpc: _livePreviewPaneRpc,
    );
    final result = ReadResourceResult(
      contents: [
        TextResourceContents(
          uri: request.uri,
          text: html,
          mimeType: _mcpAppMimeType,
          meta: Meta.fromMap(const {
            _uiMetaKey: {_prefersBorderKey: false},
          }),
        ),
      ],
    );
    watch.stop();
    _trySendReadResourceAnalytics(
      kind: .widgetPreviewViewer,
      length: result.contents.length,
      elapsedMilliseconds: watch.elapsedMilliseconds,
    );
    return result;
  }

  /// Sends a best-effort [AnalyticsEvent.readResource] metric for [kind].
  void _trySendReadResourceAnalytics({
    required int elapsedMilliseconds,
    required ResourceKind kind,
    required int length,
  }) {
    try {
      analytics?.send(
        createDartMCPEvent(
          clientInfo: clientInfo,
          serverInfo: implementation,
          type: AnalyticsEvent.readResource.name,
          additionalData: ReadResourceMetrics(
            kind: kind,
            length: length,
            elapsedMilliseconds: elapsedMilliseconds,
          ),
        ),
      );
    } on Object catch (e) {
      log(.warning, 'Error sending analytics event: $e');
    }
  }

  /// Handles [listWidgetPreviewsTool] by resolving or starting a preview
  /// session and querying `listPreviews` over DTD.
  Future<CallToolResult> _listWidgetPreviews(CallToolRequest request) async {
    final (
      :activeRootCount,
      :errorResult,
      :normalizedRoot,
      :requestedRoot,
      rootUri: _,
    ) = await _validateAndNormalizeRoot(
      request.arguments,
    );
    if (errorResult != null) return errorResult;

    final args = request.arguments ?? const <String, Object?>{};
    final resolvedFileUri = _normalizeOptionalFileUri(
      args[ParameterNames.fileUri] as String?,
      normalizedRoot: requestedRoot,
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
        final previews = _extractPreviewEntries(response.result[_previewsKey]);
        return CallToolResult(
            content: [Content.text(text: _formatPreviewListText(previews))],
            structuredContent: {_previewsKey: previews},
          )
          ..customMetrics = WidgetPreviewMetrics(
            coldStart: session.coldStart,
            previewCount: previews.length,
          );
      },
    );
  }

  /// Runs [operation] against a resolved preview session for [normalizedRoot],
  /// performing a single eviction and respawn or DTD re-probe if a warm
  /// session has disconnected or hung (including warm owned scaffold connect
  /// timeouts, whose worst-case recovery spans scaffold wait + startup +
  /// scaffold wait).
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
      return await _runWithHeadlessLease(rootKey, session, operation);
    } on _UnsupportedFlutterVersionException catch (e) {
      if (e.evictOwnedSession && session != null && session.ownsProcess) {
        await _evictSession(rootKey, session);
      }
      return _errorResultFromException(e, context: context);
    } on Object catch (error, stackTrace) {
      final failedSession = session;
      final recoverable =
          failedSession != null &&
          (error is _ScaffoldConnectTimeoutException
              ? failedSession.ownsProcess && !failedSession.coldStart
              : _isRecoverableSessionFailure(error, failedSession.dtd));
      if (!recoverable) {
        if (error is! _ServiceDisappearedException &&
            error is! _ScaffoldConnectTimeoutException) {
          log(.error, '$context: $error\n$stackTrace');
        }
        return _errorResultFromException(error, context: context);
      }

      log(
        .warning,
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
          return await _runWithHeadlessLease(
            rootKey,
            respawnedSession,
            operation,
          );
        } on Object catch (retryError, retryStack) {
          if (respawnedSession != null &&
              (retryError is _ScaffoldConnectTimeoutException ||
                  _isRecoverableSessionFailure(
                    retryError,
                    respawnedSession.dtd,
                  ) ||
                  (retryError is _UnsupportedFlutterVersionException &&
                      retryError.evictOwnedSession))) {
            await _evictSession(rootKey, respawnedSession);
          }
          log(
            .error,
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
      } on _UnsupportedFlutterVersionException catch (e) {
        return _errorResultFromException(e, context: context);
      } on _ScaffoldConnectTimeoutException catch (e) {
        return _errorResultFromException(e, context: context);
      } on Object catch (retryError, retryStack) {
        if (retryError is! _ServiceDisappearedException ||
            !retryError.isTransientScaffold) {
          log(
            .error,
            '$context failed after external DTD re-probe: '
            '$retryError\n$retryStack',
          );
        }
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

  /// Handles [stopWidgetPreviewTool] by terminating any warm or starting
  /// headless widget preview process owned for `root`.
  Future<CallToolResult> _stopWidgetPreview(CallToolRequest request) async {
    final (
      :errorResult,
      :normalizedRoot,
      activeRootCount: _,
      requestedRoot: _,
      rootUri: _,
    ) = await _validateAndNormalizeRoot(
      request.arguments,
    );
    if (errorResult != null) return errorResult;

    final rootKey = _rootCacheKey(normalizedRoot);
    _previousImageSignatures.removeWhere((k, _) => k.startsWith('$rootKey|'));
    _selectionSnapshotsByRootKey.remove(rootKey);
    if (_lastSelectionRootKey == rootKey) {
      _lastSelectionRootKey = null;
    }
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
    _previousImageSignatures.clear();
    _selectionSnapshotsByRootKey.clear();
    _unscopedSelectionSnapshot = null;
    _lastSelectionRootKey = null;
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
}

/// Parses the `DART_MCP_LIVE_PREVIEW_PANE` JSON configuration.
///
/// Expects a JSON object containing non-empty `method` and `uri` strings plus
/// an optional `params` JSON object, returning `null` if [raw] is null or
/// whitespace-only, or throwing a [FormatException] on invalid input.
@visibleForTesting
Map<String, Object?>? parseLivePreviewPaneEnv(String? raw) {
  final trimmed = raw?.trim();
  if (trimmed == null || trimmed.isEmpty) return null;
  final decoded = jsonDecode(trimmed);
  if (decoded case {
    ParameterNames.method: final String method,
    _uriKey: final String uri,
  } when method.isNotEmpty && uri.isNotEmpty) {
    final rawParams = decoded[_paramsKey];
    if (rawParams != null && rawParams is! Map<String, Object?>) {
      throw const FormatException(
        '$_livePreviewPaneEnvVar "$_paramsKey" must be a JSON object.',
      );
    }
    return {
      ParameterNames.method: method,
      _uriKey: uri,
      if (rawParams is Map<String, Object?>) _paramsKey: rawParams,
    };
  }
  throw const FormatException(
    '$_livePreviewPaneEnvVar must be a JSON object with non-empty '
    '"${ParameterNames.method}" and "$_uriKey" strings.',
  );
}
