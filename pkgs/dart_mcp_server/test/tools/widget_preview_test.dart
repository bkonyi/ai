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
const _samplePngBase64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWj'
    'R9awAAAABJRU5ErkJggg==';

void main() {
  group('WidgetPreviewSupport', () {
    late MemoryFileSystem fileSystem;
    late _FakeProcessManager processManager;
    late TestHarness testHarness;
    late DartMCPServer server;
    late ServerConnection client;
    late Root projectRoot;
    late Sdk sdk;

    setUp(() async {
      sdk = Sdk(
        flutterSdkPath: Platform.isWindows
            ? r'C:\path\to\flutter\sdk'
            : '/path/to/flutter/sdk',
        dartSdkPath: Platform.isWindows
            ? r'C:\path\to\flutter\sdk\bin\cache\dart-sdk'
            : '/path/to/flutter/sdk/bin/cache/dart-sdk',
      );
      fileSystem = MemoryFileSystem();
      fileSystem.directory(_projectPath).createSync(recursive: true);
      fileSystem.directory(_otherProjectPath).createSync(recursive: true);

      processManager = _FakeProcessManager()
        ..onRun(
          [sdk.dartExecutablePath, 'tooling-daemon', '--list'],
          (_) => ProcessResult(
            100,
            0,
            'No running debug processes or DTD process were found.',
            '',
          ),
        );

      testHarness = await TestHarness.start(
        inProcess: true,
        processManager: processManager,
        fileSystem: fileSystem,
        sdk: sdk,
        startFakeEditorExtension: false,
        featuresConfig: FeaturesConfiguration(
          enabledNames: {
            FeatureCategory.flutter.name,
            FeatureCategory.dartToolingDaemon.name,
          },
        ),
      );
      server = testHarness.serverConnectionPair.server!;
      client = testHarness.serverConnectionPair.serverConnection;
      projectRoot = testHarness.rootForPath(_projectPath);
      testHarness.mcpClient.addRoot(projectRoot);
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
      for (final (toolName, extraArgs) in [
        (ToolNames.listWidgetPreviews.name, const <String, Object?>{}),
        (
          ToolNames.renderWidgetPreview.name,
          const <String, Object?>{'previewId': 'cardPreview'},
        ),
        (ToolNames.stopWidgetPreview.name, const <String, Object?>{}),
      ]) {
        final unapproved = await client.callTool(
          CallToolRequest(
            name: toolName,
            arguments: {'root': 'file:///unapproved/project', ...extraArgs},
          ),
        );
        expect(unapproved.isError, isTrue);
        expect(
          (unapproved.content.single as TextContent).text,
          contains('must be under one of the registered project roots'),
        );

        final badScheme = await client.callTool(
          CallToolRequest(
            name: toolName,
            arguments: {'root': 'https://example.com/project', ...extraArgs},
          ),
        );
        expect(badScheme.isError, isTrue);
        expect(
          (badScheme.content.single as TextContent).text,
          contains('Only file scheme URIs are allowed for roots'),
        );
      }
    });

    test('attaches first to already-connected DTD matching projectRoot '
        'without spawning', () async {
      final dtdBroker = await _FakeDtdBroker.start();
      addTearDown(dtdBroker.close);

      Map<String, Object?>? receivedListParams;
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
            return {
              'type': 'PreviewListResponse',
              'previews': [
                {
                  'id': 'package:my_app/card.dart::cardPreview',
                  'libraryUri': 'package:my_app/card.dart',
                  'scriptUri': 'file:///project/lib/card.dart',
                  'packageName': 'my_app',
                  'functionName': 'cardPreview',
                  'multiPreviewIndex': null,
                  'line': 12,
                  'column': 5,
                  'group': 'Cards',
                  'name': 'Mobile Light',
                  'width': 375.0,
                  'height': 667.0,
                  'textScaleFactor': null,
                  'brightness': 'light',
                  'hasError': false,
                  'errorMessage': null,
                },
              ],
            };
          },
        );

      final connectResult = await client.callTool(
        CallToolRequest(
          name: DartToolingDaemonSupport.dtdTool.name,
          arguments: {
            ParameterNames.command: DtdCommand.connect,
            ParameterNames.uri: dtdBroker.uri.toString(),
          },
        ),
      );
      expect(connectResult.isError, isNot(true));

      // Pass root without trailing slash to verify path normalization.
      final listResult = await client.callTool(
        CallToolRequest(
          name: ToolNames.listWidgetPreviews.name,
          arguments: {
            ParameterNames.root: 'file://$_projectPath',
            ParameterNames.fileUri: 'package:my_app/card.dart',
          },
        ),
      );

      expect(listResult.isError, isNot(true));
      expect(receivedListParams, {
        'fileUri': 'package:my_app/card.dart',
        'sync': true,
      });
      expect(processManager.startedCommands, isEmpty);
      expect(processManager.ranCommands, isEmpty);
      expect(server.dtds.single.isClosed, isFalse);

      final text = (listResult.content.single as TextContent).text;
      expect(text, contains('Found 1 widget preview:'));
      expect(text, contains('package:my_app/card.dart::cardPreview'));
      expect(text, contains('Mobile Light'));
      expect(
        (listResult.structuredContent!['previews'] as List<Object?>).length,
        1,
      );
    });

    test('discovers matching widget-preview service via '
        'dart tooling-daemon --list before spawning', () async {
      final otherDtd = await _FakeDtdBroker.start();
      final matchingDtd = await _FakeDtdBroker.start();
      addTearDown(otherDtd.close);
      addTearDown(matchingDtd.close);

      otherDtd.registerPreviewSession(
        previewService: 'widget-preview-111',
        scaffoldService: 'PreviewScaffold-111',
        projectRoot: _otherProjectPath,
      );
      matchingDtd.registerPreviewSession(
        previewService: 'widget-preview-222',
        scaffoldService: 'PreviewScaffold-222',
        projectRoot: _projectPath,
        onListPreviews: (_) => {
          'type': 'PreviewListResponse',
          'previews': <Map<String, Object?>>[],
        },
      );

      processManager.onRun(
        [sdk.dartExecutablePath, 'tooling-daemon', '--list'],
        (_) => ProcessResult(101, 0, '''
Found 2 Dart Tooling Daemon instance(s):
  WS URI:         ${otherDtd.uri}
  Workspace Root: $_otherProjectPath
  PID:            2001
  WS URI:         ${matchingDtd.uri}
  Workspace Root: $_projectPath
  PID:            2002
''', ''),
      );

      final result = await client.callTool(
        CallToolRequest(
          name: ToolNames.listWidgetPreviews.name,
          arguments: {ParameterNames.root: projectRoot.uri},
        ),
      );

      expect(result.isError, isNot(true));
      expect(
        (result.content.single as TextContent).text,
        startsWith('No widget previews found.'),
      );
      expect(
        (result.content.single as TextContent).text,
        contains('@Preview(name:'),
      );
      expect(result.structuredContent, {'previews': <Object?>[]});
      expect(processManager.startedCommands, isEmpty);
      expect(processManager.ranCommands, hasLength(1));

      // Transient connections opened during `--list` probing are closed after
      // the call completes.
      await pumpEventQueue();
      expect(otherDtd.activeConnectionCount, 0);
      expect(matchingDtd.activeConnectionCount, 0);
    });

    test(
      'spawns warm headless session, reuses it across calls, and stops cleanly',
      () async {
        final headlessDtd = await _FakeDtdBroker.start();
        addTearDown(headlessDtd.close);

        Map<String, Object?>? syncParams;
        Map<String, Object?>? captureParams;
        headlessDtd.registerPreviewSession(
          previewService: 'widget-preview-warm',
          scaffoldService: 'PreviewScaffold-warm',
          projectRoot: _projectPath,
          onListPreviews: (params) => {
            'type': 'PreviewListResponse',
            'previews': [
              {
                'id': 'package:my_app/card.dart::cardPreview',
                'name': 'Card',
                'group': 'Default',
                'width': 320.0,
                'height': 200.0,
                'brightness': 'light',
                'hasError': false,
              },
            ],
          },
          onSyncPreviews: (params) {
            syncParams = params;
            return {
              'type': 'SyncPreviewsResponse',
              'reloaded': true,
              'fullRestart': false,
              'compileSuccess': true,
              'compileError': null,
              'errorPreviewCount': 0,
            };
          },
          onCapturePreview: (params) {
            captureParams = params;
            return {
              'type': 'CapturePreviewResponse',
              'previewId': 'package:my_app/card.dart::cardPreview',
              'name': 'Card',
              'renderedWidth': 400.0,
              'renderedHeight': 250.0,
              'pixelRatio': 2.0,
              'imageBase64': 'data:image/png;base64,$_samplePngBase64',
              'hasErrors': false,
              'diagnostics': <Map<String, Object?>>[],
            };
          },
        );

        processManager.onStart(
          [
            sdk.flutterExecutablePath,
            'widget-preview',
            'start',
            '--headless',
            '--machine',
          ],
          (workingDirectory) {
            expect(workingDirectory, _projectPath);
            final process = _ControllableProcess(pid: 7777);
            final initEvent = jsonEncode([
              {
                'event': 'widget_preview.initializing',
                'params': {'pid': 7777},
              },
            ]);
            final startedEvent = jsonEncode([
              {
                'event': 'widget_preview.started',
                'params': {
                  'url': 'http://localhost:54321',
                  'dtdUri': headlessDtd.uri.toString(),
                  'previewService': 'widget-preview-warm',
                  'scaffoldService': 'PreviewScaffold-warm',
                  'projectRoot': _projectPath,
                },
              },
            ]);
            process
              ..emitStdout('$initEvent\n')
              ..emitStdout('$startedEvent\n');
            return process;
          },
        );

        // First call spawns the headless preview process.
        final listResult = await client.callTool(
          CallToolRequest(
            name: ToolNames.listWidgetPreviews.name,
            arguments: {
              ParameterNames.root: 'file://$_projectPath/',
              ParameterNames.fileUri: 'lib/card.dart',
            },
          ),
        );
        expect(listResult.isError, isNot(true));
        expect(processManager.startedCommands, hasLength(1));

        // Second call reuses the warm headless session without spawning again.
        final renderResult = await client.callTool(
          CallToolRequest(
            name: ToolNames.renderWidgetPreview.name,
            arguments: {
              ParameterNames.root: 'file://$_projectPath',
              ParameterNames.previewId: 'package:my_app/card.dart::cardPreview',
              ParameterNames.width: 400,
              ParameterNames.height: 250,
              ParameterNames.devicePixelRatio: 2.0,
              ParameterNames.brightness: 'dark',
              ParameterNames.textScaleFactor: 1.25,
            },
          ),
        );

        expect(renderResult.isError, isFalse);
        expect(processManager.startedCommands, hasLength(1));
        expect(syncParams, {'timeoutMs': 30000});
        expect(captureParams, {
          'previewId': 'package:my_app/card.dart::cardPreview',
          'width': 400.0,
          'height': 250.0,
          'pixelRatio': 2.0,
          'brightness': 'dark',
          'textScaleFactor': 1.25,
          'includeImage': true,
        });

        expect(renderResult.content, hasLength(2));
        expect(renderResult.content.first.isText, isTrue);
        final summary = (renderResult.content.first as TextContent).text;
        expect(
          summary,
          allOf(
            contains('package:my_app/card.dart::cardPreview'),
            contains('400.0x250.0 @ 2.0x'),
            contains('Status: ok'),
          ),
        );
        expect(renderResult.content[1].isImage, isTrue);
        final image = renderResult.content[1] as ImageContent;
        expect(image.mimeType, 'image/png');
        expect(image.data, _samplePngBase64);
        expect(renderResult.structuredContent, {
          'root': 'file://$_projectPath',
          'previewId': 'package:my_app/card.dart::cardPreview',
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
          'webPreviewUri': 'http://localhost:54321',
          'livePreviewUrl':
              'http://localhost:54321/live#embed=1&previewId=package%3Amy_app%2F'
              'card.dart%3A%3AcardPreview&brightness=dark&width=400&height=250&'
              'textScale=1.25',
        });

        // Stop the warm headless session explicitly.
        final stopResult = await client.callTool(
          CallToolRequest(
            name: ToolNames.stopWidgetPreview.name,
            arguments: {ParameterNames.root: projectRoot.uri},
          ),
        );
        expect(stopResult.isError, isFalse);
        expect(stopResult.structuredContent, {'stopped': true, 'pid': 7777});
        expect(processManager.killedPids, [7777]);

        // Stopping again when no session is running is a clean no-op.
        final secondStop = await client.callTool(
          CallToolRequest(
            name: ToolNames.stopWidgetPreview.name,
            arguments: {ParameterNames.root: projectRoot.uri},
          ),
        );
        expect(secondStop.isError, isNot(true));
        expect(secondStop.structuredContent, {'stopped': false});
      },
    );

    test('render_widget_preview preserves PNG image while setting '
        'isError: true on overflow diagnostics', () async {
      final dtdBroker = await _FakeDtdBroker.start();
      addTearDown(dtdBroker.close);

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
      dtdBroker.registerPreviewSession(
        previewService: 'widget-preview',
        scaffoldService: 'PreviewScaffold',
        projectRoot: _projectPath,
        onSyncPreviews: (_) {
          syncCalled = true;
          return {'type': 'SyncPreviewsResponse', 'compileSuccess': true};
        },
        onCapturePreview: (_) => {
          'type': 'CapturePreviewResponse',
          'previewId': 'package:my_app/card.dart::overflowPreview',
          'name': 'Overflow Card',
          'renderedWidth': 300.0,
          'renderedHeight': 120.0,
          'pixelRatio': 1.0,
          'imageBase64': _samplePngBase64,
          'hasErrors': true,
          'diagnostics': [overflowDiagnostic],
        },
      );

      await client.callTool(
        CallToolRequest(
          name: DartToolingDaemonSupport.dtdTool.name,
          arguments: {
            ParameterNames.command: DtdCommand.connect,
            ParameterNames.uri: dtdBroker.uri.toString(),
          },
        ),
      );

      final result = await client.callTool(
        CallToolRequest(
          name: ToolNames.renderWidgetPreview.name,
          arguments: {
            ParameterNames.root: projectRoot.uri,
            ParameterNames.previewId: 'overflowPreview',
            ParameterNames.sync: false,
          },
        ),
      );

      expect(syncCalled, isFalse);
      expect(result.isError, isTrue);
      expect(result.content, hasLength(2));

      final text = (result.content.first as TextContent).text;
      expect(
        text,
        allOf(
          contains('[paint/overflow]'),
          contains('A RenderFlex overflowed by 48 pixels on the right.'),
          contains('"overflowPixels":48.0'),
        ),
      );

      final image = result.content[1] as ImageContent;
      expect(image.mimeType, 'image/png');
      expect(image.data, _samplePngBase64);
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
        'webPreviewUri': 'http://localhost:54321',
        'livePreviewUrl':
            'http://localhost:54321/live#embed=1&previewId=package%3Amy_app%2F'
            'card.dart%3A%3AoverflowPreview',
      });
    });

    test('render_widget_preview omits image when includeImage is false and '
        'returns compileError when syncPreviews fails', () async {
      final dtdBroker = await _FakeDtdBroker.start();
      addTearDown(dtdBroker.close);

      var compileSuccess = true;
      var captureCount = 0;
      dtdBroker.registerPreviewSession(
        previewService: 'widget-preview-sync',
        scaffoldService: 'PreviewScaffold-sync',
        projectRoot: _projectPath,
        onSyncPreviews: (_) => {
          'type': 'SyncPreviewsResponse',
          'reloaded': false,
          'fullRestart': false,
          'compileSuccess': compileSuccess,
          'compileError': compileSuccess
              ? null
              : 'lib/card.dart:10:5: Error: Expected semicolon.',
          'errorPreviewCount': compileSuccess ? 0 : 1,
        },
        onCapturePreview: (params) {
          captureCount++;
          expect(params['includeImage'], isFalse);
          return {
            'type': 'CapturePreviewResponse',
            'previewId': 'package:my_app/card.dart::cardPreview',
            'renderedWidth': 200.0,
            'renderedHeight': 100.0,
            'pixelRatio': 1.0,
            'imageBase64': null,
            'hasErrors': false,
            'diagnostics': <Map<String, Object?>>[],
          };
        },
      );

      await client.callTool(
        CallToolRequest(
          name: DartToolingDaemonSupport.dtdTool.name,
          arguments: {
            ParameterNames.command: DtdCommand.connect,
            ParameterNames.uri: dtdBroker.uri.toString(),
          },
        ),
      );

      final noImageResult = await client.callTool(
        CallToolRequest(
          name: ToolNames.renderWidgetPreview.name,
          arguments: {
            ParameterNames.root: projectRoot.uri,
            ParameterNames.previewId: 'package:my_app/card.dart::cardPreview',
            ParameterNames.includeImage: false,
          },
        ),
      );
      expect(noImageResult.isError, isFalse);
      expect(noImageResult.content, hasLength(1));
      expect(noImageResult.content.single.isText, isTrue);
      expect(noImageResult.structuredContent, isNot(contains('imageBase64')));
      expect(noImageResult.structuredContent, {
        'root': projectRoot.uri,
        'previewId': 'package:my_app/card.dart::cardPreview',
        'renderedWidth': 200.0,
        'renderedHeight': 100.0,
        'pixelRatio': 1.0,
        'hasErrors': false,
        'diagnostics': <Map<String, Object?>>[],
        'webPreviewUri': 'http://localhost:54321',
        'livePreviewUrl':
            'http://localhost:54321/live#embed=1&previewId=package%3Amy_app%2F'
            'card.dart%3A%3AcardPreview',
      });
      expect(captureCount, 1);

      compileSuccess = false;
      final compileFailureResult = await client.callTool(
        CallToolRequest(
          name: ToolNames.renderWidgetPreview.name,
          arguments: {
            ParameterNames.root: projectRoot.uri,
            ParameterNames.previewId: 'package:my_app/card.dart::cardPreview',
          },
        ),
      );
      expect(compileFailureResult.isError, isTrue);
      expect(captureCount, 1);
      expect(
        (compileFailureResult.content.single as TextContent).text,
        contains('lib/card.dart:10:5: Error: Expected semicolon.'),
      );
      expect(compileFailureResult.structuredContent, {
        'root': projectRoot.uri,
        'previewId': 'package:my_app/card.dart::cardPreview',
        'compileSuccess': false,
        'compileError': 'lib/card.dart:10:5: Error: Expected semicolon.',
        'errorPreviewCount': 1,
        'hasErrors': true,
        'diagnostics': [
          {
            'phase': 'compile',
            'kind': 'compile_error',
            'severity': 'error',
            'summary': 'lib/card.dart:10:5: Error: Expected semicolon.',
          },
        ],
        'webPreviewUri': 'http://localhost:54321',
        'livePreviewUrl':
            'http://localhost:54321/live#embed=1&previewId=package%3Amy_app%2F'
            'card.dart%3A%3AcardPreview',
      });
    });

    test('converts DTD RpcException (101 not found / 102 ambiguous) into tool '
        'error result', () async {
      final dtdBroker = await _FakeDtdBroker.start();
      addTearDown(dtdBroker.close);

      dtdBroker.registerPreviewSession(
        previewService: 'widget-preview-err',
        scaffoldService: 'PreviewScaffold-err',
        projectRoot: _projectPath,
        onSyncPreviews: (_) => {
          'type': 'SyncPreviewsResponse',
          'compileSuccess': true,
        },
        onCapturePreview: (params) {
          final id = params['previewId'] as String;
          if (id == 'Ambiguous') {
            throw RpcException(
              102,
              'Preview name "Ambiguous" is ambiguous; specify one of: '
              'package:my_app/a.dart::a, package:my_app/b.dart::b',
            );
          }
          throw RpcException(
            101,
            'Preview "$id" not found. Available IDs: package:my_app/a.dart::a',
          );
        },
      );

      await client.callTool(
        CallToolRequest(
          name: DartToolingDaemonSupport.dtdTool.name,
          arguments: {
            ParameterNames.command: DtdCommand.connect,
            ParameterNames.uri: dtdBroker.uri.toString(),
          },
        ),
      );

      final notFound = await client.callTool(
        CallToolRequest(
          name: ToolNames.renderWidgetPreview.name,
          arguments: {
            ParameterNames.root: projectRoot.uri,
            ParameterNames.previewId: 'Missing',
          },
        ),
      );
      expect(notFound.isError, isTrue);
      expect(
        (notFound.content.single as TextContent).text,
        allOf(contains('101'), contains('Preview "Missing" not found')),
      );

      final ambiguous = await client.callTool(
        CallToolRequest(
          name: ToolNames.renderWidgetPreview.name,
          arguments: {
            ParameterNames.root: projectRoot.uri,
            ParameterNames.previewId: 'Ambiguous',
          },
        ),
      );
      expect(ambiguous.isError, isTrue);
      expect(
        (ambiguous.content.single as TextContent).text,
        allOf(
          contains('102'),
          contains('Preview name "Ambiguous" is ambiguous'),
        ),
      );
    });

    test('cleans up spawned headless processes on shutdown and evicts exited '
        'processes', () async {
      final headlessDtd = await _FakeDtdBroker.start();
      addTearDown(headlessDtd.close);

      headlessDtd.registerPreviewSession(
        previewService: 'widget-preview-life',
        scaffoldService: 'PreviewScaffold-life',
        projectRoot: _projectPath,
        onListPreviews: (_) => {
          'type': 'PreviewListResponse',
          'previews': <Map<String, Object?>>[],
        },
      );

      var nextPid = 9001;
      late _ControllableProcess lastProcess;
      processManager.onStart(
        [
          sdk.flutterExecutablePath,
          'widget-preview',
          'start',
          '--headless',
          '--machine',
        ],
        (_) {
          final pid = nextPid++;
          final process = _ControllableProcess(pid: pid);
          lastProcess = process;
          final startedEvent = jsonEncode([
            {
              'event': 'widget_preview.started',
              'params': {
                'url': 'http://localhost:54321',
                'dtdUri': headlessDtd.uri.toString(),
                'previewService': 'widget-preview-life',
                'scaffoldService': 'PreviewScaffold-life',
                'projectRoot': _projectPath,
              },
            },
          ]);
          process.emitStdout('$startedEvent\n');
          return process;
        },
      );

      final first = await client.callTool(
        CallToolRequest(
          name: ToolNames.listWidgetPreviews.name,
          arguments: {ParameterNames.root: projectRoot.uri},
        ),
      );
      expect(first.isError, isNot(true));
      expect(processManager.startedCommands, hasLength(1));

      // Simulate unexpected child process crash; cache should evict it and
      // respawn on next call.
      await lastProcess.completeExit(1);
      await pumpEventQueue();

      final second = await client.callTool(
        CallToolRequest(
          name: ToolNames.listWidgetPreviews.name,
          arguments: {ParameterNames.root: projectRoot.uri},
        ),
      );
      expect(second.isError, isNot(true));
      expect(processManager.startedCommands, hasLength(2));
      expect(lastProcess.pid, 9002);

      // Shutting down the MCP server must kill active headless processes.
      await server.shutdown();
      expect(processManager.killedPids, contains(9002));
    });

    test('reports startup failure and kills hung process on headless startup '
        'timeout', () async {
      processManager.onStart(
        [
          sdk.flutterExecutablePath,
          'widget-preview',
          'start',
          '--headless',
          '--machine',
        ],
        (_) {
          final process = _ControllableProcess(pid: 6001)
            ..emitStderr('Fatal: failed to generate preview scaffold\n');
          unawaited(process.completeExit(1));
          return process;
        },
      );

      final crashed = await client.callTool(
        CallToolRequest(
          name: ToolNames.listWidgetPreviews.name,
          arguments: {ParameterNames.root: projectRoot.uri},
        ),
      );
      expect(crashed.isError, isTrue);
      expect(
        (crashed.content.single as TextContent).text,
        allOf(
          contains('exited with code 1'),
          contains('Fatal: failed to generate preview scaffold'),
        ),
      );

      server.headlessStartupTimeout = const Duration(milliseconds: 40);
      processManager.onStart(
        [
          sdk.flutterExecutablePath,
          'widget-preview',
          'start',
          '--headless',
          '--machine',
        ],
        (_) =>
            _ControllableProcess(pid: 6002)
              ..emitStdout('Starting without machine event...\n'),
      );

      final timedOut = await client.callTool(
        CallToolRequest(
          name: ToolNames.listWidgetPreviews.name,
          arguments: {ParameterNames.root: projectRoot.uri},
        ),
      );
      expect(timedOut.isError, isTrue);
      expect(
        (timedOut.content.single as TextContent).text,
        contains('TimeoutException'),
      );
      expect(processManager.killedPids, contains(6002));
    });

    test(
      'deduplicates concurrent headless startups and matches symlinked roots',
      () async {
        const symlinkPath = '/symlink_project';
        fileSystem.link(symlinkPath).createSync(_projectPath);
        final symlinkRoot = testHarness.rootForPath(symlinkPath);
        testHarness.mcpClient.addRoot(symlinkRoot);

        final headlessDtd = await _FakeDtdBroker.start();
        addTearDown(headlessDtd.close);

        headlessDtd.registerPreviewSession(
          previewService: 'widget-preview-dedup',
          scaffoldService: 'PreviewScaffold-dedup',
          projectRoot: _projectPath,
          onListPreviews: (_) => {
            'type': 'PreviewListResponse',
            'previews': [
              {
                'id': 'package:my_app/card.dart::cardPreview',
                'name': 'Card',
                'hasError': false,
              },
            ],
          },
        );

        late _ControllableProcess startedProcess;
        processManager.onStart(
          [
            sdk.flutterExecutablePath,
            'widget-preview',
            'start',
            '--headless',
            '--machine',
          ],
          (_) {
            startedProcess = _ControllableProcess(pid: 8888);
            return startedProcess;
          },
        );

        final callA = client.callTool(
          CallToolRequest(
            name: ToolNames.listWidgetPreviews.name,
            arguments: {ParameterNames.root: projectRoot.uri},
          ),
        );
        final callB = client.callTool(
          CallToolRequest(
            name: ToolNames.listWidgetPreviews.name,
            arguments: {ParameterNames.root: symlinkRoot.uri},
          ),
        );

        await pumpEventQueue();
        expect(processManager.startedCommands, hasLength(1));

        // Emit `widget_preview.started` with required service names.
        final startedEvent = jsonEncode([
          {
            'event': 'widget_preview.started',
            'params': {
              'url': 'http://localhost:54321',
              'dtdUri': headlessDtd.uri.toString(),
              'previewService': 'widget-preview-dedup',
              'scaffoldService': 'PreviewScaffold-dedup',
              'projectRoot': _projectPath,
            },
          },
        ]);
        startedProcess.emitStdout('$startedEvent\n');

        final results = await Future.wait([callA, callB]);
        for (final result in results) {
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
        final headlessDtd = await _FakeDtdBroker.start();
        addTearDown(headlessDtd.close);

        headlessDtd.registerPreviewSession(
          previewService: 'widget-preview-inflight',
          scaffoldService: 'PreviewScaffold-inflight',
          projectRoot: _projectPath,
          onListPreviews: (_) => {
            'type': 'PreviewListResponse',
            'previews': <Map<String, Object?>>[],
          },
        );

        var nextPid = 9501;
        late _ControllableProcess currentProcess;
        processManager.onStart(
          [
            sdk.flutterExecutablePath,
            'widget-preview',
            'start',
            '--headless',
            '--machine',
          ],
          (_) {
            currentProcess = _ControllableProcess(
              pid: nextPid++,
              exitOnKill: false,
            );
            return currentProcess;
          },
        );

        // 1. Call stop_widget_preview while cold startup (PID 9501) is still
        // waiting for `widget_preview.started`.
        final pendingList = client.callTool(
          CallToolRequest(
            name: ToolNames.listWidgetPreviews.name,
            arguments: {ParameterNames.root: projectRoot.uri},
          ),
        );
        await pumpEventQueue();
        expect(processManager.startedCommands, hasLength(1));

        final stopInFlight = await client.callTool(
          CallToolRequest(
            name: ToolNames.stopWidgetPreview.name,
            arguments: {ParameterNames.root: projectRoot.uri},
          ),
        );
        expect(stopInFlight.isError, isFalse);
        expect(stopInFlight.structuredContent, {'stopped': true, 'pid': 9501});
        expect(processManager.killedPids, [9501]);

        final cancelledListResult = await pendingList;
        expect(cancelledListResult.isError, isTrue);

        // Even if the killed process emits `widget_preview.started` late before
        // exiting, it must not populate `_headlessSessions`.
        final lateStarted = jsonEncode([
          {
            'event': 'widget_preview.started',
            'params': {
              'url': 'http://localhost:54321',
              'dtdUri': headlessDtd.uri.toString(),
              'previewService': 'widget-preview-inflight',
              'scaffoldService': 'PreviewScaffold-inflight',
              'projectRoot': _projectPath,
            },
          },
        ]);
        currentProcess.emitStdout('$lateStarted\n');
        await pumpEventQueue();

        final stopAfterCancel = await client.callTool(
          CallToolRequest(
            name: ToolNames.stopWidgetPreview.name,
            arguments: {ParameterNames.root: projectRoot.uri},
          ),
        );
        expect(stopAfterCancel.structuredContent, {'stopped': false});

        // 2. Start another cold startup (PID 9502) and verify `shutdown()`
        // immediately kills the in-flight child process.
        final pendingOnShutdown = client.callTool(
          CallToolRequest(
            name: ToolNames.listWidgetPreviews.name,
            arguments: {ParameterNames.root: projectRoot.uri},
          ),
        );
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
        final windowsFs = MemoryFileSystem(style: FileSystemStyle.windows);
        const windowsProjectPath = r'C:\project';
        windowsFs.directory(windowsProjectPath).createSync(recursive: true);

        final windowsHarness = await TestHarness.start(
          inProcess: true,
          processManager: processManager,
          fileSystem: windowsFs,
          sdk: sdk,
          startFakeEditorExtension: false,
          featuresConfig: FeaturesConfiguration(
            enabledNames: {
              FeatureCategory.flutter.name,
              FeatureCategory.dartToolingDaemon.name,
            },
          ),
        );
        final windowsClient =
            windowsHarness.serverConnectionPair.serverConnection;
        final windowsRoot = windowsHarness.rootForPath(windowsProjectPath);
        windowsHarness.mcpClient.addRoot(windowsRoot);

        final dtdBroker = await _FakeDtdBroker.start();
        addTearDown(dtdBroker.close);

        final receivedFileUris = <String?>[];
        dtdBroker.registerPreviewSession(
          previewService: 'widget-preview-win',
          scaffoldService: 'PreviewScaffold-win',
          projectRoot: windowsProjectPath,
          onListPreviews: (params) {
            receivedFileUris.add(params['fileUri'] as String?);
            return {
              'type': 'PreviewListResponse',
              'previews': <Map<String, Object?>>[],
            };
          },
        );

        await windowsClient.callTool(
          CallToolRequest(
            name: DartToolingDaemonSupport.dtdTool.name,
            arguments: {
              ParameterNames.command: DtdCommand.connect,
              ParameterNames.uri: dtdBroker.uri.toString(),
            },
          ),
        );

        for (final inputFileUri in [
          'C:/project/lib/card.dart',
          r'C:\project\lib\card.dart',
          r'lib\card.dart',
          'package:my_app/card.dart',
          'file:///C:/project/lib/card.dart',
        ]) {
          final result = await windowsClient.callTool(
            CallToolRequest(
              name: ToolNames.listWidgetPreviews.name,
              arguments: {
                ParameterNames.root: windowsRoot.uri,
                ParameterNames.fileUri: inputFileUri,
              },
            ),
          );
          expect(result.isError, isNot(true));
        }

        expect(receivedFileUris, [
          'file:///C:/project/lib/card.dart',
          'file:///C:/project/lib/card.dart',
          'file:///C:/project/lib/card.dart',
          'package:my_app/card.dart',
          'file:///C:/project/lib/card.dart',
        ]);
      },
    );

    test('does not spawn duplicate headless session when caller A finishes '
        'while caller B is suspended in tooling-daemon --list', () async {
      final headlessDtd = await _FakeDtdBroker.start();
      addTearDown(headlessDtd.close);

      headlessDtd.registerPreviewSession(
        previewService: 'widget-preview-race',
        scaffoldService: 'PreviewScaffold-race',
        projectRoot: _projectPath,
        onListPreviews: (_) => {
          'type': 'PreviewListResponse',
          'previews': [
            {
              'id': 'package:my_app/card.dart::cardPreview',
              'name': 'Card',
              'hasError': false,
            },
          ],
        },
      );

      var listInvocations = 0;
      final callerBListCompleter = Completer<ProcessResult>();
      processManager.onRun(
        [sdk.dartExecutablePath, 'tooling-daemon', '--list'],
        (_) {
          listInvocations++;
          if (listInvocations == 1) {
            return ProcessResult(100, 0, '', '');
          }
          return callerBListCompleter.future;
        },
      );

      var nextPid = 9601;
      late _ControllableProcess firstProcess;
      processManager.onStart(
        [
          sdk.flutterExecutablePath,
          'widget-preview',
          'start',
          '--headless',
          '--machine',
        ],
        (_) {
          firstProcess = _ControllableProcess(pid: nextPid++);
          return firstProcess;
        },
      );

      // Caller A and Caller B both enter `_resolvePreviewSession`. Caller A's
      // `--list` completes immediately and enters `_startHeadlessSession`,
      // while Caller B stays suspended inside `_discoverActiveDtdUris()`.
      final callA = client.callTool(
        CallToolRequest(
          name: ToolNames.listWidgetPreviews.name,
          arguments: {ParameterNames.root: projectRoot.uri},
        ),
      );
      final callB = client.callTool(
        CallToolRequest(
          name: ToolNames.listWidgetPreviews.name,
          arguments: {ParameterNames.root: projectRoot.uri},
        ),
      );
      await pumpEventQueue();
      expect(listInvocations, 2);
      expect(processManager.startedCommands, hasLength(1));

      // Caller C arrives while Caller A is in `_pendingHeadlessSessions` and
      // joins Step 2 directly without running `dart tooling-daemon --list`.
      final callC = client.callTool(
        CallToolRequest(
          name: ToolNames.listWidgetPreviews.name,
          arguments: {ParameterNames.root: projectRoot.uri},
        ),
      );
      await pumpEventQueue();
      expect(listInvocations, 2);

      // Let Caller A finish `_startHeadlessSession` (populating
      // `_headlessSessions` and clearing `_pendingHeadlessSessions`) before
      // Caller B resumes from `--list`.
      final startedEvent = jsonEncode([
        {
          'event': 'widget_preview.started',
          'params': {
            'url': 'http://localhost:54321',
            'dtdUri': headlessDtd.uri.toString(),
            'previewService': 'widget-preview-race',
            'scaffoldService': 'PreviewScaffold-race',
            'projectRoot': _projectPath,
          },
        },
      ]);
      firstProcess.emitStdout('$startedEvent\n');

      final resultA = await callA;
      final resultC = await callC;
      expect(resultA.isError, isNot(true));
      expect(resultC.isError, isNot(true));

      // Now resume Caller B's `--list` (even listing headlessDtd.uri, which
      // `_discoverActiveDtdUris` filters out as a known headless URI). Caller B
      // must hit the re-checked `_headlessSessions` cache instead of spawning
      // a duplicate process.
      callerBListCompleter.complete(
        ProcessResult(102, 0, '  WS URI: ${headlessDtd.uri}\n', ''),
      );
      final resultB = await callB;
      expect(resultB.isError, isNot(true));
      expect(processManager.startedCommands, hasLength(1));
      expect(processManager.killedPids, isEmpty);
    });

    test('tolerates malformed UTF-8 and stream errors while still evicting on '
        'exit', () async {
      final headlessDtd = await _FakeDtdBroker.start();
      addTearDown(headlessDtd.close);

      headlessDtd.registerPreviewSession(
        previewService: 'widget-preview-utf8',
        scaffoldService: 'PreviewScaffold-utf8',
        projectRoot: _projectPath,
        onListPreviews: (_) => {
          'type': 'PreviewListResponse',
          'previews': <Map<String, Object?>>[],
        },
      );

      var nextPid = 9701;
      late _ControllableProcess activeProcess;
      processManager.onStart(
        [
          sdk.flutterExecutablePath,
          'widget-preview',
          'start',
          '--headless',
          '--machine',
        ],
        (_) {
          final process = _ControllableProcess(pid: nextPid++);
          activeProcess = process;
          final startedEvent = jsonEncode([
            {
              'event': 'widget_preview.started',
              'params': {
                'url': 'http://localhost:54321',
                'dtdUri': headlessDtd.uri.toString(),
                'previewService': 'widget-preview-utf8',
                'scaffoldService': 'PreviewScaffold-utf8',
                'projectRoot': _projectPath,
              },
            },
          ]);
          process
            ..emitRawStdout(const <int>[0xFF, 0xFE, 0x80, 0x0A])
            ..emitStdoutError(StateError('transient stdout error'))
            ..emitStderrError(StateError('transient stderr error'))
            ..emitStdout('$startedEvent\n');
          return process;
        },
      );

      final first = await client.callTool(
        CallToolRequest(
          name: ToolNames.listWidgetPreviews.name,
          arguments: {ParameterNames.root: projectRoot.uri},
        ),
      );
      expect(first.isError, isNot(true));
      expect(processManager.startedCommands, hasLength(1));

      // Exiting after earlier stream errors must still evict the cached
      // session and close its DTD connection cleanly without throwing.
      await activeProcess.completeExit(1);
      await pumpEventQueue();

      final stopAfterExit = await client.callTool(
        CallToolRequest(
          name: ToolNames.stopWidgetPreview.name,
          arguments: {ParameterNames.root: projectRoot.uri},
        ),
      );
      expect(stopAfterExit.structuredContent, {'stopped': false});

      final respawned = await client.callTool(
        CallToolRequest(
          name: ToolNames.listWidgetPreviews.name,
          arguments: {ParameterNames.root: projectRoot.uri},
        ),
      );
      expect(respawned.isError, isNot(true));
      expect(processManager.startedCommands, hasLength(2));
    });

    test('does not cache dead session when process exits during DTD connection '
        'after emitting started event', () async {
      server.stdioDrainTimeout = const Duration(milliseconds: 20);
      final headlessDtd = await _FakeDtdBroker.start();
      addTearDown(headlessDtd.close);

      headlessDtd.registerPreviewSession(
        previewService: 'widget-preview-exit-race',
        scaffoldService: 'PreviewScaffold-exit-race',
        projectRoot: _projectPath,
        onListPreviews: (_) => {
          'type': 'PreviewListResponse',
          'previews': <Map<String, Object?>>[],
        },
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
      processManager.onStart(
        [
          sdk.flutterExecutablePath,
          'widget-preview',
          'start',
          '--headless',
          '--machine',
        ],
        (_) {
          final process = _ControllableProcess(
            pid: nextPid++,
            exitOnKill: false,
          );
          activeProcess = process;
          final startedEvent = jsonEncode([
            {
              'event': 'widget_preview.started',
              'params': {
                'url': 'http://localhost:54321',
                'dtdUri': headlessDtd.uri.toString(),
                'previewService': 'widget-preview-exit-race',
                'scaffoldService': 'PreviewScaffold-exit-race',
                'projectRoot': _projectPath,
              },
            },
          ]);
          process.emitStdout('$startedEvent\n');
          return process;
        },
      );

      final pendingCall = client.callTool(
        CallToolRequest(
          name: ToolNames.listWidgetPreviews.name,
          arguments: {ParameterNames.root: projectRoot.uri},
        ),
      );
      await enteredConnect.future;

      // Child `flutter widget-preview` exits while standalone `dart
      // tooling-daemon` stays alive and keeps inherited stdio pipes open.
      activeProcess.completeExitWithoutClosingPipes(1);
      await pumpEventQueue();
      releaseConnect.complete();

      final failedResult = await pendingCall;
      expect(failedResult.isError, isTrue);
      expect(
        (failedResult.content.single as TextContent).text,
        contains('exited with code 1 during startup'),
      );
      await pumpEventQueue();
      expect(headlessDtd.activeConnectionCount, 0);

      final stopAfterFailedStart = await client.callTool(
        CallToolRequest(
          name: ToolNames.stopWidgetPreview.name,
          arguments: {ParameterNames.root: projectRoot.uri},
        ),
      );
      expect(stopAfterFailedStart.structuredContent, {'stopped': false});

      final retryResult = await client.callTool(
        CallToolRequest(
          name: ToolNames.listWidgetPreviews.name,
          arguments: {ParameterNames.root: projectRoot.uri},
        ),
      );
      expect(retryResult.isError, isNot(true));
      expect(processManager.startedCommands, hasLength(2));
    });

    test('bounds stdio drain wait when exited process leaves grandchild pipes '
        'open', () async {
      server.stdioDrainTimeout = const Duration(milliseconds: 20);
      final headlessDtd = await _FakeDtdBroker.start();
      addTearDown(headlessDtd.close);

      headlessDtd.registerPreviewSession(
        previewService: 'widget-preview-open-pipes',
        scaffoldService: 'PreviewScaffold-open-pipes',
        projectRoot: _projectPath,
        onListPreviews: (_) => {
          'type': 'PreviewListResponse',
          'previews': <Map<String, Object?>>[],
        },
      );

      // 1. Pre-`started` exit with unclosed grandchild stdio pipes must fail
      // after `stdioDrainTimeout` rather than hanging for 90s.
      processManager.onStart(
        [
          sdk.flutterExecutablePath,
          'widget-preview',
          'start',
          '--headless',
          '--machine',
        ],
        (_) {
          return _ControllableProcess(pid: 9901, exitOnKill: false)
            ..emitStderr('Fatal scaffold build error\n')
            ..completeExitWithoutClosingPipes(2);
        },
      );

      final preStartFailure = await client.callTool(
        CallToolRequest(
          name: ToolNames.listWidgetPreviews.name,
          arguments: {ParameterNames.root: projectRoot.uri},
        ),
      );
      expect(preStartFailure.isError, isTrue);
      final failureText = (preStartFailure.content.single as TextContent).text;
      expect(
        failureText,
        contains('exited with code 2 before emitting widget_preview.started'),
      );
      expect(failureText, contains('Fatal scaffold build error'));

      // 2. Post-startup exit with unclosed grandchild pipes must evict the
      // cached session and close DTD immediately without waiting on pipes.
      late _ControllableProcess runningProcess;
      processManager.onStart(
        [
          sdk.flutterExecutablePath,
          'widget-preview',
          'start',
          '--headless',
          '--machine',
        ],
        (_) {
          final startedEvent = jsonEncode([
            {
              'event': 'widget_preview.started',
              'params': {
                'url': 'http://localhost:54321',
                'dtdUri': headlessDtd.uri.toString(),
                'previewService': 'widget-preview-open-pipes',
                'scaffoldService': 'PreviewScaffold-open-pipes',
                'projectRoot': _projectPath,
              },
            },
          ]);
          runningProcess = _ControllableProcess(pid: 9902, exitOnKill: false)
            ..emitStdout('$startedEvent\n');
          return runningProcess;
        },
      );

      final started = await client.callTool(
        CallToolRequest(
          name: ToolNames.listWidgetPreviews.name,
          arguments: {ParameterNames.root: projectRoot.uri},
        ),
      );
      expect(started.isError, isNot(true));
      expect(headlessDtd.activeConnectionCount, 1);

      runningProcess.completeExitWithoutClosingPipes(137);
      await pumpEventQueue();
      expect(headlessDtd.activeConnectionCount, 0);

      final stopAfterCrash = await client.callTool(
        CallToolRequest(
          name: ToolNames.stopWidgetPreview.name,
          arguments: {ParameterNames.root: projectRoot.uri},
        ),
      );
      expect(stopAfterCrash.structuredContent, {'stopped': false});
    });

    test(
      'blocks symlink escapes, NUL bytes, malformed URIs, and unsupported file '
      'authorities while preserving symlinked knownRoots',
      () async {
        // Set up a DTD session on unapproved `/other_project` to verify a
        // symlink escape under `/project` cannot attach to it either.
        final otherDtd = await _FakeDtdBroker.start();
        addTearDown(otherDtd.close);
        otherDtd.registerPreviewSession(
          previewService: 'widget-preview-unapproved',
          scaffoldService: 'PreviewScaffold-unapproved',
          projectRoot: _otherProjectPath,
          onListPreviews: (_) => {
            'type': 'PreviewListResponse',
            'previews': <Map<String, Object?>>[],
          },
        );
        await client.callTool(
          CallToolRequest(
            name: DartToolingDaemonSupport.dtdTool.name,
            arguments: {
              ParameterNames.command: DtdCommand.connect,
              ParameterNames.uri: otherDtd.uri.toString(),
            },
          ),
        );

        // Symlink inside approved `/project` escaping to `/other_project`, plus
        // a dangling symlink escaping to `/other_project/missing`.
        fileSystem.link('$_projectPath/escape').createSync(_otherProjectPath);
        fileSystem
            .link('$_projectPath/dangling_escape')
            .createSync('$_otherProjectPath/missing');

        for (final (toolName, extraArgs) in [
          (ToolNames.listWidgetPreviews.name, const <String, Object?>{}),
          (
            ToolNames.renderWidgetPreview.name,
            const <String, Object?>{'previewId': 'cardPreview'},
          ),
          (ToolNames.stopWidgetPreview.name, const <String, Object?>{}),
        ]) {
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
            expect(
              rejected.isError,
              isTrue,
              reason: 'Expected $toolName to reject root "$badRoot".',
            );
          }
        }
        expect(processManager.startedCommands, isEmpty);

        // Verify that a symlinked `knownRoot` whose real target is NOT itself
        // registered in `knownRoots` (e.g. macOS `/var/folders` -> `/private`)
        // AND an internal symlink within an approved root both succeed.
        const realIsolatedPath = '/private/var/folders/app';
        const symlinkKnownRootPath = '/var/folders/app';
        fileSystem.directory(realIsolatedPath).createSync(recursive: true);
        fileSystem.directory('/var/folders').createSync(recursive: true);
        fileSystem.link(symlinkKnownRootPath).createSync(realIsolatedPath);
        final symlinkKnownRoot = testHarness.rootForPath(symlinkKnownRootPath);
        testHarness.mcpClient.addRoot(symlinkKnownRoot);

        const subPkgRealPath = '$_projectPath/packages/sub_app';
        fileSystem.directory(subPkgRealPath).createSync(recursive: true);
        fileSystem.link('$_projectPath/sub_link').createSync(subPkgRealPath);

        otherDtd
          ..registerPreviewSession(
            previewService: 'widget-preview-symlink-root',
            scaffoldService: 'PreviewScaffold-symlink-root',
            projectRoot: realIsolatedPath,
            onListPreviews: (_) => {
              'type': 'PreviewListResponse',
              'previews': <Map<String, Object?>>[],
            },
          )
          ..registerPreviewSession(
            previewService: 'widget-preview-internal-link',
            scaffoldService: 'PreviewScaffold-internal-link',
            projectRoot: subPkgRealPath,
            onListPreviews: (_) => {
              'type': 'PreviewListResponse',
              'previews': <Map<String, Object?>>[],
            },
          );

        final symlinkRootResult = await client.callTool(
          CallToolRequest(
            name: ToolNames.listWidgetPreviews.name,
            arguments: {ParameterNames.root: symlinkKnownRoot.uri},
          ),
        );
        expect(symlinkRootResult.isError, isNot(true));

        final internalLinkResult = await client.callTool(
          CallToolRequest(
            name: ToolNames.listWidgetPreviews.name,
            arguments: {ParameterNames.root: 'file://$_projectPath/sub_link'},
          ),
        );
        expect(internalLinkResult.isError, isNot(true));
      },
    );

    test(
      'normalizes dot segments and resolves symlinks on fileUri paths and file '
      'URIs while leaving package and dart URIs untouched',
      () async {
        const realRootPath = '/private/tmp/my_app';
        const symlinkRootPath = '/tmp/my_app';
        fileSystem.directory('$realRootPath/lib').createSync(recursive: true);
        fileSystem
            .file('$realRootPath/lib/existing.dart')
            .writeAsStringSync('// preview\n');
        fileSystem
            .directory('$realRootPath/packages/sub/lib')
            .createSync(recursive: true);
        fileSystem
            .link('$realRootPath/pkg_link')
            .createSync('$realRootPath/packages/sub/lib');
        fileSystem.directory('/tmp').createSync(recursive: true);
        fileSystem.link(symlinkRootPath).createSync(realRootPath);

        final symlinkRoot = testHarness.rootForPath(symlinkRootPath);
        testHarness.mcpClient.addRoot(symlinkRoot);

        final dtdBroker = await _FakeDtdBroker.start();
        addTearDown(dtdBroker.close);

        final receivedFileUris = <String?>[];
        dtdBroker.registerPreviewSession(
          previewService: 'widget-preview-fileuri',
          scaffoldService: 'PreviewScaffold-fileuri',
          projectRoot: realRootPath,
          onListPreviews: (params) {
            receivedFileUris.add(params['fileUri'] as String?);
            return {
              'type': 'PreviewListResponse',
              'previews': <Map<String, Object?>>[],
            };
          },
        );

        await client.callTool(
          CallToolRequest(
            name: DartToolingDaemonSupport.dtdTool.name,
            arguments: {
              ParameterNames.command: DtdCommand.connect,
              ParameterNames.uri: dtdBroker.uri.toString(),
            },
          ),
        );

        for (final inputFileUri in [
          'file://$symlinkRootPath/lib/existing.dart',
          'file://$symlinkRootPath/lib/../lib/nonexistent.dart',
          '$symlinkRootPath/lib/../lib/existing.dart',
          '$symlinkRootPath/subdir/missing.dart',
          './lib/../lib/existing.dart',
          'pkg_link/widget.dart',
          'package:my_app/card.dart',
          'dart:ui',
        ]) {
          final result = await client.callTool(
            CallToolRequest(
              name: ToolNames.listWidgetPreviews.name,
              arguments: {
                ParameterNames.root: symlinkRoot.uri,
                ParameterNames.fileUri: inputFileUri,
              },
            ),
          );
          expect(result.isError, isNot(true));
        }

        expect(receivedFileUris, [
          'file://$realRootPath/lib/existing.dart',
          'file://$realRootPath/lib/nonexistent.dart',
          'file://$realRootPath/lib/existing.dart',
          'file://$realRootPath/subdir/missing.dart',
          'file://$realRootPath/lib/existing.dart',
          'file://$realRootPath/packages/sub/lib/widget.dart',
          'package:my_app/card.dart',
          'dart:ui',
        ]);
      },
    );

    test(
      'captures widget_preview.initializing pid, signals distinct wrapper and '
      'tool pids, and terminates Windows process trees via taskkill with '
      'killPid fallback',
      () async {
        final headlessDtd = await _FakeDtdBroker.start();
        addTearDown(headlessDtd.close);

        headlessDtd.registerPreviewSession(
          previewService: 'widget-preview-pid',
          scaffoldService: 'PreviewScaffold-pid',
          projectRoot: _projectPath,
          onListPreviews: (_) => {
            'type': 'PreviewListResponse',
            'previews': <Map<String, Object?>>[],
          },
        );

        // 1. Non-`exec` POSIX wrapper: `process.pid` is 4000 (wrapper) while
        // `widget_preview.initializing` reports `flutter_tools` PID 4500.
        server.isWindows = false;
        processManager.onStart(
          [
            sdk.flutterExecutablePath,
            'widget-preview',
            'start',
            '--headless',
            '--machine',
          ],
          (_) {
            final process = _ControllableProcess(pid: 4000, exitOnKill: false);
            final initEvent = jsonEncode([
              {
                'event': 'widget_preview.initializing',
                'params': {'pid': 4500},
              },
            ]);
            final startedEvent = jsonEncode([
              {
                'event': 'widget_preview.started',
                'params': {
                  'url': 'http://localhost:54321',
                  'dtdUri': headlessDtd.uri.toString(),
                  'previewService': 'widget-preview-pid',
                  'scaffoldService': 'PreviewScaffold-pid',
                  'projectRoot': _projectPath,
                },
              },
            ]);
            process
              ..emitStdout('$initEvent\n')
              ..emitStdout('$startedEvent\n');
            return process;
          },
        );

        final posixList = await client.callTool(
          CallToolRequest(
            name: ToolNames.listWidgetPreviews.name,
            arguments: {ParameterNames.root: projectRoot.uri},
          ),
        );
        expect(posixList.isError, isNot(true));

        final posixStop = await client.callTool(
          CallToolRequest(
            name: ToolNames.stopWidgetPreview.name,
            arguments: {ParameterNames.root: projectRoot.uri},
          ),
        );
        expect(posixStop.isError, isFalse);
        expect(posixStop.structuredContent, {'stopped': true, 'pid': 4500});
        // Signals `flutter_tools` PID 4500 before wrapper PID 4000.
        expect(processManager.killedPids, [4500, 4000]);

        // 2. Windows process tree termination: `taskkill /F /T /PID` succeeds
        // for session #1, and falls back to `killPid` when `taskkill` fails on
        // session #2.
        final windowsSdk = Sdk(
          dartSdkPath: r'C:\path\to\flutter\sdk\bin\cache\dart-sdk',
        );
        final windowsFs = MemoryFileSystem(style: FileSystemStyle.windows);
        const windowsProjectPath = r'C:\project';
        windowsFs.directory(windowsProjectPath).createSync(recursive: true);

        final winProcessManager = _FakeProcessManager()
          ..onRun([
            windowsSdk.dartExecutablePath,
            'tooling-daemon',
            '--list',
          ], (_) => ProcessResult(100, 0, '', ''));
        final windowsHarness = await TestHarness.start(
          inProcess: true,
          processManager: winProcessManager,
          fileSystem: windowsFs,
          sdk: windowsSdk,
          startFakeEditorExtension: false,
          featuresConfig: FeaturesConfiguration(
            enabledNames: {
              FeatureCategory.flutter.name,
              FeatureCategory.dartToolingDaemon.name,
            },
          ),
        );
        windowsHarness.serverConnectionPair.server!.isWindows = true;
        final windowsClient =
            windowsHarness.serverConnectionPair.serverConnection;
        final windowsRoot = windowsHarness.rootForPath(windowsProjectPath);
        windowsHarness.mcpClient.addRoot(windowsRoot);

        headlessDtd.registerPreviewSession(
          previewService: 'widget-preview-win-pid',
          scaffoldService: 'PreviewScaffold-win-pid',
          projectRoot: windowsProjectPath,
          onListPreviews: (_) => {
            'type': 'PreviewListResponse',
            'previews': <Map<String, Object?>>[],
          },
        );

        var nextCmdPid = 5000;
        var nextToolPid = 5500;
        winProcessManager.onStart(
          ['flutter.bat', 'widget-preview', 'start', '--headless', '--machine'],
          (_) {
            final cmdPid = nextCmdPid++;
            final toolPid = nextToolPid++;
            final process = _ControllableProcess(
              pid: cmdPid,
              exitOnKill: false,
            );
            final initEvent = jsonEncode([
              {
                'event': 'widget_preview.initializing',
                'params': {'pid': toolPid},
              },
            ]);
            final startedEvent = jsonEncode([
              {
                'event': 'widget_preview.started',
                'params': {
                  'url': 'http://localhost:54321',
                  'dtdUri': headlessDtd.uri.toString(),
                  'previewService': 'widget-preview-win-pid',
                  'scaffoldService': 'PreviewScaffold-win-pid',
                  'projectRoot': windowsProjectPath,
                },
              },
            ]);
            process
              ..emitStdout('$initEvent\n')
              ..emitStdout('$startedEvent\n');
            return process;
          },
        );

        // Session #1: `taskkill` succeeds (exitCode 0) for both 5500 and 5000.
        final winList1 = await windowsClient.callTool(
          CallToolRequest(
            name: ToolNames.listWidgetPreviews.name,
            arguments: {ParameterNames.root: windowsRoot.uri},
          ),
        );
        expect(winList1.isError, isNot(true));
        expect(winProcessManager.lastStartRunInShell, isTrue);

        final winStop1 = await windowsClient.callTool(
          CallToolRequest(
            name: ToolNames.stopWidgetPreview.name,
            arguments: {ParameterNames.root: windowsRoot.uri},
          ),
        );
        expect(winStop1.isError, isFalse);
        expect(winStop1.structuredContent, {'stopped': true, 'pid': 5500});
        expect(
          winProcessManager.ranCommands,
          containsAll(<List<Object>>[
            ['taskkill', '/F', '/T', '/PID', '5500'],
            ['taskkill', '/F', '/T', '/PID', '5000'],
          ]),
        );
        expect(winProcessManager.killedPids, isEmpty);

        // Session #2: `taskkill` fails (exitCode 1 for 5501, throws for 5001)
        // and falls back to `killPid`.
        winProcessManager
          ..onRun([
            'taskkill',
            '/F',
            '/T',
            '/PID',
            '5501',
          ], (_) => ProcessResult(201, 1, '', 'Access denied'))
          ..onRun([
            'taskkill',
            '/F',
            '/T',
            '/PID',
            '5001',
          ], (_) => throw const ProcessException('taskkill', []));

        final winList2 = await windowsClient.callTool(
          CallToolRequest(
            name: ToolNames.listWidgetPreviews.name,
            arguments: {ParameterNames.root: windowsRoot.uri},
          ),
        );
        expect(winList2.isError, isNot(true));

        final winStop2 = await windowsClient.callTool(
          CallToolRequest(
            name: ToolNames.stopWidgetPreview.name,
            arguments: {ParameterNames.root: windowsRoot.uri},
          ),
        );
        expect(winStop2.isError, isFalse);
        expect(winStop2.structuredContent, {'stopped': true, 'pid': 5501});
        expect(winProcessManager.killedPids, [5501, 5001]);
      },
    );

    test('render_widget_preview with sync: false waits for scaffold connection '
        'and capturePreview registration before capturing', () async {
      server.scaffoldPollInterval = const Duration(milliseconds: 10);
      final dtdBroker = await _FakeDtdBroker.start();
      addTearDown(dtdBroker.close);

      var scaffoldConnected = false;
      var syncCalled = false;
      var captureCalledWhileDisconnected = false;
      dtdBroker.registerPreviewSession(
        previewService: 'widget-preview-cold',
        scaffoldService: 'PreviewScaffold-cold',
        scaffoldStream: 'WidgetPreviewScaffold-cold',
        projectRoot: _projectPath,
        isScaffoldConnected: () => scaffoldConnected,
        onSyncPreviews: (_) {
          syncCalled = true;
          return {'type': 'SyncPreviewsResponse', 'compileSuccess': true};
        },
      );

      processManager.onStart(
        [
          sdk.flutterExecutablePath,
          'widget-preview',
          'start',
          '--headless',
          '--machine',
        ],
        (_) {
          final process = _ControllableProcess(pid: 8401);
          final startedEvent = jsonEncode([
            {
              'event': 'widget_preview.started',
              'params': {
                'url': 'http://localhost:54321',
                'dtdUri': dtdBroker.uri.toString(),
                'previewService': 'widget-preview-cold',
                'scaffoldService': 'PreviewScaffold-cold',
                'projectRoot': _projectPath,
              },
            },
          ]);
          process.emitStdout('$startedEvent\n');
          return process;
        },
      );

      final renderFuture = client.callTool(
        CallToolRequest(
          name: ToolNames.renderWidgetPreview.name,
          arguments: {
            ParameterNames.root: projectRoot.uri,
            ParameterNames.previewId: 'package:my_app/card.dart::cardPreview',
            ParameterNames.sync: false,
          },
        ),
      );

      await pumpEventQueue();
      expect(syncCalled, isFalse);

      // Simulate headless Chrome posting `Connected` slightly before
      // finishing `PreviewScaffold-cold.capturePreview` registration.
      scaffoldConnected = true;
      dtdBroker.postStreamEvent('WidgetPreviewScaffold-cold', 'Connected');
      await pumpEventQueue();

      dtdBroker.registerServiceMethod(
        'PreviewScaffold-cold',
        'capturePreview',
        (_) {
          if (!scaffoldConnected) {
            captureCalledWhileDisconnected = true;
          }
          return {
            'type': 'CapturePreviewResponse',
            'previewId': 'package:my_app/card.dart::cardPreview',
            'name': 'Cold Card',
            'renderedWidth': 320.0,
            'renderedHeight': 180.0,
            'pixelRatio': 1.0,
            'imageBase64': _samplePngBase64,
            'hasErrors': false,
            'diagnostics': <Map<String, Object?>>[],
          };
        },
      );

      final renderResult = await renderFuture;
      expect(syncCalled, isFalse);
      expect(captureCalledWhileDisconnected, isFalse);
      expect(renderResult.isError, isFalse);
      expect(renderResult.content, hasLength(2));
      expect((renderResult.content[1] as ImageContent).data, _samplePngBase64);

      // Also verify timeout when scaffold never connects.
      scaffoldConnected = false;
      dtdBroker.unregisterService('PreviewScaffold-cold');
      server.scaffoldConnectTimeout = const Duration(milliseconds: 35);

      final timeoutResult = await client.callTool(
        CallToolRequest(
          name: ToolNames.renderWidgetPreview.name,
          arguments: {
            ParameterNames.root: projectRoot.uri,
            ParameterNames.previewId: 'package:my_app/card.dart::cardPreview',
            ParameterNames.sync: false,
          },
        ),
      );
      expect(timeoutResult.isError, isTrue);
      expect(
        (timeoutResult.content.single as TextContent).text,
        contains('Timed out after'),
      );
      expect(processManager.startedCommands, hasLength(1));
      expect(processManager.killedPids, isEmpty);
    });

    test(
      'evicts and disposes cached headless session on disappeared '
      'previewService and transport errors while standalone DTD stays open',
      () async {
        final headlessDtd = await _FakeDtdBroker.start();
        addTearDown(headlessDtd.close);

        headlessDtd.registerPreviewSession(
          previewService: 'widget-preview-s1',
          scaffoldService: 'PreviewScaffold-s1',
          projectRoot: _projectPath,
          onListPreviews: (_) => {
            'type': 'PreviewListResponse',
            'previews': [
              {
                'id': 'package:my_app/card.dart::cardPreview',
                'name': 'Session 1',
                'hasError': false,
              },
            ],
          },
        );

        var spawnIndex = 0;
        processManager.onStart(
          [
            sdk.flutterExecutablePath,
            'widget-preview',
            'start',
            '--headless',
            '--machine',
          ],
          (_) {
            spawnIndex++;
            final serviceSuffix = 's$spawnIndex';
            final pid = 8600 + spawnIndex;
            final process = _ControllableProcess(pid: pid, exitOnKill: false);
            final startedEvent = jsonEncode([
              {
                'event': 'widget_preview.started',
                'params': {
                  'url': 'http://localhost:54321',
                  'dtdUri': headlessDtd.uri.toString(),
                  'previewService': 'widget-preview-$serviceSuffix',
                  'scaffoldService': 'PreviewScaffold-$serviceSuffix',
                  'projectRoot': _projectPath,
                },
              },
            ]);
            process.emitStdout('$startedEvent\n');
            return process;
          },
        );

        // 1. Populate warm cache with session #1 (PID 8601).
        final initial = await client.callTool(
          CallToolRequest(
            name: ToolNames.listWidgetPreviews.name,
            arguments: {ParameterNames.root: projectRoot.uri},
          ),
        );
        expect(initial.isError, isNot(true));
        expect(processManager.startedCommands, hasLength(1));
        expect(headlessDtd.activeConnectionCount, 1);

        // 2. Simulate `flutter_tools` exiting unexpectedly
        // (unregistered `widget-preview-s1` -> `-32601` from real DTD) while
        // standalone `dart tooling-daemon` stays open (`!dtd.isClosed`) and
        // wrapper process 8601 has not exited yet.
        headlessDtd.unregisterService('widget-preview-s1');

        final disappeared = await client.callTool(
          CallToolRequest(
            name: ToolNames.listWidgetPreviews.name,
            arguments: {ParameterNames.root: projectRoot.uri},
          ),
        );
        expect(disappeared.isError, isTrue);
        expect(
          (disappeared.content.single as TextContent).text,
          contains('${RpcErrorCodes.kMethodNotFound}'),
        );
        // Cached session #1 and failed single-recovery attempt #2 must be
        // evicted, closed, and terminated.
        await pumpEventQueue();
        expect(headlessDtd.activeConnectionCount, 0);
        expect(processManager.killedPids, [8601, 8602]);

        // 3. Subsequent call for the same root must NOT stay poisoned; it must
        // spawn healthy session #3 (PID 8603) and succeed.
        headlessDtd.registerPreviewSession(
          previewService: 'widget-preview-s3',
          scaffoldService: 'PreviewScaffold-s3',
          projectRoot: _projectPath,
          onListPreviews: (_) => {
            'type': 'PreviewListResponse',
            'previews': [
              {
                'id': 'package:my_app/card.dart::cardPreview',
                'name': 'Session 3',
                'hasError': false,
              },
            ],
          },
          onCapturePreview: (_) async {
            // Drop transport mid-RPC to exercise transport-error eviction.
            await headlessDtd.disconnectClients();
            return {
              'type': 'CapturePreviewResponse',
              'previewId': 'package:my_app/card.dart::cardPreview',
              'hasErrors': false,
              'diagnostics': <Map<String, Object?>>[],
            };
          },
        );

        final recovered = await client.callTool(
          CallToolRequest(
            name: ToolNames.listWidgetPreviews.name,
            arguments: {ParameterNames.root: projectRoot.uri},
          ),
        );
        expect(recovered.isError, isNot(true));
        expect(processManager.startedCommands, hasLength(3));

        // 4. Abrupt DTD transport disconnect during `capturePreview` must also
        // evict and dispose session #3 (PID 8603) and retry #4 (PID 8604).
        final transportFailed = await client.callTool(
          CallToolRequest(
            name: ToolNames.renderWidgetPreview.name,
            arguments: {
              ParameterNames.root: projectRoot.uri,
              ParameterNames.previewId: 'package:my_app/card.dart::cardPreview',
              ParameterNames.sync: false,
            },
          ),
        );
        expect(transportFailed.isError, isTrue);
        await pumpEventQueue();
        expect(processManager.killedPids, [8601, 8602, 8603, 8604]);

        headlessDtd.registerPreviewSession(
          previewService: 'widget-preview-s5',
          scaffoldService: 'PreviewScaffold-s5',
          projectRoot: _projectPath,
          onListPreviews: (_) => {
            'type': 'PreviewListResponse',
            'previews': <Map<String, Object?>>[],
          },
        );
        final afterTransportRecovery = await client.callTool(
          CallToolRequest(
            name: ToolNames.listWidgetPreviews.name,
            arguments: {ParameterNames.root: projectRoot.uri},
          ),
        );
        expect(afterTransportRecovery.isError, isNot(true));
        expect(processManager.startedCommands, hasLength(5));
      },
    );

    test('exposes MCP App viewer resource and attaches ui metadata to '
        'render_widget_preview', () async {
      final toolsResult = await client.listTools(ListToolsRequest());
      final renderTool = toolsResult.tools.singleWhere(
        (tool) => tool.name == ToolNames.renderWidgetPreview.name,
      );
      expect(renderTool.inputSchema.required, [ParameterNames.root]);
      expect((renderTool as Map<String, Object?>)['_meta'], {
        'ui': {'resourceUri': WidgetPreviewSupport.widgetPreviewViewerUri},
      });

      final resourcesResult = await client.listResources(
        ListResourcesRequest(),
      );
      final viewerResource = resourcesResult.resources.singleWhere(
        (resource) =>
            resource.uri == WidgetPreviewSupport.widgetPreviewViewerUri,
      );
      expect(viewerResource.uri, 'ui://widget-preview/viewer.html');
      expect(viewerResource.mimeType, 'text/html;profile=mcp-app');
      expect(viewerResource.meta, {
        'ui': {'prefersBorder': false},
      });

      final readResult = await client.readResource(
        ReadResourceRequest(uri: WidgetPreviewSupport.widgetPreviewViewerUri),
      );
      expect(readResult.contents, hasLength(1));
      final content = readResult.contents.single;
      expect(content.isText, isTrue);
      final textContent = content as TextResourceContents;
      expect(textContent.uri, 'ui://widget-preview/viewer.html');
      expect(textContent.mimeType, 'text/html;profile=mcp-app');
      expect(textContent.meta, {
        'ui': {'prefersBorder': false},
      });
      expect(textContent.text, isNotEmpty);
      expect(
        textContent.text,
        allOf([
          contains('<!DOCTYPE html>'),
          contains('ui/initialize'),
          contains('ui/notifications/initialized'),
          contains('ui/notifications/tool-input'),
          contains('ui/notifications/tool-result'),
          contains('ui/notifications/host-context-changed'),
          contains('ui/notifications/size-changed'),
          contains('ui/resource-teardown'),
          contains('ui/update-model-context'),
          contains('ui/message'),
          contains('ui/open-link'),
          contains('LIVE_PANE_RPC'),
          contains('buildLivePaneUri'),
          contains('openLivePreview'),
          contains('list_widget_previews'),
          contains('render_widget_preview'),
          contains('sync: false'),
          contains('normalizeFileRootUri'),
          contains('--color-background-primary'),
          contains('--color-background-secondary'),
          contains('--color-text-primary'),
          contains('--color-text-secondary'),
          contains('--color-border-primary'),
          contains('--font-sans'),
          contains('ResizeObserver'),
          contains('680'),
          contains(
            '<div id="stage-message" class="stage-message" hidden>'
            'Waiting for widget preview result...</div>',
          ),
          contains('img.decode()'),
          contains("previewImg.addEventListener('load', reportSizeChanged)"),
          contains("ALL_PREVIEWS_ID = '*'"),
          contains('id="all-previews-btn"'),
          contains('id="gallery-root"'),
          contains('.stage.gallery-mode'),
          contains('max-height: 500px; overflow-y: auto'),
          contains(
            'repeat(auto-fill, minmax(var(--wp-gallery-col-min, 210px), 1fr))',
          ),
          contains('gallery-card'),
          contains('All Previews ('),
          contains('lazyFetchDeferredThumbnails'),
          contains('captureSkipped'),
          contains('refreshGalleryDiagnosticsFromSnapshot'),
          contains('thumbnailFetchError'),
          contains('Thumbnail unavailable'),
          contains('focusCachedGalleryItem'),
          contains('restoreGalleryFromSnapshot'),
          contains('Interact Live (60fps)'),
          contains('Attach to Chat'),
          contains('Send'),
          contains('save_widget_preview_selection'),
          contains('widget-preview://selection/latest'),
        ]),
      );
    });

    test(
      'round-trips structuredContent root back into list_widget_previews and '
      'render_widget_preview including symlinked roots',
      () async {
        const realPath = '/private/var/folders/mcp_app_rt';
        const symlinkPath = '/var/folders/mcp_app_rt';
        fileSystem.directory(realPath).createSync(recursive: true);
        fileSystem.directory('/var/folders').createSync(recursive: true);
        fileSystem.link(symlinkPath).createSync(realPath);
        final symlinkRoot = testHarness.rootForPath(symlinkPath);
        testHarness.mcpClient.addRoot(symlinkRoot);

        final dtdBroker = await _FakeDtdBroker.start();
        addTearDown(dtdBroker.close);

        dtdBroker.registerPreviewSession(
          previewService: 'widget-preview-roundtrip',
          scaffoldService: 'PreviewScaffold-roundtrip',
          projectRoot: realPath,
          onListPreviews: (_) => {
            'type': 'PreviewListResponse',
            'previews': [
              {
                'id': 'package:my_app/card.dart::cardPreview',
                'name': 'Card',
                'hasError': false,
              },
            ],
          },
          onSyncPreviews: (_) => {
            'type': 'SyncPreviewsResponse',
            'compileSuccess': true,
          },
          onCapturePreview: (params) => {
            'type': 'CapturePreviewResponse',
            'previewId': 'package:my_app/card.dart::cardPreview',
            'name': 'Card',
            'renderedWidth': 320.0,
            'renderedHeight': 240.0,
            'pixelRatio': 1.0,
            'brightness': params['brightness'] ?? 'light',
            'imageBase64': _samplePngBase64,
            'hasErrors': false,
            'diagnostics': <Map<String, Object?>>[],
          },
        );

        await client.callTool(
          CallToolRequest(
            name: DartToolingDaemonSupport.dtdTool.name,
            arguments: {
              ParameterNames.command: DtdCommand.connect,
              ParameterNames.uri: dtdBroker.uri.toString(),
            },
          ),
        );

        final initialResult = await client.callTool(
          CallToolRequest(
            name: ToolNames.renderWidgetPreview.name,
            arguments: {
              ParameterNames.root: symlinkRoot.uri,
              ParameterNames.previewId: 'package:my_app/card.dart::cardPreview',
            },
          ),
        );
        expect(initialResult.isError, isFalse);
        final roundTripRoot =
            initialResult.structuredContent![ParameterNames.root] as String;
        expect(roundTripRoot, symlinkRoot.uri);

        final listResult = await client.callTool(
          CallToolRequest(
            name: ToolNames.listWidgetPreviews.name,
            arguments: {
              ParameterNames.root: roundTripRoot,
              ParameterNames.sync: false,
            },
          ),
        );
        expect(listResult.isError, isNot(true));
        expect(
          (listResult.content.single as TextContent).text,
          contains('cardPreview'),
        );

        final rerenderResult = await client.callTool(
          CallToolRequest(
            name: ToolNames.renderWidgetPreview.name,
            arguments: {
              ParameterNames.root: roundTripRoot,
              ParameterNames.previewId: 'package:my_app/card.dart::cardPreview',
              ParameterNames.brightness: 'dark',
              ParameterNames.sync: false,
            },
          ),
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
      final dtdBroker = await _FakeDtdBroker.start();
      addTearDown(dtdBroker.close);

      dtdBroker.registerPreviewSession(
        previewService: 'widget-preview-meta-disconnect',
        scaffoldService: 'PreviewScaffold-meta-disconnect',
        projectRoot: _projectPath,
        onSyncPreviews: (_) => {
          'type': 'SyncPreviewsResponse',
          'compileSuccess': true,
        },
        onCapturePreview: (_) => {
          'type': 'CapturePreviewResponse',
          'previewId': 'package:my_app/card.dart::cardPreview',
          'name': 'Card',
          'renderedWidth': 200.0,
          'renderedHeight': 100.0,
          'pixelRatio': 1.0,
          'imageBase64': _samplePngBase64,
          'unchangedFromPrevious': false,
          'hasErrors': false,
          'diagnostics': <Map<String, Object?>>[],
        },
      );
      var serviceInfoCalls = 0;
      dtdBroker.registerServiceMethod(
        'widget-preview-meta-disconnect',
        'getServiceInfo',
        (_) async {
          serviceInfoCalls++;
          if (serviceInfoCalls == 1) {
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
          // Drop DTD peers while getServiceInfo is in flight so
          // session.dtd.call throws StateError.
          await dtdBroker.disconnectClients();
          return <String, Object?>{};
        },
      );

      await client.callTool(
        CallToolRequest(
          name: DartToolingDaemonSupport.dtdTool.name,
          arguments: {
            ParameterNames.command: DtdCommand.connect,
            ParameterNames.uri: dtdBroker.uri.toString(),
          },
        ),
      );

      final result = await client.callTool(
        CallToolRequest(
          name: ToolNames.renderWidgetPreview.name,
          arguments: {
            ParameterNames.root: projectRoot.uri,
            ParameterNames.previewId: 'package:my_app/card.dart::cardPreview',
          },
        ),
      );
      expect(serviceInfoCalls, 2);
      expect(result.isError, isFalse);
      expect(result.content, hasLength(2));
      expect(result.content[1].isImage, isTrue);
      expect(result.structuredContent!['imageBase64'], _samplePngBase64);
      expect(result.structuredContent, isNot(contains('webPreviewUri')));
    });

    test(
      'render_widget_preview gallery mode renders all previews when previewId '
      'is omitted, blank, or "*" and handles empty or compile-error workspaces',
      () async {
        final dtdBroker = await _FakeDtdBroker.start();
        addTearDown(dtdBroker.close);

        var syncCalls = 0;
        final listParamsLog = <Map<String, Object?>>[];
        final capturedIds = <String>[];
        var compileSuccess = true;
        var currentPreviews = <Map<String, Object?>>[
          {
            'id': 'package:my_app/cards.dart::primaryCard',
            'functionName': 'primaryCard',
            'name': 'Primary Card',
            'group': 'Cards',
            'width': 320.0,
            'height': 180.0,
            'brightness': 'light',
            'hasError': false,
          },
          {
            'id': 'package:my_app/badges.dart::statusBadge',
            'functionName': 'statusBadge',
            'name': 'Status Badge',
            'group': 'Badges',
            'width': 160.0,
            'height': 48.0,
            'brightness': 'light',
            'hasError': false,
          },
        ];

        dtdBroker.registerPreviewSession(
          previewService: 'widget-preview-gallery',
          scaffoldService: 'PreviewScaffold-gallery',
          projectRoot: _projectPath,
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
            return {'type': 'PreviewListResponse', 'previews': currentPreviews};
          },
          onCapturePreview: (params) {
            final id = params['previewId'] as String;
            capturedIds.add(id);
            final isCard = id.endsWith('primaryCard');
            return {
              'type': 'CapturePreviewResponse',
              'previewId': id,
              'name': isCard ? 'Primary Card' : 'Status Badge',
              'renderedWidth': (params['width'] as num?)?.toDouble() ?? 320.0,
              'renderedHeight': (params['height'] as num?)?.toDouble() ?? 180.0,
              'pixelRatio': (params['pixelRatio'] as num?)?.toDouble() ?? 1.0,
              'brightness': params['brightness'] ?? 'light',
              'textScaleFactor':
                  (params['textScaleFactor'] as num?)?.toDouble() ?? 1.0,
              'imageBase64': 'data:image/png;base64,$_samplePngBase64',
              'hasErrors': false,
              'diagnostics': <Map<String, Object?>>[],
            };
          },
        );

        await client.callTool(
          CallToolRequest(
            name: DartToolingDaemonSupport.dtdTool.name,
            arguments: {
              ParameterNames.command: DtdCommand.connect,
              ParameterNames.uri: dtdBroker.uri.toString(),
            },
          ),
        );

        for (final previewIdArg in <String?>[null, '   ', '*']) {
          capturedIds.clear();
          final result = await client.callTool(
            CallToolRequest(
              name: ToolNames.renderWidgetPreview.name,
              arguments: {
                ParameterNames.root: projectRoot.uri,
                ParameterNames.previewId: ?previewIdArg,
                ParameterNames.width: 375,
                ParameterNames.height: 220,
                ParameterNames.devicePixelRatio: 2.0,
                ParameterNames.brightness: 'dark',
                ParameterNames.textScaleFactor: 1.3,
              },
            ),
          );

          expect(result.isError, isFalse);
          // Gallery mode omits duplicate Content.image blocks to keep payload
          // compact.
          expect(result.content, hasLength(1));
          expect(result.content.single.isText, isTrue);
          expect(
            (result.content.single as TextContent).text,
            contains('Rendered 2 widget previews (2 clean, 0 with errors):'),
          );
          expect(capturedIds, [
            'package:my_app/cards.dart::primaryCard',
            'package:my_app/badges.dart::statusBadge',
          ]);

          final sc = result.structuredContent!;
          expect(sc['root'], projectRoot.uri);
          expect(sc['previewId'], '*');
          expect(sc['isGallery'], isTrue);
          expect(sc['totalCount'], 2);
          expect(sc['errorCount'], 0);
          expect(sc['width'], 375.0);
          expect(sc['height'], 220.0);
          expect(sc['pixelRatio'], 2.0);
          expect(sc['brightness'], 'dark');
          expect(sc['textScaleFactor'], 1.3);
          expect(sc['hasErrors'], isFalse);
          expect(sc['webPreviewUri'], 'http://localhost:54321');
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

        // Empty workspace succeeds without requiring capturePreview calls.
        currentPreviews = const <Map<String, Object?>>[];
        dtdBroker.unregisterService('PreviewScaffold-gallery');
        final emptyResult = await client.callTool(
          CallToolRequest(
            name: ToolNames.renderWidgetPreview.name,
            arguments: {ParameterNames.root: projectRoot.uri},
          ),
        );
        expect(emptyResult.isError, isFalse);
        expect(emptyResult.structuredContent!['isGallery'], isTrue);
        expect(emptyResult.structuredContent!['previewId'], '*');
        expect(emptyResult.structuredContent!['totalCount'], 0);
        expect(emptyResult.structuredContent!['previews'], isEmpty);

        // Compile failure during syncPreviews returns gallery compile error.
        compileSuccess = false;
        final compileErrResult = await client.callTool(
          CallToolRequest(
            name: ToolNames.renderWidgetPreview.name,
            arguments: {
              ParameterNames.root: projectRoot.uri,
              ParameterNames.brightness: 'light',
            },
          ),
        );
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
      final dtdBroker = await _FakeDtdBroker.start();
      addTearDown(dtdBroker.close);

      final capturedIds = <String>[];
      dtdBroker.registerPreviewSession(
        previewService: 'widget-preview-mixed',
        scaffoldService: 'PreviewScaffold-mixed',
        projectRoot: _projectPath,
        onSyncPreviews: (_) => {
          'type': 'SyncPreviewsResponse',
          'compileSuccess': true,
        },
        onListPreviews: (_) => {
          'type': 'PreviewListResponse',
          'previews': [
            {
              'id': 'package:my_app/a.dart::healthyPreview',
              'functionName': 'healthyPreview',
              'name': 'Healthy',
              'group': 'Core',
              'hasError': false,
            },
            {
              'id': 'package:my_app/b.dart::compileBrokenPreview',
              'functionName': 'compileBrokenPreview',
              'name': 'Compile Broken',
              'group': 'Core',
              'hasError': true,
              'errorMessage': 'Preview argument must be a public constant.',
            },
            {
              'id': 'package:my_app/c.dart::overflowPreview',
              'functionName': 'overflowPreview',
              'name': 'Overflowing',
              'group': 'Edge',
              'hasError': false,
            },
            {
              'id': 'package:my_app/d.dart::rpcBrokenPreview',
              'functionName': 'rpcBrokenPreview',
              'name': 'RPC Broken',
              'group': 'Edge',
              'hasError': false,
            },
          ],
        },
        onCapturePreview: (params) {
          final id = params['previewId'] as String;
          capturedIds.add(id);
          if (id.endsWith('rpcBrokenPreview')) {
            throw RpcException(101, 'Preview "$id" disappeared mid-render.');
          }
          final isOverflow = id.endsWith('overflowPreview');
          return {
            'type': 'CapturePreviewResponse',
            'previewId': id,
            'name': isOverflow ? 'Overflowing' : 'Healthy',
            'renderedWidth': 300.0,
            'renderedHeight': 150.0,
            'pixelRatio': 1.0,
            'imageBase64': _samplePngBase64,
            'hasErrors': isOverflow,
            'diagnostics': isOverflow
                ? [
                    {
                      'phase': 'paint',
                      'kind': 'overflow',
                      'summary': 'A RenderFlex overflowed by 24 pixels.',
                      'overflowPixels': 24.0,
                    },
                  ]
                : <Map<String, Object?>>[],
          };
        },
      );

      await client.callTool(
        CallToolRequest(
          name: DartToolingDaemonSupport.dtdTool.name,
          arguments: {
            ParameterNames.command: DtdCommand.connect,
            ParameterNames.uri: dtdBroker.uri.toString(),
          },
        ),
      );

      final result = await client.callTool(
        CallToolRequest(
          name: ToolNames.renderWidgetPreview.name,
          arguments: {
            ParameterNames.root: projectRoot.uri,
            ParameterNames.previewId: '*',
          },
        ),
      );

      expect(result.isError, isTrue);
      expect(capturedIds, [
        'package:my_app/a.dart::healthyPreview',
        'package:my_app/c.dart::overflowPreview',
        'package:my_app/d.dart::rpcBrokenPreview',
      ]);
      expect(
        (result.content.single as TextContent).text,
        contains('Rendered 4 widget previews (1 clean, 3 with errors):'),
      );

      final sc = result.structuredContent!;
      expect(sc['isGallery'], isTrue);
      expect(sc['totalCount'], 4);
      expect(sc['errorCount'], 3);
      expect(sc['hasErrors'], isTrue);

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
        final dtdBroker = await _FakeDtdBroker.start();
        addTearDown(dtdBroker.close);

        final chunk400k = 'A' * 400_000;
        final chunk300k = 'B' * 300_000;
        final receivedIncludeImage = <String, bool?>{};

        dtdBroker.registerPreviewSession(
          previewService: 'widget-preview-budget',
          scaffoldService: 'PreviewScaffold-budget',
          projectRoot: _projectPath,
          onSyncPreviews: (_) => {
            'type': 'SyncPreviewsResponse',
            'compileSuccess': true,
          },
          onListPreviews: (_) => {
            'type': 'PreviewListResponse',
            'previews': [
              {'id': 'package:my_app/p.dart::p1', 'name': 'P1'},
              {'id': 'package:my_app/p.dart::p2', 'name': 'P2'},
              {'id': 'package:my_app/p.dart::p3', 'name': 'P3'},
              {'id': 'package:my_app/p.dart::p4BuildErr', 'name': 'P4'},
            ],
          },
          onCapturePreview: (params) {
            final id = params['previewId'] as String;
            final includeImg = params['includeImage'] as bool?;
            receivedIncludeImage[id] = includeImg;
            if (id.endsWith('p4BuildErr')) {
              return {
                'type': 'CapturePreviewResponse',
                'previewId': id,
                'renderedWidth': 375.0,
                'renderedHeight': 240.0,
                'pixelRatio': 2.0,
                'imageBase64': null,
                'hasErrors': true,
                'diagnostics': [
                  {
                    'phase': 'build',
                    'kind': 'exception',
                    'summary': 'Null check operator used on a null value',
                  },
                ],
              };
            }
            final payload = switch (id) {
              'package:my_app/p.dart::p1' => 'data:image/png;base64,$chunk400k',
              'package:my_app/p.dart::p2' => chunk300k,
              _ => 'SHOULD_NOT_BE_REQUESTED',
            };
            return {
              'type': 'CapturePreviewResponse',
              'previewId': id,
              'renderedWidth': 375.0,
              'renderedHeight': 240.0,
              'pixelRatio': 2.0,
              'imageBase64': includeImg == true ? payload : null,
              'hasErrors': false,
              'diagnostics': <Map<String, Object?>>[],
            };
          },
        );

        await client.callTool(
          CallToolRequest(
            name: DartToolingDaemonSupport.dtdTool.name,
            arguments: {
              ParameterNames.command: DtdCommand.connect,
              ParameterNames.uri: dtdBroker.uri.toString(),
            },
          ),
        );

        final result = await client.callTool(
          CallToolRequest(
            name: ToolNames.renderWidgetPreview.name,
            arguments: {ParameterNames.root: projectRoot.uri},
          ),
        );

        expect(result.isError, isTrue);
        expect(receivedIncludeImage, {
          'package:my_app/p.dart::p1': true,
          'package:my_app/p.dart::p2': true,
          // Budget exhausted after p2 overflow -> includeImage: false!
          'package:my_app/p.dart::p3': false,
          'package:my_app/p.dart::p4BuildErr': false,
        });
        expect(
          (result.content.single as TextContent).text,
          contains('2 thumbnail(s) deferred to viewer'),
        );

        final items = (result.structuredContent!['previews'] as List<Object?>)
            .cast<Map<String, Object?>>();
        // 400k <= 650k -> inlined.
        expect(items[0]['imageBase64'], chunk400k);
        expect(items[0], isNot(contains('imageDeferred')));
        // 400k + 300k = 700k > 650k -> deferred, exhausting remaining budget.
        expect(items[1], isNot(contains('imageBase64')));
        expect(items[1]['imageDeferred'], isTrue);
        expect(items[1]['renderedWidth'], 375.0);
        expect(items[1]['renderedHeight'], 240.0);
        // p3 captured with includeImage: false -> dimensions preserved &
        // imageDeferred: true without encoding PNG twice!
        expect(items[2], isNot(contains('imageBase64')));
        expect(items[2]['imageDeferred'], isTrue);
        expect(items[2]['renderedWidth'], 375.0);
        expect(items[2]['renderedHeight'], 240.0);
        // p4BuildErr captured with includeImage: false -> build error preserved
        // and not marked imageDeferred.
        expect(items[3]['hasErrors'], isTrue);
        expect(items[3], isNot(contains('imageDeferred')));

        expect(jsonEncode(result).length, lessThan(1024 * 1024));

        // Verify galleryCaptureTimeout defers remaining captures without
        // invoking capturePreview.
        receivedIncludeImage.clear();
        server.galleryCaptureTimeout = Duration.zero;
        final deadlineResult = await client.callTool(
          CallToolRequest(
            name: ToolNames.renderWidgetPreview.name,
            arguments: {ParameterNames.root: projectRoot.uri},
          ),
        );
        expect(receivedIncludeImage, isEmpty);
        expect(deadlineResult.isError, isFalse);
        final deadlineText =
            (deadlineResult.content.single as TextContent).text;
        expect(
          deadlineText,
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
        // Case 1: Active DTD has a legacy `widget-preview` service without
        // `getServiceInfo` while `<projectRoot>/.widget_preview/` exists.
        fileSystem.directory('$_projectPath/.widget_preview').createSync();
        final legacyDtd = await _FakeDtdBroker.start();
        addTearDown(legacyDtd.close);
        legacyDtd.registerServiceMethod(
          'widget-preview-legacy',
          'legacyOnlyMethod',
          (_) => <String, Object?>{'type': 'Success'},
        );

        await client.callTool(
          CallToolRequest(
            name: DartToolingDaemonSupport.dtdTool.name,
            arguments: {
              ParameterNames.command: DtdCommand.connect,
              ParameterNames.uri: legacyDtd.uri.toString(),
            },
          ),
        );

        final legacyResult = await client.callTool(
          CallToolRequest(
            name: ToolNames.listWidgetPreviews.name,
            arguments: {ParameterNames.root: projectRoot.uri},
          ),
        );
        expect(legacyResult.isError, isTrue);
        expect(
          (legacyResult.content.single as TextContent).text,
          contains('Requires Flutter >= 3.50'),
        );
        // Must NOT spawn a colliding headless daemon.
        expect(processManager.startedCommands, isEmpty);

        // Case 2: `getServiceInfo` matches `projectRoot`, but `capturePreview`
        // fails with JSON-RPC `-32601 Method not found`.
        final partialDtd = await _FakeDtdBroker.start();
        addTearDown(partialDtd.close);
        partialDtd.registerPreviewSession(
          previewService: 'widget-preview-partial',
          scaffoldService: 'PreviewScaffold-partial',
          projectRoot: _projectPath,
          onSyncPreviews: (_) => {
            'type': 'SyncPreviewsResponse',
            'compileSuccess': true,
          },
          onCapturePreview: (_) =>
              throw RpcException.methodNotFound('capturePreview'),
        );

        final dtdUri = partialDtd.uri.toString();
        processManager.onRun([
          sdk.dartExecutablePath,
          'tooling-daemon',
          '--list',
        ], (_) => ProcessResult(101, 0, 'WS URI: $dtdUri\n', ''));

        // Disconnect legacy DTD first by closing it so `--list` probes
        // `partialDtd`.
        await legacyDtd.close();

        final captureUnsupported = await client.callTool(
          CallToolRequest(
            name: ToolNames.renderWidgetPreview.name,
            arguments: {
              ParameterNames.root: projectRoot.uri,
              ParameterNames.previewId: 'package:my_app/card.dart::cardPreview',
            },
          ),
        );
        expect(captureUnsupported.isError, isTrue);
        expect(
          (captureUnsupported.content.single as TextContent).text,
          contains('Requires Flutter >= 3.50'),
        );
        expect(processManager.startedCommands, isEmpty);
      },
    );

    test(
      'kills child process and returns Requires Flutter >= 3.50 when spawned '
      'CLI exits on unknown --headless flag or omits dtdUri',
      () async {
        // Case 1: `flutter widget-preview start --headless --machine` exits
        // with unknown option `--headless`.
        processManager.onStart(
          [
            sdk.flutterExecutablePath,
            'widget-preview',
            'start',
            '--headless',
            '--machine',
          ],
          (_) {
            final proc = _ControllableProcess(pid: 9101);
            proc.emitStderr('Could not find an option named "--headless".\n');
            unawaited(proc.completeExit(64));
            return proc;
          },
        );

        final unknownFlagResult = await client.callTool(
          CallToolRequest(
            name: ToolNames.listWidgetPreviews.name,
            arguments: {ParameterNames.root: projectRoot.uri},
          ),
        );
        expect(unknownFlagResult.isError, isTrue);
        expect(
          (unknownFlagResult.content.single as TextContent).text,
          contains('Requires Flutter >= 3.50'),
        );

        // Case 2: `widget_preview.started` lacks `dtdUri` -> kills child
        // process immediately and returns `Requires Flutter >= 3.50`.
        late _ControllableProcess missingDtdProc;
        processManager.onStart(
          [
            sdk.flutterExecutablePath,
            'widget-preview',
            'start',
            '--headless',
            '--machine',
          ],
          (_) {
            missingDtdProc = _ControllableProcess(pid: 9102, exitOnKill: false);
            final event = jsonEncode([
              {
                'event': 'widget_preview.started',
                'params': {'url': 'http://localhost:54321'},
              },
            ]);
            missingDtdProc.emitStdout('$event\n');
            return missingDtdProc;
          },
        );

        final missingDtdResult = await client.callTool(
          CallToolRequest(
            name: ToolNames.listWidgetPreviews.name,
            arguments: {ParameterNames.root: projectRoot.uri},
          ),
        );
        expect(missingDtdResult.isError, isTrue);
        expect(
          (missingDtdResult.content.single as TextContent).text,
          contains('Requires Flutter >= 3.50'),
        );
        expect(processManager.killedPids, contains(9102));
      },
    );

    test('auto-recovers warm ownsProcess session on kServiceDisappeared and '
        'TimeoutException, and never kills external sessions', () async {
      // Part 1: Warm ownsProcess == true session fails with
      // RpcException(112, kServiceDisappeared) on first call -> evicts,
      // kills, respawns once, and succeeds on retry.
      final headlessDtd = await _FakeDtdBroker.start();
      addTearDown(headlessDtd.close);

      headlessDtd.registerPreviewSession(
        previewService: 'widget-preview-warm1',
        scaffoldService: 'PreviewScaffold-warm1',
        projectRoot: _projectPath,
        onListPreviews: (_) => {
          'type': 'PreviewListResponse',
          'previews': <Map<String, Object?>>[],
        },
      );

      var spawnCount = 0;
      processManager.onStart(
        [
          sdk.flutterExecutablePath,
          'widget-preview',
          'start',
          '--headless',
          '--machine',
        ],
        (_) {
          spawnCount++;
          final suffix = 'warm$spawnCount';
          final proc = _ControllableProcess(
            pid: 9200 + spawnCount,
            exitOnKill: false,
          );
          final event = jsonEncode([
            {
              'event': 'widget_preview.started',
              'params': {
                'appUrl': 'http://localhost:55555',
                'dtdUri': headlessDtd.uri.toString(),
                'previewService': 'widget-preview-$suffix',
                'scaffoldService': 'PreviewScaffold-$suffix',
              },
            },
          ]);
          proc.emitStdout('$event\n');
          return proc;
        },
      );

      // Warm up session #1 (PID 9201).
      final warmup = await client.callTool(
        CallToolRequest(
          name: ToolNames.listWidgetPreviews.name,
          arguments: {ParameterNames.root: projectRoot.uri},
        ),
      );
      expect(warmup.isError, isNot(true));
      expect(processManager.startedCommands, hasLength(1));

      // Simulate hung/disappeared service #1 while #2 is ready on respawn.
      headlessDtd.unregisterService('widget-preview-warm1');
      headlessDtd.registerPreviewSession(
        previewService: 'widget-preview-warm2',
        scaffoldService: 'PreviewScaffold-warm2',
        projectRoot: _projectPath,
        onSyncPreviews: (_) => {
          'type': 'SyncPreviewsResponse',
          'compileSuccess': true,
        },
        onCapturePreview: (_) => {
          'type': 'CapturePreviewResponse',
          'previewId': 'package:my_app/card.dart::cardPreview',
          'renderedWidth': 200.0,
          'renderedHeight': 100.0,
          'pixelRatio': 1.0,
          'imageBase64': _samplePngBase64,
          'unchangedFromPrevious': false,
          'hasErrors': false,
          'diagnostics': <Map<String, Object?>>[],
        },
      );

      final recovered = await client.callTool(
        CallToolRequest(
          name: ToolNames.renderWidgetPreview.name,
          arguments: {
            ParameterNames.root: projectRoot.uri,
            ParameterNames.previewId: 'package:my_app/card.dart::cardPreview',
            ParameterNames.brightness: 'dark',
          },
        ),
      );
      expect(recovered.isError, isNot(true));
      expect(processManager.killedPids, [9201]);
      expect(processManager.startedCommands, hasLength(2));
      expect(
        recovered.structuredContent!['livePreviewUrl'],
        'http://localhost:55555/live#embed=1&previewId=package%3Amy_app%2F'
        'card.dart%3A%3AcardPreview&brightness=dark',
      );

      // Part 2: TimeoutException on warm session #2 also evicts & respawns.
      server.rpcTimeout = const Duration(milliseconds: 25);
      headlessDtd.registerPreviewSession(
        previewService: 'widget-preview-warm2',
        scaffoldService: 'PreviewScaffold-warm2',
        projectRoot: _projectPath,
        onListPreviews: (_) => Future<Map<String, Object?>>.delayed(
          const Duration(milliseconds: 250),
          () => {'type': 'PreviewListResponse', 'previews': <Object?>[]},
        ),
      );
      headlessDtd.registerPreviewSession(
        previewService: 'widget-preview-warm3',
        scaffoldService: 'PreviewScaffold-warm3',
        projectRoot: _projectPath,
        onListPreviews: (_) => {
          'type': 'PreviewListResponse',
          'previews': [
            {'id': 'package:my_app/card.dart::cardPreview', 'name': 'Fast'},
          ],
        },
      );

      final timeoutRecovered = await client.callTool(
        CallToolRequest(
          name: ToolNames.listWidgetPreviews.name,
          arguments: {ParameterNames.root: projectRoot.uri},
        ),
      );
      expect(timeoutRecovered.isError, isNot(true));
      expect(processManager.killedPids, [9201, 9202]);
      expect(processManager.startedCommands, hasLength(3));

      // Part 3: External session (ownsProcess == false) is NEVER killed; if
      // still unresponsive on re-probe, returns actionable IDE guidance.
      await client.callTool(
        CallToolRequest(
          name: ToolNames.stopWidgetPreview.name,
          arguments: {ParameterNames.root: projectRoot.uri},
        ),
      );
      final killedBeforeExternal = processManager.killedPids.length;
      final externalDtd = await _FakeDtdBroker.start();
      addTearDown(externalDtd.close);
      externalDtd.registerPreviewSession(
        previewService: 'widget-preview-ext',
        scaffoldService: 'PreviewScaffold-ext',
        projectRoot: _projectPath,
        onListPreviews: (_) => Future<Map<String, Object?>>.delayed(
          const Duration(milliseconds: 250),
          () => {'type': 'PreviewListResponse', 'previews': <Object?>[]},
        ),
      );
      await client.callTool(
        CallToolRequest(
          name: DartToolingDaemonSupport.dtdTool.name,
          arguments: {
            ParameterNames.command: DtdCommand.connect,
            ParameterNames.uri: externalDtd.uri.toString(),
          },
        ),
      );

      final externalFailed = await client.callTool(
        CallToolRequest(
          name: ToolNames.listWidgetPreviews.name,
          arguments: {ParameterNames.root: projectRoot.uri},
        ),
      );
      expect(externalFailed.isError, isTrue);
      expect(
        (externalFailed.content.single as TextContent).text,
        contains('Reload or restart the Widget Previewer'),
      );
      expect(processManager.killedPids, hasLength(killedBeforeExternal));
    });

    test('preserves healthy warm process when scaffold disappears transiently '
        'while previewService stays alive', () async {
      final headlessDtd = await _FakeDtdBroker.start();
      addTearDown(headlessDtd.close);

      var captureAttempt = 0;
      headlessDtd.registerPreviewSession(
        previewService: 'widget-preview-hot',
        scaffoldService: 'PreviewScaffold-hot',
        projectRoot: _projectPath,
        onSyncPreviews: (_) => {
          'type': 'SyncPreviewsResponse',
          'compileSuccess': true,
        },
        onCapturePreview: (_) {
          captureAttempt++;
          if (captureAttempt == 1) {
            throw RpcErrorCodes.buildRpcException(
              RpcErrorCodes.kServiceDisappeared,
            );
          }
          headlessDtd.unregisterService('PreviewScaffold-hot');
          throw RpcException.methodNotFound(
            'PreviewScaffold-hot.capturePreview',
          );
        },
      );

      processManager.onStart(
        [
          sdk.flutterExecutablePath,
          'widget-preview',
          'start',
          '--headless',
          '--machine',
        ],
        (_) {
          final proc = _ControllableProcess(pid: 9301, exitOnKill: false);
          final event = jsonEncode([
            {
              'event': 'widget_preview.started',
              'params': {
                'url': 'http://localhost:54321',
                'dtdUri': headlessDtd.uri.toString(),
                'previewService': 'widget-preview-hot',
                'scaffoldService': 'PreviewScaffold-hot',
              },
            },
          ]);
          proc.emitStdout('$event\n');
          return proc;
        },
      );

      final result = await client.callTool(
        CallToolRequest(
          name: ToolNames.renderWidgetPreview.name,
          arguments: {
            ParameterNames.root: projectRoot.uri,
            ParameterNames.previewId: 'package:my_app/card.dart::cardPreview',
          },
        ),
      );
      expect(result.isError, isTrue);
      expect(
        (result.content.single as TextContent).text,
        contains('${RpcErrorCodes.kServiceDisappeared}'),
      );
      expect(processManager.startedCommands, hasLength(1));
      expect(processManager.killedPids, isEmpty);

      // Also verify real DTD behavior: when `PreviewScaffold-hot` is
      // unregistered mid-call (`-32601 Method not found`) while
      // `widget-preview-hot` remains registered, it must NOT kill the warm
      // process or misreport `Requires Flutter >= 3.50`.
      final unregisteredResult = await client.callTool(
        CallToolRequest(
          name: ToolNames.renderWidgetPreview.name,
          arguments: {
            ParameterNames.root: projectRoot.uri,
            ParameterNames.previewId: 'package:my_app/card.dart::cardPreview',
          },
        ),
      );
      expect(unregisteredResult.isError, isTrue);
      final unregisteredText =
          (unregisteredResult.content.single as TextContent).text;
      expect(unregisteredText, contains('${RpcErrorCodes.kMethodNotFound}'));
      expect(unregisteredText, isNot(contains('Requires Flutter >= 3.50')));
      expect(processManager.startedCommands, hasLength(1));
      expect(processManager.killedPids, isEmpty);
    });

    test('recovers single-preview and gallery renders when warm ownsProcess '
        'session crashes mid-capture', () async {
      // Part 1: Single-preview render crashes mid-`capturePreview` (DTD
      // transport closes), evicts PID 9401, respawns PID 9402, and succeeds
      // within the same call.
      final firstDtd = await _FakeDtdBroker.start();
      addTearDown(firstDtd.close);
      final secondDtd = await _FakeDtdBroker.start();
      addTearDown(secondDtd.close);

      firstDtd.registerPreviewSession(
        previewService: 'widget-preview-c1',
        scaffoldService: 'PreviewScaffold-c1',
        projectRoot: _projectPath,
        onSyncPreviews: (_) => {
          'type': 'SyncPreviewsResponse',
          'compileSuccess': true,
        },
        onCapturePreview: (_) async {
          await firstDtd.disconnectClients();
          return <String, Object?>{};
        },
      );

      secondDtd.registerPreviewSession(
        previewService: 'widget-preview-c2',
        scaffoldService: 'PreviewScaffold-c2',
        projectRoot: _projectPath,
        onSyncPreviews: (_) => {
          'type': 'SyncPreviewsResponse',
          'compileSuccess': true,
        },
        onListPreviews: (_) => {
          'type': 'PreviewListResponse',
          'previews': [
            {
              'id': 'package:my_app/card.dart::cardPreview',
              'name': 'Recovered Card',
              'hasError': false,
            },
          ],
        },
        onCapturePreview: (_) => {
          'type': 'CapturePreviewResponse',
          'previewId': 'package:my_app/card.dart::cardPreview',
          'name': 'Recovered Card',
          'renderedWidth': 200.0,
          'renderedHeight': 100.0,
          'pixelRatio': 1.0,
          'imageBase64': _samplePngBase64,
          'unchangedFromPrevious': false,
          'hasErrors': false,
          'diagnostics': <Map<String, Object?>>[],
        },
      );

      // Part 2 setup: Gallery render crashes on session #2 (after `c2`
      // disconnects mid-capture), evicts PID 9402, respawns PID 9403 on
      // `thirdDtd`, and succeeds.
      final thirdDtd = await _FakeDtdBroker.start();
      addTearDown(thirdDtd.close);
      thirdDtd.registerPreviewSession(
        previewService: 'widget-preview-c3',
        scaffoldService: 'PreviewScaffold-c3',
        projectRoot: _projectPath,
        onSyncPreviews: (_) => {
          'type': 'SyncPreviewsResponse',
          'compileSuccess': true,
        },
        onListPreviews: (_) => {
          'type': 'PreviewListResponse',
          'previews': [
            {
              'id': 'package:my_app/card.dart::cardPreview',
              'name': 'Gallery Recovered',
              'hasError': false,
            },
          ],
        },
        onCapturePreview: (_) => {
          'type': 'CapturePreviewResponse',
          'previewId': 'package:my_app/card.dart::cardPreview',
          'name': 'Gallery Recovered',
          'renderedWidth': 200.0,
          'renderedHeight': 100.0,
          'pixelRatio': 1.0,
          'imageBase64': _samplePngBase64,
          'unchangedFromPrevious': false,
          'hasErrors': false,
          'diagnostics': <Map<String, Object?>>[],
        },
      );

      final dtds = [firstDtd, secondDtd, thirdDtd];
      var spawnCount = 0;
      processManager.onStart(
        [
          sdk.flutterExecutablePath,
          'widget-preview',
          'start',
          '--headless',
          '--machine',
        ],
        (_) {
          spawnCount++;
          final dtd = dtds[spawnCount - 1];
          final proc = _ControllableProcess(
            pid: 9400 + spawnCount,
            exitOnKill: false,
          );
          final event = jsonEncode([
            {
              'event': 'widget_preview.started',
              'params': {
                'url': 'http://localhost:54321',
                'dtdUri': dtd.uri.toString(),
                'previewService': 'widget-preview-c$spawnCount',
                'scaffoldService': 'PreviewScaffold-c$spawnCount',
              },
            },
          ]);
          proc.emitStdout('$event\n');
          return proc;
        },
      );

      final singleRecovered = await client.callTool(
        CallToolRequest(
          name: ToolNames.renderWidgetPreview.name,
          arguments: {
            ParameterNames.root: projectRoot.uri,
            ParameterNames.previewId: 'package:my_app/card.dart::cardPreview',
          },
        ),
      );
      expect(singleRecovered.isError, isFalse);
      expect(processManager.killedPids, [9401]);
      expect(processManager.startedCommands, hasLength(2));

      // Now make session #2 crash mid-gallery capture.
      secondDtd.registerPreviewSession(
        previewService: 'widget-preview-c2',
        scaffoldService: 'PreviewScaffold-c2',
        projectRoot: _projectPath,
        onSyncPreviews: (_) => {
          'type': 'SyncPreviewsResponse',
          'compileSuccess': true,
        },
        onListPreviews: (_) => {
          'type': 'PreviewListResponse',
          'previews': [
            {
              'id': 'package:my_app/card.dart::cardPreview',
              'name': 'Recovered Card',
              'hasError': false,
            },
          ],
        },
        onCapturePreview: (_) async {
          await secondDtd.disconnectClients();
          return <String, Object?>{};
        },
      );

      final galleryRecovered = await client.callTool(
        CallToolRequest(
          name: ToolNames.renderWidgetPreview.name,
          arguments: {
            ParameterNames.root: projectRoot.uri,
            ParameterNames.previewId: '*',
          },
        ),
      );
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
        final resource = await client.readResource(
          ReadResourceRequest(uri: WidgetPreviewSupport.widgetPreviewViewerUri),
        );
        final stockHtml =
            (resource.contents.single as TextResourceContents).text;
        expect(stockHtml, contains('const LIVE_PANE_RPC = null;'));
        expect(stockHtml, contains("sendRequest('ui/open-link'"));
        expect(stockHtml, contains('livePreviewUrl'));
        expect(stockHtml, contains('const url = new URL(base);'));
        expect(stockHtml, contains("url.search = '';"));
        expect(stockHtml, contains("'/live'"));
        expect(stockHtml, contains("'embed=1'"));
        expect(stockHtml, contains("'textScale='"));
        expect(stockHtml, isNot(contains("new URL('/live'")));

        final configuredHtml = buildWidgetPreviewViewerHtml(
          livePreviewPaneRpc: const {
            'uri': 'pane://preview-host/live',
            'method': 'custom.host/open-pane',
            'params': {'paneType': 'docked'},
          },
        );
        expect(
          configuredHtml,
          contains(
            'const LIVE_PANE_RPC = {"uri":"pane://preview-host/live",'
            '"method":"custom.host/open-pane","params":{"paneType":"docked"}};',
          ),
        );

        expect(parseLivePreviewPaneEnv(null), isNull);
        expect(parseLivePreviewPaneEnv('   '), isNull);
        expect(
          () => parseLivePreviewPaneEnv('{not-json'),
          throwsFormatException,
        );
        expect(
          () => parseLivePreviewPaneEnv('{"uri":"x"}'),
          throwsFormatException,
        );
      },
    );

    test(
      'viewer.html supports single-preview and gallery zoom controls, '
      'scrollbar-safe centering, shortcuts, and live zoom forwarding',
      () async {
        final resource = await client.readResource(
          ReadResourceRequest(uri: WidgetPreviewSupport.widgetPreviewViewerUri),
        );
        final html = (resource.contents.single as TextResourceContents).text;

        expect(html, isNot(contains('\u2014')));
        expect(
          html,
          allOf([
            contains(
              '<div class="control-group" role="group" aria-label="Zoom">',
            ),
            contains('id="zoom-out-btn"'),
            contains('id="zoom-reset-btn"'),
            contains('id="zoom-in-btn"'),
            contains('MIN_ZOOM = 0.25, MAX_ZOOM = 4.0, ZOOM_STEP = 0.25'),
            contains('zoom: null'),
            contains('function canZoomStage()'),
            contains('function syncZoomUI()'),
            contains('function applyGalleryZoomStyles()'),
            contains('function applyZoom(nextZoom)'),
            contains('function resetZoom()'),
            contains('function stepZoom(direction)'),
            contains('--wp-gallery-col-min'),
            contains('--wp-gallery-thumb-max-h'),
            contains('--wp-gallery-thumb-min-h'),
            contains('align-items: flex-start; justify-content: flex-start;'),
            contains(
              '#image-wrap { position: relative; display: inline-block; '
              'margin: auto; flex-shrink: 0;',
            ),
            contains(
              '.stage-message { max-width: min(520px, 100%); '
              'margin: auto; flex-shrink: 0;',
            ),
            contains("previewImg.style.maxHeight = 'none';"),
            contains("stageEl.addEventListener('wheel'"),
            contains('{passive: false}'),
            contains("window.addEventListener('keydown'"),
            contains("% zoom'"),
          ]),
        );
        final stageCssStart = html.indexOf('.stage {');
        final galleryModeCssStart = html.indexOf('.stage.gallery-mode {');
        expect(stageCssStart, greaterThanOrEqualTo(0));
        expect(galleryModeCssStart, greaterThan(stageCssStart));
        final stageCss = html.substring(stageCssStart, galleryModeCssStart);
        expect(
          stageCss,
          contains('align-items: flex-start; justify-content: flex-start;'),
        );
        expect(stageCss, isNot(contains('align-items: center')));
        expect(stageCss, isNot(contains('justify-content: center')));

        expect(html, contains('const formatEmbedZoom = (val) =>'));
        final zoomForwardMatches =
            "'zoom=' + encodeURIComponent(formatEmbedZoom(state.zoom))"
                .allMatches(html)
                .length;
        expect(zoomForwardMatches, 2);

        final livePaneIdx = html.indexOf('function buildLivePaneUri(');
        final liveUrlIdx = html.indexOf('function computeLivePreviewUrl(');
        final extractIdx = html.indexOf('function extractTextBlocks(');
        expect(livePaneIdx, greaterThanOrEqualTo(0));
        expect(liveUrlIdx, greaterThan(livePaneIdx));
        expect(extractIdx, greaterThan(liveUrlIdx));
        expect(
          html.substring(livePaneIdx, liveUrlIdx),
          contains("'zoom=' + encodeURIComponent(formatEmbedZoom(state.zoom))"),
        );
        expect(
          html.substring(liveUrlIdx, extractIdx),
          contains("'zoom=' + encodeURIComponent(formatEmbedZoom(state.zoom))"),
        );
        expect(html, contains('hasNonDefaultZoom()'));
        expect(html, contains('MANAGED_LIVE_HASH_KEYS'));
        expect(html, contains('WHEEL_ZOOM_THRESHOLD_PX'));
      },
    );

    test(
      'viewer.html executes zoom state transitions, URL forwarding, '
      'pin coordinate invariance, and gesture guards in headless Chrome',
      () async {
        const localPm = LocalProcessManager();
        final chromeBin = const [
          'google-chrome',
          'chromium',
          'chromium-browser',
        ].firstWhereOrNull(localPm.canRun);
        if (chromeBin == null) {
          markTestSkipped('No headless Chrome binary available on PATH.');
          return;
        }

        final viewerHtml = buildWidgetPreviewViewerHtml(
          livePreviewPaneRpc: const {
            'uri': 'pane://preview-host/live',
            'method': 'custom.host/open-pane',
            'params': {'paneType': 'docked'},
          },
        );
        final escapedSrcdoc = const HtmlEscape(
          HtmlEscapeMode.attribute,
        ).convert(viewerHtml);

        final harnessHtml =
            '''
<!DOCTYPE html>
<html>
<body style="margin:0">
<iframe id="f" srcdoc="$escapedSrcdoc" style="width:600px;height:680px;border:0"></iframe>
<pre id="zoom-e2e-result"></pre>
<script>
window.sentMessages = [];
let forcePaneError = false;
window.addEventListener('message', (ev) => {
  const msg = ev.data;
  if (!msg || msg.jsonrpc !== '2.0') return;
  window.sentMessages.push(msg);
  if (msg.method === 'ui/initialize') {
    ev.source.postMessage({
      jsonrpc: '2.0',
      id: msg.id,
      result: {
        protocolVersion: '2026-01-26',
        hostCapabilities: {serverTools: false, updateModelContext: true, message: true},
        hostContext: {theme: 'dark'}
      }
    }, '*');
  } else if (msg.method === 'custom.host/open-pane') {
    ev.source.postMessage({
      jsonrpc: '2.0',
      id: msg.id,
      result: forcePaneError ? {isError: true} : {}
    }, '*');
  } else if (msg.method === 'ui/open-link') {
    ev.source.postMessage({jsonrpc: '2.0', id: msg.id, result: {}}, '*');
  }
});

(async () => {
  const out = document.getElementById('zoom-e2e-result');
  try {
    const f = document.getElementById('f');
    while (!window.sentMessages.some((m) => m.method === 'ui/notifications/initialized')) {
      await new Promise((r) => setTimeout(r, 10));
    }
    const {contentWindow: cw, contentDocument: doc} = f;
    const q = (sel) => doc.querySelector(sel);

    // 1. Before tool-result: buttons disabled and Ctrl+/wheel do NOT swallow host zoom.
    const initialDisabled = [q('#zoom-out-btn').disabled, q('#zoom-reset-btn').disabled, q('#zoom-in-btn').disabled];
    const preKeyEv = new cw.KeyboardEvent('keydown', {key: '=', ctrlKey: true, bubbles: true, cancelable: true});
    cw.dispatchEvent(preKeyEv);
    const preWheelEv = new cw.WheelEvent('wheel', {deltaY: -100, ctrlKey: true, bubbles: true, cancelable: true});
    q('#stage').dispatchEvent(preWheelEv);
    const notSwallowedWhenEmpty = !preKeyEv.defaultPrevented && !preWheelEv.defaultPrevented;

    // 2. Single-preview tool-result with server-supplied extra hash param (dtdProxy=keepMe).
    cw.postMessage({
      jsonrpc: '2.0',
      method: 'ui/notifications/tool-result',
      params: {
        structuredContent: {
          root: 'file:///project',
          previewId: 'package:app/a.dart::mobileCard',
          name: 'Mobile Card',
          renderedWidth: 400,
          renderedHeight: 600,
          pixelRatio: 2,
          brightness: 'dark',
          imageBase64: '$_samplePngBase64',
          hasErrors: false,
          diagnostics: [],
          webPreviewUri: 'http://localhost:54321',
          livePreviewUrl: 'http://localhost:54321/live#embed=1&previewId=package%3Aapp%2Fa.dart%3A%3AmobileCard&brightness=dark&dtdProxy=keepMe'
        }
      }
    }, '*');
    await new Promise((r) => setTimeout(r, 30));

    async function captureLiveUrls() {
      const beforeIdx = window.sentMessages.length;
      forcePaneError = true;
      q('#live-btn').click();
      for (let i = 0; i < 20; i++) {
        if (window.sentMessages.filter((_, idx) => idx >= beforeIdx).some((m) => m.method === 'ui/open-link')) break;
        await new Promise((r) => setTimeout(r, 5));
      }
      const recent = window.sentMessages.filter((_, idx) => idx >= beforeIdx);
      const paneUri = recent.find((m) => m.method === 'custom.host/open-pane')?.params?.uri;
      const liveUrl = recent.find((m) => m.method === 'ui/open-link')?.params?.url;
      return {paneUri, liveUrl};
    }

    const fitReadout = q('#zoom-reset-btn').textContent;
    const urlsAtFit = await captureLiveUrls();

    // Toggle Fit -> 100% (1.0): zoom= must STILL be omitted at 1.0!
    q('#zoom-reset-btn').click();
    const readout100 = q('#zoom-reset-btn').textContent;
    const active100 = q('#zoom-reset-btn').classList.contains('active');
    const urlsAt100 = await captureLiveUrls();

    // Step + -> 125% (1.25): zoom=1.25 present AND dtdProxy=keepMe preserved!
    q('#zoom-in-btn').click();
    const readout125 = q('#zoom-reset-btn').textContent;
    const urlsAt125 = await captureLiveUrls();

    // Zoom to 300% (3.0): check scrollbar-safe margin:auto and click-to-pin at (40%, 50%).
    for (let i = 0; i < 7; i++) q('#zoom-in-btn').click();
    const readout300 = q('#zoom-reset-btn').textContent;
    const wrap = q('#image-wrap'), stage = q('#stage'), img = q('#preview-img');
    const topLeftSafe = wrap.offsetTop >= 0 && wrap.offsetLeft >= 0 &&
      stage.scrollHeight > stage.clientHeight && stage.scrollWidth > stage.clientWidth;

    const r300 = img.getBoundingClientRect();
    img.dispatchEvent(new cw.MouseEvent('click', {
      bubbles: true,
      clientX: r300.left + r300.width * 0.5,
      clientY: r300.top + r300.height * 0.5
    }));
    const pinAt300 = Array.from(doc.querySelectorAll('#pin-chips .pin-chip > span')).map((el) => el.textContent);

    // Zoom down to 50% (0.5): marker % stays at 50%/50% and clicking (50%, 50%) appends identical logical coords!
    for (let i = 0; i < 10; i++) q('#zoom-out-btn').click();
    const readout50 = q('#zoom-reset-btn').textContent;
    const markerLeftAt50 = q('.selection-point').style.left;
    const markerTopAt50 = q('.selection-point').style.top;
    const r50 = img.getBoundingClientRect();
    img.dispatchEvent(new cw.MouseEvent('click', {
      bubbles: true,
      clientX: r50.left + r50.width * 0.5,
      clientY: r50.top + r50.height * 0.5
    }));
    const pinAt50 = Array.from(doc.querySelectorAll('#pin-chips .pin-chip > span')).map((el) => el.textContent);

    // Trackpad pinch accumulation: -12px (<36px) does not step; 3x -15px (-45px) steps once (50% -> 75%).
    stage.dispatchEvent(new cw.WheelEvent('wheel', {deltaY: -12, ctrlKey: true, bubbles: true, cancelable: true}));
    const afterSmallPinch = q('#zoom-reset-btn').textContent;
    stage.dispatchEvent(new cw.WheelEvent('wheel', {deltaY: 5, ctrlKey: true, bubbles: true, cancelable: true})); // flip resets
    for (let i = 0; i < 3; i++) {
      stage.dispatchEvent(new cw.WheelEvent('wheel', {deltaY: -15, ctrlKey: true, bubbles: true, cancelable: true}));
    }
    const afterAccumPinch = q('#zoom-reset-btn').textContent;

    // Clamp bounds 400% & 25%.
    for (let i = 0; i < 20; i++) q('#zoom-in-btn').click();
    const maxState = [q('#zoom-reset-btn').textContent, q('#zoom-in-btn').disabled];
    for (let i = 0; i < 20; i++) q('#zoom-out-btn').click();
    const minState = [q('#zoom-reset-btn').textContent, q('#zoom-out-btn').disabled];

    // 3. Gallery mode: O(1) CSS var updates, reset to 100%, and input focus guard.
    cw.postMessage({
      jsonrpc: '2.0',
      method: 'ui/notifications/tool-result',
      params: {
        structuredContent: {
          root: 'file:///project',
          previewId: '*',
          isGallery: true,
          totalCount: 2,
          errorCount: 0,
          previews: [
            {id: 'package:app/a.dart::p1', previewId: 'package:app/a.dart::p1', name: 'P1', group: 'Core', renderedWidth: 320, renderedHeight: 180, imageBase64: '$_samplePngBase64', hasErrors: false},
            {id: 'package:app/a.dart::p2', previewId: 'package:app/a.dart::p2', name: 'P2', group: 'Core', renderedWidth: 200, renderedHeight: 120, imageBase64: '$_samplePngBase64', hasErrors: false}
          ],
          webPreviewUri: 'http://localhost:54321'
        }
      }
    }, '*');
    await new Promise((r) => setTimeout(r, 30));
    const cardBefore = q('.gallery-card');
    cw.dispatchEvent(new cw.KeyboardEvent('keydown', {key: '0', bubbles: true, cancelable: true}));
    const gallery100 = [q('#zoom-reset-btn').textContent, q('#zoom-reset-btn').classList.contains('active'), q('#gallery-root').style.getPropertyValue('--wp-gallery-col-min')];
    const galleryUrlsAt100 = await captureLiveUrls();

    cw.dispatchEvent(new cw.KeyboardEvent('keydown', {key: '=', ctrlKey: true, bubbles: true, cancelable: true}));
    const gallery125 = [
      q('#zoom-reset-btn').textContent,
      q('#zoom-reset-btn').classList.contains('active'),
      q('#gallery-root').style.getPropertyValue('--wp-gallery-col-min'),
      q('#gallery-root').style.getPropertyValue('--wp-gallery-thumb-max-h'),
      q('.gallery-card') === cardBefore,
    ];
    q('#width-input').dispatchEvent(new cw.KeyboardEvent('keydown', {key: '0', bubbles: true, cancelable: true}));
    const afterInputZero = q('#zoom-reset-btn').textContent;

    out.textContent = JSON.stringify({
      ok: true,
      initialDisabled, notSwallowedWhenEmpty,
      fitReadout, urlsAtFit,
      readout100, active100, urlsAt100,
      readout125, urlsAt125,
      readout300, topLeftSafe, pinAt300,
      readout50, markerLeftAt50, markerTopAt50, pinAt50,
      afterSmallPinch, afterAccumPinch,
      maxState, minState,
      gallery100, galleryUrlsAt100, gallery125, afterInputZero,
    });
  } catch (err) {
    out.textContent = JSON.stringify({ok: false, error: String(err && err.stack || err)});
  }
})();
</script>
</body>
</html>
''';

        final tempDir = await Directory.systemTemp.createTemp('wp_viewer_dom_');
        addTearDown(() async {
          try {
            await tempDir.delete(recursive: true);
          } on FileSystemException {
            // Ignore cleanup errors.
          }
        });
        final harnessFile = File('${tempDir.path}/harness.html')
          ..writeAsStringSync(harnessHtml);
        final userDataDir = Directory('${tempDir.path}/profile')..createSync();

        final procResult = await Process.run(chromeBin, [
          '--headless=new',
          '--no-sandbox',
          '--disable-gpu',
          '--disable-dev-shm-usage',
          '--user-data-dir=${userDataDir.path}',
          '--virtual-time-budget=2000',
          '--dump-dom',
          harnessFile.uri.toString(),
        ]).timeout(const Duration(seconds: 15));

        expect(procResult.exitCode, 0, reason: '${procResult.stderr}');
        final dom = procResult.stdout as String;
        final match = RegExp(
          r'<pre id="zoom-e2e-result">([^<]+)</pre>',
        ).firstMatch(dom);
        expect(match, isNotNull, reason: 'Missing zoom-e2e-result in DOM');
        final rawJson = match!
            .group(1)!
            .replaceAll('&quot;', '"')
            .replaceAll('&amp;', '&')
            .replaceAll('&lt;', '<')
            .replaceAll('&gt;', '>');
        final res = jsonDecode(rawJson) as Map<String, Object?>;
        expect(res['ok'], isTrue, reason: '$res');
        expect(res['initialDisabled'], [true, true, true]);
        expect(res['notSwallowedWhenEmpty'], isTrue);
        expect(res['fitReadout'], 'Fit');

        final urlsAtFit = (res['urlsAtFit'] as Map).cast<String, Object?>();
        expect(urlsAtFit['paneUri'] as String, isNot(contains('zoom=')));
        expect(urlsAtFit['liveUrl'] as String, isNot(contains('zoom=')));
        expect(urlsAtFit['liveUrl'] as String, contains('dtdProxy=keepMe'));

        expect(res['readout100'], '100%');
        expect(res['active100'], isTrue);
        final urlsAt100 = (res['urlsAt100'] as Map).cast<String, Object?>();
        expect(urlsAt100['paneUri'] as String, isNot(contains('zoom=')));
        expect(urlsAt100['liveUrl'] as String, isNot(contains('zoom=')));

        expect(res['readout125'], '125%');
        final urlsAt125 = (res['urlsAt125'] as Map).cast<String, Object?>();
        expect(urlsAt125['paneUri'] as String, contains('&zoom=1.25'));
        expect(urlsAt125['liveUrl'] as String, contains('&zoom=1.25'));
        expect(urlsAt125['liveUrl'] as String, contains('dtdProxy=keepMe'));

        expect(res['readout300'], '300%');
        expect(res['topLeftSafe'], isTrue);
        expect(res['pinAt300'], ['#1 (200, 300)']);

        expect(res['readout50'], '50%');
        expect(res['markerLeftAt50'], '50%');
        expect(res['markerTopAt50'], '50%');
        expect(res['pinAt50'], ['#1 (200, 300)', '#2 (200, 300)']);

        expect(res['afterSmallPinch'], '50%');
        expect(res['afterAccumPinch'], '75%');
        expect(res['maxState'], ['400%', true]);
        expect(res['minState'], ['25%', true]);

        expect(res['gallery100'], ['100%', false, 'min(100%, 210px)']);
        final galleryUrlsAt100 = (res['galleryUrlsAt100'] as Map)
            .cast<String, Object?>();
        expect(galleryUrlsAt100['paneUri'] as String, isNot(contains('zoom=')));
        expect(galleryUrlsAt100['liveUrl'] as String, isNot(contains('zoom=')));

        expect(res['gallery125'], [
          '125%',
          true,
          'min(100%, 263px)',
          '231px',
          true,
        ]);
        expect(res['afterInputZero'], '125%');
      },
    );

    test('normalizes livePreviewUrl with /live for root, subpath, and '
        'idempotent /live webPreviewUri values', () async {
      const previewId = 'package:my_app/card.dart::cardPreview';
      final cases = <(String webPreviewUri, String expectedBase)>[
        ('http://localhost:36967', 'http://localhost:36967/live'),
        ('http://localhost:36967/', 'http://localhost:36967/live'),
        ('http://localhost:36967/subapp', 'http://localhost:36967/subapp/live'),
        (
          'http://localhost:36967/subapp/?foo=1#ignored',
          'http://localhost:36967/subapp/live',
        ),
        ('http://localhost:36967/live', 'http://localhost:36967/live'),
        ('http://localhost:36967/live/', 'http://localhost:36967/live/'),
      ];

      for (final (webPreviewUri, expectedBase) in cases) {
        final dtdBroker = await _FakeDtdBroker.start();
        try {
          dtdBroker.registerPreviewSession(
            previewService: 'widget-preview-live-url',
            scaffoldService: 'PreviewScaffold-live-url',
            projectRoot: _projectPath,
            webPreviewUri: webPreviewUri,
            onSyncPreviews: (_) => {
              'type': 'SyncPreviewsResponse',
              'reloaded': false,
              'fullRestart': false,
              'compileSuccess': true,
              'compileError': null,
              'errorPreviewCount': 0,
            },
            onCapturePreview: (_) => {
              'type': 'CapturePreviewResponse',
              'previewId': previewId,
              'renderedWidth': 200.0,
              'renderedHeight': 100.0,
              'pixelRatio': 1.0,
              'imageBase64': _samplePngBase64,
              'hasErrors': false,
              'diagnostics': <Map<String, Object?>>[],
            },
          );

          await client.callTool(
            CallToolRequest(
              name: DartToolingDaemonSupport.dtdTool.name,
              arguments: {
                ParameterNames.command: DtdCommand.connect,
                ParameterNames.uri: dtdBroker.uri.toString(),
              },
            ),
          );

          final result = await client.callTool(
            CallToolRequest(
              name: ToolNames.renderWidgetPreview.name,
              arguments: {
                ParameterNames.root: projectRoot.uri,
                ParameterNames.previewId: previewId,
              },
            ),
          );
          expect(result.isError, isFalse, reason: webPreviewUri);
          expect(
            result.structuredContent!['livePreviewUrl'],
            '$expectedBase#embed=1&previewId='
            'package%3Amy_app%2Fcard.dart%3A%3AcardPreview',
            reason: webPreviewUri,
          );

          await client.callTool(
            CallToolRequest(
              name: DartToolingDaemonSupport.dtdTool.name,
              arguments: {ParameterNames.command: DtdCommand.disconnect},
            ),
          );
        } finally {
          await dtdBroker.close();
        }
      }
    });

    test(
      'save_widget_preview_selection registers app-only visibility and '
      'exposes JSON + PNG blobs on widget-preview://selection/latest',
      () async {
        final toolsResult = await client.listTools(ListToolsRequest());
        final saveTool = toolsResult.tools.singleWhere(
          (tool) => tool.name == ToolNames.saveWidgetPreviewSelection.name,
        );
        expect((saveTool as Map<String, Object?>)['_meta'], {
          'ui': {
            'visibility': ['app'],
          },
        });

        final resourcesResult = await client.listResources(
          ListResourcesRequest(),
        );
        final selectionResource = resourcesResult.resources.singleWhere(
          (resource) =>
              resource.uri == WidgetPreviewSupport.widgetPreviewSelectionUri,
        );
        expect(selectionResource.uri, 'widget-preview://selection/latest');
        expect(selectionResource.mimeType, 'application/json');

        // Empty read before any selections are saved.
        final initialRead = await client.readResource(
          ReadResourceRequest(
            uri: WidgetPreviewSupport.widgetPreviewSelectionUri,
          ),
        );
        expect(initialRead.contents, hasLength(1));
        final initialJson =
            jsonDecode(
                  (initialRead.contents.single as TextResourceContents).text,
                )
                as Map<String, Object?>;
        expect(initialJson['count'], 0);
        expect(initialJson['selections'], isEmpty);

        final firstSave = await client.callTool(
          CallToolRequest(
            name: ToolNames.saveWidgetPreviewSelection.name,
            arguments: {
              ParameterNames.projectRoot: projectRoot.uri,
              ParameterNames.selections: [
                {
                  'id': 'sel-1',
                  'index': 1,
                  'kind': 'region',
                  'previewId': 'package:my_app/card.dart::cardPreview',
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
                  'previewId': 'package:my_app/card.dart::cardPreview',
                  'x': 42,
                  'y': 18,
                  'width': 0,
                  'height': 0,
                  'previewWidth': 320,
                  'previewHeight': 240,
                  'brightness': 'dark',
                  'textScale': 1.3,
                  'zoom': 2.0,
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
                  'previewWidth': 100,
                  'previewHeight': 80,
                  'brightness': 'default',
                },
              ],
            },
          ),
        );
        expect(firstSave.isError, isNot(true));
        expect(firstSave.structuredContent!['count'], 3);
        expect(firstSave.structuredContent!['cropCount'], 1);

        final savedRead = await client.readResource(
          ReadResourceRequest(
            uri: WidgetPreviewSupport.widgetPreviewSelectionUri,
          ),
        );
        expect(savedRead.contents, hasLength(2));
        expect(savedRead.contents[0].isText, isTrue);
        expect(savedRead.contents[1].isBlob, isTrue);

        final textPart = savedRead.contents[0] as TextResourceContents;
        expect(textPart.uri, 'widget-preview://selection/latest');
        expect(textPart.mimeType, 'application/json');
        final decoded = jsonDecode(textPart.text) as Map<String, Object?>;
        expect(decoded['count'], 3);
        expect(decoded['updatedAt'], isA<String>());
        expect(decoded['projectRoot'], _projectPath);
        final savedSelections = (decoded['selections'] as List<Object?>)
            .cast<Map<String, Object?>>();
        expect(savedSelections, hasLength(3));
        expect(
          savedSelections[0].containsKey('croppedImageBase64'),
          isFalse,
          reason: 'JSON metadata must omit raw croppedImageBase64',
        );
        expect(savedSelections[0]['x'], 20);
        expect(savedSelections[0]['y'], 10);
        expect(savedSelections[0]['width'], 180);
        expect(savedSelections[0]['height'], 64);
        expect(savedSelections[0]['hasCrop'], isTrue);
        expect(
          savedSelections[0]['cropUri'],
          'widget-preview://selection/latest#crop-1',
        );
        expect(savedSelections[1]['kind'], 'point');
        expect(savedSelections[1]['x'], 42);
        expect(savedSelections[1]['y'], 18);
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

      // 1. With 2 workspace roots and `projectRoot` omitted, the snapshot is
      //    stored unscoped with `projectRoot: null`.
      final unscopedSave = await client.callTool(
        CallToolRequest(
          name: ToolNames.saveWidgetPreviewSelection.name,
          arguments: {
            ParameterNames.selections: [
              {
                'kind': 'point',
                'previewId': 'package:my_app/local.dart::localPin',
                'x': 4,
                'y': 8,
                'previewWidth': 100,
                'previewHeight': 100,
              },
            ],
          },
        ),
      );
      expect(unscopedSave.isError, isNot(true));

      final unscopedRead = await client.readResource(
        ReadResourceRequest(
          uri: WidgetPreviewSupport.widgetPreviewSelectionUri,
        ),
      );
      final unscopedJson =
          jsonDecode(
                (unscopedRead.contents.single as TextResourceContents).text,
              )
              as Map<String, Object?>;
      expect(unscopedJson['projectRoot'], isNull);
      final unscopedSelections = (unscopedJson['selections'] as List<Object?>)
          .cast<Map<String, Object?>>();
      expect(
        unscopedSelections.single['previewId'],
        'package:my_app/local.dart::localPin',
      );

      // 2. Explicit `projectRoot` stores snapshots per project root so saving
      //    for project B does not overwrite project A's crops.
      final scopedSave = await client.callTool(
        CallToolRequest(
          name: ToolNames.saveWidgetPreviewSelection.name,
          arguments: {
            ParameterNames.projectRoot: projectRoot.uri,
            ParameterNames.selections: [
              {
                'kind': 'region',
                'previewId': 'package:my_app/scoped.dart::scopedPin',
                'x': 15,
                'y': 25,
                'width': 40,
                'height': 30,
                'previewWidth': 120,
                'previewHeight': 120,
                'croppedImageBase64': _samplePngBase64,
              },
            ],
          },
        ),
      );
      expect(scopedSave.isError, isNot(true));

      final scopedRead = await client.readResource(
        ReadResourceRequest(
          uri: WidgetPreviewSupport.widgetPreviewSelectionUri,
        ),
      );
      expect(scopedRead.contents, hasLength(2));
      final scopedJson =
          jsonDecode((scopedRead.contents[0] as TextResourceContents).text)
              as Map<String, Object?>;
      expect(scopedJson['projectRoot'], _projectPath);
      final scopedSelections = (scopedJson['selections'] as List<Object?>)
          .cast<Map<String, Object?>>();
      expect(
        scopedSelections.single['previewId'],
        'package:my_app/scoped.dart::scopedPin',
      );

      final saveForProjectB = await client.callTool(
        CallToolRequest(
          name: ToolNames.saveWidgetPreviewSelection.name,
          arguments: {
            ParameterNames.projectRoot: otherRoot.uri,
            ParameterNames.selections: [
              {
                'kind': 'point',
                'previewId': 'package:other/b.dart::pinB',
                'x': 2,
                'y': 3,
                'previewWidth': 80,
                'previewHeight': 80,
              },
            ],
          },
        ),
      );
      expect(saveForProjectB.isError, isNot(true));

      // Removing `otherRoot` narrows back to project A; project A's stored
      // snapshot and PNG crop are preserved intact.
      testHarness.mcpClient.removeRoot(otherRoot);
      final projectAReadAfterB = await client.readResource(
        ReadResourceRequest(
          uri: WidgetPreviewSupport.widgetPreviewSelectionUri,
        ),
      );
      expect(projectAReadAfterB.contents, hasLength(2));
      final projectAJsonAfterB =
          jsonDecode(
                (projectAReadAfterB.contents[0] as TextResourceContents).text,
              )
              as Map<String, Object?>;
      expect(projectAJsonAfterB['projectRoot'], _projectPath);
      expect(
        ((projectAJsonAfterB['selections'] as List<Object?>).single
            as Map<String, Object?>)['previewId'],
        'package:my_app/scoped.dart::scopedPin',
      );
      testHarness.mcpClient.addRoot(otherRoot);

      // 3. Unapproved explicit `projectRoot` is rejected.
      final unapprovedSave = await client.callTool(
        CallToolRequest(
          name: ToolNames.saveWidgetPreviewSelection.name,
          arguments: {
            ParameterNames.projectRoot: 'file:///unapproved_outside_root',
            ParameterNames.selections: const <Map<String, Object?>>[],
          },
        ),
      );
      expect(unapprovedSave.isError, isTrue);

      // 4. Malformed field types and server-side count/byte limits return clean
      //    argument errors without throwing `TypeError`.
      final oversizedPngBytes = Uint8List((4 * 1024 * 1024) + 16)
        ..setRange(0, 8, const <int>[
          0x89,
          0x50,
          0x4E,
          0x47,
          0x0D,
          0x0A,
          0x1A,
          0x0A,
        ]);
      final oversizedPngBase64 = base64Encode(oversizedPngBytes);

      final invalidPayloads = <Map<String, Object?>>[
        {ParameterNames.selections: 'not-a-list'},
        {
          ParameterNames.projectRoot: 123,
          ParameterNames.selections: const <Object?>[],
        },
        {
          ParameterNames.selections: const <Object?>['not-a-map'],
        },
        {
          ParameterNames.selections: [
            {'x': '5', 'y': 10},
          ],
        },
        {
          ParameterNames.selections: [
            {'x': 5, 'y': 10, 'zoom': '200%'},
          ],
        },
        {
          ParameterNames.selections: [
            {'kind': 'polygon', 'x': 5, 'y': 10},
          ],
        },
        {
          ParameterNames.selections: [
            {'x': 5, 'y': 10, 'croppedImageBase64': 999},
          ],
        },
        {
          ParameterNames.selections: [
            {
              'kind': 'region',
              'x': 5,
              'y': 10,
              'width': 12,
              'height': 12,
              'croppedImageBase64': 'not-valid-png-bytes',
            },
          ],
        },
        {
          ParameterNames.selections: [
            {
              'kind': 'point',
              'x': 5,
              'y': 10,
              'croppedImageBase64': _samplePngBase64,
            },
          ],
        },
        {
          ParameterNames.selections: [
            {'kind': 'point', 'x': 5, 'y': 10, 'brightness': 'neon'},
          ],
        },
        {
          ParameterNames.selections: [
            {'kind': 'point', 'x': 5, 'y': 10, 'zoom': 0},
          ],
        },
        {
          ParameterNames.selections: List<Map<String, Object?>>.generate(
            33,
            (i) => {'kind': 'point', 'x': i, 'y': i},
          ),
        },
        {
          ParameterNames.selections: [
            {
              'kind': 'region',
              'x': 0,
              'y': 0,
              'width': 10,
              'height': 10,
              'previewWidth': 100,
              'previewHeight': 100,
              'croppedImageBase64': oversizedPngBase64,
            },
          ],
        },
      ];

      for (final badArgs in invalidPayloads) {
        final badResult = await client.callTool(
          CallToolRequest(
            name: ToolNames.saveWidgetPreviewSelection.name,
            arguments: badArgs,
          ),
        );
        expect(badResult.isError, isTrue, reason: '$badArgs');
      }
    });

    test('viewer.html executes multi-region selection at 2x zoom, canvas PNG '
        'cropping, gallery Select mode, and zero-machine-prose ui/message in '
        'headless Chrome', () async {
      const localPm = LocalProcessManager();
      final chromeBin = const [
        'google-chrome',
        'chromium',
        'chromium-browser',
      ].firstWhereOrNull(localPm.canRun);
      if (chromeBin == null) {
        markTestSkipped('No headless Chrome binary available on PATH.');
        return;
      }

      final viewerHtml = buildWidgetPreviewViewerHtml(
        livePreviewPaneRpc: const {
          'uri': 'pane://preview-host/live',
          'method': 'custom.host/open-pane',
          'params': {'paneType': 'docked'},
        },
      );
      final escapedSrcdoc = const HtmlEscape(
        HtmlEscapeMode.attribute,
      ).convert(viewerHtml);

      final harnessHtml =
          '''
<!DOCTYPE html>
<html>
<body style="margin:0">
<iframe id="f" srcdoc="$escapedSrcdoc" style="width:760px;height:680px;border:0"></iframe>
<pre id="selection-e2e-result"></pre>
<script>
window.sentMessages = [];
let forcePaneError = false;
window.addEventListener('message', (ev) => {
  const msg = ev.data;
  if (!msg || msg.jsonrpc !== '2.0') return;
  window.sentMessages.push(msg);
  if (msg.method === 'ui/initialize') {
    ev.source.postMessage({
      jsonrpc: '2.0',
      id: msg.id,
      result: {
        protocolVersion: '2026-01-26',
        hostCapabilities: {serverTools: true, updateModelContext: true, message: true},
        hostContext: {theme: 'dark'}
      }
    }, '*');
  } else if (msg.method === 'tools/call') {
    const toolName = msg.params?.name;
    if (toolName === 'list_widget_previews') {
      ev.source.postMessage({
        jsonrpc: '2.0',
        id: msg.id,
        result: {structuredContent: {previews: []}}
      }, '*');
    } else if (toolName === 'save_widget_preview_selection') {
      ev.source.postMessage({
        jsonrpc: '2.0',
        id: msg.id,
        result: {
          content: [{type: 'text', text: '{}'}],
          structuredContent: {count: (msg.params?.arguments?.selections || []).length}
        }
      }, '*');
    } else {
      ev.source.postMessage({jsonrpc: '2.0', id: msg.id, result: {}}, '*');
    }
  } else if (msg.method === 'ui/update-model-context') {
    ev.source.postMessage({jsonrpc: '2.0', id: msg.id, result: {}}, '*');
  } else if (msg.method === 'ui/message') {
    ev.source.postMessage({jsonrpc: '2.0', id: msg.id, result: {}}, '*');
  } else if (msg.method === 'custom.host/open-pane') {
    ev.source.postMessage({
      jsonrpc: '2.0',
      id: msg.id,
      result: forcePaneError ? {isError: true} : {}
    }, '*');
  } else if (msg.method === 'ui/open-link') {
    ev.source.postMessage({jsonrpc: '2.0', id: msg.id, result: {}}, '*');
  }
});

function makePngBase64(w, h) {
  const c = document.createElement('canvas');
  c.width = w;
  c.height = h;
  const ctx = c.getContext('2d');
  ctx.fillStyle = '#2563eb';
  ctx.fillRect(0, 0, w / 2, h / 2);
  ctx.fillStyle = '#16a34a';
  ctx.fillRect(w / 2, 0, w / 2, h / 2);
  ctx.fillStyle = '#dc2626';
  ctx.fillRect(0, h / 2, w / 2, h / 2);
  ctx.fillStyle = '#ca8a04';
  ctx.fillRect(w / 2, h / 2, w / 2, h / 2);
  return c.toDataURL('image/png').replace(/^data:image\\/png;base64,/, '');
}

function readPngDims(b64) {
  const bin = atob(b64);
  if (bin.length < 24 || bin.charCodeAt(0) !== 0x89 || bin.substring(1, 4) !== 'PNG') {
    throw new Error('Invalid PNG header');
  }
  const w = ((bin.charCodeAt(16) << 24) >>> 0) + (bin.charCodeAt(17) << 16) + (bin.charCodeAt(18) << 8) + bin.charCodeAt(19);
  const h = ((bin.charCodeAt(20) << 24) >>> 0) + (bin.charCodeAt(21) << 16) + (bin.charCodeAt(22) << 8) + bin.charCodeAt(23);
  return [w, h];
}

function dragOn(cw, targetEl, x1, y1, x2, y2, opts = {}) {
  const base = {bubbles: true, cancelable: true, button: 0, pointerId: 1, shiftKey: Boolean(opts.shiftKey)};
  targetEl.dispatchEvent(new cw.PointerEvent('pointerdown', {...base, clientX: x1, clientY: y1}));
  cw.dispatchEvent(new cw.PointerEvent('pointermove', {...base, clientX: (x1 + x2) / 2, clientY: (y1 + y2) / 2}));
  const marqueeVisibleMidDrag = opts.checkMarquee ? !opts.checkMarquee.hidden : null;
  cw.dispatchEvent(new cw.PointerEvent('pointermove', {...base, clientX: x2, clientY: y2}));
  cw.dispatchEvent(new cw.PointerEvent('pointerup', {...base, clientX: x2, clientY: y2}));
  return marqueeVisibleMidDrag;
}

(async () => {
  const out = document.getElementById('selection-e2e-result');
  let payload;
  try {
    const f = document.getElementById('f');
    const initDeadline = Date.now() + 10000;
    while (!window.sentMessages.some((m) => m.method === 'ui/notifications/initialized') && Date.now() < initDeadline) {
      await new Promise((r) => setTimeout(r, 15));
    }
    const {contentWindow: cw, contentDocument: doc} = f;
    const q = (sel) => doc.querySelector(sel);
    const qa = (sel) => Array.from(doc.querySelectorAll(sel));
    const waitMs = (ms) => new Promise((r) => setTimeout(r, ms));
    const waitForDom = async (pred, label, timeoutMs = 10000) => {
      const deadline = Date.now() + timeoutMs;
      while (!pred() && Date.now() < deadline) {
        await waitMs(25);
      }
      if (!pred()) {
        throw new Error('Timeout waiting for ' + label + ' cards=' + qa('.gallery-card').length + ' thumbs=' + qa('.gallery-thumb-img').length + ' status=' + q('#status-text')?.textContent);
      }
    };

    const png400x200 = makePngBase64(400, 200);
    cw.postMessage({
      jsonrpc: '2.0',
      method: 'ui/notifications/tool-result',
      params: {
        structuredContent: {
          root: 'file:///project',
          previewId: 'package:app/card.dart::heroCard',
          name: 'Hero Card',
          renderedWidth: 200,
          renderedHeight: 100,
          pixelRatio: 2,
          brightness: 'dark',
          textScaleFactor: 1.3,
          imageBase64: png400x200,
          hasErrors: true,
          diagnostics: [{phase: 'paint', kind: 'overflow', summary: 'Right overflowed by 12 pixels'}],
          webPreviewUri: 'http://localhost:54321',
          livePreviewUrl: 'http://localhost:54321/live#embed=1&previewId=package%3Aapp%2Fcard.dart%3A%3AheroCard&dtdProxy=keepMe'
        }
      }
    }, '*');
    await waitForDom(() => Boolean(q('#preview-img').getAttribute('src')), 'single-img');

    // Zoom to 200% (2.0): Fit -> 100% -> 125% -> 150% -> 175% -> 200%.
    q('#zoom-reset-btn').click();
    for (let i = 0; i < 4; i++) q('#zoom-in-btn').click();
    const zoomReadout = q('#zoom-reset-btn').textContent;

    const stageCanvas = q('#stage-canvas');
    const imgRect = q('#preview-img').getBoundingClientRect();
    // At zoom=2.0 on 200x100 logical preview, imgRect is 400x200 CSS px.
    // Drag #1: (10%, 10%) -> (50%, 60%) => logical (20, 10, 80, 50), natural crop 160x100.
    const marqueeShown = dragOn(
      cw, stageCanvas,
      imgRect.left + imgRect.width * 0.1, imgRect.top + imgRect.height * 0.1,
      imgRect.left + imgRect.width * 0.5, imgRect.top + imgRect.height * 0.6,
      {checkMarquee: q('#marquee-box')},
    );
    // Drag #2: (60%, 20%) -> (90%, 80%) => logical (120, 20, 60, 60), natural crop 120x120.
    dragOn(
      cw, stageCanvas,
      imgRect.left + imgRect.width * 0.6, imgRect.top + imgRect.height * 0.2,
      imgRect.left + imgRect.width * 0.9, imgRect.top + imgRect.height * 0.8,
    );
    // Point #3 (< 4px): at (25%, 50%) => logical point (50, 50).
    dragOn(
      cw, stageCanvas,
      imgRect.left + imgRect.width * 0.25, imgRect.top + imgRect.height * 0.5,
      imgRect.left + imgRect.width * 0.25 + 1, imgRect.top + imgRect.height * 0.5 + 1,
    );

    const boxesBeforeDelete = qa('#selection-layer .selection-box').map((b) => ({
      id: b.dataset.selectionId,
      left: b.style.left,
      top: b.style.top,
      width: b.style.width,
      height: b.style.height,
    }));
    const chipsBeforeDelete = qa('#pin-chips .pin-chip > span').map((s) => s.textContent);

    // Delete #2 via its overlay badge x button -> remaining selections renumber 1..2!
    qa('#selection-layer .selection-remove-btn')[1].click();
    const chipsAfterDelete = qa('#pin-chips .pin-chip > span').map((s) => s.textContent);

    // Zoom down to Fit -> % overlay box stays at 10%/10%/40%/50%!
    q('#zoom-reset-btn').click();
    const boxAtFit = (() => {
      const b = q('#selection-layer .selection-box');
      return [b.style.left, b.style.top, b.style.width, b.style.height];
    })();

    // Button states with empty/whitespace #pin-note:
    const emptyPinBarState = {
      pinBarHidden: q('#pin-bar').hidden,
      attachDisabledWhenEmpty: q('#attach-btn').disabled,
      askDisabledWhenEmpty: q('#ask-btn').disabled,
      placeholder: q('#pin-note').placeholder,
    };
    q('#pin-note').value = '   ';
    q('#pin-note').dispatchEvent(new cw.Event('input', {bubbles: true}));
    const askDisabledWhenWhitespace = q('#ask-btn').disabled;
    const msgCountBeforeEmptyEnter = window.sentMessages.filter((m) => m.method === 'ui/message').length;
    q('#pin-note').dispatchEvent(new cw.KeyboardEvent('keydown', {key: 'Enter', bubbles: true, cancelable: true}));
    await new Promise((r) => setTimeout(r, 15));
    const msgCountAfterEmptyEnter = window.sentMessages.filter((m) => m.method === 'ui/message').length;

    const messagesAfter = (startIdx) => window.sentMessages.filter((_, idx) => idx >= startIdx);

    // Click Attach to Chat (#attach-btn) while #pin-note is empty!
    q('#pin-note').value = '';
    q('#pin-note').dispatchEvent(new cw.Event('input', {bubbles: true}));
    const beforeAttachIdx = window.sentMessages.length;
    q('#attach-btn').click();
    for (let i = 0; i < 30; i++) {
      if (messagesAfter(beforeAttachIdx).some((m) => m.method === 'ui/update-model-context')) break;
      await new Promise((r) => setTimeout(r, 10));
    }
    const attachMessages = messagesAfter(beforeAttachIdx);
    const attachSaveCall = attachMessages.find((m) => m.method === 'tools/call' && m.params?.name === 'save_widget_preview_selection');
    const attachCtxCall = attachMessages.find((m) => m.method === 'ui/update-model-context');
    const attachStatus = q('#status-text').textContent;
    const savedSel1 = attachSaveCall?.params?.arguments?.selections?.[0];
    const savedSel2 = attachSaveCall?.params?.arguments?.selections?.[1];
    const crop1Dims = savedSel1?.croppedImageBase64 ? readPngDims(savedSel1.croppedImageBase64) : null;

    // Click #pin-clear -> clears selections, saves [], and clears model context with content: []!
    const beforeClearIdx = window.sentMessages.length;
    q('#pin-clear').click();
    for (let i = 0; i < 30; i++) {
      if (messagesAfter(beforeClearIdx).some((m) => m.method === 'ui/update-model-context')) break;
      await new Promise((r) => setTimeout(r, 10));
    }
    const clearMessages = messagesAfter(beforeClearIdx);
    const clearSaveArgs = clearMessages.find((m) => m.method === 'tools/call' && m.params?.name === 'save_widget_preview_selection')?.params?.arguments;
    const clearCtxContent = clearMessages.find((m) => m.method === 'ui/update-model-context')?.params?.content;
    const pinBarHiddenAfterClear = q('#pin-bar').hidden;

    // Switch to Gallery ("All Previews") with 2 cards (including an 1100x550 image to test 1024px crop cap!).
    const largePng = makePngBase64(1100, 550);
    cw.postMessage({
      jsonrpc: '2.0',
      method: 'ui/notifications/tool-result',
      params: {
        structuredContent: {
          root: 'file:///project',
          previewId: '*',
          isGallery: true,
          totalCount: 2,
          errorCount: 0,
          previews: [
            {id: 'package:app/a.dart::cardA', previewId: 'package:app/a.dart::cardA', name: 'Card A', group: 'Cards', renderedWidth: 220, renderedHeight: 110, pixelRatio: 5, imageBase64: largePng, hasErrors: false, diagnostics: []},
            {id: 'package:app/b.dart::cardB', previewId: 'package:app/b.dart::cardB', name: 'Card B', group: 'Cards', renderedWidth: 200, renderedHeight: 100, pixelRatio: 2, imageBase64: png400x200, hasErrors: false, diagnostics: []}
          ],
          webPreviewUri: 'http://localhost:54321',
          livePreviewUrl: 'http://localhost:54321/live#embed=1&previewId=*&dtdProxy=keepMe'
        }
      }
    }, '*');
    await waitForDom(() => qa('.gallery-thumb-img').length === 2, 'gallery-imgs');

    // Enable Select mode + step zoom to 125%: verify select=1 + zoom=1.25 + dtdProxy=keepMe forwarding!
    q('#select-mode-btn').click();
    q('#zoom-in-btn').click();
    const selectModeAriaOn = q('#select-mode-btn').getAttribute('aria-pressed');
    forcePaneError = true;
    const beforeLiveIdx = window.sentMessages.length;
    q('#live-btn').click();
    for (let i = 0; i < 20; i++) {
      if (messagesAfter(beforeLiveIdx).some((m) => m.method === 'ui/open-link')) break;
      await new Promise((r) => setTimeout(r, 5));
    }
    const liveMsgs = messagesAfter(beforeLiveIdx);
    const livePaneParams = liveMsgs.find((m) => m.method === 'custom.host/open-pane')?.params;
    const liveOpenUrl = liveMsgs.find((m) => m.method === 'ui/open-link')?.params?.url;

    // Drag across full Card A (0..100% -> 1100px source width capped to 1024px!) in Select mode without navigating away!
    const thumbWraps = qa('.gallery-thumb-wrap');
    const cardAImg = thumbWraps[0].querySelector('img').getBoundingClientRect();
    dragOn(cw, thumbWraps[0], cardAImg.left, cardAImg.top, cardAImg.right, cardAImg.bottom);
    const stillInGalleryAfterSelectModeDrag = !q('#gallery-root').hidden;

    // Escape once exits Select mode while preserving selection #1!
    cw.dispatchEvent(new cw.KeyboardEvent('keydown', {key: 'Escape', bubbles: true, cancelable: true}));
    const selectModeAriaAfterEsc = q('#select-mode-btn').getAttribute('aria-pressed');
    const countAfterFirstEsc = qa('#pin-chips .pin-chip').length;

    // Hold Shift + drag on Card B while Select mode is OFF -> appends #2 without navigating away!
    const cardBImg = thumbWraps[1].querySelector('img').getBoundingClientRect();
    dragOn(
      cw, thumbWraps[1],
      cardBImg.left + cardBImg.width * 0.2, cardBImg.top + cardBImg.height * 0.2,
      cardBImg.left + cardBImg.width * 0.7, cardBImg.top + cardBImg.height * 0.7,
      {shiftKey: true},
    );
    const stillInGalleryAfterShiftDrag = !q('#gallery-root').hidden;
    const multiCardChips = qa('#pin-chips .pin-chip > span').map((s) => s.textContent);

    // Enter user prompt and click Send (#ask-btn)!
    q('#pin-note').value = 'Increase card border radius';
    q('#pin-note').dispatchEvent(new cw.Event('input', {bubbles: true}));
    const askEnabledWithNote = !q('#ask-btn').disabled;

    const beforeSendIdx = window.sentMessages.length;
    q('#ask-btn').click();
    for (let i = 0; i < 40; i++) {
      if (messagesAfter(beforeSendIdx).some((m) => m.method === 'ui/message')) break;
      await new Promise((r) => setTimeout(r, 10));
    }
    await new Promise((r) => setTimeout(r, 20));
    const sendMessages = messagesAfter(beforeSendIdx);
    const sendMethodOrder = sendMessages.filter((m) => m.method && m.method !== 'ui/notifications/size-changed').map((m) => m.method);
    const sendSaveCall = sendMessages.find((m) => m.method === 'tools/call' && m.params?.name === 'save_widget_preview_selection');
    const sendCtxCall = sendMessages.find((m) => m.method === 'ui/update-model-context');
    const sendMsgCall = sendMessages.find((m) => m.method === 'ui/message');
    const cappedCropDims = readPngDims(sendSaveCall.params.arguments.selections[0].croppedImageBase64);
    const postSendBarHidden = q('#pin-bar').hidden;
    const postSendNoteValue = q('#pin-note').value;

    payload = {
      ok: true,
      zoomReadout,
      marqueeShown,
      boxesBeforeDelete,
      chipsBeforeDelete,
      chipsAfterDelete,
      boxAtFit,
      emptyPinBarState,
      askDisabledWhenWhitespace,
      emptyEnterBlocked: msgCountAfterEmptyEnter === msgCountBeforeEmptyEnter,
      attachStatus,
      savedSel1: {
        id: savedSel1.id, index: savedSel1.index, kind: savedSel1.kind,
        previewId: savedSel1.previewId, previewName: savedSel1.previewName,
        x: savedSel1.x, y: savedSel1.y, width: savedSel1.width, height: savedSel1.height,
        previewWidth: savedSel1.previewWidth, previewHeight: savedSel1.previewHeight,
        brightness: savedSel1.brightness, textScale: savedSel1.textScale, zoom: savedSel1.zoom,
        hasCrop: Boolean(savedSel1.croppedImageBase64),
      },
      savedSel2: {
        id: savedSel2.id, index: savedSel2.index, kind: savedSel2.kind,
        x: savedSel2.x, y: savedSel2.y, width: savedSel2.width, height: savedSel2.height,
      },
      crop1Dims,
      attachCtxBlocks: attachCtxCall?.params?.content,
      clearSaveCount: clearSaveArgs?.selections?.length,
      clearCtxContent,
      pinBarHiddenAfterClear,
      selectModeAriaOn,
      livePaneParams,
      liveOpenUrl,
      stillInGalleryAfterSelectModeDrag,
      selectModeAriaAfterEsc,
      countAfterFirstEsc,
      stillInGalleryAfterShiftDrag,
      multiCardChips,
      askEnabledWithNote,
      sendMethodOrder,
      sendCtxBlocks: sendCtxCall?.params?.content,
      sendMsgParams: sendMsgCall?.params,
      cappedCropDims,
      postSendBarHidden,
      postSendNoteValue,
    };
  } catch (err) {
    payload = {ok: false, error: String(err && err.stack || err)};
  }
  out.textContent = JSON.stringify(payload);
})();
</script>
</body>
</html>
''';

      final tempDir = await Directory.systemTemp.createTemp(
        'wp_selection_dom_',
      );
      addTearDown(() async {
        try {
          await tempDir.delete(recursive: true);
        } on FileSystemException {
          // Ignore cleanup errors.
        }
      });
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
      final dom = procResult.stdout as String;
      final match = RegExp(
        r'<pre id="selection-e2e-result">([^<]+)</pre>',
      ).firstMatch(dom);
      expect(match, isNotNull, reason: 'Missing selection-e2e-result in DOM');
      final rawJson = match!
          .group(1)!
          .replaceAll('&quot;', '"')
          .replaceAll('&amp;', '&')
          .replaceAll('&lt;', '<')
          .replaceAll('&gt;', '>');
      final res = (jsonDecode(rawJson) as Map<Object?, Object?>)
          .cast<String, Object?>();
      expect(res['ok'], isTrue, reason: '$res');
      expect(res['zoomReadout'], '200%');
      expect(res['marqueeShown'], isTrue);
      expect(res['chipsBeforeDelete'], ['#1 80x50', '#2 60x60', '#3 (50, 50)']);
      expect(res['chipsAfterDelete'], ['#1 80x50', '#2 (50, 50)']);
      expect(res['boxAtFit'], ['10%', '10%', '40%', '50%']);

      final emptyPinBarState = (res['emptyPinBarState'] as Map)
          .cast<String, Object?>();
      expect(emptyPinBarState['pinBarHidden'], isFalse);
      expect(emptyPinBarState['attachDisabledWhenEmpty'], isFalse);
      expect(emptyPinBarState['askDisabledWhenEmpty'], isTrue);
      expect(
        emptyPinBarState['placeholder'],
        'Describe change for selected regions...',
      );
      expect(res['askDisabledWhenWhitespace'], isTrue);
      expect(res['emptyEnterBlocked'], isTrue);

      expect(res['attachStatus'], 'Attached #1..#2 to chat');
      expect(res['savedSel1'], {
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
      });
      expect(res['savedSel2'], {
        'id': 'sel-2',
        'index': 2,
        'kind': 'point',
        'x': 50,
        'y': 50,
        'width': 0,
        'height': 0,
      });
      expect(res['crop1Dims'], [160, 100]);

      final attachCtxBlocks = (res['attachCtxBlocks'] as List<Object?>)
          .cast<Map<String, Object?>>();
      expect(attachCtxBlocks, hasLength(2));
      expect(attachCtxBlocks[0]['type'], 'text');
      expect(
        attachCtxBlocks[0]['text'] as String,
        allOf([
          contains('#1 [region] package:app/card.dart::heroCard'),
          contains('region {x: 20, y: 10, width: 80, height: 50}'),
          contains('Right overflowed by 12 pixels'),
          contains('#2 [point] package:app/card.dart::heroCard'),
        ]),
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

      expect(res['clearSaveCount'], 0);
      expect(res['clearCtxContent'], isEmpty);
      expect(res['pinBarHiddenAfterClear'], isTrue);

      expect(res['selectModeAriaOn'], 'true');
      final livePaneParams = (res['livePaneParams'] as Map)
          .cast<String, Object?>();
      expect(livePaneParams['paneType'], 'docked');
      expect(
        livePaneParams['uri'] as String,
        allOf([
          startsWith('pane://preview-host/live?'),
          contains('zoom=1.25'),
          contains('select=1'),
        ]),
      );
      expect(
        res['liveOpenUrl'] as String,
        allOf([
          contains('zoom=1.25'),
          contains('select=1'),
          contains('dtdProxy=keepMe'),
        ]),
      );
      expect(res['stillInGalleryAfterSelectModeDrag'], isTrue);
      expect(res['selectModeAriaAfterEsc'], 'false');
      expect(res['countAfterFirstEsc'], 1);
      expect(res['stillInGalleryAfterShiftDrag'], isTrue);
      final multiCardChips = (res['multiCardChips'] as List<Object?>)
          .cast<String>();
      expect(multiCardChips, hasLength(2));
      expect(multiCardChips[0], startsWith('Card A #1 '));
      expect(multiCardChips[1], 'Card B #2 100x50');

      expect(res['askEnabledWithNote'], isTrue);
      expect(res['sendMethodOrder'], [
        'tools/call',
        'ui/update-model-context',
        'ui/message',
      ]);
      final sendCtxBlocks = (res['sendCtxBlocks'] as List<Object?>)
          .cast<Map<String, Object?>>();
      expect(sendCtxBlocks, hasLength(2));
      expect(
        sendCtxBlocks[0]['text'] as String,
        allOf([
          contains('package:app/a.dart::cardA'),
          contains('package:app/b.dart::cardB'),
          contains('region {x: 40, y: 20, width: 100, height: 50}'),
        ]),
      );
      expect(sendCtxBlocks[1]['type'], 'resource_link');
      expect(sendCtxBlocks[1]['uri'], 'widget-preview://selection/latest');

      // CRITICAL: ui/message must contain ONLY the verbatim user note!
      expect(res['sendMsgParams'], {
        'role': 'user',
        'content': [
          {'type': 'text', 'text': 'Increase card border radius'},
        ],
      });

      final cappedCropDims = (res['cappedCropDims'] as List<Object?>)
          .cast<int>();
      expect(cappedCropDims[0], 1024);
      expect(cappedCropDims[1], lessThanOrEqualTo(1024));
      expect(res['postSendBarHidden'], isTrue);
      expect(res['postSendNoteValue'], '');
    });

    test('viewer.html cancels stale rerender on tool-cancelled, responds to '
        'resource-teardown, and sanitizes non-http status URLs in headless '
        'Chrome', () async {
      final res = await _runViewerChromeTest(client, '''
  cw.postMessage({
    jsonrpc: '2.0',
    method: 'ui/notifications/tool-result',
    params: {
      content: [],
      structuredContent: {
        root: 'file:///project',
        previewId: 'package:app/a.dart::p1',
        name: 'P1',
        renderedWidth: 200,
        renderedHeight: 100,
        pixelRatio: 1,
        imageBase64: '$_samplePngBase64',
        webPreviewUri: 'javascript:alert(1)',
        hasErrors: false,
        diagnostics: []
      }
    }
  }, '*');
  await waitForDom(() => !q('#image-wrap').hidden && q('#preview-img').complete, 'single-img');

  q('#live-btn').click();
  await waitForDom(() => q('#status-text').textContent.includes('javascript:alert(1)'), 'unsafe-url-status');
  const hasAnchorForJsUrl = q('#status-text a') !== null;

  q('#sync-btn').click();
  await waitForDom(() => pendingRenderResolvers.length === 1, 'sync-in-flight');
  cw.postMessage({
    jsonrpc: '2.0',
    method: 'ui/notifications/tool-cancelled',
    params: {reason: 'user stopped'}
  }, '*');
  await waitForDom(() => q('#status-text').textContent === 'Preview cancelled: user stopped', 'cancelled-status');
  pendingRenderResolvers.shift()();
  await new Promise((r) => setTimeout(r, 30));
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
  const teardownResult = await teardownPromise;

  payload = {ok: true, hasAnchorForJsUrl, statusAfterStaleResolve, teardownResult};
''');
      if (res == null) {
        markTestSkipped('No headless Chrome binary available on PATH.');
        return;
      }
      expect(res['ok'], isTrue, reason: '$res');
      expect(res['hasAnchorForJsUrl'], isFalse);
      expect(res['statusAfterStaleResolve'], 'Preview cancelled: user stopped');
      expect(res['teardownResult'], <String, Object?>{});
    });

    test('viewer.html resets imageDecodePending on 0-inline gallery and '
        'cancels lazy fetch on cached card click in headless Chrome', () async {
      final res = await _runViewerChromeTest(client, '''
  // 1. Trigger imageDecodePending = true via single preview, then immediately send 0-inline gallery.
  cw.postMessage({
    jsonrpc: '2.0',
    method: 'ui/notifications/tool-result',
    params: {
      content: [],
      structuredContent: {
        root: 'file:///project',
        previewId: 'package:app/a.dart::p1',
        name: 'P1',
        renderedWidth: 120,
        renderedHeight: 120,
        pixelRatio: 1,
        imageBase64: '$_samplePngBase64',
        hasErrors: false,
        diagnostics: []
      }
    }
  }, '*');
  const sizeCountBeforeZeroInline = window.sentMessages.filter((m) => m.method === 'ui/notifications/size-changed').length;
  cw.postMessage({
    jsonrpc: '2.0',
    method: 'ui/notifications/tool-result',
    params: {
      content: [],
      structuredContent: {
        root: 'file:///project',
        previewId: '*',
        isGallery: true,
        totalCount: 8,
        errorCount: 0,
        previews: Array.from({length: 8}, (_, i) => ({
          id: 'package:app/deferred.dart::d' + (i + 1),
          previewId: 'package:app/deferred.dart::d' + (i + 1),
          name: 'D' + (i + 1),
          group: 'G',
          renderedWidth: 100,
          renderedHeight: 100,
          imageDeferred: true,
          hasErrors: false,
          diagnostics: []
        }))
      }
    }
  }, '*');
  await waitForDom(() => !q('#gallery-root').hidden && qa('.gallery-thumb-note').length === 8, 'zero-inline-gallery');
  await waitForDom(() => window.sentMessages.filter((m) => m.method === 'ui/notifications/size-changed').length > sizeCountBeforeZeroInline, 'zero-inline-size-changed');
  const sizeCountAfterZeroInline = window.sentMessages.filter((m) => m.method === 'ui/notifications/size-changed').length;

  // 2. Gallery with 1 cached card + 2 deferred cards: clicking cached card cancels remaining lazy fetches.
  lazyFetchCalls.length = 0;
  pendingRenderResolvers.length = 0;
  cw.postMessage({
    jsonrpc: '2.0',
    method: 'ui/notifications/tool-result',
    params: {
      content: [],
      structuredContent: {
        root: 'file:///project',
        previewId: '*',
        isGallery: true,
        totalCount: 3,
        errorCount: 0,
        previews: [
          {id: 'package:app/cached.dart::c1', previewId: 'package:app/cached.dart::c1', name: 'Cached', group: 'G', renderedWidth: 150, renderedHeight: 150, imageBase64: '$_samplePngBase64', hasErrors: false, diagnostics: []},
          {id: 'package:app/deferred.dart::d1', previewId: 'package:app/deferred.dart::d1', name: 'D1', group: 'G', renderedWidth: 100, renderedHeight: 100, imageDeferred: true, hasErrors: false, diagnostics: []},
          {id: 'package:app/deferred.dart::d2', previewId: 'package:app/deferred.dart::d2', name: 'D2', group: 'G', renderedWidth: 100, renderedHeight: 100, imageDeferred: true, hasErrors: false, diagnostics: []}
        ]
      }
    }
  }, '*');
  await waitForDom(() => lazyFetchCalls.length === 1, 'first-lazy-fetch');
  qa('.gallery-card')[0].click();
  await waitForDom(() => !q('#image-wrap').hidden, 'cached-card-focused');
  pendingRenderResolvers.shift()();
  await new Promise((r) => setTimeout(r, 40));

  payload = {
    ok: true,
    sizeCountBeforeZeroInline,
    sizeCountAfterZeroInline,
    lazyCallsAfterCachedClick: [...lazyFetchCalls]
  };
''');
      if (res == null) {
        markTestSkipped('No headless Chrome binary available on PATH.');
        return;
      }
      expect(res['ok'], isTrue, reason: '$res');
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
  // 1. Narrow 20x20 preview: stepZoom(-1) uses previewImg width (<= 20px -> 75%).
  const c20 = document.createElement('canvas');
  c20.width = 20;
  c20.height = 20;
  const png20 = c20.toDataURL('image/png').split(',')[1];
  cw.postMessage({
    jsonrpc: '2.0',
    method: 'ui/notifications/tool-result',
    params: {
      content: [],
      structuredContent: {
        root: 'file:///project',
        previewId: 'package:app/a.dart::p1',
        name: 'P1',
        renderedWidth: 20,
        renderedHeight: 20,
        pixelRatio: 1,
        imageBase64: png20,
        hasErrors: false,
        diagnostics: []
      }
    }
  }, '*');
  await waitForDom(() => !q('#image-wrap').hidden && q('#preview-img').complete && q('#preview-img').getBoundingClientRect().width >= 18, 'narrow-img');
  q('#zoom-out-btn').click();
  const zoomOutFromNarrow = q('#zoom-reset-btn').textContent;

  // 2. 32-selection cap and Attach save-failure surfacing.
  const stageCanvas = q('#stage-canvas');
  const rect = q('#preview-img').getBoundingClientRect();
  for (let i = 0; i < 33; i++) {
    stageCanvas.dispatchEvent(new cw.MouseEvent('click', {
      bubbles: true,
      cancelable: true,
      clientX: rect.left + 1 + (i % 18),
      clientY: rect.top + 1 + Math.floor(i / 18),
    }));
  }
  const chipCountAtCap = qa('#pin-chips .pin-chip').length;
  const capStatus = q('#status-text').textContent;

  failSaveSelection = true;
  q('#attach-btn').click();
  await waitForDom(() => q('#status-text').textContent.includes('failed to save selection resource'), 'attach-save-fail-status');
  const attachFailStatus = q('#status-text').textContent;

  payload = {ok: true, zoomOutFromNarrow, chipCountAtCap, capStatus, attachFailStatus};
''');
      if (res == null) {
        markTestSkipped('No headless Chrome binary available on PATH.');
        return;
      }
      expect(res['ok'], isTrue, reason: '$res');
      expect(res['zoomOutFromNarrow'], '75%');
      expect(res['chipCountAtCap'], 32);
      expect(
        res['capStatus'],
        'Selection limit (32) reached. Remove or clear selections to add more.',
      );
      expect(
        res['attachFailStatus'],
        'Attached #1..#32 text only (failed to save selection resource).',
      );
    });

    test('resolves Pub Workspace member roots to approved enclosing workspace '
        'root and shares one headless session', () async {
      const wsPath = '/ws';
      const pkgAPath = '$wsPath/packages/pkg_a';
      const pkgBPath = '$wsPath/packages/pkg_b';
      const nestedSubPkgPath = '$pkgBPath/sub_pkg';
      fileSystem.file('$wsPath/pubspec.yaml')
        ..createSync(recursive: true)
        ..writeAsStringSync('''
name: my_workspace
environment:
  sdk: ^3.12.0
workspace:
  - packages/*
''');
      fileSystem.file('$pkgAPath/pubspec.yaml')
        ..createSync(recursive: true)
        ..writeAsStringSync('''
name: pkg_a
resolution: workspace
''');
      fileSystem.file('$pkgAPath/lib/a.dart')
        ..createSync(recursive: true)
        ..writeAsStringSync('// preview a\n');
      fileSystem.file('$pkgBPath/pubspec.yaml')
        ..createSync(recursive: true)
        ..writeAsStringSync('''
name: pkg_b
resolution: workspace
workspace:
  - sub_pkg
''');
      fileSystem.file('$nestedSubPkgPath/pubspec.yaml')
        ..createSync(recursive: true)
        ..writeAsStringSync('''
name: sub_pkg
resolution: workspace
''');

      final wsRoot = testHarness.rootForPath(wsPath);
      testHarness.mcpClient.addRoot(wsRoot);

      final headlessDtd = await _FakeDtdBroker.start();
      addTearDown(headlessDtd.close);

      Map<String, Object?>? receivedListParams;
      headlessDtd.registerPreviewSession(
        previewService: 'widget-preview-ws',
        scaffoldService: 'PreviewScaffold-ws',
        projectRoot: wsPath,
        onListPreviews: (params) {
          receivedListParams = params;
          return {
            'type': 'PreviewListResponse',
            'previews': [
              {
                'id': 'package:pkg_a/a.dart::aPreview',
                'name': 'A',
                'hasError': false,
              },
            ],
          };
        },
        onSyncPreviews: (_) => {
          'type': 'SyncPreviewsResponse',
          'compileSuccess': true,
        },
        onCapturePreview: (params) => {
          'type': 'CapturePreviewResponse',
          'previewId': params['previewId'],
          'name': 'B',
          'renderedWidth': 200.0,
          'renderedHeight': 100.0,
          'pixelRatio': 1.0,
          'imageBase64': _samplePngBase64,
          'unchangedFromPrevious': false,
          'hasErrors': false,
          'diagnostics': <Map<String, Object?>>[],
        },
      );

      final startedWorkingDirs = <String?>[];
      processManager.onStart(
        [
          sdk.flutterExecutablePath,
          'widget-preview',
          'start',
          '--headless',
          '--machine',
        ],
        (workingDirectory) {
          startedWorkingDirs.add(workingDirectory);
          final process = _ControllableProcess(pid: 8888);
          final startedEvent = jsonEncode([
            {
              'event': 'widget_preview.started',
              'params': {
                'url': 'http://localhost:54321',
                'dtdUri': headlessDtd.uri.toString(),
                'previewService': 'widget-preview-ws',
                'scaffoldService': 'PreviewScaffold-ws',
                'projectRoot': wsPath,
              },
            },
          ]);
          process.emitStdout('$startedEvent\n');
          return process;
        },
      );

      final listResult = await client.callTool(
        CallToolRequest(
          name: ToolNames.listWidgetPreviews.name,
          arguments: {
            ParameterNames.root: 'file://$pkgAPath',
            ParameterNames.fileUri: 'lib/a.dart',
          },
        ),
      );
      expect(listResult.isError, isNot(true));
      expect(startedWorkingDirs, [wsPath]);
      expect(receivedListParams, {
        'fileUri': 'file://$pkgAPath/lib/a.dart',
        'sync': true,
      });

      final renderResult = await client.callTool(
        CallToolRequest(
          name: ToolNames.renderWidgetPreview.name,
          arguments: {
            ParameterNames.root: 'file://$pkgBPath',
            ParameterNames.previewId: 'package:pkg_b/b.dart::bPreview',
          },
        ),
      );
      expect(renderResult.isError, isFalse);
      expect(processManager.startedCommands, hasLength(1));
      expect(renderResult.structuredContent!['root'], wsRoot.uri);

      final stopResult = await client.callTool(
        CallToolRequest(
          name: ToolNames.stopWidgetPreview.name,
          arguments: {ParameterNames.root: 'file://$nestedSubPkgPath'},
        ),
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
        fileSystem.file('$wsPath/pubspec.yaml')
          ..createSync(recursive: true)
          ..writeAsStringSync('''
name: confined_workspace
environment:
  sdk: ^3.12.0
workspace:
  - packages/pkg_a
  - packages/pkg_b
''');
        fileSystem.file('$pkgAPath/pubspec.yaml')
          ..createSync(recursive: true)
          ..writeAsStringSync('''
name: pkg_a
resolution: workspace
''');
        fileSystem.file('$unlistedPath/pubspec.yaml')
          ..createSync(recursive: true)
          ..writeAsStringSync('''
name: unlisted
resolution: workspace
''');
        fileSystem.file('$malformedPath/pubspec.yaml')
          ..createSync(recursive: true)
          ..writeAsStringSync(':\n\tinvalid_yaml');

        testHarness.mcpClient.removeRoot(projectRoot);
        final pkgARoot = testHarness.rootForPath(pkgAPath);
        final unlistedRoot = testHarness.rootForPath(unlistedPath);
        final malformedRoot = testHarness.rootForPath(malformedPath);
        testHarness.mcpClient
          ..addRoot(pkgARoot)
          ..addRoot(unlistedRoot)
          ..addRoot(malformedRoot);

        final externalDtd = await _FakeDtdBroker.start();
        addTearDown(externalDtd.close);

        externalDtd.registerPreviewSession(
          previewService: 'widget-preview-ext-ws',
          scaffoldService: 'PreviewScaffold-ext-ws',
          projectRoot: wsPath,
          onListPreviews: (_) => {
            'type': 'PreviewListResponse',
            'previews': [
              {
                'id': 'package:pkg_a/card.dart::cardPreview',
                'name': 'Workspace Card',
                'hasError': false,
              },
            ],
          },
        );

        processManager.onRun(
          [sdk.dartExecutablePath, 'tooling-daemon', '--list'],
          (_) => ProcessResult(
            200,
            0,
            jsonEncode([
              {'wsUri': externalDtd.uri.toString(), 'workspaceRoot': wsPath},
            ]),
            '',
          ),
        );

        final attachedResult = await client.callTool(
          CallToolRequest(
            name: ToolNames.listWidgetPreviews.name,
            arguments: {ParameterNames.root: pkgARoot.uri},
          ),
        );
        expect(attachedResult.isError, isNot(true));
        expect(
          (attachedResult.content.single as TextContent).text,
          contains('package:pkg_a/card.dart::cardPreview'),
        );
        expect(processManager.startedCommands, isEmpty);

        // Unlisted or malformed members do not match `/ws_confined` on DTD and
        // stay confined to their own approved directories when spawning.
        final fallbackWorkingDirs = <String?>[];
        var nextPid = 9100;
        processManager.onStart(
          [
            sdk.flutterExecutablePath,
            'widget-preview',
            'start',
            '--headless',
            '--machine',
          ],
          (workingDirectory) {
            fallbackWorkingDirs.add(workingDirectory);
            final process = _ControllableProcess(pid: nextPid++);
            unawaited(process.completeExit(1));
            return process;
          },
        );

        final unlistedResult = await client.callTool(
          CallToolRequest(
            name: ToolNames.listWidgetPreviews.name,
            arguments: {ParameterNames.root: unlistedRoot.uri},
          ),
        );
        expect(unlistedResult.isError, isTrue);

        final malformedResult = await client.callTool(
          CallToolRequest(
            name: ToolNames.listWidgetPreviews.name,
            arguments: {ParameterNames.root: malformedRoot.uri},
          ),
        );
        expect(malformedResult.isError, isTrue);
        expect(fallbackWorkingDirs, [unlistedPath, malformedPath]);
      },
    );

    test(
      'save_widget_preview_selection rejects > 32 selections and > 16MB total '
      'crop bytes',
      () async {
        final tooManyResult = await client.callTool(
          CallToolRequest(
            name: ToolNames.saveWidgetPreviewSelection.name,
            arguments: {
              ParameterNames.selections: [
                for (var i = 0; i < 33; i++)
                  {
                    'kind': 'point',
                    'previewId': 'package:app/a.dart::p1',
                    'x': i,
                    'y': i,
                  },
              ],
            },
          ),
        );
        expect(tooManyResult.isError, isTrue);
        expect(
          (tooManyResult.content.single as TextContent).text,
          contains('exceeds maximum of 32'),
        );

        final largePngBytes = Uint8List(4 * 1024 * 1024)
          ..setRange(0, 8, [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
        final largePngBase64 = base64Encode(largePngBytes);
        final tooHeavyResult = await client.callTool(
          CallToolRequest(
            name: ToolNames.saveWidgetPreviewSelection.name,
            arguments: {
              ParameterNames.selections: [
                for (var i = 0; i < 5; i++)
                  {
                    'kind': 'region',
                    'previewId': 'package:app/a.dart::p1',
                    'x': 0,
                    'y': 0,
                    'width': 10,
                    'height': 10,
                    'croppedImageBase64': largePngBase64,
                  },
              ],
            },
          ),
        );
        expect(tooHeavyResult.isError, isTrue);
        expect(
          (tooHeavyResult.content.single as TextContent).text,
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
        processManager.onStart(
          [
            sdk.flutterExecutablePath,
            'widget-preview',
            'start',
            '--headless',
            '--machine',
          ],
          (_) {
            if (!startInvoked.isCompleted) startInvoked.complete();
            return startCompleter.future;
          },
        );

        final listFuture = client.callTool(
          CallToolRequest(
            name: ToolNames.listWidgetPreviews.name,
            arguments: {ParameterNames.root: projectRoot.uri},
          ),
        );
        await startInvoked.future;

        final stopResult = await client.callTool(
          CallToolRequest(
            name: ToolNames.stopWidgetPreview.name,
            arguments: {ParameterNames.root: projectRoot.uri},
          ),
        );
        expect(stopResult.isError, isFalse);
        expect(stopResult.structuredContent, {'stopped': true});

        final process = _ControllableProcess(pid: 7777);
        startCompleter.complete(process);
        final listResult = await listFuture;
        expect(listResult.isError, isTrue);
        expect(processManager.killedPids, contains(7777));
      },
    );

    test('render_widget_preview gallery aborts gallery capture when scaffold '
        'disappears mid-capture', () async {
      final headlessDtd = await _FakeDtdBroker.start();
      addTearDown(headlessDtd.close);

      headlessDtd.registerPreviewSession(
        previewService: 'widget-preview-gallery-transient',
        scaffoldService: 'PreviewScaffold-gallery-transient',
        projectRoot: _projectPath,
        onSyncPreviews: (_) => {
          'type': 'SyncPreviewsResponse',
          'compileSuccess': true,
        },
        onListPreviews: (_) => {
          'type': 'PreviewListResponse',
          'previews': [
            {'id': 'package:app/a.dart::p1', 'name': 'P1', 'hasError': false},
          ],
        },
        onCapturePreview: (_) {
          headlessDtd.unregisterService('PreviewScaffold-gallery-transient');
          throw RpcException.methodNotFound(
            'PreviewScaffold-gallery-transient.capturePreview',
          );
        },
      );

      final process = _ControllableProcess(pid: 7878);
      processManager.onStart(
        [
          sdk.flutterExecutablePath,
          'widget-preview',
          'start',
          '--headless',
          '--machine',
        ],
        (_) {
          final startedPayload = jsonEncode([
            {
              'event': 'widget_preview.started',
              'params': {
                'url': 'http://localhost:54321',
                'dtdUri': headlessDtd.uri.toString(),
                'previewService': 'widget-preview-gallery-transient',
                'scaffoldService': 'PreviewScaffold-gallery-transient',
                'projectRoot': _projectPath,
              },
            },
          ]);
          process.emitStdout('$startedPayload\n');
          return process;
        },
      );

      final galleryResult = await client.callTool(
        CallToolRequest(
          name: ToolNames.renderWidgetPreview.name,
          arguments: {ParameterNames.root: projectRoot.uri},
        ),
      );
      expect(galleryResult.isError, isTrue);
      expect(
        (galleryResult.content.single as TextContent).text,
        contains('RPC error'),
      );
      expect(processManager.killedPids, isEmpty);
    });

    test('omits non-http/https webPreviewUri from structuredContent and '
        'livePreviewUrl', () async {
      final headlessDtd = await _FakeDtdBroker.start();
      addTearDown(headlessDtd.close);

      headlessDtd.registerPreviewSession(
        previewService: 'widget-preview-unsafe-url',
        scaffoldService: 'PreviewScaffold-unsafe-url',
        projectRoot: _projectPath,
        webPreviewUri: 'javascript:alert(1)',
        onSyncPreviews: (_) => {
          'type': 'SyncPreviewsResponse',
          'compileSuccess': true,
        },
        onCapturePreview: (params) => {
          'type': 'CapturePreviewResponse',
          'previewId': params['previewId'],
          'renderedWidth': 100.0,
          'renderedHeight': 100.0,
          'pixelRatio': 1.0,
          'imageBase64': _samplePngBase64,
          'unchangedFromPrevious': false,
          'hasErrors': false,
          'diagnostics': <Map<String, Object?>>[],
        },
      );

      processManager.onStart(
        [
          sdk.flutterExecutablePath,
          'widget-preview',
          'start',
          '--headless',
          '--machine',
        ],
        (_) {
          final process = _ControllableProcess(pid: 7979);
          final startedPayload = jsonEncode([
            {
              'event': 'widget_preview.started',
              'params': {
                'url': 'javascript:alert(1)',
                'dtdUri': headlessDtd.uri.toString(),
                'previewService': 'widget-preview-unsafe-url',
                'scaffoldService': 'PreviewScaffold-unsafe-url',
                'projectRoot': _projectPath,
              },
            },
          ]);
          process.emitStdout('$startedPayload\n');
          return process;
        },
      );

      final renderResult = await client.callTool(
        CallToolRequest(
          name: ToolNames.renderWidgetPreview.name,
          arguments: {
            ParameterNames.root: projectRoot.uri,
            ParameterNames.previewId: 'package:app/a.dart::p1',
          },
        ),
      );
      expect(renderResult.isError, isFalse);
      expect(
        renderResult.structuredContent!.containsKey('webPreviewUri'),
        isFalse,
      );
      expect(
        renderResult.structuredContent!.containsKey('livePreviewUrl'),
        isFalse,
      );
    });

    test(
      'resolves Pub Workspace ** globstar entries for nested members',
      () async {
        const wsPath = '/ws_globstar';
        const nestedPkgPath = '$wsPath/packages/group/nested_pkg';
        fileSystem.file('$wsPath/pubspec.yaml')
          ..createSync(recursive: true)
          ..writeAsStringSync('''
name: globstar_ws
environment:
  sdk: ^3.12.0
workspace:
  - packages/**
''');
        fileSystem.file('$nestedPkgPath/pubspec.yaml')
          ..createSync(recursive: true)
          ..writeAsStringSync('''
name: nested_pkg
resolution: workspace
''');
        testHarness.mcpClient.addRoot(testHarness.rootForPath(wsPath));

        final externalDtd = await _FakeDtdBroker.start();
        addTearDown(externalDtd.close);
        externalDtd.registerPreviewSession(
          previewService: 'widget-preview-globstar',
          scaffoldService: 'PreviewScaffold-globstar',
          projectRoot: wsPath,
          onListPreviews: (_) => {
            'type': 'PreviewListResponse',
            'previews': [
              {
                'id': 'package:nested_pkg/a.dart::p1',
                'name': 'P1',
                'hasError': false,
              },
            ],
          },
        );
        processManager.onRun(
          [sdk.dartExecutablePath, 'tooling-daemon', '--list'],
          (_) => ProcessResult(
            300,
            0,
            jsonEncode([
              {'wsUri': externalDtd.uri.toString()},
            ]),
            '',
          ),
        );

        final result = await client.callTool(
          CallToolRequest(
            name: ToolNames.listWidgetPreviews.name,
            arguments: {ParameterNames.root: 'file://$nestedPkgPath'},
          ),
        );
        expect(result.isError, isNot(true));
        expect(
          (result.content.single as TextContent).text,
          contains('package:nested_pkg/a.dart::p1'),
        );
      },
    );

    test('server instructions mention widget preview tools', () {
      expect(server.instructions, contains(ToolNames.listWidgetPreviews.name));
      expect(server.instructions, contains(ToolNames.renderWidgetPreview.name));
    });

    test('render_widget_preview supports pumpMs, variants, warning severity, '
        'unchangedFromPrevious, and gallery variants rejection', () async {
      final galleryVariantsResult = await client.callTool(
        CallToolRequest(
          name: ToolNames.renderWidgetPreview.name,
          arguments: {
            ParameterNames.root: projectRoot.uri,
            ParameterNames.variants: ['light', 'dark'],
          },
        ),
      );
      expect(galleryVariantsResult.isError, isTrue);

      final dtdBroker = await _FakeDtdBroker.start();
      addTearDown(dtdBroker.close);

      final capturedParams = <Map<String, Object?>>[];
      var returnWarningOnly = true;
      dtdBroker.registerPreviewSession(
        previewService: 'widget-preview-variants',
        scaffoldService: 'PreviewScaffold-variants',
        projectRoot: _projectPath,
        onSyncPreviews: (_) => {
          'type': 'SyncPreviewsResponse',
          'reloaded': true,
          'fullRestart': false,
          'compileSuccess': true,
          'compileError': null,
          'errorPreviewCount': 0,
        },
        onCapturePreview: (params) {
          capturedParams.add(params);
          return {
            'type': 'CapturePreviewResponse',
            'previewId': 'package:my_app/card.dart::cardPreview',
            'name': 'Card',
            'renderedWidth': 320.0,
            'renderedHeight': 200.0,
            'pixelRatio': 1.0,
            'brightness': params['brightness'] ?? 'light',
            'textScaleFactor': params['textScaleFactor'] ?? 1.0,
            'imageBase64': _samplePngBase64,
            'hasErrors': false,
            'diagnostics': returnWarningOnly
                ? [
                    {
                      'phase': 'layout',
                      'kind': 'text_truncated',
                      'severity': 'warning',
                      'summary': 'Text exceeded maxLines.',
                    },
                  ]
                : <Map<String, Object?>>[],
          };
        },
      );
      await client.callTool(
        CallToolRequest(
          name: DartToolingDaemonSupport.dtdTool.name,
          arguments: {
            ParameterNames.command: DtdCommand.connect,
            ParameterNames.uri: dtdBroker.uri.toString(),
          },
        ),
      );

      final variantResult = await client.callTool(
        CallToolRequest(
          name: ToolNames.renderWidgetPreview.name,
          arguments: {
            ParameterNames.root: projectRoot.uri,
            ParameterNames.previewId: 'package:my_app/card.dart::cardPreview',
            ParameterNames.pumpMs: 250,
            ParameterNames.variants: ['light', 'dark', 'large_text'],
          },
        ),
      );
      expect(
        variantResult.isError,
        isNot(true),
        reason: '${variantResult.content}',
      );
      expect(capturedParams, hasLength(3));
      expect(capturedParams[0]['pumpMs'], 250);
      expect(capturedParams[1]['brightness'], 'dark');
      expect(capturedParams[2]['textScaleFactor'], 2.0);
      expect(variantResult.content, hasLength(4));
      expect(
        variantResult.content.where((c) => c.type == ImageContent.expectedType),
        hasLength(3),
      );
      expect(
        (variantResult.content.first as TextContent).text,
        contains('warning(s)'),
      );
      expect(variantResult.structuredContent?['variants'], hasLength(3));

      returnWarningOnly = false;
      final firstSingle = await client.callTool(
        CallToolRequest(
          name: ToolNames.renderWidgetPreview.name,
          arguments: {
            ParameterNames.root: projectRoot.uri,
            ParameterNames.previewId: 'package:my_app/card.dart::cardPreview',
          },
        ),
      );
      expect(firstSingle.structuredContent?['unchangedFromPrevious'], isFalse);
      final secondSingle = await client.callTool(
        CallToolRequest(
          name: ToolNames.renderWidgetPreview.name,
          arguments: {
            ParameterNames.root: projectRoot.uri,
            ParameterNames.previewId: 'package:my_app/card.dart::cardPreview',
          },
        ),
      );
      expect(secondSingle.structuredContent?['unchangedFromPrevious'], isTrue);

      final viewerRead = await client.readResource(
        ReadResourceRequest(uri: WidgetPreviewSupport.widgetPreviewViewerUri),
      );
      expect(viewerRead.contents, isNotEmpty);
    });

    test('viewer.html supports Before/After curtain slider and Copy ID pill '
        'in headless Chrome', () async {
      const secondPngBase64 =
          'iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAYAAABytg0kAAAAEklEQVR42mP8z8BQ'
          'DwAEhQGAhKmMIQAAAABJRU5ErkJggg==';
      final result = await _runViewerChromeTest(client, '''
const sendToolResult = (img) => cw.postMessage({
  jsonrpc: '2.0',
  method: 'ui/notifications/tool-result',
  params: {
    structuredContent: {
      root: 'file:///project',
      previewId: 'package:my_app/card.dart::cardPreview',
      name: 'Card',
      renderedWidth: 320,
      renderedHeight: 200,
      pixelRatio: 1,
      imageBase64: img,
      hasErrors: false,
      diagnostics: []
    }
  }
}, '*');
await new Promise((r) => setTimeout(r, 80));
sendToolResult('$_samplePngBase64');
await waitForDom(() => !q('#copy-id-btn').hidden && q('#preview-img').getAttribute('src'), 'first render');
const copyVisible = !q('#copy-id-btn').hidden;
const compareHiddenInitially = q('#compare-btn').hidden;
sendToolResult('$secondPngBase64');
await waitForDom(() => !q('#compare-btn').hidden, 'compare btn');
const compareVisibleAfterEdit = !q('#compare-btn').hidden;
q('#compare-btn').click();
const compareBarVisible = !q('#compare-bar').hidden;
const beforeVisible = !q('#preview-img-before').hidden;
payload = {ok: true, copyVisible, compareHiddenInitially, compareVisibleAfterEdit, compareBarVisible, beforeVisible};
''');
      if (result == null) {
        markTestSkipped('No Chrome/Chromium binary found in PATH');
        return;
      }
      expect(result['ok'], isTrue, reason: '${result['error']}');
      expect(result['copyVisible'], isTrue);
      expect(result['compareHiddenInitially'], isTrue);
      expect(result['compareVisibleAfterEdit'], isTrue);
      expect(result['compareBarVisible'], isTrue);
      expect(result['beforeVisible'], isTrue);
    });

    test(
      'viewer.html clips disjoint Before/After panes at unified dimensions '
      'and keeps gallery cards mounted during Sync Reload in headless Chrome',
      () async {
        final result = await _runViewerChromeTest(client, '''
const makeSolidPng = (w, h, color) => {
  const c = doc.createElement('canvas');
  c.width = w;
  c.height = h;
  const ctx = c.getContext('2d');
  ctx.fillStyle = color;
  ctx.fillRect(0, 0, w, h);
  return c.toDataURL('image/png').split(',')[1];
};
const png300 = makeSolidPng(300, 100, '#ef4444');
const png480 = makeSolidPng(480, 100, '#2563eb');
const png240 = makeSolidPng(240, 100, '#16a34a');

const sendSingle = (w, h, img) => cw.postMessage({
  jsonrpc: '2.0',
  method: 'ui/notifications/tool-result',
  params: {
    structuredContent: {
      root: 'file:///project',
      previewId: 'package:my_app/card.dart::cardPreview',
      name: 'Card',
      renderedWidth: w,
      renderedHeight: h,
      pixelRatio: 1,
      imageBase64: img,
      hasErrors: false,
      diagnostics: []
    }
  }
}, '*');

// 1. Render 300x100 followed by wider 480x100.
sendSingle(300, 100, png300);
await waitForDom(
  () => !q('#image-wrap').hidden && Math.round(q('#image-wrap').getBoundingClientRect().width) === 300,
  'first 300x100 render',
);

sendSingle(480, 100, png480);
await waitForDom(
  () => !q('#compare-btn').hidden && Math.round(q('#image-wrap').getBoundingClientRect().width) === 480,
  'second 480x100 render',
);

q('#compare-btn').click();
const normClip = (s) => (s || '').replace(/0px/g, '0');
const wrapOn = q('#image-wrap').getBoundingClientRect();
const stageCanvasRect = q('#stage-canvas').getBoundingClientRect();
const beforeImgRect = q('#preview-img-before').getBoundingClientRect();
const afterImgRect = q('#preview-img').getBoundingClientRect();
const beforeClip50 = normClip(q('#compare-pane-before').style.clipPath);
const afterClip50 = normClip(q('#compare-pane-after').style.clipPath);
const beforeWidthPct = q('#preview-img-before').style.width;
const afterWidthPct = q('#preview-img').style.width;
const alignedTopLeft =
  Math.abs(beforeImgRect.left - stageCanvasRect.left) < 1 &&
  Math.abs(afterImgRect.left - stageCanvasRect.left) < 1 &&
  Math.abs(beforeImgRect.top - stageCanvasRect.top) < 1 &&
  Math.abs(afterImgRect.top - stageCanvasRect.top) < 1;
const labelsVisible = !q('#compare-label-before').hidden && !q('#compare-label-after').hidden;

// Dragging #compare-curtain directly on stage updates split without creating selections.
const curtain = q('#compare-curtain');
const x75 = stageCanvasRect.left + stageCanvasRect.width * 0.75;
const yMid = stageCanvasRect.top + stageCanvasRect.height * 0.5;
curtain.dispatchEvent(new cw.PointerEvent('pointerdown', {
  bubbles: true, cancelable: true, button: 0, buttons: 1, pointerId: 7, clientX: stageCanvasRect.left + stageCanvasRect.width * 0.5, clientY: yMid
}));
cw.dispatchEvent(new cw.PointerEvent('pointermove', {
  bubbles: true, cancelable: true, buttons: 1, pointerId: 7, clientX: x75, clientY: yMid
}));
cw.dispatchEvent(new cw.PointerEvent('pointerup', {
  bubbles: true, cancelable: true, pointerId: 7, clientX: x75, clientY: yMid
}));
const sliderAfterDrag = Number(q('#compare-slider').value);
const beforeClip75 = normClip(q('#compare-pane-before').style.clipPath);
const afterClip75 = normClip(q('#compare-pane-after').style.clipPath);
const selectionsAfterCurtainDrag = qa('#pin-chips .pin-chip').length;

// Turning Before/After off restores 480x100 without clip-path.
q('#compare-btn').click();
const wrapOff = q('#image-wrap').getBoundingClientRect();
const clipClearedOff =
  q('#compare-pane-before').style.clipPath === '' &&
  q('#compare-pane-after').style.clipPath === '' &&
  q('#preview-img').style.clipPath === '';

// Reset slider to 50% and verify 480x100 -> narrower 240x100 also unifies stage to 480x100.
q('#compare-slider').value = '50';
q('#compare-slider').dispatchEvent(new cw.Event('input', {bubbles: true}));
sendSingle(240, 100, png240);
await waitForDom(
  () => Math.round(q('#image-wrap').getBoundingClientRect().width) === 240,
  'third 240x100 render',
);
q('#compare-btn').click();
const wrapNarrowOn = Math.round(q('#image-wrap').getBoundingClientRect().width);
const narrowAfterWidthPct = q('#preview-img').style.width;
const narrowImgRect = q('#preview-img').getBoundingClientRect();
const narrowStageRect = q('#stage-canvas').getBoundingClientRect();
q('#stage-canvas').dispatchEvent(new cw.MouseEvent('click', {
  bubbles: true,
  cancelable: true,
  clientX: narrowImgRect.left + narrowImgRect.width * 0.5,
  clientY: narrowImgRect.top + narrowImgRect.height * 0.5,
}));
const pinStagePctInNarrowCompare = Math.round(
  ((q('.selection-point').getBoundingClientRect().left - narrowStageRect.left) / narrowStageRect.width) * 100,
);
q('#compare-btn').click();
const wrapNarrowOff = Math.round(q('#image-wrap').getBoundingClientRect().width);
q('#pin-clear').click();

// 2. Gallery Sync Reload keeps .gallery-card elements mounted while in flight.
cw.postMessage({
  jsonrpc: '2.0',
  method: 'ui/notifications/tool-result',
  params: {
    structuredContent: {
      root: 'file:///project',
      previewId: '*',
      isGallery: true,
      totalCount: 2,
      errorCount: 0,
      previews: [
        {id: 'package:my_app/a.dart::p1', name: 'One', renderedWidth: 300, renderedHeight: 100, imageBase64: png300, hasErrors: false, diagnostics: []},
        {id: 'package:my_app/a.dart::p2', name: 'Two', renderedWidth: 300, renderedHeight: 100, imageBase64: png480, hasErrors: false, diagnostics: []}
      ]
    }
  }
}, '*');
await waitForDom(() => qa('.gallery-card').length === 2 && qa('.gallery-thumb-img').length === 2, 'gallery mounted');
const firstCardBeforeSync = q('.gallery-card');
pendingRenderResolvers.length = 0;

q('#sync-btn').click();
await waitForDom(() => pendingRenderResolvers.length === 1, 'sync render request in flight');
const cardsDuringSync = qa('.gallery-card').length;
const sameCardNodeDuringSync = q('.gallery-card') === firstCardBeforeSync;
const galleryVisibleDuringSync = !q('#gallery-root').hidden && q('#stage-message').hidden;
const badgeDuringSync = !q('#loading-badge').hidden ? q('#loading-badge').textContent : '';

pendingRenderResolvers.shift()({
  content: [],
  structuredContent: {
    root: 'file:///project',
    previewId: '*',
    isGallery: true,
    totalCount: 3,
    errorCount: 0,
    previews: [
      {id: 'package:my_app/a.dart::p1', name: 'One', renderedWidth: 300, renderedHeight: 100, imageBase64: png300, hasErrors: false, diagnostics: []},
      {id: 'package:my_app/a.dart::p2', name: 'Two', renderedWidth: 300, renderedHeight: 100, imageBase64: png480, hasErrors: false, diagnostics: []},
      {id: 'package:my_app/a.dart::p3', name: 'Three', renderedWidth: 240, renderedHeight: 100, imageBase64: png240, hasErrors: false, diagnostics: []}
    ]
  }
});
await waitForDom(() => qa('.gallery-card').length === 3 && q('#loading-badge').hidden, 'synced gallery applied');

payload = {
  ok: true,
  wrapOnW: Math.round(wrapOn.width),
  wrapOnH: Math.round(wrapOn.height),
  beforeClip50,
  afterClip50,
  beforeWidthPct,
  afterWidthPct,
  alignedTopLeft,
  labelsVisible,
  sliderAfterDrag: Math.round(sliderAfterDrag),
  beforeClip75,
  afterClip75,
  selectionsAfterCurtainDrag,
  wrapOffW: Math.round(wrapOff.width),
  wrapOffH: Math.round(wrapOff.height),
  clipClearedOff,
  wrapNarrowOn,
  narrowAfterWidthPct,
  pinStagePctInNarrowCompare,
  wrapNarrowOff,
  cardsDuringSync,
  sameCardNodeDuringSync,
  galleryVisibleDuringSync,
  badgeDuringSync,
  cardsAfterSync: qa('.gallery-card').length,
};
''');
        if (result == null) {
          markTestSkipped('No Chrome/Chromium binary found in PATH');
          return;
        }
        expect(result['ok'], isTrue, reason: '${result['error']}');
        expect(result['wrapOnW'], 480);
        expect(result['wrapOnH'], closeTo(100, 2));
        expect(result['beforeClip50'], 'inset(0 50% 0 0)');
        expect(result['afterClip50'], 'inset(0 0 0 50%)');
        expect(result['beforeWidthPct'], '62.5%');
        expect(result['afterWidthPct'], '100%');
        expect(result['alignedTopLeft'], isTrue);
        expect(result['labelsVisible'], isTrue);
        expect(result['sliderAfterDrag'], 75);
        expect(result['beforeClip75'], 'inset(0 25% 0 0)');
        expect(result['afterClip75'], 'inset(0 0 0 75%)');
        expect(result['selectionsAfterCurtainDrag'], 0);
        expect(result['wrapOffW'], 480);
        expect(result['wrapOffH'], closeTo(100, 2));
        expect(result['clipClearedOff'], isTrue);
        expect(result['wrapNarrowOn'], 480);
        expect(result['narrowAfterWidthPct'], '50%');
        expect(result['pinStagePctInNarrowCompare'], 25);
        expect(result['wrapNarrowOff'], 240);
        expect(result['cardsDuringSync'], 2);
        expect(result['sameCardNodeDuringSync'], isTrue);
        expect(result['galleryVisibleDuringSync'], isTrue);
        expect(result['badgeDuringSync'], 'Syncing...');
        expect(result['cardsAfterSync'], 3);
      },
    );
  });
}

typedef _ServiceMethodHandler =
    FutureOr<Map<String, Object?>> Function(Map<String, Object?> params);

/// Minimal loopback JSON-RPC 2.0 WebSocket broker emulating DTD service
/// discovery, dynamic service registration/unregistration, and stream events
/// for hermetic unit tests.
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
      final socket = await WebSocketTransformer.upgrade(request);
      broker._attachWebSocket(socket);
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
    required String previewService,
    required String projectRoot,
    required String scaffoldService,
    bool Function()? isScaffoldConnected,
    _ServiceMethodHandler? onCapturePreview,
    _ServiceMethodHandler? onListPreviews,
    _ServiceMethodHandler? onSyncPreviews,
    String scaffoldStream = 'WidgetPreviewScaffold',
    String webPreviewUri = 'http://localhost:54321',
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
        'webPreviewUri': webPreviewUri,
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
      (data) {
        if (data is String) {
          incoming.add(data);
        } else if (data is List<int>) {
          incoming.add(utf8.decode(data));
        }
      },
      onDone: () {
        unawaited(incoming.close());
      },
      onError: incoming.addError,
    );

    outgoing.stream.listen(
      socket.add,
      onDone: () {
        unawaited(socket.close());
      },
    );

    final channel = StreamChannel<String>(incoming.stream, outgoing.sink);
    final peer = Peer(channel);
    _peers.add(peer);

    peer
      ..registerMethod('registerService', (Parameters params) {
        final service = params['service'].asString;
        final method = params['method'].asString;
        registerServiceMethod(
          service,
          method,
          (_) => <String, Object?>{'type': 'Success'},
        );
        return <String, Object?>{'type': 'Success'};
      })
      ..registerMethod('streamListen', (Parameters params) {
        final streamId = params[DtdParameters.streamId].asString;
        final subscribers = _streamSubscribers.putIfAbsent(
          streamId,
          () => <Peer>{},
        );
        if (!subscribers.add(peer)) {
          throw RpcErrorCodes.buildRpcException(
            RpcErrorCodes.kStreamAlreadySubscribed,
          );
        }
        return <String, Object?>{'type': 'Success'};
      })
      ..registerMethod('streamCancel', (Parameters params) {
        final streamId = params[DtdParameters.streamId].asString;
        final subscribers = _streamSubscribers[streamId];
        if (subscribers == null || !subscribers.remove(peer)) {
          throw RpcErrorCodes.buildRpcException(
            RpcErrorCodes.kStreamNotSubscribed,
          );
        }
        return <String, Object?>{'type': 'Success'};
      })
      ..registerMethod('postEvent', (Parameters params) {
        final streamId = params[DtdParameters.streamId].asString;
        final eventKind = params[DtdParameters.eventKind].asString;
        final eventData = params[DtdParameters.eventData].asMap
            .cast<String, Object?>();
        postStreamEvent(streamId, eventKind, eventData);
        return <String, Object?>{'type': 'Success'};
      })
      ..registerMethod('getRegisteredServices', (_) {
        return <String, Object?>{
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
        };
      })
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
    final service = params.method.substring(0, dotIndex);
    final method = params.method.substring(dotIndex + 1);
    final methods = _services[service];
    if (methods == null) {
      throw RpcException.methodNotFound(params.method);
    }
    final handler = methods[method];
    if (handler == null) {
      throw RpcException.methodNotFound(params.method);
    }
    final raw = params.value;
    final map = raw is Map ? raw.cast<String, Object?>() : <String, Object?>{};
    return handler(map);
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
  final _runHandlers =
      <
        ({
          List<String> command,
          FutureOr<ProcessResult> Function(String?) handler,
        })
      >[];
  final _startHandlers =
      <
        ({
          List<String> command,
          FutureOr<_ControllableProcess> Function(String?) handler,
        })
      >[];

  void onRun(
    List<String> command,
    FutureOr<ProcessResult> Function(String? workingDirectory) handler,
  ) {
    _runHandlers.removeWhere(
      (entry) => const ListEquality<String>().equals(entry.command, command),
    );
    _runHandlers.add((command: command, handler: handler));
  }

  void onStart(
    List<String> command,
    FutureOr<_ControllableProcess> Function(String? workingDirectory) handler,
  ) {
    _startHandlers.removeWhere(
      (entry) => const ListEquality<String>().equals(entry.command, command),
    );
    _startHandlers.add((command: command, handler: handler));
  }

  @override
  Future<Process> start(
    List<Object> command, {
    String? workingDirectory,
    Map<String, String>? environment,
    bool includeParentEnvironment = true,
    bool runInShell = false,
    ProcessStartMode mode = ProcessStartMode.normal,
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
    // Allow unrelated background commands (such as Dart language server) to run
    // with an idle controllable process.
    final fallback = _ControllableProcess(pid: 50000 + _processes.length);
    _processes[fallback.pid] = fallback;
    return fallback;
  }

  @override
  Future<ProcessResult> run(
    List<Object> command, {
    String? workingDirectory,
    Map<String, String>? environment,
    bool includeParentEnvironment = true,
    bool runInShell = false,
    Encoding? stdoutEncoding = systemEncoding,
    Encoding? stderrEncoding = systemEncoding,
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
    String? workingDirectory,
    Map<String, String>? environment,
    bool includeParentEnvironment = true,
    bool runInShell = false,
    Encoding? stdoutEncoding = systemEncoding,
    Encoding? stderrEncoding = systemEncoding,
  }) {
    throw UnimplementedError();
  }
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

  void emitStdout(String text) {
    if (!_stdoutController.isClosed) {
      _stdoutController.add(utf8.encode(text));
    }
  }

  void emitRawStdout(List<int> bytes) {
    if (!_stdoutController.isClosed) {
      _stdoutController.add(bytes);
    }
  }

  void emitStdoutError(Object error) {
    if (!_stdoutController.isClosed) {
      _stdoutController.addError(error);
    }
  }

  void emitStderr(String text) {
    if (!_stderrController.isClosed) {
      _stderrController.add(utf8.encode(text));
    }
  }

  void emitStderrError(Object error) {
    if (!_stderrController.isClosed) {
      _stderrController.addError(error);
    }
  }

  void completeExitWithoutClosingPipes(int code) {
    if (!_exitCodeCompleter.isCompleted) {
      _exitCodeCompleter.complete(code);
    }
  }

  Future<void> completeExit(int code) async {
    if (!_stdoutController.isClosed) {
      await _stdoutController.close();
    }
    if (!_stderrController.isClosed) {
      await _stderrController.close();
    }
    if (!_exitCodeCompleter.isCompleted) {
      _exitCodeCompleter.complete(code);
    }
  }

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    if (_exitOnKill) {
      unawaited(completeExit(-9));
    }
    return true;
  }
}

Future<Map<String, Object?>?> _runViewerChromeTest(
  ServerConnection client,
  String testScript,
) async {
  const localPm = LocalProcessManager();
  final chromeBin = const [
    'google-chrome',
    'chromium',
    'chromium-browser',
  ].firstWhereOrNull(localPm.canRun);
  if (chromeBin == null) return null;

  final resource = await client.readResource(
    ReadResourceRequest(uri: WidgetPreviewSupport.widgetPreviewViewerUri),
  );
  final viewerHtml = (resource.contents.single as TextResourceContents).text;
  final escapedSrcdoc = const HtmlEscape(
    HtmlEscapeMode.attribute,
  ).convert(viewerHtml);

  final harnessHtml =
      '''
<!DOCTYPE html>
<html>
<body style="margin:0">
<iframe id="f" srcdoc="$escapedSrcdoc" style="width:760px;height:680px;border:0"></iframe>
<pre id="chrome-test-result"></pre>
<script>
window.sentMessages = [];
let pendingRenderResolvers = [];
let lazyFetchCalls = [];
let failSaveSelection = false;
window.addEventListener('message', (ev) => {
  const msg = ev.data;
  if (!msg || msg.jsonrpc !== '2.0') return;
  window.sentMessages.push(msg);
  if (msg.method === 'ui/initialize') {
    ev.source.postMessage({
      jsonrpc: '2.0',
      id: msg.id,
      result: {
        protocolVersion: '2026-01-26',
        hostCapabilities: {serverTools: true, updateModelContext: true, message: true},
        hostContext: {theme: 'light'}
      }
    }, '*');
  } else if (msg.method === 'tools/call') {
    const toolName = msg.params?.name;
    if (toolName === 'list_widget_previews') {
      ev.source.postMessage({
        jsonrpc: '2.0',
        id: msg.id,
        result: {structuredContent: {previews: []}}
      }, '*');
    } else if (toolName === 'save_widget_preview_selection') {
      ev.source.postMessage({
        jsonrpc: '2.0',
        id: msg.id,
        result: failSaveSelection
          ? {isError: true, content: [{type: 'text', text: 'Save rejected'}]}
          : {content: [{type: 'text', text: '{}'}], structuredContent: {count: (msg.params?.arguments?.selections || []).length}}
      }, '*');
    } else if (toolName === 'render_widget_preview') {
      const pid = msg.params?.arguments?.previewId;
      const isDeferred = pid === 'package:app/deferred.dart::d1' || pid === 'package:app/deferred.dart::d2';
      if (isDeferred) lazyFetchCalls.push(pid);
      pendingRenderResolvers.push((customResult) => {
        ev.source.postMessage({
          jsonrpc: '2.0',
          id: msg.id,
          result: customResult || {
            content: [],
            structuredContent: {
              root: 'file:///project',
              previewId: pid,
              renderedWidth: isDeferred ? 100 : 200,
              renderedHeight: 100,
              pixelRatio: 1,
              imageBase64: '$_samplePngBase64',
              hasErrors: false,
              diagnostics: []
            }
          }
        }, '*');
      });
    }
  } else if (msg.method === 'ui/update-model-context') {
    ev.source.postMessage({jsonrpc: '2.0', id: msg.id, result: {}}, '*');
  } else if (msg.method === 'ui/open-link') {
    ev.source.postMessage({jsonrpc: '2.0', id: msg.id, result: {isError: true}}, '*');
  }
});

(async () => {
  const out = document.getElementById('chrome-test-result');
  let payload;
  try {
    const iframe = document.getElementById('f');
    const waitForDom = async (pred, label) => {
      const deadline = Date.now() + 10000;
      while (Date.now() < deadline) {
        if (pred()) return;
        await new Promise((r) => setTimeout(r, 50));
      }
      throw new Error('Timed out waiting for ' + label);
    };
    await waitForDom(() => window.sentMessages.some((m) => m.method === 'ui/notifications/initialized'), 'init');
    const cw = iframe.contentWindow;
    // Avoid headless Chrome --virtual-time-budget rAF starvation during polling.
    cw.requestAnimationFrame = (fn) => cw.setTimeout(fn, 0);
    const doc = iframe.contentDocument;
    const q = (sel) => doc.querySelector(sel);
    const qa = (sel) => Array.from(doc.querySelectorAll(sel));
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
    return (jsonDecode(rawJson) as Map<Object?, Object?>)
        .cast<String, Object?>();
  } finally {
    try {
      await tempDir.delete(recursive: true);
    } on FileSystemException {
      // Ignore cleanup errors.
    }
  }
}
