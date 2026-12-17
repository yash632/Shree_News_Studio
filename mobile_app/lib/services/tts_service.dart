import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';
import 'package:ffmpeg_kit_flutter_full_gpl/ffmpeg_kit.dart';
import 'package:ffmpeg_kit_flutter_full_gpl/return_code.dart';
import 'package:path_provider/path_provider.dart';
import 'package:http/http.dart' as http;

class TtsService {
  static const String _kEnvFishTokenA = String.fromEnvironment('Fish_Audio_API_TOKEN');
  static const String _kEnvFishTokenB = String.fromEnvironment('FISH_AUDIO_API_TOKEN');
  static String get defaultFishToken =>
      _kEnvFishTokenA.isNotEmpty ? _kEnvFishTokenA : _kEnvFishTokenB;

  static final Map<String, String> _ttsCache = {};
  static String get resolvedDefaultAnchorLabel =>
      'Viraj (Male) / Nisha (Female) - Verified Hindi Studio';

  // Official Microsoft Edge Neural TTS endpoint key & trusted token
  static const String endpointKey = "6A5AA1D4EAFF4E9FB37E23D68491D6F4";
  static const String trustedClientToken = "6A5AA1D4EAFF4E9FB37E23D68491D6F4";
  static const String wssUrl =
      "wss://api.msedgeservices.com/tts/cognitiveservices/websocket/v1?Ocp-Apim-Subscription-Key=$endpointKey";

  /// Generates the Microsoft DRM Sec-MS-GEC token required by Edge TTS
  static String _generateSecMsGec() {
    const winEpoch = 11644473600;
    final nowSeconds = DateTime.now().toUtc().millisecondsSinceEpoch ~/ 1000;
    var ticks = nowSeconds + winEpoch;
    ticks -= (ticks % 300); // 5-minute window
    final strToHash = "${ticks * 10000000}$trustedClientToken";
    return sha256.convert(ascii.encode(strToHash)).toString().toUpperCase();
  }

  static String _generateConnectionId() {
    final rand = Random();
    final bytes = List<int>.generate(16, (_) => rand.nextInt(256));
    return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }

  static String _getTimestamp() {
    final now = DateTime.now().toUtc();
    return "${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}T"
        "${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}:${now.second.toString().padLeft(2, '0')}Z";
  }

  /// Strips Fish Audio inline emotion/delivery tags like [serious], [urgent], <whisper>
  /// when synthesizing with non-Fish engines (Edge TTS / Google TTS).
  static String stripEmotionTags(String input) {
    return input
        .replaceAll(RegExp(r'\[[^\]]{1,120}\]'), ' ')
        .replaceAll(RegExp(r'</?[a-zA-Z0-9_-]{1,35}>'), ' ')
        .replaceAll(RegExp(r'\s+([।,.!?;:])'), r'$1')
        .replaceAll(RegExp(r'\s{2,}'), ' ')
        .trim();
  }

  /// Queries public Fish Audio voice models filtered by [language], [query], and [tag].
  static Future<List<Map<String, String>>> fetchFishAudioModels(
    String apiKey, {
    String query = 'news',
    String language = 'hi',
    String tag = '',
  }) async {
    final token = apiKey.trim();
    if (token.isEmpty) return [];
    try {
      final params = <String, String>{
        'page_size': '20',
        'sort_by': 'task_count',
      };
      if (language.trim().isNotEmpty) params['language'] = language.trim();
      if (query.trim().isNotEmpty) params['title'] = query.trim();
      if (tag.trim().isNotEmpty) params['tag'] = tag.trim();
      final uri = Uri.https('api.fish.audio', '/model', params);
      final res = await http.get(
        uri,
        headers: {'Authorization': 'Bearer $token'},
      ).timeout(const Duration(seconds: 12));
      if (res.statusCode == 200) {
        final decoded = jsonDecode(utf8.decode(res.bodyBytes));
        final items = (decoded['items'] as List?) ?? [];
        return items.map((m) {
          final id = (m['_id'] ?? m['id'] ?? '').toString();
          final title = (m['title'] ?? 'Fish Voice').toString();
          final desc = (m['description'] ?? '').toString();
          return {'id': id, 'title': title, 'description': desc};
        }).where((e) => e['id']!.isNotEmpty).toList();
      }
    } catch (_) {}
    return [];
  }

