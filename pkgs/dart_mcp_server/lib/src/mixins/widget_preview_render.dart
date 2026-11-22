// Copyright (c) 2026, the Dart project authors.  Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.

part of 'widget_preview.dart';

/// Zero-cost typed view over a `capturePreview` DTD RPC response map.
extension type const _CapturePreviewResult.fromMap(
  Map<String, Object?> _value
) {
  /// Resolved canonical preview identifier.
  String? get previewId => _value[ParameterNames.previewId] as String?;

  /// Display name of the captured preview, if configured.
  String? get name => _value[ParameterNames.name] as String?;

  /// Logical width of the rendered preview surface.
  double? get renderedWidth => (_value[_renderedWidthKey] as num?)?.toDouble();

  /// Logical height of the rendered preview surface.
  double? get renderedHeight =>
      (_value[_renderedHeightKey] as num?)?.toDouble();

  /// Device pixel ratio used when rasterizing the PNG snapshot.
  double? get pixelRatio => (_value[_pixelRatioKey] as num?)?.toDouble();

  /// Active theme brightness (`light` or `dark`), if reported.
  String? get brightness => _value[ParameterNames.brightness] as String?;

  /// Active text scale factor, if reported.
  double? get textScaleFactor =>
      (_value[ParameterNames.textScaleFactor] as num?)?.toDouble();

  /// Explicit error flag reported by the scaffold, if present.
  bool? get hasErrors => _value[_hasErrorsKey] as bool?;

  /// Returns the base64-encoded PNG image payload with any `data:` URI prefix
  /// removed.
  String? normalizedImageBase64() =>
      _stripDataUriPrefix(_value[_imageBase64Key] as String?);

  /// Extracts build, layout, paint, and accessibility diagnostics recorded
  /// during capture.
  List<_PreviewDiagnostic> extractDiagnostics() =>
      _extractDiagnostics(_value[_diagnosticsKey]);
}

