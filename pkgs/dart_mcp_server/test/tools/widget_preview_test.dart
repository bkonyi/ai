// Copyright (c) 2026, the Dart project authors.  Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:collection/collection.dart';
import 'package:dart_mcp/client.dart';
import 'package:dart_mcp_server/src/features_configuration.dart';
import 'package:dart_mcp_server/src/mixins/dtd.dart';
import 'package:dart_mcp_server/src/mixins/widget_preview.dart';
import 'package:dart_mcp_server/src/server.dart';
import 'package:dart_mcp_server/src/utils/names.dart';
import 'package:dart_mcp_server/src/utils/sdk.dart';
import 'package:dtd/dtd.dart';
import 'package:file/memory.dart';
import 'package:json_rpc_2/json_rpc_2.dart';
import 'package:process/process.dart';
import 'package:stream_channel/stream_channel.dart';
import 'package:test/test.dart';

import '../test_harness.dart';

const _projectPath = '/project';
const _otherProjectPath = '/other_project';
const _cardPreviewId = 'package:my_app/card.dart::cardPreview';
const _defaultWebPreviewUri = 'http://localhost:54321';

void main() {
  group('WidgetPreviewSupport', () {
    late MemoryFileSystem fileSystem;
    late _FakeProcessManager processManager;
    late TestHarness testHarness;
    late DartMCPServer server;
    late ServerConnection client;
    late Root projectRoot;
    late Sdk sdk;

    String initEventLine(int pid) {
      final payload = jsonEncode([
        {
          'event': 'widget_preview.initializing',
          'params': {'pid': pid},
        },
      ]);
      return '$payload\n';
    }

    String startedEventLine({
      required Uri dtdUri,
      String? appUrl,
      String previewService = 'widget-preview',
      String? projectRoot = _projectPath,
      String scaffoldService = 'PreviewScaffold',
      String? url = _defaultWebPreviewUri,
    }) {
      final payload = jsonEncode([
        {
          'event': 'widget_preview.started',
          'params': {
            'appUrl': ?appUrl,
            'url': ?url,
            'dtdUri': dtdUri.toString(),
            'previewService': previewService,
            'scaffoldService': scaffoldService,
            'projectRoot': ?projectRoot,
          },
        },
      ]);
      return '$payload\n';
    }

    void stubHeadlessSpawn(
      FutureOr<_ControllableProcess> Function(String? workingDirectory)
      handler, {
      String? executable,
      _FakeProcessManager? pm,
    }) {
      (pm ?? processManager).onStart([
        executable ?? sdk.flutterExecutablePath,
        'widget-preview',
        'start',
        '--headless',
        '--machine',
      ], handler);
    }

    void stubDtdList(String stdout, {_FakeProcessManager? pm, Sdk? targetSdk}) {
      (pm ?? processManager).onRun([
        (targetSdk ?? sdk).dartExecutablePath,
        'tooling-daemon',
        '--list',
      ], (_) => ProcessResult(100, 0, stdout, ''));
    }

    String textOf(CallToolResult result) =>
        (result.content.first as TextContent).text;

    Future<CallToolResult> connectDtd(
      Uri uri, {
      ServerConnection? connection,
    }) => (connection ?? client).callTool(
      CallToolRequest(
        name: DartToolingDaemonSupport.dtdTool.name,
        arguments: {
          ParameterNames.command: DtdCommand.connect,
          ParameterNames.uri: uri.toString(),
        },
      ),
    );

    Future<CallToolResult> callListPreviews({
      ServerConnection? connection,
      String? fileUri,
      String? root,
      bool? sync,
    }) => (connection ?? client).callTool(
      CallToolRequest(
        name: ToolNames.listWidgetPreviews.name,
        arguments: {
          ParameterNames.root: root ?? projectRoot.uri,
          ParameterNames.fileUri: ?fileUri,
          ParameterNames.sync: ?sync,
        },
      ),
    );

    Future<CallToolResult> callStopPreview({
      ServerConnection? connection,
      String? root,
    }) => (connection ?? client).callTool(
      CallToolRequest(
        name: ToolNames.stopWidgetPreview.name,
        arguments: {ParameterNames.root: root ?? projectRoot.uri},
      ),
    );

    Map<String, Object?> previewItem(
      String id, {
      String? errorMessage,
      Map<String, Object?> extra = const {},
      String? group,
      bool hasError = false,
      String? name,
    }) => {
      'id': id,
      'name': ?name,
      'group': ?group,
      'hasError': hasError,
      'errorMessage': ?errorMessage,
      ...extra,
    };

    Map<String, Object?> previewListResponse([
      List<Map<String, Object?>> previews = const [],
    ]) => {'type': 'PreviewListResponse', 'previews': previews};

    Future<_FakeDtdBroker> startBroker({
      bool connect = false,
      ServerConnection? connection,
      _ServiceMethodHandler? onCapturePreview,
      _ServiceMethodHandler? onListPreviews,
      _ServiceMethodHandler? onSyncPreviews,
      String previewService = 'widget-preview',
      String projectRoot = _projectPath,
      bool registerSession = true,
      String scaffoldService = 'PreviewScaffold',
      bool spawnExitOnKill = true,
      int? spawnPid,
      String webPreviewUri = _defaultWebPreviewUri,
    }) async {
      final broker = await _FakeDtdBroker.start();
      addTearDown(broker.close);
      if (registerSession) {
        broker.registerPreviewSession(
          previewService: previewService,
          projectRoot: projectRoot,
          scaffoldService: scaffoldService,
          onCapturePreview: onCapturePreview,
          onListPreviews: onListPreviews,
          onSyncPreviews: onSyncPreviews,
          webPreviewUri: webPreviewUri,
        );
      }
      if (connect) {
        expect(
          (await connectDtd(broker.uri, connection: connection)).isError,
          isNot(true),
        );
      }
      if (spawnPid != null) {
        stubHeadlessSpawn(
          (_) =>
              _ControllableProcess(pid: spawnPid, exitOnKill: spawnExitOnKill)
                ..emitStdout(
                  startedEventLine(
                    dtdUri: broker.uri,
                    previewService: previewService,
                    scaffoldService: scaffoldService,
                    projectRoot: projectRoot,
                    url: webPreviewUri,
                  ),
                ),
        );
      }
      return broker;
    }

    Future<(TestHarness, ServerConnection, Root)> startIsolatedHarness({
      required MemoryFileSystem fs,
      required String rootPath,
      bool? isWindows,
      _FakeProcessManager? pm,
      Sdk? targetSdk,
    }) async {
      final harness = await TestHarness.start(
        inProcess: true,
        processManager: pm ?? processManager,
        fileSystem: fs,
        sdk: targetSdk ?? sdk,
        startFakeEditorExtension: false,
        featuresConfig: FeaturesConfiguration(
          enabledNames: {
            FeatureCategory.flutter.name,
            FeatureCategory.dartToolingDaemon.name,
          },
        ),
      );
      if (isWindows != null) {
        harness.serverConnectionPair.server!.isWindows = isWindows;
      }
      final root = harness.rootForPath(rootPath);
      harness.mcpClient.addRoot(root);
      return (harness, harness.serverConnectionPair.serverConnection, root);
    }

    final toolTargets = <(String, Map<String, Object?>)>[
      (ToolNames.listWidgetPreviews.name, const <String, Object?>{}),
      (ToolNames.stopWidgetPreview.name, const <String, Object?>{}),
    ];

    setUp(() async {
      sdk = Sdk(
        flutterSdkPath: Platform.isWindows
            ? r'C:\path\to\flutter\sdk'
            : '/path/to/flutter/sdk',
        dartSdkPath: Platform.isWindows
            ? r'C:\path\to\flutter\sdk\bin\cache\dart-sdk'
            : '/path/to/flutter/sdk/bin/cache/dart-sdk',
      );
      fileSystem = MemoryFileSystem()
        ..directory(_projectPath).createSync(recursive: true)
        ..directory(_otherProjectPath).createSync(recursive: true);
      processManager = _FakeProcessManager();
      stubDtdList('No running debug processes or DTD process were found.');
      (testHarness, client, projectRoot) = await startIsolatedHarness(
        fs: fileSystem,
        rootPath: _projectPath,
      );
      server = testHarness.serverConnectionPair.server!;
    });

    test(
      'parseDtdListOutput parses human and JSON formats and filters hosts',
      () {
        const humanOutput = '''
Found 2 Dart Tooling Daemon instance(s):
  WS URI:         ws://127.0.0.1:40249/secret1=
  Workspace Root: /project
  PID:            1111
  WS URI:         ws://example.com:40250/remote=
  Workspace Root: /remote
  WS URI:         ws://localhost:40251/secret2=
  Workspace Root: /project2
''';
        expect(WidgetPreviewSupport.parseDtdListOutput(humanOutput), [
          Uri.parse('ws://127.0.0.1:40249/secret1='),
          Uri.parse('ws://localhost:40251/secret2='),
        ]);

        final jsonOutput = jsonEncode([
          {'wsUri': 'ws://127.0.0.1:50001/a=', 'workspaceRoot': '/project'},
          {'wsUri': 'ws://192.168.1.10:50002/b=', 'workspaceRoot': '/lan'},
          {'wsUri': 'wss://localhost:50003/c=', 'workspaceRoot': '/project2'},
        ]);
        expect(WidgetPreviewSupport.parseDtdListOutput(jsonOutput), [
          Uri.parse('ws://127.0.0.1:50001/a='),
          Uri.parse('wss://localhost:50003/c='),
        ]);
        expect(
          WidgetPreviewSupport.parseDtdListOutput(
            'No running debug processes or DTD process were found.',
          ),
          isEmpty,
        );
      },
    );

    test('rejects unapproved and non-file roots across all tools', () async {
      for (final (toolName, extraArgs) in toolTargets) {
        for (final (badRoot, expectedMsg) in [
          (
            'file:///unapproved/project',
            'must be under one of the registered project roots',
          ),
          (
            'https://example.com/project',
            'Only file scheme URIs are allowed for roots',
          ),
        ]) {
          final result = await client.callTool(
            CallToolRequest(
              name: toolName,
              arguments: {'root': badRoot, ...extraArgs},
            ),
          );
          expect(result.isError, isTrue);
          expect(textOf(result), contains(expectedMsg));
        }
      }
    });

    test('attaches first to already-connected DTD matching projectRoot '
        'without spawning', () async {
      Map<String, Object?>? receivedListParams;
      final dtdBroker = await startBroker(registerSession: false);
      dtdBroker
        ..registerPreviewSession(
          previewService: 'widget-preview-other',
          scaffoldService: 'PreviewScaffold-other',
          projectRoot: _otherProjectPath,
        )
        ..registerPreviewSession(
          previewService: 'widget-preview-main',
          scaffoldService: 'PreviewScaffold-main',
          projectRoot: _projectPath,
          onListPreviews: (params) {
            receivedListParams = params;
            return previewListResponse([
              previewItem(
                _cardPreviewId,
                group: 'Cards',
                name: 'Mobile Light',
                hasError: false,
                extra: {
                  'libraryUri': 'package:my_app/card.dart',
                  'scriptUri': 'file:///project/lib/card.dart',
                  'packageName': 'my_app',
                  'functionName': 'cardPreview',
                  'line': 12,
                  'column': 5,
                  'width': 375.0,
                  'height': 667.0,
                  'brightness': 'light',
                },
              ),
            ]);
          },
        );
      expect((await connectDtd(dtdBroker.uri)).isError, isNot(true));

      final listResult = await callListPreviews(
        root: 'file://$_projectPath',
        fileUri: 'package:my_app/card.dart',
      );
      expect(listResult.isError, isNot(true));
      expect(receivedListParams, {
        'fileUri': 'package:my_app/card.dart',
        'sync': true,
      });
      expect(processManager.startedCommands, isEmpty);
      expect(processManager.ranCommands, isEmpty);
      expect(server.dtds.single.isClosed, isFalse);
      expect(
        textOf(listResult),
        allOf(
          contains('Found 1 widget preview:'),
          contains(_cardPreviewId),
          contains('Mobile Light'),
        ),
      );
      expect(
        listResult.structuredContent!['previews'] as List<Object?>,
        hasLength(1),
      );
    });

    test('discovers matching widget-preview service via '
        'dart tooling-daemon --list before spawning', () async {
      final otherDtd = await startBroker(projectRoot: _otherProjectPath);
      final matchingDtd = await startBroker(
        onListPreviews: (_) => previewListResponse(),
      );
      stubDtdList('''
Found 2 Dart Tooling Daemon instance(s):
  WS URI:         ${otherDtd.uri}
  Workspace Root: $_otherProjectPath
  PID:            2001
  WS URI:         ${matchingDtd.uri}
  Workspace Root: $_projectPath
  PID:            2002
''');

      final result = await callListPreviews();
      expect(result.isError, isNot(true));
      expect(textOf(result), startsWith('No widget previews found.'));
      expect(textOf(result), contains('@Preview(name:'));
      expect(result.structuredContent, {'previews': <Object?>[]});
      expect(processManager.startedCommands, isEmpty);
      expect(processManager.ranCommands, hasLength(1));

      await pumpEventQueue();
      expect(otherDtd.activeConnectionCount, 0);
      expect(matchingDtd.activeConnectionCount, 0);
    });

    test('cleans up spawned headless processes on shutdown and evicts exited '
        'processes', () async {
      final headlessDtd = await startBroker(
        onListPreviews: (_) => previewListResponse(),
      );
      var nextPid = 9001;
      late _ControllableProcess lastProcess;
      stubHeadlessSpawn(
        (_) =>
            lastProcess = _ControllableProcess(pid: nextPid++)
              ..emitStdout(startedEventLine(dtdUri: headlessDtd.uri)),
      );

      expect((await callListPreviews()).isError, isNot(true));
      expect(processManager.startedCommands, hasLength(1));

      await lastProcess.completeExit(1);
      await pumpEventQueue();

      expect((await callListPreviews()).isError, isNot(true));
      expect(processManager.startedCommands, hasLength(2));
      expect(lastProcess.pid, 9002);

      await server.shutdown();
      expect(processManager.killedPids, contains(9002));
    });

    test('reports startup failure and kills hung process on headless startup '
        'timeout', () async {
      stubHeadlessSpawn((_) {
        final process = _ControllableProcess(pid: 6001)
          ..emitStderr('Fatal: failed to generate preview scaffold\n');
        unawaited(process.completeExit(1));
        return process;
      });

      final crashed = await callListPreviews();
      expect(crashed.isError, isTrue);
      expect(
        textOf(crashed),
        allOf(
          contains('exited with code 1'),
          contains('Fatal: failed to generate preview scaffold'),
        ),
      );

      server.headlessStartupTimeout = const Duration(milliseconds: 40);
      stubHeadlessSpawn(
        (_) =>
            _ControllableProcess(pid: 6002)
              ..emitStdout('Starting without machine event...\n'),
      );

      final timedOut = await callListPreviews();
      expect(timedOut.isError, isTrue);
      expect(textOf(timedOut), contains('TimeoutException'));
      expect(processManager.killedPids, contains(6002));
    });

    test(
      'deduplicates concurrent headless startups and matches symlinked roots',
      () async {
        const symlinkPath = '/symlink_project';
        fileSystem.link(symlinkPath).createSync(_projectPath);
        final symlinkRoot = testHarness.rootForPath(symlinkPath);
        testHarness.mcpClient.addRoot(symlinkRoot);

        final headlessDtd = await startBroker(
          onListPreviews: (_) =>
              previewListResponse([previewItem(_cardPreviewId, name: 'Card')]),
        );

        late _ControllableProcess startedProcess;
        stubHeadlessSpawn(
          (_) => startedProcess = _ControllableProcess(pid: 8888),
        );

        final callA = callListPreviews();
        final callB = callListPreviews(root: symlinkRoot.uri);
        await pumpEventQueue();
        expect(processManager.startedCommands, hasLength(1));

        startedProcess.emitStdout(startedEventLine(dtdUri: headlessDtd.uri));

        for (final result in await Future.wait([callA, callB])) {
          expect(result.isError, isNot(true));
          expect(
            result.structuredContent!['previews'] as List<Object?>,
            hasLength(1),
          );
        }
        expect(processManager.startedCommands, hasLength(1));
      },
    );

    test(
      'kills and aborts in-flight headless startups on stop_widget_preview and '
      'shutdown',
      () async {
        final headlessDtd = await startBroker(
          onListPreviews: (_) => previewListResponse(),
        );
        var nextPid = 9501;
        late _ControllableProcess currentProcess;
        stubHeadlessSpawn(
          (_) => currentProcess = _ControllableProcess(
            pid: nextPid++,
            exitOnKill: false,
          ),
        );

        final pendingList = callListPreviews();
        await pumpEventQueue();
        expect(processManager.startedCommands, hasLength(1));

        final stopInFlight = await callStopPreview();
        expect(stopInFlight.isError, isFalse);
        expect(stopInFlight.structuredContent, {'stopped': true, 'pid': 9501});
        expect(processManager.killedPids, [9501]);
        expect((await pendingList).isError, isTrue);

        currentProcess.emitStdout(startedEventLine(dtdUri: headlessDtd.uri));
        await pumpEventQueue();
        expect((await callStopPreview()).structuredContent, {'stopped': false});

        final pendingOnShutdown = callListPreviews();
        await pumpEventQueue();
        expect(processManager.startedCommands, hasLength(2));

        final shutdownResultFuture = pendingOnShutdown.then<Object?>(
          (value) => value,
          onError: (Object error) => error,
        );
        await server.shutdown();
        expect(processManager.killedPids, [9501, 9502]);
        await shutdownResultFuture;
      },
    );

    test(
      'normalizes Windows drive-letter and relative fileUri paths to file URIs',
      () async {
        const windowsProjectPath = r'C:\project';
        final windowsFs = MemoryFileSystem(style: FileSystemStyle.windows)
          ..directory(windowsProjectPath).createSync(recursive: true);
        final (_, windowsClient, windowsRoot) = await startIsolatedHarness(
          fs: windowsFs,
          rootPath: windowsProjectPath,
        );

        final receivedFileUris = <String?>[];
        await startBroker(
          connect: true,
          connection: windowsClient,
          projectRoot: windowsProjectPath,
          onListPreviews: (params) {
            receivedFileUris.add(params['fileUri'] as String?);
            return previewListResponse();
          },
        );

        const expectedFileUri = 'file:///C:/project/lib/card.dart';
        final cases = <(String, String)>[
          ('C:/project/lib/card.dart', expectedFileUri),
          (r'C:\project\lib\card.dart', expectedFileUri),
          (r'lib\card.dart', expectedFileUri),
          ('package:my_app/card.dart', 'package:my_app/card.dart'),
          (expectedFileUri, expectedFileUri),
        ];
        for (final (inputFileUri, _) in cases) {
          expect(
            (await callListPreviews(
              connection: windowsClient,
              root: windowsRoot.uri,
              fileUri: inputFileUri,
            )).isError,
            isNot(true),
          );
        }
        expect(receivedFileUris, [for (final (_, expected) in cases) expected]);
      },
    );

    test('does not spawn duplicate headless session when caller A finishes '
        'while caller B is suspended in tooling-daemon --list', () async {
      final headlessDtd = await startBroker(
        onListPreviews: (_) =>
            previewListResponse([previewItem(_cardPreviewId, name: 'Card')]),
      );

      var listInvocations = 0;
      final callerBListCompleter = Completer<ProcessResult>();
      processManager.onRun(
        [sdk.dartExecutablePath, 'tooling-daemon', '--list'],
        (_) => ++listInvocations == 1
            ? ProcessResult(100, 0, '', '')
            : callerBListCompleter.future,
      );

      var nextPid = 9601;
      late _ControllableProcess firstProcess;
      stubHeadlessSpawn(
        (_) => firstProcess = _ControllableProcess(pid: nextPid++),
      );

      final callA = callListPreviews();
      final callB = callListPreviews();
      await pumpEventQueue();
      expect(listInvocations, 2);
      expect(processManager.startedCommands, hasLength(1));

      final callC = callListPreviews();
      await pumpEventQueue();
      expect(listInvocations, 2);

      firstProcess.emitStdout(startedEventLine(dtdUri: headlessDtd.uri));
      expect((await callA).isError, isNot(true));
      expect((await callC).isError, isNot(true));

      callerBListCompleter.complete(
        ProcessResult(102, 0, '  WS URI: ${headlessDtd.uri}\n', ''),
      );
      expect((await callB).isError, isNot(true));
      expect(processManager.startedCommands, hasLength(1));
      expect(processManager.killedPids, isEmpty);
    });

    test('tolerates malformed UTF-8 and stream errors while still evicting on '
        'exit', () async {
      final headlessDtd = await startBroker(
        onListPreviews: (_) => previewListResponse(),
      );
      var nextPid = 9701;
      late _ControllableProcess activeProcess;
      stubHeadlessSpawn(
        (_) => activeProcess = _ControllableProcess(pid: nextPid++)
          ..emitRawStdout(const <int>[0xFF, 0xFE, 0x80, 0x0A])
          ..emitStdoutError(StateError('transient stdout error'))
          ..emitStderrError(StateError('transient stderr error'))
          ..emitStdout(startedEventLine(dtdUri: headlessDtd.uri)),
      );

      expect((await callListPreviews()).isError, isNot(true));
      expect(processManager.startedCommands, hasLength(1));

      await activeProcess.completeExit(1);
      await pumpEventQueue();

      expect((await callStopPreview()).structuredContent, {'stopped': false});
      expect((await callListPreviews()).isError, isNot(true));
      expect(processManager.startedCommands, hasLength(2));
    });

    test('does not cache dead session when process exits during DTD connection '
        'after emitting started event', () async {
      server.stdioDrainTimeout = const Duration(milliseconds: 20);
      final headlessDtd = await startBroker(
        onListPreviews: (_) => previewListResponse(),
      );

      final enteredConnect = Completer<void>();
      final releaseConnect = Completer<void>();
      var gateFirstConnection = true;
      server.dtdConnector = (uri) async {
        if (gateFirstConnection) {
          gateFirstConnection = false;
          enteredConnect.complete();
          await releaseConnect.future;
        }
        return DartToolingDaemon.connect(uri);
      };

      var nextPid = 9801;
      late _ControllableProcess activeProcess;
      stubHeadlessSpawn(
        (_) => activeProcess = _ControllableProcess(
          pid: nextPid++,
          exitOnKill: false,
        )..emitStdout(startedEventLine(dtdUri: headlessDtd.uri)),
      );

      final pendingCall = callListPreviews();
      await enteredConnect.future;

      activeProcess.completeExitWithoutClosingPipes(1);
      await pumpEventQueue();
      releaseConnect.complete();

      final failedResult = await pendingCall;
      expect(failedResult.isError, isTrue);
      expect(
        textOf(failedResult),
        contains('exited with code 1 during startup'),
      );
      await pumpEventQueue();
      expect(headlessDtd.activeConnectionCount, 0);

      expect((await callStopPreview()).structuredContent, {'stopped': false});
      expect((await callListPreviews()).isError, isNot(true));
      expect(processManager.startedCommands, hasLength(2));
    });

    test('bounds stdio drain wait when exited process leaves grandchild pipes '
        'open', () async {
      server.stdioDrainTimeout = const Duration(milliseconds: 20);
      final headlessDtd = await startBroker(
        onListPreviews: (_) => previewListResponse(),
      );

      stubHeadlessSpawn(
        (_) => _ControllableProcess(pid: 9901, exitOnKill: false)
          ..emitStderr('Fatal scaffold build error\n')
          ..completeExitWithoutClosingPipes(2),
      );

      final preStartFailure = await callListPreviews();
      expect(preStartFailure.isError, isTrue);
      expect(
        textOf(preStartFailure),
        allOf(
          contains('exited with code 2 before emitting widget_preview.started'),
          contains('Fatal scaffold build error'),
        ),
      );

      late _ControllableProcess runningProcess;
      stubHeadlessSpawn(
        (_) =>
            runningProcess = _ControllableProcess(pid: 9902, exitOnKill: false)
              ..emitStdout(startedEventLine(dtdUri: headlessDtd.uri)),
      );

      expect((await callListPreviews()).isError, isNot(true));
      expect(headlessDtd.activeConnectionCount, 1);

      runningProcess.completeExitWithoutClosingPipes(137);
      await pumpEventQueue();
      expect(headlessDtd.activeConnectionCount, 0);
      expect((await callStopPreview()).structuredContent, {'stopped': false});
    });

    test(
      'blocks symlink escapes, NUL bytes, malformed URIs, and unsupported file '
      'authorities while preserving symlinked knownRoots',
      () async {
        final otherDtd = await startBroker(
          connect: true,
          previewService: 'widget-preview-unapproved',
          scaffoldService: 'PreviewScaffold-unapproved',
          projectRoot: _otherProjectPath,
          onListPreviews: (_) => previewListResponse(),
        );
        fileSystem
          ..link('$_projectPath/escape').createSync(_otherProjectPath)
          ..link(
            '$_projectPath/dangling_escape',
          ).createSync('$_otherProjectPath/missing');

        for (final (toolName, extraArgs) in toolTargets) {
          for (final badRoot in [
            'file://$_projectPath/escape',
            'file://$_projectPath/escape/sub',
            'file://$_projectPath/dangling_escape',
            'file://$_projectPath/\x00escape',
            'file://$_projectPath/%00escape',
            'file://[::1',
            '::malformed-uri::',
            if (!Platform.isWindows) 'file://remote-host$_projectPath',
            'file:relative/project',
            'file://$_projectPath?query=1',
            'file://$_projectPath#frag',
          ]) {
            final rejected = await client.callTool(
              CallToolRequest(
                name: toolName,
                arguments: {ParameterNames.root: badRoot, ...extraArgs},
              ),
            );
            expect(rejected.isError, isTrue, reason: '$toolName: $badRoot');
          }
        }
        expect(processManager.startedCommands, isEmpty);

        const realIsolatedPath = '/private/var/folders/app';
        const symlinkKnownRootPath = '/var/folders/app';
        const subPkgRealPath = '$_projectPath/packages/sub_app';
        fileSystem
          ..directory(realIsolatedPath).createSync(recursive: true)
          ..directory('/var/folders').createSync(recursive: true)
          ..link(symlinkKnownRootPath).createSync(realIsolatedPath)
          ..directory(subPkgRealPath).createSync(recursive: true)
          ..link('$_projectPath/sub_link').createSync(subPkgRealPath);
        final symlinkKnownRoot = testHarness.rootForPath(symlinkKnownRootPath);
        testHarness.mcpClient.addRoot(symlinkKnownRoot);

        otherDtd
          ..registerPreviewSession(
            previewService: 'widget-preview-symlink-root',
            scaffoldService: 'PreviewScaffold-symlink-root',
            projectRoot: realIsolatedPath,
            onListPreviews: (_) => previewListResponse(),
          )
          ..registerPreviewSession(
            previewService: 'widget-preview-internal-link',
            scaffoldService: 'PreviewScaffold-internal-link',
            projectRoot: subPkgRealPath,
            onListPreviews: (_) => previewListResponse(),
          );

        for (final validRoot in [
          symlinkKnownRoot.uri,
          'file://$_projectPath/sub_link',
        ]) {
          expect(
            (await callListPreviews(root: validRoot)).isError,
            isNot(true),
          );
        }
      },
    );

    test(
      'normalizes dot segments and resolves symlinks on fileUri paths and file '
      'URIs while leaving package and dart URIs untouched',
      () async {
        const realRootPath = '/private/tmp/my_app';
        const symlinkRootPath = '/tmp/my_app';
        fileSystem
          ..directory('$realRootPath/lib').createSync(recursive: true)
          ..file(
            '$realRootPath/lib/existing.dart',
          ).writeAsStringSync('// preview\n')
          ..directory(
            '$realRootPath/packages/sub/lib',
          ).createSync(recursive: true)
          ..link(
            '$realRootPath/pkg_link',
          ).createSync('$realRootPath/packages/sub/lib')
          ..directory('/tmp').createSync(recursive: true)
          ..link(symlinkRootPath).createSync(realRootPath);

        final symlinkRoot = testHarness.rootForPath(symlinkRootPath);
        testHarness.mcpClient.addRoot(symlinkRoot);

        final receivedFileUris = <String?>[];
        await startBroker(
          connect: true,
          projectRoot: realRootPath,
          onListPreviews: (params) {
            receivedFileUris.add(params['fileUri'] as String?);
            return previewListResponse();
          },
        );

        const expectedExisting = 'file://$realRootPath/lib/existing.dart';
        final cases = <(String, String)>[
          ('file://$symlinkRootPath/lib/existing.dart', expectedExisting),
          (
            'file://$symlinkRootPath/lib/../lib/nonexistent.dart',
            'file://$realRootPath/lib/nonexistent.dart',
          ),
          ('$symlinkRootPath/lib/../lib/existing.dart', expectedExisting),
          (
            '$symlinkRootPath/subdir/missing.dart',
            'file://$realRootPath/subdir/missing.dart',
          ),
          ('./lib/../lib/existing.dart', expectedExisting),
          (
            'pkg_link/widget.dart',
            'file://$realRootPath/packages/sub/lib/widget.dart',
          ),
          ('package:my_app/card.dart', 'package:my_app/card.dart'),
          ('dart:ui', 'dart:ui'),
        ];
        for (final (inputFileUri, _) in cases) {
          expect(
            (await callListPreviews(
              root: symlinkRoot.uri,
              fileUri: inputFileUri,
            )).isError,
            isNot(true),
          );
        }
        expect(receivedFileUris, [for (final (_, expected) in cases) expected]);
      },
    );

    test(
      'captures widget_preview.initializing pid, signals distinct wrapper and '
      'tool pids, and terminates Windows process trees via taskkill with '
      'killPid fallback',
      () async {
        server.isWindows = false;
        final headlessDtd = await startBroker(
          onListPreviews: (_) => previewListResponse(),
        );
        stubHeadlessSpawn(
          (_) => _ControllableProcess(pid: 4000, exitOnKill: false)
            ..emitStdout(initEventLine(4500))
            ..emitStdout(startedEventLine(dtdUri: headlessDtd.uri)),
        );

        expect((await callListPreviews()).isError, isNot(true));
        final posixStop = await callStopPreview();
        expect(posixStop.isError, isFalse);
        expect(posixStop.structuredContent, {'stopped': true, 'pid': 4500});
        expect(processManager.killedPids, [4500, 4000]);

        const windowsProjectPath = r'C:\project';
        const taskkillPrefix = ['taskkill', '/F', '/T', '/PID'];
        final windowsSdk = Sdk(
          dartSdkPath: r'C:\path\to\flutter\sdk\bin\cache\dart-sdk',
        );
        final windowsFs = MemoryFileSystem(style: FileSystemStyle.windows)
          ..directory(windowsProjectPath).createSync(recursive: true);
        final winProcessManager = _FakeProcessManager();
        stubDtdList('', pm: winProcessManager, targetSdk: windowsSdk);

        final (_, windowsClient, windowsRoot) = await startIsolatedHarness(
          fs: windowsFs,
          rootPath: windowsProjectPath,
          pm: winProcessManager,
          targetSdk: windowsSdk,
          isWindows: true,
        );

        headlessDtd.registerPreviewSession(
          previewService: 'widget-preview-win',
          scaffoldService: 'PreviewScaffold-win',
          projectRoot: windowsProjectPath,
          onListPreviews: (_) => previewListResponse(),
        );

        var nextCmdPid = 5000;
        var nextToolPid = 5500;
        stubHeadlessSpawn(
          (_) => _ControllableProcess(pid: nextCmdPid++, exitOnKill: false)
            ..emitStdout(initEventLine(nextToolPid++))
            ..emitStdout(
              startedEventLine(
                dtdUri: headlessDtd.uri,
                previewService: 'widget-preview-win',
                scaffoldService: 'PreviewScaffold-win',
                projectRoot: windowsProjectPath,
              ),
            ),
          executable: 'flutter.bat',
          pm: winProcessManager,
        );

        expect(
          (await callListPreviews(
            connection: windowsClient,
            root: windowsRoot.uri,
          )).isError,
          isNot(true),
        );
        expect(winProcessManager.lastStartRunInShell, isTrue);

        final winStop1 = await callStopPreview(
          connection: windowsClient,
          root: windowsRoot.uri,
        );
        expect(winStop1.isError, isFalse);
        expect(winStop1.structuredContent, {'stopped': true, 'pid': 5500});
        expect(
          winProcessManager.ranCommands,
          containsAll(<List<Object>>[
            [...taskkillPrefix, '5500'],
            [...taskkillPrefix, '5000'],
          ]),
        );
        expect(winProcessManager.killedPids, isEmpty);

        winProcessManager
          ..onRun([
            ...taskkillPrefix,
            '5501',
          ], (_) => ProcessResult(201, 1, '', 'Access denied'))
          ..onRun([
            ...taskkillPrefix,
            '5001',
          ], (_) => throw const ProcessException('taskkill', []));

        expect(
          (await callListPreviews(
            connection: windowsClient,
            root: windowsRoot.uri,
          )).isError,
          isNot(true),
        );
        final winStop2 = await callStopPreview(
          connection: windowsClient,
          root: windowsRoot.uri,
        );
        expect(winStop2.isError, isFalse);
        expect(winStop2.structuredContent, {'stopped': true, 'pid': 5501});
        expect(winProcessManager.killedPids, [5501, 5001]);
      },
    );

    test('reaps idle warm headless sessions after headlessIdleTimeout while '
        'keeping sessions alive during in-flight operations', () async {
      server.headlessIdleTimeout = const Duration(milliseconds: 60);
      final slowCaptureCompleter = Completer<void>();
      final dtdBroker = await startBroker(
        registerSession: false,
        previewService: 'widget-preview-idle-1',
        scaffoldService: 'PreviewScaffold-idle-1',
      );
      for (final i in const [1, 2]) {
        dtdBroker.registerPreviewSession(
          previewService: 'widget-preview-idle-$i',
          scaffoldService: 'PreviewScaffold-idle-$i',
          onListPreviews: (_) async {
            await slowCaptureCompleter.future;
            return previewListResponse([
              previewItem(_cardPreviewId, name: 'Idle $i'),
            ]);
          },
        );
      }

      var spawnIndex = 0;
      stubHeadlessSpawn((_) {
        spawnIndex++;
        return _ControllableProcess(pid: 8480 + spawnIndex, exitOnKill: false)
          ..emitStdout(
            startedEventLine(
              dtdUri: dtdBroker.uri,
              previewService: 'widget-preview-idle-$spawnIndex',
              scaffoldService: 'PreviewScaffold-idle-$spawnIndex',
            ),
          );
      });

      // First call starts session 1; hold an in-flight call longer than the
      // idle timeout to confirm active operations pause idle reaping.
      final slowCall = callListPreviews(sync: false);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(processManager.killedPids, isEmpty);

      slowCaptureCompleter.complete();
      final firstResult = await slowCall;
      expect(firstResult.isError, isNot(true));
      expect(processManager.killedPids, isEmpty);

      // Once idle past headlessIdleTimeout, session 1 is reaped automatically.
      final deadline = DateTime.now().add(const Duration(seconds: 2));
      while (processManager.killedPids.isEmpty &&
          DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 15));
      }
      expect(processManager.killedPids, [8481]);

      // Subsequent tool call transparently cold-starts session 2.
      final secondResult = await callListPreviews(sync: false);
      expect(secondResult.isError, isNot(true));
      expect(textOf(secondResult), contains('Idle 2'));
      expect(processManager.startedCommands, hasLength(2));
    });

    test(
      'evicts and disposes cached headless session on disappeared '
      'previewService and transport errors while standalone DTD stays open',
      () async {
        final headlessDtd = await startBroker(
          previewService: 'widget-preview-s1',
          scaffoldService: 'PreviewScaffold-s1',
          onListPreviews: (_) => previewListResponse([
            previewItem(_cardPreviewId, name: 'Session 1'),
          ]),
        );

        var spawnIndex = 0;
        stubHeadlessSpawn((_) {
          spawnIndex++;
          return _ControllableProcess(pid: 8600 + spawnIndex, exitOnKill: false)
            ..emitStdout(
              startedEventLine(
                dtdUri: headlessDtd.uri,
                previewService: 'widget-preview-s$spawnIndex',
                scaffoldService: 'PreviewScaffold-s$spawnIndex',
              ),
            );
        });

        expect((await callListPreviews()).isError, isNot(true));
        expect(processManager.startedCommands, hasLength(1));
        expect(headlessDtd.activeConnectionCount, 1);

        headlessDtd.unregisterService('widget-preview-s1');
        final disappeared = await callListPreviews();
        expect(disappeared.isError, isTrue);
        expect(
          textOf(disappeared),
          contains('${RpcErrorCodes.kMethodNotFound}'),
        );
        await pumpEventQueue();
        expect(headlessDtd.activeConnectionCount, 0);
        expect(processManager.killedPids, [8601, 8602]);

        var listCallsOnSession3 = 0;
        headlessDtd.registerPreviewSession(
          previewService: 'widget-preview-s3',
          scaffoldService: 'PreviewScaffold-s3',
          onListPreviews: (_) async {
            listCallsOnSession3++;
            if (listCallsOnSession3 > 1) {
              await headlessDtd.disconnectClients();
            }
            return previewListResponse([
              previewItem(_cardPreviewId, name: 'Session 3'),
            ]);
          },
        );

        expect((await callListPreviews()).isError, isNot(true));
        expect(processManager.startedCommands, hasLength(3));

        final transportFailed = await callListPreviews(sync: false);
        expect(transportFailed.isError, isTrue);
        await pumpEventQueue();
        expect(processManager.killedPids, [8601, 8602, 8603, 8604]);

        headlessDtd.registerPreviewSession(
          previewService: 'widget-preview-s5',
          scaffoldService: 'PreviewScaffold-s5',
          onListPreviews: (_) => previewListResponse(),
        );
        expect((await callListPreviews()).isError, isNot(true));
        expect(processManager.startedCommands, hasLength(5));
      },
    );

    test(
      'kills child process and returns Requires Flutter >= 3.50 when spawned '
      'CLI exits on unknown --headless flag or omits dtdUri',
      () async {
        stubHeadlessSpawn((_) {
          final proc = _ControllableProcess(pid: 9101)
            ..emitStderr('Could not find an option named "--headless".\n');
          unawaited(proc.completeExit(64));
          return proc;
        });

        final unknownFlagResult = await callListPreviews();
        expect(unknownFlagResult.isError, isTrue);
        expect(textOf(unknownFlagResult), contains('Requires Flutter >= 3.50'));

        stubHeadlessSpawn((_) {
          final event = jsonEncode([
            {
              'event': 'widget_preview.started',
              'params': {'url': _defaultWebPreviewUri},
            },
          ]);
          return _ControllableProcess(pid: 9102, exitOnKill: false)
            ..emitStdout('$event\n');
        });

        final missingDtdResult = await callListPreviews();
        expect(missingDtdResult.isError, isTrue);
        expect(textOf(missingDtdResult), contains('Requires Flutter >= 3.50'));
        expect(processManager.killedPids, contains(9102));
      },
    );

    test(
      'attaches to external workspace-root DTD service when only Pub Workspace '
      'member root is registered',
      () async {
        const wsPath = '/ws_confined';
        const pkgAPath = '$wsPath/packages/pkg_a';
        const unlistedPath = '$wsPath/packages/unlisted';
        const malformedPath = '$wsPath/packages/malformed';
        for (final (path, content) in [
          (
            '$wsPath/pubspec.yaml',
            'name: confined_workspace\nenvironment:\n  sdk: ^3.12.0\n'
                'workspace:\n  - packages/pkg_a\n  - packages/pkg_b\n',
          ),
          ('$pkgAPath/pubspec.yaml', 'name: pkg_a\nresolution: workspace\n'),
          (
            '$unlistedPath/pubspec.yaml',
            'name: unlisted\nresolution: workspace\n',
          ),
          ('$malformedPath/pubspec.yaml', ':\n\tinvalid_yaml'),
        ]) {
          fileSystem.file(path)
            ..createSync(recursive: true)
            ..writeAsStringSync(content);
        }

        final pkgARoot = testHarness.rootForPath(pkgAPath);
        final unlistedRoot = testHarness.rootForPath(unlistedPath);
        final malformedRoot = testHarness.rootForPath(malformedPath);
        testHarness.mcpClient
          ..removeRoot(projectRoot)
          ..addRoot(pkgARoot)
          ..addRoot(unlistedRoot)
          ..addRoot(malformedRoot);

        final externalDtd = await startBroker(
          projectRoot: wsPath,
          onListPreviews: (_) => previewListResponse([
            previewItem(
              'package:pkg_a/card.dart::cardPreview',
              name: 'Workspace Card',
            ),
          ]),
        );
        stubDtdList(
          jsonEncode([
            {'wsUri': externalDtd.uri.toString(), 'workspaceRoot': wsPath},
          ]),
        );

        final attachedResult = await callListPreviews(root: pkgARoot.uri);
        expect(attachedResult.isError, isNot(true));
        expect(
          textOf(attachedResult),
          contains('package:pkg_a/card.dart::cardPreview'),
        );
        expect(processManager.startedCommands, isEmpty);

        final fallbackWorkingDirs = <String?>[];
        var nextPid = 9100;
        stubHeadlessSpawn((workingDirectory) {
          fallbackWorkingDirs.add(workingDirectory);
          final process = _ControllableProcess(pid: nextPid++);
          unawaited(process.completeExit(1));
          return process;
        });

        for (final root in [unlistedRoot.uri, malformedRoot.uri]) {
          expect((await callListPreviews(root: root)).isError, isTrue);
        }
        expect(fallbackWorkingDirs, [unlistedPath, malformedPath]);
      },
    );

    test(
      'stop_widget_preview cancels startup while processManager.start is still '
      'awaiting',
      () async {
        final startCompleter = Completer<_ControllableProcess>();
        final startInvoked = Completer<void>();
        stubHeadlessSpawn((_) {
          if (!startInvoked.isCompleted) startInvoked.complete();
          return startCompleter.future;
        });

        final listFuture = callListPreviews();
        await startInvoked.future;

        final stopResult = await callStopPreview();
        expect(stopResult.isError, isFalse);
        expect(stopResult.structuredContent, {'stopped': true});

        startCompleter.complete(_ControllableProcess(pid: 7777));
        expect((await listFuture).isError, isTrue);
        expect(processManager.killedPids, contains(7777));
      },
    );

    test(
      'resolves Pub Workspace ** globstar entries for nested members',
      () async {
        const wsPath = '/ws_globstar';
        const nestedPkgPath = '$wsPath/packages/group/nested_pkg';
        fileSystem.file('$wsPath/pubspec.yaml')
          ..createSync(recursive: true)
          ..writeAsStringSync(
            'name: globstar_ws\nenvironment:\n  sdk: ^3.12.0\n'
            'workspace:\n  - packages/**\n',
          );
        fileSystem.file('$nestedPkgPath/pubspec.yaml')
          ..createSync(recursive: true)
          ..writeAsStringSync('name: nested_pkg\nresolution: workspace\n');
        testHarness.mcpClient.addRoot(testHarness.rootForPath(wsPath));

        final externalDtd = await startBroker(
          projectRoot: wsPath,
          onListPreviews: (_) => previewListResponse([
            previewItem('package:nested_pkg/a.dart::p1', name: 'P1'),
          ]),
        );
        stubDtdList(
          jsonEncode([
            {'wsUri': externalDtd.uri.toString()},
          ]),
        );

        final result = await callListPreviews(root: 'file://$nestedPkgPath');
        expect(result.isError, isNot(true));
        expect(textOf(result), contains('package:nested_pkg/a.dart::p1'));
      },
    );
  });
}

