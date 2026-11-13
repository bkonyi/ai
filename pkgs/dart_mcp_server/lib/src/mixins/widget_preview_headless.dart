// Copyright (c) 2026, the Dart project authors.  Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.

part of 'widget_preview.dart';

const _batExtension = '.bat';
const _cannotFindOptionMarker = 'cannot find option';
const _couldNotFindOptionMarker = 'could not find an option';
const _headlessOptionName = 'headless';
const _noOptionNamedMarker = 'no option named';
const _unknownOptionMarker = 'unknown option';
const _unrecognizedOptionMarker = 'unrecognized option';

typedef _ProcessGroupTerminator =
    Future<bool> Function({required int? processPid, required int? toolPid});

extension _WidgetPreviewHeadlessMethods on WidgetPreviewSupport {
  Future<bool> _disposeHeadlessSession(_HeadlessPreviewSession session) async {
    if (session.disposed) return true;
    session.disposed = true;
    await _closeDtdQuietly(session.dtd);
    return _terminateProcessGroup(
      processPid: session.process.pid,
      toolPid: session.toolPid,
    );
  }

  Future<void> _evictSession(
    String rootKey,
    _ResolvedPreviewSession session,
  ) async {
    if (session.headlessSession case final headless?) {
      if (_headlessSessions[rootKey] == headless) {
        _headlessSessions.remove(rootKey);
      }
      await _disposeHeadlessSession(headless);
      return;
    }
    _cachedExternalServices.remove(rootKey);
    if (session.ownsDtdConnection) {
      await _closeDtdQuietly(session.dtd);
    }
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
      } on Object {
        // Fall back to killPid when taskkill cannot be executed.
      }
    }
    return processManager.killPid(pid);
  }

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
    return _wrapHeadlessSession(rootKey, await pendingFuture);
  }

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

      void handleLine(String line, {required bool isError}) {
        if (startedCompleter.isCompleted) return;
        _appendBoundedLog(logs, '[${isError ? 'stderr' : 'stdout'}] $line');
        final events = _decodeMachineEventObjects(line);
        if (events.isEmpty) return;
        if (_tryParseInitializingPid(events) case final pid?) {
          attempt.toolPid = pid;
        }
        switch (_inspectStartedEvents(events)) {
          case _ValidStartedEvent(:final event):
            startedCompleter.complete(event);
          case _InvalidStartedEvent(:final error):
            startedCompleter.completeError(error);
          case null:
            break;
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
          await stdoutSubscription.cancel();
          await stderrSubscription.cancel();
        }),
      );

      final started = await startedCompleter.future.timeout(
        headlessStartupTimeout,
      );
      dtd = await dtdConnector(started.dtdUri);

      // Verify DTD connection is healthy by querying registered services.
      await dtd.getRegisteredServices().timeout(rpcTimeout);

      final session = _HeadlessPreviewSession(
        dtd: dtd,
        dtdUri: started.dtdUri,
        previewService: started.previewService,
        process: process,
        scaffoldService: started.scaffoldService,
        toolPid: attempt.toolPid,
        webPreviewUri: started.webPreviewUri,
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
      if (dtd != null) {
        await _closeDtdQuietly(dtd);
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
}

bool _isUnknownHeadlessOptionOutput(String output) {
  final lower = output.toLowerCase();
  if (lower.contains(_couldNotFindOptionMarker)) {
    return true;
  }
  return lower.contains(_headlessOptionName) &&
      (lower.contains(_unknownOptionMarker) ||
          lower.contains(_unrecognizedOptionMarker) ||
          lower.contains(_noOptionNamedMarker) ||
          lower.contains(_cannotFindOptionMarker));
}

List<Map<String, Object?>> _decodeMachineEventObjects(String line) {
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

int? _tryParseInitializingPid(List<Map<String, Object?>> events) {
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

_StartedEventInspection? _inspectStartedEvents(
  List<Map<String, Object?>> events,
) {
  for (final item in events) {
    if (item[_eventKey] != _widgetPreviewStartedEvent) continue;
    final params = item[_paramsKey];
    if (params is! Map<String, Object?>) {
      return const _InvalidStartedEvent(
        _UnsupportedFlutterVersionException(
          '$_widgetPreviewStartedEvent omitted startup parameters',
        ),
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
      return _InvalidStartedEvent(
        _UnsupportedFlutterVersionException(
          '$_widgetPreviewStartedEvent is missing required field(s): '
          '${missingFields.join(", ")}',
        ),
      );
    }
    final dtdUri = Uri.tryParse(dtdUriString as String);
    if (dtdUri == null || !_isAllowedDtdUri(dtdUri)) {
      return _InvalidStartedEvent(
        _HeadlessStartupException(
          'Invalid or non-loopback $_dtdUriKey in '
          '$_widgetPreviewStartedEvent: "$dtdUriString".',
        ),
      );
    }
    final webPreviewUri = switch (params[_urlKey] ?? params[_appUrlKey]) {
      final String url when url.isNotEmpty => url,
      _ => null,
    };
    return _ValidStartedEvent(
      _StartedPreviewEvent(
        dtdUri: dtdUri,
        previewService: previewService as String,
        scaffoldService: scaffoldService as String,
        webPreviewUri: webPreviewUri,
      ),
    );
  }
  return null;
}

void _appendBoundedLog(List<String> logs, String entry) {
  if (logs.length >= _maxCollectedLogLines) {
    logs.removeAt(0);
  }
  logs.add(entry);
}

final class _StartedPreviewEvent {
  const _StartedPreviewEvent({
    required this.dtdUri,
    required this.previewService,
    required this.scaffoldService,
    this.webPreviewUri,
  });

  final Uri dtdUri;
  final String previewService;
  final String scaffoldService;
  final String? webPreviewUri;
}

sealed class _StartedEventInspection {
  const _StartedEventInspection();
}

final class _ValidStartedEvent extends _StartedEventInspection {
  const _ValidStartedEvent(this.event);

  final _StartedPreviewEvent event;
}

final class _InvalidStartedEvent extends _StartedEventInspection {
  const _InvalidStartedEvent(this.error);

  final Exception error;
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
