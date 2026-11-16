// Copyright (c) 2026, the Dart project authors.  Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.

part of 'widget_preview.dart';

extension _WidgetPreviewRenderMethods on WidgetPreviewSupport {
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
}
