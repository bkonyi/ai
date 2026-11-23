// Copyright (c) 2026, the Dart project authors.  Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.

part of 'widget_preview.dart';

const _localhostHost = 'localhost';
const _rpcFullDataKey = 'full';
const _rpcRecoverableMarkers = <String>[
  'timeoutexception',
  'connection closed',
  'client is closing',
  'client closed',
];

/// Zero-cost typed view over a `getServiceInfo` DTD RPC response map.
extension type const _PreviewServiceInfo.fromMap(Map<String, Object?> _value) {
  /// Filesystem path of the Flutter project or workspace root served by this
  /// preview daemon.
  String? get projectRoot => _value[_projectRootKey] as String?;

  /// Registered DTD service name for the widget preview daemon.
  String? get previewService => _value[_previewServiceKey] as String?;

  /// Registered DTD service name for the web preview scaffold client.
  String? get scaffoldService => _value[_scaffoldServiceKey] as String?;

  /// DTD event stream name emitting scaffold connection lifecycle events.
  String? get scaffoldStream => _value[_scaffoldStreamKey] as String?;

  /// Whether the web preview scaffold has connected to the daemon.
  bool get scaffoldConnected => _value[_scaffoldConnectedKey] == true;

  /// Parses and validates the `http://` or `https://` web preview server URI,
  /// if reported.
  String? parseWebPreviewUri() => _sanitizeWebPreviewUri(
    _value[_webPreviewUriKey] ?? _value[_urlKey] ?? _value[_appUrlKey],
  );
}

/// DTD session discovery, scaffold synchronization, and RPC error handling for
/// [WidgetPreviewSupport].
extension _WidgetPreviewSessionMethods on WidgetPreviewSupport {
  /// Invokes [method] on [session]'s widget preview daemon DTD service.
  Future<DTDResponse> _callPreviewService(
    _ResolvedPreviewSession session,
    String method, {
    Map<String, Object?>? params,
  }) => _runDtdRpc(
    session,
    action: () => session.dtd
        .call(session.previewService, method, params: params)
        .timeout(rpcTimeout),
    isPreviewServiceCall: true,
    method: method,
    service: session.previewService,
  );

  /// Invokes [method] on [session]'s preview scaffold DTD service, probing
  /// whether `previewService` is still alive if the scaffold disappears.
  Future<DTDResponse> _callScaffoldService(
    _ResolvedPreviewSession session,
    String method, {
    Map<String, Object?>? params,
  }) async {
    try {
      return await _runDtdRpc(
        session,
        action: () => session.dtd
            .call(session.scaffoldService, method, params: params)
            .timeout(rpcTimeout),
        isPreviewServiceCall: false,
        method: method,
        service: session.scaffoldService,
      );
    } on _ServiceDisappearedException catch (e) {
      await _handleDisappearedScaffold(session, e.cause);
      rethrow;
    } on RpcException catch (e) {
      if (e.code == RpcErrorCodes.kServiceDisappeared ||
          e.code == RpcErrorCodes.kConnectionFailed) {
        await _handleDisappearedScaffold(session, e);
      }
      rethrow;
    }
  }

  /// Distinguishes a transient scaffold reload (when `previewService` is still
  /// responsive) from a dead headless session that should be evicted.
  Future<void> _handleDisappearedScaffold(
    _ResolvedPreviewSession session,
    RpcException cause,
  ) async {
    var previewServiceAlive = false;
    try {
      await session.dtd
          .call(session.previewService, _getServiceInfoMethod)
          .timeout(rpcTimeout);
      previewServiceAlive = true;
    } on Object catch (probeError) {
      if (_isPreviewServiceOrTransportFailure(probeError, session.dtd)) {
        await _evictHeadlessIfPresent(session);
      }
    }
    if (previewServiceAlive) {
      // `previewService` is still alive, so the scaffold is likely
      // re-registering (e.g., during a hot restart); surface the transient
      // RPC error without killing the healthy warm process.
      throw _ServiceDisappearedException(cause, isTransientScaffold: true);
    }
  }

