// Copyright (c) 2026, the Dart project authors.  Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:collection/collection.dart';
import 'package:dart_mcp/client.dart';
import 'package:dart_mcp_server/src/features_configuration.dart';
import 'package:dart_mcp_server/src/mixins/dtd.dart';
import 'package:dart_mcp_server/src/mixins/widget_preview.dart';
import 'package:dart_mcp_server/src/mixins/widget_preview_viewer_html.dart';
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
const _samplePngBase64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWj'
    'R9awAAAABJRU5ErkJggg==';
const _pngSignature = <int>[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A];
const _livePaneRpcConfig = <String, Object?>{
  'uri': 'pane://preview-host/live',
  'method': 'custom.host/open-pane',
  'params': <String, Object?>{'paneType': 'docked'},
};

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

    Future<CallToolResult> callRenderPreview({
      String? brightness,
      ServerConnection? connection,
      Map<String, Object?> extra = const {},
      bool? includeImage,
      String? previewId,
      String? root,
      bool? sync,
    }) => (connection ?? client).callTool(
      CallToolRequest(
        name: ToolNames.renderWidgetPreview.name,
        arguments: {
          ParameterNames.root: root ?? projectRoot.uri,
          ParameterNames.previewId: ?previewId,
          ParameterNames.brightness: ?brightness,
          ParameterNames.includeImage: ?includeImage,
          ParameterNames.sync: ?sync,
          ...extra,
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

    Future<CallToolResult> callSaveSelection(Map<String, Object?> arguments) =>
        client.callTool(
          CallToolRequest(
            name: ToolNames.saveWidgetPreviewSelection.name,
            arguments: arguments,
          ),
        );

    Future<(ReadResourceResult, Map<String, Object?>)>
    readSelectionSnapshot() async {
      final read = await client.readResource(
        ReadResourceRequest(
          uri: WidgetPreviewSupport.widgetPreviewSelectionUri,
        ),
      );
      final json =
          jsonDecode((read.contents.first as TextResourceContents).text)
              as Map<String, Object?>;
      return (read, json);
    }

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

    Map<String, Object?> syncOkResponse({bool reloaded = false}) => {
      'type': 'SyncPreviewsResponse',
      'reloaded': reloaded,
      'fullRestart': false,
      'compileSuccess': true,
      'compileError': null,
      'errorPreviewCount': 0,
    };

    Map<String, Object?> captureOkResponse({
      String? brightness,
      List<Map<String, Object?>> diagnostics = const [],
      bool hasErrors = false,
      String? imageBase64 = _samplePngBase64,
      String? name,
      double pixelRatio = 1.0,
      Object? previewId = _cardPreviewId,
      double renderedHeight = 100.0,
      double renderedWidth = 200.0,
      Object? textScaleFactor,
      bool? unchangedFromPrevious,
    }) => {
      'type': 'CapturePreviewResponse',
      'previewId': previewId,
      'name': ?name,
      'renderedWidth': renderedWidth,
      'renderedHeight': renderedHeight,
      'pixelRatio': pixelRatio,
      'brightness': ?brightness,
      'textScaleFactor': ?textScaleFactor,
      'imageBase64': imageBase64,
      'unchangedFromPrevious': ?unchangedFromPrevious,
      'hasErrors': hasErrors,
      'diagnostics': diagnostics,
    };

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
      (
        ToolNames.renderWidgetPreview.name,
        const <String, Object?>{'previewId': 'cardPreview'},
      ),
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

    test(
      'spawns warm headless session, reuses it across calls, and stops cleanly',
      () async {
        Map<String, Object?>? syncParams;
        Map<String, Object?>? captureParams;
        final headlessDtd = await startBroker(
          onListPreviews: (_) => previewListResponse([
            previewItem(
              _cardPreviewId,
              name: 'Card',
              group: 'Default',
              extra: {'width': 320.0, 'height': 200.0, 'brightness': 'light'},
            ),
          ]),
          onSyncPreviews: (params) {
            syncParams = params;
            return syncOkResponse(reloaded: true);
          },
          onCapturePreview: (params) {
            captureParams = params;
            return captureOkResponse(
              name: 'Card',
              renderedWidth: 400.0,
              renderedHeight: 250.0,
              pixelRatio: 2.0,
              imageBase64: 'data:image/png;base64,$_samplePngBase64',
            );
          },
        );

        stubHeadlessSpawn((workingDirectory) {
          expect(workingDirectory, _projectPath);
          return _ControllableProcess(pid: 7777)
            ..emitStdout(initEventLine(7777))
            ..emitStdout(startedEventLine(dtdUri: headlessDtd.uri));
        });

        expect(
          (await callListPreviews(
            root: 'file://$_projectPath/',
            fileUri: 'lib/card.dart',
          )).isError,
          isNot(true),
        );
        expect(processManager.startedCommands, hasLength(1));

        final renderResult = await callRenderPreview(
          root: 'file://$_projectPath',
          previewId: _cardPreviewId,
          brightness: 'dark',
          extra: {
            ParameterNames.width: 400,
            ParameterNames.height: 250,
            ParameterNames.devicePixelRatio: 2.0,
            ParameterNames.textScaleFactor: 1.25,
          },
        );
        expect(renderResult.isError, isFalse);
        expect(processManager.startedCommands, hasLength(1));
        expect(syncParams, {'timeoutMs': 30000});
        expect(captureParams, {
          'previewId': _cardPreviewId,
          'width': 400.0,
          'height': 250.0,
          'pixelRatio': 2.0,
          'brightness': 'dark',
          'textScaleFactor': 1.25,
          'includeImage': true,
        });
        expect(renderResult.content, hasLength(2));
        expect(
          textOf(renderResult),
          allOf(
            contains(_cardPreviewId),
            contains('400.0x250.0 @ 2.0x'),
            contains('Status: ok'),
          ),
        );
        final image = renderResult.content[1] as ImageContent;
        expect(image.mimeType, 'image/png');
        expect(image.data, _samplePngBase64);
        expect(renderResult.structuredContent, {
          'root': 'file://$_projectPath',
          'previewId': _cardPreviewId,
          'name': 'Card',
          'renderedWidth': 400.0,
          'renderedHeight': 250.0,
          'pixelRatio': 2.0,
          'brightness': 'dark',
          'textScaleFactor': 1.25,
          'imageBase64': _samplePngBase64,
          'unchangedFromPrevious': false,
          'hasErrors': false,
          'diagnostics': <Map<String, Object?>>[],
          'webPreviewUri': _defaultWebPreviewUri,
          'livePreviewUrl':
              '$_defaultWebPreviewUri/live#embed=1&previewId=package%3Amy_app%2F'
              'card.dart%3A%3AcardPreview&brightness=dark&width=400&height=250&'
              'textScale=1.25',
        });

        final stopResult = await callStopPreview();
        expect(stopResult.isError, isFalse);
        expect(stopResult.structuredContent, {'stopped': true, 'pid': 7777});
        expect(processManager.killedPids, [7777]);

        final secondStop = await callStopPreview();
        expect(secondStop.isError, isNot(true));
        expect(secondStop.structuredContent, {'stopped': false});
      },
    );

    test('render_widget_preview preserves PNG image while setting '
        'isError: true on overflow diagnostics', () async {
      const overflowDiagnostic = <String, Object?>{
        'phase': 'paint',
        'kind': 'overflow',
        'summary': 'A RenderFlex overflowed by 48 pixels on the right.',
        'overflowPixels': 48.0,
        'overflowSide': 'right',
        'overflowAxis': 'horizontal',
        'targetType': 'RenderFlex',
      };
      var syncCalled = false;
      await startBroker(
        connect: true,
        onSyncPreviews: (_) {
          syncCalled = true;
          return syncOkResponse();
        },
        onCapturePreview: (_) => captureOkResponse(
          previewId: 'package:my_app/card.dart::overflowPreview',
          name: 'Overflow Card',
          renderedWidth: 300.0,
          renderedHeight: 120.0,
          hasErrors: true,
          diagnostics: [overflowDiagnostic],
        ),
      );

      final result = await callRenderPreview(
        previewId: 'overflowPreview',
        sync: false,
      );
      expect(syncCalled, isFalse);
      expect(result.isError, isTrue);
      expect(result.content, hasLength(2));
      expect(
        textOf(result),
        allOf(
          contains('[paint/overflow]'),
          contains('A RenderFlex overflowed by 48 pixels on the right.'),
          contains('"overflowPixels":48.0'),
        ),
      );
      expect((result.content[1] as ImageContent).data, _samplePngBase64);
      expect(result.structuredContent, {
        'root': projectRoot.uri,
        'previewId': 'package:my_app/card.dart::overflowPreview',
        'name': 'Overflow Card',
        'renderedWidth': 300.0,
        'renderedHeight': 120.0,
        'pixelRatio': 1.0,
        'imageBase64': _samplePngBase64,
        'unchangedFromPrevious': false,
        'hasErrors': true,
        'diagnostics': [overflowDiagnostic],
        'webPreviewUri': _defaultWebPreviewUri,
        'livePreviewUrl':
            '$_defaultWebPreviewUri/live#embed=1&previewId=package%3Amy_app%2F'
            'card.dart%3A%3AoverflowPreview',
      });
    });

    test('render_widget_preview omits image when includeImage is false and '
        'returns compileError when syncPreviews fails', () async {
      const compileErrText = 'lib/card.dart:10:5: Error: Expected semicolon.';
      var compileSuccess = true;
      var captureCount = 0;
      await startBroker(
        connect: true,
        onSyncPreviews: (_) => {
          'type': 'SyncPreviewsResponse',
          'reloaded': false,
          'fullRestart': false,
          'compileSuccess': compileSuccess,
          'compileError': compileSuccess ? null : compileErrText,
          'errorPreviewCount': compileSuccess ? 0 : 1,
        },
        onCapturePreview: (params) {
          captureCount++;
          expect(params['includeImage'], isFalse);
          return captureOkResponse(imageBase64: null);
        },
      );

      final noImageResult = await callRenderPreview(
        previewId: _cardPreviewId,
        includeImage: false,
      );
      expect(noImageResult.isError, isFalse);
      expect(noImageResult.content.single.isText, isTrue);
      expect(noImageResult.structuredContent, {
        'root': projectRoot.uri,
        'previewId': _cardPreviewId,
        'renderedWidth': 200.0,
        'renderedHeight': 100.0,
        'pixelRatio': 1.0,
        'hasErrors': false,
        'diagnostics': <Map<String, Object?>>[],
        'webPreviewUri': _defaultWebPreviewUri,
        'livePreviewUrl':
            '$_defaultWebPreviewUri/live#embed=1&previewId=package%3Amy_app%2F'
            'card.dart%3A%3AcardPreview',
      });
      expect(captureCount, 1);

      compileSuccess = false;
      final compileFailure = await callRenderPreview(previewId: _cardPreviewId);
      expect(compileFailure.isError, isTrue);
      expect(captureCount, 1);
      expect(textOf(compileFailure), contains(compileErrText));
      expect(compileFailure.structuredContent, {
        'root': projectRoot.uri,
        'previewId': _cardPreviewId,
        'compileSuccess': false,
        'compileError': compileErrText,
        'errorPreviewCount': 1,
        'hasErrors': true,
        'diagnostics': [
          {
            'phase': 'compile',
            'kind': 'compile_error',
            'severity': 'error',
            'summary': compileErrText,
          },
        ],
        'webPreviewUri': _defaultWebPreviewUri,
        'livePreviewUrl':
            '$_defaultWebPreviewUri/live#embed=1&previewId=package%3Amy_app%2F'
            'card.dart%3A%3AcardPreview',
      });
    });

    test('converts DTD RpcException (101 not found / 102 ambiguous) into tool '
        'error result', () async {
      await startBroker(
        connect: true,
        onSyncPreviews: (_) => syncOkResponse(),
        onCapturePreview: (params) {
          final id = params['previewId'] as String;
          throw id == 'Ambiguous'
              ? RpcException(102, 'Preview name "Ambiguous" is ambiguous')
              : RpcException(101, 'Preview "$id" not found');
        },
      );

      for (final (id, code, snippet) in [
        ('Missing', '101', 'Preview "Missing" not found'),
        ('Ambiguous', '102', 'Preview name "Ambiguous" is ambiguous'),
      ]) {
        final res = await callRenderPreview(previewId: id);
        expect(res.isError, isTrue);
        expect(textOf(res), allOf(contains(code), contains(snippet)));
      }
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

    test('render_widget_preview with sync: false waits for scaffold connection '
        'and capturePreview registration before capturing', () async {
      server.scaffoldPollInterval = const Duration(milliseconds: 10);
      var scaffoldConnected = false;
      var syncCalled = false;
      var captureCalledWhileDisconnected = false;
      final dtdBroker = await startBroker(
        registerSession: false,
        previewService: 'widget-preview-cold',
        scaffoldService: 'PreviewScaffold-cold',
        spawnPid: 8401,
      );
      dtdBroker.registerPreviewSession(
        previewService: 'widget-preview-cold',
        scaffoldService: 'PreviewScaffold-cold',
        scaffoldStream: 'WidgetPreviewScaffold-cold',
        isScaffoldConnected: () => scaffoldConnected,
        onSyncPreviews: (_) {
          syncCalled = true;
          return syncOkResponse();
        },
      );

      final renderFuture = callRenderPreview(
        previewId: _cardPreviewId,
        sync: false,
      );
      await pumpEventQueue();
      expect(syncCalled, isFalse);

      scaffoldConnected = true;
      dtdBroker.postStreamEvent('WidgetPreviewScaffold-cold', 'Connected');
      await pumpEventQueue();

      dtdBroker.registerServiceMethod(
        'PreviewScaffold-cold',
        'capturePreview',
        (_) {
          if (!scaffoldConnected) captureCalledWhileDisconnected = true;
          return captureOkResponse(
            name: 'Cold Card',
            renderedWidth: 320.0,
            renderedHeight: 180.0,
          );
        },
      );

      final renderResult = await renderFuture;
      expect(syncCalled, isFalse);
      expect(captureCalledWhileDisconnected, isFalse);
      expect(renderResult.isError, isFalse);
      expect((renderResult.content[1] as ImageContent).data, _samplePngBase64);

      scaffoldConnected = false;
      dtdBroker.unregisterService('PreviewScaffold-cold');
      server.scaffoldConnectTimeout = const Duration(milliseconds: 35);

      var respawnCount = 0;
      stubHeadlessSpawn((_) {
        respawnCount++;
        return _ControllableProcess(pid: 8401 + respawnCount, exitOnKill: false)
          ..emitStdout(
            startedEventLine(
              dtdUri: dtdBroker.uri,
              previewService: 'widget-preview-cold',
              scaffoldService: 'PreviewScaffold-cold',
            ),
          );
      });

      final timeoutResult = await callRenderPreview(
        previewId: _cardPreviewId,
        sync: false,
      );
      expect(timeoutResult.isError, isTrue);
      expect(textOf(timeoutResult), contains('Timed out after'));
      // Warm owned session was evicted and respawned once; failed respawn was
      // also evicted so no wedged daemon remains cached.
      expect(processManager.startedCommands, hasLength(2));
      expect(processManager.killedPids, [8401, 8402]);
    });

    test('respawns warm owned headless session when scaffold disconnects and '
        'times out, recovering on healthy replacement', () async {
      server
        ..scaffoldPollInterval = const Duration(milliseconds: 10)
        ..scaffoldConnectTimeout = const Duration(milliseconds: 40);
      var session1Connected = true;
      final dtdBroker = await startBroker(
        registerSession: false,
        previewService: 'widget-preview-s1',
        scaffoldService: 'PreviewScaffold-s1',
      );
      dtdBroker
        ..registerPreviewSession(
          previewService: 'widget-preview-s1',
          scaffoldService: 'PreviewScaffold-s1',
          scaffoldStream: 'WidgetPreviewScaffold-s1',
          isScaffoldConnected: () => session1Connected,
          onCapturePreview: (_) => captureOkResponse(name: 'Session 1'),
        )
        ..registerPreviewSession(
          previewService: 'widget-preview-s2',
          scaffoldService: 'PreviewScaffold-s2',
          scaffoldStream: 'WidgetPreviewScaffold-s2',
          onCapturePreview: (_) => captureOkResponse(name: 'Session 2'),
        );

      var spawnIndex = 0;
      stubHeadlessSpawn((_) {
        spawnIndex++;
        return _ControllableProcess(pid: 8450 + spawnIndex, exitOnKill: false)
          ..emitStdout(
            startedEventLine(
              dtdUri: dtdBroker.uri,
              previewService: 'widget-preview-s$spawnIndex',
              scaffoldService: 'PreviewScaffold-s$spawnIndex',
            ),
          );
      });

      final initial = await callRenderPreview(
        previewId: _cardPreviewId,
        sync: false,
      );
      expect(initial.isError, isFalse);
      expect(processManager.startedCommands, hasLength(1));

      // Simulate headless Chrome hanging/disappearing while DTD stays alive.
      session1Connected = false;
      dtdBroker.unregisterService('PreviewScaffold-s1');

      final recovered = await callRenderPreview(
        previewId: _cardPreviewId,
        sync: false,
      );
      expect(recovered.isError, isFalse);
      expect(textOf(recovered), contains('Session 2'));
      expect(processManager.startedCommands, hasLength(2));
      expect(processManager.killedPids, [8451]);
    });

    test('keeps cold-start headless daemon warm on scaffold connect timeout '
        'so subsequent retries do not loop cold starts', () async {
      server
        ..scaffoldPollInterval = const Duration(milliseconds: 10)
        ..scaffoldConnectTimeout = const Duration(milliseconds: 35);
      final dtdBroker = await startBroker(
        registerSession: false,
        previewService: 'widget-preview-slow-cold',
        scaffoldService: 'PreviewScaffold-slow-cold',
        spawnPid: 8440,
      );
      dtdBroker.registerPreviewSession(
        previewService: 'widget-preview-slow-cold',
        scaffoldService: 'PreviewScaffold-slow-cold',
        scaffoldStream: 'WidgetPreviewScaffold-slow-cold',
        isScaffoldConnected: () => false,
      );

      final timeoutResult = await callRenderPreview(
        previewId: _cardPreviewId,
        sync: false,
      );
      expect(timeoutResult.isError, isTrue);
      expect(textOf(timeoutResult), contains('Timed out after'));
      expect(processManager.startedCommands, hasLength(1));
      expect(processManager.killedPids, isEmpty);
    });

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
          onCapturePreview: (_) async {
            await slowCaptureCompleter.future;
            return captureOkResponse(name: 'Idle $i');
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
      final slowCall = callRenderPreview(
        previewId: _cardPreviewId,
        sync: false,
      );
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(processManager.killedPids, isEmpty);

      slowCaptureCompleter.complete();
      final firstResult = await slowCall;
      expect(firstResult.isError, isFalse);
      expect(processManager.killedPids, isEmpty);

      // Once idle past headlessIdleTimeout, session 1 is reaped automatically.
      final deadline = DateTime.now().add(const Duration(seconds: 2));
      while (processManager.killedPids.isEmpty &&
          DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 15));
      }
      expect(processManager.killedPids, [8481]);

      // Subsequent tool call transparently cold-starts session 2.
      final secondResult = await callRenderPreview(
        previewId: _cardPreviewId,
        sync: false,
      );
      expect(secondResult.isError, isFalse);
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

        headlessDtd.registerPreviewSession(
          previewService: 'widget-preview-s3',
          scaffoldService: 'PreviewScaffold-s3',
          onListPreviews: (_) => previewListResponse([
            previewItem(_cardPreviewId, name: 'Session 3'),
          ]),
          onCapturePreview: (_) async {
            await headlessDtd.disconnectClients();
            return captureOkResponse();
          },
        );

        expect((await callListPreviews()).isError, isNot(true));
        expect(processManager.startedCommands, hasLength(3));

        final transportFailed = await callRenderPreview(
          previewId: _cardPreviewId,
          sync: false,
        );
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

    test('exposes MCP App viewer resource and attaches ui metadata to '
        'render_widget_preview', () async {
      final renderTool = (await client.listTools(
        ListToolsRequest(),
      )).tools.singleWhere((t) => t.name == ToolNames.renderWidgetPreview.name);
      expect(renderTool.inputSchema.required, [ParameterNames.root]);
      expect((renderTool as Map<String, Object?>)['_meta'], {
        'ui': {'resourceUri': WidgetPreviewSupport.widgetPreviewViewerUri},
      });

      final viewerResource =
          (await client.listResources(
            ListResourcesRequest(),
          )).resources.singleWhere(
            (r) => r.uri == WidgetPreviewSupport.widgetPreviewViewerUri,
          );
      expect(viewerResource.uri, 'ui://widget-preview/viewer.html');
      expect(viewerResource.mimeType, 'text/html;profile=mcp-app');
      expect(viewerResource.meta, {
        'ui': {'prefersBorder': false},
      });

      final textContent =
          (await client.readResource(
                ReadResourceRequest(
                  uri: WidgetPreviewSupport.widgetPreviewViewerUri,
                ),
              )).contents.single
              as TextResourceContents;
      expect(textContent.uri, 'ui://widget-preview/viewer.html');
      expect(textContent.mimeType, 'text/html;profile=mcp-app');
      expect(textContent.meta, {
        'ui': {'prefersBorder': false},
      });
      for (final token in [
        '<!DOCTYPE html>',
        'ui/initialize',
        'ui/notifications/initialized',
        'ui/notifications/tool-input',
        'ui/notifications/tool-result',
        'ui/notifications/host-context-changed',
        'ui/notifications/size-changed',
        'ui/resource-teardown',
        'ui/update-model-context',
        'ui/message',
        'ui/open-link',
        'LIVE_PANE_RPC',
        'list_widget_previews',
        'render_widget_preview',
        'save_widget_preview_selection',
        'widget-preview://selection/latest',
        '--color-background-primary',
        '--color-text-primary',
        '--font-sans',
        'ResizeObserver',
        'id="all-previews-btn"',
        'id="gallery-root"',
        '.stage.gallery-mode',
        'max-height: 500px; overflow-y: auto',
        'Interact Live (60fps)',
        'Attach to Chat',
        'Send',
      ]) {
        expect(textContent.text, contains(token));
      }
    });

    test(
      'round-trips structuredContent root back into list_widget_previews and '
      'render_widget_preview including symlinked roots',
      () async {
        const realPath = '/private/var/folders/mcp_app_rt';
        const symlinkPath = '/var/folders/mcp_app_rt';
        fileSystem
          ..directory(realPath).createSync(recursive: true)
          ..directory('/var/folders').createSync(recursive: true)
          ..link(symlinkPath).createSync(realPath);
        final symlinkRoot = testHarness.rootForPath(symlinkPath);
        testHarness.mcpClient.addRoot(symlinkRoot);

        await startBroker(
          connect: true,
          projectRoot: realPath,
          onListPreviews: (_) =>
              previewListResponse([previewItem(_cardPreviewId, name: 'Card')]),
          onSyncPreviews: (_) => syncOkResponse(),
          onCapturePreview: (params) => captureOkResponse(
            name: 'Card',
            renderedWidth: 320.0,
            renderedHeight: 240.0,
            brightness: (params['brightness'] as String?) ?? 'light',
          ),
        );

        final initialResult = await callRenderPreview(
          root: symlinkRoot.uri,
          previewId: _cardPreviewId,
        );
        expect(initialResult.isError, isFalse);
        final roundTripRoot =
            initialResult.structuredContent![ParameterNames.root] as String;
        expect(roundTripRoot, symlinkRoot.uri);

        final listResult = await callListPreviews(
          root: roundTripRoot,
          sync: false,
        );
        expect(listResult.isError, isNot(true));
        expect(textOf(listResult), contains('cardPreview'));

        final rerenderResult = await callRenderPreview(
          root: roundTripRoot,
          previewId: _cardPreviewId,
          brightness: 'dark',
          sync: false,
        );
        expect(rerenderResult.isError, isFalse);
        expect(rerenderResult.structuredContent!['brightness'], 'dark');
        expect(
          rerenderResult.structuredContent![ParameterNames.root],
          symlinkRoot.uri,
        );
      },
    );

    test('render_widget_preview succeeds if DTD closes mid-getServiceInfo '
        'metadata lookup', () async {
      final dtdBroker = await startBroker(
        connect: true,
        previewService: 'widget-preview-meta-disconnect',
        scaffoldService: 'PreviewScaffold-meta-disconnect',
        onSyncPreviews: (_) => syncOkResponse(),
        onCapturePreview: (_) =>
            captureOkResponse(name: 'Card', unchangedFromPrevious: false),
      );
      var serviceInfoCalls = 0;
      dtdBroker.registerServiceMethod(
        'widget-preview-meta-disconnect',
        'getServiceInfo',
        (_) async {
          if (++serviceInfoCalls == 1) {
            return {
              'type': 'PreviewServiceInfo',
              'dtdUri': dtdBroker.uri.toString(),
              'projectRoot': _projectPath,
              'previewService': 'widget-preview-meta-disconnect',
              'scaffoldService': 'PreviewScaffold-meta-disconnect',
              'scaffoldStream': 'WidgetPreviewScaffold',
              'webPreviewUri': null,
              'scaffoldConnected': true,
            };
          }
          await dtdBroker.disconnectClients();
          return <String, Object?>{};
        },
      );

      final result = await callRenderPreview(previewId: _cardPreviewId);
      expect(serviceInfoCalls, 2);
      expect(result.isError, isFalse);
      expect(result.content[1].isImage, isTrue);
      expect(result.structuredContent!['imageBase64'], _samplePngBase64);
      expect(result.structuredContent, isNot(contains('webPreviewUri')));
    });

    test(
      'render_widget_preview gallery mode renders all previews when previewId '
      'is omitted, blank, or "*" and handles empty or compile-error workspaces',
      () async {
        var syncCalls = 0;
        final listParamsLog = <Map<String, Object?>>[];
        final capturedIds = <String>[];
        var compileSuccess = true;
        var currentPreviews = <Map<String, Object?>>[
          previewItem(
            'package:my_app/cards.dart::primaryCard',
            name: 'Primary Card',
            group: 'Cards',
            extra: {'width': 320.0, 'height': 180.0, 'brightness': 'light'},
          ),
          previewItem(
            'package:my_app/badges.dart::statusBadge',
            name: 'Status Badge',
            group: 'Badges',
            extra: {'width': 160.0, 'height': 48.0, 'brightness': 'light'},
          ),
        ];

        final dtdBroker = await startBroker(
          connect: true,
          previewService: 'widget-preview-gallery',
          scaffoldService: 'PreviewScaffold-gallery',
          onSyncPreviews: (_) {
            syncCalls++;
            return {
              'type': 'SyncPreviewsResponse',
              'compileSuccess': compileSuccess,
              'compileError': compileSuccess
                  ? null
                  : 'lib/cards.dart:4:1: Error: Unexpected token.',
              'errorPreviewCount': compileSuccess ? 0 : 2,
            };
          },
          onListPreviews: (params) {
            listParamsLog.add(params);
            return previewListResponse(currentPreviews);
          },
          onCapturePreview: (params) {
            final id = params['previewId'] as String;
            capturedIds.add(id);
            return captureOkResponse(
              previewId: id,
              name: id.endsWith('primaryCard')
                  ? 'Primary Card'
                  : 'Status Badge',
              renderedWidth: (params['width'] as num?)?.toDouble() ?? 320.0,
              renderedHeight: (params['height'] as num?)?.toDouble() ?? 180.0,
              pixelRatio: (params['pixelRatio'] as num?)?.toDouble() ?? 1.0,
              brightness: (params['brightness'] as String?) ?? 'light',
              textScaleFactor:
                  (params['textScaleFactor'] as num?)?.toDouble() ?? 1.0,
              imageBase64: 'data:image/png;base64,$_samplePngBase64',
            );
          },
        );

        for (final previewIdArg in <String?>[null, '   ', '*']) {
          capturedIds.clear();
          final result = await callRenderPreview(
            previewId: previewIdArg,
            brightness: 'dark',
            extra: {
              ParameterNames.width: 375,
              ParameterNames.height: 220,
              ParameterNames.devicePixelRatio: 2.0,
              ParameterNames.textScaleFactor: 1.3,
            },
          );
          expect(result.isError, isFalse);
          expect(result.content, hasLength(1));
          expect(
            textOf(result),
            contains('Rendered 2 widget previews (2 clean, 0 with errors):'),
          );
          expect(capturedIds, [
            'package:my_app/cards.dart::primaryCard',
            'package:my_app/badges.dart::statusBadge',
          ]);

          final sc = result.structuredContent!;
          expect(sc, {
            ...sc,
            'root': projectRoot.uri,
            'previewId': '*',
            'isGallery': true,
            'totalCount': 2,
            'errorCount': 0,
            'width': 375.0,
            'height': 220.0,
            'pixelRatio': 2.0,
            'brightness': 'dark',
            'textScaleFactor': 1.3,
            'hasErrors': false,
            'webPreviewUri': _defaultWebPreviewUri,
          });
          final galleryPreviews = sc['previews'] as List<Object?>;
          expect(galleryPreviews, hasLength(2));
          final firstItem = galleryPreviews.first as Map<String, Object?>;
          expect(
            firstItem['previewId'],
            'package:my_app/cards.dart::primaryCard',
          );
          expect(firstItem['group'], 'Cards');
          expect(firstItem['imageBase64'], _samplePngBase64);
          expect(firstItem, isNot(contains('imageDeferred')));
        }
        expect(syncCalls, 3);
        expect(listParamsLog, everyElement({'sync': false}));

        currentPreviews = const <Map<String, Object?>>[];
        dtdBroker.unregisterService('PreviewScaffold-gallery');
        final emptyResult = await callRenderPreview();
        expect(emptyResult.isError, isFalse);
        expect(emptyResult.structuredContent, {
          ...emptyResult.structuredContent!,
          'isGallery': true,
          'previewId': '*',
          'totalCount': 0,
          'previews': <Object?>[],
        });

        compileSuccess = false;
        final compileErrResult = await callRenderPreview(brightness: 'light');
        expect(compileErrResult.isError, isTrue);
        expect(compileErrResult.structuredContent!['previewId'], '*');
        expect(compileErrResult.structuredContent!['isGallery'], isTrue);
        expect(compileErrResult.structuredContent!['compileSuccess'], isFalse);
        expect(
          compileErrResult.structuredContent!['compileError'],
          contains('Unexpected token'),
        );
      },
    );

    test('render_widget_preview gallery mode aggregates mixed healthy, '
        'compile-error, overflow, and RPC-failing previews', () async {
      final capturedIds = <String>[];
      await startBroker(
        connect: true,
        onSyncPreviews: (_) => syncOkResponse(),
        onListPreviews: (_) => previewListResponse([
          previewItem(
            'package:my_app/a.dart::healthyPreview',
            name: 'Healthy',
            group: 'Core',
          ),
          previewItem(
            'package:my_app/b.dart::compileBrokenPreview',
            name: 'Compile Broken',
            group: 'Core',
            hasError: true,
            errorMessage: 'Preview argument must be a public constant.',
          ),
          previewItem(
            'package:my_app/c.dart::overflowPreview',
            name: 'Overflowing',
            group: 'Edge',
          ),
          previewItem(
            'package:my_app/d.dart::rpcBrokenPreview',
            name: 'RPC Broken',
            group: 'Edge',
          ),
        ]),
        onCapturePreview: (params) {
          final id = params['previewId'] as String;
          capturedIds.add(id);
          if (id.endsWith('rpcBrokenPreview')) {
            throw RpcException(101, 'Preview "$id" disappeared mid-render.');
          }
          final isOverflow = id.endsWith('overflowPreview');
          return captureOkResponse(
            previewId: id,
            name: isOverflow ? 'Overflowing' : 'Healthy',
            renderedWidth: 300.0,
            renderedHeight: 150.0,
            hasErrors: isOverflow,
            diagnostics: isOverflow
                ? [
                    {
                      'phase': 'paint',
                      'kind': 'overflow',
                      'summary': 'A RenderFlex overflowed by 24 pixels.',
                      'overflowPixels': 24.0,
                    },
                  ]
                : const [],
          );
        },
      );

      final result = await callRenderPreview(previewId: '*');
      expect(result.isError, isTrue);
      expect(capturedIds, [
        'package:my_app/a.dart::healthyPreview',
        'package:my_app/c.dart::overflowPreview',
        'package:my_app/d.dart::rpcBrokenPreview',
      ]);
      expect(
        textOf(result),
        contains('Rendered 4 widget previews (1 clean, 3 with errors):'),
      );

      final sc = result.structuredContent!;
      expect(sc, {
        ...sc,
        'isGallery': true,
        'totalCount': 4,
        'errorCount': 3,
        'hasErrors': true,
      });

      final items = (sc['previews'] as List<Object?>)
          .cast<Map<String, Object?>>();
      expect(items[0]['hasErrors'], isFalse);
      expect(items[0]['imageBase64'], _samplePngBase64);

      expect(items[1]['hasError'], isTrue);
      expect(items[1]['hasErrors'], isTrue);
      expect(
        items[1]['errorMessage'],
        'Preview argument must be a public constant.',
      );
      expect(items[1], isNot(contains('imageBase64')));

      expect(items[2]['hasErrors'], isTrue);
      expect(items[2]['imageBase64'], _samplePngBase64);
      expect((items[2]['diagnostics'] as List<Object?>).single, {
        'phase': 'paint',
        'kind': 'overflow',
        'summary': 'A RenderFlex overflowed by 24 pixels.',
        'overflowPixels': 24.0,
      });

      expect(items[3]['hasErrors'], isTrue);
      expect(items[3], isNot(contains('imageBase64')));
      final rpcDiag =
          (items[3]['diagnostics'] as List<Object?>).single
              as Map<String, Object?>;
      expect(rpcDiag['kind'], 'rpc_error');
      expect(rpcDiag['summary'], contains('RPC error (101)'));
    });

    test(
      'render_widget_preview gallery mode stops requesting PNGs once 650000 '
      'inline base64 budget is exhausted and bounds total capture duration',
      () async {
        final chunk400k = 'A' * 400_000;
        final chunk300k = 'B' * 300_000;
        final receivedIncludeImage = <String, bool?>{};

        await startBroker(
          connect: true,
          onSyncPreviews: (_) => syncOkResponse(),
          onListPreviews: (_) => previewListResponse([
            previewItem('package:my_app/p.dart::p1', name: 'P1'),
            previewItem('package:my_app/p.dart::p2', name: 'P2'),
            previewItem('package:my_app/p.dart::p3', name: 'P3'),
            previewItem('package:my_app/p.dart::p4BuildErr', name: 'P4'),
          ]),
          onCapturePreview: (params) {
            final id = params['previewId'] as String;
            final includeImg = params['includeImage'] as bool?;
            receivedIncludeImage[id] = includeImg;
            if (id.endsWith('p4BuildErr')) {
              return captureOkResponse(
                previewId: id,
                renderedWidth: 375.0,
                renderedHeight: 240.0,
                pixelRatio: 2.0,
                imageBase64: null,
                hasErrors: true,
                diagnostics: [
                  {
                    'phase': 'build',
                    'kind': 'exception',
                    'summary': 'Null check operator used on a null value',
                  },
                ],
              );
            }
            final payload = switch (id) {
              'package:my_app/p.dart::p1' => 'data:image/png;base64,$chunk400k',
              'package:my_app/p.dart::p2' => chunk300k,
              _ => 'SHOULD_NOT_BE_REQUESTED',
            };
            return captureOkResponse(
              previewId: id,
              renderedWidth: 375.0,
              renderedHeight: 240.0,
              pixelRatio: 2.0,
              imageBase64: includeImg == true ? payload : null,
            );
          },
        );

        final result = await callRenderPreview();
        expect(result.isError, isTrue);
        expect(receivedIncludeImage, {
          'package:my_app/p.dart::p1': true,
          'package:my_app/p.dart::p2': true,
          'package:my_app/p.dart::p3': false,
          'package:my_app/p.dart::p4BuildErr': false,
        });
        expect(textOf(result), contains('2 thumbnail(s) deferred to viewer'));

        final items = (result.structuredContent!['previews'] as List<Object?>)
            .cast<Map<String, Object?>>();
        expect(items[0]['imageBase64'], chunk400k);
        expect(items[0], isNot(contains('imageDeferred')));
        for (final deferred in [items[1], items[2]]) {
          expect(deferred, isNot(contains('imageBase64')));
          expect(deferred['imageDeferred'], isTrue);
          expect(deferred['renderedWidth'], 375.0);
          expect(deferred['renderedHeight'], 240.0);
        }
        expect(items[3]['hasErrors'], isTrue);
        expect(items[3], isNot(contains('imageDeferred')));
        expect(jsonEncode(result).length, lessThan(1024 * 1024));

        receivedIncludeImage.clear();
        server.galleryCaptureTimeout = Duration.zero;
        final deadlineResult = await callRenderPreview();
        expect(receivedIncludeImage, isEmpty);
        expect(deadlineResult.isError, isFalse);
        expect(
          textOf(deadlineResult),
          allOf(
            contains('0 clean, 0 with errors, 4 skipped'),
            contains(
              'not captured (gallery time budget exceeded; '
              'render individually)',
            ),
          ),
        );
        final deadlineItems =
            (deadlineResult.structuredContent!['previews'] as List<Object?>)
                .cast<Map<String, Object?>>();
        expect(deadlineItems, hasLength(4));
        expect(
          deadlineItems.every(
            (item) =>
                item['captureSkipped'] == true && item['imageDeferred'] == true,
          ),
          isTrue,
        );
      },
    );

    test(
      'fails fast with Requires Flutter >= 3.50 when active DTD widget-preview '
      'service lacks getServiceInfo or capturePreview (-32601)',
      () async {
        fileSystem.directory('$_projectPath/.widget_preview').createSync();
        final legacyDtd = await startBroker(registerSession: false);
        legacyDtd.registerServiceMethod(
          'widget-preview-legacy',
          'legacyOnlyMethod',
          (_) => <String, Object?>{'type': 'Success'},
        );
        await connectDtd(legacyDtd.uri);

        final legacyResult = await callListPreviews();
        expect(legacyResult.isError, isTrue);
        expect(textOf(legacyResult), contains('Requires Flutter >= 3.50'));
        expect(processManager.startedCommands, isEmpty);

        final partialDtd = await startBroker(
          onSyncPreviews: (_) => syncOkResponse(),
          onCapturePreview: (_) =>
              throw RpcException.methodNotFound('capturePreview'),
        );
        stubDtdList('WS URI: ${partialDtd.uri}\n');
        await legacyDtd.close();

        final captureUnsupported = await callRenderPreview(
          previewId: _cardPreviewId,
        );
        expect(captureUnsupported.isError, isTrue);
        expect(
          textOf(captureUnsupported),
          contains('Requires Flutter >= 3.50'),
        );
        expect(processManager.startedCommands, isEmpty);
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

    test('auto-recovers warm ownsProcess session on kServiceDisappeared and '
        'TimeoutException, and never kills external sessions', () async {
      final headlessDtd = await startBroker(
        previewService: 'widget-preview-warm1',
        scaffoldService: 'PreviewScaffold-warm1',
        onListPreviews: (_) => previewListResponse(),
      );

      var spawnCount = 0;
      stubHeadlessSpawn((_) {
        spawnCount++;
        return _ControllableProcess(pid: 9200 + spawnCount, exitOnKill: false)
          ..emitStdout(
            startedEventLine(
              dtdUri: headlessDtd.uri,
              appUrl: 'http://localhost:55555',
              url: null,
              projectRoot: null,
              previewService: 'widget-preview-warm$spawnCount',
              scaffoldService: 'PreviewScaffold-warm$spawnCount',
            ),
          );
      });

      expect((await callListPreviews()).isError, isNot(true));
      expect(processManager.startedCommands, hasLength(1));

      headlessDtd
        ..unregisterService('widget-preview-warm1')
        ..registerPreviewSession(
          previewService: 'widget-preview-warm2',
          scaffoldService: 'PreviewScaffold-warm2',
          projectRoot: _projectPath,
          onSyncPreviews: (_) => syncOkResponse(),
          onCapturePreview: (_) =>
              captureOkResponse(unchangedFromPrevious: false),
        );

      final recovered = await callRenderPreview(
        previewId: _cardPreviewId,
        brightness: 'dark',
      );
      expect(recovered.isError, isNot(true));
      expect(processManager.killedPids, [9201]);
      expect(processManager.startedCommands, hasLength(2));
      expect(
        recovered.structuredContent!['livePreviewUrl'],
        'http://localhost:55555/live#embed=1&previewId=package%3Amy_app%2F'
        'card.dart%3A%3AcardPreview&brightness=dark',
      );

      server.rpcTimeout = const Duration(milliseconds: 25);
      headlessDtd
        ..registerPreviewSession(
          previewService: 'widget-preview-warm2',
          scaffoldService: 'PreviewScaffold-warm2',
          onListPreviews: (_) => Future<Map<String, Object?>>.delayed(
            const Duration(milliseconds: 250),
            previewListResponse,
          ),
        )
        ..registerPreviewSession(
          previewService: 'widget-preview-warm3',
          scaffoldService: 'PreviewScaffold-warm3',
          onListPreviews: (_) =>
              previewListResponse([previewItem(_cardPreviewId, name: 'Fast')]),
        );

      expect((await callListPreviews()).isError, isNot(true));
      expect(processManager.killedPids, [9201, 9202]);
      expect(processManager.startedCommands, hasLength(3));

      await callStopPreview();
      final killedBeforeExternal = processManager.killedPids.length;
      await startBroker(
        connect: true,
        onListPreviews: (_) => Future<Map<String, Object?>>.delayed(
          const Duration(milliseconds: 250),
          previewListResponse,
        ),
      );

      final externalFailed = await callListPreviews();
      expect(externalFailed.isError, isTrue);
      expect(
        textOf(externalFailed),
        contains('Reload or restart the Widget Previewer'),
      );
      expect(processManager.killedPids, hasLength(killedBeforeExternal));
    });

    test('preserves healthy warm process when scaffold disappears transiently '
        'while previewService stays alive', () async {
      var captureAttempt = 0;
      late final _FakeDtdBroker headlessDtd;
      headlessDtd = await startBroker(
        onSyncPreviews: (_) => syncOkResponse(),
        onCapturePreview: (_) {
          if (++captureAttempt == 1) {
            throw RpcErrorCodes.buildRpcException(
              RpcErrorCodes.kServiceDisappeared,
            );
          }
          headlessDtd.unregisterService('PreviewScaffold');
          throw RpcException.methodNotFound('PreviewScaffold.capturePreview');
        },
        spawnPid: 9301,
        spawnExitOnKill: false,
      );

      final result = await callRenderPreview(previewId: _cardPreviewId);
      expect(result.isError, isTrue);
      expect(textOf(result), contains('${RpcErrorCodes.kServiceDisappeared}'));
      expect(processManager.startedCommands, hasLength(1));
      expect(processManager.killedPids, isEmpty);

      final unregisteredResult = await callRenderPreview(
        previewId: _cardPreviewId,
      );
      expect(unregisteredResult.isError, isTrue);
      expect(
        textOf(unregisteredResult),
        allOf(
          contains('${RpcErrorCodes.kMethodNotFound}'),
          isNot(contains('Requires Flutter >= 3.50')),
        ),
      );
      expect(processManager.startedCommands, hasLength(1));
      expect(processManager.killedPids, isEmpty);
    });

    test('recovers single-preview and gallery renders when warm ownsProcess '
        'session crashes mid-capture', () async {
      late final _FakeDtdBroker firstDtd;
      firstDtd = await startBroker(
        onSyncPreviews: (_) => syncOkResponse(),
        onCapturePreview: (_) async {
          await firstDtd.disconnectClients();
          return <String, Object?>{};
        },
      );
      final secondDtd = await startBroker(
        onSyncPreviews: (_) => syncOkResponse(),
        onListPreviews: (_) => previewListResponse([
          previewItem(_cardPreviewId, name: 'Recovered Card'),
        ]),
        onCapturePreview: (_) => captureOkResponse(
          name: 'Recovered Card',
          unchangedFromPrevious: false,
        ),
      );
      final thirdDtd = await startBroker(
        onSyncPreviews: (_) => syncOkResponse(),
        onListPreviews: (_) => previewListResponse([
          previewItem(_cardPreviewId, name: 'Gallery Recovered'),
        ]),
        onCapturePreview: (_) => captureOkResponse(
          name: 'Gallery Recovered',
          unchangedFromPrevious: false,
        ),
      );

      final dtds = [firstDtd, secondDtd, thirdDtd];
      var spawnCount = 0;
      stubHeadlessSpawn((_) {
        spawnCount++;
        return _ControllableProcess(
          pid: 9400 + spawnCount,
          exitOnKill: false,
        )..emitStdout(
          startedEventLine(dtdUri: dtds[spawnCount - 1].uri, projectRoot: null),
        );
      });

      final singleRecovered = await callRenderPreview(
        previewId: _cardPreviewId,
      );
      expect(singleRecovered.isError, isFalse);
      expect(processManager.killedPids, [9401]);
      expect(processManager.startedCommands, hasLength(2));

      secondDtd.registerPreviewSession(
        onSyncPreviews: (_) => syncOkResponse(),
        onListPreviews: (_) => previewListResponse([
          previewItem(_cardPreviewId, name: 'Recovered Card'),
        ]),
        onCapturePreview: (_) async {
          await secondDtd.disconnectClients();
          return <String, Object?>{};
        },
      );

      final galleryRecovered = await callRenderPreview(previewId: '*');
      expect(galleryRecovered.isError, isFalse);
      expect(processManager.killedPids, [9401, 9402]);
      expect(processManager.startedCommands, hasLength(3));
      expect(
        galleryRecovered.structuredContent!['previews'] as List<Object?>,
        hasLength(1),
      );
    });

    test(
      'viewer.html embeds optional DART_MCP_LIVE_PREVIEW_PANE and falls back '
      'to SEP-1865 ui/open-link',
      () async {
        final stockHtml =
            ((await client.readResource(
                      ReadResourceRequest(
                        uri: WidgetPreviewSupport.widgetPreviewViewerUri,
                      ),
                    )).contents.single
                    as TextResourceContents)
                .text;
        expect(stockHtml, contains('const LIVE_PANE_RPC = null;'));
        expect(stockHtml, contains('ui/open-link'));
        expect(stockHtml, contains('livePreviewUrl'));
        expect(stockHtml, isNot(contains("new URL('/live'")));

        expect(
          buildWidgetPreviewViewerHtml(livePreviewPaneRpc: _livePaneRpcConfig),
          contains(
            'const LIVE_PANE_RPC = {"uri":"pane://preview-host/live",'
            '"method":"custom.host/open-pane","params":{"paneType":"docked"}};',
          ),
        );

        expect(parseLivePreviewPaneEnv(null), isNull);
        expect(parseLivePreviewPaneEnv('   '), isNull);
        for (final invalid in ['{not-json', '{"uri":"x"}']) {
          expect(() => parseLivePreviewPaneEnv(invalid), throwsFormatException);
        }
      },
    );

    test(
      'viewer.html supports single-preview and gallery zoom controls, '
      'scrollbar-safe centering, shortcuts, and live zoom forwarding',
      () async {
        final html =
            ((await client.readResource(
                      ReadResourceRequest(
                        uri: WidgetPreviewSupport.widgetPreviewViewerUri,
                      ),
                    )).contents.single
                    as TextResourceContents)
                .text;

        expect(html, isNot(contains('\u2014')));
        for (final token in [
          'aria-label="Zoom"',
          'id="zoom-out-btn"',
          'id="zoom-reset-btn"',
          'id="zoom-in-btn"',
          'MIN_ZOOM = 0.25, MAX_ZOOM = 4.0, ZOOM_STEP = 0.25',
          '--wp-gallery-col-min',
          '--wp-gallery-thumb-max-h',
          '--wp-gallery-thumb-min-h',
          '#image-wrap { position: relative; display: inline-block; '
              'margin: auto; flex-shrink: 0;',
          '.stage-message { max-width: min(520px, 100%); '
              'margin: auto; flex-shrink: 0;',
          '{passive: false}',
        ]) {
          expect(html, contains(token));
        }
        final stageCssStart = html.indexOf('.stage {');
        final galleryModeCssStart = html.indexOf('.stage.gallery-mode {');
        expect(stageCssStart, greaterThanOrEqualTo(0));
        expect(galleryModeCssStart, greaterThan(stageCssStart));
        expect(
          html.substring(stageCssStart, galleryModeCssStart),
          allOf(
            contains('align-items: flex-start; justify-content: flex-start;'),
            isNot(contains('align-items: center')),
            isNot(contains('justify-content: center')),
          ),
        );
      },
    );

    test(
      'viewer.html executes zoom state transitions, URL forwarding, '
      'pin coordinate invariance, and gesture guards in headless Chrome',
      () async {
        final res = await _runViewerChromeTest(
          client,
          iframeWidth: 600,
          livePreviewPaneRpc: _livePaneRpcConfig,
          serverTools: false,
          '''
  const initialDisabled = [q('#zoom-out-btn').disabled, q('#zoom-reset-btn').disabled, q('#zoom-in-btn').disabled];
  const preKeyEv = new cw.KeyboardEvent('keydown', {key: '=', ctrlKey: true, bubbles: true, cancelable: true});
  cw.dispatchEvent(preKeyEv);
  const preWheelEv = new cw.WheelEvent('wheel', {deltaY: -100, ctrlKey: true, bubbles: true, cancelable: true});
  q('#stage').dispatchEvent(preWheelEv);
  const notSwallowedWhenEmpty = !preKeyEv.defaultPrevented && !preWheelEv.defaultPrevented;

  postResult({
    root: 'file:///project', previewId: 'package:app/a.dart::mobileCard', name: 'Mobile Card',
    renderedWidth: 400, renderedHeight: 600, pixelRatio: 2, brightness: 'dark',
    imageBase64: '$_samplePngBase64', hasErrors: false, diagnostics: [],
    webPreviewUri: '$_defaultWebPreviewUri',
    livePreviewUrl: '$_defaultWebPreviewUri/live#embed=1&previewId=package%3Aapp%2Fa.dart%3A%3AmobileCard&brightness=dark&dtdProxy=keepMe',
  });
  await waitForDom(() => !q('#image-wrap').hidden && q('#preview-img').complete, 'single-img');

  const fitReadout = q('#zoom-reset-btn').textContent, urlsAtFit = await captureLiveUrls();
  q('#zoom-reset-btn').click();
  const readout100 = q('#zoom-reset-btn').textContent, active100 = q('#zoom-reset-btn').classList.contains('active'), urlsAt100 = await captureLiveUrls();
  q('#zoom-in-btn').click();
  const readout125 = q('#zoom-reset-btn').textContent, urlsAt125 = await captureLiveUrls();

  for (let i = 0; i < 7; i++) q('#zoom-in-btn').click();
  const readout300 = q('#zoom-reset-btn').textContent;
  const wrap = q('#image-wrap'), stage = q('#stage'), img = q('#preview-img');
  const topLeftSafe = wrap.offsetTop >= 0 && wrap.offsetLeft >= 0 && stage.scrollHeight > stage.clientHeight && stage.scrollWidth > stage.clientWidth;

  const r300 = img.getBoundingClientRect();
  img.dispatchEvent(new cw.MouseEvent('click', {bubbles: true, clientX: r300.left + r300.width * 0.5, clientY: r300.top + r300.height * 0.5}));
  const pinAt300 = qa('#pin-chips .pin-chip > span').map((el) => el.textContent);

  for (let i = 0; i < 10; i++) q('#zoom-out-btn').click();
  const readout50 = q('#zoom-reset-btn').textContent;
  const markerLeftAt50 = q('.selection-point').style.left, markerTopAt50 = q('.selection-point').style.top;
  const r50 = img.getBoundingClientRect();
  img.dispatchEvent(new cw.MouseEvent('click', {bubbles: true, clientX: r50.left + r50.width * 0.5, clientY: r50.top + r50.height * 0.5}));
  const pinAt50 = qa('#pin-chips .pin-chip > span').map((el) => el.textContent);

  stage.dispatchEvent(new cw.WheelEvent('wheel', {deltaY: -12, ctrlKey: true, bubbles: true, cancelable: true}));
  const afterSmallPinch = q('#zoom-reset-btn').textContent;
  stage.dispatchEvent(new cw.WheelEvent('wheel', {deltaY: 5, ctrlKey: true, bubbles: true, cancelable: true}));
  for (let i = 0; i < 3; i++) stage.dispatchEvent(new cw.WheelEvent('wheel', {deltaY: -15, ctrlKey: true, bubbles: true, cancelable: true}));
  const afterAccumPinch = q('#zoom-reset-btn').textContent;

  for (let i = 0; i < 20; i++) q('#zoom-in-btn').click();
  const maxState = [q('#zoom-reset-btn').textContent, q('#zoom-in-btn').disabled];
  for (let i = 0; i < 20; i++) q('#zoom-out-btn').click();
  const minState = [q('#zoom-reset-btn').textContent, q('#zoom-out-btn').disabled];

  postResult({
    root: 'file:///project', previewId: '*', isGallery: true, totalCount: 2, errorCount: 0,
    previews: [
      {id: 'package:app/a.dart::p1', previewId: 'package:app/a.dart::p1', name: 'P1', group: 'Core', renderedWidth: 320, renderedHeight: 180, imageBase64: '$_samplePngBase64', hasErrors: false},
      {id: 'package:app/a.dart::p2', previewId: 'package:app/a.dart::p2', name: 'P2', group: 'Core', renderedWidth: 200, renderedHeight: 120, imageBase64: '$_samplePngBase64', hasErrors: false},
    ],
    webPreviewUri: '$_defaultWebPreviewUri',
  });
  await waitForDom(() => qa('.gallery-card').length === 2, 'gallery-cards');
  const cardBefore = q('.gallery-card');
  cw.dispatchEvent(new cw.KeyboardEvent('keydown', {key: '0', bubbles: true, cancelable: true}));
  const gallery100 = [q('#zoom-reset-btn').textContent, q('#zoom-reset-btn').classList.contains('active'), q('#gallery-root').style.getPropertyValue('--wp-gallery-col-min')];
  const galleryUrlsAt100 = await captureLiveUrls();

  cw.dispatchEvent(new cw.KeyboardEvent('keydown', {key: '=', ctrlKey: true, bubbles: true, cancelable: true}));
  const gallery125 = [
    q('#zoom-reset-btn').textContent, q('#zoom-reset-btn').classList.contains('active'),
    q('#gallery-root').style.getPropertyValue('--wp-gallery-col-min'),
    q('#gallery-root').style.getPropertyValue('--wp-gallery-thumb-max-h'),
    q('.gallery-card') === cardBefore,
  ];
  q('#width-input').dispatchEvent(new cw.KeyboardEvent('keydown', {key: '0', bubbles: true, cancelable: true}));
  payload = {
    ok: true, initialDisabled, notSwallowedWhenEmpty, fitReadout, urlsAtFit,
    readout100, active100, urlsAt100, readout125, urlsAt125,
    readout300, topLeftSafe, pinAt300, readout50, markerLeftAt50, markerTopAt50, pinAt50,
    afterSmallPinch, afterAccumPinch, maxState, minState,
    gallery100, galleryUrlsAt100, gallery125, afterInputZero: q('#zoom-reset-btn').textContent,
  };
''',
        );
        if (res == null) return;
        for (final key in ['urlsAtFit', 'urlsAt100', 'galleryUrlsAt100']) {
          final urls = (res[key] as Map<Object?, Object?>)
              .cast<String, Object?>();
          expect(urls['paneUri'] as String, isNot(contains('zoom=')));
          expect(urls['liveUrl'] as String, isNot(contains('zoom=')));
        }
        expect(
          (res['urlsAtFit'] as Map<Object?, Object?>)['liveUrl'] as String,
          contains('dtdProxy=keepMe'),
        );
        final urlsAt125 = (res['urlsAt125'] as Map<Object?, Object?>)
            .cast<String, Object?>();
        expect(urlsAt125['paneUri'] as String, contains('&zoom=1.25'));
        expect(
          urlsAt125['liveUrl'] as String,
          allOf(contains('&zoom=1.25'), contains('dtdProxy=keepMe')),
        );
        expect(res, {
          ...res,
          'initialDisabled': [true, true, true],
          'notSwallowedWhenEmpty': true,
          'fitReadout': 'Fit',
          'readout100': '100%',
          'active100': true,
          'readout125': '125%',
          'readout300': '300%',
          'topLeftSafe': true,
          'pinAt300': ['#1 (200, 300)'],
          'readout50': '50%',
          'markerLeftAt50': '50%',
          'markerTopAt50': '50%',
          'pinAt50': ['#1 (200, 300)', '#2 (200, 300)'],
          'afterSmallPinch': '50%',
          'afterAccumPinch': '75%',
          'maxState': ['400%', true],
          'minState': ['25%', true],
          'gallery100': ['100%', false, 'min(100%, 210px)'],
          'gallery125': ['125%', true, 'min(100%, 263px)', '231px', true],
          'afterInputZero': '125%',
        });
      },
    );

    test('normalizes livePreviewUrl with /live for root, subpath, and '
        'idempotent /live webPreviewUri values', () async {
      var currentWebPreviewUri = 'http://localhost:36967';
      final dtdBroker = await startBroker(
        connect: true,
        registerSession: false,
      );
      dtdBroker.registerPreviewSession(
        webPreviewUriGetter: () => currentWebPreviewUri,
        onSyncPreviews: (_) => syncOkResponse(),
        onCapturePreview: (_) => captureOkResponse(),
      );

      for (final (webPreviewUri, expectedBase) in [
        ('http://localhost:36967', 'http://localhost:36967/live'),
        ('http://localhost:36967/', 'http://localhost:36967/live'),
        ('http://localhost:36967/subapp', 'http://localhost:36967/subapp/live'),
        (
          'http://localhost:36967/subapp/?foo=1#ignored',
          'http://localhost:36967/subapp/live',
        ),
        ('http://localhost:36967/live', 'http://localhost:36967/live'),
        ('http://localhost:36967/live/', 'http://localhost:36967/live/'),
      ]) {
        currentWebPreviewUri = webPreviewUri;
        final result = await callRenderPreview(previewId: _cardPreviewId);
        expect(result.isError, isFalse, reason: webPreviewUri);
        expect(
          result.structuredContent!['livePreviewUrl'],
          '$expectedBase#embed=1&previewId='
          'package%3Amy_app%2Fcard.dart%3A%3AcardPreview',
          reason: webPreviewUri,
        );
      }
    });

    test(
      'save_widget_preview_selection registers app-only visibility and '
      'exposes JSON + PNG blobs on widget-preview://selection/latest',
      () async {
        final saveTool = (await client.listTools(ListToolsRequest())).tools
            .singleWhere(
              (t) => t.name == ToolNames.saveWidgetPreviewSelection.name,
            );
        expect((saveTool as Map<String, Object?>)['_meta'], {
          'ui': {
            'visibility': ['app'],
          },
        });

        final selectionResource =
            (await client.listResources(
              ListResourcesRequest(),
            )).resources.singleWhere(
              (r) => r.uri == WidgetPreviewSupport.widgetPreviewSelectionUri,
            );
        expect(selectionResource.uri, 'widget-preview://selection/latest');
        expect(selectionResource.mimeType, 'application/json');

        final (initialRead, initialJson) = await readSelectionSnapshot();
        expect(initialRead.contents, hasLength(1));
        expect(initialJson['count'], 0);
        expect(initialJson['selections'], isEmpty);

        final firstSave = await callSaveSelection({
          ParameterNames.projectRoot: projectRoot.uri,
          ParameterNames.selections: [
            {
              'id': 'sel-1',
              'index': 1,
              'kind': 'region',
              'previewId': _cardPreviewId,
              'previewName': 'Card',
              'x': 20,
              'y': 10,
              'width': 180,
              'height': 64,
              'previewWidth': 320,
              'previewHeight': 240,
              'brightness': 'dark',
              'textScale': 1.3,
              'zoom': 2.0,
              'croppedImageBase64': _samplePngBase64,
            },
            {
              'id': 'sel-2',
              'index': 2,
              'kind': 'point',
              'previewId': _cardPreviewId,
              'x': 42,
              'y': 18,
            },
            {
              'id': 'sel-3',
              'index': 3,
              'kind': 'region',
              'previewId': 'package:my_app/other.dart::otherPreview',
              'x': 5,
              'y': 6,
              'width': 30,
              'height': 20,
              'brightness': 'default',
            },
          ],
        });
        expect(firstSave.isError, isNot(true));
        expect(firstSave.structuredContent!['count'], 3);
        expect(firstSave.structuredContent!['cropCount'], 1);

        final (savedRead, decoded) = await readSelectionSnapshot();
        expect(savedRead.contents, hasLength(2));
        final textPart = savedRead.contents[0] as TextResourceContents;
        expect(textPart.uri, 'widget-preview://selection/latest');
        expect(textPart.mimeType, 'application/json');
        expect(decoded['count'], 3);
        expect(decoded['updatedAt'], isA<String>());
        expect(decoded['projectRoot'], _projectPath);

        final savedSelections = (decoded['selections'] as List<Object?>)
            .cast<Map<String, Object?>>();
        expect(savedSelections, hasLength(3));
        expect(savedSelections[0].containsKey('croppedImageBase64'), isFalse);
        expect(savedSelections[0], {
          ...savedSelections[0],
          'x': 20,
          'y': 10,
          'width': 180,
          'height': 64,
          'hasCrop': true,
          'cropUri': 'widget-preview://selection/latest#crop-1',
        });
        expect(savedSelections[1], {
          ...savedSelections[1],
          'kind': 'point',
          'x': 42,
          'y': 18,
        });
        expect(savedSelections[2].containsKey('cropUri'), isFalse);

        final blobPart = savedRead.contents[1] as BlobResourceContents;
        expect(blobPart.uri, 'widget-preview://selection/latest#crop-1');
        expect(blobPart.mimeType, 'image/png');
        expect(blobPart.blob, _samplePngBase64);
      },
    );

    test('save_widget_preview_selection isolates multi-project snapshots '
        'and validates malformed or oversized inputs', () async {
      final otherRoot = testHarness.rootForPath(_otherProjectPath);
      testHarness.mcpClient.addRoot(otherRoot);

      String singlePreviewId(Map<String, Object?> snapshot) =>
          ((snapshot['selections'] as List<Object?>).single
                  as Map<String, Object?>)['previewId']
              as String;

      Future<CallToolResult> saveOne(
        Map<String, Object?> item, {
        String? root,
      }) => callSaveSelection({
        ParameterNames.projectRoot: ?root,
        ParameterNames.selections: [item],
      });

      expect(
        (await saveOne({
          'kind': 'point',
          'previewId': 'package:my_app/local.dart::localPin',
          'x': 4,
          'y': 8,
        })).isError,
        isNot(true),
      );

      final (_, unscopedJson) = await readSelectionSnapshot();
      expect(unscopedJson['projectRoot'], isNull);
      expect(
        singlePreviewId(unscopedJson),
        'package:my_app/local.dart::localPin',
      );

      expect(
        (await saveOne({
          'kind': 'region',
          'previewId': 'package:my_app/scoped.dart::scopedPin',
          'x': 15,
          'y': 25,
          'width': 40,
          'height': 30,
          'croppedImageBase64': _samplePngBase64,
        }, root: projectRoot.uri)).isError,
        isNot(true),
      );

      final (scopedRead, scopedJson) = await readSelectionSnapshot();
      expect(scopedRead.contents, hasLength(2));
      expect(scopedJson['projectRoot'], _projectPath);
      expect(
        singlePreviewId(scopedJson),
        'package:my_app/scoped.dart::scopedPin',
      );

      expect(
        (await saveOne({
          'kind': 'point',
          'previewId': 'package:other/b.dart::pinB',
          'x': 2,
          'y': 3,
        }, root: otherRoot.uri)).isError,
        isNot(true),
      );

      testHarness.mcpClient.removeRoot(otherRoot);
      final (projectAReadAfterB, projectAJsonAfterB) =
          await readSelectionSnapshot();
      expect(projectAReadAfterB.contents, hasLength(2));
      expect(projectAJsonAfterB['projectRoot'], _projectPath);
      expect(
        singlePreviewId(projectAJsonAfterB),
        'package:my_app/scoped.dart::scopedPin',
      );
      testHarness.mcpClient.addRoot(otherRoot);

      final oversizedPngBase64 = base64Encode(
        Uint8List((4 * 1024 * 1024) + 16)..setRange(0, 8, _pngSignature),
      );
      Map<String, Object?> badRegion(String crop) => {
        'kind': 'region',
        'x': 0,
        'y': 0,
        'width': 10,
        'height': 10,
        'croppedImageBase64': crop,
      };

      for (final badArgs in <Map<String, Object?>>[
        {
          ParameterNames.projectRoot: 'file:///unapproved_outside_root',
          ParameterNames.selections: const <Map<String, Object?>>[],
        },
        {ParameterNames.selections: 'not-a-list'},
        {
          ParameterNames.projectRoot: 123,
          ParameterNames.selections: const <Object?>[],
        },
        {
          ParameterNames.selections: const <Object?>['not-a-map'],
        },
        for (final badItem in <Map<String, Object?>>[
          {'x': '5', 'y': 10},
          {'x': 5, 'y': 10, 'zoom': '200%'},
          {'kind': 'polygon', 'x': 5, 'y': 10},
          {'x': 5, 'y': 10, 'croppedImageBase64': 999},
          badRegion('not-valid-png-bytes'),
          {
            'kind': 'point',
            'x': 5,
            'y': 10,
            'croppedImageBase64': _samplePngBase64,
          },
          {'kind': 'point', 'x': 5, 'y': 10, 'brightness': 'neon'},
          {'kind': 'point', 'x': 5, 'y': 10, 'zoom': 0},
          badRegion(oversizedPngBase64),
        ])
          {
            ParameterNames.selections: [badItem],
          },
      ]) {
        expect((await callSaveSelection(badArgs)).isError, isTrue);
      }
    });

    test('viewer.html executes multi-region selection at 2x zoom, canvas PNG '
        'cropping, gallery Select mode, and zero-machine-prose ui/message in '
        'headless Chrome', () async {
      final res = await _runViewerChromeTest(
        client,
        livePreviewPaneRpc: _livePaneRpcConfig,
        '''
  const readPngDims = (b64) => {
    const bin = atob(b64);
    if (bin.length < 24 || bin.charCodeAt(0) !== 0x89 || bin.substring(1, 4) !== 'PNG') throw new Error('Invalid PNG');
    return [
      ((bin.charCodeAt(16) << 24) >>> 0) + (bin.charCodeAt(17) << 16) + (bin.charCodeAt(18) << 8) + bin.charCodeAt(19),
      ((bin.charCodeAt(20) << 24) >>> 0) + (bin.charCodeAt(21) << 16) + (bin.charCodeAt(22) << 8) + bin.charCodeAt(23),
    ];
  };
  const png400x200 = makePng(400, 200);
  postResult({
    root: 'file:///project', previewId: 'package:app/card.dart::heroCard', name: 'Hero Card',
    renderedWidth: 200, renderedHeight: 100, pixelRatio: 2, brightness: 'dark', textScaleFactor: 1.3,
    imageBase64: png400x200, hasErrors: true,
    diagnostics: [{phase: 'paint', kind: 'overflow', summary: 'Right overflowed by 12 pixels'}],
    webPreviewUri: '$_defaultWebPreviewUri',
    livePreviewUrl: '$_defaultWebPreviewUri/live#embed=1&previewId=package%3Aapp%2Fcard.dart%3A%3AheroCard&dtdProxy=keepMe',
  });
  await waitForDom(() => q('#preview-img').complete && q('#preview-img').naturalWidth === 400, 'single-img');

  q('#zoom-reset-btn').click();
  for (let i = 0; i < 4; i++) q('#zoom-in-btn').click();
  const zoomReadout = q('#zoom-reset-btn').textContent;

  const stageCanvas = q('#stage-canvas'), imgRect = q('#preview-img').getBoundingClientRect();
  const marqueeShown = dragOn(stageCanvas, imgRect.left + imgRect.width * 0.1, imgRect.top + imgRect.height * 0.1, imgRect.left + imgRect.width * 0.5, imgRect.top + imgRect.height * 0.6, {checkMarquee: q('#marquee-box')});
  dragOn(stageCanvas, imgRect.left + imgRect.width * 0.6, imgRect.top + imgRect.height * 0.2, imgRect.left + imgRect.width * 0.9, imgRect.top + imgRect.height * 0.8);
  dragOn(stageCanvas, imgRect.left + imgRect.width * 0.25, imgRect.top + imgRect.height * 0.5, imgRect.left + imgRect.width * 0.25 + 1, imgRect.top + imgRect.height * 0.5 + 1);

  const chipsBeforeDelete = qa('#pin-chips .pin-chip > span').map((s) => s.textContent);
  qa('#selection-layer .selection-remove-btn')[1].click();
  const chipsAfterDelete = qa('#pin-chips .pin-chip > span').map((s) => s.textContent);

  q('#zoom-reset-btn').click();
  const firstBox = q('#selection-layer .selection-box');
  const boxAtFit = [firstBox.style.left, firstBox.style.top, firstBox.style.width, firstBox.style.height];

  const emptyPinBarState = {
    pinBarHidden: q('#pin-bar').hidden, attachDisabledWhenEmpty: q('#attach-btn').disabled,
    askDisabledWhenEmpty: q('#ask-btn').disabled, placeholder: q('#pin-note').placeholder,
  };
  q('#pin-note').value = '   ';
  q('#pin-note').dispatchEvent(new cw.Event('input', {bubbles: true}));
  const askDisabledWhenWhitespace = q('#ask-btn').disabled;
  const msgCountBeforeEmptyEnter = window.sentMessages.filter((m) => m.method === 'ui/message').length;
  q('#pin-note').dispatchEvent(new cw.KeyboardEvent('keydown', {key: 'Enter', bubbles: true, cancelable: true}));
  await yieldMacro();
  const emptyEnterBlocked = window.sentMessages.filter((m) => m.method === 'ui/message').length === msgCountBeforeEmptyEnter;

  q('#pin-note').value = '';
  q('#pin-note').dispatchEvent(new cw.Event('input', {bubbles: true}));
  const beforeAttachIdx = window.sentMessages.length;
  q('#attach-btn').click();
  await waitForDom(() => sentAfter(beforeAttachIdx).some((m) => m.method === 'ui/update-model-context') && q('#status-text').textContent.includes('Attached'), 'attach-done');
  const attachMessages = sentAfter(beforeAttachIdx);
  const attachSaveCall = attachMessages.find((m) => m.method === 'tools/call' && m.params?.name === 'save_widget_preview_selection');
  const attachCtxCall = attachMessages.find((m) => m.method === 'ui/update-model-context');
  const attachStatus = q('#status-text').textContent;
  const {croppedImageBase64: crop1, ...sel1Meta} = attachSaveCall.params.arguments.selections[0];
  const s2 = attachSaveCall.params.arguments.selections[1];
  const crop1Dims = readPngDims(crop1);

  const beforeClearIdx = window.sentMessages.length;
  q('#pin-clear').click();
  await waitForDom(() => sentAfter(beforeClearIdx).some((m) => m.method === 'ui/update-model-context'), 'clear-ctx');
  const clearMessages = sentAfter(beforeClearIdx);
  const clearSaveArgs = clearMessages.find((m) => m.method === 'tools/call' && m.params?.name === 'save_widget_preview_selection')?.params?.arguments;
  const clearCtxContent = clearMessages.find((m) => m.method === 'ui/update-model-context')?.params?.content;
  const pinBarHiddenAfterClear = q('#pin-bar').hidden;

  postResult({
    root: 'file:///project', previewId: '*', isGallery: true, totalCount: 2, errorCount: 0,
    previews: [
      {id: 'package:app/a.dart::cardA', previewId: 'package:app/a.dart::cardA', name: 'Card A', group: 'Cards', renderedWidth: 220, renderedHeight: 110, pixelRatio: 5, imageBase64: makePng(1100, 550), hasErrors: false, diagnostics: []},
      {id: 'package:app/b.dart::cardB', previewId: 'package:app/b.dart::cardB', name: 'Card B', group: 'Cards', renderedWidth: 200, renderedHeight: 100, pixelRatio: 2, imageBase64: png400x200, hasErrors: false, diagnostics: []},
    ],
    webPreviewUri: '$_defaultWebPreviewUri',
    livePreviewUrl: '$_defaultWebPreviewUri/live#embed=1&previewId=*&dtdProxy=keepMe',
  });
  await waitForDom(() => qa('.gallery-thumb-img').length === 2 && qa('.gallery-thumb-img').every((im) => im.complete && im.naturalWidth > 0), 'gallery-imgs');

  q('#select-mode-btn').click();
  q('#zoom-in-btn').click();
  const selectModeAriaOn = q('#select-mode-btn').getAttribute('aria-pressed');
  forcePaneError = true;
  const beforeLiveIdx = window.sentMessages.length;
  q('#live-btn').click();
  await waitForDom(() => sentAfter(beforeLiveIdx).some((m) => m.method === 'ui/open-link'), 'live-open');
  const liveMsgs = sentAfter(beforeLiveIdx);
  const livePaneParams = liveMsgs.find((m) => m.method === 'custom.host/open-pane')?.params;
  const liveOpenUrl = liveMsgs.find((m) => m.method === 'ui/open-link')?.params?.url;

  const thumbWraps = qa('.gallery-thumb-wrap');
  const cardAImg = thumbWraps[0].querySelector('img').getBoundingClientRect();
  dragOn(thumbWraps[0], cardAImg.left, cardAImg.top, cardAImg.right, cardAImg.bottom);
  const stillInGalleryAfterSelectModeDrag = !q('#gallery-root').hidden;

  cw.dispatchEvent(new cw.KeyboardEvent('keydown', {key: 'Escape', bubbles: true, cancelable: true}));
  const selectModeAriaAfterEsc = q('#select-mode-btn').getAttribute('aria-pressed');
  const countAfterFirstEsc = qa('#pin-chips .pin-chip').length;

  const cardBImg = thumbWraps[1].querySelector('img').getBoundingClientRect();
  dragOn(thumbWraps[1], cardBImg.left + cardBImg.width * 0.2, cardBImg.top + cardBImg.height * 0.2, cardBImg.left + cardBImg.width * 0.7, cardBImg.top + cardBImg.height * 0.7, {shiftKey: true});
  const stillInGalleryAfterShiftDrag = !q('#gallery-root').hidden;
  const multiCardChips = qa('#pin-chips .pin-chip > span').map((s) => s.textContent);

  q('#pin-note').value = 'Increase card border radius';
  q('#pin-note').dispatchEvent(new cw.Event('input', {bubbles: true}));
  const askEnabledWithNote = !q('#ask-btn').disabled;

  const beforeSendIdx = window.sentMessages.length;
  q('#ask-btn').click();
  await waitForDom(() => sentAfter(beforeSendIdx).some((m) => m.method === 'ui/message') && q('#pin-bar').hidden, 'send-complete');
  const sendMessages = sentAfter(beforeSendIdx);
  const sendMethodOrder = sendMessages.filter((m) => m.method && m.method !== 'ui/notifications/size-changed').map((m) => m.method);
  const sendSaveCall = sendMessages.find((m) => m.method === 'tools/call' && m.params?.name === 'save_widget_preview_selection');
  const sendCtxCall = sendMessages.find((m) => m.method === 'ui/update-model-context');
  const sendMsgCall = sendMessages.find((m) => m.method === 'ui/message');
  const cappedCropDims = readPngDims(sendSaveCall.params.arguments.selections[0].croppedImageBase64);

  payload = {
    ok: true, zoomReadout, marqueeShown, chipsBeforeDelete, chipsAfterDelete, boxAtFit,
    emptyPinBarState, askDisabledWhenWhitespace, emptyEnterBlocked, attachStatus,
    savedSel1: {...sel1Meta, hasCrop: Boolean(crop1)},
    savedSel2: {id: s2.id, index: s2.index, kind: s2.kind, x: s2.x, y: s2.y, width: s2.width, height: s2.height},
    crop1Dims, attachCtxBlocks: attachCtxCall?.params?.content,
    clearSaveCount: clearSaveArgs?.selections?.length, clearCtxContent, pinBarHiddenAfterClear,
    selectModeAriaOn, livePaneParams, liveOpenUrl,
    stillInGalleryAfterSelectModeDrag, selectModeAriaAfterEsc, countAfterFirstEsc,
    stillInGalleryAfterShiftDrag, multiCardChips, askEnabledWithNote,
    sendMethodOrder, sendCtxBlocks: sendCtxCall?.params?.content,
    sendMsgParams: sendMsgCall?.params, cappedCropDims,
    postSendBarHidden: q('#pin-bar').hidden, postSendNoteValue: q('#pin-note').value,
  };
''',
      );
      if (res == null) return;
      expect(res, {
        ...res,
        'zoomReadout': '200%',
        'marqueeShown': true,
        'chipsBeforeDelete': ['#1 80x50', '#2 60x60', '#3 (50, 50)'],
        'chipsAfterDelete': ['#1 80x50', '#2 (50, 50)'],
        'boxAtFit': ['10%', '10%', '40%', '50%'],
        'emptyPinBarState': {
          'pinBarHidden': false,
          'attachDisabledWhenEmpty': false,
          'askDisabledWhenEmpty': true,
          'placeholder': 'Describe change for selected regions...',
        },
        'askDisabledWhenWhitespace': true,
        'emptyEnterBlocked': true,
        'attachStatus': 'Attached #1..#2 to chat',
        'savedSel1': {
          'id': 'sel-1',
          'index': 1,
          'kind': 'region',
          'previewId': 'package:app/card.dart::heroCard',
          'previewName': 'Hero Card',
          'x': 20,
          'y': 10,
          'width': 80,
          'height': 50,
          'previewWidth': 200,
          'previewHeight': 100,
          'brightness': 'dark',
          'textScale': 1.3,
          'zoom': 2,
          'hasCrop': true,
        },
        'savedSel2': {
          'id': 'sel-2',
          'index': 2,
          'kind': 'point',
          'x': 50,
          'y': 50,
          'width': 0,
          'height': 0,
        },
        'crop1Dims': [160, 100],
        'clearSaveCount': 0,
        'clearCtxContent': <Object?>[],
        'pinBarHiddenAfterClear': true,
        'selectModeAriaOn': 'true',
        'stillInGalleryAfterSelectModeDrag': true,
        'selectModeAriaAfterEsc': 'false',
        'countAfterFirstEsc': 1,
        'stillInGalleryAfterShiftDrag': true,
        'askEnabledWithNote': true,
        'sendMethodOrder': [
          'tools/call',
          'ui/update-model-context',
          'ui/message',
        ],
        'sendMsgParams': {
          'role': 'user',
          'content': [
            {'type': 'text', 'text': 'Increase card border radius'},
          ],
        },
        'postSendBarHidden': true,
        'postSendNoteValue': '',
      });

      final attachCtxBlocks = (res['attachCtxBlocks'] as List<Object?>)
          .cast<Map<String, Object?>>();
      expect(attachCtxBlocks, hasLength(2));
      expect(
        attachCtxBlocks[0]['text'] as String,
        allOf(
          contains('#1 [region] package:app/card.dart::heroCard'),
          contains('region {x: 20, y: 10, width: 80, height: 50}'),
          contains('Right overflowed by 12 pixels'),
          contains('#2 [point] package:app/card.dart::heroCard'),
        ),
      );
      expect(attachCtxBlocks[1], {
        'type': 'resource_link',
        'uri': 'widget-preview://selection/latest',
        'name': 'Widget Preview Selection Crops',
        'description':
            'Cropped PNG images and coordinates for selected widget preview '
            'regions',
        'mimeType': 'application/json',
      });

      final livePaneParams = (res['livePaneParams'] as Map<Object?, Object?>)
          .cast<String, Object?>();
      expect(livePaneParams['paneType'], 'docked');
      expect(
        livePaneParams['uri'] as String,
        allOf(
          startsWith('pane://preview-host/live?'),
          contains('zoom=1.25'),
          contains('select=1'),
        ),
      );
      expect(
        res['liveOpenUrl'] as String,
        allOf(
          contains('zoom=1.25'),
          contains('select=1'),
          contains('dtdProxy=keepMe'),
        ),
      );
      expect((res['multiCardChips'] as List<Object?>).cast<String>(), [
        startsWith('Card A #1 '),
        'Card B #2 100x50',
      ]);

      final sendCtxBlocks = (res['sendCtxBlocks'] as List<Object?>)
          .cast<Map<String, Object?>>();
      expect(sendCtxBlocks, hasLength(2));
      expect(
        sendCtxBlocks[0]['text'] as String,
        allOf(
          contains('package:app/a.dart::cardA'),
          contains('package:app/b.dart::cardB'),
          contains('region {x: 40, y: 20, width: 100, height: 50}'),
        ),
      );
      expect(sendCtxBlocks[1]['uri'], 'widget-preview://selection/latest');

      final cappedCropDims = (res['cappedCropDims'] as List<Object?>)
          .cast<int>();
      expect(cappedCropDims[0], 1024);
      expect(cappedCropDims[1], lessThanOrEqualTo(1024));
    });

    test('viewer.html cancels stale rerender on tool-cancelled, responds to '
        'resource-teardown, and sanitizes non-http status URLs in headless '
        'Chrome', () async {
      final res = await _runViewerChromeTest(client, '''
  postResult({
    root: 'file:///project', previewId: 'package:app/a.dart::p1', name: 'P1',
    renderedWidth: 200, renderedHeight: 100, pixelRatio: 1,
    imageBase64: '$_samplePngBase64', webPreviewUri: 'javascript:alert(1)',
    hasErrors: false, diagnostics: [],
  });
  await waitForDom(() => !q('#image-wrap').hidden && q('#preview-img').complete, 'single-img');

  q('#live-btn').click();
  await waitForDom(() => q('#status-text').textContent.includes('javascript:alert(1)'), 'unsafe-url-status');
  const hasAnchorForJsUrl = q('#status-text a') !== null;

  q('#sync-btn').click();
  await waitForDom(() => pendingRenderResolvers.length === 1, 'sync-in-flight');
  cw.postMessage({jsonrpc: '2.0', method: 'ui/notifications/tool-cancelled', params: {reason: 'user stopped'}}, '*');
  await waitForDom(() => q('#status-text').textContent === 'Preview cancelled: user stopped', 'cancelled-status');
  pendingRenderResolvers.shift()();
  for (let i = 0; i < 5; i++) await yieldMacro();
  const statusAfterStaleResolve = q('#status-text').textContent;

  const teardownPromise = new Promise((resolve) => {
    const handler = (ev) => {
      if (ev.data?.id === 9999) {
        window.removeEventListener('message', handler);
        resolve(ev.data.result);
      }
    };
    window.addEventListener('message', handler);
  });
  cw.postMessage({jsonrpc: '2.0', id: 9999, method: 'ui/resource-teardown', params: {}}, '*');
  payload = {ok: true, hasAnchorForJsUrl, statusAfterStaleResolve, teardownResult: await teardownPromise};
''');
      if (res == null) return;
      expect(res['hasAnchorForJsUrl'], isFalse);
      expect(res['statusAfterStaleResolve'], 'Preview cancelled: user stopped');
      expect(res['teardownResult'], <String, Object?>{});
    });

    test('viewer.html resets imageDecodePending on 0-inline gallery and '
        'cancels lazy fetch on cached card click in headless Chrome', () async {
      final res = await _runViewerChromeTest(client, '''
  postResult({
    root: 'file:///project', previewId: 'package:app/a.dart::p1', name: 'P1',
    renderedWidth: 120, renderedHeight: 120, pixelRatio: 1,
    imageBase64: '$_samplePngBase64', hasErrors: false, diagnostics: [],
  });
  const sizeCountBeforeZeroInline = window.sentMessages.filter((m) => m.method === 'ui/notifications/size-changed').length;
  postResult({
    root: 'file:///project', previewId: '*', isGallery: true, totalCount: 8, errorCount: 0,
    previews: Array.from({length: 8}, (_, i) => ({
      id: 'package:app/deferred.dart::d' + (i + 1), previewId: 'package:app/deferred.dart::d' + (i + 1),
      name: 'D' + (i + 1), group: 'G', renderedWidth: 100, renderedHeight: 100,
      imageDeferred: true, hasErrors: false, diagnostics: [],
    })),
  });
  await waitForDom(() => !q('#gallery-root').hidden && qa('.gallery-thumb-note').length === 8, 'zero-inline-gallery');
  await waitForDom(() => window.sentMessages.filter((m) => m.method === 'ui/notifications/size-changed').length > sizeCountBeforeZeroInline, 'zero-inline-size-changed');
  const sizeCountAfterZeroInline = window.sentMessages.filter((m) => m.method === 'ui/notifications/size-changed').length;

  lazyFetchCalls.length = 0;
  pendingRenderResolvers.length = 0;
  postResult({
    root: 'file:///project', previewId: '*', isGallery: true, totalCount: 3, errorCount: 0,
    previews: [
      {id: 'package:app/cached.dart::c1', previewId: 'package:app/cached.dart::c1', name: 'Cached', group: 'G', renderedWidth: 150, renderedHeight: 150, imageBase64: '$_samplePngBase64', hasErrors: false, diagnostics: []},
      {id: 'package:app/deferred.dart::d1', previewId: 'package:app/deferred.dart::d1', name: 'D1', group: 'G', renderedWidth: 100, renderedHeight: 100, imageDeferred: true, hasErrors: false, diagnostics: []},
      {id: 'package:app/deferred.dart::d2', previewId: 'package:app/deferred.dart::d2', name: 'D2', group: 'G', renderedWidth: 100, renderedHeight: 100, imageDeferred: true, hasErrors: false, diagnostics: []},
    ],
  });
  await waitForDom(() => lazyFetchCalls.length === 1, 'first-lazy-fetch');
  qa('.gallery-card')[0].click();
  await waitForDom(() => !q('#image-wrap').hidden, 'cached-card-focused');
  pendingRenderResolvers.shift()();
  for (let i = 0; i < 10; i++) await yieldMacro();

  payload = {ok: true, sizeCountBeforeZeroInline, sizeCountAfterZeroInline, lazyCallsAfterCachedClick: [...lazyFetchCalls]};
''');
      if (res == null) return;
      expect(
        res['sizeCountAfterZeroInline'] as int,
        greaterThan(res['sizeCountBeforeZeroInline'] as int),
      );
      expect(res['lazyCallsAfterCachedClick'], [
        'package:app/deferred.dart::d1',
      ]);
    });

    test('viewer.html enforces 32-selection cap, surfaces save failures, and '
        'uses previewImg width for stepZoom in headless Chrome', () async {
      final res = await _runViewerChromeTest(client, '''
  postResult({
    root: 'file:///project', previewId: 'package:app/a.dart::p1', name: 'P1',
    renderedWidth: 20, renderedHeight: 20, pixelRatio: 1,
    imageBase64: makePng(20, 20), hasErrors: false, diagnostics: [],
  });
  await waitForDom(() => !q('#image-wrap').hidden && q('#preview-img').complete && q('#preview-img').getBoundingClientRect().width >= 18, 'narrow-img');
  q('#zoom-out-btn').click();
  const zoomOutFromNarrow = q('#zoom-reset-btn').textContent;

  const stageCanvas = q('#stage-canvas'), rect = q('#preview-img').getBoundingClientRect();
  for (let i = 0; i < 33; i++) {
    stageCanvas.dispatchEvent(new cw.MouseEvent('click', {
      bubbles: true, cancelable: true,
      clientX: rect.left + 1 + (i % 18), clientY: rect.top + 1 + Math.floor(i / 18),
    }));
  }
  const chipCountAtCap = qa('#pin-chips .pin-chip').length, capStatus = q('#status-text').textContent;

  failSaveSelection = true;
  q('#attach-btn').click();
  await waitForDom(() => q('#status-text').textContent.includes('failed to save selection resource'), 'attach-save-fail-status');
  payload = {ok: true, zoomOutFromNarrow, chipCountAtCap, capStatus, attachFailStatus: q('#status-text').textContent};
''');
      if (res == null) return;
      expect(res, {
        'ok': true,
        'zoomOutFromNarrow': '75%',
        'chipCountAtCap': 32,
        'capStatus':
            'Selection limit (32) reached. Remove or clear selections to add '
            'more.',
        'attachFailStatus':
            'Attached #1..#32 text only (failed to save selection resource).',
      });
    });

    test('resolves Pub Workspace member roots to approved enclosing workspace '
        'root and shares one headless session', () async {
      const wsPath = '/ws';
      const pkgAPath = '$wsPath/packages/pkg_a';
      const pkgBPath = '$wsPath/packages/pkg_b';
      const nestedSubPkgPath = '$pkgBPath/sub_pkg';
      for (final (path, content) in [
        (
          '$wsPath/pubspec.yaml',
          'name: my_workspace\nenvironment:\n  sdk: ^3.12.0\n'
              'workspace:\n  - packages/*\n',
        ),
        ('$pkgAPath/pubspec.yaml', 'name: pkg_a\nresolution: workspace\n'),
        ('$pkgAPath/lib/a.dart', '// preview a\n'),
        (
          '$pkgBPath/pubspec.yaml',
          'name: pkg_b\nresolution: workspace\nworkspace:\n  - sub_pkg\n',
        ),
        (
          '$nestedSubPkgPath/pubspec.yaml',
          'name: sub_pkg\nresolution: workspace\n',
        ),
      ]) {
        fileSystem.file(path)
          ..createSync(recursive: true)
          ..writeAsStringSync(content);
      }

      final wsRoot = testHarness.rootForPath(wsPath);
      testHarness.mcpClient.addRoot(wsRoot);

      Map<String, Object?>? receivedListParams;
      final headlessDtd = await startBroker(
        projectRoot: wsPath,
        onListPreviews: (params) {
          receivedListParams = params;
          return previewListResponse([
            previewItem('package:pkg_a/a.dart::aPreview', name: 'A'),
          ]);
        },
        onSyncPreviews: (_) => syncOkResponse(),
        onCapturePreview: (params) => captureOkResponse(
          previewId: params['previewId'],
          name: 'B',
          unchangedFromPrevious: false,
        ),
      );

      final startedWorkingDirs = <String?>[];
      stubHeadlessSpawn((workingDirectory) {
        startedWorkingDirs.add(workingDirectory);
        return _ControllableProcess(pid: 8888)..emitStdout(
          startedEventLine(dtdUri: headlessDtd.uri, projectRoot: wsPath),
        );
      });

      expect(
        (await callListPreviews(
          root: 'file://$pkgAPath',
          fileUri: 'lib/a.dart',
        )).isError,
        isNot(true),
      );
      expect(startedWorkingDirs, [wsPath]);
      expect(receivedListParams, {
        'fileUri': 'file://$pkgAPath/lib/a.dart',
        'sync': true,
      });

      final renderResult = await callRenderPreview(
        root: 'file://$pkgBPath',
        previewId: 'package:pkg_b/b.dart::bPreview',
      );
      expect(renderResult.isError, isFalse);
      expect(processManager.startedCommands, hasLength(1));
      expect(renderResult.structuredContent!['root'], wsRoot.uri);

      final stopResult = await callStopPreview(
        root: 'file://$nestedSubPkgPath',
      );
      expect(stopResult.isError, isFalse);
      expect(stopResult.structuredContent, {'stopped': true, 'pid': 8888});
    });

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
      'save_widget_preview_selection rejects > 32 selections and > 16MB total '
      'crop bytes',
      () async {
        final tooManyResult = await callSaveSelection({
          ParameterNames.selections: [
            for (var i = 0; i < 33; i++) {'kind': 'point', 'x': i, 'y': i},
          ],
        });
        expect(tooManyResult.isError, isTrue);
        expect(textOf(tooManyResult), contains('exceeds maximum of 32'));

        final largePngBase64 = base64Encode(
          Uint8List(4 * 1024 * 1024)..setRange(0, 8, _pngSignature),
        );
        final tooHeavyResult = await callSaveSelection({
          ParameterNames.selections: [
            for (var i = 0; i < 5; i++)
              {
                'kind': 'region',
                'x': 0,
                'y': 0,
                'width': 10,
                'height': 10,
                'croppedImageBase64': largePngBase64,
              },
          ],
        });
        expect(tooHeavyResult.isError, isTrue);
        expect(
          textOf(tooHeavyResult),
          contains('Total cropped PNG payload exceeds'),
        );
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

    test('render_widget_preview gallery aborts gallery capture when scaffold '
        'disappears mid-capture', () async {
      late final _FakeDtdBroker headlessDtd;
      headlessDtd = await startBroker(
        previewService: 'widget-preview-gallery-transient',
        scaffoldService: 'PreviewScaffold-gallery-transient',
        onSyncPreviews: (_) => syncOkResponse(),
        onListPreviews: (_) => previewListResponse([
          previewItem('package:app/a.dart::p1', name: 'P1'),
        ]),
        onCapturePreview: (_) {
          headlessDtd.unregisterService('PreviewScaffold-gallery-transient');
          throw RpcException.methodNotFound(
            'PreviewScaffold-gallery-transient.capturePreview',
          );
        },
        spawnPid: 7878,
      );

      final galleryResult = await callRenderPreview();
      expect(galleryResult.isError, isTrue);
      expect(textOf(galleryResult), contains('RPC error'));
      expect(processManager.killedPids, isEmpty);
    });

    test('omits non-http/https webPreviewUri from structuredContent and '
        'livePreviewUrl', () async {
      await startBroker(
        webPreviewUri: 'javascript:alert(1)',
        onSyncPreviews: (_) => syncOkResponse(),
        onCapturePreview: (params) => captureOkResponse(
          previewId: params['previewId'],
          renderedWidth: 100.0,
          unchangedFromPrevious: false,
        ),
        spawnPid: 7979,
      );

      final renderResult = await callRenderPreview(
        previewId: 'package:app/a.dart::p1',
      );
      expect(renderResult.isError, isFalse);
      expect(renderResult.structuredContent, isNot(contains('webPreviewUri')));
      expect(renderResult.structuredContent, isNot(contains('livePreviewUrl')));
    });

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

    test('server instructions mention widget preview tools', () {
      expect(server.instructions, contains(ToolNames.listWidgetPreviews.name));
      expect(server.instructions, contains(ToolNames.renderWidgetPreview.name));
    });

    test('render_widget_preview supports pumpMs, variants, warning severity, '
        'unchangedFromPrevious, and gallery variants rejection', () async {
      expect(
        (await callRenderPreview(
          extra: {
            ParameterNames.variants: ['light', 'dark'],
          },
        )).isError,
        isTrue,
      );

      final capturedParams = <Map<String, Object?>>[];
      var returnWarningOnly = true;
      await startBroker(
        connect: true,
        onSyncPreviews: (_) => syncOkResponse(reloaded: true),
        onCapturePreview: (params) {
          capturedParams.add(params);
          return captureOkResponse(
            name: 'Card',
            renderedWidth: 320.0,
            renderedHeight: 200.0,
            brightness: (params['brightness'] as String?) ?? 'light',
            textScaleFactor: params['textScaleFactor'] ?? 1.0,
            diagnostics: returnWarningOnly
                ? [
                    {
                      'phase': 'layout',
                      'kind': 'text_truncated',
                      'severity': 'warning',
                      'summary': 'Text exceeded maxLines.',
                    },
                  ]
                : const [],
          );
        },
      );

      final variantResult = await callRenderPreview(
        previewId: _cardPreviewId,
        extra: {
          ParameterNames.pumpMs: 250,
          ParameterNames.variants: ['light', 'dark', 'large_text'],
        },
      );
      expect(variantResult.isError, isNot(true));
      expect(capturedParams, hasLength(3));
      expect(capturedParams[0]['pumpMs'], 250);
      expect(capturedParams[1]['brightness'], 'dark');
      expect(capturedParams[2]['textScaleFactor'], 2.0);
      expect(variantResult.content, hasLength(4));
      expect(
        variantResult.content.where((c) => c.type == ImageContent.expectedType),
        hasLength(3),
      );
      expect(textOf(variantResult), contains('warning(s)'));
      expect(variantResult.structuredContent?['variants'], hasLength(3));

      returnWarningOnly = false;
      expect(
        (await callRenderPreview(
          previewId: _cardPreviewId,
        )).structuredContent?['unchangedFromPrevious'],
        isFalse,
      );
      expect(
        (await callRenderPreview(
          previewId: _cardPreviewId,
        )).structuredContent?['unchangedFromPrevious'],
        isTrue,
      );
    });

    test('viewer.html supports Before/After curtain slider and Copy ID pill '
        'in headless Chrome', () async {
      const secondPngBase64 =
          'iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAYAAABytg0kAAAAEklEQVR42mP8z8BQ'
          'DwAEhQGAhKmMIQAAAABJRU5ErkJggg==';
      final result = await _runViewerChromeTest(client, '''
  const send = (imageBase64) => postResult({
    root: 'file:///project', previewId: '$_cardPreviewId', name: 'Card',
    renderedWidth: 320, renderedHeight: 200, pixelRatio: 1,
    imageBase64, hasErrors: false, diagnostics: [],
  });
  send('$_samplePngBase64');
  await waitForDom(() => !q('#copy-id-btn').hidden && q('#preview-img').getAttribute('src'), 'first render');
  const copyVisible = !q('#copy-id-btn').hidden, compareHiddenInitially = q('#compare-btn').hidden;
  send('$secondPngBase64');
  await waitForDom(() => !q('#compare-btn').hidden, 'compare btn');
  const compareVisibleAfterEdit = !q('#compare-btn').hidden;
  q('#compare-btn').click();
  payload = {
    ok: true, copyVisible, compareHiddenInitially, compareVisibleAfterEdit,
    compareBarVisible: !q('#compare-bar').hidden, beforeVisible: !q('#preview-img-before').hidden,
  };
''');
      if (result == null) return;
      expect(result, {
        'ok': true,
        'copyVisible': true,
        'compareHiddenInitially': true,
        'compareVisibleAfterEdit': true,
        'compareBarVisible': true,
        'beforeVisible': true,
      });
    });

    test(
      'viewer.html clips disjoint Before/After panes at unified dimensions '
      'and keeps gallery cards mounted during Sync Reload in headless Chrome',
      () async {
        final result = await _runViewerChromeTest(client, '''
  const png300 = makePng(300, 100, '#ef4444'), png480 = makePng(480, 100, '#2563eb'), png240 = makePng(240, 100, '#16a34a');
  const sendSingle = (w, h, imageBase64) => postResult({
    root: 'file:///project', previewId: '$_cardPreviewId', name: 'Card',
    renderedWidth: w, renderedHeight: h, pixelRatio: 1, imageBase64, hasErrors: false, diagnostics: [],
  });

  sendSingle(300, 100, png300);
  await waitForDom(() => !q('#image-wrap').hidden && Math.round(q('#image-wrap').getBoundingClientRect().width) === 300, 'first 300x100 render');
  sendSingle(480, 100, png480);
  await waitForDom(() => !q('#compare-btn').hidden && Math.round(q('#image-wrap').getBoundingClientRect().width) === 480, 'second 480x100 render');

  q('#compare-btn').click();
  const normClip = (s) => (s || '').replace(/0px/g, '0');
  const wrapOn = q('#image-wrap').getBoundingClientRect(), stageCanvasRect = q('#stage-canvas').getBoundingClientRect();
  const beforeImgRect = q('#preview-img-before').getBoundingClientRect(), afterImgRect = q('#preview-img').getBoundingClientRect();
  const beforeClip50 = normClip(q('#compare-pane-before').style.clipPath), afterClip50 = normClip(q('#compare-pane-after').style.clipPath);
  const beforeWidthPct = q('#preview-img-before').style.width, afterWidthPct = q('#preview-img').style.width;
  const alignedTopLeft =
    Math.abs(beforeImgRect.left - stageCanvasRect.left) < 1 && Math.abs(afterImgRect.left - stageCanvasRect.left) < 1 &&
    Math.abs(beforeImgRect.top - stageCanvasRect.top) < 1 && Math.abs(afterImgRect.top - stageCanvasRect.top) < 1;
  const labelsVisible = !q('#compare-label-before').hidden && !q('#compare-label-after').hidden;

  const yMid = stageCanvasRect.top + stageCanvasRect.height * 0.5;
  dragOn(q('#compare-curtain'), stageCanvasRect.left + stageCanvasRect.width * 0.5, yMid, stageCanvasRect.left + stageCanvasRect.width * 0.75, yMid, {pointerId: 7});
  const sliderAfterDrag = Number(q('#compare-slider').value);
  const beforeClip75 = normClip(q('#compare-pane-before').style.clipPath), afterClip75 = normClip(q('#compare-pane-after').style.clipPath);
  const selectionsAfterCurtainDrag = qa('#pin-chips .pin-chip').length;

  q('#compare-btn').click();
  const wrapOff = q('#image-wrap').getBoundingClientRect();
  const clipClearedOff = q('#compare-pane-before').style.clipPath === '' && q('#compare-pane-after').style.clipPath === '' && q('#preview-img').style.clipPath === '';

  q('#compare-slider').value = '50';
  q('#compare-slider').dispatchEvent(new cw.Event('input', {bubbles: true}));
  sendSingle(240, 100, png240);
  await waitForDom(() => Math.round(q('#image-wrap').getBoundingClientRect().width) === 240, 'third 240x100 render');
  q('#compare-btn').click();
  const wrapNarrowOn = Math.round(q('#image-wrap').getBoundingClientRect().width), narrowAfterWidthPct = q('#preview-img').style.width;
  const narrowImgRect = q('#preview-img').getBoundingClientRect(), narrowStageRect = q('#stage-canvas').getBoundingClientRect();
  q('#stage-canvas').dispatchEvent(new cw.MouseEvent('click', {
    bubbles: true, cancelable: true,
    clientX: narrowImgRect.left + narrowImgRect.width * 0.5, clientY: narrowImgRect.top + narrowImgRect.height * 0.5,
  }));
  const pinStagePctInNarrowCompare = Math.round(((q('.selection-point').getBoundingClientRect().left - narrowStageRect.left) / narrowStageRect.width) * 100);
  q('#compare-btn').click();
  const wrapNarrowOff = Math.round(q('#image-wrap').getBoundingClientRect().width);
  q('#pin-clear').click();

  const galleryItems = [
    {id: 'package:my_app/a.dart::p1', name: 'One', renderedWidth: 300, renderedHeight: 100, imageBase64: png300, hasErrors: false, diagnostics: []},
    {id: 'package:my_app/a.dart::p2', name: 'Two', renderedWidth: 300, renderedHeight: 100, imageBase64: png480, hasErrors: false, diagnostics: []},
  ];
  postResult({root: 'file:///project', previewId: '*', isGallery: true, totalCount: 2, errorCount: 0, previews: galleryItems});
  await waitForDom(() => qa('.gallery-card').length === 2 && qa('.gallery-thumb-img').length === 2, 'gallery mounted');
  const firstCardBeforeSync = q('.gallery-card');
  pendingRenderResolvers.length = 0;

  q('#sync-btn').click();
  await waitForDom(() => pendingRenderResolvers.length === 1, 'sync render request in flight');
  const cardsDuringSync = qa('.gallery-card').length, sameCardNodeDuringSync = q('.gallery-card') === firstCardBeforeSync;
  const galleryVisibleDuringSync = !q('#gallery-root').hidden && q('#stage-message').hidden;
  const badgeDuringSync = !q('#loading-badge').hidden ? q('#loading-badge').textContent : '';

  pendingRenderResolvers.shift()({
    content: [],
    structuredContent: {
      root: 'file:///project', previewId: '*', isGallery: true, totalCount: 3, errorCount: 0,
      previews: [...galleryItems, {id: 'package:my_app/a.dart::p3', name: 'Three', renderedWidth: 240, renderedHeight: 100, imageBase64: png240, hasErrors: false, diagnostics: []}],
    },
  });
  await waitForDom(() => qa('.gallery-card').length === 3 && q('#loading-badge').hidden, 'synced gallery applied');

  payload = {
    ok: true,
    wrapOnW: Math.round(wrapOn.width), wrapOnH: Math.round(wrapOn.height),
    beforeClip50, afterClip50, beforeWidthPct, afterWidthPct, alignedTopLeft, labelsVisible,
    sliderAfterDrag: Math.round(sliderAfterDrag), beforeClip75, afterClip75, selectionsAfterCurtainDrag,
    wrapOffW: Math.round(wrapOff.width), wrapOffH: Math.round(wrapOff.height), clipClearedOff,
    wrapNarrowOn, narrowAfterWidthPct, pinStagePctInNarrowCompare, wrapNarrowOff,
    cardsDuringSync, sameCardNodeDuringSync, galleryVisibleDuringSync, badgeDuringSync,
    cardsAfterSync: qa('.gallery-card').length,
  };
''');
        if (result == null) return;
        expect(result['wrapOnH'], closeTo(100, 2));
        expect(result['wrapOffH'], closeTo(100, 2));
        expect(result, {
          ...result,
          'wrapOnW': 480,
          'beforeClip50': 'inset(0 50% 0 0)',
          'afterClip50': 'inset(0 0 0 50%)',
          'beforeWidthPct': '62.5%',
          'afterWidthPct': '100%',
          'alignedTopLeft': true,
          'labelsVisible': true,
          'sliderAfterDrag': 75,
          'beforeClip75': 'inset(0 25% 0 0)',
          'afterClip75': 'inset(0 0 0 75%)',
          'selectionsAfterCurtainDrag': 0,
          'wrapOffW': 480,
          'clipClearedOff': true,
          'wrapNarrowOn': 480,
          'narrowAfterWidthPct': '50%',
          'pinStagePctInNarrowCompare': 25,
          'wrapNarrowOff': 240,
          'cardsDuringSync': 2,
          'sameCardNodeDuringSync': true,
          'galleryVisibleDuringSync': true,
          'badgeDuringSync': 'Syncing...',
          'cardsAfterSync': 3,
        });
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

Future<Map<String, Object?>?> _runViewerChromeTest(
  ServerConnection client,
  String testScript, {
  int iframeWidth = 760,
  Map<String, Object?>? livePreviewPaneRpc,
  bool serverTools = true,
}) async {
  const localPm = LocalProcessManager();
  final chromeBin = const [
    'google-chrome',
    'chromium',
    'chromium-browser',
  ].firstWhereOrNull(localPm.canRun);
  if (chromeBin == null) {
    markTestSkipped('No headless Chrome binary available on PATH.');
    return null;
  }

  final viewerHtml = livePreviewPaneRpc != null
      ? buildWidgetPreviewViewerHtml(livePreviewPaneRpc: livePreviewPaneRpc)
      : ((await client.readResource(
                  ReadResourceRequest(
                    uri: WidgetPreviewSupport.widgetPreviewViewerUri,
                  ),
                )).contents.single
                as TextResourceContents)
            .text;
  final escapedSrcdoc = const HtmlEscape(
    HtmlEscapeMode.attribute,
  ).convert(viewerHtml);

  final harnessHtml =
      '''
<!DOCTYPE html>
<html>
<body style="margin:0">
<iframe id="f" srcdoc="$escapedSrcdoc" style="width:${iframeWidth}px;height:680px;border:0"></iframe>
<pre id="chrome-test-result"></pre>
<script>
window.sentMessages = [];
let pendingRenderResolvers = [], lazyFetchCalls = [], failSaveSelection = false, forcePaneError = false;
window.addEventListener('message', (ev) => {
  const msg = ev.data;
  if (!msg || msg.jsonrpc !== '2.0') return;
  window.sentMessages.push(msg);
  if (msg.method === 'ui/initialize') {
    ev.source.postMessage({jsonrpc: '2.0', id: msg.id, result: {
      protocolVersion: '2026-01-26',
      hostCapabilities: {serverTools: $serverTools, updateModelContext: true, message: true},
      hostContext: {theme: 'light'},
    }}, '*');
  } else if (msg.method === 'tools/call') {
    const toolName = msg.params?.name;
    if (toolName === 'list_widget_previews') {
      ev.source.postMessage({jsonrpc: '2.0', id: msg.id, result: {structuredContent: {previews: []}}}, '*');
    } else if (toolName === 'save_widget_preview_selection') {
      ev.source.postMessage({jsonrpc: '2.0', id: msg.id, result: failSaveSelection
        ? {isError: true, content: [{type: 'text', text: 'Save rejected'}]}
        : {content: [{type: 'text', text: '{}'}], structuredContent: {count: (msg.params?.arguments?.selections || []).length}},
      }, '*');
    } else if (toolName === 'render_widget_preview') {
      const pid = msg.params?.arguments?.previewId;
      const isDeferred = pid === 'package:app/deferred.dart::d1' || pid === 'package:app/deferred.dart::d2';
      if (isDeferred) lazyFetchCalls.push(pid);
      pendingRenderResolvers.push((customResult) => ev.source.postMessage({
        jsonrpc: '2.0', id: msg.id, result: customResult || {
          content: [], structuredContent: {
            root: 'file:///project', previewId: pid, renderedWidth: isDeferred ? 100 : 200,
            renderedHeight: 100, pixelRatio: 1, imageBase64: '$_samplePngBase64', hasErrors: false, diagnostics: [],
          },
        },
      }, '*'));
    }
  } else if (msg.method === 'ui/update-model-context' || msg.method === 'ui/message') {
    ev.source.postMessage({jsonrpc: '2.0', id: msg.id, result: {}}, '*');
  } else if (msg.method === 'custom.host/open-pane') {
    ev.source.postMessage({jsonrpc: '2.0', id: msg.id, result: forcePaneError ? {isError: true} : {}}, '*');
  } else if (msg.method === 'ui/open-link') {
    ev.source.postMessage({jsonrpc: '2.0', id: msg.id, result: {isError: true}}, '*');
  }
});
(async () => {
  const out = document.getElementById('chrome-test-result');
  let payload;
  try {
    const iframe = document.getElementById('f');
    const yieldMacro = () => new Promise((r) => {
      const ch = new MessageChannel();
      ch.port1.onmessage = r;
      ch.port2.postMessage(0);
    });
    const waitForDom = async (pred, label) => {
      for (let i = 0; i < 20000; i++) {
        if (pred()) return;
        await (i % 20 === 19 ? new Promise((r) => setTimeout(r, 1)) : yieldMacro());
      }
      throw new Error('Timed out waiting for ' + label);
    };
    await waitForDom(() => window.sentMessages.some((m) => m.method === 'ui/notifications/initialized'), 'init');
    const cw = iframe.contentWindow, doc = iframe.contentDocument;
    cw.requestAnimationFrame = (fn) => cw.setTimeout(fn, 0);
    const q = (sel) => doc.querySelector(sel), qa = (sel) => Array.from(doc.querySelectorAll(sel));
    const sentAfter = (idx) => window.sentMessages.slice(idx);
    const postResult = (structuredContent, content = []) =>
      cw.postMessage({jsonrpc: '2.0', method: 'ui/notifications/tool-result', params: {content, structuredContent}}, '*');
    const makePng = (w, h, color = '#2563eb') => {
      const c = document.createElement('canvas'); c.width = w; c.height = h;
      const ctx = c.getContext('2d'); ctx.fillStyle = color; ctx.fillRect(0, 0, w, h);
      return c.toDataURL('image/png').split(',')[1];
    };
    const dragOn = (el, x1, y1, x2, y2, opts = {}) => {
      const b = {bubbles: true, cancelable: true, button: 0, buttons: 1, pointerId: opts.pointerId || 1, shiftKey: Boolean(opts.shiftKey)};
      el.dispatchEvent(new cw.PointerEvent('pointerdown', {...b, clientX: x1, clientY: y1}));
      cw.dispatchEvent(new cw.PointerEvent('pointermove', {...b, clientX: (x1 + x2) / 2, clientY: (y1 + y2) / 2}));
      const mid = opts.checkMarquee ? !opts.checkMarquee.hidden : null;
      cw.dispatchEvent(new cw.PointerEvent('pointermove', {...b, clientX: x2, clientY: y2}));
      cw.dispatchEvent(new cw.PointerEvent('pointerup', {...b, clientX: x2, clientY: y2}));
      return mid;
    };
    const captureLiveUrls = async () => {
      const idx = window.sentMessages.length; forcePaneError = true; q('#live-btn').click();
      await waitForDom(() => sentAfter(idx).some((m) => m.method === 'ui/open-link'), 'live-open');
      const recent = sentAfter(idx);
      return {
        paneUri: recent.find((m) => m.method === 'custom.host/open-pane')?.params?.uri,
        liveUrl: recent.find((m) => m.method === 'ui/open-link')?.params?.url,
      };
    };
$testScript
  } catch (err) {
    payload = {ok: false, error: String(err && err.stack || err)};
  }
  out.textContent = JSON.stringify(payload);
})();
</script>
</body>
</html>
''';

  final tempDir = await Directory.systemTemp.createTemp('wp_chrome_');
  try {
    final harnessFile = File('${tempDir.path}/harness.html')
      ..writeAsStringSync(harnessHtml);
    final userDataDir = Directory('${tempDir.path}/profile')..createSync();
    final procResult = await Process.run(chromeBin, [
      '--headless=new',
      '--no-sandbox',
      '--disable-gpu',
      '--disable-dev-shm-usage',
      '--no-proxy-server',
      '--user-data-dir=${userDataDir.path}',
      '--virtual-time-budget=30000',
      '--dump-dom',
      harnessFile.uri.toString(),
    ]).timeout(const Duration(seconds: 30));

    expect(procResult.exitCode, 0, reason: '${procResult.stderr}');
    final match = RegExp(
      r'<pre id="chrome-test-result">([^<]+)</pre>',
    ).firstMatch(procResult.stdout as String);
    expect(match, isNotNull, reason: 'Missing chrome-test-result in DOM');
    final rawJson = match!
        .group(1)!
        .replaceAll('&quot;', '"')
        .replaceAll('&amp;', '&')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>');
    final res = (jsonDecode(rawJson) as Map<Object?, Object?>)
        .cast<String, Object?>();
    expect(res['ok'], isTrue, reason: '$res');
    return res;
  } finally {
    try {
      await tempDir.delete(recursive: true);
    } on FileSystemException {
      // Ignore cleanup errors.
    }
  }
}
