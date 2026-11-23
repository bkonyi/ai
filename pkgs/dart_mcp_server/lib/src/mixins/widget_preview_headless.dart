// Copyright (c) 2026, the Dart project authors.  Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.

part of 'widget_preview.dart';

const _batExtension = '.bat';
const _couldNotFindOptionMarker = 'could not find an option';
const _headlessOptionName = 'headless';
const _unknownOptionMarkers = <String>[
  'unknown option',
  'unrecognized option',
  'no option named',
  'cannot find option',
];

/// Callback that terminates a spawned `flutter` wrapper process and any
/// distinct inner `flutter_tools` PID.
typedef _ProcessGroupTerminator =
    Future<bool> Function({required int? processPid, required int? toolPid});

/// Parsed metadata emitted by `widget_preview.started` in `--machine` mode.
typedef _StartedPreviewEvent = ({
  Uri dtdUri,
  String previewService,
  String scaffoldService,
  String? webPreviewUri,
});

/// Lifecycle management for warm `flutter widget-preview start --headless`
/// child processes.
extension _WidgetPreviewHeadlessMethods on WidgetPreviewSupport {
  /// Runs [operation] while pausing idle expiry for [session]'s owned headless
  /// daemon, re-arming the idle timer once no operations remain in flight.
  Future<T> _runWithHeadlessLease<T>(
    String rootKey,
    _ResolvedPreviewSession session,
    Future<T> Function(_ResolvedPreviewSession session) operation,
  ) async {
    final headless = session.headlessSession;
    if (headless != null) {
      headless.cancelIdleTimer();
      headless.activeOperations++;
    }
    try {
      return await operation(session);
    } finally {
      if (headless != null) {
        headless.activeOperations--;
        if (headless.activeOperations == 0) {
          _scheduleHeadlessIdleEviction(rootKey, headless);
        }
      }
    }
  }

  bool _isIdleEvictable(String rootKey, _HeadlessPreviewSession session) =>
      !session.disposed &&
      session.activeOperations == 0 &&
      !_isShuttingDown &&
      _headlessSessions[rootKey] == session;

  void _scheduleHeadlessIdleEviction(
    String rootKey,
    _HeadlessPreviewSession session,
  ) {
    session.cancelIdleTimer();
    final timeout = headlessIdleTimeout;
    if (timeout == null || !_isIdleEvictable(rootKey, session)) {
      return;
    }
    session.idleTimer = Timer(timeout, () {
      session.idleTimer = null;
      if (!_isIdleEvictable(rootKey, session)) return;
      log(
        .info,
        'Stopping idle headless widget preview session after $timeout.',
      );
      unawaited(_evictHeadlessSession(rootKey, session));
    });
  }

  /// Closes [session]'s DTD connection and terminates its process tree.
  Future<bool> _disposeHeadlessSession(_HeadlessPreviewSession session) async {
    if (session.disposed) return true;
    session
      ..disposed = true
      ..cancelIdleTimer();
    await _closeDtdQuietly(session.dtd);
    return _terminateProcessGroup(
      processPid: session.process.pid,
      toolPid: session.toolPid,
    );
  }

  /// Disposes [session]'s owned headless process or transient DTD connection.
  Future<void> _evictSession(
    String rootKey,
    _ResolvedPreviewSession session,
  ) async {
    if (session.headlessSession case final headless?) {
      await _evictHeadlessSession(rootKey, headless);
    } else if (session.ownsDtdConnection) {
      await _closeDtdQuietly(session.dtd);
    }
  }

  /// Removes [session] from [_headlessSessions] if still current for [rootKey]
  /// and disposes its resources.
  Future<void> _evictHeadlessSession(
    String rootKey,
    _HeadlessPreviewSession session,
  ) async {
    if (_headlessSessions[rootKey] == session) {
      _headlessSessions.remove(rootKey);
    }
    await _disposeHeadlessSession(session);
  }

