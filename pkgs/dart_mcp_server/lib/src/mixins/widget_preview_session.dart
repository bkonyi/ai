// Copyright (c) 2026, the Dart project authors.  Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.

part of 'widget_preview.dart';

const _localhostHost = 'localhost';
const _rpcClientClosedMarker = 'client closed';
const _rpcClientClosingMarker = 'client is closing';
const _rpcConnectionClosedMarker = 'connection closed';
const _rpcFullDataKey = 'full';
const _rpcTimeoutExceptionMarker = 'timeoutexception';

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
    } on _DisappearedServiceRpcException catch (e) {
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
      throw _TransientScaffoldDisappearedException(cause);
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
        final serviceRegistered = await _isServiceRegistered(
          session.dtd,
          service,
        );
        if (serviceRegistered == true) {
          await _evictHeadlessIfPresent(session);
          throw _UnsupportedFlutterVersionException(
            'DTD method "$service.$method" is unavailable (${error.message})',
          );
        }
        if (isPreviewServiceCall) {
          await _evictHeadlessIfPresent(session);
        }
        throw _DisappearedServiceRpcException(error);
      }
      final shouldEvict = isPreviewServiceCall
          ? _isPreviewServiceOrTransportFailure(error, session.dtd)
          : _isDtdTransportFailure(error, session.dtd);
      if (shouldEvict) {
        await _evictHeadlessIfPresent(session);
      }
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
    if (scaffoldMethods == null) {
      return false;
    }
    final hasCapture = scaffoldMethods.contains(_capturePreviewMethod);
    if (hasCapture) {
      return true;
    }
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
    final initialResult = initialInfo.result;
    _updateWebPreviewUri(session, initialResult);
    final initialConnected =
        initialResult[_scaffoldConnectedKey] as bool? ?? false;
    if (initialConnected &&
        await _isScaffoldReady(session, scaffoldConnected: true)) {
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
        if (connected &&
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
        if (wakeSignal.isCompleted) {
          wakeSignal = Completer<void>();
        }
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
          if (!session.dtd.isClosed) {
            await session.dtd.streamCancel(streamId);
          }
        } on Object {
          // Ignore streamCancel errors on closed or disconnecting DTD sockets.
        }
      }
    }
  }

  Future<_ResolvedPreviewSession> _resolvePreviewSession(
    String normalizedRoot, {
    required int activeRootCount,
  }) async {
    final rootKey = _rootCacheKey(normalizedRoot);
    String? connectedLegacyService;

    // 1. Check already-connected DTD instances from DartToolingDaemonSupport.
    for (final dtd in _connectedDtds) {
      if (dtd.isClosed) continue;
      switch (await _probeDtdForPreviewService(
        dtd: dtd,
        normalizedRoot: normalizedRoot,
        ownsDtdConnection: false,
        rootKey: rootKey,
      )) {
        case _DtdMatchedSession(:final session):
          return session;
        case _DtdNoMatch(legacyServiceName: final legacy?):
          connectedLegacyService ??= legacy;
        case _DtdNoMatch():
          break;
      }
    }

    // 2. Check cached warm headless session or in-flight startup for this root.
    if (await _tryResolveCachedHeadlessSession(rootKey) case final cached?) {
      return cached;
    }
    if (_pendingHeadlessSessions[rootKey] case final inFlight?) {
      return _wrapHeadlessSession(rootKey, await inFlight);
    }

    // 3. Scan active DTD instances reported by `dart tooling-daemon --list`.
    final (
      matchedExternal,
      discoveredLegacyService,
    ) = await _scanDiscoveredDtds(
      normalizedRoot: normalizedRoot,
      rootKey: rootKey,
    );
    if (matchedExternal != null) {
      return matchedExternal;
    }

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
    final rootKey = _rootCacheKey(normalizedRoot);
    String? connectedLegacyService;

    final (
      matchedDiscovered,
      discoveredLegacyService,
    ) = await _scanDiscoveredDtds(
      normalizedRoot: normalizedRoot,
      rootKey: rootKey,
    );
    if (matchedDiscovered != null) {
      return matchedDiscovered;
    }

    for (final dtd in _connectedDtds) {
      if (dtd.isClosed) continue;
      switch (await _probeDtdForPreviewService(
        dtd: dtd,
        normalizedRoot: normalizedRoot,
        ownsDtdConnection: false,
        rootKey: rootKey,
      )) {
        case _DtdMatchedSession(:final session):
          return session;
        case _DtdNoMatch(legacyServiceName: final legacy?):
          connectedLegacyService ??= legacy;
        case _DtdNoMatch():
          break;
      }
    }

    _throwIfLegacySessionCollides(
      activeRootCount: activeRootCount,
      connectedLegacyService: connectedLegacyService,
      discoveredLegacyService: discoveredLegacyService,
      normalizedRoot: normalizedRoot,
    );
    return null;
  }

  Future<(_ResolvedPreviewSession?, String?)> _scanDiscoveredDtds({
    required String normalizedRoot,
    required String rootKey,
  }) async {
    String? legacyServiceName;
    final discoveredUris = await _discoverActiveDtdUris();
    for (final uri in discoveredUris) {
      DartToolingDaemon? dtd;
      try {
        dtd = await dtdConnector(uri);
        switch (await _probeDtdForPreviewService(
          dtd: dtd,
          normalizedRoot: normalizedRoot,
          ownsDtdConnection: true,
          rootKey: rootKey,
        )) {
          case _DtdMatchedSession(:final session):
            dtd = null;
            return (session, legacyServiceName);
          case _DtdNoMatch(legacyServiceName: final legacy?):
            legacyServiceName ??= legacy;
          case _DtdNoMatch():
            break;
        }
      } on _UnsupportedFlutterVersionException {
        rethrow;
      } on Object catch (e) {
        log(
          LoggingLevel.debug,
          'Failed probing DTD at $uri for widget preview service: $e',
        );
      } finally {
        if (dtd != null) {
          await _closeDtdQuietly(dtd);
        }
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
      throw _LegacySessionCollisionException(
        normalizedRoot: normalizedRoot,
        serviceName: legacyServiceName,
      );
    }
  }

  Future<_ResolvedPreviewSession?> _tryResolveCachedHeadlessSession(
    String rootKey,
  ) async {
    if (_headlessSessions[rootKey] case final cached?) {
      if (!cached.dtd.isClosed) {
        return _wrapHeadlessSession(rootKey, cached);
      }
      await _evictHeadlessSession(rootKey, cached);
    }
    return null;
  }

  Future<_DtdProbeOutcome> _probeDtdForPreviewService({
    required DartToolingDaemon dtd,
    required String normalizedRoot,
    required bool ownsDtdConnection,
    required String rootKey,
  }) async {
    final RegisteredServicesResponse registered;
    try {
      registered = await dtd.getRegisteredServices().timeout(rpcTimeout);
    } on Object catch (e) {
      log(LoggingLevel.debug, 'getRegisteredServices failed on DTD: $e');
      return const _DtdNoMatch();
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
      final scaffoldConnected =
          info.result[_scaffoldConnectedKey] as bool? ?? false;

      if (scaffoldConnected) {
        _verifyScaffoldServiceCapabilities(
          registered: registered,
          scaffoldService: scaffoldService,
        );
      }

      final webPreviewUri = _extractWebPreviewUri(info.result);
      return _DtdMatchedSession(
        _ResolvedPreviewSession(
          dtd: dtd,
          ownsDtdConnection: ownsDtdConnection,
          previewService: previewService,
          scaffoldService: scaffoldService,
          webPreviewUri: webPreviewUri,
        ),
      );
    }
    return _DtdNoMatch(legacyServiceName: legacyServiceName);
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
    if (stdout is! String || stdout.trim().isEmpty) {
      return const <Uri>[];
    }
    final headlessUris = <Uri>{
      for (final session in _headlessSessions.values) session.dtdUri,
    };
    return [
      for (final uri in _parseDtdListOutput(stdout))
        if (!headlessUris.contains(uri)) uri,
    ];
  }
}

