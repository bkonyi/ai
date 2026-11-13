// Copyright (c) 2026, the Dart project authors.  Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.

part of 'widget_preview.dart';

extension _WidgetPreviewRootMethods on WidgetPreviewSupport {
  Future<_RootValidationResult> _validateAndNormalizeRoot(
    Map<String, Object?>? arguments,
  ) async {
    final rawRoot = arguments?[ParameterNames.root];
    if (rawRoot != null && rawRoot is! String) {
      return _InvalidRootResult(
        CallToolResult(
          content: [
            TextContent(
              text: 'Invalid root configuration: `root` must be a string URI.',
            ),
          ],
          isError: true,
        )..failureReason = CallToolFailureReason.argumentError,
      );
    }
    if (rawRoot is String && rawRoot.contains('\x00')) {
      return _InvalidRootResult(
        CallToolResult(
          content: [
            TextContent(
              text: 'Invalid root: NUL characters are not permitted.',
            ),
          ],
          isError: true,
        )..failureReason = CallToolFailureReason.invalidRootPath,
      );
    }

    final List<Root> currentKnownRoots;
    try {
      currentKnownRoots = await roots;
    } on Object catch (e) {
      return _InvalidRootResult(
        CallToolResult(
          content: [TextContent(text: 'Failed to retrieve project roots: $e')],
          isError: true,
        )..failureReason = CallToolFailureReason.unhandledError,
      );
    }

    final isWindowsStyle = fileSystem.path.style == p.Style.windows;
    if (rawRoot is String) {
      final parsedRootUri = Uri.tryParse(rawRoot);
      if (parsedRootUri == null) {
        return _InvalidRootResult(
          CallToolResult(
            content: [TextContent(text: 'Invalid root URI: $rawRoot')],
            isError: true,
          )..failureReason = CallToolFailureReason.invalidRootPath,
        );
      }
      if (parsedRootUri.scheme == _fileScheme &&
          _tryConvertFileUriToPath(
                parsedRootUri,
                isWindowsStyle: isWindowsStyle,
              ) ==
              null) {
        return _InvalidRootResult(
          CallToolResult(
            content: [
              TextContent(
                text:
                    'Invalid file root URI "$rawRoot": must be an absolute '
                    'local file URI without query or fragment.',
              ),
            ],
            isError: true,
          )..failureReason = CallToolFailureReason.invalidRootPath,
        );
      }
    }

    try {
      final validation = validateRootConfig(
        arguments,
        fileSystem: fileSystem,
        knownRoots: currentKnownRoots,
      );
      if (validation.errorResult case final error?) {
        return _InvalidRootResult(error);
      }
      final root = validation.root!;
      final parsedValidatedUri = Uri.tryParse(root.uri);
      final convertedPath = parsedValidatedUri == null
          ? null
          : _tryConvertFileUriToPath(
              parsedValidatedUri,
              isWindowsStyle: isWindowsStyle,
            );
      if (convertedPath == null) {
        return _InvalidRootResult(
          CallToolResult(
            content: [TextContent(text: 'Invalid root URI: ${root.uri}')],
            isError: true,
          )..failureReason = CallToolFailureReason.invalidRootPath,
        );
      }
      final rawPath = fileSystem.directory(convertedPath).path;

      var withinApprovedRoot = false;
      for (final knownRoot in currentKnownRoots) {
        if (!isUnderRoot(knownRoot, root.uri, fileSystem)) continue;
        final parsedKnownRootUri = Uri.tryParse(knownRoot.uri);
        if (parsedKnownRootUri == null) continue;
        final knownRootPath = _tryConvertFileUriToPath(
          parsedKnownRootUri,
          isWindowsStyle: isWindowsStyle,
        );
        if (knownRootPath == null) continue;
        try {
          if (await resolvesWithinPackageRoot(
            fileSystem.directory(knownRootPath),
            rawPath,
            fileSystem,
          )) {
            withinApprovedRoot = true;
            break;
          }
        } on FileSystemException {
          continue;
        }
      }
      if (!withinApprovedRoot) {
        return _InvalidRootResult(
          CallToolResult(
            content: [
              TextContent(
                text:
                    'Invalid root ${root.uri}, must resolve within one of the '
                    'registered project roots:\n\n'
                    '${currentKnownRoots.join('\n')}',
              ),
            ],
            isError: true,
          )..failureReason = CallToolFailureReason.invalidRootPath,
        );
      }
      return _ValidRootResult(
        activeRootCount: currentKnownRoots.length,
        normalizedRoot: _normalizeProjectRoot(rawPath),
        rootUri: root.uri,
      );
    } on FormatException catch (e) {
      return _InvalidRootResult(
        CallToolResult(
          content: [TextContent(text: 'Invalid root URI "$rawRoot": $e')],
          isError: true,
        )..failureReason = CallToolFailureReason.invalidRootPath,
      );
    }
  }