/// Rendering and gallery capture implementation for [WidgetPreviewSupport].
extension _WidgetPreviewRenderMethods on WidgetPreviewSupport {
  /// Handles [WidgetPreviewSupport.renderWidgetPreviewTool] for single-preview,
  /// multi-variant, and project-wide gallery renders.
  Future<CallToolResult> _renderWidgetPreview(CallToolRequest request) async {
    final (
      :activeRootCount,
      :errorResult,
      :normalizedRoot,
      :rootUri,
      requestedRoot: _,
    ) = await _validateAndNormalizeRoot(
      request.arguments,
    );
    if (errorResult != null) return errorResult;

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
    final pumpMs = (args[ParameterNames.pumpMs] as num?)?.toInt().clamp(
      0,
      _maxPumpMs,
    );
    final variants = switch (args[ParameterNames.variants]) {
      final List<Object?> rawList => [
        for (final item in rawList)
          if (item is String && item.isNotEmpty) item,
      ],
      _ => const <String>[],
    };
    if (isGallery && variants.isNotEmpty) {
      return CallToolResult(
        isError: true,
        content: [
          Content.text(
            text:
                'Parameter "${ParameterNames.variants}" is not supported '
                'when rendering all previews in gallery mode.',
          ),
        ],
      )..failureReason = .argumentError;
    }

    return _executeWithSessionRecovery(
      activeRootCount: activeRootCount,
      context: isGallery
          ? 'Failed to render widget preview gallery'
          : 'Failed to render widget preview "$targetPreviewId"',
      normalizedRoot: normalizedRoot,
      operation: (session) async {
        int? syncMs;
        if (sync) {
          final syncWatch = Stopwatch()..start();
          final syncResponse = await _callPreviewService(
            session,
            _syncPreviewsMethod,
            params: {_timeoutMsKey: _defaultSyncTimeoutMs},
          );
          syncWatch.stop();
          syncMs = syncWatch.elapsedMilliseconds;
          final syncResult = syncResponse.result;
          if (syncResult[_compileSuccessKey] == false) {
            await _tryPopulateWebPreviewUri(session, rpcTimeout: rpcTimeout);
            final compileError =
                (syncResult[_compileErrorKey] as String?) ??
                'Failed to compile widget previews.';
            final livePreviewUrl = _buildLivePreviewUrl(
              brightness: brightness,
              height: height,
              previewId: targetPreviewId,
              textScaleFactor: textScaleFactor,
              webPreviewUri: session.webPreviewUri,
              width: width,
            );
            final rawErrCount = switch (syncResult[_errorPreviewCountKey]) {
              final int count => count,
              _ => null,
            };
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
                  _errorPreviewCountKey: ?rawErrCount,
                  _hasErrorsKey: true,
                  _diagnosticsKey: <_PreviewDiagnostic>[
                    _PreviewDiagnostic(
                      kind: _compileErrorKind,
                      phase: _compilePhase,
                      severity: _severityError,
                      summary: compileError,
                    ),
                  ],
                  _webPreviewUriKey: ?session.webPreviewUri,
                  _livePreviewUrlKey: ?livePreviewUrl,
                },
              )
              ..failureReason = .previewRenderErrors
              ..customMetrics = WidgetPreviewMetrics(
                coldStart: session.coldStart,
                errorCount: rawErrCount ?? 1,
                previewCount: isGallery ? null : 1,
                syncMs: syncMs,
              );
          }
        }

        if (isGallery) {
          return _renderWidgetPreviewGallery(
            brightness: brightness,
            devicePixelRatio: devicePixelRatio,
            height: height,
            includeImage: includeImage,
            pumpMs: pumpMs,
            rootUri: rootUri,
            session: session,
            sync: sync,
            syncMs: syncMs,
            textScaleFactor: textScaleFactor,
            width: width,
          );
        }

        await _ensureScaffoldReady(session, sync: sync);

        final captureWatch = Stopwatch()..start();
        final captureVariants = variants.isEmpty
            ? const <String?>[null]
            : variants;
        final isMultiVariant = variants.isNotEmpty;
        final variantResults = <Map<String, Object?>>[];
        final allDiagnostics = <_PreviewDiagnostic>[];
        final images = <Content>[];
        var resolvedPreviewId = targetPreviewId;
        String? name;
        double? renderedWidth;
        double? renderedHeight;
        double? pixelRatio;
        var resolvedBrightness = brightness;
        var resolvedTextScaleFactor = textScaleFactor;
        String? singleImageBase64;
        bool? unchangedFromPrevious;
        var hasErrors = false;

        for (final variant in captureVariants) {
          final variantBrightness = switch (variant) {
            _brightnessLight || _brightnessDark => variant,
            _ => brightness,
          };
          final variantTextScale = variant == _largeTextVariant
              ? _largeTextScaleFactor
              : textScaleFactor;
          final result = await _callCapturePreview(
            session,
            brightness: variantBrightness,
            devicePixelRatio: devicePixelRatio,
            height: height,
            includeImage: includeImage,
            previewId: targetPreviewId,
            pumpMs: pumpMs,
            textScaleFactor: variantTextScale,
            width: width,
          );
          final _CapturePreviewResult(
            brightness: resultBrightness,
            hasErrors: resultHasErrors,
            name: resultName,
            pixelRatio: resultPixelRatio,
            previewId: resultPreviewId,
            renderedHeight: entryHeight,
            renderedWidth: entryWidth,
            textScaleFactor: resultTextScale,
          ) = result;
          resolvedPreviewId = resultPreviewId ?? resolvedPreviewId;
          name ??= resultName;
          renderedWidth ??= entryWidth;
          renderedHeight ??= entryHeight;
          pixelRatio ??= resultPixelRatio;
          final entryBrightness = resultBrightness ?? variantBrightness;
          final entryTextScale = resultTextScale ?? variantTextScale;
          if (!isMultiVariant) {
            resolvedBrightness = entryBrightness;
            resolvedTextScaleFactor = entryTextScale;
          }

          final rawDiagnostics = result.extractDiagnostics();
          final entryDiagnostics = variant == null
              ? rawDiagnostics
              : [for (final d in rawDiagnostics) d.withVariant(variant)];
          final entryHasErrors =
              resultHasErrors ?? entryDiagnostics.any((d) => d.isError);
          if (entryHasErrors) hasErrors = true;
          allDiagnostics.addAll(entryDiagnostics);

          final cleanBase64 = result.normalizedImageBase64();
          final resolvedImage =
              includeImage && cleanBase64 != null && cleanBase64.isNotEmpty
              ? cleanBase64
              : null;
          if (resolvedImage != null) {
            images.add(
              Content.image(data: resolvedImage, mimeType: _pngMimeType),
            );
            if (!isMultiVariant) {
              singleImageBase64 = resolvedImage;
              final sigKey =
                  '${_rootCacheKey(normalizedRoot)}|$resolvedPreviewId|'
                  '${entryBrightness ?? ''}|${entryTextScale ?? ''}|'
                  '${width ?? ''}|${height ?? ''}';
              final nextSig = (resolvedImage.length, resolvedImage.hashCode);
              unchangedFromPrevious =
                  _previousImageSignatures[sigKey] == nextSig;
              _previousImageSignatures[sigKey] = nextSig;
            }
          }
          if (variant != null) {
            variantResults.add({
              _variantKey: variant,
              ParameterNames.brightness: ?entryBrightness,
              ParameterNames.textScaleFactor: ?entryTextScale,
              _renderedWidthKey: ?entryWidth,
              _renderedHeightKey: ?entryHeight,
              _imageBase64Key: ?resolvedImage,
              _hasErrorsKey: entryHasErrors,
              _diagnosticsKey: entryDiagnostics,
            });
          }
        }
        captureWatch.stop();
        await _tryPopulateWebPreviewUri(session, rpcTimeout: rpcTimeout);

        final livePreviewUrl = _buildLivePreviewUrl(
          brightness: resolvedBrightness,
          height: height,
          previewId: resolvedPreviewId,
          textScaleFactor: resolvedTextScaleFactor,
          webPreviewUri: session.webPreviewUri,
          width: width,
        );
        final summaryText = _formatCaptureSummaryText(
          diagnostics: allDiagnostics,
          hasErrors: hasErrors,
          name: name,
          pixelRatio: pixelRatio,
          previewId: resolvedPreviewId,
          renderedHeight: renderedHeight,
          renderedWidth: renderedWidth,
          unchangedFromPrevious: unchangedFromPrevious,
        );

        final toolResult =
            CallToolResult(
                content: [
                  Content.text(text: summaryText),
                  ...images,
                ],
                isError: hasErrors,
                structuredContent: {
                  ParameterNames.root: rootUri,
                  ParameterNames.previewId: resolvedPreviewId,
                  ParameterNames.name: ?name,
                  _renderedWidthKey: ?renderedWidth,
                  _renderedHeightKey: ?renderedHeight,
                  _pixelRatioKey: ?pixelRatio,
                  if (!isMultiVariant) ...{
                    ParameterNames.brightness: ?resolvedBrightness,
                    ParameterNames.textScaleFactor: ?resolvedTextScaleFactor,
                    _imageBase64Key: ?singleImageBase64,
                    _unchangedFromPreviousKey: ?unchangedFromPrevious,
                  },
                  _hasErrorsKey: hasErrors,
                  _diagnosticsKey: allDiagnostics,
                  if (isMultiVariant) _variantsKey: variantResults,
                  _webPreviewUriKey: ?session.webPreviewUri,
                  _livePreviewUrlKey: ?livePreviewUrl,
                },
              )
              ..customMetrics = WidgetPreviewMetrics(
                captureMs: captureWatch.elapsedMilliseconds,
                coldStart: session.coldStart,
                errorCount: hasErrors ? 1 : 0,
                previewCount: 1,
                syncMs: syncMs,
              );
        if (hasErrors) {
          toolResult.failureReason = .previewRenderErrors;
        }
        return toolResult;
      },
    );
  }

  /// Invokes `capturePreview` on [session]'s scaffold DTD service and wraps the
  /// response in [_CapturePreviewResult].
  Future<_CapturePreviewResult> _callCapturePreview(
    _ResolvedPreviewSession session, {
    required String? brightness,
    required double? devicePixelRatio,
    required double? height,
    required bool includeImage,
    required String previewId,
    required int? pumpMs,
    required double? textScaleFactor,
    required double? width,
  }) async {
    final response = await _callScaffoldService(
      session,
      _capturePreviewMethod,
      params: {
        ParameterNames.previewId: previewId,
        ParameterNames.width: ?width,
        ParameterNames.height: ?height,
        _pixelRatioKey: ?devicePixelRatio,
        ParameterNames.brightness: ?brightness,
        ParameterNames.textScaleFactor: ?textScaleFactor,
        ParameterNames.includeImage: includeImage,
        ParameterNames.pumpMs: ?pumpMs,
      },
    );
    return _CapturePreviewResult.fromMap(response.result);
  }

  /// Sequentially captures all previews in [session] into a structured gallery
  /// payload, deferring thumbnails once the inline payload or time budget is
  /// reached.
  Future<CallToolResult> _renderWidgetPreviewGallery({
    required String? brightness,
    required double? devicePixelRatio,
    required double? height,
    required bool includeImage,
    required int? pumpMs,
    required String rootUri,
    required _ResolvedPreviewSession session,
    required bool sync,
    required int? syncMs,
    required double? textScaleFactor,
    required double? width,
  }) async {
    final captureWatch = Stopwatch()..start();
    final listResponse = await _callPreviewService(
      session,
      _listPreviewsMethod,
      params: {ParameterNames.sync: false},
    );
    final previews = _extractPreviewEntries(listResponse.result[_previewsKey]);
    if (previews.any((entry) => !entry.hasError)) {
      await _ensureScaffoldReady(session, sync: sync);
    }

    final galleryItems = <_GalleryPreviewItem>[];
    final galleryStopwatch = Stopwatch()..start();
    var errorCount = 0;
    var deferredCount = 0;
    var skippedCount = 0;
    var totalInlineImageChars = 0;
    var imageBudgetExhausted = false;
    var hasRpcError = false;

    for (final entry in previews) {
      final _PreviewEntry(
        brightness: entryBrightness,
        errorMessage: entryErrorMessage,
        :functionName,
        :group,
        :hasError,
        height: rawEntryHeight,
        name: entryName,
        :resolvedId,
        textScaleFactor: entryTextScale,
        width: rawEntryWidth,
      ) = entry;
      final entryId = resolvedId ?? '';
      final entryWidth = rawEntryWidth?.toDouble();
      final entryHeight = rawEntryHeight?.toDouble();

      if (hasError) {
        errorCount++;
        final errorMessage =
            entryErrorMessage ?? 'Preview has a compile error.';
        galleryItems.add(
          _GalleryPreviewItem.error(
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
        galleryItems.add(
          _GalleryPreviewItem.error(
            functionName: functionName,
            group: group,
            id: '',
            kind: _rpcErrorKind,
            name: entryName,
            phase: _capturePhase,
            summary: 'Preview entry is missing an ID.',
          ),
        );
        continue;
      }

      if (galleryStopwatch.elapsed >= galleryCaptureTimeout) {
        skippedCount++;
        if (includeImage) deferredCount++;
        galleryItems.add(
          _GalleryPreviewItem.skipped(
            functionName: functionName,
            group: group,
            height: entryHeight,
            id: entryId,
            includeImage: includeImage,
            name: entryName,
            width: entryWidth,
          ),
        );
        continue;
      }

      try {
        final shouldRequestImage = includeImage && !imageBudgetExhausted;
        final result = await _callCapturePreview(
          session,
          brightness: brightness,
          devicePixelRatio: devicePixelRatio,
          height: height,
          includeImage: shouldRequestImage,
          previewId: entryId,
          pumpMs: pumpMs,
          textScaleFactor: textScaleFactor,
          width: width,
        );
        final _CapturePreviewResult(
          brightness: resultBrightness,
          hasErrors: resultHasErrors,
          name: resultName,
          :pixelRatio,
          previewId: resultPreviewId,
          :renderedHeight,
          :renderedWidth,
          textScaleFactor: resultTextScale,
        ) = result;
        final diagnostics = result.extractDiagnostics();
        final resolvedPreviewId = resultPreviewId ?? entryId;
        final itemHasErrors =
            resultHasErrors ?? diagnostics.any((d) => d.isError);
        if (itemHasErrors) errorCount++;

        String? inlineImageBase64;
        var imageDeferred = false;
        if (shouldRequestImage) {
          final cleanBase64 = result.normalizedImageBase64();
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
            !diagnostics.any((d) => d.isBlockingBuildOrLayout)) {
          imageDeferred = true;
          deferredCount++;
        }

        galleryItems.add(
          _GalleryPreviewItem.fromMap({
            _idKey: resolvedPreviewId,
            ParameterNames.previewId: resolvedPreviewId,
            ParameterNames.name: ?(resultName ?? entryName),
            _groupKey: ?group,
            _functionNameKey: ?functionName,
            _renderedWidthKey: ?renderedWidth,
            _renderedHeightKey: ?renderedHeight,
            _pixelRatioKey: ?pixelRatio,
            ParameterNames.brightness:
                ?(resultBrightness ?? brightness ?? entryBrightness),
            ParameterNames.textScaleFactor:
                ?(resultTextScale ?? textScaleFactor ?? entryTextScale),
            _imageBase64Key: ?inlineImageBase64,
            if (imageDeferred) _imageDeferredKey: true,
            _hasErrorsKey: itemHasErrors,
            _diagnosticsKey: diagnostics,
          }),
        );
      } on Object catch (error) {
        if (error is _UnsupportedFlutterVersionException ||
            (error is _ServiceDisappearedException &&
                error.isTransientScaffold) ||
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
          _GalleryPreviewItem.error(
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

    captureWatch.stop();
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

    final toolResult =
        CallToolResult(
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
            },
          )
          ..customMetrics = WidgetPreviewMetrics(
            captureMs: captureWatch.elapsedMilliseconds,
            coldStart: session.coldStart,
            errorCount: errorCount,
            previewCount: galleryItems.length,
            syncMs: syncMs,
          );
    if (hasRpcError) {
      toolResult.failureReason = .wrappedServiceIssue;
    } else if (hasErrors) {
      toolResult.failureReason = .previewRenderErrors;
    }
    return toolResult;
  }

  /// Ensures [session]'s scaffold service has connected and registered
  /// `capturePreview` before capturing snapshots.
  Future<void> _ensureScaffoldReady(
    _ResolvedPreviewSession session, {
    required bool sync,
  }) async {
    if (sync && await _isScaffoldReady(session, scaffoldConnected: true)) {
      return;
    }
    await _ensureScaffoldConnected(session);
  }
}
