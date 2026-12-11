import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import 'package:video_splitter/split/services/video_split_service.dart';

final splitProvider = NotifierProvider<SplitNotifier, SplitState>(
  SplitNotifier.new,
);

enum SplitPhase { idle, running, done, error }

enum PartStage { waiting, writing, done }

class PartProgress {
  const PartProgress({
    required this.name,
    this.stage = PartStage.waiting,
    this.sizeBytes,
  });

  final String name;
  final PartStage stage;
  final int? sizeBytes;

  PartProgress copyWith({PartStage? stage, int? sizeBytes}) {
    return PartProgress(
      name: name,
      stage: stage ?? this.stage,
      sizeBytes: sizeBytes ?? this.sizeBytes,
    );
  }
}

class SplitState {
  const SplitState({
    this.inputPath,
    this.outputDirectory,
    this.outputDirectoryChosenByUser = false,
    this.phase = SplitPhase.idle,
    this.progress = 0,
    this.info,
    this.partProgress = const [],
    this.parts = const [],
    this.errorText,
    this.activeMaxMb,
    this.startedAt,
  });

  final String? inputPath;
  final String? outputDirectory;
  final bool outputDirectoryChosenByUser;
  final SplitPhase phase;
  final int progress;
  final VideoInfo? info;
  final List<PartProgress> partProgress;
  final List<SplitPart> parts;
  final String? errorText;
  final int? activeMaxMb;
  final DateTime? startedAt;

  SplitState copyWith({
    String? inputPath,
    String? outputDirectory,
    bool? outputDirectoryChosenByUser,
    SplitPhase? phase,
    int? progress,
    VideoInfo? info,
    bool clearInfo = false,
    List<PartProgress>? partProgress,
    List<SplitPart>? parts,
    String? errorText,
    bool clearError = false,
    int? activeMaxMb,
    bool clearActiveMaxMb = false,
    DateTime? startedAt,
    bool clearStartedAt = false,
    bool clearInput = false,
    bool clearOutput = false,
  }) {
    return SplitState(
      inputPath: clearInput ? null : (inputPath ?? this.inputPath),
      outputDirectory: clearOutput
          ? null
          : (outputDirectory ?? this.outputDirectory),
      outputDirectoryChosenByUser:
          outputDirectoryChosenByUser ?? this.outputDirectoryChosenByUser,
      phase: phase ?? this.phase,
      progress: progress ?? this.progress,
      info: clearInfo || clearInput ? null : (info ?? this.info),
      partProgress: partProgress ?? this.partProgress,
      parts: parts ?? this.parts,
      errorText: clearError ? null : (errorText ?? this.errorText),
      activeMaxMb: clearActiveMaxMb ? null : (activeMaxMb ?? this.activeMaxMb),
      startedAt: clearStartedAt ? null : (startedAt ?? this.startedAt),
    );
  }
}

class SplitNotifier extends Notifier<SplitState> {
  @override
  SplitState build() => const SplitState();

  Future<void> selectVideo(String path) async {
    final parent = p.dirname(path);
    final sizeBytes = File(path).lengthSync();
    state = state.copyWith(
      inputPath: path,
      info: VideoInfo(sizeBytes: sizeBytes),
      outputDirectory: state.outputDirectoryChosenByUser
          ? state.outputDirectory
          : parent,
      phase: SplitPhase.idle,
      progress: 0,
      partProgress: const [],
      parts: const [],
      clearError: true,
      clearStartedAt: true,
      clearActiveMaxMb: true,
    );

    try {
      final info = await ref.read(videoSplitServiceProvider).probe(path);
      if (state.inputPath != path) {
        return;
      }
      state = state.copyWith(info: info);
    } catch (_) {
      // Size is already shown. Duration and resolution stay blank.
    }
  }

  void clearVideo() {
    state = state.copyWith(
      clearInput: true,
      clearOutput: !state.outputDirectoryChosenByUser,
      phase: SplitPhase.idle,
      progress: 0,
      partProgress: const [],
      parts: const [],
      clearError: true,
      clearStartedAt: true,
      clearActiveMaxMb: true,
    );
  }

  void selectOutputDirectory(String path) {
    state = state.copyWith(
      outputDirectory: path,
      outputDirectoryChosenByUser: true,
    );
  }

  void backToForm() {
    state = state.copyWith(
      phase: SplitPhase.idle,
      progress: 0,
      partProgress: const [],
      clearError: true,
      clearStartedAt: true,
    );
  }

