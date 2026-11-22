// Copyright (c) 2026, the Dart project authors.  Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.

part of 'widget_preview.dart';

const _globWildcard = '*';
const _globstarSegment = '**';
const _pubspecYamlFileName = 'pubspec.yaml';
const _resolutionKey = 'resolution';
const _workspaceKey = 'workspace';

/// Result of validating and resolving a tool request's `root` argument against
/// registered MCP workspace roots and enclosing Pub workspaces.
typedef _ValidatedRoot = ({
  int activeRootCount,
  CallToolResult? errorResult,
  String normalizedRoot,
  String requestedRoot,
  String rootUri,
});

/// Builds an error [CallToolResult] for root validation failures.
CallToolResult _rootError(
  String text, [
  CallToolFailureReason reason = .invalidRootPath,
]) =>
    CallToolResult(content: [TextContent(text: text)], isError: true)
      ..failureReason = reason;

/// Wraps an existing [errorResult] into a failed [_ValidatedRoot] record.
_ValidatedRoot _invalidRootResult(CallToolResult errorResult) => (
  activeRootCount: 0,
  errorResult: errorResult,
  normalizedRoot: '',
  requestedRoot: '',
  rootUri: '',
);

/// Builds a failed [_ValidatedRoot] record with [text] and [reason].
_ValidatedRoot _invalidRoot(
  String text, [
  CallToolFailureReason reason = .invalidRootPath,
]) => _invalidRootResult(_rootError(text, reason));

