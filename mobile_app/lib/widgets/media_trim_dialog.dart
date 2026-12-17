import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:video_player/video_player.dart';
import '../models/timeline_clip.dart';
import '../services/video_engine_service.dart';

class MediaTrimResult {
  final double trimStart;
  final double trimEnd;
  final double speed;
  final double volume;
  MediaTrimResult({
    required this.trimStart,
    required this.trimEnd,
    required this.speed,
    required this.volume,
  });
}

/// Visual InShot-style Trim / Speed / Volume dialog with live zero-jerk video preview,
/// crisp Filmstrip, Left/Right vertical trim handles, AND a moving vertical playhead line.
class MediaTrimDialog extends StatefulWidget {
  final TimelineClip clip;
  const MediaTrimDialog({super.key, required this.clip});

  @override
  State<MediaTrimDialog> createState() => _MediaTrimDialogState();
}

class _MediaTrimDialogState extends State<MediaTrimDialog> {
  VideoPlayerController? _controller;
  late double _start;
  late double _end;
  late double _cursorSec;
  late double _speed;
  late double _volume;
  List<String> _filmstripFrames = [];
  bool _isPlaying = false;
  Timer? _previewTimer;

  // Zero-jerk throttled seek queue
  bool _isSeeking = false;
  Duration? _pendingSeek;

  @override
  void initState() {
    super.initState();
    _start = widget.clip.trimStartSec;
    _end = widget.clip.trimEndSec;
    _cursorSec = _start;
    _speed = widget.clip.speed;
    _volume = widget.clip.volume;

    if (!widget.clip.isImage) {
      _controller = VideoPlayerController.file(File(widget.clip.path))
        ..initialize().then((_) {
          if (mounted) {
            _throttledSeek(Duration(milliseconds: (_start * 1000).round()));
            setState(() {});
          }
        });
      VideoEngineService.extractFilmstrip(
        widget.clip.path,
        startSec: 0.0,
        durationSec: math.max(1.0, widget.clip.sourceDurationSec),
        count: 10,
      ).then((frames) {
        if (mounted && frames.isNotEmpty) {
          setState(() => _filmstripFrames = frames);
        }
      });
    } else {
      _filmstripFrames = List.filled(6, widget.clip.path);
    }
  }

  void _throttledSeek(Duration target) {
    final c = _controller;
    if (c == null || !c.value.isInitialized) return;
    _pendingSeek = target;
    if (_isSeeking) return;
    _drainSeekQueue(c);
  }

  Future<void> _drainSeekQueue(VideoPlayerController c) async {
    _isSeeking = true;
    while (_pendingSeek != null && mounted) {
      final next = _pendingSeek!;
      _pendingSeek = null;
      try {
        await c.seekTo(next);
      } catch (_) {}
    }
    _isSeeking = false;
  }

  @override
  void dispose() {
    _previewTimer?.cancel();
    _controller?.dispose();
    super.dispose();
  }

