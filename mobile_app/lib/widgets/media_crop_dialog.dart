import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:ffmpeg_kit_flutter_full_gpl/ffmpeg_kit.dart';
import 'package:ffmpeg_kit_flutter_full_gpl/return_code.dart';
import 'package:path_provider/path_provider.dart';
import '../models/timeline_clip.dart';

/// Interactive InShot-style Crop Dialog for both Videos and Photos.
/// Uses the media's true aspect ratio (no letterbox bars) so the selected
/// crop rectangle matches the FFmpeg crop 1:1 pixel-for-pixel.
class MediaCropDialog extends StatefulWidget {
  final TimelineClip clip;

  const MediaCropDialog({super.key, required this.clip});

  @override
  State<MediaCropDialog> createState() => _MediaCropDialogState();
}

class _MediaCropDialogState extends State<MediaCropDialog> {
  late double _left;
  late double _top;
  late double _right;
  late double _bottom;
  String? _previewImagePath;
  double _mediaAspectRatio = 16 / 9;
  bool _loadingThumb = true;
  String _selectedPreset = 'Free';

  @override
  void initState() {
    super.initState();
    _left = widget.clip.cropRect.left.clamp(0.0, 0.85);
    _top = widget.clip.cropRect.top.clamp(0.0, 0.85);
    _right = widget.clip.cropRect.right.clamp(_left + 0.15, 1.0);
    _bottom = widget.clip.cropRect.bottom.clamp(_top + 0.15, 1.0);
    _loadPreviewFrame();
  }

  Future<void> _detectAspectRatio(String imgPath) async {
    try {
      final bytes = await File(imgPath).readAsBytes();
      final codec = await ui.instantiateImageCodec(bytes);
      final frame = await codec.getNextFrame();
      final w = frame.image.width.toDouble();
      final h = frame.image.height.toDouble();
      frame.image.dispose();
      codec.dispose();
      if (w > 0 && h > 0 && mounted) {
        setState(() {
          _mediaAspectRatio = (w / h).clamp(0.35, 3.0);
        });
      }
    } catch (_) {}
  }

  Future<void> _loadPreviewFrame() async {
    if (widget.clip.isImage) {
      await _detectAspectRatio(widget.clip.path);
      if (mounted) {
        setState(() {
          _previewImagePath = widget.clip.path;
          _loadingThumb = false;
        });
      }
      return;
    }

    try {
      final tempDir = await getTemporaryDirectory();
      final thumbPath = '${tempDir.path}/crop_thumb_${DateTime.now().millisecondsSinceEpoch}.jpg';
      final session = await FFmpegKit.executeWithArguments([
        '-y',
        '-ss', widget.clip.trimStartSec.toStringAsFixed(2),
        '-i', widget.clip.path,
        '-vframes', '1',
        '-q:v', '4',
        thumbPath,
      ]);
      final rc = await session.getReturnCode();
      if (ReturnCode.isSuccess(rc) && await File(thumbPath).exists()) {
        await _detectAspectRatio(thumbPath);
        if (mounted) setState(() => _previewImagePath = thumbPath);
      }
    } catch (_) {
    } finally {
      if (mounted) setState(() => _loadingThumb = false);
    }
  }

