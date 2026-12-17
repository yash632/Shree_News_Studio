import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:ffmpeg_kit_flutter_full_gpl/ffmpeg_kit.dart';
import 'package:ffmpeg_kit_flutter_full_gpl/ffprobe_kit.dart';
import 'package:ffmpeg_kit_flutter_full_gpl/return_code.dart';
import 'package:ffmpeg_kit_flutter_full_gpl/ffmpeg_kit_config.dart';
import 'package:path_provider/path_provider.dart';
import '../models/broadcast_config.dart';
import '../models/timeline_clip.dart';
import 'overlay_renderer_service.dart';

class VideoEngineService {
  /// Extracts [count] sharp thumbnail frames across a clip for InShot-style Trim/Split filmstrips.
  static Future<List<String>> extractFilmstrip(
    String filePath, {
    double startSec = 0.0,
    double durationSec = 5.0,
    int count = 10,
  }) async {
    if (TimelineClip.isImagePath(filePath)) {
      return List.filled(count, filePath);
    }
    try {
      final tempDir = await getTemporaryDirectory();
      final key = '${filePath.hashCode}_${startSec.toStringAsFixed(1)}_${durationSec.toStringAsFixed(1)}_$count';
      final stripDir = Directory('${tempDir.path}/strip_hq_$key');
      if (await stripDir.exists()) {
        final existing = stripDir
            .listSync()
            .whereType<File>()
            .map((f) => f.path)
            .toList()
          ..sort();
        if (existing.isNotEmpty) return existing;
      } else {
        await stripDir.create(recursive: true);
      }

      final span = durationSec.clamp(0.5, 600.0);
      final fps = (count / span).clamp(0.05, 10.0);
      final outPattern = '${stripDir.path}/f_%02d.jpg';
      final session = await FFmpegKit.executeWithArguments([
        '-y',
        '-ss', startSec.toStringAsFixed(2),
        '-t', span.toStringAsFixed(2),
        '-i', filePath,
        '-vf', 'fps=${fps.toStringAsFixed(3)},scale=160:-2',
        '-vframes', '$count',
        '-q:v', '4',
        outPattern,
      ]);
      final rc = await session.getReturnCode();
      if (ReturnCode.isSuccess(rc)) {
        final files = stripDir
            .listSync()
            .whereType<File>()
            .map((f) => f.path)
            .toList()
          ..sort();
        return files;
      }
    } catch (_) {}
    return [];
  }

  /// Gets exact media duration in seconds via FFprobe.
  static Future<double> getDuration(String filePath) async {
    try {
      final session = await FFprobeKit.getMediaInformation(filePath);
      final info = session.getMediaInformation();
      if (info != null && info.getDuration() != null) {
        return double.tryParse(info.getDuration()!) ?? 0.0;
      }
    } catch (_) {}
    return 0.0;
  }

  /// Checks if media file contains at least one valid audio stream.
  static Future<bool> hasAudio(String filePath) async {
    try {
      final session = await FFprobeKit.getMediaInformation(filePath);
      final info = session.getMediaInformation();
      if (info != null && info.getStreams() != null) {
        for (final stream in info.getStreams()) {
          if (stream.getType() == "audio") {
            return true;
          }
        }
      }
    } catch (_) {}
    return false;
  }

  /// Escapes path strings for FFmpeg filtergraph (FreeType fontfile/textfile).
  static String _escapeFilterPath(String path) {
    return path.replaceAll('\\', '/').replaceAll("'", "'\\\\''").replaceAll(':', '\\:');
  }

  /// Encodes a command using hardware h264_mediacodec first, falling back to ultra-fast libx264.
  static Future<bool> _runWithHardwareFallback(List<String> baseArgs, String outputPath) async {
    final sw = Stopwatch()..start();
    final hwArgs = [
      ...baseArgs,
      '-c:v', 'h264_mediacodec',
      '-b:v', '2500k',
      '-r', '30',
      '-c:a', 'aac',
      '-b:a', '128k',
      outputPath,
    ];
    try {
      final hwSession = await FFmpegKit.executeWithArguments(hwArgs);
      final hwRc = await hwSession.getReturnCode();
      if (ReturnCode.isSuccess(hwRc) && await File(outputPath).exists() && await File(outputPath).length() > 1024) {
        debugPrint("VideoEngine: h264_mediacodec succeeded in ${sw.elapsedMilliseconds}ms");
        return true;
      }
      final hwLogs = await hwSession.getFailStackTrace() ?? await hwSession.getLogsAsString();
      debugPrint("VideoEngine: h264_mediacodec fallback (rc=$hwRc): $hwLogs");
    } catch (e) {
      debugPrint("VideoEngine: h264_mediacodec exception: $e");
    }

    final swArgs = [
      ...baseArgs,
      '-c:v', 'libx264',
      '-preset', 'ultrafast',
      '-tune', 'zerolatency',
      '-x264-params', 'ref=1:bframes=0:scenecut=0:rc-lookahead=0:aq-mode=0',
      '-threads', '4',
      '-crf', '27',
      '-pix_fmt', 'yuv420p',
      '-c:a', 'aac',
      '-b:a', '128k',
      outputPath,
    ];
    final swSession = await FFmpegKit.executeWithArguments(swArgs);
    final swRc = await swSession.getReturnCode();
    debugPrint("VideoEngine: libx264 finished rc=$swRc in ${sw.elapsedMilliseconds}ms");
    return ReturnCode.isSuccess(swRc) && await File(outputPath).exists();
  }