typedef _ServiceMethodHandler =
    FutureOr<Map<String, Object?>> Function(Map<String, Object?> params);
typedef _RunEntry = ({
  List<String> command,
  FutureOr<ProcessResult> Function(String?) handler,
});
typedef _StartEntry = ({
  List<String> command,
  FutureOr<_ControllableProcess> Function(String?) handler,
});

final class _FakeDtdBroker {
  _FakeDtdBroker._(this._httpServer);

  final HttpServer _httpServer;
  final _peers = <Peer>{};
  final _services = <String, Map<String, _ServiceMethodHandler>>{};
  final _streamSubscribers = <String, Set<Peer>>{};

  Uri get uri => Uri.parse('ws://127.0.0.1:${_httpServer.port}/secret');

  int get activeConnectionCount => _peers.length;

  static Future<_FakeDtdBroker> start() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final broker = _FakeDtdBroker._(server);
    server.listen((request) async {
      broker._attachWebSocket(await WebSocketTransformer.upgrade(request));
    });
    return broker;
  }

  void registerServiceMethod(
    String service,
    String method,
    _ServiceMethodHandler handler,
  ) {
    _services.putIfAbsent(
      service,
      () => <String, _ServiceMethodHandler>{},
    )[method] = handler;
    postStreamEvent(
      CoreDtdServiceConstants.servicesStreamId,
      CoreDtdServiceConstants.serviceRegisteredKind,
      {'service': service, 'method': method},
    );
  }

  void unregisterService(String service) {
    final removed = _services.remove(service);
    if (removed == null) return;
    for (final method in removed.keys) {
      postStreamEvent(
        CoreDtdServiceConstants.servicesStreamId,
        CoreDtdServiceConstants.serviceUnregisteredKind,
        {'service': service, 'method': method},
      );
    }
  }

  void postStreamEvent(
    String streamId,
    String eventKind, [
    Map<String, Object?> eventData = const <String, Object?>{},
  ]) {
    final subscribers = _streamSubscribers[streamId];
    if (subscribers == null || subscribers.isEmpty) return;
    final timestamp = DateTime.now().millisecondsSinceEpoch;
    for (final peer in subscribers.toList()) {
      if (peer.isClosed) continue;
      peer.sendNotification(CoreDtdServiceConstants.streamNotify, {
        DtdParameters.streamId: streamId,
        DtdParameters.eventKind: eventKind,
        DtdParameters.eventData: eventData,
        DtdParameters.timestamp: timestamp,
      });
    }
  }

  void registerPreviewSession({
    bool Function()? isScaffoldConnected,
    _ServiceMethodHandler? onCapturePreview,
    _ServiceMethodHandler? onListPreviews,
    _ServiceMethodHandler? onSyncPreviews,
    String previewService = 'widget-preview',
    String projectRoot = _projectPath,
    String scaffoldService = 'PreviewScaffold',
    String scaffoldStream = 'WidgetPreviewScaffold',
    String webPreviewUri = _defaultWebPreviewUri,
    String Function()? webPreviewUriGetter,
  }) {
    registerServiceMethod(
      previewService,
      'getServiceInfo',
      (_) => {
        'type': 'PreviewServiceInfo',
        'dtdUri': uri.toString(),
        'projectRoot': projectRoot,
        'previewService': previewService,
        'scaffoldService': scaffoldService,
        'scaffoldStream': scaffoldStream,
        'webPreviewUri': webPreviewUriGetter?.call() ?? webPreviewUri,
        'scaffoldConnected': isScaffoldConnected?.call() ?? true,
      },
    );
    if (onListPreviews != null) {
      registerServiceMethod(previewService, 'listPreviews', onListPreviews);
    }
    if (onSyncPreviews != null) {
      registerServiceMethod(previewService, 'syncPreviews', onSyncPreviews);
    }
    if (onCapturePreview != null) {
      registerServiceMethod(
        scaffoldService,
        'capturePreview',
        onCapturePreview,
      );
    }
  }

  void _attachWebSocket(WebSocket socket) {
    final incoming = StreamController<String>();
    final outgoing = StreamController<String>();
    socket.listen(
      (data) =>
          incoming.add(data is String ? data : utf8.decode(data as List<int>)),
      onDone: () => unawaited(incoming.close()),
      onError: incoming.addError,
    );
    outgoing.stream.listen(socket.add, onDone: () => unawaited(socket.close()));

    final peer = Peer(StreamChannel<String>(incoming.stream, outgoing.sink));
    _peers.add(peer);

    const okResult = <String, Object?>{'type': 'Success'};
    peer
      ..registerMethod('registerService', (Parameters params) {
        registerServiceMethod(
          params['service'].asString,
          params['method'].asString,
          (_) => okResult,
        );
        return okResult;
      })
      ..registerMethod('streamListen', (Parameters params) {
        final streamId = params[DtdParameters.streamId].asString;
        if (!_streamSubscribers
            .putIfAbsent(streamId, () => <Peer>{})
            .add(peer)) {
          throw RpcErrorCodes.buildRpcException(
            RpcErrorCodes.kStreamAlreadySubscribed,
          );
        }
        return okResult;
      })
      ..registerMethod('streamCancel', (Parameters params) {
        final subscribers =
            _streamSubscribers[params[DtdParameters.streamId].asString];
        if (subscribers == null || !subscribers.remove(peer)) {
          throw RpcErrorCodes.buildRpcException(
            RpcErrorCodes.kStreamNotSubscribed,
          );
        }
        return okResult;
      })
      ..registerMethod('postEvent', (Parameters params) {
        postStreamEvent(
          params[DtdParameters.streamId].asString,
          params[DtdParameters.eventKind].asString,
          params[DtdParameters.eventData].asMap.cast<String, Object?>(),
        );
        return okResult;
      })
      ..registerMethod(
        'getRegisteredServices',
        (_) => <String, Object?>{
          'type': 'RegisteredServicesResponse',
          'dtdServices': <String>[],
          'clientServices': [
            for (final MapEntry(key: serviceName, value: methods)
                in _services.entries)
              {
                'name': serviceName,
                'methods': [
                  for (final methodName in methods.keys) {'name': methodName},
                ],
              },
          ],
        },
      )
      ..registerFallback(_dispatchFallback);

    unawaited(
      peer.listen().whenComplete(() {
        _peers.remove(peer);
        for (final subscribers in _streamSubscribers.values) {
          subscribers.remove(peer);
        }
        unawaited(outgoing.close());
      }),
    );
  }

  FutureOr<Map<String, Object?>> _dispatchFallback(Parameters params) {
    final dotIndex = params.method.indexOf('.');
    if (dotIndex <= 0 || dotIndex == params.method.length - 1) {
      throw RpcException.methodNotFound(params.method);
    }
    final handler =
        _services[params.method.substring(0, dotIndex)]?[params.method
            .substring(dotIndex + 1)];
    if (handler == null) throw RpcException.methodNotFound(params.method);
    final raw = params.value;
    return handler(
      raw is Map<Object?, Object?>
          ? raw.cast<String, Object?>()
          : <String, Object?>{},
    );
  }

  Future<void> disconnectClients() async {
    for (final peer in _peers.toList()) {
      await peer.close();
    }
    _peers.clear();
  }

  Future<void> close() async {
    await disconnectClients();
    await _httpServer.close(force: true);
  }
}