  void _applyPreset(String preset) {
    setState(() {
      _selectedPreset = preset;
      if (preset == 'Free' || preset == 'Reset') {
        _left = 0.0;
        _top = 0.0;
        _right = 1.0;
        _bottom = 1.0;
      } else if (preset == '16:9') {
        _left = 0.0;
        _right = 1.0;
        _top = 0.18;
        _bottom = 0.82;
      } else if (preset == '9:16') {
        _top = 0.0;
        _bottom = 1.0;
        _left = 0.25;
        _right = 0.75;
      } else if (preset == '1:1') {
        _left = 0.15;
        _right = 0.85;
        _top = 0.15;
        _bottom = 0.85;
      } else if (preset == '4:5') {
        _left = 0.12;
        _right = 0.88;
        _top = 0.05;
        _bottom = 0.95;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: const Color(0xFF141824),
      insetPadding: const EdgeInsets.all(14),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  const Icon(Icons.crop, color: Colors.amber, size: 20),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Crop ${widget.clip.isImage ? "Photo" : "Video"}',
                      style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 16),
                    ),
                  ),
                  TextButton(
                    onPressed: () => _applyPreset('Reset'),
                    child: const Text('Reset', style: TextStyle(color: Colors.white70)),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              // Exact aspect-ratio container (0 black bars -> 1:1 crop accuracy!)
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 260),
                child: _loadingThumb
                    ? const SizedBox(
                        height: 180,
                        child: Center(child: CircularProgressIndicator(color: Colors.amber)),
                      )
                    : AspectRatio(
                        aspectRatio: _mediaAspectRatio,
                        child: LayoutBuilder(
                          builder: (context, constraints) {
                            final w = constraints.maxWidth;
                            final h = constraints.maxHeight;
                            final boxLeft = _left * w;
                            final boxTop = _top * h;
                            final boxW = (_right - _left) * w;
                            final boxH = (_bottom - _top) * h;

                            return Stack(
                              fit: StackFit.expand,
                              children: [
                                if (_previewImagePath != null)
                                  Image.file(File(_previewImagePath!), fit: BoxFit.fill),
                                Positioned.fill(
                                  child: CustomPaint(
                                    painter: _CropOverlayPainter(
                                      Rect.fromLTWH(boxLeft, boxTop, boxW, boxH),
                                    ),
                                  ),
                                ),
                                Positioned(
                                  left: boxLeft,
                                  top: boxTop,
                                  width: boxW,
                                  height: boxH,
                                  child: GestureDetector(
                                    onPanUpdate: (details) {
                                      final dx = details.delta.dx / w;
                                      final dy = details.delta.dy / h;
                                      final cw = _right - _left;
                                      final ch = _bottom - _top;
                                      setState(() {
                                        _left = (_left + dx).clamp(0.0, 1.0 - cw);
                                        _right = _left + cw;
                                        _top = (_top + dy).clamp(0.0, 1.0 - ch);
                                        _bottom = _top + ch;
                                      });
                                    },
                                    child: Container(
                                      decoration: BoxDecoration(
                                        border: Border.all(color: Colors.amber, width: 2),
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            );
                          },
                        ),
                      ),
              ),
              const SizedBox(height: 10),
              _buildRangeRow('Left / Right', _left, _right, (vals) {
                setState(() {
                  _left = vals.start;
                  _right = vals.end;
                });
              }),
              _buildRangeRow('Top / Bottom', _top, _bottom, (vals) {
                setState(() {
                  _top = vals.start;
                  _bottom = vals.end;
                });
              }),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                children: ['Free', '16:9', '9:16', '1:1', '4:5'].map((p) {
                  final active = _selectedPreset == p;
                  return ChoiceChip(
                    label: Text(p, style: TextStyle(fontSize: 11, color: active ? Colors.black : Colors.white)),
                    selected: active,
                    selectedColor: Colors.amber,
                    backgroundColor: Colors.white12,
                    onSelected: (_) => _applyPreset(p),
                  );
                }).toList(),
              ),
              const SizedBox(height: 12),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('Cancel', style: TextStyle(color: Colors.white60)),
                  ),
                  const SizedBox(width: 8),
                  ElevatedButton.icon(
                    style: ElevatedButton.styleFrom(backgroundColor: Colors.amber, foregroundColor: Colors.black),
                    icon: const Icon(Icons.check, size: 18),
                    label: const Text('Apply Crop', style: TextStyle(fontWeight: FontWeight.bold)),
                    onPressed: () {
                      Navigator.pop(
                        context,
                        Rect.fromLTRB(_left, _top, _right, _bottom),
                      );
                    },
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildRangeRow(String label, double start, double end, ValueChanged<RangeValues> onChanged) {
    return Row(
      children: [
        SizedBox(
          width: 82,
          child: Text(label, style: const TextStyle(color: Colors.white70, fontSize: 11)),
        ),
        Expanded(
          child: RangeSlider(
            values: RangeValues(start, end.clamp(start + 0.15, 1.0)),
            min: 0.0,
            max: 1.0,
            activeColor: Colors.amber,
            inactiveColor: Colors.white24,
            onChanged: (v) {
              if (v.end - v.start >= 0.15) {
                onChanged(v);
              }
            },
          ),
        ),
      ],
    );
  }
}

class _CropOverlayPainter extends CustomPainter {
  final Rect cropRect;
  _CropOverlayPainter(this.cropRect);

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = Colors.black54;
    final outer = Path()..addRect(Rect.fromLTWH(0, 0, size.width, size.height));
    final inner = Path()..addRect(cropRect);
    final combined = Path.combine(PathOperation.difference, outer, inner);
    canvas.drawPath(combined, paint);
  }

  @override
  bool shouldRepaint(covariant _CropOverlayPainter oldDelegate) => oldDelegate.cropRect != cropRect;
}
