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

extension _WidgetPreviewSessionMethods on WidgetPreviewSupport {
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

  Future<void> _evictHeadlessIfPresent(_ResolvedPreviewSession session) async {
    if (session case _ResolvedPreviewSession(
      :final headlessRootKey?,
      :final headlessSession?,
    )) {
      await _evictHeadlessSession(headlessRootKey, headlessSession);
    }
  }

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

  Future<void> _ensureScaffoldConnected(_ResolvedPreviewSession session) async {
    final initialInfo = await _callPreviewService(
      session,
      _getServiceInfoMethod,
    );
    _updateWebPreviewUri(session, initialInfo.result);
    if ((initialInfo.result[_scaffoldConnectedKey] as bool? ?? false) &&
        await _isScaffoldReady(session, scaffoldConnected: true)) {
      return;
    }

    final scaffoldStream =
        (initialInfo.result[_scaffoldStreamKey] as String?) ??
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
          log(
            LoggingLevel.debug,
            'Failed listening to DTD stream $streamId: $e',
          );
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
        final info = await _callPreviewService(session, _getServiceInfoMethod);
        _updateWebPreviewUri(session, info.result);
        if ((info.result[_scaffoldConnectedKey] as bool? ?? false) &&
            await _isScaffoldReady(session, scaffoldConnected: true)) {
          return;
        }
        final remaining = scaffoldConnectTimeout - stopwatch.elapsed;
        if (remaining <= Duration.zero) {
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
          LoggingLevel.debug,
          'Failed probing DTD at $uri for widget preview service: $e',
        );
      } finally {
        if (dtd != null) await _closeDtdQuietly(dtd);
      }
    }
    return (null, legacyServiceName);
  }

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

  Future<_ResolvedPreviewSession?> _tryResolveCachedHeadlessSession(
    String rootKey,
  ) async {
    if (_headlessSessions[rootKey] case final cached?) {
      if (!cached.dtd.isClosed) return _wrapHeadlessSession(rootKey, cached);
      await _evictHeadlessSession(rootKey, cached);
    }
    return null;
  }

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
      log(LoggingLevel.debug, 'getRegisteredServices failed on DTD: $e');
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
      final DTDResponse info;
      try {
        info = await dtd
            .call(service.name, _getServiceInfoMethod)
            .timeout(rpcTimeout);
      } on RpcException catch (e) {
        if (e.code == RpcErrorCodes.kMethodNotFound) {
          legacyServiceName ??= service.name;
        } else {
          log(
            LoggingLevel.debug,
            'getServiceInfo failed for ${service.name}: $e',
          );
        }
        continue;
      } on Object catch (e) {
        log(
          LoggingLevel.debug,
          'getServiceInfo failed for ${service.name}: $e',
        );
        continue;
      }

      final serviceRoot = info.result[_projectRootKey] as String?;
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

      final previewService =
          (info.result[_previewServiceKey] as String?) ?? service.name;
      final scaffoldService =
          (info.result[_scaffoldServiceKey] as String?) ??
          _deriveScaffoldServiceName(previewService);
      if (info.result[_scaffoldConnectedKey] == true) {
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
          webPreviewUri: _extractWebPreviewUri(info.result),
        ),
        legacyServiceName: legacyServiceName,
      );
    }
    return (session: null, legacyServiceName: legacyServiceName);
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
    } on Object catch (e) {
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

Future<void> _closeDtdQuietly(DartToolingDaemon dtd) async {
  try {
    if (!dtd.isClosed) await dtd.close();
  } on Object {
    // Ignore errors while closing broken or already-closed DTD sockets.
  }
}

Set<String>? _findServiceMethodNames(
  RegisteredServicesResponse registered,
  String serviceName,
) {
  for (final service in registered.clientServices) {
    if (service.name == serviceName) return service.methods.keys.toSet();
  }
  return null;
}

bool _isDtdTransportFailure(Object error, DartToolingDaemon dtd) =>
    dtd.isClosed || error is WebSocketException || error is StateError;

bool _isPreviewServiceOrTransportFailure(Object error, DartToolingDaemon dtd) =>
    _isDtdTransportFailure(error, dtd) ||
    (error is RpcException &&
        (error.code == RpcErrorCodes.kServiceDisappeared ||
            error.code == RpcErrorCodes.kMethodNotFound ||
            error.code == RpcErrorCodes.kConnectionFailed));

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

Future<void> _tryPopulateWebPreviewUri(
  _ResolvedPreviewSession session, {
  required Duration rpcTimeout,
}) async {
  if (session.webPreviewUri != null || session.dtd.isClosed) return;
  try {
    final info = await session.dtd
        .call(session.previewService, _getServiceInfoMethod)
        .timeout(rpcTimeout);
    _updateWebPreviewUri(session, info.result);
  } on Object catch (error) {
    if (error is! RpcException &&
        error is! TimeoutException &&
        !_isDtdTransportFailure(error, session.dtd)) {
      rethrow;
    }
    // Best-effort metadata lookup; leave webPreviewUri unset if unavailable.
  }
}

String? _extractWebPreviewUri(Map<String, Object?> serviceInfo) =>
    _sanitizeWebPreviewUri(
      serviceInfo[_webPreviewUriKey] ??
          serviceInfo[_urlKey] ??
          serviceInfo[_appUrlKey],
    );

String? _sanitizeWebPreviewUri(Object? raw) {
  if (raw is! String || raw.isEmpty) return null;
  final parsed = Uri.tryParse(raw);
  return parsed != null &&
          parsed.hasAuthority &&
          (parsed.scheme == _httpScheme || parsed.scheme == _httpsScheme)
      ? raw
      : null;
}

void _updateWebPreviewUri(
  _ResolvedPreviewSession session,
  Map<String, Object?> serviceInfo,
) {
  if (_extractWebPreviewUri(serviceInfo) case final uri?) {
    session.webPreviewUri = uri;
    session.headlessSession?.webPreviewUri = uri;
  }
}

bool _isAllowedDtdUri(Uri uri) {
  if ((uri.scheme != _wsScheme && uri.scheme != _wssScheme) ||
      uri.host.isEmpty) {
    return false;
  }
  return uri.host == _localhostHost ||
      (InternetAddress.tryParse(uri.host)?.isLoopback ?? false);
}

bool _isWidgetPreviewServiceName(String name) =>
    name == _widgetPreviewServicePrefix ||
    name.startsWith('$_widgetPreviewServicePrefix-');

String _derivePrefixedName(String previewService, String targetPrefix) {
  const prefixWithDash = '$_widgetPreviewServicePrefix-';
  return previewService.startsWith(prefixWithDash)
      ? '$targetPrefix-${previewService.substring(prefixWithDash.length)}'
      : targetPrefix;
}

String _deriveScaffoldServiceName(String previewService) =>
    _derivePrefixedName(previewService, _previewScaffoldServicePrefix);

String _deriveScaffoldStreamName(String previewService) =>
    _derivePrefixedName(previewService, _widgetPreviewScaffoldStreamPrefix);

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
  bool coldStart = false;
  final String? headlessRootKey;
  final _HeadlessPreviewSession? headlessSession;
  final bool ownsDtdConnection;
  final String previewService;
  final String scaffoldService;
  String? webPreviewUri;

  bool get ownsProcess => headlessSession != null;
}

final class _UnsupportedFlutterVersionException implements Exception {
  _UnsupportedFlutterVersionException(String detail)
    : evictOwnedSession = true,
      message =
          'Requires $_minimumFlutterVersion: headless widget preview tools '
          'require $_minimumFlutterVersion or newer ($detail). Upgrade your '
          'Flutter SDK to $_minimumFlutterVersion or newer.';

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

  final bool evictOwnedSession;
  final String message;

  @override
  String toString() => message;
}

final class _ScaffoldConnectTimeoutException implements Exception {
  const _ScaffoldConnectTimeoutException(this.message);

  final String message;

  @override
  String toString() => message;
}

final class _ServiceDisappearedException implements Exception {
  const _ServiceDisappearedException(
    this.cause, {
    this.isTransientScaffold = false,
  });

  final RpcException cause;
  final bool isTransientScaffold;

  @override
  String toString() => cause.toString();
}