  /// Generates natural Hindi speech audio (with instant reuse cache for repeated previews).
  /// Supports fast Edge Neural Hindi human anchors, Google Studio Hindi, and Fish Audio (`fish:<id>`).
  static Future<String> generateSpeech({
    required String text,
    String voice = 'hi-IN-MadhurNeural',
    double speed = 1.0,
    String? backendUrl,
    String? fishApiKey,
  }) async {
    final trimmedText = text.trim();
    if (trimmedText.isEmpty) {
      throw Exception('TTS text cannot be empty.');
    }

    // Instant cache lookup so Voice Preview -> Live Preview -> Render doesn't re-fetch identical speech
    final cacheKey = '$voice|${speed.toStringAsFixed(2)}|$trimmedText';
    final cachedPath = _ttsCache[cacheKey];
    if (cachedPath != null) {
      final cachedFile = File(cachedPath);
      if (await cachedFile.exists() && await cachedFile.length() > 500) {
        return cachedPath;
      }
      _ttsCache.remove(cacheKey);
    }

    final tempDir = await getTemporaryDirectory();
    final timestamp = DateTime.now().millisecondsSinceEpoch;
    final outputFile = File('${tempDir.path}/tts_$timestamp.mp3');

    // 0. Fish Audio AI Emotion TTS (`fish:default` or `fish:<reference_id>`)
    if (voice.startsWith('fish:')) {
      final passedToken = (fishApiKey ?? '').trim();
      final token = passedToken.isNotEmpty ? passedToken : defaultFishToken;
      if (token.isEmpty) {
        throw Exception('Fish Audio API Token set nahi hai. Top Gear Icon (⚙️) me apna Fish_Audio_API_TOKEN dalein.');
      }
      String refId = voice.substring(5).trim();
      if (refId == 'auto' || refId == 'default') {
        refId = ''; // Use Fish Audio's clean default studio voice instantly without slow community search
      }
      final result = await _generateFishAudioTts(
        text: trimmedText,
        apiKey: token,
        referenceId: refId,
        speed: speed,
        outputFile: outputFile,
      );
      _ttsCache[cacheKey] = result;
      return result;
    }

    // Strip Fish Audio [emotion] tags cleanly for Edge/Google TTS
    final cleanText = stripEmotionTags(trimmedText);
    if (cleanText.isEmpty) {
      throw Exception('TTS text cannot be empty.');
    }

    // 1. If backend URL is provided, try backend REST endpoint (with retry on transient failure)
    if (backendUrl != null && backendUrl.isNotEmpty) {
      for (int attempt = 0; attempt < 2; attempt++) {
        try {
          final uri = Uri.parse('$backendUrl/api/preview-voice');
          final res = await http.post(
            uri,
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({
              'text': cleanText,
              'voice': voice,
              'speed': speed,
            }),
          ).timeout(const Duration(seconds: 8));

          if (res.statusCode == 200) {
            final data = jsonDecode(res.body);
            if (data['success'] == true && data['audio_url'] != null) {
              String audioUrl = data['audio_url'];
              if (!audioUrl.startsWith('http')) {
                audioUrl = '$backendUrl$audioUrl';
              }
              final audioRes = await http.get(Uri.parse(audioUrl));
              if (audioRes.statusCode == 200 && audioRes.bodyBytes.length > 500) {
                await outputFile.writeAsBytes(audioRes.bodyBytes);
                return outputFile.path;
              }
            }
          }
        } catch (_) {}
        if (attempt == 0) await Future.delayed(const Duration(milliseconds: 400));
      }
    }

    // 2. If user explicitly selected Google Studio voice, use Google TTS + FFmpeg atempo for exact speed
    if (voice == 'google-hi') {
      for (int attempt = 0; attempt < 3; attempt++) {
        try {
          final rawPath = await _generateGoogleHindiTts(cleanText, outputFile);
          final resPath = await _applySpeedIfNeeded(rawPath, speed);
          _ttsCache[cacheKey] = resPath;
          return resPath;
        } catch (e) {
          if (attempt == 2) rethrow;
          await Future.delayed(Duration(milliseconds: 500 * (attempt + 1)));
        }
      }
    }

    // 3. Microsoft Edge Neural WebSocket: retry the SAME voice + speed up to 3 times
    final pct = ((speed - 1.0) * 100).round();
    final rateStr = pct >= 0 ? '+$pct%' : '$pct%';

    for (int attempt = 0; attempt < 3; attempt++) {
      try {
        final edgeAudio = await _generateEdgeTts(
          text: cleanText,
          voice: voice,
          rateStr: rateStr,
          outputFile: outputFile,
        );
        if (edgeAudio != null &&
            await File(edgeAudio).exists() &&
            await File(edgeAudio).length() > 500) {
          _ttsCache[cacheKey] = edgeAudio;
          return edgeAudio;
        }
      } catch (e) {
        print('Edge TTS attempt ${attempt + 1}/3 failed ($e) for $voice @ $rateStr');
      }
      if (attempt < 2) {
        await Future.delayed(Duration(milliseconds: 600 * (attempt + 1)));
      }
    }

    throw Exception(
      'Voice generation failed for $voice (${speed.toStringAsFixed(2)}x) after 3 attempts. Please check internet connection and try again.',
    );
  }

