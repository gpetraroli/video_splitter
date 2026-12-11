import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

final videoSplitServiceProvider = Provider<VideoSplitService>((ref) {
  return VideoSplitService();
});

class SplitPart {
  const SplitPart({required this.path, required this.sizeBytes});

  final String path;
  final int sizeBytes;
}

class VideoSplitException implements Exception {
  VideoSplitException(this.message);

  final String message;

  @override
  String toString() => message;
}

class SplitCancelledException implements Exception {}

class VideoInfo {
  const VideoInfo({
    required this.sizeBytes,
    this.duration,
    this.width,
    this.height,
  });

  final int sizeBytes;
  final Duration? duration;
  final int? width;
  final int? height;
}

String splitPartFileName({
  required String basename,
  required int index,
  required String extension,
}) {
  final label = index.toString().padLeft(2, '0');
  return '${basename}_part$label$extension';
}

class VideoSplitService {
  static final _progressPattern = RegExp(r'Progress:\s*(\d+)%');
  static final _openedFilePattern = RegExp(
    r"The file '(.+)' has been opened for writing\.",
  );
  static final _durationPattern = RegExp(
    r'Duration:\s*(\d+):(\d+):(\d+)(?:\.(\d+))?',
  );
  static final _videoSizePattern = RegExp(r'Video:.*?(\d{2,5})x(\d{2,5})');

  Process? _active;
  var _cancelled = false;

  void cancel() {
    _cancelled = true;
    _active?.kill();
  }

  Future<VideoInfo> probe(String path) async {
    final sizeBytes = File(path).lengthSync();
    final result = await Process.run(_resolveFfmpeg(), [
      '-hide_banner',
      '-nostdin',
      '-i',
      path,
    ]);
    final details = result.stderr.toString();
    final videoSize = _videoSizePattern.firstMatch(details);
    return VideoInfo(
      sizeBytes: sizeBytes,
      duration: _durationOf(details),
      width: videoSize == null ? null : int.parse(videoSize.group(1)!),
      height: videoSize == null ? null : int.parse(videoSize.group(2)!),
    );
  }

  Duration? _durationOf(String details) {
    final match = _durationPattern.firstMatch(details);
    if (match == null) {
      return null;
    }
    final hours = int.parse(match.group(1)!);
    final minutes = int.parse(match.group(2)!);
    final seconds = int.parse(match.group(3)!);
    final fraction = match.group(4);
    final millis = fraction == null
        ? 0
        : int.parse(fraction.padRight(3, '0').substring(0, 3));
    return Duration(
      hours: hours,
      minutes: minutes,
      seconds: seconds,
      milliseconds: millis,
    );
  }

  Future<List<SplitPart>> split({
    required String inputPath,
    required String outputDirectory,
    required int maxMb,
    required void Function(int progress) onProgress,
    required void Function(int index) onPartStarted,
    required void Function(int index, int sizeBytes) onPartFinished,
  }) async {
    _cancelled = false;
    final extension = p.extension(inputPath);
    if (extension.isEmpty) {
      throw VideoSplitException(
        'The video file needs an extension such as .mp4 or .mkv.',
      );
    }

    final basename = p.basenameWithoutExtension(inputPath);
    final matroska = _isMatroska(extension);
    // mkvmerge refuses when -o is the source path. Splitting in a temp
    // directory keeps that path distinct, including when the source is
    // already Matroska and the output folder is the source folder.
    final temp = await Directory.systemTemp.createTemp('video_splitter_');
    try {
      final mkvParts = await _splitWithMkvmerge(
        inputPath: inputPath,
        outputDirectory: temp.path,
        basename: 'part',
        maxMb: maxMb,
        onProgress: onProgress,
        onPartStarted: onPartStarted,
        onPartFinished: onPartFinished,
      );
      _throwIfCancelled();
      if (matroska) {
        return await _moveParts(
          mkvParts: mkvParts,
          outputDirectory: outputDirectory,
          basename: basename,
          extension: extension,
          onPartFinished: onPartFinished,
        );
      }
      return await _copyToOriginalContainer(
        mkvParts: mkvParts,
        outputDirectory: outputDirectory,
        basename: basename,
        extension: extension,
        onPartFinished: onPartFinished,
      );
    } finally {
      if (temp.existsSync()) {
        temp.deleteSync(recursive: true);
      }
    }
  }

  void _throwIfCancelled() {
    if (_cancelled) {
      throw SplitCancelledException();
    }
  }