  /// Evicts [session]'s owned headless process if one is attached.
  Future<void> _evictHeadlessIfPresent(_ResolvedPreviewSession session) async {
    if (session case _ResolvedPreviewSession(
      :final headlessRootKey?,
      :final headlessSession?,
    )) {
      await _evictHeadlessSession(headlessRootKey, headlessSession);
    }
  }

  /// Executes DTD RPC [action], classifying missing methods as either an
  /// unsupported Flutter SDK version (if [service] is still registered) or a
  /// disappeared service, and evicting broken owned sessions.
  Future<T> _runDtdRpc<T>(
    _ResolvedPreviewSession session, {
    required Future<T> Function() action,
    required bool isPreviewServiceCall,
    required String method,
    required String service,
  }) async {
    try {
      return await action();
    } on Object catch (error) {
      if (error is RpcException &&
          error.code == RpcErrorCodes.kMethodNotFound) {
        if (await _isServiceRegistered(session.dtd, service) == true) {
          await _evictHeadlessIfPresent(session);
          throw _UnsupportedFlutterVersionException(
            'DTD method "$service.$method" is unavailable (${error.message})',
          );
        }
        if (isPreviewServiceCall) await _evictHeadlessIfPresent(session);
        throw _ServiceDisappearedException(error);
      }
      final shouldEvict = isPreviewServiceCall
          ? _isPreviewServiceOrTransportFailure(error, session.dtd)
          : _isDtdTransportFailure(error, session.dtd);
      if (shouldEvict) await _evictHeadlessIfPresent(session);
      rethrow;
    }
  }

  /// Returns whether [serviceName] is currently registered on [dtd], or `null`
  /// if querying `getRegisteredServices` fails.
  Future<bool?> _isServiceRegistered(
    DartToolingDaemon dtd,
    String serviceName,
  ) async {
    if (dtd.isClosed) return false;
    try {
      final registered = await dtd.getRegisteredServices().timeout(rpcTimeout);
      return _findServiceMethodNames(registered, serviceName) != null;
    } on Object {
      return null;
    }
  }

  /// Checks whether [session]'s scaffold service has registered
  /// `capturePreview`, throwing [_UnsupportedFlutterVersionException] when a
  /// connected scaffold registers other methods without `capturePreview`.
  Future<bool> _isScaffoldReady(
    _ResolvedPreviewSession session, {
    required bool scaffoldConnected,
  }) async {
    final registered = await _runDtdRpc(
      session,
      action: () => session.dtd.getRegisteredServices().timeout(rpcTimeout),
      isPreviewServiceCall: false,
      method: _getRegisteredServicesMethod,
      service: _dtdCoreServiceLabel,
    );
    final scaffoldMethods = _findServiceMethodNames(
      registered,
      session.scaffoldService,
    );
    if (scaffoldMethods == null) return false;
    if (scaffoldMethods.contains(_capturePreviewMethod)) return true;
    if (scaffoldConnected && scaffoldMethods.isNotEmpty) {
      throw _UnsupportedFlutterVersionException(
        'Scaffold service "${session.scaffoldService}" is missing required '
        'DTD method: $_capturePreviewMethod',
      );
    }
    return false;
  }