  /// Normalizes 2+ TimelineClips (videos + photos, with crop/trim/speed/freeze)
  /// sequentially one-by-one directly onto the broadcast background (ZERO black padding)
  /// and joins them via zero-RAM concat demuxer.
  static Future<String> _prepareMergedTimelineFootage({
    required List<TimelineClip> clips,
    required int targetW,
    required int targetH,
    required int vidX,
    required int vidY,
    required int vidW,
    required int vidH,
    required bool isFullScreen,
    String? bgFilePath,
    required double minTargetDuration,
    required Function(double progress, String status) onProgress,
    required List<File> tempFilesToCleanup,
  }) async {
    final tempDir = await getTemporaryDirectory();
    final batchId = DateTime.now().millisecondsSinceEpoch;
    final segmentPaths = <String>[];
    double totalNormalizedDur = 0.0;

    for (int i = 0; i < clips.length; i++) {
      final clip = clips[i];
      final pct = 0.08 + (0.24 * (i / clips.length));
      onProgress(pct, "Optimizing clip ${i + 1}/${clips.length} (${clip.isImage ? 'Photo' : 'Video'})...");

      final segPath = '${tempDir.path}/seg_${batchId}_$i.mp4';
      tempFilesToCleanup.add(File(segPath));

      final cropFilter = clip.hasCrop
          ? 'crop=iw*${clip.cropRect.width.toStringAsFixed(4)}:ih*${clip.cropRect.height.toStringAsFixed(4)}:iw*${clip.cropRect.left.toStringAsFixed(4)}:ih*${clip.cropRect.top.toStringAsFixed(4)},'
          : '';

      final segInputs = <String>['-y'];
      int nextIdx = 0;
      int? clipBgIdx;

      if (!isFullScreen && bgFilePath != null) {
        clipBgIdx = nextIdx++;
        segInputs.addAll(['-i', bgFilePath]);
      }

      if (clip.isImage) {
        final dur = clip.effectiveDurationSec.clamp(0.5, 60.0);
        final imgIdx = nextIdx++;
        segInputs.addAll(['-i', clip.path]);

        final chains = <String>[];
        if (isFullScreen) {
          chains.add(
            '[$imgIdx:v]${cropFilter}scale=$targetW:$targetH:force_original_aspect_ratio=increase,crop=$targetW:$targetH,setsar=1,loop=loop=-1:size=1:start=0,fps=30,trim=0:${dur.toStringAsFixed(2)},setpts=PTS-STARTPTS,format=yuv420p[vseg]',
          );
        } else {
          // Decode & scale photo + background ONCE, loop cached frame in RAM (ultra fast, zero black pad!)
          chains.add(
            '[$imgIdx:v]${cropFilter}scale=$vidW:$vidH:force_original_aspect_ratio=decrease:force_divisible_by=2,setsar=1,loop=loop=-1:size=1:start=0,fps=30,trim=0:${dur.toStringAsFixed(2)},setpts=PTS-STARTPTS[vclip]',
          );
          if (clipBgIdx != null) {
            chains.add(
              '[$clipBgIdx:v]scale=$targetW:$targetH:force_original_aspect_ratio=increase,crop=$targetW:$targetH,setsar=1,loop=loop=-1:size=1:start=0,fps=30[vbg_c]',
            );
          } else {
            chains.add('color=c=#800101:s=${targetW}x$targetH:r=30:d=${dur.toStringAsFixed(2)}[vbg_c]');
          }
          chains.add(
            '[vbg_c][vclip]overlay=x=\'($vidX + ($vidW - w)/2)\':y=\'($vidY + ($vidH - h)/2)\':shortest=1,format=yuv420p[vseg]',
          );
        }

        final audIdx = nextIdx++;
        segInputs.addAll(['-f', 'lavfi', '-i', 'anullsrc=channel_layout=stereo:sample_rate=44100']);
        chains.add('[$audIdx:a]atrim=0:${dur.toStringAsFixed(2)},aformat=sample_rates=44100:channel_layouts=stereo[aseg]');

        final ok = await _runWithHardwareFallback([
          ...segInputs,
          '-filter_complex', chains.join(';'),
          '-map', '[vseg]',
          '-map', '[aseg]',
        ], segPath);

        if (!ok) {
          throw Exception("Failed to process photo ${clip.fileName}");
        }
        segmentPaths.add(segPath);
        totalNormalizedDur += dur;
      } else {
        final clipHasAudio = await hasAudio(clip.path);
        final srcSpan = clip.activeSourceSpanSec;
        final spd = clip.speed.clamp(0.5, 2.0);
        final freeze = clip.freezeDurationSec.clamp(0.0, 30.0);
        final vidIdx = nextIdx++;

        segInputs.addAll([
          '-ss', clip.trimStartSec.toStringAsFixed(2),
          '-t', srcSpan.toStringAsFixed(2),
          '-i', clip.path,
        ]);

        final vParts = <String>[];
        if (cropFilter.isNotEmpty) {
          vParts.add(cropFilter.substring(0, cropFilter.length - 1));
        }
        if ((spd - 1.0).abs() > 0.02) {
          vParts.add('setpts=${(1.0 / spd).toStringAsFixed(4)}*PTS');
        }
        if (isFullScreen) {
          vParts.add('scale=$targetW:$targetH:force_original_aspect_ratio=increase');
          vParts.add('crop=$targetW:$targetH');
        } else {
          vParts.add('scale=$vidW:$vidH:force_original_aspect_ratio=decrease:force_divisible_by=2');
        }
        vParts.add('fps=30');
        vParts.add('setsar=1');
        if (freeze > 0.05) {
          vParts.add('tpad=stop_mode=clone:stop_duration=${freeze.toStringAsFixed(2)}');
        }

        final chains = <String>[];
        if (isFullScreen) {
          chains.add('[$vidIdx:v]${vParts.join(',')},format=yuv420p[vseg]');
        } else {
          chains.add('[$vidIdx:v]${vParts.join(',')}[vclip]');
          if (clipBgIdx != null) {
            chains.add(
              '[$clipBgIdx:v]scale=$targetW:$targetH:force_original_aspect_ratio=increase,crop=$targetW:$targetH,setsar=1,loop=loop=-1:size=1:start=0,fps=30[vbg_c]',
            );
          } else {
            chains.add('color=c=#800101:s=${targetW}x$targetH:r=30:d=${clip.effectiveDurationSec.toStringAsFixed(2)}[vbg_c]');
          }
          chains.add(
            '[vbg_c][vclip]overlay=x=\'($vidX + ($vidW - w)/2)\':y=\'($vidY + ($vidH - h)/2)\':shortest=1,format=yuv420p[vseg]',
          );
        }

        if (clipHasAudio && clip.volume > 0.01) {
          final aParts = <String>[];
          if ((spd - 1.0).abs() > 0.02) {
            aParts.add('atempo=${spd.toStringAsFixed(2)}');
          }
          if ((clip.volume - 1.0).abs() > 0.02) {
            aParts.add('volume=${clip.volume.toStringAsFixed(2)}');
          }
          aParts.add('aformat=sample_rates=44100:channel_layouts=stereo');
          if (freeze > 0.05) {
            aParts.add('apad=pad_dur=${freeze.toStringAsFixed(2)}');
          }
          chains.add('[$vidIdx:a]${aParts.join(',')}[aseg]');
        } else {
          final segDur = clip.effectiveDurationSec;
          final audIdx = nextIdx++;
          segInputs.addAll(['-f', 'lavfi', '-i', 'anullsrc=channel_layout=stereo:sample_rate=44100']);
          chains.add('[$audIdx:a]atrim=0:${segDur.toStringAsFixed(2)},aformat=sample_rates=44100:channel_layouts=stereo[aseg]');
        }

        final ok = await _runWithHardwareFallback([
          ...segInputs,
          '-filter_complex', chains.join(';'),
          '-map', '[vseg]',
          '-map', '[aseg]',
        ], segPath);

        if (!ok) {
          throw Exception("Failed to process video clip ${clip.fileName}");
        }
        segmentPaths.add(segPath);
        totalNormalizedDur += clip.effectiveDurationSec;
      }
    }

    int loopsNeeded = 1;
    if (totalNormalizedDur > 0.2 && totalNormalizedDur < minTargetDuration) {
      loopsNeeded = (minTargetDuration / totalNormalizedDur).ceil().clamp(1, 12);
    }

    final concatListFile = File('${tempDir.path}/concat_$batchId.txt');
    tempFilesToCleanup.add(concatListFile);
    final sb = StringBuffer();
    for (int l = 0; l < loopsNeeded; l++) {
      for (final sp in segmentPaths) {
        final escaped = sp.replaceAll("'", "'\\''");
        sb.writeln("file '$escaped'");
      }
    }
    await concatListFile.writeAsString(sb.toString());

    final mergedPath = '${tempDir.path}/merged_$batchId.mp4';
    tempFilesToCleanup.add(File(mergedPath));

    onProgress(0.34, "Joining ${clips.length} clips seamlessly...");
    final concatSession = await FFmpegKit.executeWithArguments([
      '-y',
      '-f', 'concat',
      '-safe', '0',
      '-i', concatListFile.path,
      '-c', 'copy',
      mergedPath,
    ]);
    final rc = await concatSession.getReturnCode();
    if (!ReturnCode.isSuccess(rc) || !await File(mergedPath).exists()) {
      throw Exception("Failed to concatenate normalized clips.");
    }
    return mergedPath;
  }