final class _FakeProcessManager implements ProcessManager {
  final ranCommands = <List<Object>>[];
  final startedCommands = <List<Object>>[];
  final killedPids = <int>[];
  bool? lastStartRunInShell;
  final _processes = <int, _ControllableProcess>{};
  final _runHandlers = <_RunEntry>[];
  final _startHandlers = <_StartEntry>[];

  void onRun(
    List<String> command,
    FutureOr<ProcessResult> Function(String? workingDirectory) handler,
  ) {
    _runHandlers
      ..removeWhere(
        (entry) => const ListEquality<String>().equals(entry.command, command),
      )
      ..add((command: command, handler: handler));
  }

  void onStart(
    List<String> command,
    FutureOr<_ControllableProcess> Function(String? workingDirectory) handler,
  ) {
    _startHandlers
      ..removeWhere(
        (entry) => const ListEquality<String>().equals(entry.command, command),
      )
      ..add((command: command, handler: handler));
  }

  @override
  Future<Process> start(
    List<Object> command, {
    Map<String, String>? environment,
    bool includeParentEnvironment = true,
    ProcessStartMode mode = ProcessStartMode.normal,
    bool runInShell = false,
    String? workingDirectory,
  }) async {
    startedCommands.add(command);
    lastStartRunInShell = runInShell;
    for (final entry in _startHandlers) {
      if (const ListEquality<Object>().equals(entry.command, command)) {
        final process = await entry.handler(workingDirectory);
        _processes[process.pid] = process;
        return process;
      }
    }
    final fallback = _ControllableProcess(pid: 50000 + _processes.length);
    _processes[fallback.pid] = fallback;
    return fallback;
  }