  /// Terminates [toolPid] (when distinct) and [processPid], returning `true`
  /// if at least one target process was killed or none were active.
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
      if (await _terminateSinglePid(pid)) anyKilled = true;
    }
    return anyKilled;
  }

  /// Kills [pid], using `taskkill /F /T` on Windows first so child Chrome and
  /// `flutter_tools` processes do not outlive the wrapper script.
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
        if (result.exitCode == 0) return true;
      } on Object {
        // Fall back to killPid when taskkill cannot be executed.
      }
    }
    return processManager.killPid(pid);
  }

  /// Starts a warm headless session for [normalizedRoot], deduplicating
  /// concurrent startups on the same root via [_pendingHeadlessSessions].
  Future<_ResolvedPreviewSession> _startOrJoinHeadlessSession(
    String normalizedRoot,
  ) async {
    final rootKey = _rootCacheKey(normalizedRoot);
    late final Future<_HeadlessPreviewSession> pendingFuture;
    pendingFuture = _pendingHeadlessSessions[rootKey] ??=
        _startHeadlessSession(normalizedRoot).whenComplete(() {
          if (_pendingHeadlessSessions[rootKey] == pendingFuture) {
            _pendingHeadlessSessions.remove(rootKey);
          }
        });
    return _wrapHeadlessSession(rootKey, await pendingFuture)..coldStart = true;
  }

  /// Wraps a cached or newly started [headless] daemon as a
  /// [_ResolvedPreviewSession].
  _ResolvedPreviewSession _wrapHeadlessSession(
    String rootKey,
    _HeadlessPreviewSession headless,
  ) => _ResolvedPreviewSession(
    dtd: headless.dtd,
    headlessRootKey: rootKey,
    headlessSession: headless,
    ownsDtdConnection: false,
    previewService: headless.previewService,
    scaffoldService: headless.scaffoldService,
    webPreviewUri: headless.webPreviewUri,
  );

  /// Spawns `flutter widget-preview start --headless --machine` in
  /// [normalizedRoot], waits for `widget_preview.started`, and verifies DTD
  /// connectivity.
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
        runInShell: isWindows && flutterExecutable.endsWith(_batExtension),
        mode: .normal,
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
      final startedCompleter = Completer<_StartedPreviewEvent>();
      attempt.onCancel = () {
        if (!startedCompleter.isCompleted) {
          startedCompleter.completeError(
            _HeadlessStartupException(
              'Headless widget preview startup was cancelled.',
            ),
          );
        }
      };

      StreamSubscription<String> listenPipe(
        Stream<List<int>> stream, {
        required Completer<void> done,
        required bool isError,
      }) {
        final label = isError ? 'stderr' : 'stdout';
        return stream
            .transform(_lenientUtf8Decoder)
            .transform(const LineSplitter())
            .listen(
              (line) {
                log(
                  isError ? .warning : .debug,
                  '[widget-preview $label ${process.pid}]: $line',
                );
                if (startedCompleter.isCompleted) return;
                if (logs.length >= _maxCollectedLogLines) logs.removeAt(0);
                logs.add('[$label] $line');
                final events = _decodeMachineEventObjects(line);
                if (events.isEmpty) return;
                for (final item in events) {
                  if (item case {
                    _eventKey: _widgetPreviewInitializingEvent,
                    _paramsKey: {ParameterNames.pid: final int pid},
                  } when pid > 0) {
                    attempt.toolPid = pid;
                  }
                }
                try {
                  if (_inspectStartedEvents(events) case final started?) {
                    startedCompleter.complete(started);
                  }
                } on Exception catch (error) {
                  startedCompleter.completeError(error);
                }
              },
              onDone: () {
                if (!done.isCompleted) done.complete();
              },
              onError: (Object error, StackTrace stackTrace) {
                log(
                  .warning,
                  '[widget-preview $label error ${process.pid}]: '
                  '$error\n$stackTrace',
                );
              },
            );
      }

      final stdoutSub = listenPipe(
        process.stdout,
        done: stdoutDone,
        isError: false,
      );
      final stderrSub = listenPipe(
        process.stderr,
        done: stderrDone,
        isError: true,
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
            createdSession
              ..disposed = true
              ..cancelIdleTimer();
            await _closeDtdQuietly(createdSession.dtd);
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
            final joinedLogs = logs.join('\n');
            if (_isUnknownHeadlessOptionOutput(joinedLogs)) {
              startedCompleter.completeError(
                _UnsupportedFlutterVersionException(
                  '`flutter widget-preview start --headless` is not supported '
                  'by the configured Flutter SDK (exit code $exitCode)',
                ),
              );
            } else {
              final logSuffix = joinedLogs.isEmpty ? '' : '\n$joinedLogs';
              startedCompleter.completeError(
                _HeadlessStartupException(
                  'Headless widget preview exited with code $exitCode before '
                  'emitting $_widgetPreviewStartedEvent.$logSuffix',
                ),
              );
            }
          }
          await stdoutSub.cancel();
          await stderrSub.cancel();
        }),
      );

      final (:dtdUri, :previewService, :scaffoldService, :webPreviewUri) =
          await startedCompleter.future.timeout(headlessStartupTimeout);
      dtd = await dtdConnector(dtdUri);

      // Verify DTD connection is healthy by querying registered services.
      await dtd.getRegisteredServices().timeout(rpcTimeout);

      final session = _HeadlessPreviewSession(
        dtd: dtd,
        dtdUri: dtdUri,
        previewService: previewService,
        process: process,
        scaffoldService: scaffoldService,
        toolPid: attempt.toolPid,
        webPreviewUri: webPreviewUri,
      );

      if (_isShuttingDown || attempt.cancelled || exitedCode != null) {
        await _closeDtdQuietly(session.dtd);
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
      _scheduleHeadlessIdleEviction(rootKey, session);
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
    } on Object {
      if (dtd != null) await _closeDtdQuietly(dtd);
      await attempt.killIfNotKilled(_terminateProcessGroup);
      rethrow;
    } finally {
      if (_startingAttempts[rootKey] == attempt) {
        _startingAttempts.remove(rootKey);
      }
    }
  }

  /// Resolves the `flutter` executable path from [sdk] or `PATH`.
  String _resolveFlutterExecutable() {
    if (sdk.flutterSdkPath != null) return sdk.flutterExecutablePath;
    final fallback = isWindows ? _flutterBatExecutable : _flutterExecutable;
    return processManager.canRun(fallback)
        ? fallback
        : sdk.flutterExecutablePath;
  }
}