  /// Synthesizes high-emotion voice via Fish Audio `/v1/tts` using the FREE tier
  /// flagship model (`s3-pro-free`, fallback `s2.1-pro-free`) with chunk streaming
  /// and generous 65s timeout so free-tier GPU queues do not fail mid-generation.
  static Future<String> _generateFishAudioTts({
    required String text,
    required String apiKey,
    required String referenceId,
    required double speed,
    required File outputFile,
  }) async {
    final uri = Uri.parse('https://api.fish.audio/v1/tts');
    final modelsToTry = ['s3-pro-free', 's2.1-pro-free'];
    String lastErr = '';
    bool useProsody = true;

    for (int attempt = 0; attempt < modelsToTry.length; attempt++) {
      final modelHeader = modelsToTry[attempt];
      final client = http.Client();
      try {
        final payload = <String, dynamic>{
          'text': text,
          'format': 'mp3',
          'mp3_bitrate': 64,
          'chunk_length': 200,
        };
        if (useProsody) {
          payload['prosody'] = {
            'speed': speed.clamp(0.5, 2.0),
            'volume': 0.0,
          };
        }
        if (referenceId.isNotEmpty) {
          payload['reference_id'] = referenceId;
        }

        final req = http.Request('POST', uri)
          ..headers['Authorization'] = 'Bearer $apiKey'
          ..headers['Content-Type'] = 'application/json'
          ..headers['model'] = modelHeader
          ..body = jsonEncode(payload);

        final streamed = await client.send(req).timeout(const Duration(seconds: 60));
        if (streamed.statusCode == 200) {
          final bytes = await streamed.stream.toBytes().timeout(const Duration(seconds: 75));
          if (bytes.length > 500) {
            await outputFile.writeAsBytes(bytes, flush: true);
            return useProsody ? outputFile.path : await _applySpeedIfNeeded(outputFile.path, speed);
          }
          lastErr = 'Empty audio returned (${bytes.length} bytes)';
        } else {
          final errBody = await streamed.stream.bytesToString().timeout(const Duration(seconds: 10));
          lastErr = 'HTTP ${streamed.statusCode}: $errBody';

          // If free tier endpoint rejects prosody/chunk fields on 400/422, retry once immediately without prosody
          if ((streamed.statusCode == 400 || streamed.statusCode == 422) && useProsody) {
            useProsody = false;
            client.close();
            attempt--; // retry same model once cleanly without prosody
            continue;
          }

          // Stop early on 401/402 (invalid token or free fair-use limit reached)
          if (streamed.statusCode == 401 || streamed.statusCode == 402) {
            break;
          }
        }
      } on TimeoutException {
        lastErr = 'Fish Audio free server busy (>60s timeout) — try shorter script or retry.';
        break; // Do not stall another 60s on timeout
      } catch (e) {
        lastErr = '$e';
      } finally {
        client.close();
      }
      if (attempt < modelsToTry.length - 1) {
        await Future.delayed(const Duration(milliseconds: 300));
      }
    }
    throw Exception('Fish Audio TTS (s3-pro-free) failed: $lastErr');
  }

  /// Applies exact FFmpeg atempo speed adjustment (used for google-hi or non-SSML voices).
  static Future<String> _applySpeedIfNeeded(String inputPath, double speed) async {
    if ((speed - 1.0).abs() < 0.02) return inputPath;
    final clamped = speed.clamp(0.5, 2.0);
    final outPath = inputPath.replaceAll('.mp3', '_spd.mp3');
    final session = await FFmpegKit.executeWithArguments([
      '-y',
      '-i', inputPath,
      '-filter:a', 'atempo=${clamped.toStringAsFixed(2)}',
      '-c:a', 'libmp3lame',
      '-b:a', '128k',
      outPath,
    ]);
    final rc = await session.getReturnCode();
    if (ReturnCode.isSuccess(rc) && await File(outPath).exists()) {
      return outPath;
    }
    return inputPath;
  }

