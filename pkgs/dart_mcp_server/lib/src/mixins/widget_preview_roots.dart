// Copyright (c) 2026, the Dart project authors.  Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.

part of 'widget_preview.dart';

const _globWildcard = '*';
const _globstarSegment = '**';
const _pubspecYamlFileName = 'pubspec.yaml';
const _resolutionKey = 'resolution';
const _workspaceKey = 'workspace';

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

      final withinApprovedRoot = await _isPathWithinKnownRoots(
        isWindowsStyle: isWindowsStyle,
        knownRoots: currentKnownRoots,
        targetPath: rawPath,
        targetUri: root.uri,
      );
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
      final normalizedPath = _normalizeProjectRoot(rawPath);
      var resolvedRoot = normalizedPath;
      var resolvedRootUri = root.uri;
      final candidateWorkspaceRoot = _resolvePubWorkspaceRoot(normalizedPath);
      if (candidateWorkspaceRoot != normalizedPath) {
        final candidateWorkspaceUri = fileSystem
            .directory(candidateWorkspaceRoot)
            .uri
            .toString();
        if (await _isPathWithinKnownRoots(
          isWindowsStyle: isWindowsStyle,
          knownRoots: currentKnownRoots,
          targetPath: candidateWorkspaceRoot,
          targetUri: candidateWorkspaceUri,
        )) {
          resolvedRoot = candidateWorkspaceRoot;
          resolvedRootUri = candidateWorkspaceUri;
        }
      }
      return _ValidRootResult(
        activeRootCount: currentKnownRoots.length,
        normalizedRoot: resolvedRoot,
        requestedRoot: normalizedPath,
        rootUri: resolvedRootUri,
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

  Future<bool> _isPathWithinKnownRoots({
    required bool isWindowsStyle,
    required List<Root> knownRoots,
    required String targetPath,
    required String targetUri,
  }) async {
    for (final knownRoot in knownRoots) {
      if (!isUnderRoot(knownRoot, targetUri, fileSystem)) continue;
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
          targetPath,
          fileSystem,
        )) {
          return true;
        }
      } on FileSystemException {
        continue;
      }
    }
    return false;
  }

  String _resolvePubWorkspaceRoot(String normalizedDirPath) {
    try {
      final memberPubspec = fileSystem
          .directory(normalizedDirPath)
          .childFile(_pubspecYamlFileName);
      if (!memberPubspec.existsSync()) {
        return normalizedDirPath;
      }
      final Object? parsedMember = loadYaml(memberPubspec.readAsStringSync());
      if (parsedMember is! YamlMap ||
          parsedMember[_resolutionKey] != _workspaceKey) {
        return normalizedDirPath;
      }
    } on YamlException {
      return normalizedDirPath;
    } on FileSystemException {
      return normalizedDirPath;
    }

    final isWindowsStyle = fileSystem.path.style == p.Style.windows;
    var current = normalizedDirPath;
    while (true) {
      final parent = fileSystem.path.dirname(current);
      if (parent == current) {
        return normalizedDirPath;
      }
      current = parent;
      try {
        final ancestorPubspec = fileSystem
            .directory(current)
            .childFile(_pubspecYamlFileName);
        if (!ancestorPubspec.existsSync()) continue;
        final Object? parsedAncestor = loadYaml(
          ancestorPubspec.readAsStringSync(),
        );
        if (parsedAncestor is! YamlMap) continue;
        final workspace = parsedAncestor[_workspaceKey];
        if (workspace is! YamlList || workspace.isEmpty) continue;

        final relativeSegments = fileSystem.path.split(
          fileSystem.path.relative(normalizedDirPath, from: current),
        );
        for (final entry in workspace) {
          if (entry is String &&
              _matchesWorkspaceEntry(
                entry,
                relativeSegments,
                isWindowsStyle: isWindowsStyle,
              )) {
            return _resolvePubWorkspaceRoot(_normalizeProjectRoot(current));
          }
        }
      } on YamlException {
        continue;
      } on FileSystemException {
        continue;
      }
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

bool _matchesWorkspaceEntry(
  String entry,
  List<String> relativeSegments, {
  required bool isWindowsStyle,
}) {
  final normalized = p.posix.normalize(entry.replaceAll(r'\', '/'));
  if (normalized.isEmpty ||
      normalized == '.' ||
      p.posix.isAbsolute(normalized)) {
    return false;
  }
  final patternSegments = p.posix.split(normalized);
  if (patternSegments.contains('..')) return false;
  return _matchWorkspaceSegments(
    patternSegments,
    0,
    relativeSegments,
    0,
    isWindowsStyle: isWindowsStyle,
  );
}

bool _matchWorkspaceSegments(
  List<String> patternSegments,
  int pi,
  List<String> relativeSegments,
  int ri, {
  required bool isWindowsStyle,
}) {
  while (pi < patternSegments.length) {
    final pattern = patternSegments[pi];
    if (pattern == _globstarSegment) {
      while (pi + 1 < patternSegments.length &&
          patternSegments[pi + 1] == _globstarSegment) {
        pi++;
      }
      if (pi == patternSegments.length - 1) return ri < relativeSegments.length;
      for (var k = ri; k <= relativeSegments.length; k++) {
        if (_matchWorkspaceSegments(
          patternSegments,
          pi + 1,
          relativeSegments,
          k,
          isWindowsStyle: isWindowsStyle,
        )) {
          return true;
        }
      }
      return false;
    }
    if (ri >= relativeSegments.length) return false;
    final wildcardPattern = RegExp(
      '^${pattern.split(_globWildcard).map(RegExp.escape).join('.*')}\$',
      caseSensitive: !isWindowsStyle,
    );
    if (!wildcardPattern.hasMatch(relativeSegments[ri])) return false;
    pi++;
    ri++;
  }
  return ri == relativeSegments.length;
}

sealed class _RootValidationResult {
  const _RootValidationResult();
}

final class _ValidRootResult extends _RootValidationResult {
  const _ValidRootResult({
    required this.activeRootCount,
    required this.normalizedRoot,
    required this.requestedRoot,
    required this.rootUri,
  });

  final int activeRootCount;
  final String normalizedRoot;
  final String requestedRoot;
  final String rootUri;
}

final class _InvalidRootResult extends _RootValidationResult {
  const _InvalidRootResult(this.errorResult);

  final CallToolResult errorResult;
}