  Future<void> _togglePlay() async {
    final c = _controller;
    if (c == null || !c.value.isInitialized) return;
    if (_isPlaying) {
      _previewTimer?.cancel();
      await c.pause();
      if (mounted) setState(() => _isPlaying = false);
      return;
    }

    await c.setPlaybackSpeed(_speed.clamp(0.5, 2.0));
    await c.setVolume(_volume.clamp(0.0, 1.0));
    final startFrom = (_cursorSec >= _start && _cursorSec < _end - 0.1) ? _cursorSec : _start;
    await c.seekTo(Duration(milliseconds: (startFrom * 1000).round()));
    await c.play();
    setState(() => _isPlaying = true);

    _previewTimer?.cancel();
    _previewTimer = Timer.periodic(const Duration(milliseconds: 60), (t) {
      if (!mounted || !_isPlaying) {
        t.cancel();
        return;
      }
      final posSec = c.value.position.inMilliseconds / 1000.0;
      if (posSec >= _end) {
        c.seekTo(Duration(milliseconds: (_start * 1000).round()));
        setState(() => _cursorSec = _start);
      } else {
        setState(() => _cursorSec = posSec.clamp(_start, _end));
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final maxDur = math.max(0.5, widget.clip.sourceDurationSec);
    return Dialog(
      backgroundColor: const Color(0xFF111827),
      insetPadding: const EdgeInsets.all(14),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(Icons.tune, color: Colors.amber, size: 18),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      widget.clip.isImage ? 'Photo Duration' : 'Trim & Speed (${widget.clip.fileName})',
                      style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 14),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (!widget.clip.isImage)
                    IconButton(
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                      icon: Icon(
                        _isPlaying ? Icons.pause_circle_filled : Icons.play_circle_filled,
                        color: Colors.amber,
                        size: 28,
                      ),
                      onPressed: _togglePlay,
                    ),
                ],
              ),
              const SizedBox(height: 8),
              AspectRatio(
                aspectRatio: 16 / 9,
                child: Container(
                  decoration: BoxDecoration(
                    color: const Color(0xFF0A0F1D),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: widget.clip.isImage
                      ? Image.file(File(widget.clip.path), fit: BoxFit.contain)
                      : (_controller != null && _controller!.value.isInitialized
                          ? Center(
                              child: AspectRatio(
                                aspectRatio: _controller!.value.aspectRatio > 0
                                    ? _controller!.value.aspectRatio
                                    : (16 / 9),
                                child: VideoPlayer(_controller!),
                              ),
                            )
                          : const Center(child: CircularProgressIndicator(color: Colors.amber))),
                ),
              ),
              const SizedBox(height: 12),
              if (widget.clip.isImage) ...[
                Text('Photo Duration: ${_end.toStringAsFixed(1)}s',
                    style: const TextStyle(color: Colors.white70, fontSize: 12)),
                Slider(
                  value: _end.clamp(1.0, 15.0),
                  min: 1.0,
                  max: 15.0,
                  divisions: 28,
                  activeColor: Colors.amber,
                  onChanged: (v) => setState(() {
                    _start = 0.0;
                    _end = v;
                  }),
                ),
              ] else ...[
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      'Start: ${_start.toStringAsFixed(1)}s  •  Frame: ${_cursorSec.toStringAsFixed(1)}s  •  End: ${_end.toStringAsFixed(1)}s',
                      style: const TextStyle(color: Colors.amber, fontSize: 10, fontWeight: FontWeight.bold),
                    ),
                    Text(
                      'Keep ${(_end - _start).toStringAsFixed(1)}s',
                      style: const TextStyle(color: Colors.greenAccent, fontSize: 10, fontWeight: FontWeight.bold),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                // InShot Dual-Handle Filmstrip Trimmer + Moving Vertical Playhead Line
                LayoutBuilder(
                  builder: (context, c) {
                    const double handleW = 14.0;
                    final double totalW = c.maxWidth;
                    final double trackW = math.max(40.0, totalW - handleW * 2);
                    final double startFrac = (_start / maxDur).clamp(0.0, 1.0);
                    final double endFrac = (_end / maxDur).clamp(0.0, 1.0);
                    final double cursorFrac = (_cursorSec / maxDur).clamp(0.0, 1.0);
                    final double leftPx = startFrac * trackW;
                    final double rightPx = handleW + endFrac * trackW;
                    final double cursorPx = handleW + cursorFrac * trackW;

                    void scrubInside(double localX) {
                      _previewTimer?.cancel();
                      _controller?.pause();
                      _isPlaying = false;
                      final frac = ((localX - handleW) / trackW).clamp(0.0, 1.0);
                      final target = (frac * maxDur).clamp(_start, _end);
                      setState(() => _cursorSec = target);
                      _throttledSeek(Duration(milliseconds: (target * 1000).round()));
                    }

                    return SizedBox(
                      height: 58,
                      child: Stack(
                        children: [
                          // Sharp Filmstrip Frame Tiles (tap/drag inside moves vertical white line!)
                          Positioned(
                            left: handleW,
                            right: handleW,
                            top: 5,
                            bottom: 5,
                            child: GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTapDown: (d) => scrubInside(d.localPosition.dx + handleW),
                              onHorizontalDragUpdate: (d) => scrubInside(d.localPosition.dx + handleW),
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(4),
                                child: Container(
                                  color: const Color(0xFF0A0F1D),
                                  child: _filmstripFrames.isNotEmpty
                                      ? Row(
                                          crossAxisAlignment: CrossAxisAlignment.stretch,
                                          children: _filmstripFrames
                                              .map((p) => Expanded(
                                                    child: Container(
                                                      decoration: const BoxDecoration(
                                                        border: Border(
                                                          right: BorderSide(color: Colors.black54, width: 0.8),
                                                        ),
                                                      ),
                                                      child: Image.file(File(p), fit: BoxFit.cover),
                                                    ),
                                                  ))
                                              .toList(),
                                        )
                                      : const Center(
                                          child: Text('Loading frames...',
                                              style: TextStyle(color: Colors.white38, fontSize: 10)),
                                        ),
                                ),
                              ),
                            ),
                          ),
                          // Dimmed Trimmed-Out Left Region
                          if (leftPx > 0)
                            Positioned(
                              left: handleW,
                              width: leftPx,
                              top: 5,
                              bottom: 5,
                              child: IgnorePointer(child: Container(color: Colors.black54)),
                            ),
                          // Dimmed Trimmed-Out Right Region
                          if (totalW - handleW - rightPx > 0)
                            Positioned(
                              left: rightPx,
                              right: handleW,
                              top: 5,
                              bottom: 5,
                              child: IgnorePointer(child: Container(color: Colors.black54)),
                            ),
                          // Active Kept Region Top/Bottom Amber Border
                          Positioned(
                            left: handleW + leftPx,
                            width: math.max(10.0, rightPx - (handleW + leftPx)),
                            top: 5,
                            bottom: 5,
                            child: IgnorePointer(
                              child: Container(
                                decoration: const BoxDecoration(
                                  border: Border.symmetric(
                                    horizontal: BorderSide(color: Colors.amber, width: 2.5),
                                  ),
                                ),
                              ),
                            ),
                          ),
                          // Moving Vertical Playhead Line (shows exact trim/preview frame position!)
                          Positioned(
                            left: (cursorPx - 1.5).clamp(handleW, totalW - handleW - 3.0),
                            top: 0,
                            bottom: 0,
                            child: IgnorePointer(
                              child: Container(
                                width: 3,
                                decoration: BoxDecoration(
                                  color: Colors.white,
                                  borderRadius: BorderRadius.circular(2),
                                  boxShadow: const [BoxShadow(color: Colors.cyanAccent, blurRadius: 5)],
                                ),
                              ),
                            ),
                          ),
                          // Left Vertical Handle (Start Trim)
                          Positioned(
                            left: leftPx,
                            top: 3,
                            bottom: 3,
                            width: handleW + 8,
                            child: GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onHorizontalDragUpdate: (d) {
                                _previewTimer?.cancel();
                                _controller?.pause();
                                _isPlaying = false;
                                final deltaSec = (d.delta.dx / trackW) * maxDur;
                                final newStart = (_start + deltaSec).clamp(0.0, _end - 0.3);
                                setState(() {
                                  _start = newStart;
                                  _cursorSec = newStart;
                                });
                                _throttledSeek(Duration(milliseconds: (_start * 1000).round()));
                              },
                              child: Align(
                                alignment: Alignment.centerLeft,
                                child: Container(
                                  width: handleW,
                                  decoration: const BoxDecoration(
                                    color: Colors.amber,
                                    borderRadius: BorderRadius.horizontal(left: Radius.circular(6)),
                                  ),
                                  child: Center(
                                    child: Container(width: 2, height: 22, color: Colors.black87),
                                  ),
                                ),
                              ),
                            ),
                          ),
                          // Right Vertical Handle (End Trim)
                          Positioned(
                            left: rightPx - 8,
                            top: 3,
                            bottom: 3,
                            width: handleW + 8,
                            child: GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onHorizontalDragUpdate: (d) {
                                _previewTimer?.cancel();
                                _controller?.pause();
                                _isPlaying = false;
                                final deltaSec = (d.delta.dx / trackW) * maxDur;
                                final newEnd = (_end + deltaSec).clamp(_start + 0.3, maxDur);
                                setState(() {
                                  _end = newEnd;
                                  _cursorSec = newEnd;
                                });
                                _throttledSeek(Duration(milliseconds: (_end * 1000).round()));
                              },
                              child: Align(
                                alignment: Alignment.centerRight,
                                child: Container(
                                  width: handleW,
                                  decoration: const BoxDecoration(
                                    color: Colors.amber,
                                    borderRadius: BorderRadius.horizontal(right: Radius.circular(6)),
                                  ),
                                  child: Center(
                                    child: Container(width: 2, height: 22, color: Colors.black87),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Text('Speed: ${_speed.toStringAsFixed(2)}x', style: const TextStyle(color: Colors.white70, fontSize: 11)),
                    Expanded(
                      child: Slider(
                        value: _speed.clamp(0.5, 2.0),
                        min: 0.5,
                        max: 2.0,
                        divisions: 15,
                        activeColor: Colors.blueAccent,
                        onChanged: (v) => setState(() => _speed = v),
                      ),
                    ),
                  ],
                ),
                Row(
                  children: [
                    Text('Vol: ${(_volume * 100).round()}%', style: const TextStyle(color: Colors.white70, fontSize: 11)),
                    Expanded(
                      child: Slider(
                        value: _volume.clamp(0.0, 1.0),
                        min: 0.0,
                        max: 1.0,
                        divisions: 10,
                        activeColor: Colors.greenAccent,
                        onChanged: (v) => setState(() => _volume = v),
                      ),
                    ),
                  ],
                ),
              ],
              const SizedBox(height: 8),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('Cancel', style: TextStyle(color: Colors.white60)),
                  ),
                  const SizedBox(width: 8),
                  ElevatedButton(
                    style: ElevatedButton.styleFrom(backgroundColor: Colors.amber, foregroundColor: Colors.black),
                    onPressed: () => Navigator.pop(
                      context,
                      MediaTrimResult(trimStart: _start, trimEnd: _end, speed: _speed, volume: _volume),
                    ),
                    child: const Text('Apply', style: TextStyle(fontWeight: FontWeight.bold)),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