void _verifyScaffoldServiceCapabilities({
  required RegisteredServicesResponse registered,
  required String scaffoldService,
}) {
  final scaffoldMethods = _findServiceMethodNames(registered, scaffoldService);
  if (scaffoldMethods != null &&
      scaffoldMethods.isNotEmpty &&
      !scaffoldMethods.contains(_capturePreviewMethod)) {
    throw _UnsupportedFlutterVersionException(
      'Scaffold service "$scaffoldService" is missing required DTD method: '
      '$_capturePreviewMethod',
    );
  }
}

Future<void> _closeDtdQuietly(DartToolingDaemon dtd) async {
  try {
    if (!dtd.isClosed) {
      await dtd.close();
    }
  } on Object {
    // Ignore errors while closing broken or already-closed DTD sockets.
  }
}

Set<String>? _findServiceMethodNames(
  RegisteredServicesResponse registered,
  String serviceName,
) {
  for (final service in registered.clientServices) {
    if (service.name == serviceName) {
      return service.methods.keys.toSet();
    }
  }
  return null;
}

bool _isDtdTransportFailure(Object error, DartToolingDaemon dtd) =>
    dtd.isClosed || error is WebSocketException || error is StateError;

bool _isPreviewServiceOrTransportFailure(Object error, DartToolingDaemon dtd) {
  if (_isDtdTransportFailure(error, dtd)) return true;
  if (error is RpcException) {
    return error.code == RpcErrorCodes.kServiceDisappeared ||
        error.code == RpcErrorCodes.kMethodNotFound ||
        error.code == RpcErrorCodes.kConnectionFailed;
  }
  return false;
}