  /// Waits until [session]'s web preview scaffold reports `scaffoldConnected`
  /// and registers `capturePreview`, combining DTD stream notifications with
  /// bounded polling up to [scaffoldConnectTimeout].
  Future<void> _ensureScaffoldConnected(_ResolvedPreviewSession session) async {
    final initialResponse = await _callPreviewService(
      session,
      _getServiceInfoMethod,
    );
    final initialInfo = _PreviewServiceInfo.fromMap(initialResponse.result);
    _updateWebPreviewUri(session, initialInfo);
    if (initialInfo.scaffoldConnected &&
        await _isScaffoldReady(session, scaffoldConnected: true)) {
      return;
    }

    final scaffoldStream =
        initialInfo.scaffoldStream ??
        _deriveScaffoldStreamName(session.previewService);
    var wakeSignal = Completer<void>();
    final subscriptions = <StreamSubscription<DTDEvent>>[];
    final subscribedStreams = <String>[];

    Future<void> listenStream(String streamId, String expectedKind) async {
      subscriptions.add(
        session.dtd.onEvent(streamId).listen((event) {
          if (event.kind == expectedKind && !wakeSignal.isCompleted) {
            wakeSignal.complete();
          }
        }),
      );
      try {
        await session.dtd.streamListen(streamId).timeout(rpcTimeout);
        subscribedStreams.add(streamId);
      } on RpcException catch (e) {
        if (e.code != RpcErrorCodes.kStreamAlreadySubscribed) {
          log(.debug, 'Failed listening to DTD stream $streamId: $e');
        }
      }
    }

    final stopwatch = Stopwatch()..start();
    try {
      await listenStream(scaffoldStream, _scaffoldConnectedEvent);
      await listenStream(
        CoreDtdServiceConstants.servicesStreamId,
        CoreDtdServiceConstants.serviceRegisteredKind,
      );

      while (true) {
        final response = await _callPreviewService(
          session,
          _getServiceInfoMethod,
        );
        final info = _PreviewServiceInfo.fromMap(response.result);
        _updateWebPreviewUri(session, info);
        if (info.scaffoldConnected &&
            await _isScaffoldReady(session, scaffoldConnected: true)) {
          return;
        }
        final remaining = scaffoldConnectTimeout - stopwatch.elapsed;
        if (remaining <= .zero) {
          throw _ScaffoldConnectTimeoutException(
            'Timed out after $scaffoldConnectTimeout waiting for widget '
            'preview scaffold (${session.scaffoldService}) to connect.',
          );
        }
        final waitDuration = remaining < scaffoldPollInterval
            ? remaining
            : scaffoldPollInterval;
        await wakeSignal.future.timeout(waitDuration, onTimeout: () {});
        if (wakeSignal.isCompleted) wakeSignal = Completer<void>();
      }
    } finally {
      for (final subscription in subscriptions) {
        try {
          await subscription.cancel();
        } on Object {
          // Ignore cancellation errors during cleanup.
        }
      }
      for (final streamId in subscribedStreams) {
        try {
          if (!session.dtd.isClosed) await session.dtd.streamCancel(streamId);
        } on Object {
          // Ignore streamCancel errors on closed or disconnecting DTD sockets.
        }
      }
    }
  }

  /// Probes DTD instances already connected via [DartToolingDaemonSupport] for
  /// a widget preview service matching [normalizedRoot].
  Future<({_ResolvedPreviewSession? session, String? legacyServiceName})>
  _probeConnectedDtds(String normalizedRoot) async {
    String? connectedLegacyService;
    for (final dtd in _connectedDtds) {
      if (dtd.isClosed) continue;
      final (:session, :legacyServiceName) = await _probeDtdForPreviewService(
        dtd: dtd,
        normalizedRoot: normalizedRoot,
        ownsDtdConnection: false,
      );
      if (session != null) {
        return (session: session, legacyServiceName: connectedLegacyService);
      }
      connectedLegacyService ??= legacyServiceName;
    }
    return (session: null, legacyServiceName: connectedLegacyService);
  }