  String _normalizeProjectRoot(String path) {
    final normalized = fileSystem.path.normalize(path);
    try {
      final directory = fileSystem.directory(normalized);
      if (directory.existsSync()) {
        return fileSystem.path.normalize(directory.resolveSymbolicLinksSync());
      }
    } on FileSystemException {
      // Fall back to normalized path when symlink resolution is unavailable.
    }
    return normalized;
  }

  String _rootCacheKey(String normalizedRoot) =>
      fileSystem.path.canonicalize(normalizedRoot);

  String? _normalizeOptionalFileUri(
    String? fileUri, {
    required String normalizedRoot,
  }) {
    if (fileUri == null || fileUri.isEmpty) return null;
    if (fileSystem.path.isAbsolute(fileUri)) {
      return fileSystem
          .file(_resolveFilesystemFilePath(fileUri))
          .uri
          .toString();
    }
    final parsed = Uri.tryParse(fileUri);
    if (parsed != null && parsed.hasScheme && parsed.scheme.length > 1) {
      if (parsed.scheme != _fileScheme) {
        return fileUri;
      }
      final targetPath = _tryConvertFileUriToPath(
        parsed,
        isWindowsStyle: fileSystem.path.style == p.Style.windows,
      );
      if (targetPath == null) {
        return fileUri;
      }
      return fileSystem
          .file(_resolveFilesystemFilePath(targetPath))
          .uri
          .toString();
    }
    return fileSystem
        .file(
          _resolveFilesystemFilePath(
            fileSystem.path.join(normalizedRoot, fileUri),
          ),
        )
        .uri
        .toString();
  }

  String _resolveFilesystemFilePath(String path) {
    try {
      final directType = fileSystem.typeSync(path, followLinks: true);
      if (directType == FileSystemEntityType.file) {
        return fileSystem.path.normalize(
          fileSystem.file(path).resolveSymbolicLinksSync(),
        );
      }
      if (directType == FileSystemEntityType.directory) {
        return fileSystem.path.normalize(
          fileSystem.directory(path).resolveSymbolicLinksSync(),
        );
      }
    } on FileSystemException {
      // Fall through to ancestor resolution below.
    }

    final normalized = fileSystem.path.normalize(path);
    final remainingSegments = <String>[];
    var current = normalized;
    while (true) {
      try {
        final type = fileSystem.typeSync(current, followLinks: true);
        if (type != FileSystemEntityType.notFound) {
          final resolvedCurrent = type == FileSystemEntityType.directory
              ? fileSystem.directory(current).resolveSymbolicLinksSync()
              : fileSystem.file(current).resolveSymbolicLinksSync();
          return fileSystem.path.normalize(
            fileSystem.path.joinAll([
              resolvedCurrent,
              ...remainingSegments.reversed,
            ]),
          );
        }
      } on FileSystemException {
        return normalized;
      }
      final parent = fileSystem.path.dirname(current);
      if (parent == current) {
        return normalized;
      }
      remainingSegments.add(fileSystem.path.basename(current));
      current = parent;
    }
  }
}

String? _tryConvertFileUriToPath(Uri uri, {required bool isWindowsStyle}) {
  if (uri.scheme != _fileScheme) return null;
  if (uri.hasQuery || uri.hasFragment) return null;
  if (!uri.hasAbsolutePath || uri.path.isEmpty) return null;
  if (!isWindowsStyle && uri.authority.isNotEmpty) return null;
  return uri.toFilePath(windows: isWindowsStyle);
}

sealed class _RootValidationResult {
  const _RootValidationResult();
}

final class _ValidRootResult extends _RootValidationResult {
  const _ValidRootResult({
    required this.activeRootCount,
    required this.normalizedRoot,
    required this.rootUri,
  });

  final int activeRootCount;
  final String normalizedRoot;
  final String rootUri;
}

final class _InvalidRootResult extends _RootValidationResult {
  const _InvalidRootResult(this.errorResult);

  final CallToolResult errorResult;
}