  /// Synthesizes neural voice via Edge TTS WebSocket using Sec-MS-GEC DRM authentication
  static Future<String?> _generateEdgeTts({
    required String text,
    required String voice,
    required String rateStr,
    required File outputFile,
  }) async {
    final completer = Completer<String?>();
    final audioChunks = <int>[];

    try {
      final connId = _generateConnectionId();
      final secMsGec = _generateSecMsGec();
      final connectUrl =
          "$wssUrl&ConnectionId=$connId&Sec-MS-GEC=$secMsGec&Sec-MS-GEC-Version=1-140.0.3485.14";

      final socket = await WebSocket.connect(
        connectUrl,
        protocols: ['synthesize'],
        headers: {
          'Pragma': 'no-cache',
          'Cache-Control': 'no-cache',
          'Origin': 'chrome-extension://jdiccldimpdaibmpdkjnbmckianbfold',
          'User-Agent':
              'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/140.0.0.0 Safari/537.36 Edg/140.0.0.0',
        },
      ).timeout(const Duration(seconds: 10));

      final reqId = _generateConnectionId();
      final timeStr = _getTimestamp();

      // Step A: Send Speech Config
      final configMsg =
          "X-Timestamp:$timeStr\r\n"
          "Content-Type:application/json; charset=utf-8\r\n"
          "Path:speech.config\r\n\r\n"
          '{"context":{"synthesis":{"audio":{"metadataoptions":{"sentenceBoundaryEnabled":"false","wordBoundaryEnabled":"false"},"outputFormat":"audio-24khz-48kbitrate-mono-mp3"}}}}';
      socket.add(configMsg);

      // Step B: Send SSML
      final ssml =
          "<speak version='1.0' xmlns='http://www.w3.org/2001/10/synthesis' xml:lang='hi-IN'>"
          "<voice name='$voice'><prosody rate='$rateStr'>${_escapeXml(text)}</prosody></voice></speak>";

      final ssmlMsg =
          "X-RequestId:$reqId\r\n"
          "X-Timestamp:$timeStr\r\n"
          "Content-Type:application/ssml+xml\r\n"
          "Path:ssml\r\n\r\n$ssml";
      socket.add(ssmlMsg);

      // Step C: Listen for Audio Binary Packets
      socket.listen(
        (data) {
          if (data is List<int>) {
            final bytes = Uint8List.fromList(data);
            if (bytes.length > 2) {
              final headerLen = (bytes[0] << 8) | bytes[1];
              if (bytes.length > headerLen + 2) {
                final audioData = bytes.sublist(headerLen + 2);
                audioChunks.addAll(audioData);
              }
            }
          } else if (data is String) {
            if (data.contains("turn.end")) {
              socket.close();
              if (audioChunks.isNotEmpty) {
                outputFile.writeAsBytes(audioChunks).then((file) {
                  if (!completer.isCompleted) completer.complete(file.path);
                });
              } else {
                if (!completer.isCompleted) completer.complete(null);
              }
            }
          }
        },
        onError: (err) {
          if (!completer.isCompleted) completer.complete(null);
        },
        onDone: () {
          if (!completer.isCompleted) {
            if (audioChunks.isNotEmpty) {
              outputFile.writeAsBytes(audioChunks).then((file) {
                completer.complete(file.path);
              });
            } else {
              completer.complete(null);
            }
          }
        },
        cancelOnError: true,
      );

      return await completer.future.timeout(
        const Duration(seconds: 20),
        onTimeout: () => null,
      );
    } catch (e) {
      print("Edge TTS direct WebSocket error: $e");
      return null;
    }
  }

  /// Instant Google Hindi TTS fallback
  static Future<String> _generateGoogleHindiTts(String text, File outputFile) async {
    final chunks = <String>[];
    final parts = text.split(RegExp(r'([।!?,\n]+)'));
    String curr = '';
    for (final p in parts) {
      if (curr.length + p.length < 120) {
        curr += p;
      } else {
        if (curr.trim().isNotEmpty) chunks.add(curr.trim());
        curr = p;
      }
    }
    if (curr.trim().isNotEmpty) chunks.add(curr.trim());
    if (chunks.isEmpty) chunks.add(text.trim());

    final client = http.Client();
    final allAudioBytes = <int>[];

    for (final chunk in chunks) {
      if (chunk.trim().isEmpty) continue;
      final encoded = Uri.encodeComponent(chunk.trim());
      final url = 'https://translate.google.com/translate_tts?ie=UTF-8&q=$encoded&tl=hi&client=tw-ob';
      try {
        final res = await client.get(
          Uri.parse(url),
          headers: {'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64)'},
        ).timeout(const Duration(seconds: 6));
        if (res.statusCode == 200 && res.bodyBytes.isNotEmpty) {
          allAudioBytes.addAll(res.bodyBytes);
        }
      } catch (_) {}
    }
    client.close();

    if (allAudioBytes.length > 200) {
      await outputFile.writeAsBytes(allAudioBytes);
      return outputFile.path;
    }

    throw Exception('Audio synthesis failed. Please check internet connection.');
  }

  static String _escapeXml(String input) {
    return input
        .replaceAll('&', '&amp;')
        .replaceAll('<', '&lt;')
        .replaceAll('>', '&gt;')
        .replaceAll('"', '&quot;')
        .replaceAll("'", '&apos;');
  }
}