  /// Resolves an active widget preview session for [normalizedRoot] by checking
  /// connected DTDs, cached headless sessions, discovered external DTDs, and
  /// finally spawning a warm headless session.
  Future<_ResolvedPreviewSession> _resolvePreviewSession(
    String normalizedRoot, {
    required int activeRootCount,
  }) async {
    final rootKey = _rootCacheKey(normalizedRoot);

    // 1. Check already-connected DTD instances from DartToolingDaemonSupport.
    final (
      session: connectedSession,
      legacyServiceName: connectedLegacyService,
    ) = await _probeConnectedDtds(
      normalizedRoot,
    );
    if (connectedSession != null) return connectedSession;

    // 2. Check cached warm headless session or in-flight startup for this root.
    if (await _tryResolveCachedHeadlessSession(rootKey) case final cached?) {
      return cached;
    }
    if (_pendingHeadlessSessions[rootKey] case final inFlight?) {
      return _wrapHeadlessSession(rootKey, await inFlight);
    }

    // 3. Scan active DTD instances reported by `dart tooling-daemon --list`.
    final (matchedExternal, discoveredLegacyService) =
        await _scanDiscoveredDtds(normalizedRoot);
    if (matchedExternal != null) return matchedExternal;

    // Re-check cached session in case another caller finished starting a
    // headless session while `_discoverActiveDtdUris()` was suspended.
    if (await _tryResolveCachedHeadlessSession(rootKey) case final cached?) {
      return cached;
    }

    // Fail fast rather than colliding on `.widget_preview/` when an older
    // `< 3.50` session is registered on DTD without `getServiceInfo`.
    _throwIfLegacySessionCollides(
      activeRootCount: activeRootCount,
      connectedLegacyService: connectedLegacyService,
      discoveredLegacyService: discoveredLegacyService,
      normalizedRoot: normalizedRoot,
    );

    // 4. Spawn a warm headless session for `normalizedRoot`.
    return _startOrJoinHeadlessSession(normalizedRoot);
  }

  /// Re-probes external DTD instances for [normalizedRoot] without spawning a
  /// new headless daemon when an external session becomes unresponsive.
  Future<_ResolvedPreviewSession?> _reprobeExternalPreviewSession(
    String normalizedRoot, {
    required int activeRootCount,
  }) async {
    final (matchedDiscovered, discoveredLegacyService) =
        await _scanDiscoveredDtds(normalizedRoot);
    if (matchedDiscovered != null) return matchedDiscovered;

    final (
      session: connectedSession,
      legacyServiceName: connectedLegacyService,
    ) = await _probeConnectedDtds(
      normalizedRoot,
    );
    if (connectedSession != null) return connectedSession;

    _throwIfLegacySessionCollides(
      activeRootCount: activeRootCount,
      connectedLegacyService: connectedLegacyService,
      discoveredLegacyService: discoveredLegacyService,
      normalizedRoot: normalizedRoot,
    );
    return null;
  }

  /// Connects to each loopback DTD reported by `dart tooling-daemon --list` and
  /// returns the first preview session matching [normalizedRoot].
  Future<(_ResolvedPreviewSession?, String?)> _scanDiscoveredDtds(
    String normalizedRoot,
  ) async {
    String? legacyServiceName;
    for (final uri in await _discoverActiveDtdUris()) {
      DartToolingDaemon? dtd;
      try {
        dtd = await dtdConnector(uri);
        final (
          :session,
          legacyServiceName: legacy,
        ) = await _probeDtdForPreviewService(
          dtd: dtd,
          normalizedRoot: normalizedRoot,
          ownsDtdConnection: true,
        );
        if (session != null) {
          dtd = null;
          return (session, legacyServiceName);
        }
        legacyServiceName ??= legacy;
      } on _UnsupportedFlutterVersionException {
        rethrow;
      } on Object catch (e) {
        log(
          .debug,
          'Failed probing DTD at $uri for widget preview service: $e',
        );
      } finally {
        if (dtd != null) await _closeDtdQuietly(dtd);
      }
    }
    return (null, legacyServiceName);
  }