/// Whether CLI stderr/stdout [output] indicates that `--headless` is not a
/// recognized `flutter widget-preview start` flag.
bool _isUnknownHeadlessOptionOutput(String output) {
  final lower = output.toLowerCase();
  return lower.contains(_couldNotFindOptionMarker) ||
      (lower.contains(_headlessOptionName) &&
          _unknownOptionMarkers.any(lower.contains));
}

/// Decodes a `--machine` JSON event line (either a single object or list of
/// objects), ignoring non-JSON log lines.
List<Map<String, Object?>> _decodeMachineEventObjects(String line) {
  final trimmed = line.trim();
  if (!trimmed.startsWith('[') && !trimmed.startsWith('{')) {
    return const <Map<String, Object?>>[];
  }
  try {
    return switch (jsonDecode(trimmed)) {
      final List<Object?> list => [
        for (final item in list)
          if (item is Map<String, Object?>) item,
      ],
      final Map<String, Object?> map => <Map<String, Object?>>[map],
      _ => const <Map<String, Object?>>[],
    };
  } on FormatException {
    return const <Map<String, Object?>>[];
  }
}

/// Extracts and validates the first `widget_preview.started` event in [events],
/// throwing on missing fields or non-loopback DTD URIs.
_StartedPreviewEvent? _inspectStartedEvents(List<Map<String, Object?>> events) {
  for (final item in events) {
    if (item[_eventKey] != _widgetPreviewStartedEvent) continue;
    final params = item[_paramsKey];
    if (params is! Map<String, Object?>) {
      throw _UnsupportedFlutterVersionException(
        '$_widgetPreviewStartedEvent omitted startup parameters',
      );
    }
    final dtdUriString = params[_dtdUriKey];
    final previewService = params[_previewServiceKey];
    final scaffoldService = params[_scaffoldServiceKey];
    final missingFields = <String>[
      if (dtdUriString is! String || dtdUriString.isEmpty) _dtdUriKey,
      if (previewService is! String || previewService.isEmpty)
        _previewServiceKey,
      if (scaffoldService is! String || scaffoldService.isEmpty)
        _scaffoldServiceKey,
    ];
    if (missingFields.isNotEmpty) {
      throw _UnsupportedFlutterVersionException(
        '$_widgetPreviewStartedEvent is missing required field(s): '
        '${missingFields.join(", ")}',
      );
    }
    if (params case {
      _dtdUriKey: final String validDtdUri,
      _previewServiceKey: final String validPreviewService,
      _scaffoldServiceKey: final String validScaffoldService,
    }) {
      final dtdUri = Uri.tryParse(validDtdUri);
      if (dtdUri == null || !_isAllowedDtdUri(dtdUri)) {
        throw _HeadlessStartupException(
          'Invalid or non-loopback $_dtdUriKey in '
          '$_widgetPreviewStartedEvent: "$validDtdUri".',
        );
      }
      return (
        dtdUri: dtdUri,
        previewService: validPreviewService,
        scaffoldService: validScaffoldService,
        webPreviewUri: _sanitizeWebPreviewUri(
          params[_urlKey] ?? params[_appUrlKey],
        ),
      );
    }
  }
  return null;
}