  @override
  Future<ProcessResult> run(
    List<Object> command, {
    Map<String, String>? environment,
    bool includeParentEnvironment = true,
    bool runInShell = false,
    Encoding? stderrEncoding = systemEncoding,
    Encoding? stdoutEncoding = systemEncoding,
    String? workingDirectory,
  }) async {
    ranCommands.add(command);
    for (final entry in _runHandlers) {
      if (const ListEquality<Object>().equals(entry.command, command)) {
        return entry.handler(workingDirectory);
      }
    }
    return ProcessResult(0, 0, '', '');
  }

  @override
  bool killPid(int pid, [ProcessSignal signal = ProcessSignal.sigterm]) {
    killedPids.add(pid);
    _processes[pid]?.kill(signal);
    return true;
  }

  @override
  bool canRun(Object? executable, {String? workingDirectory}) => true;

  @override
  ProcessResult runSync(
    List<Object> command, {
    Map<String, String>? environment,
    bool includeParentEnvironment = true,
    bool runInShell = false,
    Encoding? stderrEncoding = systemEncoding,
    Encoding? stdoutEncoding = systemEncoding,
    String? workingDirectory,
  }) => throw UnimplementedError();
}

final class _ControllableProcess implements Process {
  _ControllableProcess({required this.pid, this._exitOnKill = true});