/// Workspace root validation, symlink normalization, and Pub workspace
/// resolution for [WidgetPreviewSupport].
extension _WidgetPreviewRootMethods on WidgetPreviewSupport {
  /// Validates `arguments['root']` against registered MCP roots, resolves
  /// symlinks, and promotes Pub workspace members to an approved workspace
  /// root.
  Future<_ValidatedRoot> _validateAndNormalizeRoot(
    Map<String, Object?>? arguments,
  ) async {
    final rawRoot = arguments?[ParameterNames.root];
    if (rawRoot != null && rawRoot is! String) {
      return _invalidRoot(
        'Invalid root configuration: `root` must be a string URI.',
        .argumentError,
      );
    }
    if (rawRoot is String && rawRoot.contains('\x00')) {
      return _invalidRoot('Invalid root: NUL characters are not permitted.');
    }

    final List<Root> currentKnownRoots;
    try {
      currentKnownRoots = await roots;
    } on Object catch (e) {
      return _invalidRoot(
        'Failed to retrieve project roots: $e',
        .unhandledError,
      );
    }

    final isWindowsStyle = fileSystem.path.style == p.Style.windows;
    if (rawRoot is String) {
      final parsedRootUri = Uri.tryParse(rawRoot);
      if (parsedRootUri == null) {
        return _invalidRoot('Invalid root URI: $rawRoot');
      }
      if (parsedRootUri.scheme == _fileScheme &&
          _tryConvertFileUriToPath(
                parsedRootUri,
                isWindowsStyle: isWindowsStyle,
              ) ==
              null) {
        return _invalidRoot(
          'Invalid file root URI "$rawRoot": must be an absolute '
          'local file URI without query or fragment.',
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
        return _invalidRootResult(error);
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
        return _invalidRoot('Invalid root URI: ${root.uri}');
      }
      final rawPath = fileSystem.directory(convertedPath).path;
      if (!await _isPathWithinKnownRoots(
        isWindowsStyle: isWindowsStyle,
        knownRoots: currentKnownRoots,
        targetPath: rawPath,
        targetUri: root.uri,
      )) {
        return _invalidRoot(
          'Invalid root ${root.uri}, must resolve within one of the '
          'registered project roots:\n\n${currentKnownRoots.join('\n')}',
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
      return (
        activeRootCount: currentKnownRoots.length,
        errorResult: null,
        normalizedRoot: resolvedRoot,
        requestedRoot: normalizedPath,
        rootUri: resolvedRootUri,
      );
    } on FormatException catch (e) {
      return _invalidRoot('Invalid root URI "$rawRoot": $e');
    }
  }

  /// Checks that [targetUri] and symlink-resolved [targetPath] reside within at
  /// least one of [knownRoots].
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

  /// Parses `pubspec.yaml` in [dirPath], returning `null` if missing or
  /// malformed.
  YamlMap? _tryReadPubspecYaml(String dirPath) {
    try {
      final file = fileSystem
          .directory(dirPath)
          .childFile(_pubspecYamlFileName);
      if (!file.existsSync()) return null;
      final parsed = loadYaml(file.readAsStringSync());
      return parsed is YamlMap ? parsed : null;
    } on YamlException {
      return null;
    } on FileSystemException {
      return null;
    }
  }

  /// Walks ancestor directories when [normalizedDirPath] declares
  /// `resolution: workspace` to locate the enclosing Pub workspace root.
  String _resolvePubWorkspaceRoot(String normalizedDirPath) {
    final memberYaml = _tryReadPubspecYaml(normalizedDirPath);
    if (memberYaml == null || memberYaml[_resolutionKey] != _workspaceKey) {
      return normalizedDirPath;
    }

    final isWindowsStyle = fileSystem.path.style == p.Style.windows;
    var current = normalizedDirPath;
    while (true) {
      final parent = fileSystem.path.dirname(current);
      if (parent == current) return normalizedDirPath;
      current = parent;
      final workspace = _tryReadPubspecYaml(current)?[_workspaceKey];
      if (workspace is! YamlList || workspace.isEmpty) continue;

      final posixRelative = fileSystem.path
          .split(fileSystem.path.relative(normalizedDirPath, from: current))
          .join('/');
      for (final entry in workspace) {
        if (entry is String &&
            _matchesWorkspaceEntry(
              entry,
              posixRelative,
              isWindowsStyle: isWindowsStyle,
            )) {
          return _resolvePubWorkspaceRoot(_normalizeProjectRoot(current));
        }
      }
    }
  }

  /// Normalizes [path] and resolves directory symlinks when [path] exists.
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

  /// Produces a case-canonicalized map key for [normalizedRoot].
  String _rootCacheKey(String normalizedRoot) =>
      fileSystem.path.canonicalize(normalizedRoot);

  /// Normalizes an optional relative path, absolute path, or `file:` URI
  /// filter against [normalizedRoot], leaving `package:` URIs untouched.
  String? _normalizeOptionalFileUri(
    String? fileUri, {
    required String normalizedRoot,
  }) {
    if (fileUri == null || fileUri.isEmpty) return null;
    String resolvedPath;
    if (fileSystem.path.isAbsolute(fileUri)) {
      resolvedPath = fileUri;
    } else {
      final parsed = Uri.tryParse(fileUri);
      if (parsed != null && parsed.hasScheme && parsed.scheme.length > 1) {
        if (parsed.scheme != _fileScheme) return fileUri;
        final targetPath = _tryConvertFileUriToPath(
          parsed,
          isWindowsStyle: fileSystem.path.style == p.Style.windows,
        );
        if (targetPath == null) return fileUri;
        resolvedPath = targetPath;
      } else {
        resolvedPath = fileSystem.path.join(normalizedRoot, fileUri);
      }
    }
    return fileSystem
        .file(_resolveFilesystemFilePath(resolvedPath))
        .uri
        .toString();
  }

  /// Resolves symlinks on the deepest existing ancestor of [path] so
  /// non-existent file filters still normalize consistently under symlinked
  /// roots.
  String _resolveFilesystemFilePath(String path) {
    final normalized = fileSystem.path.normalize(path);
    final remainingSegments = <String>[];
    var current = normalized;
    while (true) {
      try {
        final type = fileSystem.typeSync(current, followLinks: true);
        if (type != .notFound) {
          final resolvedCurrent = type == .directory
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
      if (parent == current) return normalized;
      remainingSegments.add(fileSystem.path.basename(current));
      current = parent;
    }
  }
}

/// Converts a local `file:` [uri] without query or fragment into a filesystem
/// path, returning `null` if invalid or non-local.
String? _tryConvertFileUriToPath(Uri uri, {required bool isWindowsStyle}) {
  if (uri.scheme != _fileScheme ||
      uri.hasQuery ||
      uri.hasFragment ||
      !uri.hasAbsolutePath ||
      uri.path.isEmpty ||
      (!isWindowsStyle && uri.authority.isNotEmpty)) {
    return null;
  }
  return uri.toFilePath(windows: isWindowsStyle);
}

/// Matches a Pub `workspace:` glob [entry] (supporting `*` and `**`) against
/// [posixRelativePath].
bool _matchesWorkspaceEntry(
  String entry,
  String posixRelativePath, {
  required bool isWindowsStyle,
}) {
  final normalized = p.posix.normalize(entry.replaceAll(r'\', '/'));
  if (normalized.isEmpty ||
      normalized == '.' ||
      p.posix.isAbsolute(normalized)) {
    return false;
  }
  final segments = p.posix.split(normalized);
  if (segments.contains('..')) return false;
  final pattern = StringBuffer('^');
  for (var i = 0; i < segments.length; i++) {
    final seg = segments[i];
    if (seg == _globstarSegment) {
      while (i + 1 < segments.length && segments[i + 1] == _globstarSegment) {
        i++;
      }
      pattern.write(i == segments.length - 1 ? '.+' : '(?:.+/)?');
    } else {
      pattern.write(seg.split(_globWildcard).map(RegExp.escape).join('[^/]*'));
      if (i < segments.length - 1) pattern.write('/');
    }
  }
  pattern.write(r'$');
  return RegExp(
    pattern.toString(),
    caseSensitive: !isWindowsStyle,
  ).hasMatch(posixRelativePath);
}