/// State of a warm headless `flutter widget-preview` daemon spawned and owned
/// by [WidgetPreviewSupport].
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

  /// Connected DTD client for this headless daemon.
  final DartToolingDaemon dtd;

  /// Loopback WebSocket URI of the daemon's DTD instance.
  final Uri dtdUri;

  /// Registered `widget-preview` DTD service name.
  final String previewService;

  /// Spawned `flutter widget-preview start --headless` child process.
  final Process process;

  /// Registered `PreviewScaffold` DTD service name.
  final String scaffoldService;

  /// Inner `flutter_tools` PID reported by `widget_preview.initializing`, when
  /// distinct from [process]'s wrapper PID.
  final int? toolPid;

  /// HTTP URL of the local widget preview web server, if reported.
  String? webPreviewUri;

  /// Whether this session has already been disposed.
  bool disposed = false;

  /// Number of MCP tool operations currently holding a lease on this session.
  int activeOperations = 0;

  /// Timer scheduled to evict this session once idle for
  /// [WidgetPreviewSupport.headlessIdleTimeout].
  Timer? idleTimer;

  /// Cancels any pending [idleTimer].
  void cancelIdleTimer() {
    idleTimer?.cancel();
    idleTimer = null;
  }
}

/// Tracks an in-progress headless startup so `stop_widget_preview` or server
/// shutdown can cancel and kill it before `widget_preview.started` arrives.
final class _StartingHeadlessAttempt {
  /// Whether cancellation has been requested for this startup attempt.
  bool cancelled = false;

  bool _killed = false;

  /// Spawned child process, once `processManager.start` completes.
  Process? process;

  /// Inner `flutter_tools` PID reported by `widget_preview.initializing`.
  int? toolPid;

  /// Optional callback invoked immediately when [cancel] is called.
  void Function()? onCancel;

  /// Marks this startup attempt as cancelled and terminates any spawned process
  /// via [terminator].
  Future<bool> cancel(_ProcessGroupTerminator terminator) async {
    cancelled = true;
    onCancel?.call();
    final activeProcess = process;
    if ((activeProcess == null && toolPid == null) || _killed) return true;
    _killed = true;
    return terminator(processPid: activeProcess?.pid, toolPid: toolPid);
  }

  /// Terminates any spawned process via [terminator] if not already killed.
  Future<void> killIfNotKilled(_ProcessGroupTerminator terminator) async {
    final activeProcess = process;
    if ((activeProcess != null || toolPid != null) && !_killed) {
      _killed = true;
      await terminator(processPid: activeProcess?.pid, toolPid: toolPid);
    }
  }
}

/// Thrown when `flutter widget-preview start --headless` fails or is cancelled
/// before completing startup.
final class _HeadlessStartupException implements Exception {
  _HeadlessStartupException(this.message);

  /// Startup failure description.
  final String message;

  @override
  String toString() => message;
}