  /// Throws [_UnsupportedFlutterVersionException.legacyCollision] when an older
  /// `< 3.50` preview session is active and spawning would collide on
  /// `.widget_preview/`.
  void _throwIfLegacySessionCollides({
    required int activeRootCount,
    required String? connectedLegacyService,
    required String? discoveredLegacyService,
    required String normalizedRoot,
  }) {
    final legacyServiceName = connectedLegacyService ?? discoveredLegacyService;
    if (legacyServiceName == null) return;
    final widgetPreviewDir = fileSystem.directory(
      fileSystem.path.join(normalizedRoot, _widgetPreviewDirectoryName),
    );
    // For already-connected DTDs in a single-root workspace, assume a legacy
    // service belongs to this project; for discovered DTDs, require
    // `.widget_preview/` on disk so unrelated projects do not block spawns.
    if ((connectedLegacyService != null && activeRootCount <= 1) ||
        widgetPreviewDir.existsSync()) {
      throw _UnsupportedFlutterVersionException.legacyCollision(
        normalizedRoot: normalizedRoot,
        serviceName: legacyServiceName,
      );
    }
  }

  /// Returns a wrapped [_ResolvedPreviewSession] if a healthy warm headless
  /// session is cached for [rootKey], evicting it if its DTD socket closed.
  Future<_ResolvedPreviewSession?> _tryResolveCachedHeadlessSession(
    String rootKey,
  ) async {
    if (_headlessSessions[rootKey] case final cached?) {
      if (!cached.dtd.isClosed) {
        cached.cancelIdleTimer();
        return _wrapHeadlessSession(rootKey, cached);
      }
      await _evictHeadlessSession(rootKey, cached);
    }
    return null;
  }

  /// Inspects client services on [dtd] for a widget preview daemon serving
  /// [normalizedRoot] (or its enclosing Pub workspace root).
  Future<({_ResolvedPreviewSession? session, String? legacyServiceName})>
  _probeDtdForPreviewService({
    required DartToolingDaemon dtd,
    required String normalizedRoot,
    required bool ownsDtdConnection,
  }) async {
    final RegisteredServicesResponse registered;
    try {
      registered = await dtd.getRegisteredServices().timeout(rpcTimeout);
    } on Object catch (e) {
      log(.debug, 'getRegisteredServices failed on DTD: $e');
      return (session: null, legacyServiceName: null);
    }

    final workspaceRootKey = _rootCacheKey(
      _resolvePubWorkspaceRoot(normalizedRoot),
    );
    String? legacyServiceName;
    for (final service in registered.clientServices) {
      if (!_isWidgetPreviewServiceName(service.name)) continue;
      if (service.methods.isNotEmpty &&
          !service.methods.containsKey(_getServiceInfoMethod)) {
        legacyServiceName ??= service.name;
        continue;
      }
      final DTDResponse infoResponse;
      try {
        infoResponse = await dtd
            .call(service.name, _getServiceInfoMethod)
            .timeout(rpcTimeout);
      } on RpcException catch (e) {
        if (e.code == RpcErrorCodes.kMethodNotFound) {
          legacyServiceName ??= service.name;
        } else {
          log(.debug, 'getServiceInfo failed for ${service.name}: $e');
        }
        continue;
      } on Object catch (e) {
        log(.debug, 'getServiceInfo failed for ${service.name}: $e');
        continue;
      }

      final info = _PreviewServiceInfo.fromMap(infoResponse.result);
      final _PreviewServiceInfo(
        previewService: reportedPreviewService,
        projectRoot: serviceRoot,
        :scaffoldConnected,
        scaffoldService: reportedScaffoldService,
      ) = info;
      if (serviceRoot == null || serviceRoot.isEmpty) {
        legacyServiceName ??= service.name;
        continue;
      }
      final normalizedServiceRoot = _normalizeProjectRoot(serviceRoot);
      if (_rootCacheKey(normalizedServiceRoot) != workspaceRootKey &&
          _rootCacheKey(_resolvePubWorkspaceRoot(normalizedServiceRoot)) !=
              workspaceRootKey) {
        continue;
      }

      final previewService = reportedPreviewService ?? service.name;
      final scaffoldService =
          reportedScaffoldService ?? _deriveScaffoldServiceName(previewService);
      if (scaffoldConnected) {
        final scaffoldMethods = _findServiceMethodNames(
          registered,
          scaffoldService,
        );
        if (scaffoldMethods != null &&
            scaffoldMethods.isNotEmpty &&
            !scaffoldMethods.contains(_capturePreviewMethod)) {
          throw _UnsupportedFlutterVersionException(
            'Scaffold service "$scaffoldService" is missing required DTD '
            'method: $_capturePreviewMethod',
          );
        }
      }

      return (
        session: _ResolvedPreviewSession(
          dtd: dtd,
          ownsDtdConnection: ownsDtdConnection,
          previewService: previewService,
          scaffoldService: scaffoldService,
          webPreviewUri: info.parseWebPreviewUri(),
        ),
        legacyServiceName: legacyServiceName,
      );
    }
    return (session: null, legacyServiceName: legacyServiceName);
  }