  Future<List<SplitPart>> _moveParts({
    required List<String> mkvParts,
    required String outputDirectory,
    required String basename,
    required String extension,
    required void Function(int index, int sizeBytes) onPartFinished,
  }) async {
    final created = <String>[];
    try {
      for (final mkvPart in mkvParts) {
        _throwIfCancelled();
        final number = _partNumber(mkvPart);
        final target = p.join(
          outputDirectory,
          splitPartFileName(
            basename: basename,
            index: int.parse(number),
            extension: extension,
          ),
        );
        if (File(target).existsSync()) {
          throw VideoSplitException('A file already exists at $target.');
        }
        await _moveFile(mkvPart, target);
        created.add(target);
        onPartFinished(int.parse(number), File(target).lengthSync());
      }
    } catch (error) {
      if (error is! SplitCancelledException) {
        _deleteCreated(created);
      }
      rethrow;
    }
    return [for (final path in created) _partFor(path)];
  }

  void _deleteCreated(List<String> created) {
    for (final path in created) {
      final file = File(path);
      if (file.existsSync()) {
        file.deleteSync();
      }
    }
  }

  Future<void> _moveFile(String from, String to) async {
    try {
      await File(from).rename(to);
    } on FileSystemException {
      await File(from).copy(to);
      await File(from).delete();
    }
  }

  bool _isMatroska(String extension) {
    switch (extension.toLowerCase()) {
      case '.mkv':
      case '.mk3d':
      case '.mka':
      case '.mks':
        return true;
      default:
        return false;
    }
  }

  Future<List<String>> _splitWithMkvmerge({
    required String inputPath,
    required String outputDirectory,
    required String basename,
    required int maxMb,
    required void Function(int progress) onProgress,
    required void Function(int index) onPartStarted,
    required void Function(int index, int sizeBytes) onPartFinished,
  }) async {
    final mkvmerge = _resolveMkvmerge();
    final outputTemplate = p.join(outputDirectory, '$basename.mkv');
    final process = await Process.start(mkvmerge, [
      '-o',
      outputTemplate,
      '--split',
      'size:${maxMb}m',
      inputPath,
    ], environment: _environmentFor(mkvmerge));
    _active = process;

    final stderr = StringBuffer();
    final stdout = StringBuffer();
    final openedFiles = <String>[];
    final stdoutDone = _readLines(process.stdout, (line) {
      stdout.writeln(line);
      final opened = _openedFilePattern.firstMatch(line);
      if (opened != null) {
        final path = opened.group(1)!;
        if (openedFiles.isNotEmpty) {
          final previous = openedFiles.last;
          final previousFile = File(previous);
          onPartFinished(
            int.parse(_partNumber(previous)),
            previousFile.existsSync() ? previousFile.lengthSync() : 0,
          );
        }
        openedFiles.add(path);
        onPartStarted(int.parse(_partNumber(path)));
      }
      final progress = _progressPattern.firstMatch(line);
      if (progress != null) {
        onProgress(int.parse(progress.group(1)!));
      }
    });
    final stderrDone = _readLines(process.stderr, stderr.writeln);

    final exitCode = await process.exitCode;
    if (identical(_active, process)) {
      _active = null;
    }
    await Future.wait([stdoutDone, stderrDone]);
    _throwIfCancelled();

    if (exitCode != 0) {
      final details = stderr.toString().trim();
      final fallback = stdout.toString().trim();
      final message = details.isNotEmpty
          ? details
          : (fallback.isNotEmpty
                ? fallback
                : 'mkvmerge exited with code $exitCode.');
      throw VideoSplitException(message);
    }

    final paths = openedFiles.isNotEmpty
        ? openedFiles
        : _partsInDirectory(outputDirectory, basename);
    if (paths.isEmpty) {
      throw VideoSplitException('mkvmerge finished without writing any parts.');
    }
    final last = paths.last;
    if (File(last).existsSync()) {
      onPartFinished(int.parse(_partNumber(last)), File(last).lengthSync());
    }
    return paths;
  }

  Future<List<SplitPart>> _copyToOriginalContainer({
    required List<String> mkvParts,
    required String outputDirectory,
    required String basename,
    required String extension,
    required void Function(int index, int sizeBytes) onPartFinished,
  }) async {
    final ffmpeg = _resolveFfmpeg();
    final created = <String>[];
    String? writing;
    try {
      for (final mkvPart in mkvParts) {
        _throwIfCancelled();
        final number = _partNumber(mkvPart);
        final target = p.join(
          outputDirectory,
          splitPartFileName(
            basename: basename,
            index: int.parse(number),
            extension: extension,
          ),
        );
        if (File(target).existsSync()) {
          throw VideoSplitException('A file already exists at $target.');
        }
        writing = target;
        await _remux(
          ffmpeg: ffmpeg,
          inputPath: mkvPart,
          outputPath: target,
          extension: extension,
        );
        created.add(target);
        writing = null;
        onPartFinished(int.parse(number), File(target).lengthSync());
      }
    } catch (error) {
      if (error is SplitCancelledException) {
        if (writing != null) {
          final partial = File(writing);
          if (partial.existsSync()) {
            partial.deleteSync();
          }
        }
      } else {
        _deleteCreated(created);
      }
      rethrow;
    }
    return [for (final path in created) _partFor(path)];
  }