  Future<void> split(int maxMb) async {
    final inputPath = state.inputPath;
    final outputDirectory = state.outputDirectory;
    final info = state.info;
    if (inputPath == null || outputDirectory == null || info == null) {
      return;
    }

    final extension = p.extension(inputPath);
    final basename = p.basenameWithoutExtension(inputPath);
    final expected = _expectedPartCount(info.sizeBytes, maxMb);
    state = state.copyWith(
      phase: SplitPhase.running,
      progress: 0,
      parts: const [],
      activeMaxMb: maxMb,
      startedAt: DateTime.now(),
      clearError: true,
      partProgress: [
        for (var index = 1; index <= expected; index++)
          PartProgress(
            name: splitPartFileName(
              basename: basename,
              index: index,
              extension: extension,
            ),
          ),
      ],
    );

    try {
      final parts = await ref
          .read(videoSplitServiceProvider)
          .split(
            inputPath: inputPath,
            outputDirectory: outputDirectory,
            maxMb: maxMb,
            onProgress: (progress) {
              if (state.phase == SplitPhase.running) {
                state = state.copyWith(progress: progress);
              }
            },
            onPartStarted: (index) {
              if (state.phase != SplitPhase.running) {
                return;
              }
              state = state.copyWith(
                partProgress: _markWriting(state.partProgress, index),
              );
            },
            onPartFinished: (index, sizeBytes) {
              if (state.phase != SplitPhase.running) {
                return;
              }
              state = state.copyWith(
                partProgress: _markDone(state.partProgress, index, sizeBytes),
              );
            },
          );
      state = state.copyWith(
        phase: SplitPhase.done,
        progress: 100,
        parts: parts,
        partProgress: [
          for (final part in parts)
            PartProgress(
              name: p.basename(part.path),
              stage: PartStage.done,
              sizeBytes: part.sizeBytes,
            ),
        ],
        clearError: true,
      );
    } on SplitCancelledException {
      state = state.copyWith(
        phase: SplitPhase.idle,
        progress: 0,
        partProgress: const [],
        clearStartedAt: true,
        clearError: true,
      );
    } on VideoSplitException catch (error) {
      state = state.copyWith(
        phase: SplitPhase.error,
        errorText: error.message,
        partProgress: const [],
        clearStartedAt: true,
      );
    } catch (_) {
      state = state.copyWith(
        phase: SplitPhase.error,
        errorText: 'An error occurred. Please try again.',
        partProgress: const [],
        clearStartedAt: true,
      );
    }
  }

  void cancel() {
    ref.read(videoSplitServiceProvider).cancel();
  }

  Future<void> openOutputFolder() async {
    final directory = state.outputDirectory;
    if (directory == null) {
      return;
    }
    await ref.read(videoSplitServiceProvider).openDirectory(directory);
  }

  int _expectedPartCount(int sizeBytes, int maxMb) {
    final budget = maxMb * 1024 * 1024;
    if (budget <= 0) {
      return 1;
    }
    final count = (sizeBytes / budget).ceil();
    return count < 1 ? 1 : count;
  }

  List<PartProgress> _markWriting(List<PartProgress> current, int index) {
    final parts = [...current];
    while (parts.length < index) {
      parts.add(PartProgress(name: _nameForIndex(parts.length + 1)));
    }
    return [
      for (var i = 0; i < parts.length; i++)
        if (i + 1 == index)
          parts[i].copyWith(stage: PartStage.writing)
        else if (parts[i].stage == PartStage.writing)
          parts[i].copyWith(stage: PartStage.done)
        else
          parts[i],
    ];
  }

  List<PartProgress> _markDone(
    List<PartProgress> current,
    int index,
    int sizeBytes,
  ) {
    if (index < 1 || index > current.length) {
      return current;
    }
    final parts = [...current];
    parts[index - 1] = parts[index - 1].copyWith(
      stage: PartStage.done,
      sizeBytes: sizeBytes,
    );
    return parts;
  }

  String _nameForIndex(int index) {
    final inputPath = state.inputPath;
    if (inputPath == null) {
      return splitPartFileName(basename: 'part', index: index, extension: '');
    }
    return splitPartFileName(
      basename: p.basenameWithoutExtension(inputPath),
      index: index,
      extension: p.extension(inputPath),
    );
  }
}