  /// Runs `dart tooling-daemon --list` and returns loopback DTD URIs not
  /// already owned by [_headlessSessions].
  Future<List<Uri>> _discoverActiveDtdUris() async {
    if (sdk.dartSdkPath == null) return const <Uri>[];
    final ProcessResult result;
    try {
      result = await processManager.run([
        sdk.dartExecutablePath,
        _toolingDaemonCommand,
        _listFlag,
      ]);
    } on Object catch (e) {
      log(.debug, 'dart tooling-daemon --list failed: $e');
      return const <Uri>[];
    }
    if (result.exitCode != 0) {
      log(
        .debug,
        'dart tooling-daemon --list exited with ${result.exitCode}: '
        '${result.stderr}',
      );
      return const <Uri>[];
    }
    final stdout = result.stdout;
    if (stdout is! String || stdout.trim().isEmpty) return const <Uri>[];
    final headlessUris = <Uri>{
      for (final session in _headlessSessions.values) session.dtdUri,
    };
    return [
      for (final uri in _parseDtdListOutput(stdout))
        if (!headlessUris.contains(uri)) uri,
    ];
  }
}

/// Closes [dtd] while ignoring socket teardown errors.
Future<void> _closeDtdQuietly(DartToolingDaemon dtd) async {
  try {
    if (!dtd.isClosed) await dtd.close();
  } on Object {
    // Ignore errors while closing broken or already-closed DTD sockets.
  }
}

/// Returns the set of method names registered under [serviceName] in
/// [registered], or `null` if [serviceName] is not registered.
Set<String>? _findServiceMethodNames(
  RegisteredServicesResponse registered,
  String serviceName,
) {
  for (final service in registered.clientServices) {
    if (service.name == serviceName) return service.methods.keys.toSet();
  }
  return null;
}

/// Whether [error] or [dtd] indicates a closed or broken DTD WebSocket
/// connection.
bool _isDtdTransportFailure(Object error, DartToolingDaemon dtd) =>
    dtd.isClosed || error is WebSocketException || error is StateError;

/// Whether [error] indicates that `previewService` or its underlying DTD
/// connection is gone.
bool _isPreviewServiceOrTransportFailure(Object error, DartToolingDaemon dtd) =>
    _isDtdTransportFailure(error, dtd) ||
    (error is RpcException &&
        (error.code == RpcErrorCodes.kServiceDisappeared ||
            error.code == RpcErrorCodes.kMethodNotFound ||
            error.code == RpcErrorCodes.kConnectionFailed));

/// Whether [error] represents a hung or disconnected preview session that
/// warrants single-retry session eviction and recovery.
bool _isRecoverableSessionFailure(Object error, DartToolingDaemon dtd) {
  if (_isDtdTransportFailure(error, dtd) || error is TimeoutException) {
    return true;
  }
  if (error is _ServiceDisappearedException) return !error.isTransientScaffold;
  if (error is RpcException) {
    if (error.code == RpcErrorCodes.kServiceDisappeared ||
        error.code == RpcErrorCodes.kConnectionFailed) {
      return true;
    }
    final lowerMessage = error.message.toLowerCase();
    final fullData = switch (error.data) {
      {_rpcFullDataKey: final String full} => full.toLowerCase(),
      _ => '',
    };
    return _rpcRecoverableMarkers.any(
      (marker) => lowerMessage.contains(marker) || fullData.contains(marker),
    );
  }
  return false;
}

