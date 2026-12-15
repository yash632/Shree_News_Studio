import 'dart:ui';

/// Represents a single video or photo clip on the InShot-style timeline.
class TimelineClip {
  final String id;
  final String path;
  final bool isImage;
  double sourceDurationSec;
  double trimStartSec;
  double trimEndSec;
  double speed; // 0.5x to 2.0x (video only)
  double volume; // 0.0 to 1.0 (video only)
  Rect cropRect; // Normalized (0..1) crop rectangle: left, top, width, height
  double freezeDurationSec; // Optional freeze-frame hold at the end of clip
  bool kenBurns; // Gentle zoom/pan motion for photos

  TimelineClip({
    required this.id,
    required this.path,
    required this.isImage,
    required this.sourceDurationSec,
    double? trimStartSec,
    double? trimEndSec,
    this.speed = 1.0,
    this.volume = 1.0,
    this.cropRect = const Rect.fromLTWH(0.0, 0.0, 1.0, 1.0),
    this.freezeDurationSec = 0.0,
    this.kenBurns = true,
  })  : trimStartSec = trimStartSec ?? 0.0,
        trimEndSec = trimEndSec ?? sourceDurationSec;

  static bool isImagePath(String path) {
    final lower = path.toLowerCase();
    return lower.endsWith('.jpg') ||
        lower.endsWith('.jpeg') ||
        lower.endsWith('.png') ||
        lower.endsWith('.webp') ||
        lower.endsWith('.bmp') ||
        lower.endsWith('.heic');
  }

  bool get hasCrop =>
      cropRect.left > 0.005 ||
      cropRect.top > 0.005 ||
      cropRect.width < 0.995 ||
      cropRect.height < 0.995;

  double get activeSourceSpanSec =>
      (trimEndSec - trimStartSec).clamp(0.2, sourceDurationSec);

  double get playbackDurationSec => isImage
      ? (trimEndSec - trimStartSec).clamp(0.5, 60.0)
      : (activeSourceSpanSec / speed.clamp(0.25, 4.0));

  double get effectiveDurationSec => playbackDurationSec + freezeDurationSec;

  String get fileName {
    final normalized = path.replaceAll('\\', '/');
    final idx = normalized.lastIndexOf('/');
    return idx >= 0 ? normalized.substring(idx + 1) : normalized;
  }

  TimelineClip copyWith({
    String? id,
    String? path,
    bool? isImage,
    double? sourceDurationSec,
    double? trimStartSec,
    double? trimEndSec,
    double? speed,
    double? volume,
    Rect? cropRect,
    double? freezeDurationSec,
    bool? kenBurns,
  }) {
    return TimelineClip(
      id: id ?? this.id,
      path: path ?? this.path,
      isImage: isImage ?? this.isImage,
      sourceDurationSec: sourceDurationSec ?? this.sourceDurationSec,
      trimStartSec: trimStartSec ?? this.trimStartSec,
      trimEndSec: trimEndSec ?? this.trimEndSec,
      speed: speed ?? this.speed,
      volume: volume ?? this.volume,
      cropRect: cropRect ?? this.cropRect,
      freezeDurationSec: freezeDurationSec ?? this.freezeDurationSec,
      kenBurns: kenBurns ?? this.kenBurns,
    );
  }

  /// Splits this clip into two consecutive clips at [offsetPlaybackSec]
  /// (measured in playback seconds from the start of this clip).
  List<TimelineClip> splitAt(double offsetPlaybackSec) {
    final clamped = offsetPlaybackSec.clamp(0.25, playbackDurationSec - 0.25);
    if (playbackDurationSec <= 0.5) return [this];

    if (isImage) {
      final firstDur = clamped;
      final secondDur = (playbackDurationSec - clamped).clamp(0.5, 60.0);
      return [
        copyWith(
          id: '${id}_a',
          trimStartSec: 0.0,
          trimEndSec: firstDur,
          freezeDurationSec: 0.0,
        ),
        copyWith(
          id: '${id}_b',
          trimStartSec: 0.0,
          trimEndSec: secondDur,
        ),
      ];
    }

    final splitSourceSec = (trimStartSec + clamped * speed).clamp(
      trimStartSec + 0.1,
      trimEndSec - 0.1,
    );
    return [
      copyWith(
        id: '${id}_a',
        trimEndSec: splitSourceSec,
        freezeDurationSec: 0.0,
      ),
      copyWith(
        id: '${id}_b',
        trimStartSec: splitSourceSec,
      ),
    ];
  }
}