bool _isRecoverableSessionFailure(Object error, DartToolingDaemon dtd) {
  if (_isDtdTransportFailure(error, dtd) ||
      error is TimeoutException ||
      error is _DisappearedServiceRpcException) {
    return true;
  }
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
    return lowerMessage.contains(_rpcTimeoutExceptionMarker) ||
        fullData.contains(_rpcTimeoutExceptionMarker) ||
        lowerMessage.contains(_rpcConnectionClosedMarker) ||
        lowerMessage.contains(_rpcClientClosingMarker) ||
        lowerMessage.contains(_rpcClientClosedMarker) ||
        fullData.contains(_rpcConnectionClosedMarker) ||
        fullData.contains(_rpcClientClosedMarker);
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
  } on RpcException {
    // Best-effort metadata lookup; leave webPreviewUri unset if unavailable.
  } on TimeoutException {
    // Best-effort metadata lookup; leave webPreviewUri unset if unavailable.
  } on Object catch (error) {
    if (!_isDtdTransportFailure(error, session.dtd)) rethrow;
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
  if (parsed == null ||
      !parsed.hasAuthority ||
      (parsed.scheme != _httpScheme && parsed.scheme != _httpsScheme)) {
    return null;
  }
  return raw;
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
  if (uri.scheme != _wsScheme && uri.scheme != _wssScheme) return false;
  final host = uri.host;
  if (host.isEmpty) return false;
  if (host == _localhostHost) return true;
  final address = InternetAddress.tryParse(host);
  return address != null && address.isLoopback;
}

bool _isWidgetPreviewServiceName(String name) =>
    name == _widgetPreviewServicePrefix ||
    name.startsWith('$_widgetPreviewServicePrefix-');

String _derivePrefixedName(String previewService, String targetPrefix) {
  const prefixWithDash = '$_widgetPreviewServicePrefix-';
  if (previewService.startsWith(prefixWithDash)) {
    final suffix = previewService.substring(prefixWithDash.length);
    return '$targetPrefix-$suffix';
  }
  return targetPrefix;
}

String _deriveScaffoldServiceName(String previewService) =>
    _derivePrefixedName(previewService, _previewScaffoldServicePrefix);

String _deriveScaffoldStreamName(String previewService) =>
    _derivePrefixedName(previewService, _widgetPreviewScaffoldStreamPrefix);

sealed class _DtdProbeOutcome {
  const _DtdProbeOutcome();
}

final class _DtdMatchedSession extends _DtdProbeOutcome {
  const _DtdMatchedSession(this.session);

  final _ResolvedPreviewSession session;
}

final class _DtdNoMatch extends _DtdProbeOutcome {
  const _DtdNoMatch({this.legacyServiceName});

  final String? legacyServiceName;
}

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

sealed class _WidgetPreviewToolException implements Exception {
  const _WidgetPreviewToolException();
}

final class _UnsupportedFlutterVersionException
    extends _WidgetPreviewToolException {
  const _UnsupportedFlutterVersionException(this.detail);

  final String detail;

  @override
  String toString() =>
      'Requires $_minimumFlutterVersion: headless widget preview tools '
      'require $_minimumFlutterVersion or newer ($detail). Upgrade your '
      'Flutter SDK to $_minimumFlutterVersion or newer.';
}

final class _ScaffoldConnectTimeoutException
    extends _WidgetPreviewToolException {
  const _ScaffoldConnectTimeoutException(this.message);

  final String message;

  @override
  String toString() => message;
}

final class _TransientScaffoldDisappearedException
    extends _WidgetPreviewToolException {
  const _TransientScaffoldDisappearedException(this.cause);

  final RpcException cause;

  @override
  String toString() => cause.toString();
}

final class _DisappearedServiceRpcException implements Exception {
  const _DisappearedServiceRpcException(this.cause);

  final RpcException cause;

  @override
  String toString() => cause.toString();
}

final class _LegacySessionCollisionException
    extends _WidgetPreviewToolException {
  const _LegacySessionCollisionException({
    required this.normalizedRoot,
    required this.serviceName,
  });

  final String normalizedRoot;
  final String serviceName;

  @override
  String toString() =>
      'Requires $_minimumFlutterVersion: an active Flutter < 3.50 '
      'widget-preview session ("$serviceName") is registered on DTD without '
      '$_getServiceInfoMethod support, and spawning a second daemon would '
      'collide on "$normalizedRoot/$_widgetPreviewDirectoryName". Stop the '
      'running IDE or CLI widget-preview session first, or upgrade to '
      '$_minimumFlutterVersion.';
}
