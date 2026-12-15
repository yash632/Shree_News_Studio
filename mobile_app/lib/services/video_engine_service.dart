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

  /// Encodes a command using hardware h264_mediacodec first, falling back to libx264 ultrafast.
  static Future<bool> _runWithHardwareFallback(List<String> baseArgs, String outputPath) async {
    final hwArgs = [
      ...baseArgs,
      '-c:v', 'h264_mediacodec',
      '-b:v', '4M',
      '-pix_fmt', 'yuv420p',
      '-c:a', 'aac',
      '-b:a', '128k',
      outputPath,
    ];
    try {
      final hwSession = await FFmpegKit.executeWithArguments(hwArgs);
      final hwRc = await hwSession.getReturnCode();
      if (ReturnCode.isSuccess(hwRc) && await File(outputPath).exists() && await File(outputPath).length() > 1024) {
        return true;
      }
    } catch (_) {}

    final swArgs = [
      ...baseArgs,
      '-c:v', 'libx264',
      '-preset', 'ultrafast',
      '-threads', '4',
      '-crf', '23',
      '-pix_fmt', 'yuv420p',
      '-c:a', 'aac',
      '-b:a', '128k',
      outputPath,
    ];
    final swSession = await FFmpegKit.executeWithArguments(swArgs);
    final swRc = await swSession.getReturnCode();
    return ReturnCode.isSuccess(swRc) && await File(outputPath).exists();
  }

  /// Normalizes a list of TimelineClips (videos + photos, with crop/trim/speed/freeze)
  /// sequentially one-by-one and joins them via zero-RAM concat demuxer.
  static Future<String> _prepareMergedTimelineFootage({
    required List<TimelineClip> clips,
    required int targetW,
    required int targetH,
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

      if (clip.isImage) {
        final dur = clip.effectiveDurationSec.clamp(0.5, 60.0);
        // Fast hardware-friendly image-to-video segment (avoids slow 2x zoompan CPU bottleneck)
        final vFilter =
            '${cropFilter}scale=$targetW:$targetH:force_original_aspect_ratio=increase,crop=$targetW:$targetH,fps=30,setsar=1';

        final ok = await _runWithHardwareFallback([
          '-y',
          '-framerate', '30',
          '-loop', '1',
          '-i', clip.path,
          '-f', 'lavfi',
          '-i', 'anullsrc=channel_layout=stereo:sample_rate=44100',
          '-t', dur.toStringAsFixed(2),
          '-vf', vFilter,
          '-shortest',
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

        final vParts = <String>[];
        if (cropFilter.isNotEmpty) {
          vParts.add(cropFilter.substring(0, cropFilter.length - 1));
        }
        if ((spd - 1.0).abs() > 0.02) {
          vParts.add('setpts=${(1.0 / spd).toStringAsFixed(4)}*PTS');
        }
        vParts.add('scale=$targetW:$targetH:force_original_aspect_ratio=increase');
        vParts.add('crop=$targetW:$targetH');
        vParts.add('fps=30');
        vParts.add('setsar=1');
        if (freeze > 0.05) {
          vParts.add('tpad=stop_mode=clone:stop_duration=${freeze.toStringAsFixed(2)}');
        }

        final vChain = '[0:v]${vParts.join(',')}[vseg]';
        String aChain;
        final extraInputs = <String>[];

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
          aChain = '[0:a]${aParts.join(',')}[aseg]';
        } else {
          final segDur = clip.effectiveDurationSec;
          extraInputs.addAll(['-f', 'lavfi', '-i', 'anullsrc=channel_layout=stereo:sample_rate=44100']);
          aChain = '[1:a]atrim=0:${segDur.toStringAsFixed(2)},aformat=sample_rates=44100:channel_layouts=stereo[aseg]';
        }

        final ok = await _runWithHardwareFallback([
          '-y',
          '-ss', clip.trimStartSec.toStringAsFixed(2),
          '-t', srcSpan.toStringAsFixed(2),
          '-i', clip.path,
          ...extraInputs,
          '-filter_complex', '$vChain;$aChain',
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

    // Build zero-RAM concat list (repeat sequence if shorter than targetDuration)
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
    String? pipVideoPath,
    double pipX = 0.68,
    double pipY = 0.06,
    double pipScale = 0.28,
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

    final needsTimelinePreprocess = effectiveClips.length > 1 ||
        effectiveClips.any((c) =>
            c.isImage ||
            c.hasCrop ||
            c.trimStartSec > 0.05 ||
            (c.sourceDurationSec - c.trimEndSec).abs() > 0.1 ||
            (c.speed - 1.0).abs() > 0.02 ||
            c.freezeDurationSec > 0.05);

    String activeFootagePath = videoPath;
    if (needsTimelinePreprocess) {
      activeFootagePath = await _prepareMergedTimelineFootage(
        clips: effectiveClips,
        targetW: targetW,
        targetH: targetH,
        minTargetDuration: targetDuration,
        onProgress: onProgress,
        tempFilesToCleanup: tempFilesToCleanup,
      );
    }

    final videoDur = await getDuration(activeFootagePath);
    final videoHasAudio = await hasAudio(activeFootagePath);

    if (!hasMainAudio && videoDur > 0) {
      targetDuration = videoDur;
    }

    onProgress(0.38, "Configuring hardware-accelerated video pipeline...");

    final appDir = await getApplicationDocumentsDirectory();
    final timestamp = DateTime.now().millisecondsSinceEpoch;
    final outputPath = '${appDir.path}/shree_news_broadcast_$timestamp.mp4';

    // Prepare inputs (always single normalized footage stream -> zero OOM!)
    final inputArgs = <String>[];
    int nextInputIdx = 0;

    if (videoDur > 0 && videoDur < targetDuration) {
      inputArgs.addAll(['-stream_loop', '-1']);
    }
    inputArgs.addAll(['-i', activeFootagePath]);
    nextInputIdx = 1;

    int? pipInIdx;
    bool pipIsImage = false;
    if (pipVideoPath != null && pipVideoPath.isNotEmpty && File(pipVideoPath).existsSync()) {
      pipIsImage = TimelineClip.isImagePath(pipVideoPath);
      if (pipIsImage) {
        inputArgs.addAll(['-loop', '1', '-i', pipVideoPath]);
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

    // Dedicated inputs for restart footage (using single activeFootagePath)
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

    // Extract background image asset for framed video layout
    int? bgInIdx;
    if (config.frameScale < 250.0) {
      try {
        final bgAsset = isVertical
            ? 'assets/web/waves.png'
            : 'assets/web/Glossy Red News Waves.png';
        final byteData = await rootBundle.load(bgAsset);
        final tempDir = await getTemporaryDirectory();
        final bgFile = File('${tempDir.path}/${isVertical ? "waves_bg.png" : "glossy_waves_bg.png"}');
        await bgFile.writeAsBytes(
          byteData.buffer.asUint8List(byteData.offsetInBytes, byteData.lengthInBytes),
          flush: true,
        );
        if (await bgFile.exists()) {
          bgInIdx = nextInputIdx++;
          inputArgs.addAll(['-framerate', '30', '-loop', '1', '-i', bgFile.path]);
        }
      } catch (e) {
        debugPrint("Could not load background image asset: $e");
      }
    }

    // Input: Web UI Overlay PNG (Graphics Plate)
    final overlayInIdx = nextInputIdx++;
    inputArgs.addAll(['-i', overlayPath]);

    // Build unified linear filter graph (single footage stream -> zero OOM)
    final filterChains = <String>[];
    String baseVideo;

    if (hasMainAudio && config.audioMixMode == "intro_then_ground_outro") {
      if (config.restartFootage && config.restartOutroFootage) {
        filterChains.add(
          "[0:v]trim=0:${audioDur.toStringAsFixed(2)},setpts=PTS-STARTPTS[v1_cut];"
          "[$groundVidInIdx:v]trim=0:${groundDur.toStringAsFixed(2)},setpts=PTS-STARTPTS[v2_cut];"
          "[$outroVidInIdx:v]trim=0:${outroDur.toStringAsFixed(2)},setpts=PTS-STARTPTS[v3_cut];"
          "[v1_cut][v2_cut][v3_cut]concat=n=3:v=1:a=0[v_seq]",
        );
        baseVideo = "[v_seq]";
      } else {
        baseVideo = "[0:v]";
      }
    } else if (hasMainAudio && config.audioMixMode == "intro_then_ground" && config.restartFootage) {
      filterChains.add(
        "[0:v]trim=0:${audioDur.toStringAsFixed(2)},setpts=PTS-STARTPTS[v1_cut];"
        "[$groundVidInIdx:v]trim=0:${groundDur.toStringAsFixed(2)},setpts=PTS-STARTPTS[v2_cut];"
        "[v1_cut][v2_cut]concat=n=2:v=1:a=0[v_seq]",
      );
      baseVideo = "[v_seq]";
    } else {
      baseVideo = "[0:v]";
    }

    // Optional PiP / Layer overlay onto baseVideo before framing (exact user-adjusted position & size)
    if (pipInIdx != null) {
      final clampedScale = pipScale.clamp(0.12, 0.70);
      final pipW = (targetW * clampedScale).round() ~/ 2 * 2;
      final pipH = (targetH * clampedScale).round() ~/ 2 * 2;
      final cx = pipX.clamp(0.0, 0.90);
      final cy = pipY.clamp(0.0, 0.90);
      filterChains.add(
        "[$pipInIdx:v]scale=$pipW:$pipH:force_original_aspect_ratio=decrease:force_divisible_by=2,setsar=1[vpip_layer];"
        "$baseVideo[vpip_layer]overlay=x='W*${cx.toStringAsFixed(3)}':y='H*${cy.toStringAsFixed(3)}':shortest=1[v_with_pip]",
      );
      baseVideo = "[v_with_pip]";
    }

    // Scaling & framing logic: composite video with background into [vbase]
    // Always uses OverlayRendererService.calculateFrameLayout(config) so 16:9 top/bottom
    // red waves background matches the UI preview 1:1.
    if (config.frameScale >= 250.0) {
      filterChains.add(
        "$baseVideo scale=$targetW:$targetH:force_original_aspect_ratio=increase,"
        "crop=$targetW:$targetH,setsar=1[vbase]",
      );
    } else {
      if (!isVertical) {
        // 16:9 Landscape Mode - matches OverlayRendererService 1:1
        final scaleX = targetW / 1920.0;
        final scaleY = targetH / 1080.0;
        final layout = OverlayRendererService.calculateFrameLayout(config);

        final int vidX = (layout.x * scaleX).round();
        final int vidW = math.max(2, (layout.w * scaleX).round() ~/ 2 * 2);
        final int vidY = (layout.y * scaleY).round();
        final int vidH = math.max(2, (layout.h * scaleY).round() ~/ 2 * 2);

        if (bgInIdx != null) {
          filterChains.add("[$bgInIdx:v]scale=$targetW:$targetH:force_original_aspect_ratio=increase,crop=$targetW:$targetH,fps=30,setpts=PTS-STARTPTS,setsar=1[vbg]");
        } else {
          filterChains.add("color=c=#800101:s=${targetW}x${targetH}:r=30:d=${targetDuration.toStringAsFixed(2)}[vbg]");
        }
        filterChains.add(
          "$baseVideo scale=$vidW:$vidH:force_original_aspect_ratio=decrease:force_divisible_by=2,setsar=1[vpip]",
        );
        filterChains.add("[vbg][vpip]overlay=x='($vidX + ($vidW - w)/2)':y='($vidY + ($vidH - h)/2)':shortest=1[vbase]");
      } else {
        // 9:16 Portrait Mode
        final scaleX = targetW / 941.0;
        final scaleY = targetH / 1672.0;
        final topBound = config.enableTopBar ? (340.0 * scaleY) : (20.0 * scaleY);
        final bottomBound = (config.enableTicker ? 1150.0 : 1372.0) * scaleY;
        final availH = math.max(100.0, bottomBound - topBound);

        final int vidX = 0;
        final int vidW = targetW;
        final int vidY = topBound.round();
        final int vidH = availH.round();

        if (bgInIdx != null) {
          filterChains.add("[$bgInIdx:v]scale=$targetW:$targetH:force_original_aspect_ratio=increase,crop=$targetW:$targetH,fps=30,setpts=PTS-STARTPTS,setsar=1[vbg]");
        } else {
          filterChains.add("color=c=#800101:s=${targetW}x${targetH}:r=30:d=${targetDuration.toStringAsFixed(2)}[vbg]");
        }
        filterChains.add(
          "$baseVideo scale=$vidW:$vidH:force_original_aspect_ratio=decrease:force_divisible_by=2,setsar=1[vpip]",
        );
        filterChains.add("[vbg][vpip]overlay=x='($vidX + ($vidW - w)/2)':y='($vidY + ($vidH - h)/2)':shortest=1[vbase]");
      }
    }

    // Overlay Graphics Plate onto video base
    filterChains.add("[vbase][$overlayInIdx:v]overlay=0:0[v_news_plate]");

    // Setup Animated Scrolling Ticker via FreeType drawtext
    File? tempTickerTextFile;
    bool hasTickerOverlay = false;

    if (config.enableTicker) {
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

        final rawTicker = config.tickerText.trim().isNotEmpty
            ? config.tickerText.trim()
            : "श्री NEWS Twenty Four by Seven | देश और दुनिया की हर बड़ी खबर | सबसे पहले और सबसे सटीक";
        final paddedTicker = "$rawTicker              ";
        tempTickerTextFile = File('${tempDir.path}/ticker_content.txt');
        await tempTickerTextFile.writeAsString(paddedTicker, encoding: utf8);

        final escapedFont = _escapeFilterPath(fontFile.path);
        final escapedTxt = _escapeFilterPath(tempTickerTextFile.path);

        int tickerBoxW, tickerBoxH, tickerBoxX, tickerBoxY, fontSize, speed;
        if (!isVertical) {
          // 16:9 Landscape (1280x720 canvas)
          final scaleX = targetW / 1920.0;
          final scaleY = targetH / 1080.0;
          final tLeft = config.enableDateTime ? 695.0 * scaleX : 288.0 * scaleX;
          final tWidth = targetW - tLeft;
          final tY = 970.0 * scaleY;
          final tH = 88.0 * scaleY;

          tickerBoxW = math.max(100, ((tWidth.round() ~/ 2) * 2));
          tickerBoxH = math.max(20, ((tH.round() ~/ 2) * 2));
          tickerBoxX = tLeft.round();
          tickerBoxY = tY.round();
          fontSize = math.max(16, (32 * scaleY).round());
          speed = math.max(60, (190 * scaleX).round());
        } else {
          // 9:16 Portrait (720x1280 canvas)
          final scaleX = targetW / 941.0;
          final scaleY = targetH / 1672.0;
          final tLeft = (config.enableDateTime ? 436.0 : 215.0) * scaleX;
          final tWidth = (941.0 - (config.enableDateTime ? 436.0 : 215.0) - 15.0) * scaleX;
          final tY = 1538.0 * scaleY;
          final tH = 88.0 * scaleY;

          tickerBoxW = math.max(100, ((tWidth.round() ~/ 2) * 2));
          tickerBoxH = math.max(20, ((tH.round() ~/ 2) * 2));
          tickerBoxX = tLeft.round();
          tickerBoxY = tY.round();
          fontSize = math.max(16, (28 * scaleY).round());
          speed = math.max(60, (190 * scaleX).round());
        }

        filterChains.add("color=s=${tickerBoxW}x${tickerBoxH}:c=black@0.0,format=rgba[tbox]");
        filterChains.add(
          "[tbox]drawtext=fontfile='$escapedFont':textfile='$escapedTxt':"
          "fontcolor=white:fontsize=$fontSize:y=(h-text_h)/2:"
          "x='w-mod(t*$speed\\,w+text_w)'[ttext]"
        );
        filterChains.add("[v_news_plate][ttext]overlay=x=$tickerBoxX:y=$tickerBoxY,fps=30,setpts=PTS-STARTPTS,setsar=1[v_news_body]");
        hasTickerOverlay = true;
      } catch (e) {
        debugPrint("Ticker drawtext setup error: $e");
      }
    }

    if (!hasTickerOverlay) {
      filterChains.add("[v_news_plate]fps=30,setpts=PTS-STARTPTS,setsar=1[v_news_body]");
    }

    // Audio filter graph setup (single normalized footage stream)
    final introVol = config.muteDuringAnchor ? 0.0 : config.footageVolume;
    final String? footageAudioTag = videoHasAudio ? "[0:a]" : null;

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
        filterChains.add("[v_intro_stinger][a_intro_stinger][v_news_body][a_news_body][v_outro_stinger][a_outro_stinger]concat=n=3:v=1:a=1[vout][aout]");
      } else if (hasIntroStinger) {
        filterChains.add("[v_intro_stinger][a_intro_stinger][v_news_body][a_news_body]concat=n=2:v=1:a=1[vout][aout]");
      } else if (hasOutroStinger) {
        filterChains.add("[v_news_body][a_news_body][v_outro_stinger][a_outro_stinger]concat=n=2:v=1:a=1[vout][aout]");
      }
    } else {
      filterChains.add("[v_news_body]null[vout]");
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
      for (final f in tempFilesToCleanup) {
        try {
          if (f.existsSync()) f.deleteSync();
        } catch (_) {}
      }
    }
  }
}