  /// Renders broadcast-grade news video with hardware acceleration on mobile.
  static Future<String> renderVideo({
    required String videoPath,
    List<String>? videoPaths,
    List<TimelineClip>? timelineClips,
    double mainOffsetX = 0.0,
    double mainOffsetY = 0.0,
    String? pipVideoPath,
    double pipX = 0.68,
    double pipY = 0.20,
    double pipW = 0.28,
    double pipH = 0.28,
    String? audioPath,
    required String overlayPath,
    required BroadcastConfig config,
    String? outroAudioPath,
    String? introVideoPath,
    String? outroVideoPath,
    required Function(double progress, String status) onProgress,
  }) async {
    onProgress(0.05, "Analyzing media streams...");

    final tempFilesToCleanup = <File>[];

    final isVertical = config.aspectRatio == "9:16";
    final targetW = isVertical ? 720 : 1280;
    final targetH = isVertical ? 1280 : 720;

    final hasMainAudio = audioPath != null && audioPath.isNotEmpty && File(audioPath).existsSync();
    final audioDur = hasMainAudio ? await getDuration(audioPath!) : 0.0;
    final outroDur = (outroAudioPath != null && File(outroAudioPath).existsSync()) ? await getDuration(outroAudioPath) : 0.0;
    final double groundDur = config.groundClipDuration;

    // Determine if we should use the sequential zero-OOM timeline pre-processor
    final List<TimelineClip> effectiveClips = (timelineClips != null && timelineClips.isNotEmpty)
        ? timelineClips
        : (videoPaths != null && videoPaths.isNotEmpty
            ? videoPaths
                .asMap()
                .entries
                .map((e) => TimelineClip(
                      id: 'legacy_${e.key}',
                      path: e.value,
                      isImage: TimelineClip.isImagePath(e.value),
                      sourceDurationSec: 4.0,
                    ))
                .toList()
            : [
                TimelineClip(
                  id: 'single_0',
                  path: videoPath,
                  isImage: TimelineClip.isImagePath(videoPath),
                  sourceDurationSec: 4.0,
                )
              ]);

    // Populate actual video durations for any clip that still has default placeholder
    double rawTimelineDur = 0.0;
    for (final c in effectiveClips) {
      if (!c.isImage && c.sourceDurationSec <= 0.1) {
        final d = await getDuration(c.path);
        c.sourceDurationSec = d > 0 ? d : 4.0;
        if (c.trimEndSec <= 0.1) c.trimEndSec = c.sourceDurationSec;
      }
      rawTimelineDur += c.effectiveDurationSec;
    }

    double targetDuration;
    if (hasMainAudio) {
      if (config.audioMixMode == "intro_then_ground_outro") {
        targetDuration = audioDur + groundDur + outroDur;
      } else if (config.audioMixMode == "intro_then_ground") {
        targetDuration = audioDur + groundDur;
      } else {
        targetDuration = audioDur > 0 ? audioDur : (rawTimelineDur > 0 ? rawTimelineDur : 15.0);
      }
    } else {
      targetDuration = rawTimelineDur > 0 ? rawTimelineDur : 15.0;
    }

    // Calculate target frame box once so Stage 1 (multi-clip) & Stage 3 (single-clip) match 100%
    final bool isFullScreen = config.frameScale >= 250.0;
    int vidX = 0, vidY = 0, vidW = targetW, vidH = targetH;
    if (!isFullScreen) {
      if (!isVertical) {
        final scaleX = targetW / 1920.0;
        final scaleY = targetH / 1080.0;
        final layout = OverlayRendererService.calculateFrameLayout(config);
        vidX = (layout.x * scaleX).round();
        vidW = math.max(2, (layout.w * scaleX).round() ~/ 2 * 2);
        vidY = (layout.y * scaleY).round();
        vidH = math.max(2, (layout.h * scaleY).round() ~/ 2 * 2);
      } else {
        final scaleY = targetH / 1672.0;
        final topBound = config.enableTopBar ? (340.0 * scaleY) : (20.0 * scaleY);
        final bottomBound = (config.enableTicker ? 1150.0 : 1372.0) * scaleY;
        vidX = 0;
        vidW = targetW;
        vidY = topBound.round();
        vidH = math.max(100.0, bottomBound - topBound).round();
      }
      vidX += (mainOffsetX.clamp(-0.5, 0.5) * targetW).round();
      vidY += (mainOffsetY.clamp(-0.5, 0.5) * targetH).round();
    }

    // Extract background image asset once
    File? bgFile;
    if (!isFullScreen) {
      try {
        final bgAsset = isVertical
            ? 'assets/web/waves.png'
            : 'assets/web/Glossy Red News Waves.png';
        final byteData = await rootBundle.load(bgAsset);
        final tempDir = await getTemporaryDirectory();
        bgFile = File('${tempDir.path}/${isVertical ? "waves_bg.png" : "glossy_waves_bg.png"}');
        await bgFile.writeAsBytes(
          byteData.buffer.asUint8List(byteData.offsetInBytes, byteData.lengthInBytes),
          flush: true,
        );
        if (!await bgFile.exists()) bgFile = null;
      } catch (e) {
        debugPrint("Could not load background image asset: $e");
        bgFile = null;
      }
    }

    // Only pre-normalize sequentially when we have 2+ clips (or single trimmed clip shorter than audio)!
    // Normal single clip (even with crop/trim/speed/freeze/photo) runs in ONE single pass -> 2x faster & zero black box!
    final singleFirst = effectiveClips.first;
    final bool singleHasTrim = !singleFirst.isImage &&
        (singleFirst.trimStartSec > 0.05 || (singleFirst.sourceDurationSec - singleFirst.trimEndSec).abs() > 0.1);
    final bool alreadyFramedInStage1 = effectiveClips.length > 1 ||
        (singleHasTrim && singleFirst.effectiveDurationSec + 0.2 < targetDuration);
    String activeFootagePath = effectiveClips.first.path;
    if (alreadyFramedInStage1) {
      activeFootagePath = await _prepareMergedTimelineFootage(
        clips: effectiveClips,
        targetW: targetW,
        targetH: targetH,
        vidX: vidX,
        vidY: vidY,
        vidW: vidW,
        vidH: vidH,
        isFullScreen: isFullScreen,
        bgFilePath: bgFile?.path,
        minTargetDuration: targetDuration,
        onProgress: onProgress,
        tempFilesToCleanup: tempFilesToCleanup,
      );
    }

    final singleClip = effectiveClips.first;
    final double videoDur = alreadyFramedInStage1
        ? await getDuration(activeFootagePath)
        : singleClip.effectiveDurationSec;
    final bool videoHasAudio = alreadyFramedInStage1
        ? await hasAudio(activeFootagePath)
        : (!singleClip.isImage && await hasAudio(singleClip.path) && singleClip.volume > 0.01);

    if (!hasMainAudio && videoDur > 0) {
      targetDuration = videoDur;
    }

    onProgress(0.38, "Configuring hardware-accelerated video pipeline...");

    final appDir = await getApplicationDocumentsDirectory();
    final timestamp = DateTime.now().millisecondsSinceEpoch;
    final outputPath = '${appDir.path}/shree_news_broadcast_$timestamp.mp4';

    // Prepare inputs
    final inputArgs = <String>[];
    int nextInputIdx = 0;

    if (alreadyFramedInStage1) {
      if (videoDur > 0 && videoDur < targetDuration) {
        inputArgs.addAll(['-stream_loop', '-1']);
      }
      inputArgs.addAll(['-i', activeFootagePath]);
      nextInputIdx = 1;
    } else if (singleClip.isImage) {
      // Decode photo ONCE, repeat in RAM with loop filter (ultra fast)
      inputArgs.addAll(['-i', singleClip.path]);
      nextInputIdx = 1;
    } else {
      final hasTrim = singleClip.trimStartSec > 0.05 ||
          (singleClip.sourceDurationSec - singleClip.trimEndSec).abs() > 0.1;
      if (hasTrim) {
        inputArgs.addAll([
          '-ss', singleClip.trimStartSec.toStringAsFixed(2),
          '-t', singleClip.activeSourceSpanSec.toStringAsFixed(2),
        ]);
      } else if (videoDur > 0 && videoDur < targetDuration) {
        inputArgs.addAll(['-stream_loop', '-1']);
      }
      inputArgs.addAll(['-i', singleClip.path]);
      nextInputIdx = 1;
    }

    int? pipInIdx;
    bool pipIsImage = false;
    if (pipVideoPath != null && pipVideoPath.isNotEmpty && File(pipVideoPath).existsSync()) {
      pipIsImage = TimelineClip.isImagePath(pipVideoPath);
      if (pipIsImage) {
        inputArgs.addAll(['-i', pipVideoPath]);
      } else {
        inputArgs.addAll(['-stream_loop', '-1', '-i', pipVideoPath]);
      }
      pipInIdx = nextInputIdx++;
    }

    int? mainAudioInIdx;
    if (hasMainAudio) {
      mainAudioInIdx = nextInputIdx++;
      inputArgs.addAll(['-i', audioPath!]);
    }

    // Optional Outro Speech Audio
    int? outroInIdx;
    if (hasMainAudio &&
        config.audioMixMode == "intro_then_ground_outro" &&
        outroAudioPath != null &&
        await File(outroAudioPath).exists()) {
      outroInIdx = nextInputIdx++;
      inputArgs.addAll(['-i', outroAudioPath]);
    }

    // Intro Stinger (TV Channel Logo Opener)
    int? introStingerInIdx;
    double introStingerDur = 0.0;
    bool introHasAudio = false;
    final hasIntroStinger = introVideoPath != null && introVideoPath.isNotEmpty && File(introVideoPath).existsSync();
    if (hasIntroStinger) {
      introStingerInIdx = nextInputIdx++;
      inputArgs.addAll(['-i', introVideoPath]);
      introStingerDur = await getDuration(introVideoPath);
      introHasAudio = await hasAudio(introVideoPath);
    }

    // Outro Stinger (TV Channel Logo Closer)
    int? outroStingerInIdx;
    double outroStingerDur = 0.0;
    bool outroHasAudio = false;
    final hasOutroStinger = outroVideoPath != null && outroVideoPath.isNotEmpty && File(outroVideoPath).existsSync();
    if (hasOutroStinger) {
      outroStingerInIdx = nextInputIdx++;
      inputArgs.addAll(['-i', outroVideoPath]);
      outroStingerDur = await getDuration(outroVideoPath);
      outroHasAudio = await hasAudio(outroVideoPath);
    }

    final hasStingers = hasIntroStinger || hasOutroStinger;
    final totalOutputDuration = targetDuration + (hasIntroStinger ? introStingerDur : 0.0) + (hasOutroStinger ? outroStingerDur : 0.0);

    int groundVidInIdx = 0;
    int outroVidInIdx = 0;

    // Dedicated inputs for restart footage
    if (hasMainAudio && config.audioMixMode == "intro_then_ground" && config.restartFootage) {
      groundVidInIdx = nextInputIdx++;
      if (videoDur > 0 && videoDur < targetDuration) {
        inputArgs.addAll(['-stream_loop', '-1']);
      }
      inputArgs.addAll(['-i', activeFootagePath]);
    } else if (hasMainAudio && config.audioMixMode == "intro_then_ground_outro") {
      if (config.restartFootage) {
        groundVidInIdx = nextInputIdx++;
        if (videoDur > 0 && videoDur < targetDuration) {
          inputArgs.addAll(['-stream_loop', '-1']);
        }
        inputArgs.addAll(['-i', activeFootagePath]);
      }
      if (config.restartOutroFootage) {
        outroVidInIdx = nextInputIdx++;
        if (videoDur > 0 && videoDur < targetDuration) {
          inputArgs.addAll(['-stream_loop', '-1']);
        }
        inputArgs.addAll(['-i', activeFootagePath]);
      }
    }

    // Background image input (ONLY needed in Stage 3 if not already framed in Stage 1)
    int? bgInIdx;
    if (!alreadyFramedInStage1 && !isFullScreen && bgFile != null) {
      bgInIdx = nextInputIdx++;
      // NO -loop 1 here! We decode & scale once and loop cached frame in RAM -> 10x faster!
      inputArgs.addAll(['-i', bgFile.path]);
    }

    // Input: Web UI Overlay PNG (Graphics Plate)
    final overlayInIdx = nextInputIdx++;
    inputArgs.addAll(['-i', overlayPath]);

    // Build unified linear filter graph
    final filterChains = <String>[];
    String baseVideo;

    if (alreadyFramedInStage1) {
      baseVideo = "[0:v]";
    } else if (singleClip.isImage) {
      final cropFilter = singleClip.hasCrop
          ? 'crop=iw*${singleClip.cropRect.width.toStringAsFixed(4)}:ih*${singleClip.cropRect.height.toStringAsFixed(4)}:iw*${singleClip.cropRect.left.toStringAsFixed(4)}:ih*${singleClip.cropRect.top.toStringAsFixed(4)},'
          : '';
      filterChains.add(
        "[0:v]${cropFilter}scale=$vidW:$vidH:force_original_aspect_ratio=decrease:force_divisible_by=2,setsar=1,loop=loop=-1:size=1:start=0,fps=30,trim=0:${targetDuration.toStringAsFixed(2)},setpts=PTS-STARTPTS[v_single]",
      );
      baseVideo = "[v_single]";
    } else {
      String srcStream = "[0:v]";
      if (hasMainAudio && config.audioMixMode == "intro_then_ground_outro" && config.restartFootage && config.restartOutroFootage) {
        filterChains.add(
          "[0:v]trim=0:${audioDur.toStringAsFixed(2)},setpts=PTS-STARTPTS[v1_cut];"
          "[$groundVidInIdx:v]trim=0:${groundDur.toStringAsFixed(2)},setpts=PTS-STARTPTS[v2_cut];"
          "[$outroVidInIdx:v]trim=0:${outroDur.toStringAsFixed(2)},setpts=PTS-STARTPTS[v3_cut];"
          "[v1_cut][v2_cut][v3_cut]concat=n=3:v=1:a=0[v_seq]",
        );
        srcStream = "[v_seq]";
      } else if (hasMainAudio && config.audioMixMode == "intro_then_ground" && config.restartFootage) {
        filterChains.add(
          "[0:v]trim=0:${audioDur.toStringAsFixed(2)},setpts=PTS-STARTPTS[v1_cut];"
          "[$groundVidInIdx:v]trim=0:${groundDur.toStringAsFixed(2)},setpts=PTS-STARTPTS[v2_cut];"
          "[v1_cut][v2_cut]concat=n=2:v=1:a=0[v_seq]",
        );
        srcStream = "[v_seq]";
      }

      // Apply single-clip Crop / Speed / Freeze directly in 1 pass (0 intermediate file!)
      final vOps = <String>[];
      if (singleClip.hasCrop) {
        vOps.add(
          'crop=iw*${singleClip.cropRect.width.toStringAsFixed(4)}:ih*${singleClip.cropRect.height.toStringAsFixed(4)}:iw*${singleClip.cropRect.left.toStringAsFixed(4)}:ih*${singleClip.cropRect.top.toStringAsFixed(4)}',
        );
      }
      if ((singleClip.speed - 1.0).abs() > 0.02) {
        vOps.add('setpts=${(1.0 / singleClip.speed.clamp(0.5, 2.0)).toStringAsFixed(4)}*PTS');
      }
      if (singleClip.freezeDurationSec > 0.05) {
        vOps.add('tpad=stop_mode=clone:stop_duration=${singleClip.freezeDurationSec.toStringAsFixed(2)}');
      }
      if (vOps.isNotEmpty) {
        filterChains.add("$srcStream${vOps.join(',')}[v_single_ops]");
        baseVideo = "[v_single_ops]";
      } else {
        baseVideo = srcStream;
      }
    }

    // Framing logic: if alreadyFramedInStage1, [0:v] already has exact red waves background!
    if (alreadyFramedInStage1) {
      filterChains.add("$baseVideo setsar=1[vbase_raw]");
    } else if (isFullScreen) {
      filterChains.add(
        "$baseVideo scale=$targetW:$targetH:force_original_aspect_ratio=increase,"
        "crop=$targetW:$targetH,fps=30,setsar=1[vbase_raw]",
      );
    } else {
      if (bgInIdx != null) {
        // Decode & scale background PNG ONCE, then loop cached frame in RAM -> 10x faster!
        filterChains.add(
          "[$bgInIdx:v]scale=$targetW:$targetH:force_original_aspect_ratio=increase,crop=$targetW:$targetH,setsar=1,loop=loop=-1:size=1:start=0,fps=30[vbg]",
        );
      } else {
        filterChains.add("color=c=#800101:s=${targetW}x${targetH}:r=30:d=${targetDuration.toStringAsFixed(2)}[vbg]");
      }
      if (singleClip.isImage) {
        filterChains.add("[vbg]$baseVideo overlay=x='($vidX + ($vidW - w)/2)':y='($vidY + ($vidH - h)/2)':shortest=1[vbase_raw]");
      } else {
        filterChains.add(
          "$baseVideo scale=$vidW:$vidH:force_original_aspect_ratio=decrease:force_divisible_by=2,fps=30,setsar=1[vpip]",
        );
        filterChains.add("[vbg][vpip]overlay=x='($vidX + ($vidW - w)/2)':y='($vidY + ($vidH - h)/2)':shortest=1[vbase_raw]");
      }
    }

    // Optional PiP / Layer overlay on full canvas (can be placed beside or over main video)
    if (pipInIdx != null) {
      final pW = (targetW * pipW.clamp(0.10, 0.85)).round() ~/ 2 * 2;
      final pH = (targetH * pipH.clamp(0.10, 0.85)).round() ~/ 2 * 2;
      final cx = pipX.clamp(0.0, 0.90);
      final cy = pipY.clamp(0.0, 0.90);
      if (pipIsImage) {
        filterChains.add(
          "[$pipInIdx:v]scale=$pW:$pH:force_original_aspect_ratio=decrease:force_divisible_by=2,setsar=1,loop=loop=-1:size=1:start=0,fps=30[vpip_layer];"
          "[vbase_raw][vpip_layer]overlay=x='W*${cx.toStringAsFixed(3)}':y='H*${cy.toStringAsFixed(3)}':shortest=1[vbase]",
        );
      } else {
        filterChains.add(
          "[$pipInIdx:v]scale=$pW:$pH:force_original_aspect_ratio=decrease:force_divisible_by=2,fps=30,setsar=1[vpip_layer];"
          "[vbase_raw][vpip_layer]overlay=x='W*${cx.toStringAsFixed(3)}':y='H*${cy.toStringAsFixed(3)}':shortest=1[vbase]",
        );
      }
    } else {
      filterChains.add("[vbase_raw]null[vbase]");
    }

    // Overlay Graphics Plate onto video base (repeatlast=1 repeats 1-frame PNG at zero CPU cost)
    filterChains.add("[vbase][$overlayInIdx:v]overlay=0:0:repeatlast=1[v_news_plate]");

    // Setup Animated Scrolling Ticker & Optional Long Sub-Headline Scroll via FreeType drawtext
    File? tempTickerTextFile;
    File? tempSubTextFile;
    String currentPlate = "[v_news_plate]";

    final needsSubScroll = OverlayRendererService.shouldScrollSubHeadline(config);
    if (config.enableTicker || needsSubScroll) {
      try {
        final fontByteData = await rootBundle.load('assets/web/fonts/Hind-Bold.ttf');
        final tempDir = await getTemporaryDirectory();
        final fontFile = File('${tempDir.path}/Hind-Bold.ttf');
        if (!fontFile.existsSync()) {
          await fontFile.writeAsBytes(
            fontByteData.buffer.asUint8List(fontByteData.offsetInBytes, fontByteData.lengthInBytes),
            flush: true,
          );
        }
        final escapedFont = _escapeFilterPath(fontFile.path);

        if (needsSubScroll) {
          final subText = "${config.subHeadline.trim()}          ";
          tempSubTextFile = File('${tempDir.path}/sub_content.txt');
          await tempSubTextFile.writeAsString(subText, encoding: utf8);
          final escapedSubTxt = _escapeFilterPath(tempSubTextFile.path);

          int subBoxW, subBoxH, subBoxX, subBoxY, subFs, subSpd;
          if (!isVertical) {
            final scaleX = targetW / 1920.0;
            final scaleY = targetH / 1080.0;
            final brkTop = config.enableTicker ? 768.0 : 900.0;
            subBoxX = (545.0 * scaleX).round();
            subBoxY = ((brkTop + 110.0) * scaleY).round();
            subBoxW = math.max(100, ((1315.0 * scaleX).round() ~/ 2) * 2);
            subBoxH = math.max(20, ((70.0 * scaleY).round() ~/ 2) * 2);
            subFs = math.max(16, (34 * scaleY).round());
            subSpd = math.max(55, (165 * scaleX).round());
          } else {
            final scaleX = targetW / 941.0;
            final scaleY = targetH / 1672.0;
            final brkTop = config.enableTicker ? 1150.0 : 1372.0;
            subBoxX = (32.0 * scaleX).round();
            subBoxY = ((brkTop + 206.0) * scaleY).round();
            subBoxW = math.max(100, ((877.0 * scaleX).round() ~/ 2) * 2);
            subBoxH = math.max(20, ((91.0 * scaleY).round() ~/ 2) * 2);
            subFs = math.max(16, (32 * scaleY).round());
            subSpd = math.max(55, (165 * scaleX).round());
          }

          filterChains.add("color=s=${subBoxW}x${subBoxH}:c=black@0.0,format=rgba[sbox]");
          filterChains.add(
            "[sbox]drawtext=fontfile='$escapedFont':textfile='$escapedSubTxt':"
            "fontcolor=#141414:fontsize=$subFs:y=(h-text_h)/2-1:"
            "x='w-mod(t*$subSpd\\,w+text_w)'[stext]"
          );
          filterChains.add("$currentPlate[stext]overlay=x=$subBoxX:y=$subBoxY[v_after_sub]");
          currentPlate = "[v_after_sub]";
        }

        if (config.enableTicker) {
          final rawTicker = config.tickerText.trim().isNotEmpty
              ? config.tickerText.trim()
              : "श्री NEWS Twenty Four by Seven | देश और दुनिया की हर बड़ी खबर | सबसे पहले और सबसे सटीक";
          final paddedTicker = "$rawTicker              ";
          tempTickerTextFile = File('${tempDir.path}/ticker_content.txt');
          await tempTickerTextFile.writeAsString(paddedTicker, encoding: utf8);

          final escapedTxt = _escapeFilterPath(tempTickerTextFile.path);

          int tickerBoxW, tickerBoxH, tickerBoxX, tickerBoxY, fontSize, speed;
          if (!isVertical) {
            final scaleX = targetW / 1920.0;
            final scaleY = targetH / 1080.0;
            final tLeft = config.enableDateTime ? 695.0 * scaleX : 288.0 * scaleX;
            final tWidth = targetW - tLeft;
            final tY = 966.0 * scaleY;
            final tH = 92.0 * scaleY;

            tickerBoxW = math.max(100, ((tWidth.round() ~/ 2) * 2));
            tickerBoxH = math.max(20, ((tH.round() ~/ 2) * 2));
            tickerBoxX = tLeft.round();
            tickerBoxY = tY.round();
            fontSize = math.max(16, (30 * scaleY).round());
            speed = math.max(60, (190 * scaleX).round());
          } else {
            final scaleX = targetW / 941.0;
            final scaleY = targetH / 1672.0;
            final tLeft = (config.enableDateTime ? 436.0 : 215.0) * scaleX;
            final tWidth = (941.0 - (config.enableDateTime ? 436.0 : 215.0) - 15.0) * scaleX;
            final tY = 1536.0 * scaleY;
            final tH = 92.0 * scaleY;

            tickerBoxW = math.max(100, ((tWidth.round() ~/ 2) * 2));
            tickerBoxH = math.max(20, ((tH.round() ~/ 2) * 2));
            tickerBoxX = tLeft.round();
            tickerBoxY = tY.round();
            fontSize = math.max(16, (26 * scaleY).round());
            speed = math.max(60, (190 * scaleX).round());
          }

          filterChains.add("color=s=${tickerBoxW}x${tickerBoxH}:c=black@0.0,format=rgba[tbox]");
          filterChains.add(
            "[tbox]drawtext=fontfile='$escapedFont':textfile='$escapedTxt':"
            "fontcolor=white:fontsize=$fontSize:y=(h-text_h)/2-2:"
            "x='w-mod(t*$speed\\,w+text_w)'[ttext]"
          );
          filterChains.add("$currentPlate[ttext]overlay=x=$tickerBoxX:y=$tickerBoxY[v_after_ticker]");
          currentPlate = "[v_after_ticker]";
        }
      } catch (e) {
        debugPrint("Ticker/SubHeadline drawtext setup error: $e");
      }
    }

    filterChains.add("$currentPlate fps=30,setpts=PTS-STARTPTS,setsar=1[v_news_body]");

    // Audio filter graph setup
    final introVol = config.muteDuringAnchor ? 0.0 : config.footageVolume;
    String? footageAudioTag;
    if (videoHasAudio) {
      if (!alreadyFramedInStage1 && (singleClip.speed - 1.0).abs() > 0.02) {
        filterChains.add("[0:a]atempo=${singleClip.speed.clamp(0.5, 2.0).toStringAsFixed(2)},volume=${singleClip.volume.toStringAsFixed(2)}[a_single_spd]");
        footageAudioTag = "[a_single_spd]";
      } else if (!alreadyFramedInStage1 && (singleClip.volume - 1.0).abs() > 0.02) {
        filterChains.add("[0:a]volume=${singleClip.volume.toStringAsFixed(2)}[a_single_vol]");
        footageAudioTag = "[a_single_vol]";
      } else {
        footageAudioTag = "[0:a]";
      }
    }

    if (!hasMainAudio) {
      // No voiceover script: play footage sound directly (or silence if video has no audio)
      if (footageAudioTag != null) {
        filterChains.add("$footageAudioTag aformat=sample_rates=44100:channel_layouts=stereo,asetpts=PTS-STARTPTS[a_news_body]");
      } else {
        filterChains.add("anullsrc=channel_layout=stereo:sample_rate=44100:d=${targetDuration.toStringAsFixed(2)},asetpts=PTS-STARTPTS[a_news_body]");
      }
    } else if (footageAudioTag == null || config.audioMixMode == "voiceover_only") {
      // Voiceover only or silent footage
      if (config.audioMixMode == "intro_then_ground_outro" && outroInIdx != null) {
        filterChains.add(
          "[$mainAudioInIdx:a]aformat=sample_rates=44100:channel_layouts=stereo,apad=whole_dur=${(audioDur + groundDur).toStringAsFixed(2)}[a_in_pad];"
          "[$outroInIdx:a]aformat=sample_rates=44100:channel_layouts=stereo[a_out_norm];"
          "[a_in_pad][a_out_norm]concat=n=2:v=0:a=1,aformat=sample_rates=44100:channel_layouts=stereo,asetpts=PTS-STARTPTS[a_news_body]",
        );
      } else if (config.audioMixMode == "intro_then_ground") {
        filterChains.add(
          "[$mainAudioInIdx:a]aformat=sample_rates=44100:channel_layouts=stereo,apad=whole_dur=${targetDuration.toStringAsFixed(2)},asetpts=PTS-STARTPTS[a_news_body]",
        );
      } else {
        filterChains.add("[$mainAudioInIdx:a]aformat=sample_rates=44100:channel_layouts=stereo,asetpts=PTS-STARTPTS[a_news_body]");
      }
    } else {
      // Both voiceover and footage audio available
      if (config.audioMixMode == "intro_then_ground_outro" && outroInIdx != null) {
        filterChains.add(
          "$footageAudioTag volume='if(between(t,${audioDur.toStringAsFixed(2)},${(audioDur + groundDur).toStringAsFixed(2)}),1.0,${introVol.toStringAsFixed(2)})':eval=frame[footage_stream];"
          "[$mainAudioInIdx:a]aformat=sample_rates=44100:channel_layouts=stereo,apad=whole_dur=${(audioDur + groundDur).toStringAsFixed(2)}[a_in_pad];"
          "[$outroInIdx:a]aformat=sample_rates=44100:channel_layouts=stereo[a_out_norm];"
          "[a_in_pad][a_out_norm]concat=n=2:v=0:a=1[voice_stream];"
          "[voice_stream][footage_stream]amix=inputs=2:duration=longest:dropout_transition=0:normalize=0,aformat=sample_rates=44100:channel_layouts=stereo,asetpts=PTS-STARTPTS[a_news_body]",
        );
      } else if (config.audioMixMode == "intro_then_ground") {
        filterChains.add(
          "$footageAudioTag volume='if(lt(t,${audioDur.toStringAsFixed(2)}),${introVol.toStringAsFixed(2)},1.0)':eval=frame[a_seq];"
          "[$mainAudioInIdx:a]aformat=sample_rates=44100:channel_layouts=stereo,apad=whole_dur=${targetDuration.toStringAsFixed(2)}[a_pad];"
          "[a_pad][a_seq]amix=inputs=2:duration=longest:dropout_transition=0:normalize=0,aformat=sample_rates=44100:channel_layouts=stereo,asetpts=PTS-STARTPTS[a_news_body]",
        );
      } else {
        // Mode 1: voiceover_ambient
        filterChains.add(
          "$footageAudioTag volume=${config.footageVolume.toStringAsFixed(2)}[vga];"
          "[$mainAudioInIdx:a]volume=1.0[vca];"
          "[vca][vga]amix=inputs=2:duration=first:dropout_transition=2:normalize=0,aformat=sample_rates=44100:channel_layouts=stereo,asetpts=PTS-STARTPTS[a_news_body]",
        );
      }
    }

    // Connect TV Channel Stinger Videos (Intro & Outro Full Screen)
    if (hasStingers) {
      if (hasIntroStinger) {
        filterChains.add("[$introStingerInIdx:v]scale=$targetW:$targetH:force_original_aspect_ratio=increase,crop=$targetW:$targetH,fps=30,setpts=PTS-STARTPTS,setsar=1[v_intro_stinger]");
        if (introHasAudio) {
          filterChains.add("[$introStingerInIdx:a]aformat=sample_rates=44100:channel_layouts=stereo,asetpts=PTS-STARTPTS[a_intro_stinger]");
        } else {
          filterChains.add("aevalsrc=0:d=${introStingerDur.toStringAsFixed(2)}:s=44100,asetpts=PTS-STARTPTS[a_intro_stinger]");
        }
      }

      if (hasOutroStinger) {
        filterChains.add("[$outroStingerInIdx:v]scale=$targetW:$targetH:force_original_aspect_ratio=increase,crop=$targetW:$targetH,fps=30,setpts=PTS-STARTPTS,setsar=1[v_outro_stinger]");
        if (outroHasAudio) {
          filterChains.add("[$outroStingerInIdx:a]aformat=sample_rates=44100:channel_layouts=stereo,asetpts=PTS-STARTPTS[a_outro_stinger]");
        } else {
          filterChains.add("aevalsrc=0:d=${outroStingerDur.toStringAsFixed(2)}:s=44100,asetpts=PTS-STARTPTS[a_outro_stinger]");
        }
      }

      if (hasIntroStinger && hasOutroStinger) {
        filterChains.add("[v_intro_stinger][a_intro_stinger][v_news_body][a_news_body][v_outro_stinger][a_outro_stinger]concat=n=3:v=1:a=1[vc][aout];[vc]format=yuv420p[vout]");
      } else if (hasIntroStinger) {
        filterChains.add("[v_intro_stinger][a_intro_stinger][v_news_body][a_news_body]concat=n=2:v=1:a=1[vc][aout];[vc]format=yuv420p[vout]");
      } else if (hasOutroStinger) {
        filterChains.add("[v_news_body][a_news_body][v_outro_stinger][a_outro_stinger]concat=n=2:v=1:a=1[vc][aout];[vc]format=yuv420p[vout]");
      }
    } else {
      filterChains.add("[v_news_body]format=yuv420p[vout]");
      filterChains.add("[a_news_body]anull[aout]");
    }

    final fullFilterComplex = filterChains.join(';');

    final baseRenderArgs = [
      "-y",
      ...inputArgs,
      "-filter_complex", fullFilterComplex,
      "-map", "[vout]",
      "-map", "[aout]",
      "-t", totalOutputDuration.toStringAsFixed(2),
      "-movflags", "+faststart",
    ];

    onProgress(0.45, "Rendering TV broadcast video with hardware acceleration...");

    FFmpegKitConfig.enableStatisticsCallback((stats) {
      final timeMs = stats.getTime();
      if (timeMs > 0 && totalOutputDuration > 0) {
        final currentSec = timeMs / 1000.0;
        final p = 0.45 + ((currentSec / totalOutputDuration) * 0.52).clamp(0.0, 0.52);
        onProgress(p, "Rendering video: ${(p * 100).toInt()}%...");
      }
    });

    try {
      final ok = await _runWithHardwareFallback(baseRenderArgs, outputPath);
      if (ok && await File(outputPath).exists()) {
        onProgress(1.0, "Broadcast video ready!");
        return outputPath;
      } else {
        throw Exception("FFmpeg Rendering Failed on both hardware and software encoders.");
      }
    } finally {
      if (tempTickerTextFile != null && tempTickerTextFile.existsSync()) {
        try {
          tempTickerTextFile.deleteSync();
        } catch (_) {}
      }
      if (tempSubTextFile != null && tempSubTextFile.existsSync()) {
        try {
          tempSubTextFile.deleteSync();
        } catch (_) {}
      }
      for (final f in tempFilesToCleanup) {
        try {
          if (f.existsSync()) f.deleteSync();
        } catch (_) {}
      }
    }
  }
}