  Future<void> _remux({
    required String ffmpeg,
    required String inputPath,
    required String outputPath,
    required String extension,
  }) async {
    final arguments = [
      '-nostdin',
      '-y',
      '-i',
      inputPath,
      '-map',
      '0',
      '-c',
      'copy',
    ];
    switch (extension.toLowerCase()) {
      case '.mp4':
      case '.m4v':
      case '.mov':
        arguments.addAll(['-movflags', '+faststart']);
    }
    arguments.add(outputPath);

    final process = await Process.start(ffmpeg, arguments);
    _active = process;
    final stderr = StringBuffer();
    final stderrDone = _readLines(process.stderr, stderr.writeln);
    final exitCode = await process.exitCode;
    if (identical(_active, process)) {
      _active = null;
    }
    await stderrDone;
    _throwIfCancelled();
    final resultExit = exitCode;
    final resultStderr = stderr.toString();
    if (resultExit != 0) {
      final details = resultStderr.trim();
      throw VideoSplitException(
        details.isEmpty ? 'ffmpeg exited with code $resultExit.' : details,
      );
    }
    return;
  }

  Future<void> openDirectory(String path) {
    return Process.run('xdg-open', [path]);
  }

  SplitPart _partFor(String path) {
    return SplitPart(path: path, sizeBytes: File(path).lengthSync());
  }

  String _partNumber(String mkvPath) {
    final match = RegExp(r'-(\d+)\.mkv$').firstMatch(p.basename(mkvPath));
    final number = match?.group(1);
    if (number == null) {
      throw VideoSplitException('mkvmerge wrote an unexpected file: $mkvPath');
    }
    return number;
  }

  String _resolveFfmpeg() {
    final candidate = p.join(
      p.dirname(Platform.resolvedExecutable),
      'ffmpeg',
      'ffmpeg',
    );
    if (File(candidate).existsSync()) {
      return candidate;
    }
    throw VideoSplitException(
      'Bundled ffmpeg was not found next to the application. '
      'Run tool/fetch_mkvmerge.sh and rebuild.',
    );
  }

  String _resolveMkvmerge() {
    final candidate = p.join(
      p.dirname(Platform.resolvedExecutable),
      'mkvtoolnix',
      'mkvmerge',
    );
    if (File(candidate).existsSync()) {
      return candidate;
    }
    throw VideoSplitException(
      'Bundled mkvmerge was not found next to the application. '
      'Run tool/fetch_mkvmerge.sh and rebuild.',
    );
  }

  Map<String, String> _environmentFor(String mkvmerge) {
    final bundledLibs = p.join(p.dirname(mkvmerge), 'lib');
    final existing = Platform.environment['LD_LIBRARY_PATH'];
    final libraryPath = existing == null || existing.isEmpty
        ? bundledLibs
        : '$bundledLibs:$existing';
    return {...Platform.environment, 'LD_LIBRARY_PATH': libraryPath};
  }

  List<String> _partsInDirectory(String directory, String basename) {
    final pattern = RegExp('^${RegExp.escape(basename)}-(\\d+)\\.mkv\$');
    final files = Directory(directory)
        .listSync()
        .whereType<File>()
        .where((file) {
          return pattern.hasMatch(p.basename(file.path));
        })
        .toList();
    files.sort((a, b) {
      final aNumber = int.parse(
        pattern.firstMatch(p.basename(a.path))!.group(1)!,
      );
      final bNumber = int.parse(
        pattern.firstMatch(p.basename(b.path))!.group(1)!,
      );
      return aNumber.compareTo(bNumber);
    });
    return [for (final file in files) file.path];
  }

  Future<void> _readLines(
    Stream<List<int>> stream,
    void Function(String line) onLine,
  ) {
    final pending = StringBuffer();
    return stream
        .transform(utf8.decoder)
        .listen((chunk) {
          pending.write(chunk);
          final text = pending.toString();
          final lines = text.split(RegExp(r'[\r\n]'));
          pending.clear();
          final endsWithBreak = text.endsWith('\n') || text.endsWith('\r');
          if (!endsWithBreak && lines.isNotEmpty) {
            pending.write(lines.removeLast());
          } else if (lines.isNotEmpty && lines.last.isEmpty) {
            lines.removeLast();
          }
          for (final line in lines) {
            if (line.isNotEmpty) {
              onLine(line);
            }
          }
        })
        .asFuture<void>()
        .whenComplete(() {
          final tail = pending.toString();
          if (tail.isNotEmpty) {
            onLine(tail);
          }
        });
  }
}