/// Parses unique loopback `ws://` and `wss://` URIs from JSON or human-readable
/// `dart tooling-daemon --list` output.
List<Uri> _parseDtdListOutput(String output) {
  final trimmed = output.trim();
  if (trimmed.isEmpty) return const <Uri>[];
  final uris = <Uri>[];
  final seen = <Uri>{};

  void addCandidate(String? rawUri) {
    if (rawUri == null || rawUri.isEmpty) return;
    final uri = Uri.tryParse(rawUri);
    if (uri != null && _isAllowedDtdUri(uri) && seen.add(uri)) uris.add(uri);
  }

  if (trimmed.startsWith('[')) {
    try {
      if (jsonDecode(trimmed) case final List<Object?> decoded) {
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

/// Queries `getServiceInfo` on [session] when `webPreviewUri` has not yet been
/// populated.
Future<void> _tryPopulateWebPreviewUri(
  _ResolvedPreviewSession session, {
  required Duration rpcTimeout,
}) async {
  if (session.webPreviewUri != null || session.dtd.isClosed) return;
  try {
    final response = await session.dtd
        .call(session.previewService, _getServiceInfoMethod)
        .timeout(rpcTimeout);
    _updateWebPreviewUri(session, _PreviewServiceInfo.fromMap(response.result));
  } on Object catch (error) {
    if (error is! RpcException &&
        error is! TimeoutException &&
        !_isDtdTransportFailure(error, session.dtd)) {
      rethrow;
    }
    // Best-effort metadata lookup; leave webPreviewUri unset if unavailable.
  }
}

/// Returns [raw] if it is a valid `http://` or `https://` URI with an
/// authority, or `null` otherwise.
String? _sanitizeWebPreviewUri(Object? raw) {
  if (raw is! String || raw.isEmpty) return null;
  final parsed = Uri.tryParse(raw);
  return parsed != null &&
          parsed.hasAuthority &&
          (parsed.scheme == _httpScheme || parsed.scheme == _httpsScheme)
      ? raw
      : null;
}

/// Copies `webPreviewUri` from [serviceInfo] onto [session] when available.
void _updateWebPreviewUri(
  _ResolvedPreviewSession session,
  _PreviewServiceInfo serviceInfo,
) {
  if (serviceInfo.parseWebPreviewUri() case final uri?) {
    session.webPreviewUri = uri;
    session.headlessSession?.webPreviewUri = uri;
  }
}

/// Whether [uri] uses `ws://` or `wss://` on `localhost` or a loopback IP
/// address.
bool _isAllowedDtdUri(Uri uri) {
  if ((uri.scheme != _wsScheme && uri.scheme != _wssScheme) ||
      uri.host.isEmpty) {
    return false;
  }
  return uri.host == _localhostHost ||
      (InternetAddress.tryParse(uri.host)?.isLoopback ?? false);
}

/// Whether [name] matches a standard or suffixed `widget-preview` DTD service
/// identifier.
bool _isWidgetPreviewServiceName(String name) =>
    name == _widgetPreviewServicePrefix ||
    name.startsWith('$_widgetPreviewServicePrefix-');

/// Replaces any `widget-preview-` suffix prefix on [previewService] with
/// [targetPrefix].
String _derivePrefixedName(String previewService, String targetPrefix) {
  const prefixWithDash = '$_widgetPreviewServicePrefix-';
  return previewService.startsWith(prefixWithDash)
      ? '$targetPrefix-${previewService.substring(prefixWithDash.length)}'
      : targetPrefix;
}

/// Derives the default `PreviewScaffold` DTD service name corresponding to
/// [previewService].
String _deriveScaffoldServiceName(String previewService) =>
    _derivePrefixedName(previewService, _previewScaffoldServicePrefix);

/// Derives the default `WidgetPreviewScaffold` DTD stream name corresponding to
/// [previewService].
String _deriveScaffoldStreamName(String previewService) =>
    _derivePrefixedName(previewService, _widgetPreviewScaffoldStreamPrefix);

/// Active DTD widget preview connection bound to either an external IDE/CLI
/// session or an owned [_HeadlessPreviewSession].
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

  /// Active DTD client connection used for preview RPC calls.
  final DartToolingDaemon dtd;

  /// Whether this tool invocation freshly started [headlessSession].
  bool coldStart = false;

  /// Canonical root cache key when backed by [headlessSession].
  final String? headlessRootKey;

  /// Owned warm headless process state, or `null` for external sessions.
  final _HeadlessPreviewSession? headlessSession;

  /// Whether [dtd] was opened transiently for this single tool call and must be
  /// closed when the call finishes.
  final bool ownsDtdConnection;

  /// DTD service name for the `flutter widget-preview` daemon.
  final String previewService;

  /// DTD service name for the web preview scaffold client.
  final String scaffoldService;

  /// HTTP URL of the embedded web preview server, if known.
  String? webPreviewUri;

  /// Whether this server spawned and owns the underlying widget preview
  /// process.
  bool get ownsProcess => headlessSession != null;
}

/// Thrown when the configured Flutter SDK or active preview daemon lacks
/// Flutter 3.50+ headless widget preview DTD support.
final class _UnsupportedFlutterVersionException implements Exception {
  _UnsupportedFlutterVersionException(String detail)
    : evictOwnedSession = true,
      message =
          'Requires $_minimumFlutterVersion: headless widget preview tools '
          'require $_minimumFlutterVersion or newer ($detail). Upgrade your '
          'Flutter SDK to $_minimumFlutterVersion or newer.';

  /// Reports an active pre-3.50 `widget-preview` daemon whose `.widget_preview`
  /// directory would collide with spawning a new headless session.
  _UnsupportedFlutterVersionException.legacyCollision({
    required String normalizedRoot,
    required String serviceName,
  }) : evictOwnedSession = false,
       message =
           'Requires $_minimumFlutterVersion: an active Flutter < 3.50 '
           'widget-preview session ("$serviceName") is registered on DTD '
           'without $_getServiceInfoMethod support, and spawning a second '
           'daemon would collide on "$normalizedRoot/'
           '$_widgetPreviewDirectoryName". Stop the running IDE or CLI '
           'widget-preview session first, or upgrade to '
           '$_minimumFlutterVersion.';

  /// Whether an owned headless session should be evicted when this error
  /// occurs.
  final bool evictOwnedSession;

  /// Actionable version requirement message returned to the MCP client.
  final String message;

  @override
  String toString() => message;
}

/// Thrown when the web preview scaffold fails to connect and register
/// `capturePreview` within [WidgetPreviewSupport.scaffoldConnectTimeout].
final class _ScaffoldConnectTimeoutException implements Exception {
  const _ScaffoldConnectTimeoutException(this.message);

  /// Timeout diagnostic message.
  final String message;

  @override
  String toString() => message;
}

/// Wraps an [RpcException] indicating that a DTD preview or scaffold service
/// unregistered or disappeared mid-call.
final class _ServiceDisappearedException implements Exception {
  const _ServiceDisappearedException(
    this.cause, {
    this.isTransientScaffold = false,
  });

  /// Underlying JSON-RPC error reported by DTD.
  final RpcException cause;

  /// Whether `previewService` remained alive when `scaffoldService`
  /// disappeared, indicating a transient scaffold reload rather than a dead
  /// daemon.
  final bool isTransientScaffold;

  @override
  String toString() => cause.toString();
}