  @override
  final int pid;

  final bool _exitOnKill;
  final _stdoutController = StreamController<List<int>>();
  final _stderrController = StreamController<List<int>>();
  final _stdinController = StreamController<List<int>>();
  final _exitCodeCompleter = Completer<int>();

  @override
  Stream<List<int>> get stdout => _stdoutController.stream;

  @override
  Stream<List<int>> get stderr => _stderrController.stream;

  @override
  late final IOSink stdin = IOSink(_stdinController.sink);

  @override
  Future<int> get exitCode => _exitCodeCompleter.future;

  void emitStdout(String text) => emitRawStdout(utf8.encode(text));

  void emitRawStdout(List<int> bytes) {
    if (!_stdoutController.isClosed) _stdoutController.add(bytes);
  }

  void emitStdoutError(Object error) {
    if (!_stdoutController.isClosed) _stdoutController.addError(error);
  }

  void emitStderr(String text) {
    if (!_stderrController.isClosed) _stderrController.add(utf8.encode(text));
  }

  void emitStderrError(Object error) {
    if (!_stderrController.isClosed) _stderrController.addError(error);
  }

  void completeExitWithoutClosingPipes(int code) {
    if (!_exitCodeCompleter.isCompleted) _exitCodeCompleter.complete(code);
  }

  Future<void> completeExit(int code) async {
    if (!_stdoutController.isClosed) await _stdoutController.close();
    if (!_stderrController.isClosed) await _stderrController.close();
    if (!_exitCodeCompleter.isCompleted) _exitCodeCompleter.complete(code);
  }

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    if (_exitOnKill) unawaited(completeExit(-9));
    return true;
  }
}
