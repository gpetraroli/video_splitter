import 'dart:async';
import 'dart:io';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'package:video_splitter/split/providers/split_notifier.dart';
import 'package:video_splitter/split/services/video_split_service.dart';

const _page = Color(0xFFF6F6F4);
const _ink = Color(0xFF1C1C1C);
const _muted = Color(0xFF6F6F6B);
const _line = Color(0xFFE4E4E0);
const _accent = Color(0xFF3B6CFF);

const _videoExtensions = ['mp4', 'mkv', 'webm', 'mov', 'avi', 'm4v'];

class SplitScreen extends ConsumerStatefulWidget {
  const SplitScreen({super.key});

  @override
  ConsumerState<SplitScreen> createState() => _SplitScreenState();
}

class _SplitScreenState extends ConsumerState<SplitScreen> {
  final _maxMbController = TextEditingController();
  var _dragging = false;
  Timer? _ticker;

  @override
  void initState() {
    super.initState();
    _maxMbController.addListener(() => setState(() {}));
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (ref.read(splitProvider).phase == SplitPhase.running) {
        setState(() {});
      }
    });
  }

  @override
  void dispose() {
    _ticker?.cancel();
    _maxMbController.dispose();
    super.dispose();
  }

  int? get _maxMb {
    final value = int.tryParse(_maxMbController.text.trim());
    if (value == null || value < 1) {
      return null;
    }
    return value;
  }

  Future<void> _pickVideo() async {
    final file = await FilePicker.pickFile(
      dialogTitle: 'Select video',
      type: FileType.custom,
      allowedExtensions: _videoExtensions,
    );
    if (!mounted || file == null || file.path == null) {
      return;
    }
    await ref.read(splitProvider.notifier).selectVideo(file.path!);
  }

  Future<void> _useDroppedFile(String path) async {
    final extension = p.extension(path).replaceFirst('.', '').toLowerCase();
    if (!_videoExtensions.contains(extension)) {
      _showMessage('Choose an MP4, MOV, MKV, or WebM video.');
      return;
    }
    await ref.read(splitProvider.notifier).selectVideo(path);
  }

  Future<void> _pickOutputDirectory() async {
    final directory = await FilePicker.pickDirectory(dialogTitle: 'Save to');
    if (!mounted || directory == null) {
      return;
    }
    late final String path;
    try {
      path = directory.toFilePath();
    } catch (_) {
      _showMessage('Could not use that folder.');
      return;
    }
    ref.read(splitProvider.notifier).selectOutputDirectory(path);
  }

  Future<void> _split() async {
    final maxMb = _maxMb;
    if (maxMb == null) {
      return;
    }
    await ref.read(splitProvider.notifier).split(maxMb);
  }

  void _showMessage(String message) {
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(splitProvider);
    final running = state.phase == SplitPhase.running;
    final done = state.phase == SplitPhase.done;

    return Scaffold(
      backgroundColor: _page,
      body: Column(
        children: [
          const _Header(),
          Expanded(
            child: Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 560),
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(24, 28, 24, 40),
                  children: [
                    if (running || done)
                      _ProgressView(
                        state: state,
                        onCancel: running
                            ? () => ref.read(splitProvider.notifier).cancel()
                            : null,
                        onOpenFolder: () =>
                            ref.read(splitProvider.notifier).openOutputFolder(),
                        onBack: done
                            ? () =>
                                  ref.read(splitProvider.notifier).backToForm()
                            : null,
                      )
                    else
                      _FormView(
                        state: state,
                        controller: _maxMbController,
                        maxMb: _maxMb,
                        dragging: _dragging,
                        onDragEntered: () => setState(() => _dragging = true),
                        onDragExited: () => setState(() => _dragging = false),
                        onDragDone: (path) {
                          setState(() => _dragging = false);
                          _useDroppedFile(path);
                        },
                        onBrowse: _pickVideo,
                        onClear: () =>
                            ref.read(splitProvider.notifier).clearVideo(),
                        onChangeFolder: _pickOutputDirectory,
                        onSplit: _split,
                      ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Header extends StatelessWidget {
  const _Header();

  @override
  Widget build(BuildContext context) {
    return const Padding(
      padding: EdgeInsets.fromLTRB(20, 16, 20, 8),
      child: Row(
        children: [
          Image(
            image: AssetImage('assets/app_icon.png'),
            width: 48,
            height: 48,
            filterQuality: FilterQuality.medium,
          ),
          SizedBox(width: 10),
          Text(
            'Video Splitter',
            style: TextStyle(
              color: _ink,
              fontSize: 16,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

class _FormView extends StatelessWidget {
  const _FormView({
    required this.state,
    required this.controller,
    required this.maxMb,
    required this.dragging,
    required this.onDragEntered,
    required this.onDragExited,
    required this.onDragDone,
    required this.onBrowse,
    required this.onClear,
    required this.onChangeFolder,
    required this.onSplit,
  });

  final SplitState state;
  final TextEditingController controller;
  final int? maxMb;
  final bool dragging;
  final VoidCallback onDragEntered;
  final VoidCallback onDragExited;
  final ValueChanged<String> onDragDone;
  final VoidCallback onBrowse;
  final VoidCallback onClear;
  final VoidCallback onChangeFolder;
  final VoidCallback onSplit;

  @override
  Widget build(BuildContext context) {
    final info = state.info;
    final hasVideo = state.inputPath != null && info != null;
    final partCount = hasVideo && maxMb != null
        ? _partCount(info.sizeBytes, maxMb!)
        : null;
    final canSplit = hasVideo && partCount != null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'Split a video',
          style: TextStyle(
            color: _ink,
            fontSize: 32,
            fontWeight: FontWeight.w700,
            letterSpacing: -0.4,
          ),
        ),
        const SizedBox(height: 8),
        const Text(
          'Break a large video into smaller parts, each under a size you choose.',
          style: TextStyle(color: _muted, fontSize: 15, height: 1.4),
        ),
        const SizedBox(height: 28),
        if (!hasVideo)
          _DropZone(
            dragging: dragging,
            onDragEntered: onDragEntered,
            onDragExited: onDragExited,
            onDragDone: onDragDone,
            onBrowse: onBrowse,
          )
        else
          _FileCard(path: state.inputPath!, info: info, onClear: onClear),
        const SizedBox(height: 22),
        const Text(
          'Max size per part',
          style: TextStyle(
            color: _ink,
            fontSize: 14,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 8),
        TextField(
          controller: controller,
          keyboardType: TextInputType.number,
          style: const TextStyle(fontSize: 16, color: _ink),
          decoration: InputDecoration(
            hintText: 'e.g. 25',
            suffixText: 'MB',
            suffixStyle: const TextStyle(color: _muted, fontSize: 14),
            filled: true,
            fillColor: Colors.white,
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 16,
              vertical: 16,
            ),
            border: _fieldBorder(_line),
            enabledBorder: _fieldBorder(_line),
            focusedBorder: _fieldBorder(_ink),
          ),
        ),
        const SizedBox(height: 8),
        Text(
          _helperText(state, maxMb, partCount),
          style: const TextStyle(color: _muted, fontSize: 13, height: 1.4),
        ),
        const SizedBox(height: 22),
        const Text(
          'Save to',
          style: TextStyle(
            color: _ink,
            fontSize: 14,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 8),
        _SaveRow(
          label:
              state.outputDirectoryChosenByUser && state.outputDirectory != null
              ? _displayPath(state.outputDirectory!)
              : 'Same folder as the video',
          onChange: onChangeFolder,
        ),
        const SizedBox(height: 28),
        SizedBox(
          width: double.infinity,
          height: 52,
          child: canSplit
              ? FilledButton.icon(
                  onPressed: onSplit,
                  style: _splitButtonStyle(),
                  icon: const Icon(Icons.content_cut, size: 18),
                  label: Text('Split into $partCount ${_partsWord(partCount)}'),
                )
              : FilledButton(
                  onPressed: null,
                  style: _splitButtonStyle(),
                  child: const Text('Split video'),
                ),
        ),
        if (!hasVideo) ...[
          const SizedBox(height: 14),
          const Center(
            child: Text(
              'Choose a video to continue',
              style: TextStyle(color: _muted, fontSize: 13),
            ),
          ),
        ] else if (maxMb == null) ...[
          const SizedBox(height: 14),
          const Center(
            child: Text(
              'Enter a size to continue',
              style: TextStyle(color: _muted, fontSize: 13),
            ),
          ),
        ],
        if (state.phase == SplitPhase.error && state.errorText != null) ...[
          const SizedBox(height: 16),
          Text(
            state.errorText!,
            style: const TextStyle(color: Color(0xFFB42318), height: 1.4),
          ),
        ],
      ],
    );
  }
}

class _DropZone extends StatelessWidget {
  const _DropZone({
    required this.dragging,
    required this.onDragEntered,
    required this.onDragExited,
    required this.onDragDone,
    required this.onBrowse,
  });

  final bool dragging;
  final VoidCallback onDragEntered;
  final VoidCallback onDragExited;
  final ValueChanged<String> onDragDone;
  final VoidCallback onBrowse;

  @override
  Widget build(BuildContext context) {
    return DropTarget(
      onDragEntered: (_) => onDragEntered(),
      onDragExited: (_) => onDragExited(),
      onDragDone: (detail) {
        if (detail.files.isEmpty) {
          onDragExited();
          return;
        }
        onDragDone(detail.files.first.path);
      },
      child: Material(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: onBrowse,
          child: CustomPaint(
            foregroundPainter: _DashedBorderPainter(
              color: dragging ? _accent : const Color(0xFFD0D0CB),
            ),
            child: const SizedBox(
              height: 188,
              width: double.infinity,
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  DecoratedBox(
                    decoration: BoxDecoration(
                      color: Color(0xFFEEF2FF),
                      shape: BoxShape.circle,
                    ),
                    child: SizedBox(
                      width: 44,
                      height: 44,
                      child: Icon(Icons.arrow_upward, color: _accent, size: 20),
                    ),
                  ),
                  SizedBox(height: 14),
                  Text(
                    'Drop a video here',
                    style: TextStyle(
                      color: _ink,
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  SizedBox(height: 4),
                  Text(
                    'or click to browse · MP4, MOV, MKV, WebM',
                    style: TextStyle(color: _muted, fontSize: 13),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _FileCard extends StatelessWidget {
  const _FileCard({
    required this.path,
    required this.info,
    required this.onClear,
  });

  final String path;
  final VideoInfo info;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: _line),
      ),
      child: Row(
        children: [
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: _ink,
              borderRadius: BorderRadius.circular(8),
            ),
            child: const Icon(Icons.play_arrow, color: Colors.white),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  p.basename(path),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: _ink,
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  _fileMeta(info),
                  style: const TextStyle(color: _muted, fontSize: 13),
                ),
              ],
            ),
          ),
          IconButton(
            onPressed: onClear,
            icon: const Icon(Icons.close, color: _muted),
            tooltip: 'Remove video',
          ),
        ],
      ),
    );
  }
}

class _SaveRow extends StatelessWidget {
  const _SaveRow({required this.label, required this.onChange});

  final String label;
  final VoidCallback onChange;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.only(left: 14, right: 6),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: _line),
      ),
      child: Row(
        children: [
          const Icon(Icons.folder_outlined, color: _muted, size: 20),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: _ink, fontSize: 15),
            ),
          ),
          TextButton(
            onPressed: onChange,
            child: const Text(
              'Change',
              style: TextStyle(color: _accent, fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
  }
}

class _ProgressView extends StatefulWidget {
  const _ProgressView({
    required this.state,
    required this.onCancel,
    required this.onOpenFolder,
    required this.onBack,
  });

  final SplitState state;
  final VoidCallback? onCancel;
  final VoidCallback onOpenFolder;
  final VoidCallback? onBack;

  @override
  State<_ProgressView> createState() => _ProgressViewState();
}

class _ProgressViewState extends State<_ProgressView> {
  final _scroll = ScrollController();
  var _shownWriting = -2;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _revealWriting(int index) {
    if (index == _shownWriting) {
      return;
    }
    _shownWriting = index;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients || index < 0) {
        return;
      }
      const row = 49.0;
      final target = (index * row - row * 3).clamp(
        0.0,
        _scroll.position.maxScrollExtent,
      );
      _scroll.animateTo(
        target,
        duration: const Duration(milliseconds: 250),
        curve: Curves.easeOut,
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final state = widget.state;
    final onCancel = widget.onCancel;
    final onOpenFolder = widget.onOpenFolder;
    final onBack = widget.onBack;
    final name = state.inputPath == null ? '' : p.basename(state.inputPath!);
    final maxMb = state.activeMaxMb;
    final total = state.partProgress.length;
    final current = state.partProgress.indexWhere(
      (part) => part.stage == PartStage.writing,
    );
    final finished = state.partProgress
        .where((part) => part.stage == PartStage.done)
        .length;
    final shown = state.phase == SplitPhase.done
        ? total
        : (current == -1 ? finished : current + 1);
    final remaining = _remainingLabel(state.startedAt, state.progress);
    _revealWriting(current);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          state.phase == SplitPhase.done ? 'Done' : 'Splitting…',
          style: const TextStyle(
            color: _ink,
            fontSize: 32,
            fontWeight: FontWeight.w700,
            letterSpacing: -0.4,
          ),
        ),
        const SizedBox(height: 8),
        Text(
          maxMb == null ? name : '$name into parts of up to $maxMb MB',
          style: const TextStyle(color: _muted, fontSize: 15),
        ),
        const SizedBox(height: 22),
        Row(
          children: [
            Text(
              '$shown of $total parts',
              style: const TextStyle(
                color: _ink,
                fontWeight: FontWeight.w700,
                fontSize: 14,
              ),
            ),
            const Spacer(),
            Text(
              remaining == null
                  ? '${state.progress}%'
                  : '${state.progress}% · $remaining',
              style: const TextStyle(color: _muted, fontSize: 13),
            ),
          ],
        ),
        const SizedBox(height: 8),
        ClipRRect(
          borderRadius: BorderRadius.circular(99),
          child: LinearProgressIndicator(
            value: state.progress / 100,
            minHeight: 8,
            backgroundColor: const Color(0xFFE4E4E0),
            color: _accent,
          ),
        ),
        const SizedBox(height: 16),
        Container(
          constraints: const BoxConstraints(maxHeight: 320),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: _line),
          ),
          child: ListView.separated(
            controller: _scroll,
            shrinkWrap: true,
            itemCount: state.partProgress.length,
            separatorBuilder: (_, _) => const Divider(height: 1, color: _line),
            itemBuilder: (context, index) {
              return _PartRow(part: state.partProgress[index]);
            },
          ),
        ),
        const SizedBox(height: 20),
        Row(
          children: [
            if (onCancel != null)
              Expanded(
                child: OutlinedButton(
                  onPressed: onCancel,
                  style: _outlineStyle(),
                  child: const Text('Cancel'),
                ),
              ),
            if (onBack != null)
              Expanded(
                child: OutlinedButton(
                  onPressed: onBack,
                  style: _outlineStyle(),
                  child: const Text('Back'),
                ),
              ),
            if (onCancel != null || onBack != null) const SizedBox(width: 12),
            Expanded(
              child: OutlinedButton(
                onPressed: onOpenFolder,
                style: _outlineStyle(),
                child: const Text('Open folder'),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _PartRow extends StatelessWidget {
  const _PartRow({required this.part});

  final PartProgress part;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Row(
        children: [
          _PartMark(stage: part.stage),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              part.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: _ink, fontSize: 14),
            ),
          ),
          const SizedBox(width: 12),
          Text(
            _partTrailing(part),
            style: const TextStyle(color: _muted, fontSize: 13),
          ),
        ],
      ),
    );
  }
}

class _PartMark extends StatelessWidget {
  const _PartMark({required this.stage});

  final PartStage stage;

  @override
  Widget build(BuildContext context) {
    return switch (stage) {
      PartStage.done => const Icon(
        Icons.check_circle,
        color: _accent,
        size: 22,
      ),
      PartStage.writing => const SizedBox(
        width: 18,
        height: 18,
        child: CircularProgressIndicator(strokeWidth: 2, color: _accent),
      ),
      PartStage.waiting => const Icon(
        Icons.circle_outlined,
        color: Color(0xFFC8C8C4),
        size: 22,
      ),
    };
  }
}

class _DashedBorderPainter extends CustomPainter {
  const _DashedBorderPainter({required this.color});

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final path = Path()
      ..addRRect(
        RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(16)),
      );
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.4;
    for (final metric in path.computeMetrics()) {
      var distance = 0.0;
      while (distance < metric.length) {
        final end = distance + 6;
        canvas.drawPath(
          metric.extractPath(distance, end.clamp(0, metric.length)),
          paint,
        );
        distance = end + 5;
      }
    }
  }

  @override
  bool shouldRepaint(_DashedBorderPainter oldDelegate) {
    return oldDelegate.color != color;
  }
}

ButtonStyle _splitButtonStyle() {
  return FilledButton.styleFrom(
    backgroundColor: _ink,
    disabledBackgroundColor: const Color(0xFFE7E7E4),
    foregroundColor: Colors.white,
    disabledForegroundColor: const Color(0xFF9A9A96),
    textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
  );
}

OutlineInputBorder _fieldBorder(Color color) {
  return OutlineInputBorder(
    borderRadius: BorderRadius.circular(12),
    borderSide: BorderSide(color: color),
  );
}

ButtonStyle _outlineStyle() {
  return OutlinedButton.styleFrom(
    foregroundColor: _ink,
    minimumSize: const Size.fromHeight(48),
    side: const BorderSide(color: _line),
    backgroundColor: Colors.white,
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
  );
}

int _partCount(int sizeBytes, int maxMb) {
  final budget = maxMb * 1024 * 1024;
  final count = (sizeBytes / budget).ceil();
  return count < 1 ? 1 : count;
}

String _partsWord(int count) => count == 1 ? 'part' : 'parts';

String _helperText(SplitState state, int? maxMb, int? partCount) {
  const fallback =
      'Parts are cut at the next keyframe, so each can run slightly over.';
  final info = state.info;
  if (info == null || maxMb == null || partCount == null) {
    return fallback;
  }
  final duration = info.duration;
  if (duration == null) {
    return 'About $partCount ${_partsWord(partCount)}. Cuts land on keyframes, so a part can run slightly over.';
  }
  final each = Duration(milliseconds: duration.inMilliseconds ~/ partCount);
  return 'About $partCount ${_partsWord(partCount)} of roughly ${_roughDuration(each)} each. Cuts land on keyframes, so a part can run slightly over.';
}

String _fileMeta(VideoInfo info) {
  final pieces = <String>[_formatSize(info.sizeBytes)];
  final duration = info.duration;
  if (duration != null) {
    pieces.add(_clock(duration));
  }
  if (info.width != null && info.height != null) {
    pieces.add('${info.width}×${info.height}');
  }
  return pieces.join(' · ');
}

String _partTrailing(PartProgress part) {
  return switch (part.stage) {
    PartStage.done =>
      part.sizeBytes == null ? 'Done' : _formatSize(part.sizeBytes!),
    PartStage.writing => 'Writing…',
    PartStage.waiting => 'Waiting',
  };
}

String _formatSize(int bytes) {
  const gb = 1024 * 1024 * 1024;
  const mb = 1024 * 1024;
  if (bytes >= gb) {
    return '${(bytes / gb).toStringAsFixed(2)} GB';
  }
  return '${(bytes / mb).toStringAsFixed(1)} MB';
}

String _clock(Duration duration) {
  final hours = duration.inHours;
  final minutes = duration.inMinutes.remainder(60);
  final seconds = duration.inSeconds.remainder(60).toString().padLeft(2, '0');
  if (hours > 0) {
    return '$hours:${minutes.toString().padLeft(2, '0')}:$seconds';
  }
  return '${duration.inMinutes}:$seconds';
}

String _roughDuration(Duration duration) {
  final hours = duration.inHours;
  final minutes = duration.inMinutes.remainder(60);
  final seconds = duration.inSeconds.remainder(60);
  if (hours > 0) {
    return '$hours hr $minutes min';
  }
  if (minutes > 0) {
    return '$minutes min $seconds s';
  }
  return '$seconds s';
}

String? _remainingLabel(DateTime? startedAt, int progress) {
  if (startedAt == null || progress <= 0 || progress >= 100) {
    return progress >= 100 ? null : null;
  }
  final elapsed = DateTime.now().difference(startedAt);
  final remaining = elapsed * (100 - progress) ~/ progress;
  if (remaining.inSeconds < 5) {
    return 'almost done';
  }
  if (remaining.inMinutes < 1) {
    return 'about ${remaining.inSeconds} s left';
  }
  if (remaining.inHours < 1) {
    final minutes = remaining.inMinutes;
    final seconds = remaining.inSeconds.remainder(60);
    return 'about $minutes min $seconds s left';
  }
  return 'about ${remaining.inHours} hr ${remaining.inMinutes.remainder(60)} min left';
}

String _displayPath(String path) {
  final home = Platform.environment['HOME'];
  if (home != null && (path == home || path.startsWith('$home/'))) {
    return '~${path.substring(home.length)}';
  }
  return path;
}
