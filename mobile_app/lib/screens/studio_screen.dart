import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';
import 'package:file_picker/file_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:open_file/open_file.dart';
import 'package:video_player/video_player.dart';
import '../models/broadcast_config.dart';
import '../models/timeline_clip.dart';
import '../services/ai_service.dart';
import '../services/tts_service.dart';
import '../services/video_engine_service.dart';
import '../services/overlay_renderer_service.dart';
import '../services/local_video_server.dart';
import '../widgets/media_crop_dialog.dart';
import '../widgets/media_trim_dialog.dart';

class StudioScreen extends StatefulWidget {
  const StudioScreen({Key? key}) : super(key: key);

  @override
  State<StudioScreen> createState() => _StudioScreenState();
}

class _StudioScreenState extends State<StudioScreen> {
  late final WebViewController _webViewController;
  bool _isWebViewReady = false;

  final BroadcastConfig _config = BroadcastConfig();

  // Monitor preview dimensions for pixel-perfect scaling without scrolling
  double? _currentPreviewWidth;
  double? _currentPreviewHeight;

  // Voiceover Preview Player
  VideoPlayerController? _voicePreviewPlayer;
  bool _isLoadingVoicePreview = false;
  bool _isPlayingVoicePreview = false;

  // Form Controllers
  final TextEditingController _headlineController = TextEditingController();
  final TextEditingController _subHeadlineController = TextEditingController();
  final TextEditingController _locationController = TextEditingController();
  final TextEditingController _tickerTagController = TextEditingController();
  final TextEditingController _tickerController = TextEditingController();
  final TextEditingController _scriptController = TextEditingController();
  final TextEditingController _topicController = TextEditingController();
  final TextEditingController _outroController = TextEditingController();
  final TextEditingController _apiKeyController = TextEditingController();

  final List<TextEditingController> _sidebarControllers = [];

  // Media files & InShot-style Timeline
  String? _selectedVideoPath;
  String? _selectedVideoName;
  final List<String> _selectedVideoPaths = [];
  final List<String> _selectedVideoNames = [];
  final List<TimelineClip> _timelineClips = [];
  int _selectedClipIndex = 0;
  double _selectedVideoDuration = 0.0;
  String? _pipLayerPath;
  String? _pipLayerName;
  double _mainOffsetX = 0.0; // normalized -0.5..+0.5 drag offset for main video
  double _mainOffsetY = 0.0;
  double _pipX = 0.68; // normalized 0..1 on full broadcast canvas
  double _pipY = 0.20;
  double _pipW = 0.28;
  double _pipH = 0.28;

  // Real-time InShot Native Preview + Playhead Scrubbing + PiP Player
  VideoPlayerController? _previewVideoController;
  VideoPlayerController? _pipVideoController;
  String? _previewLoadedPath;
  List<String> _timelineThumbFrames = [];
  double _playheadSec = 0.0;
  bool _isLiveFullPreviewPlaying = false;
  bool _isLoadingLiveFullPreview = false;
  Timer? _livePreviewTimer;
  int _livePreviewClipIdx = 0;

  // Undo / Redo history stacks & active InShot-style tab
  final List<Map<String, dynamic>> _undoStack = [];
  final List<Map<String, dynamic>> _redoStack = [];
  int _activeStudioTab = 0;

  // Stinger video clips (Intro & Outro)
  String? _introVideoPath;
  String? _introVideoName;
  String? _outroVideoPath;
  String? _outroVideoName;

  String? _selectedLogoPath;
  String? _selectedLogoBase64;
  String? _selectedAudioPath;
  String? _selectedAudioName;

  double get _groundSliderMax => math.max(600.0, _selectedVideoDuration);

  String _audioMode = "tts"; // "tts" or "upload"
  String _selectedVoice = 'hi-IN-MadhurNeural';
  double _ttsSpeed = 1.0;
  String _selectedAiProvider = 'groq';
  String _selectedAiModel = 'llama-3.3-70b-versatile';
  String _fishApiToken = TtsService.defaultFishToken;
  List<Map<String, String>> _customFishVoices = [];

  // Single-flight seek coalescing queues for jerk-free scrubbing
  bool _isMainSeekBusy = false;
  int? _pendingMainSeekMs;
  bool _isSwitchingMainController = false;
  bool _isPipSeekBusy = false;
  int? _pendingPipSeekMs;

  bool _isProcessing = false;
  double _progressValue = 0.0;
  String _progressStatus = "";
  String? _finalVideoPath;
  VideoPlayerController? _finalVideoPlayerController;

  @override
  void initState() {
    super.initState();
    _headlineController.text = _config.headlineText;
    _subHeadlineController.text = _config.subHeadline;
    _locationController.text = _config.locationText;
    _tickerTagController.text = _config.tickerTag;
    _tickerController.text = _config.tickerText;
    _scriptController.text =
        "नमस्कार, आप देख रहे हैं श्री NEWS Twenty Four by Seven। भोपाल में आज सुबह से ही जोरदार बारिश का दौर जारी है। मौसम विभाग ने अगले 24 घंटे के लिए भारी बारिश का येलो अलर्ट जारी किया है।";
    _outroController.text = _config.outroText;

    for (int i = 0; i < 5; i++) {
      _sidebarControllers.add(
        TextEditingController(
          text: i < _config.sidebarItems.length ? _config.sidebarItems[i] : "",
        ),
      );
    }

    LocalVideoServer.ensureStarted();
    _loadSettings().then((_) {
      _initWebView();
    });
  }

  Future<void> _loadSettings() async {
    try {
      final dir = await getApplicationDocumentsDirectory();
      final file = File('${dir.path}/user_settings.json');
      if (await file.exists()) {
        final Map<String, dynamic> json = jsonDecode(await file.readAsString());
        setState(() {
          if (json['headlineText'] != null) _headlineController.text = json['headlineText'];
          if (json['subHeadline'] != null) _subHeadlineController.text = json['subHeadline'];
          if (json['locationText'] != null) _locationController.text = json['locationText'];
          if (json['tickerTag'] != null) _tickerTagController.text = json['tickerTag'];
          if (json['tickerText'] != null) _tickerController.text = json['tickerText'];
          if (json['scriptText'] != null) _scriptController.text = json['scriptText'];
          if (json['outroText'] != null) _outroController.text = json['outroText'];
          if (json['aspectRatio'] != null) _config.aspectRatio = json['aspectRatio'];
          if (json['frameScale'] != null) _config.frameScale = (json['frameScale'] as num).toDouble();
          if (json['enableTopBar'] != null) _config.enableTopBar = json['enableTopBar'];
          if (json['enableSidebar'] != null) _config.enableSidebar = json['enableSidebar'];
          if (json['enableLocation'] != null) _config.enableLocation = json['enableLocation'];
          if (json['enableDateTime'] != null) _config.enableDateTime = json['enableDateTime'];
          if (json['enableAnchor'] != null) _config.enableAnchor = json['enableAnchor'];
          if (json['enableTicker'] != null) _config.enableTicker = json['enableTicker'];
          if (json['audioMixMode'] != null) _config.audioMixMode = json['audioMixMode'];
          if (json['footageVolume'] != null) _config.footageVolume = (json['footageVolume'] as num).toDouble();
          if (json['groundClipDuration'] != null) _config.groundClipDuration = (json['groundClipDuration'] as num).toDouble();
          if (json['muteDuringAnchor'] != null) _config.muteDuringAnchor = json['muteDuringAnchor'];
          if (json['restartFootage'] != null) _config.restartFootage = json['restartFootage'];
          if (json['restartOutroFootage'] != null) _config.restartOutroFootage = json['restartOutroFootage'];
          if (json['selectedVoice'] != null) {
            final sv = json['selectedVoice'].toString();
            _selectedVoice = (sv == 'fish:auto' || sv == 'fish:') ? 'hi-IN-MadhurNeural' : sv;
          }
          if (json['ttsSpeed'] != null) _ttsSpeed = (json['ttsSpeed'] as num).toDouble();
          if (json['aiModel'] != null) _selectedAiModel = json['aiModel'];
          if (json['aiProvider'] != null) _selectedAiProvider = json['aiProvider'];
          if (json['aiApiKey'] != null) _apiKeyController.text = json['aiApiKey'].toString();
          final savedFish = (json['fishApiToken'] ?? '').toString().trim();
          _fishApiToken = savedFish.isNotEmpty ? savedFish : TtsService.defaultFishToken;
          if (json['customFishVoices'] != null && json['customFishVoices'] is List) {
            _customFishVoices = (json['customFishVoices'] as List)
                .whereType<Map>()
                .map((m) => {
                      'id': (m['id'] ?? '').toString(),
                      'name': (m['name'] ?? 'Custom Anchor').toString(),
                    })
                .where((m) => m['id']!.isNotEmpty)
                .toList();
          }
          if (json['sidebarItems'] != null && json['sidebarItems'] is List) {
            final items = List<String>.from(json['sidebarItems']);
            for (int i = 0; i < 5 && i < items.length; i++) {
              _sidebarControllers[i].text = items[i];
            }
          }
        });
      }
    } catch (_) {}
  }

  Future<void> _saveSettings() async {
    try {
      final dir = await getApplicationDocumentsDirectory();
      final file = File('${dir.path}/user_settings.json');
      final data = {
        'headlineText': _headlineController.text,
        'subHeadline': _subHeadlineController.text,
        'locationText': _locationController.text,
        'tickerTag': _tickerTagController.text,
        'tickerText': _tickerController.text,
        'scriptText': _scriptController.text,
        'outroText': _outroController.text,
        'aspectRatio': _config.aspectRatio,
        'frameScale': _config.frameScale,
        'enableTopBar': _config.enableTopBar,
        'enableSidebar': _config.enableSidebar,
        'enableLocation': _config.enableLocation,
        'enableDateTime': _config.enableDateTime,
        'enableAnchor': _config.enableAnchor,
        'enableTicker': _config.enableTicker,
        'audioMixMode': _config.audioMixMode,
        'footageVolume': _config.footageVolume,
        'groundClipDuration': _config.groundClipDuration,
        'muteDuringAnchor': _config.muteDuringAnchor,
        'restartFootage': _config.restartFootage,
        'restartOutroFootage': _config.restartOutroFootage,
        'selectedVoice': _selectedVoice,
        'ttsSpeed': _ttsSpeed,
        'aiModel': _selectedAiModel,
        'aiProvider': _selectedAiProvider,
        'aiApiKey': _apiKeyController.text.trim(),
        'fishApiToken': _fishApiToken == TtsService.defaultFishToken ? '' : _fishApiToken,
        'customFishVoices': _customFishVoices,
        'sidebarItems': _sidebarControllers.map((c) => c.text).toList(),
      };
      await file.writeAsString(jsonEncode(data));
    } catch (_) {}
  }

  @override
  void dispose() {
    for (final c in _sidebarControllers) {
      c.dispose();
    }
    _headlineController.dispose();
    _subHeadlineController.dispose();
    _locationController.dispose();
    _tickerTagController.dispose();
    _tickerController.dispose();
    _scriptController.dispose();
    _topicController.dispose();
    _outroController.dispose();
    _apiKeyController.dispose();
    _finalVideoPlayerController?.dispose();
    _voicePreviewPlayer?.dispose();
    _previewVideoController?.dispose();
    _pipVideoController?.dispose();
    _livePreviewTimer?.cancel();
    super.dispose();
  }

  void _initWebView() {
    _webViewController = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setBackgroundColor(Colors.transparent);

    if (_webViewController.platform is AndroidWebViewController) {
      AndroidWebViewController.enableDebugging(true);
      (_webViewController.platform as AndroidWebViewController)
          .setMediaPlaybackRequiresUserGesture(false);
    }

    _webViewController
      ..setNavigationDelegate(
        NavigationDelegate(
          onPageFinished: (String url) {
            setState(() {
              _isWebViewReady = true;
            });
            _syncConfigToWeb();
            Future.delayed(const Duration(milliseconds: 300), _syncConfigToWeb);
            Future.delayed(const Duration(milliseconds: 800), _syncConfigToWeb);
          },
        ),
      )
      ..loadFlutterAsset(
        _config.aspectRatio == "9:16"
            ? 'assets/web/bhopal-news-bulletin.html'
            : 'assets/web/index.html',
      );
  }

  void _setAspectRatio(String ratio) {
    if (_config.aspectRatio == ratio) return;
    setState(() {
      _config.aspectRatio = ratio;
    });
    _webViewController.loadFlutterAsset(
      ratio == "9:16"
          ? 'assets/web/bhopal-news-bulletin.html'
          : 'assets/web/index.html',
    );
  }

  void _syncConfigToWeb() {
    if (!_isWebViewReady) return;

    final isVertical = _config.aspectRatio == "9:16";
    final sidebarList = _sidebarControllers.map((c) => c.text).toList();
    _config.sidebarItems = sidebarList;
    _config.headlineText = _headlineController.text;
    _config.subHeadline = _subHeadlineController.text;
    _config.locationText = _locationController.text;
    _config.tickerTag = _tickerTagController.text;
    _config.tickerText = _tickerController.text;

    final data = {
      'headline': _config.headlineText,
      'subtitle': _config.subHeadline,
      'location': _config.locationText,
      'locationEnabled': _config.enableLocation,
      'topBarEnabled': _config.enableTopBar,
      'sidebarEnabled': _config.aspectRatio == "16:9" && _config.enableSidebar,
      'datetimeEnabled': _config.enableDateTime,
      'anchorEnabled': _config.aspectRatio == "16:9" && _config.enableAnchor,
      'tickerEnabled': _config.enableTicker,
      'tickerTag': _config.tickerTag,
      'ticker': _config.tickerText,
      'tickerText': _config.tickerText,
      'sidebarItems': sidebarList,
      'frameScale': _config.frameScale,
      'videoSrc': _timelineClips.isNotEmpty ? null : LocalVideoServer.videoUrl,
      'logoSrc': _selectedLogoBase64,
      'previewWidth': _currentPreviewWidth ?? (isVertical ? (420.0 * 9 / 16) : (220.0 * 16 / 9)),
      'previewHeight': _currentPreviewHeight ?? (isVertical ? 420.0 : 220.0),
    };

    final useNativeBackdrop = _timelineClips.isNotEmpty ? 'true' : 'false';
    final minLocTop = _config.enableTopBar ? 158 : 10;
    final jsCall =
        'if (window.setPreviewData) { window.setPreviewData(${jsonEncode(data)}); } '
        'var locEl = document.getElementById("loc"); '
        'if (locEl && ${isVertical ? 'false' : 'true'}) { var ct = parseFloat(locEl.style.top || "0"); if (ct < $minLocTop) locEl.style.top = "${minLocTop}px"; } '
        'var st = document.getElementById("flutter-trans-css"); '
        'if (!st) { st = document.createElement("style"); st.id = "flutter-trans-css"; st.innerHTML = "body.transparent-bg .poster, body.transparent-bg .redBg, body.transparent-bg #canvas, html.transparent-bg { background: transparent !important; }"; document.head.appendChild(st); } '
        'if ($useNativeBackdrop) { document.documentElement.classList.add("transparent-bg"); document.body.classList.add("transparent-bg"); } '
        'else { document.documentElement.classList.remove("transparent-bg"); document.body.classList.remove("transparent-bg"); }';
    _webViewController.runJavaScript(jsCall);
    _saveSettings();
  }

  Future<void> _toggleVoicePreview() async {
    if (_isPlayingVoicePreview) {
      await _voicePreviewPlayer?.pause();
      if (mounted) {
        setState(() {
          _isPlayingVoicePreview = false;
        });
      }
      return;
    }

    final script = _scriptController.text.trim();
    if (script.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('कृपया पहले न्यूज़ स्क्रिप्ट लिखें या Write Script पर क्लिक करें!'),
          backgroundColor: Colors.amber,
        ),
      );
      return;
    }

    if (_selectedVoice.startsWith('fish:') && _fishApiToken.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Fish Audio API Token set nahi hai — Settings me token dalein (ya Edge voice chunein).'),
          backgroundColor: Colors.amber,
        ),
      );
      _showFishSettingsDialog();
      return;
    }

    setState(() {
      _isLoadingVoicePreview = true;
    });

    try {
      final audioPath = await TtsService.generateSpeech(
        text: script,
        voice: _selectedVoice,
        speed: _ttsSpeed,
        fishApiKey: _fishApiToken,
      );

      _voicePreviewPlayer?.dispose();
      _voicePreviewPlayer = VideoPlayerController.file(File(audioPath));
      await _voicePreviewPlayer!.initialize();
      _voicePreviewPlayer!.addListener(() {
        if (_voicePreviewPlayer != null && mounted) {
          final pos = _voicePreviewPlayer!.value.position;
          final dur = _voicePreviewPlayer!.value.duration;
          if (pos >= dur && dur > Duration.zero && _isPlayingVoicePreview) {
            setState(() {
              _isPlayingVoicePreview = false;
            });
          }
        }
      });

      await _voicePreviewPlayer!.play();
      if (mounted) {
        setState(() {
          _isLoadingVoicePreview = false;
          _isPlayingVoicePreview = true;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isLoadingVoicePreview = false;
          _isPlayingVoicePreview = false;
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Voice Preview Error: $e'),
            backgroundColor: Colors.redAccent,
          ),
        );
      }
    }
  }

  Future<void> _updateVideoDuration() async {
    if (_selectedVideoPaths.isNotEmpty) {
      double total = 0.0;
      for (final p in _selectedVideoPaths) {
        total += await VideoEngineService.getDuration(p);
      }
      if (mounted) {
        setState(() {
          _selectedVideoDuration = total;
          if (_config.groundClipDuration > _groundSliderMax) {
            _config.groundClipDuration = _groundSliderMax;
          }
        });
      }
    } else {
      if (mounted) {
        setState(() {
          _selectedVideoDuration = 0.0;
        });
      }
    }
  }

  Map<String, dynamic> _captureSnapshot() {
    return {
      'clips': _timelineClips.map((c) => c.copyWith()).toList(),
      'selectedIdx': _selectedClipIndex,
      'pipPath': _pipLayerPath,
      'pipName': _pipLayerName,
      'pipX': _pipX,
      'pipY': _pipY,
      'pipW': _pipW,
      'pipH': _pipH,
      'mainOffsetX': _mainOffsetX,
      'mainOffsetY': _mainOffsetY,
      'frameScale': _config.frameScale,
    };
  }

  void _pushUndoState() {
    _undoStack.add(_captureSnapshot());
    if (_undoStack.length > 25) _undoStack.removeAt(0);
    _redoStack.clear();
  }

  void _restoreSnapshot(Map<String, dynamic> snap) {
    _stopFullLivePreview();
    setState(() {
      _timelineClips
        ..clear()
        ..addAll((snap['clips'] as List<TimelineClip>).map((c) => c.copyWith()));
      _selectedClipIndex = snap['selectedIdx'] as int;
      _pipLayerPath = snap['pipPath'] as String?;
      _pipLayerName = snap['pipName'] as String?;
      _pipX = snap['pipX'] as double;
      _pipY = snap['pipY'] as double;
      _pipW = snap['pipW'] as double;
      _pipH = snap['pipH'] as double;
      _mainOffsetX = (snap['mainOffsetX'] as double?) ?? 0.0;
      _mainOffsetY = (snap['mainOffsetY'] as double?) ?? 0.0;
      _config.frameScale = snap['frameScale'] as double;
      _syncLegacyMediaLists();
    });
    _syncConfigToWeb();
    _syncNativePreviewToPlayhead();
    _refreshPlayheadFilmstrip();
  }

  void _undo() {
    if (_undoStack.isEmpty) return;
    _redoStack.add(_captureSnapshot());
    final snap = _undoStack.removeLast();
    _restoreSnapshot(snap);
  }

  void _redo() {
    if (_redoStack.isEmpty) return;
    _undoStack.add(_captureSnapshot());
    final snap = _redoStack.removeLast();
    _restoreSnapshot(snap);
  }

  Future<void> _refreshStudio() async {
    _stopFullLivePreview();
    setState(() => _isWebViewReady = false);
    await _webViewController.reload();
    await _syncNativePreviewToPlayhead(forceReload: true);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('🔄 Studio Preview Refreshed!'), duration: Duration(seconds: 1)),
      );
    }
  }

  ({int index, double localSec}) _resolvePlayheadClip() {
    if (_timelineClips.isEmpty) return (index: 0, localSec: 0.0);
    double acc = 0.0;
    for (int i = 0; i < _timelineClips.length; i++) {
      final dur = _timelineClips[i].effectiveDurationSec;
      if (_playheadSec <= acc + dur || i == _timelineClips.length - 1) {
        return (index: i, localSec: (_playheadSec - acc).clamp(0.0, dur));
      }
      acc += dur;
    }
    return (index: 0, localSec: 0.0);
  }

  void _queueMainSeek(int targetMs) {
    _pendingMainSeekMs = targetMs;
    if (_isMainSeekBusy || _isSwitchingMainController) return;
    _drainMainSeekQueue();
  }

  Future<void> _drainMainSeekQueue() async {
    if (_isMainSeekBusy) return;
    _isMainSeekBusy = true;
    try {
      while (_pendingMainSeekMs != null && mounted) {
        final ms = _pendingMainSeekMs!;
        _pendingMainSeekMs = null;
        final ctrl = _previewVideoController;
        if (ctrl == null || !ctrl.value.isInitialized || _isLiveFullPreviewPlaying) {
          break;
        }
        await ctrl.seekTo(Duration(milliseconds: ms));
      }
    } catch (_) {
    } finally {
      _isMainSeekBusy = false;
      if (_pendingMainSeekMs != null && mounted) {
        _drainMainSeekQueue();
      }
    }
  }

  void _queuePipSeek(int targetMs) {
    _pendingPipSeekMs = targetMs;
    if (_isPipSeekBusy) return;
    _drainPipSeekQueue();
  }

  Future<void> _drainPipSeekQueue() async {
    if (_isPipSeekBusy) return;
    _isPipSeekBusy = true;
    try {
      while (_pendingPipSeekMs != null && mounted) {
        final ms = _pendingPipSeekMs!;
        _pendingPipSeekMs = null;
        final ctrl = _pipVideoController;
        if (ctrl == null || !ctrl.value.isInitialized || _isLiveFullPreviewPlaying) {
          break;
        }
        await ctrl.seekTo(Duration(milliseconds: ms));
      }
    } catch (_) {
    } finally {
      _isPipSeekBusy = false;
      if (_pendingPipSeekMs != null && mounted) {
        _drainPipSeekQueue();
      }
    }
  }

  Future<void> _syncNativePreviewToPlayhead({bool forceReload = false}) async {
    if (_timelineClips.isEmpty) {
      await _previewVideoController?.dispose();
      _previewVideoController = null;
      _previewLoadedPath = null;
      if (mounted) setState(() {});
      return;
    }

    final resolved = _resolvePlayheadClip();
    final clip = _timelineClips[resolved.index];
    _livePreviewClipIdx = resolved.index;
    _selectedClipIndex = resolved.index;

    if (!_isLiveFullPreviewPlaying && _pipVideoController != null && _pipVideoController!.value.isInitialized) {
      final pipDurMs = math.max(100, _pipVideoController!.value.duration.inMilliseconds);
      final pipTargetMs = ((_playheadSec * 1000).round()) % pipDurMs;
      _queuePipSeek(pipTargetMs);
    }

    if (clip.isImage) {
      if (_previewVideoController != null && _previewVideoController!.value.isPlaying) {
        await _previewVideoController!.pause();
      }
      if (mounted) setState(() {});
      return;
    }

    final needsInit = forceReload || _previewLoadedPath != clip.path || _previewVideoController == null;
    if (needsInit) {
      if (_isSwitchingMainController && !forceReload) return;
      _isSwitchingMainController = true;
      try {
        await _previewVideoController?.dispose();
        _previewVideoController = VideoPlayerController.file(File(clip.path));
        _previewLoadedPath = clip.path;
        await _previewVideoController!.initialize();
        await _previewVideoController!.setVolume(clip.volume);
      } finally {
        _isSwitchingMainController = false;
      }
      if (mounted) setState(() {});
    }

    final targetSourceSec = (clip.trimStartSec + resolved.localSec * clip.speed)
        .clamp(clip.trimStartSec, clip.trimEndSec);
    if (!_isLiveFullPreviewPlaying) {
      _queueMainSeek((targetSourceSec * 1000).round());
    }
  }

  Future<void> _refreshPlayheadFilmstrip() async {
    if (_timelineClips.isEmpty) {
      if (mounted) setState(() => _timelineThumbFrames = []);
      return;
    }
    final frames = <String>[];
    final perClipCount = _timelineClips.length == 1 ? 10 : (_timelineClips.length <= 3 ? 4 : 2);
    for (final c in _timelineClips) {
      final f = await VideoEngineService.extractFilmstrip(
        c.path,
        startSec: c.trimStartSec,
        durationSec: math.max(0.5, c.activeSourceSpanSec),
        count: perClipCount,
      );
      frames.addAll(f);
    }
    if (mounted) {
      setState(() => _timelineThumbFrames = frames);
    }
  }

  void _syncLegacyMediaLists() {
    _selectedVideoPaths
      ..clear()
      ..addAll(_timelineClips.map((c) => c.path));
    _selectedVideoNames
      ..clear()
      ..addAll(_timelineClips.map((c) => c.fileName));
    if (_timelineClips.isNotEmpty) {
      _selectedClipIndex = _selectedClipIndex.clamp(0, _timelineClips.length - 1);
      _selectedVideoPath = _timelineClips.first.path;
      _selectedVideoName = _timelineClips.first.fileName;
      _selectedVideoDuration = _timelineClips.fold<double>(0.0, (s, c) => s + c.effectiveDurationSec);
      _playheadSec = _playheadSec.clamp(0.0, math.max(0.1, _selectedVideoDuration));
    } else {
      _selectedClipIndex = 0;
      _selectedVideoPath = null;
      _selectedVideoName = null;
      _selectedVideoDuration = 0.0;
      _playheadSec = 0.0;
    }
  }

  Future<void> _pickVideo() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['mp4', 'mov', 'mkv', 'avi', 'webm', 'jpg', 'jpeg', 'png', 'webp'],
      allowMultiple: true,
    );

    if (result != null && result.files.isNotEmpty) {
      final validFiles = result.files.where((f) => f.path != null).toList();
      if (validFiles.isNotEmpty) {
        _pushUndoState();
        for (final f in validFiles) {
          final path = f.path!;
          final isImg = TimelineClip.isImagePath(path);
          double dur = 4.0;
          if (!isImg) {
            final probed = await VideoEngineService.getDuration(path);
            dur = probed > 0.2 ? probed : 4.0;
          }
          _timelineClips.add(TimelineClip(
            id: '${DateTime.now().microsecondsSinceEpoch}_${_timelineClips.length}',
            path: path,
            isImage: isImg,
            sourceDurationSec: dur,
          ));
        }
        setState(() {
          _syncLegacyMediaLists();
        });
        LocalVideoServer.setVideoPath(_selectedVideoPath);
        _syncConfigToWeb();
        await _syncNativePreviewToPlayhead(forceReload: true);
        _refreshPlayheadFilmstrip();
      }
    }
  }

  void _removeVideoAt(int index) {
    if (index >= 0 && index < _timelineClips.length) {
      _pushUndoState();
      setState(() {
        _timelineClips.removeAt(index);
        _syncLegacyMediaLists();
      });
      LocalVideoServer.setVideoPath(_selectedVideoPath);
      _syncConfigToWeb();
      _syncNativePreviewToPlayhead(forceReload: true);
      _refreshPlayheadFilmstrip();
    }
  }

  void _clearVideo() {
    _pushUndoState();
    _stopFullLivePreview();
    setState(() {
      _timelineClips.clear();
      _timelineThumbFrames = [];
      _syncLegacyMediaLists();
    });
    LocalVideoServer.setVideoPath(null);
    _syncConfigToWeb();
    _syncNativePreviewToPlayhead();
    _refreshPlayheadFilmstrip();
  }

  void _moveClip(int index, int delta) {
    final target = index + delta;
    if (index < 0 || index >= _timelineClips.length || target < 0 || target >= _timelineClips.length) return;
    _pushUndoState();
    setState(() {
      final item = _timelineClips.removeAt(index);
      _timelineClips.insert(target, item);
      _selectedClipIndex = target;
      _syncLegacyMediaLists();
    });
    LocalVideoServer.setVideoPath(_selectedVideoPath);
    _syncConfigToWeb();
    _syncNativePreviewToPlayhead(forceReload: true);
  }

  Future<void> _cropClipAt(int index) async {
    if (index < 0 || index >= _timelineClips.length) return;
    final clip = _timelineClips[index];
    final result = await showDialog<Rect>(
      context: context,
      builder: (_) => MediaCropDialog(clip: clip),
    );
    if (result != null && mounted) {
      _pushUndoState();
      setState(() {
        clip.cropRect = result;
      });
    }
  }

  /// Splits the clip exactly at the current InShot Playhead position!
  void _splitClipAt(int index) {
    if (_timelineClips.isEmpty) return;
    final resolved = _resolvePlayheadClip();
    final targetIdx = resolved.index;
    final clip = _timelineClips[targetIdx];
    final splitOffset = resolved.localSec;

    if (clip.playbackDurationSec <= 0.6) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Clip is too short to split.')),
      );
      return;
    }
    if (splitOffset < 0.25 || splitOffset > clip.playbackDurationSec - 0.25) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Move the Playhead slider inside the clip where you want to split!')),
      );
      return;
    }
    _pushUndoState();
    final parts = clip.splitAt(splitOffset);
    if (parts.length == 2) {
      setState(() {
        _timelineClips.removeAt(targetIdx);
        _timelineClips.insertAll(targetIdx, parts);
        _selectedClipIndex = targetIdx + 1;
        _syncLegacyMediaLists();
      });
      _refreshPlayheadFilmstrip();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('✂️ Split at ${_playheadSec.toStringAsFixed(1)}s!'),
          duration: const Duration(seconds: 1),
        ),
      );
    }
  }

  void _toggleFreezeAt(int index) {
    if (index < 0 || index >= _timelineClips.length) return;
    _pushUndoState();
    setState(() {
      final clip = _timelineClips[index];
      clip.freezeDurationSec = clip.freezeDurationSec > 0.1 ? 0.0 : 2.0;
      _syncLegacyMediaLists();
    });
  }

  Future<void> _editClipProperties(int index) async {
    if (index < 0 || index >= _timelineClips.length) return;
    final clip = _timelineClips[index];
    final res = await showDialog<MediaTrimResult>(
      context: context,
      builder: (_) => MediaTrimDialog(clip: clip),
    );
    if (res != null && mounted) {
      _pushUndoState();
      setState(() {
        clip.trimStartSec = res.trimStart;
        clip.trimEndSec = res.trimEnd;
        clip.speed = res.speed;
        clip.volume = res.volume;
        _syncLegacyMediaLists();
      });
      _syncNativePreviewToPlayhead();
      _refreshPlayheadFilmstrip();
    }
  }

  Future<void> _showPipAdjustDialog() async {
    if (_pipLayerPath == null) return;
    _pushUndoState();
    // BottomSheet with transparent barrier so the live Monitor stays visible while adjusting!
    await showModalBottomSheet(
      context: context,
      barrierColor: Colors.transparent,
      backgroundColor: const Color(0xEE111827),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModalState) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const Icon(Icons.layers, color: Colors.purpleAccent, size: 18),
                      const SizedBox(width: 8),
                      const Expanded(
                        child: Text('Adjust PiP Position & Size (Watch Monitor Live)',
                            style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 13)),
                      ),
                      TextButton(
                        onPressed: () => Navigator.pop(ctx),
                        child: const Text('Done', style: TextStyle(color: Colors.amber, fontWeight: FontWeight.bold)),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      _pipPresetChip('Top-Right', 0.68, 0.16, 0.28, 0.28, setModalState),
                      _pipPresetChip('Top-Left', 0.04, 0.16, 0.28, 0.28, setModalState),
                      _pipPresetChip('Side-Right', 0.64, 0.22, 0.34, 0.45, setModalState),
                      _pipPresetChip('Side-Left', 0.02, 0.22, 0.34, 0.45, setModalState),
                      _pipPresetChip('Bottom-Right', 0.68, 0.46, 0.28, 0.26, setModalState),
                    ],
                  ),
                  const SizedBox(height: 8),
                  _pipSliderRow('Left ↔ Right', _pipX, 0.0, 0.85, (v) {
                    setModalState(() => _pipX = v.clamp(0.0, 1.0 - _pipW));
                    setState(() {});
                  }),
                  _pipSliderRow('Top ↕ Bottom', _pipY, 0.0, 0.85, (v) {
                    setModalState(() => _pipY = v.clamp(0.0, 1.0 - _pipH));
                    setState(() {});
                  }),
                  _pipSliderRow('Width', _pipW, 0.12, 0.70, (v) {
                    setModalState(() {
                      _pipW = v;
                      _pipX = _pipX.clamp(0.0, 1.0 - _pipW);
                    });
                    setState(() {});
                  }),
                  _pipSliderRow('Height', _pipH, 0.12, 0.70, (v) {
                    setModalState(() {
                      _pipH = v;
                      _pipY = _pipY.clamp(0.0, 1.0 - _pipH);
                    });
                    setState(() {});
                  }),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _pipPresetChip(String label, double x, double y, double w, double h, StateSetter setModalState) {
    return ActionChip(
      label: Text(label, style: const TextStyle(color: Colors.white, fontSize: 11)),
      backgroundColor: Colors.white12,
      onPressed: () {
        setModalState(() {
          _pipW = w;
          _pipH = h;
          _pipX = x;
          _pipY = y;
        });
        setState(() {});
      },
    );
  }

  Widget _pipSliderRow(String label, double val, double min, double max, ValueChanged<double> onChanged) {
    return Row(
      children: [
        SizedBox(
          width: 82,
          child: Text('$label (${(val * 100).round()}%)', style: const TextStyle(color: Colors.white70, fontSize: 11)),
        ),
        Expanded(
          child: Slider(
            value: val.clamp(min, max),
            min: min,
            max: max,
            activeColor: Colors.purpleAccent,
            onChanged: onChanged,
          ),
        ),
      ],
    );
  }

  Future<void> _pickPipLayer() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['mp4', 'mov', 'mkv', 'webm', 'jpg', 'jpeg', 'png', 'webp'],
      allowMultiple: false,
    );
    if (result != null && result.files.isNotEmpty && result.files.first.path != null) {
      final path = result.files.first.path!;
      _pushUndoState();
      await _pipVideoController?.dispose();
      _pipVideoController = null;
      if (!TimelineClip.isImagePath(path)) {
        final pc = VideoPlayerController.file(File(path));
        await pc.initialize();
        await pc.setLooping(true);
        await pc.setVolume(0.0);
        _pipVideoController = pc;
      }
      if (mounted) {
        setState(() {
          _pipLayerPath = path;
          _pipLayerName = result.files.first.name;
        });
      }
    }
  }

  void _clearPipLayer() {
    _pushUndoState();
    _pipVideoController?.dispose();
    _pipVideoController = null;
    setState(() {
      _pipLayerPath = null;
      _pipLayerName = null;
    });
  }

  void _stopFullLivePreview() {
    _livePreviewTimer?.cancel();
    _livePreviewTimer = null;
    _voicePreviewPlayer?.pause();
    _previewVideoController?.pause();
    _pipVideoController?.pause();
    if (mounted) {
      setState(() {
        _isLiveFullPreviewPlaying = false;
        _isPlayingVoicePreview = false;
      });
    }
  }

  Future<void> _toggleFullLivePreview({bool withVoice = true}) async {
    if (_isLiveFullPreviewPlaying) {
      _stopFullLivePreview();
      return;
    }

    if (_timelineClips.isEmpty && (!withVoice || _scriptController.text.trim().isEmpty)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Add at least 1 clip/photo to preview.')),
      );
      return;
    }

    if (withVoice &&
        (_selectedAudioPath == null || !File(_selectedAudioPath!).existsSync()) &&
        _scriptController.text.trim().isNotEmpty &&
        _selectedVoice.startsWith('fish:') &&
        _fishApiToken.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Fish Audio API Token set nahi hai — Settings me token dalein (ya Edge voice chunein).'),
          backgroundColor: Colors.amber,
        ),
      );
      _showFishSettingsDialog();
      return;
    }

    setState(() => _isLoadingLiveFullPreview = true);
    try {
      String? audioPath;
      if (withVoice) {
        audioPath = _selectedAudioPath;
        if ((audioPath == null || !File(audioPath).existsSync()) &&
            _scriptController.text.trim().isNotEmpty) {
          audioPath = await TtsService.generateSpeech(
            text: _scriptController.text.trim(),
            voice: _selectedVoice,
            speed: _ttsSpeed,
            fishApiKey: _fishApiToken,
          );
        }

        if (audioPath != null && File(audioPath).existsSync()) {
          _voicePreviewPlayer?.dispose();
          _voicePreviewPlayer = VideoPlayerController.file(File(audioPath));
          await _voicePreviewPlayer!.initialize();
          final int maxAudioMs = math.max(0, _voicePreviewPlayer!.value.duration.inMilliseconds - 100);
          final int audioSeekMs = (_playheadSec * 1000).round().clamp(0, maxAudioMs).toInt();
          await _voicePreviewPlayer!.seekTo(Duration(milliseconds: audioSeekMs));
          await _voicePreviewPlayer!.play();
        }
      }

      if (_timelineClips.isNotEmpty) {
        // If playhead is already at the very end, restart from 0
        if (_playheadSec >= _selectedVideoDuration - 0.15) {
          _playheadSec = 0.0;
        }
        final resolved0 = _resolvePlayheadClip();
        final clip0 = _timelineClips[resolved0.index];
        await _syncNativePreviewToPlayhead();
        if (!clip0.isImage && _previewVideoController != null && _previewVideoController!.value.isInitialized) {
          final targetMs = ((clip0.trimStartSec + resolved0.localSec * clip0.speed) * 1000).round();
          await _previewVideoController!.seekTo(Duration(milliseconds: targetMs));
          await _previewVideoController!.setPlaybackSpeed(clip0.speed.clamp(0.5, 2.0));
          await _previewVideoController!.play();
        }
        if (_pipVideoController != null && _pipVideoController!.value.isInitialized) {
          await _pipVideoController!.play();
        }
      }

      setState(() {
        _isLiveFullPreviewPlaying = true;
        _isPlayingVoicePreview = withVoice && audioPath != null;
      });

      _livePreviewTimer?.cancel();
      _livePreviewTimer = Timer.periodic(const Duration(milliseconds: 100), (t) async {
        if (!mounted || !_isLiveFullPreviewPlaying) {
          t.cancel();
          return;
        }
        final totalLoop = _timelineClips.fold<double>(0.0, (s, c) => s + c.effectiveDurationSec);
        bool wrapped = false;
        setState(() {
          _playheadSec += 0.1;
          if (totalLoop > 0 && _playheadSec >= totalLoop) {
            _playheadSec = 0.0;
            wrapped = true;
          }
        });

        if (_timelineClips.isNotEmpty) {
          final prevIdx = _livePreviewClipIdx;
          final resolved = _resolvePlayheadClip();
          if (resolved.index != prevIdx || wrapped) {
            await _syncNativePreviewToPlayhead(forceReload: resolved.index != prevIdx);
            final newClip = _timelineClips[resolved.index];
            if (!newClip.isImage && _previewVideoController != null && _previewVideoController!.value.isInitialized) {
              await _previewVideoController!.seekTo(Duration(milliseconds: (newClip.trimStartSec * 1000).round()));
              await _previewVideoController!.setPlaybackSpeed(newClip.speed.clamp(0.5, 2.0));
              await _previewVideoController!.play();
            }
          }
        }

        if (withVoice) {
          final vp = _voicePreviewPlayer;
          if (vp != null && vp.value.isInitialized) {
            if (vp.value.position >= vp.value.duration && vp.value.duration > Duration.zero) {
              _stopFullLivePreview();
            }
          }
        }
      });
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Live Preview Error: $e'), backgroundColor: Colors.redAccent),
        );
      }
    } finally {
      if (mounted) setState(() => _isLoadingLiveFullPreview = false);
    }
  }

  Future<void> _pickIntroVideo() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.video,
      allowMultiple: false,
    );
    if (result != null && result.files.single.path != null) {
      setState(() {
        _introVideoPath = result.files.single.path!;
        _introVideoName = result.files.single.name;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('चैनल Intro Stinger क्लिप चुनी गई! (शुरुआत में फुल स्क्रीन चलेगी)')),
      );
    }
  }

  void _clearIntroVideo() {
    setState(() {
      _introVideoPath = null;
      _introVideoName = null;
    });
  }

  Future<void> _pickOutroVideo() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.video,
      allowMultiple: false,
    );
    if (result != null && result.files.single.path != null) {
      setState(() {
        _outroVideoPath = result.files.single.path!;
        _outroVideoName = result.files.single.name;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('चैनल Outro Stinger क्लिप चुनी गई! (अंत में फुल स्क्रीन चलेगी)')),
      );
    }
  }

  void _clearOutroVideo() {
    setState(() {
      _outroVideoPath = null;
      _outroVideoName = null;
    });
  }

  Future<void> _pickLogo() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.image,
      allowMultiple: false,
    );

    if (result != null && result.files.single.path != null) {
      final path = result.files.single.path!;
      final bytes = await File(path).readAsBytes();
      final base64String = base64Encode(bytes);
      final mime = path.toLowerCase().endsWith('.png') ? 'image/png' : 'image/jpeg';
      setState(() {
        _selectedLogoPath = path;
        _selectedLogoBase64 = 'data:$mime;base64,$base64String';
        _config.customLogoPath = path;
      });
      _syncConfigToWeb();
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('कस्टम चैनल लोगो लोड हुआ!')),
      );
    }
  }

  void _resetLogo() {
    setState(() {
      _selectedLogoPath = null;
      _selectedLogoBase64 = null;
      _config.customLogoPath = null;
    });
    _syncConfigToWeb();
  }

  Future<void> _pickAudio() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.audio,
      allowMultiple: false,
    );

    if (result != null && result.files.single.path != null) {
      setState(() {
        _selectedAudioPath = result.files.single.path!;
        _selectedAudioName = result.files.single.name;
      });
    }
  }

  Future<void> _generateScript() async {
    setState(() {
      _isProcessing = true;
      _progressStatus = "AI न्यूज़ बुलेटिन और स्क्रिप्ट तैयार कर रहा है...";
    });

    try {
      final bundle = await AiService.generateNewsBroadcastPackage(
        topic: _topicController.text,
        apiKey: _apiKeyController.text.trim(),
        provider: _selectedAiProvider,
        model: _selectedAiModel,
        includeEmotionTags: _selectedVoice.startsWith('fish:'),
      );

      setState(() {
        _headlineController.text = bundle.headline;
        _subHeadlineController.text = bundle.subHeadline;
        _tickerController.text = bundle.ticker;
        _scriptController.text = bundle.script;
      });

      _syncConfigToWeb();
      await _saveSettings();

      if (mounted) {
        final modeLabel = bundle.detectedMode == 'script'
            ? '✍️ Script Detected -> News Bulletin Style में Polish की गई!'
            : '🧠 Knowledge Detected -> पूरी News Script तैयार हो गई!';
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(modeLabel),
            backgroundColor: Colors.green,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('AI Generation Info: $e')),
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _isProcessing = false;
          _progressStatus = "";
        });
      }
    }
  }

  Future<void> _saveVideoToDownloads() async {
    if (_finalVideoPath == null || !File(_finalVideoPath!).existsSync()) return;
    try {
      Directory? targetDir;
      if (Platform.isAndroid) {
        targetDir = Directory('/storage/emulated/0/Download/ShreeNews');
        if (!targetDir.existsSync()) {
          targetDir.createSync(recursive: true);
        }
      } else {
        targetDir = await getApplicationDocumentsDirectory();
      }

      final fileName = 'ShreeNews_${DateTime.now().millisecondsSinceEpoch}.mp4';
      final destPath = '${targetDir.path}/$fileName';
      await File(_finalVideoPath!).copy(destPath);

      // Trigger Android MediaScanner to immediately index video in phone Gallery (single location save)
      if (Platform.isAndroid) {
        try {
          const channel = MethodChannel('com.shreenews.studio/media_scanner');
          await channel.invokeMethod('scanFile', {'path': destPath});
        } catch (_) {}
      }

      if (mounted) {
        showDialog(
          context: context,
          builder: (ctx) => AlertDialog(
            backgroundColor: const Color(0xFF111827),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            title: const Row(
              children: [
                Icon(Icons.check_circle, color: Colors.greenAccent),
                SizedBox(width: 8),
                Text('Video Saved to Gallery!', style: TextStyle(color: Colors.white, fontSize: 16)),
              ],
            ),
            content: Text(
              'वीडियो आपके फोन के Gallery और Downloads/ShreeNews फोल्डर में सुरक्षित सेव हो गई है:\n\n$destPath',
              style: const TextStyle(color: Colors.white70, fontSize: 13),
            ),
            actions: [
              TextButton(
                onPressed: () {
                  Navigator.pop(ctx);
                  OpenFile.open(destPath);
                },
                child: const Text('OPEN SAVED VIDEO',
                    style: TextStyle(color: Colors.greenAccent, fontWeight: FontWeight.bold)),
              ),
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('OK', style: TextStyle(color: Colors.white)),
              ),
            ],
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Save error: $e')),
        );
      }
    }
  }

  Future<void> _generateBroadcastVideo() async {
    if (_selectedVideoPath == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('कृपया Step 1 में बैकग्राउंड वीडियो फ़ाइल चुनें!'),
          backgroundColor: Colors.redAccent,
        ),
      );
      return;
    }

    if (_audioMode == "upload" && _selectedAudioPath == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('कृपया Step 2 में ऑडियो फ़ाइल चुनें!'),
          backgroundColor: Colors.redAccent,
        ),
      );
      return;
    }

    bool proceedWithoutVoice = false;
    if (_audioMode == "tts" && _scriptController.text.trim().isEmpty) {
      final proceed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: const Color(0xFF111827),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          title: const Row(
            children: [
              Icon(Icons.info_outline, color: Colors.amber, size: 24),
              SizedBox(width: 8),
              Text('No Voiceover Script', style: TextStyle(color: Colors.white, fontSize: 16)),
            ],
          ),
          content: const Text(
            'You have not added any news voiceover script. Would you like to proceed and generate the broadcast video without voiceover (footage audio only)?',
            style: TextStyle(color: Colors.white70, fontSize: 13, height: 1.4),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel', style: TextStyle(color: Colors.white60)),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFFDC2626),
                foregroundColor: Colors.white,
              ),
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Proceed Without Voice', style: TextStyle(fontWeight: FontWeight.bold)),
            ),
          ],
        ),
      );

      if (proceed != true) return;
      proceedWithoutVoice = true;
    }

    setState(() {
      _isProcessing = true;
      _progressValue = 0.05;
      _progressStatus = "Preparing TV newsroom pipeline...";
      _finalVideoPath = null;
    });

    try {
      String? mainAudioPath;
      String? outroAudioPath;

      if (_audioMode == "tts") {
        if (!proceedWithoutVoice && _scriptController.text.trim().isNotEmpty) {
          setState(() {
            _progressValue = 0.15;
            _progressStatus = "Synthesizing AI anchor voiceover...";
          });

          mainAudioPath = await TtsService.generateSpeech(
            text: _scriptController.text.trim(),
            voice: _selectedVoice,
            speed: _ttsSpeed,
            fishApiKey: _fishApiToken,
          );

          if (_config.audioMixMode == "intro_then_ground_outro" &&
              _outroController.text.trim().isNotEmpty) {
            setState(() {
              _progressValue = 0.25;
              _progressStatus = "Synthesizing anchor outro conclusion...";
            });
            outroAudioPath = await TtsService.generateSpeech(
              text: _outroController.text.trim(),
              voice: _selectedVoice,
              speed: _ttsSpeed,
              fishApiKey: _fishApiToken,
            );
          }
        }
      } else {
        mainAudioPath = _selectedAudioPath;
      }

      setState(() {
        _progressValue = 0.35;
        _progressStatus = "Compositing broadcast graphics overlays...";
      });

      final isVertical = _config.aspectRatio == "9:16";
      final targetW = isVertical ? 720 : 1280;
      final targetH = isVertical ? 1280 : 720;

      final overlayPath = await OverlayRendererService.generateOverlay(
        config: _config,
        targetWidth: targetW,
        targetHeight: targetH,
        customLogoPath: _selectedLogoPath,
        renderTickerText: false,
        renderSubHeadlineText: !OverlayRendererService.shouldScrollSubHeadline(_config),
      );

      final outputPath = await VideoEngineService.renderVideo(
        videoPath: _selectedVideoPath!,
        videoPaths: _selectedVideoPaths,
        timelineClips: _timelineClips,
        mainOffsetX: _mainOffsetX,
        mainOffsetY: _mainOffsetY,
        pipVideoPath: _pipLayerPath,
        pipX: _pipX,
        pipY: _pipY,
        pipW: _pipW,
        pipH: _pipH,
        audioPath: mainAudioPath,
        overlayPath: overlayPath,
        config: _config,
        outroAudioPath: outroAudioPath,
        introVideoPath: _introVideoPath,
        outroVideoPath: _outroVideoPath,
        onProgress: (p, status) {
          if (mounted) {
            setState(() {
              _progressValue = p;
              _progressStatus = status;
            });
          }
        },
      );

      setState(() {
        _finalVideoPath = outputPath;
        _progressValue = 1.0;
        _progressStatus = "Complete!";
      });

      _finalVideoPlayerController?.dispose();
      _finalVideoPlayerController = VideoPlayerController.file(File(outputPath))
        ..initialize().then((_) {
          if (mounted) setState(() {});
        });

      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('🎉 HD ब्रॉडकास्ट वीडियो सफलतापूर्वक तैयार हो गया!'),
          backgroundColor: Colors.green,
        ),
      );
    } catch (e) {
      showDialog(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: const Color(0xFF111827),
          title: const Text('Rendering Error', style: TextStyle(color: Colors.redAccent)),
          content: SingleChildScrollView(
            child: Text('$e', style: const TextStyle(color: Colors.white70, fontSize: 12)),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('OK', style: TextStyle(color: Colors.white)),
            ),
          ],
        ),
      );
    } finally {
      if (mounted) {
        setState(() {
          _isProcessing = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final isVertical = _config.aspectRatio == "9:16";
    final monitorRatio = isVertical ? (9 / 16) : (16 / 9);

    return Scaffold(
      backgroundColor: const Color(0xFF070B14),
      appBar: AppBar(
        backgroundColor: const Color(0xFF0D1322),
        elevation: 2,
        title: Row(
          children: const [
            Text(
              'SHREE NEWS ',
              style: TextStyle(fontWeight: FontWeight.w900, color: Colors.white, fontSize: 18),
            ),
            Text(
              '24x7',
              style: TextStyle(fontWeight: FontWeight.w900, color: Colors.redAccent, fontSize: 18),
            ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: 'Undo',
            icon: Icon(Icons.undo, color: _undoStack.isNotEmpty ? Colors.white : Colors.white24),
            onPressed: _undoStack.isNotEmpty ? _undo : null,
          ),
          IconButton(
            tooltip: 'Redo',
            icon: Icon(Icons.redo, color: _redoStack.isNotEmpty ? Colors.white : Colors.white24),
            onPressed: _redoStack.isNotEmpty ? _redo : null,
          ),
          IconButton(
            tooltip: 'Refresh Preview',
            icon: const Icon(Icons.refresh, color: Colors.white70),
            onPressed: _refreshStudio,
          ),
          IconButton(
            tooltip: 'Fish Audio & Voice Settings',
            icon: Icon(
              Icons.settings,
              color: _fishApiToken.trim().isNotEmpty ? Colors.amberAccent : Colors.white70,
            ),
            onPressed: _showFishSettingsDialog,
          ),
        ],
      ),
      body: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color(0xFF060913), Color(0xFF0B1222)],
          ),
        ),
        child: Column(
          children: [
            // PINNED INSHOT-STYLE LIVE MONITOR (Always visible even when opening tabs/PiP sheet!)
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 8, 10, 6),
              child: _buildMonitorCard(monitorRatio, isVertical),
            ),

            // SLEEK 4-TAB INSHOT TOOLBAR
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              child: Container(
                padding: const EdgeInsets.all(4),
                decoration: BoxDecoration(
                  color: const Color(0xFF111827),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: const Color(0xFF26344E)),
                  boxShadow: [
                    BoxShadow(color: Colors.black.withOpacity(0.35), blurRadius: 8, offset: const Offset(0, 3)),
                  ],
                ),
                child: Row(
                  children: [
                    _buildStudioTab(0, Icons.movie_creation_outlined, 'Media'),
                    _buildStudioTab(1, Icons.mic_none, 'Voice/AI'),
                    _buildStudioTab(2, Icons.newspaper, 'Banner'),
                    _buildStudioTab(3, Icons.rocket_launch_outlined, 'Export'),
                  ],
                ),
              ),
            ),

            const SizedBox(height: 8),

            // INDEPENDENT SCROLLABLE TAB CONTENT
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(10, 0, 10, 28),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (_activeStudioTab == 0) _buildStep1Card(),
                    if (_activeStudioTab == 1) _buildStep2Card(),
                    if (_activeStudioTab == 2) _buildStep3Card(isVertical),
                    if (_activeStudioTab == 3) ...[
                      _buildStep4Card(),
                      const SizedBox(height: 12),
                      _buildGenerateSection(),
                    ],
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // Monitor Card (Pinned at top with Live Drag + InShot Vertical-Line Filmstrip Scrubber)
  Widget _buildMonitorCard(double monitorRatio, bool isVertical) {
    return Container(
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF141D30), Color(0xFF0E1525)],
        ),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFF2A3956)),
        boxShadow: [
          BoxShadow(color: Colors.black.withOpacity(0.4), blurRadius: 10, offset: const Offset(0, 4)),
        ],
      ),
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Row(
                children: [
                  const Text(
                    'Live Monitor',
                    style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 13),
                  ),
                  if (_mainOffsetX.abs() > 0.01 || _mainOffsetY.abs() > 0.01) ...[
                    const SizedBox(width: 6),
                    InkWell(
                      onTap: () {
                        _pushUndoState();
                        setState(() {
                          _mainOffsetX = 0.0;
                          _mainOffsetY = 0.0;
                        });
                      },
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                          color: Colors.amber.withOpacity(0.18),
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: const Text('Center Video', style: TextStyle(color: Colors.amber, fontSize: 9, fontWeight: FontWeight.bold)),
                      ),
                    ),
                  ],
                ],
              ),
              Row(
                children: [
                  // Quick Anchor Voice Preview Toggle Pill
                  InkWell(
                    onTap: _isLoadingLiveFullPreview ? null : () => _toggleFullLivePreview(withVoice: true),
                    borderRadius: BorderRadius.circular(6),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                      margin: const EdgeInsets.only(right: 6),
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          colors: (_isLiveFullPreviewPlaying && _isPlayingVoicePreview)
                              ? [const Color(0xFFE11D48), const Color(0xFFBE123C)]
                              : [const Color(0xFF2563EB), const Color(0xFF1D4ED8)],
                        ),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (_isLoadingLiveFullPreview)
                            const SizedBox(
                              width: 11,
                              height: 11,
                              child: CircularProgressIndicator(strokeWidth: 1.8, color: Colors.white),
                            )
                          else
                            Icon(
                              (_isLiveFullPreviewPlaying && _isPlayingVoicePreview)
                                  ? Icons.stop
                                  : Icons.record_voice_over,
                              size: 12,
                              color: Colors.white,
                            ),
                          const SizedBox(width: 4),
                          Text(
                            (_isLiveFullPreviewPlaying && _isPlayingVoicePreview) ? 'Stop Voice' : '+Voice',
                            style: const TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.bold),
                          ),
                        ],
                      ),
                    ),
                  ),
                  InkWell(
                    onTap: () => _setAspectRatio(isVertical ? "16:9" : "9:16"),
                    borderRadius: BorderRadius.circular(6),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          colors: isVertical
                              ? [const Color(0xFFF59E0B).withOpacity(0.25), const Color(0xFFD97706).withOpacity(0.15)]
                              : [const Color(0xFFE11D48).withOpacity(0.25), const Color(0xFF9F1239).withOpacity(0.15)],
                        ),
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(
                          color: isVertical ? Colors.amber : Colors.redAccent,
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            isVertical ? '9:16 VERTICAL' : '16:9 LANDSCAPE',
                            style: TextStyle(
                              color: isVertical ? Colors.amber : Colors.redAccent,
                              fontSize: 10,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          const SizedBox(width: 3),
                          Icon(
                            Icons.swap_horiz,
                            size: 13,
                            color: isVertical ? Colors.amber : Colors.redAccent,
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 8),

          // Live WebView + Native Drag/Crop Monitor (NO black background!)
          Center(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: Container(
                color: const Color(0xFF3A0308),
                constraints: BoxConstraints(
                  maxHeight: isVertical ? 245 : 192,
                ),
                child: AspectRatio(
                  aspectRatio: monitorRatio,
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      if (_currentPreviewWidth != constraints.maxWidth ||
                          _currentPreviewHeight != constraints.maxHeight) {
                        _currentPreviewWidth = constraints.maxWidth;
                        _currentPreviewHeight = constraints.maxHeight;
                        WidgetsBinding.instance.addPostFrameCallback((_) {
                          _syncConfigToWeb();
                        });
                      }

                      if (_timelineClips.isEmpty) {
                        return WebViewWidget(controller: _webViewController);
                      }

                      final monW = constraints.maxWidth;
                      final monH = constraints.maxHeight;
                      final resolved = _resolvePlayheadClip();
                      final activeClip = _timelineClips[resolved.index];

                      // Exact video frame box matching export 1:1 (including user drag offset!)
                      double frameL, frameT, frameW, frameH;
                      if (_config.frameScale >= 250.0) {
                        frameL = 0;
                        frameT = 0;
                        frameW = monW;
                        frameH = monH;
                      } else if (!isVertical) {
                        final layout = OverlayRendererService.calculateFrameLayout(_config);
                        frameL = (layout.x * (monW / 1920.0)) + (_mainOffsetX * monW);
                        frameT = (layout.y * (monH / 1080.0)) + (_mainOffsetY * monH);
                        frameW = layout.w * (monW / 1920.0);
                        frameH = layout.h * (monH / 1080.0);
                      } else {
                        // Exact 9:16 Portrait box matching bhopal-news-bulletin.html 1:1
                        final scaleVal = _config.frameScale;
                        final double topBound = _config.enableTopBar ? 340.0 : 20.0;
                        final double bottomBound = _config.enableTicker ? 1150.0 : 1372.0;
                        final double availH = bottomBound - topBound;
                        final double centerY = (topBound + bottomBound) / 2.0;
                        const double stdW = 898.0;
                        final double stdH = math.min(717.0, availH * 0.88);
                        double fw, fh;
                        if (scaleVal >= 100.0) {
                          final t = math.min(1.0, (scaleVal - 100.0) / 150.0);
                          fw = stdW + (941.0 - stdW) * t;
                          fh = stdH + (availH - stdH) * t;
                        } else {
                          final sc = math.max(0.5, scaleVal / 100.0);
                          fw = stdW * sc;
                          fh = stdH * sc;
                        }
                        final fx = (941.0 - fw) / 2.0;
                        final fy = centerY - (fh / 2.0);
                        frameL = (fx * (monW / 941.0)) + (_mainOffsetX * monW);
                        frameT = (fy * (monH / 1672.0)) + (_mainOffsetY * monH);
                        frameW = fw * (monW / 941.0);
                        frameH = fh * (monH / 1672.0);
                      }

                      final crop = activeClip.cropRect;
                      final mediaFit = _config.frameScale >= 250.0 ? BoxFit.cover : BoxFit.contain;

                      Widget applyCropExact(Widget rawChild) {
                        if (!activeClip.hasCrop) return rawChild;
                        final cw = crop.width.clamp(0.15, 1.0);
                        final ch = crop.height.clamp(0.15, 1.0);
                        final ax = cw >= 0.999 ? 0.0 : ((crop.left / (1.0 - cw)) * 2.0 - 1.0).clamp(-1.0, 1.0);
                        final ay = ch >= 0.999 ? 0.0 : ((crop.top / (1.0 - ch)) * 2.0 - 1.0).clamp(-1.0, 1.0);
                        return ClipRect(
                          child: Align(
                            alignment: Alignment(ax, ay),
                            widthFactor: cw,
                            heightFactor: ch,
                            child: rawChild,
                          ),
                        );
                      }

                      Widget mediaWidget;
                      if (activeClip.isImage) {
                        mediaWidget = FittedBox(
                          fit: mediaFit,
                          child: applyCropExact(Image.file(File(activeClip.path))),
                        );
                      } else if (_previewVideoController != null && _previewVideoController!.value.isInitialized) {
                        final ar = _previewVideoController!.value.aspectRatio > 0
                            ? _previewVideoController!.value.aspectRatio
                            : (16 / 9);
                        mediaWidget = FittedBox(
                          fit: mediaFit,
                          child: applyCropExact(
                            SizedBox(
                              width: 300.0 * ar,
                              height: 300.0,
                              child: VideoPlayer(_previewVideoController!),
                            ),
                          ),
                        );
                      } else {
                        mediaWidget = const Center(child: CircularProgressIndicator(color: Colors.amber));
                      }

                      return Stack(
                        fit: StackFit.expand,
                        children: [
                          // Layer 1: Background Waves ALWAYS present behind video (zero black!)
                          Image.asset(
                            isVertical ? 'assets/web/waves.png' : 'assets/web/Glossy Red News Waves.png',
                            fit: BoxFit.cover,
                          ),

                          // Layer 2: Draggable Main Video/Photo + Crop inside exact frame
                          Positioned(
                            left: frameL,
                            top: frameT,
                            width: frameW,
                            height: frameH,
                            child: GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onPanUpdate: (details) {
                                if (_config.frameScale >= 250.0) return;
                                setState(() {
                                  _mainOffsetX = (_mainOffsetX + details.delta.dx / monW).clamp(-0.45, 0.45);
                                  _mainOffsetY = (_mainOffsetY + details.delta.dy / monH).clamp(-0.45, 0.45);
                                });
                              },
                              child: ClipRect(
                                child: Center(child: mediaWidget),
                              ),
                            ),
                          ),

                          // Layer 3: Transparent News Graphics Overlay (WebView)
                          IgnorePointer(
                            child: WebViewWidget(controller: _webViewController),
                          ),

                          // Layer 4: Draggable PiP Layer (drag anywhere on full canvas!)
                          if (_pipLayerPath != null)
                            Positioned(
                              left: _pipX.clamp(0.0, 1.0 - _pipW) * monW,
                              top: _pipY.clamp(0.0, 1.0 - _pipH) * monH,
                              width: monW * _pipW.clamp(0.10, 0.85),
                              height: monH * _pipH.clamp(0.10, 0.85),
                              child: GestureDetector(
                                behavior: HitTestBehavior.opaque,
                                onPanUpdate: (details) {
                                  setState(() {
                                    _pipX = (_pipX + details.delta.dx / monW).clamp(0.0, 1.0 - _pipW);
                                    _pipY = (_pipY + details.delta.dy / monH).clamp(0.0, 1.0 - _pipH);
                                  });
                                },
                                child: Container(
                                  decoration: BoxDecoration(
                                    border: Border.all(color: Colors.purpleAccent, width: 1.8),
                                    borderRadius: BorderRadius.circular(4),
                                  ),
                                  child: ClipRRect(
                                    borderRadius: BorderRadius.circular(3),
                                    child: TimelineClip.isImagePath(_pipLayerPath!)
                                        ? Image.file(File(_pipLayerPath!), fit: BoxFit.contain)
                                        : (_pipVideoController != null && _pipVideoController!.value.isInitialized
                                            ? Center(
                                                child: AspectRatio(
                                                  aspectRatio: _pipVideoController!.value.aspectRatio > 0
                                                      ? _pipVideoController!.value.aspectRatio
                                                      : (16 / 9),
                                                  child: VideoPlayer(_pipVideoController!),
                                                ),
                                              )
                                            : const Center(
                                                child: SizedBox(
                                                  width: 14,
                                                  height: 14,
                                                  child: CircularProgressIndicator(strokeWidth: 2, color: Colors.purpleAccent),
                                                ),
                                              )),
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
            ),
          ),

          // InShot-Style Filmstrip Timeline with Vertical Line Playhead + Instant Play/Pause + Split
          if (_timelineClips.isNotEmpty) ...[
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
              decoration: BoxDecoration(
                color: const Color(0xFF090E1B),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: const Color(0xFF26344E)),
              ),
              child: Row(
                children: [
                  // Instant Play/Pause (plays raw uploaded clips immediately without waiting for TTS!)
                  InkWell(
                    onTap: () => _toggleFullLivePreview(withVoice: false),
                    borderRadius: BorderRadius.circular(20),
                    child: Container(
                      width: 32,
                      height: 32,
                      decoration: BoxDecoration(
                        color: _isLiveFullPreviewPlaying ? Colors.redAccent : Colors.amber,
                        shape: BoxShape.circle,
                      ),
                      child: Icon(
                        _isLiveFullPreviewPlaying ? Icons.pause : Icons.play_arrow,
                        color: _isLiveFullPreviewPlaying ? Colors.white : Colors.black,
                        size: 20,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    '${_playheadSec.toStringAsFixed(1)}s',
                    style: const TextStyle(color: Colors.amber, fontSize: 10, fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(width: 6),

                  // InShot Continuous Filmstrip + 2px Vertical Playhead Line (NO Material Slider circle!)
                  Expanded(
                    child: LayoutBuilder(
                      builder: (context, stripConstraints) {
                        final totalW = stripConstraints.maxWidth;
                        final maxDur = math.max(0.1, _selectedVideoDuration);
                        final frac = (_playheadSec / maxDur).clamp(0.0, 1.0);
                        final double lineX = (frac * totalW).clamp(0.0, math.max(0.0, totalW - 3.0)).toDouble();

                        void scrubAt(double localDx) {
                          if (_isLiveFullPreviewPlaying) _stopFullLivePreview();
                          final f = (localDx / math.max(1.0, totalW)).clamp(0.0, 1.0);
                          setState(() => _playheadSec = f * maxDur);
                          _syncNativePreviewToPlayhead();
                        }

                        return GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTapDown: (d) => scrubAt(d.localPosition.dx),
                          onHorizontalDragUpdate: (d) => scrubAt(d.localPosition.dx),
                          child: SizedBox(
                            height: 40,
                            child: Stack(
                              alignment: Alignment.centerLeft,
                              children: [
                                ClipRRect(
                                  borderRadius: BorderRadius.circular(6),
                                  child: Container(
                                    height: 34,
                                    width: totalW,
                                    color: const Color(0xFF162033),
                                    child: _timelineThumbFrames.isNotEmpty
                                        ? Row(
                                            crossAxisAlignment: CrossAxisAlignment.stretch,
                                            children: _timelineThumbFrames
                                                .map((p) => Expanded(
                                                      child: Container(
                                                        decoration: const BoxDecoration(
                                                          border: Border(
                                                            right: BorderSide(color: Colors.black54, width: 0.8),
                                                          ),
                                                        ),
                                                        child: Image.file(
                                                          File(p),
                                                          fit: BoxFit.cover,
                                                          gaplessPlayback: true,
                                                          cacheWidth: 160,
                                                        ),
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
                                // Crisp 2.5px Vertical Playhead Line
                                Positioned(
                                  left: lineX,
                                  top: 0,
                                  bottom: 0,
                                  child: Container(
                                    width: 2.5,
                                    decoration: BoxDecoration(
                                      color: Colors.white,
                                      borderRadius: BorderRadius.circular(2),
                                      boxShadow: const [BoxShadow(color: Colors.amber, blurRadius: 4)],
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                  const SizedBox(width: 6),
                  InkWell(
                    onTap: () => _splitClipAt(_selectedClipIndex),
                    borderRadius: BorderRadius.circular(6),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                      decoration: BoxDecoration(
                        color: Colors.amber.withOpacity(0.16),
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(color: Colors.amber.withOpacity(0.7)),
                      ),
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.content_cut, color: Colors.amber, size: 13),
                          SizedBox(width: 3),
                          Text('Split', style: TextStyle(color: Colors.amber, fontSize: 10, fontWeight: FontWeight.bold)),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  // Step 1: Media Files Card
  Widget _buildStep1Card() {
    return Container(
      decoration: BoxDecoration(
        color: const Color(0xFF111827),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFF243049)),
      ),
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildStepHeader("1", "Video Footage & Channel Logo"),
          const SizedBox(height: 10),

          // Video Footage Screen Size Slider (placed neatly inside Media Tab!)
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Text("📺 Footage Frame Size",
                  style: TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.bold)),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: Colors.amber.withOpacity(0.2),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Text(
                  "${_config.frameScale.toInt()}% ${_config.frameScale == 100 ? '(Default)' : (_config.frameScale >= 250 ? '(Full)' : (_config.frameScale >= 180 ? '(Wide)' : '(Compact)'))}",
                  style: const TextStyle(color: Colors.amber, fontWeight: FontWeight.bold, fontSize: 10),
                ),
              ),
            ],
          ),
          Slider(
            value: _config.frameScale,
            min: 70,
            max: 250,
            divisions: 36,
            activeColor: Colors.redAccent,
            onChanged: (val) {
              setState(() => _config.frameScale = val);
              _syncConfigToWeb();
            },
          ),
          const SizedBox(height: 6),

          // Background Video Footage Section (Multi-Clip Support)
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Text(
                "Background Video Footage *",
                style: TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.bold),
              ),
              if (_selectedVideoPaths.isNotEmpty)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  decoration: BoxDecoration(
                    color: Colors.blueAccent.withOpacity(0.2),
                    borderRadius: BorderRadius.circular(4),
                    border: Border.all(color: Colors.blueAccent.withOpacity(0.5)),
                  ),
                  child: Text(
                    "${_selectedVideoPaths.length} Clip${_selectedVideoPaths.length > 1 ? 's' : ''}${_selectedVideoDuration > 0 ? ' (${_selectedVideoDuration.toInt()}s)' : ''}",
                    style: const TextStyle(color: Colors.blueAccent, fontWeight: FontWeight.bold, fontSize: 11),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 8),

          if (_timelineClips.isEmpty)
            InkWell(
              onTap: _pickVideo,
              child: Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: const Color(0xFF0F172A),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: const Color(0xFF475569)),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: const [
                    Icon(Icons.video_library_outlined, color: Colors.blueAccent, size: 28),
                    SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text("Click to add Videos & Photos (Timeline)",
                              style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 13)),
                          Text("MP4, MOV, MKV + JPG, PNG (Crop, Trim, Split, Freeze, Multi-Clip)",
                              style: TextStyle(color: Colors.white54, fontSize: 11)),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            )
          else ...[
            // InShot-style Horizontal Timeline Strip
            SizedBox(
              height: 82,
              child: ListView.builder(
                scrollDirection: Axis.horizontal,
                itemCount: _timelineClips.length,
                itemBuilder: (context, index) {
                  final clip = _timelineClips[index];
                  final isSelected = index == _selectedClipIndex;
                  return GestureDetector(
                    onTap: () {
                      setState(() => _selectedClipIndex = index);
                      LocalVideoServer.setVideoPath(clip.path);
                      _syncConfigToWeb();
                    },
                    child: Container(
                      width: 130,
                      margin: const EdgeInsets.only(right: 8),
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: const Color(0xFF0F172A),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: isSelected ? Colors.amber : Colors.green.withOpacity(0.5),
                          width: isSelected ? 2 : 1,
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Row(
                            children: [
                              Icon(
                                clip.isImage ? Icons.photo : Icons.videocam,
                                color: clip.isImage ? Colors.amber : Colors.greenAccent,
                                size: 14,
                              ),
                              const SizedBox(width: 4),
                              Expanded(
                                child: Text(
                                  "${index + 1}. ${clip.fileName}",
                                  style: const TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.bold),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              InkWell(
                                onTap: () => _removeVideoAt(index),
                                child: const Icon(Icons.close, color: Colors.redAccent, size: 15),
                              ),
                            ],
                          ),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Text(
                                "${clip.effectiveDurationSec.toStringAsFixed(1)}s${clip.hasCrop ? ' • Crop' : ''}${clip.freezeDurationSec > 0 ? ' • ⏸' : ''}",
                                style: const TextStyle(color: Colors.white70, fontSize: 10),
                              ),
                              Row(
                                children: [
                                  if (index > 0)
                                    InkWell(
                                      onTap: () => _moveClip(index, -1),
                                      child: const Icon(Icons.chevron_left, color: Colors.white70, size: 16),
                                    ),
                                  if (index < _timelineClips.length - 1)
                                    InkWell(
                                      onTap: () => _moveClip(index, 1),
                                      child: const Icon(Icons.chevron_right, color: Colors.white70, size: 16),
                                    ),
                                ],
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
            const SizedBox(height: 8),

            // Selected Clip InShot Action Toolbar
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
              decoration: BoxDecoration(
                color: const Color(0xFF0F172A),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: Colors.white12),
              ),
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    _buildClipToolBtn(Icons.crop, 'Crop', () => _cropClipAt(_selectedClipIndex)),
                    _buildClipToolBtn(Icons.tune, 'Trim/Speed', () => _editClipProperties(_selectedClipIndex)),
                    _buildClipToolBtn(Icons.content_cut, 'Split', () => _splitClipAt(_selectedClipIndex)),
                    _buildClipToolBtn(
                      Icons.pause_circle_outline,
                      _timelineClips[_selectedClipIndex].freezeDurationSec > 0 ? 'Freeze ON' : 'Freeze +2s',
                      () => _toggleFreezeAt(_selectedClipIndex),
                      active: _timelineClips[_selectedClipIndex].freezeDurationSec > 0,
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 8),

            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _pickVideo,
                    icon: const Icon(Icons.add, size: 16, color: Colors.blueAccent),
                    label: const Text("Add Videos / Photos", style: TextStyle(color: Colors.blueAccent, fontSize: 12)),
                    style: OutlinedButton.styleFrom(
                      side: const BorderSide(color: Colors.blueAccent),
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                OutlinedButton.icon(
                  onPressed: _clearVideo,
                  icon: const Icon(Icons.delete_outline, size: 16, color: Colors.redAccent),
                  label: const Text("Clear All", style: TextStyle(color: Colors.redAccent, fontSize: 12)),
                  style: OutlinedButton.styleFrom(
                    side: const BorderSide(color: Colors.redAccent),
                    padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 12),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
                  ),
                ),
              ],
            ),

            const SizedBox(height: 10),
            // Clean 1-line PiP / Overlay Layer Control
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: const Color(0xFF0F172A),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: Colors.purpleAccent.withOpacity(0.4)),
              ),
              child: Row(
                children: [
                  const Icon(Icons.layers, color: Colors.purpleAccent, size: 18),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _pipLayerName ?? 'Add PiP / B-Roll Layer (Optional)',
                      style: const TextStyle(color: Colors.white70, fontSize: 11),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (_pipLayerPath != null) ...[
                    TextButton(
                      onPressed: _showPipAdjustDialog,
                      style: TextButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 8)),
                      child: const Text('Adjust Pos/Size', style: TextStyle(color: Colors.amber, fontSize: 11, fontWeight: FontWeight.bold)),
                    ),
                    IconButton(
                      icon: const Icon(Icons.close, color: Colors.redAccent, size: 16),
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(),
                      onPressed: _clearPipLayer,
                    ),
                  ] else
                    TextButton(
                      onPressed: _pickPipLayer,
                      style: TextButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 8)),
                      child: const Text('+ Add Layer', style: TextStyle(color: Colors.purpleAccent, fontSize: 11, fontWeight: FontWeight.bold)),
                    ),
                ],
              ),
            ),
          ],

          const SizedBox(height: 16),

          // Channel Logo Section
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: const [
              Text(
                "Channel Logo (Fixed at Top-Right)",
                style: TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.bold),
              ),
              Text(
                "Default: logo.png",
                style: TextStyle(color: Colors.white54, fontSize: 11),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              InkWell(
                onTap: _pickLogo,
                child: Container(
                  width: 80,
                  height: 50,
                  decoration: BoxDecoration(
                    color: const Color(0xFF0F172A),
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: Colors.amber.shade700),
                  ),
                  child: _selectedLogoPath != null
                      ? ClipRRect(
                          borderRadius: BorderRadius.circular(6),
                          child: Image.file(File(_selectedLogoPath!), fit: BoxFit.contain),
                        )
                      : const Center(
                          child: Icon(Icons.add_photo_alternate, color: Colors.amber, size: 26),
                        ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _selectedLogoPath != null ? "✓ Custom Logo Active" : "✓ Shree News default logo active",
                      style: TextStyle(
                        color: _selectedLogoPath != null ? Colors.green : Colors.white70,
                        fontWeight: FontWeight.bold,
                        fontSize: 12,
                      ),
                    ),
                    const Text(
                      "Click box to upload custom channel logo (PNG/JPG)",
                      style: TextStyle(color: Colors.white54, fontSize: 10),
                    ),
                    if (_selectedLogoPath != null)
                      TextButton(
                        onPressed: _resetLogo,
                        style: TextButton.styleFrom(
                          padding: EdgeInsets.zero,
                          minimumSize: const Size(50, 20),
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        child: const Text("↺ Revert to Default Logo",
                            style: TextStyle(color: Colors.amber, fontSize: 11)),
                      ),
                  ],
                ),
              ),
            ],
          ),

          const SizedBox(height: 16),

          // 🎬 TV Channel Stinger Videos (Intro & Outro 3D Logo Clips)
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: const Color(0xFF0F172A),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: Colors.amber.shade700.withOpacity(0.5)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: const [
                    Row(
                      children: [
                        Icon(Icons.movie_creation_outlined, color: Colors.amber, size: 18),
                        SizedBox(width: 8),
                        Text(
                          "TV Channel Stingers (3D Logo Clips)",
                          style: TextStyle(color: Colors.amber, fontSize: 13, fontWeight: FontWeight.bold),
                        ),
                      ],
                    ),
                    Text("Optional", style: TextStyle(color: Colors.white38, fontSize: 11)),
                  ],
                ),
                const SizedBox(height: 4),
                const Text(
                  "ये वीडियो क्लिप्स न्यूज़ के शुरू और अंत में 100% FULL SCREEN चलेंगी:",
                  style: TextStyle(color: Colors.white60, fontSize: 11),
                ),
                const SizedBox(height: 10),

                // Intro & Outro Stinger Pickers
                Row(
                  children: [
                    // Intro Stinger
                    Expanded(
                      child: InkWell(
                        onTap: _pickIntroVideo,
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                          decoration: BoxDecoration(
                            color: const Color(0xFF111827),
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(
                              color: _introVideoPath != null ? Colors.green : const Color(0xFF475569),
                            ),
                          ),
                          child: Row(
                            children: [
                              Icon(
                                _introVideoPath != null ? Icons.check_circle : Icons.play_circle_outline,
                                color: _introVideoPath != null ? Colors.green : Colors.blueAccent,
                                size: 18,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  _introVideoName ?? "Intro Clip (शुरुआत)",
                                  style: TextStyle(
                                    color: _introVideoPath != null ? Colors.white : Colors.white70,
                                    fontSize: 11,
                                    fontWeight: FontWeight.bold,
                                  ),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              if (_introVideoPath != null)
                                InkWell(
                                  onTap: _clearIntroVideo,
                                  child: const Icon(Icons.close, color: Colors.redAccent, size: 16),
                                ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),

                    // Outro Stinger
                    Expanded(
                      child: InkWell(
                        onTap: _pickOutroVideo,
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                          decoration: BoxDecoration(
                            color: const Color(0xFF111827),
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(
                              color: _outroVideoPath != null ? Colors.green : const Color(0xFF475569),
                            ),
                          ),
                          child: Row(
                            children: [
                              Icon(
                                _outroVideoPath != null ? Icons.check_circle : Icons.stop_circle_outlined,
                                color: _outroVideoPath != null ? Colors.green : Colors.amber,
                                size: 18,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  _outroVideoName ?? "Outro Clip (अंत)",
                                  style: TextStyle(
                                    color: _outroVideoPath != null ? Colors.white : Colors.white70,
                                    fontSize: 11,
                                    fontWeight: FontWeight.bold,
                                  ),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              if (_outroVideoPath != null)
                                InkWell(
                                  onTap: _clearOutroVideo,
                                  child: const Icon(Icons.close, color: Colors.redAccent, size: 16),
                                ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // Step 2: Audio Engine Card
  Widget _buildStep2Card() {
    return Container(
      decoration: BoxDecoration(
        color: const Color(0xFF111827),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFF243049)),
      ),
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildStepHeader("2", "Audio & Voiceover Engine"),
          const SizedBox(height: 14),

          // Tabs: AI Anchor vs Direct Upload
          Row(
            children: [
              Expanded(
                child: InkWell(
                  onTap: () => setState(() => _audioMode = "tts"),
                  child: Container(
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    decoration: BoxDecoration(
                      color: _audioMode == "tts" ? const Color(0xFF3B82F6) : const Color(0xFF0F172A),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: _audioMode == "tts" ? Colors.blueAccent : Colors.grey.shade800),
                    ),
                    alignment: Alignment.center,
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: const [
                        Icon(Icons.mic, color: Colors.white, size: 16),
                        SizedBox(width: 6),
                        Text(
                          "AI Anchor (TTS)",
                          style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 12),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: InkWell(
                  onTap: () => setState(() => _audioMode = "upload"),
                  child: Container(
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    decoration: BoxDecoration(
                      color: _audioMode == "upload" ? const Color(0xFF3B82F6) : const Color(0xFF0F172A),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: _audioMode == "upload" ? Colors.blueAccent : Colors.grey.shade800),
                    ),
                    alignment: Alignment.center,
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: const [
                        Icon(Icons.audio_file, color: Colors.white, size: 16),
                        SizedBox(width: 6),
                        Text(
                          "Direct Audio Upload",
                          style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 12),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),

          const SizedBox(height: 14),

          if (_audioMode == "tts") ...[
            // AI Script Writer Box
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: const Color(0xFF0F172A),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: const Color(0xFF243049)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    "AI Script & Elements Writer",
                    style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 12),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _topicController,
                          style: const TextStyle(color: Colors.white, fontSize: 13),
                          decoration: InputDecoration(
                            hintText: "विषय लिखें (e.g. भोपाल में भारी बारिश / गधे ने मारी लात)...",
                            hintStyle: const TextStyle(color: Colors.white38, fontSize: 12),
                            filled: true,
                            fillColor: const Color(0xFF111827),
                            contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                            border: OutlineInputBorder(borderRadius: BorderRadius.circular(6), borderSide: BorderSide.none),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      ElevatedButton.icon(
                        onPressed: _isProcessing ? null : _generateScript,
                        icon: const Icon(Icons.auto_awesome, size: 16),
                        label: const Text("Write Script", style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: const Color(0xFFA855F7),
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),

            const SizedBox(height: 14),

            // News Script Textarea
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Text(
                  "News Script / Content *",
                  style: TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.bold),
                ),
                Text(
                  "${_scriptController.text.length} chars",
                  style: const TextStyle(color: Colors.white54, fontSize: 11),
                ),
              ],
            ),
            const SizedBox(height: 6),
            TextField(
              controller: _scriptController,
              maxLines: 4,
              style: const TextStyle(color: Colors.white, fontSize: 13, height: 1.4),
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                filled: true,
                fillColor: const Color(0xFF0F172A),
                contentPadding: const EdgeInsets.all(12),
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide.none),
              ),
            ),

            const SizedBox(height: 14),

            // Clean Anchor Voice Selector (API & IDs neatly hidden in corner ⚙️ Gear menu)
            const Text(
              "Anchor Voice (Fish Audio + Broadcasters)",
              style: TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 6),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              decoration: BoxDecoration(
                color: const Color(0xFF0F172A),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: const Color(0xFF243049)),
              ),
              child: DropdownButtonHideUnderline(
                child: Builder(
                  builder: (context) {
                    final allVoices = _allAvailableVoices;
                    final currentVoiceVal =
                        allVoices.any((v) => v.id == _selectedVoice) ? _selectedVoice : allVoices.first.id;
                    return DropdownButton<String>(
                      value: currentVoiceVal,
                      isExpanded: true,
                      dropdownColor: const Color(0xFF0F172A),
                      style: const TextStyle(color: Colors.white, fontSize: 13),
                      items: allVoices.map((voice) {
                        return DropdownMenuItem<String>(
                          value: voice.id,
                          child: Text(voice.name, overflow: TextOverflow.ellipsis),
                        );
                      }).toList(),
                      onChanged: (val) {
                        if (val != null) {
                          setState(() => _selectedVoice = val);
                          _saveSettings();
                        }
                      },
                    );
                  },
                ),
              ),
            ),

            const SizedBox(height: 14),

            // Voice Speed Slider
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Text("Voice Speed:", style: TextStyle(color: Colors.white, fontSize: 13)),
                Text("${_ttsSpeed.toStringAsFixed(2)}x",
                    style: const TextStyle(color: Colors.amber, fontWeight: FontWeight.bold, fontSize: 13)),
              ],
            ),
            Slider(
              value: _ttsSpeed,
              min: 0.8,
              max: 2.0,
              divisions: 12,
              activeColor: Colors.redAccent,
              onChanged: (val) => setState(() => _ttsSpeed = val),
            ),

            const SizedBox(height: 10),

            // Voiceover Preview Button
            SizedBox(
              width: double.infinity,
              child: ElevatedButton.icon(
                onPressed: _isLoadingVoicePreview ? null : _toggleVoicePreview,
                icon: _isLoadingVoicePreview
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                      )
                    : Icon(
                        _isPlayingVoicePreview ? Icons.stop_circle_rounded : Icons.play_circle_fill_rounded,
                        size: 18,
                      ),
                label: Text(
                  _isLoadingVoicePreview
                      ? "Generating Voiceover Preview..."
                      : _isPlayingVoicePreview
                          ? "Stop Voice Preview"
                          : "Listen Voiceover Preview",
                  style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
                ),
                style: ElevatedButton.styleFrom(
                  backgroundColor: _isPlayingVoicePreview
                      ? const Color(0xFFDC2626)
                      : const Color(0xFF4F46E5),
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                ),
              ),
            ),
          ] else ...[
            // Direct Audio Upload
            InkWell(
              onTap: _pickAudio,
              child: Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: const Color(0xFF0F172A),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: _selectedAudioPath != null ? Colors.green : const Color(0xFF475569),
                  ),
                ),
                child: _selectedAudioPath == null
                    ? Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: const [
                          Icon(Icons.upload_file, color: Colors.blueAccent, size: 26),
                          SizedBox(width: 8),
                          Text("Click to pick MP3, WAV or AAC audio",
                              style: TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.bold)),
                        ],
                      )
                    : Row(
                        children: [
                          const Icon(Icons.check_circle, color: Colors.green, size: 22),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(_selectedAudioName ?? "audio.mp3",
                                style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.bold)),
                          ),
                        ],
                      ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  // Step 3: Broadcast Layout, Headlines & Toggles
  Widget _buildStep3Card(bool isVertical) {
    return Container(
      decoration: BoxDecoration(
        color: const Color(0xFF111827),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFF243049)),
      ),
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildStepHeader("3", "Broadcast Layout, Headlines & Toggles"),
          const SizedBox(height: 14),

          // Video Format Selector
          const Text("Video Format", style: TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: InkWell(
                  onTap: () => _setAspectRatio("16:9"),
                  child: Container(
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    decoration: BoxDecoration(
                      color: !isVertical ? const Color(0xFFDC2626) : const Color(0xFF0F172A),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: !isVertical ? Colors.redAccent : Colors.grey.shade800),
                    ),
                    alignment: Alignment.center,
                    child: Text(
                      "16:9 Landscape (TV News)",
                      style: TextStyle(
                        color: !isVertical ? Colors.white : Colors.white60,
                        fontWeight: FontWeight.bold,
                        fontSize: 12,
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: InkWell(
                  onTap: () => _setAspectRatio("9:16"),
                  child: Container(
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    decoration: BoxDecoration(
                      color: isVertical ? const Color(0xFFDC2626) : const Color(0xFF0F172A),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: isVertical ? Colors.redAccent : Colors.grey.shade800),
                    ),
                    alignment: Alignment.center,
                    child: Text(
                      "9:16 Reel / Short",
                      style: TextStyle(
                        color: isVertical ? Colors.white : Colors.white60,
                        fontWeight: FontWeight.bold,
                        fontSize: 12,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),

          const SizedBox(height: 16),

          // Broadcast Graphics Toggles
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: const Color(0xFF0F172A),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: const Color(0xFF243049)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  "BROADCAST GRAPHICS TOGGLES",
                  style: TextStyle(color: Colors.amber, fontWeight: FontWeight.bold, fontSize: 12, letterSpacing: 0.5),
                ),
                const SizedBox(height: 10),

                // Toggles Grid
                if (!isVertical) ...[
                  // 16:9 Landscape Mode: 6 Toggles in 2 Rows
                  Row(
                    children: [
                      Expanded(
                        child: _buildCheckbox(
                          label: "Top Segment Bar (आज की बड़ी खबर)",
                          value: _config.enableTopBar,
                          onChanged: (v) {
                            setState(() => _config.enableTopBar = v ?? true);
                            _syncConfigToWeb();
                          },
                        ),
                      ),
                      Expanded(
                        child: _buildCheckbox(
                          label: "Left Sidebar (मुख्य खबरें 01-05)",
                          value: _config.enableSidebar,
                          onChanged: (v) {
                            setState(() => _config.enableSidebar = v ?? false);
                            _syncConfigToWeb();
                          },
                        ),
                      ),
                      Expanded(
                        child: _buildCheckbox(
                          label: "Location Pin",
                          value: _config.enableLocation,
                          onChanged: (v) {
                            setState(() => _config.enableLocation = v ?? true);
                            _syncConfigToWeb();
                          },
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: _buildCheckbox(
                          label: "Clock & Date Bar (10:25 AM | 28 Oct)",
                          value: _config.enableDateTime,
                          onChanged: (v) {
                            setState(() => _config.enableDateTime = v ?? false);
                            _syncConfigToWeb();
                          },
                        ),
                      ),
                      Expanded(
                        child: _buildCheckbox(
                          label: "Studio Anchor Window (PiP)",
                          value: _config.enableAnchor,
                          onChanged: (v) {
                            setState(() => _config.enableAnchor = v ?? false);
                            _syncConfigToWeb();
                          },
                        ),
                      ),
                      Expanded(
                        child: _buildCheckbox(
                          label: "Bottom Ticker Bar (ताजा खबर और टिकर पट्टी)",
                          value: _config.enableTicker,
                          onChanged: (v) {
                            setState(() => _config.enableTicker = v ?? true);
                            _syncConfigToWeb();
                          },
                        ),
                      ),
                    ],
                  ),
                ] else ...[
                  // 9:16 Portrait Mode: 4 Toggles (Sidebar & Anchor are hidden in 9:16!)
                  Row(
                    children: [
                      Expanded(
                        child: _buildCheckbox(
                          label: "Top Segment Bar (आज की बड़ी खबर)",
                          value: _config.enableTopBar,
                          onChanged: (v) {
                            setState(() => _config.enableTopBar = v ?? true);
                            _syncConfigToWeb();
                          },
                        ),
                      ),
                      Expanded(
                        child: _buildCheckbox(
                          label: "Location Pin",
                          value: _config.enableLocation,
                          onChanged: (v) {
                            setState(() => _config.enableLocation = v ?? true);
                            _syncConfigToWeb();
                          },
                        ),
                      ),
                      Expanded(
                        child: _buildCheckbox(
                          label: "Clock & Date Bar",
                          value: _config.enableDateTime,
                          onChanged: (v) {
                            setState(() => _config.enableDateTime = v ?? false);
                            _syncConfigToWeb();
                          },
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: _buildCheckbox(
                          label: "Bottom Ticker Bar (ताजा खबर और टिकर पट्टी)",
                          value: _config.enableTicker,
                          onChanged: (v) {
                            setState(() => _config.enableTicker = v ?? true);
                            _syncConfigToWeb();
                          },
                        ),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),

          const SizedBox(height: 14),

          // Location Tag Input
          if (_config.enableLocation) ...[
            const Text("Location Tag (e.g. 📍 भोपाल, मध्य प्रदेश)",
                style: TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.bold)),
            const SizedBox(height: 6),
            TextField(
              controller: _locationController,
              style: const TextStyle(color: Colors.white, fontSize: 13),
              onChanged: (_) => _syncConfigToWeb(),
              decoration: InputDecoration(
                filled: true,
                fillColor: const Color(0xFF0F172A),
                contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide.none),
              ),
            ),
            const SizedBox(height: 14),
          ],

          // Left Sidebar Headlines (16:9 only)
          if (!isVertical && _config.enableSidebar) ...[
            const Text("Left Sidebar Headlines (01 to 05)",
                style: TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.bold)),
            const SizedBox(height: 6),
            ...List.generate(5, (idx) {
              return Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: TextField(
                  controller: _sidebarControllers[idx],
                  style: const TextStyle(color: Colors.white, fontSize: 12),
                  onChanged: (_) => _syncConfigToWeb(),
                  decoration: InputDecoration(
                    prefixText: "0${idx + 1}  ",
                    prefixStyle: const TextStyle(color: Colors.redAccent, fontWeight: FontWeight.bold),
                    filled: true,
                    fillColor: const Color(0xFF0F172A),
                    contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(6), borderSide: BorderSide.none),
                  ),
                ),
              );
            }),
            const SizedBox(height: 8),
          ],

          // Main News Headline (Red Bar)
          const Text("Main News Headline (Red Bar) *",
              style: TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.bold)),
          const SizedBox(height: 6),
          TextField(
            controller: _headlineController,
            style: const TextStyle(color: Colors.white, fontSize: 13),
            onChanged: (_) => _syncConfigToWeb(),
            decoration: InputDecoration(
              filled: true,
              fillColor: const Color(0xFF0F172A),
              contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide.none),
            ),
          ),

          const SizedBox(height: 14),

          // Sub-headline (White Bar)
          const Text("Sub-headline (White Bar)",
              style: TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.bold)),
          const SizedBox(height: 6),
          TextField(
            controller: _subHeadlineController,
            style: const TextStyle(color: Colors.white, fontSize: 13),
            onChanged: (_) => _syncConfigToWeb(),
            decoration: InputDecoration(
              filled: true,
              fillColor: const Color(0xFF0F172A),
              contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide.none),
            ),
          ),

          const SizedBox(height: 14),

          // Ticker Tag & Scrolling Ticker
          if (_config.enableTicker) ...[
            Row(
              children: [
                Expanded(
                  flex: 3,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text("Ticker Tag",
                          style: TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.bold)),
                      const SizedBox(height: 6),
                      TextField(
                        controller: _tickerTagController,
                        style: const TextStyle(color: Colors.white, fontSize: 13),
                        onChanged: (_) => _syncConfigToWeb(),
                        decoration: InputDecoration(
                          filled: true,
                          fillColor: const Color(0xFF0F172A),
                          contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
                          border: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide.none),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  flex: 7,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text("Scrolling Ticker (Crawls Behind Tag)",
                          style: TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.bold)),
                      const SizedBox(height: 6),
                      TextField(
                        controller: _tickerController,
                        style: const TextStyle(color: Colors.white, fontSize: 13),
                        onChanged: (_) => _syncConfigToWeb(),
                        decoration: InputDecoration(
                          filled: true,
                          fillColor: const Color(0xFF0F172A),
                          contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
                          border: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide.none),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  // Step 4: Broadcast Audio Mixing & Video Timeline (TV Newsroom) (Screenshot 4)
  Widget _buildStep4Card() {
    return Container(
      decoration: BoxDecoration(
        color: const Color(0xFF111827),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFF243049)),
      ),
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: const [
              Text("🎧 ", style: TextStyle(fontSize: 16)),
              Expanded(
                child: Text(
                  "Broadcast Audio Mixing & Video Timeline (TV Newsroom)",
                  style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 14),
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),

          const Text(
            "Broadcast Audio & Playback Flow",
            style: TextStyle(color: Colors.white70, fontSize: 13, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 6),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            decoration: BoxDecoration(
              color: const Color(0xFF0F172A),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: const Color(0xFF243049)),
            ),
            child: DropdownButtonHideUnderline(
              child: DropdownButton<String>(
                value: _config.audioMixMode,
                isExpanded: true,
                dropdownColor: const Color(0xFF0F172A),
                style: const TextStyle(color: Colors.white, fontSize: 13),
                items: const [
                  DropdownMenuItem(
                    value: "voiceover_ambient",
                    child: Text("Mode 1: Voiceover + Ambient Footage Audio (TV Ducking ~20%)"),
                  ),
                  DropdownMenuItem(
                    value: "intro_then_ground",
                    child: Text("Mode 2: Anchor Intro ➔ Ground Video with 100% Natural Audio"),
                  ),
                  DropdownMenuItem(
                    value: "intro_then_ground_outro",
                    child: Text("Mode 3: 3-Stage TV Package (Anchor Intro ➔ Ground Clip ➔ Anchor Outro)"),
                  ),
                  DropdownMenuItem(
                    value: "voiceover_only",
                    child: Text("Mode 4: Voiceover Only (Mute Footage Sound)"),
                  ),
                ],
                onChanged: (val) {
                  if (val != null) setState(() => _config.audioMixMode = val);
                },
              ),
            ),
          ),

          // Sub-options for Mode 1
          if (_config.audioMixMode == "voiceover_ambient") ...[
            const SizedBox(height: 14),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Text("Footage Background Sound Level:", style: TextStyle(color: Colors.white, fontSize: 13)),
                Text("${(_config.footageVolume * 100).toInt()}%",
                    style: const TextStyle(color: Colors.amber, fontWeight: FontWeight.bold, fontSize: 13)),
              ],
            ),
            Slider(
              value: _config.footageVolume,
              min: 0.0,
              max: 1.0,
              divisions: 20,
              activeColor: Colors.redAccent,
              onChanged: (val) => setState(() => _config.footageVolume = val),
            ),
          ],

          // Sub-options for Mode 2 & Mode 3
          if (_config.audioMixMode == "intro_then_ground" ||
              _config.audioMixMode == "intro_then_ground_outro") ...[
            const SizedBox(height: 14),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: const Color(0xFF0F172A),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: const Color(0xFF243049), style: BorderStyle.solid),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text(
                      "Mute Footage Audio while Anchor is speaking",
                      style: TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.bold),
                    ),
                    subtitle: const Text(
                      "एंकर के बोलते समय वीडियो की आवाज म्यूट रहेगी, ग्राउंड वीडियो में 100% ओरिजिनल आवाज चलेगी।",
                      style: TextStyle(color: Colors.white54, fontSize: 11),
                    ),
                    value: _config.muteDuringAnchor,
                    activeColor: Colors.redAccent,
                    onChanged: (val) => setState(() => _config.muteDuringAnchor = val ?? true),
                  ),
                  const Divider(color: Colors.white12),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text("Ground Video Duration:", style: TextStyle(color: Colors.white, fontSize: 12)),
                          if (_selectedVideoDuration > 0)
                            Text(
                              "कुल फ़ुटेज: ${(_selectedVideoDuration / 60).toStringAsFixed(1)} min (${_selectedVideoDuration.toInt()}s)",
                              style: const TextStyle(color: Colors.white38, fontSize: 10),
                            ),
                        ],
                      ),
                      Text(
                        "${_config.groundClipDuration.toInt()}s (${(_config.groundClipDuration / 60).toStringAsFixed(1)} min)",
                        style: const TextStyle(color: Colors.amber, fontWeight: FontWeight.bold, fontSize: 12),
                      ),
                    ],
                  ),
                  Slider(
                    value: _config.groundClipDuration.clamp(3.0, _groundSliderMax),
                    min: 3,
                    max: _groundSliderMax,
                    divisions: (_groundSliderMax - 3).toInt().clamp(1, 1000),
                    activeColor: Colors.redAccent,
                    onChanged: (val) => setState(() => _config.groundClipDuration = val),
                  ),
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: [
                      _buildDurationChip("10s", 10.0),
                      _buildDurationChip("30s", 30.0),
                      _buildDurationChip("1 min", 60.0),
                      _buildDurationChip("2 min", 120.0),
                      _buildDurationChip("5 min", 300.0),
                      _buildDurationChip("10 min", 600.0),
                      if (_selectedVideoDuration > 0)
                        _buildDurationChip("Full Video", _selectedVideoDuration),
                    ],
                  ),
                  const SizedBox(height: 8),
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text(
                      "Restart Video from 0:00 when Anchor finishes",
                      style: TextStyle(color: Colors.white, fontSize: 12),
                    ),
                    value: _config.restartFootage,
                    activeColor: Colors.redAccent,
                    onChanged: (val) => setState(() => _config.restartFootage = val ?? false),
                  ),

                  // Mode 3 Outro Options
                  if (_config.audioMixMode == "intro_then_ground_outro") ...[
                    const Divider(color: Colors.white12),
                    const Text("Anchor Outro Script (Sign-off / Conclusion) *",
                        style: TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.bold)),
                    const SizedBox(height: 6),
                    TextField(
                      controller: _outroController,
                      maxLines: 2,
                      style: const TextStyle(color: Colors.white, fontSize: 12),
                      decoration: InputDecoration(
                        filled: true,
                        fillColor: const Color(0xFF111827),
                        contentPadding: const EdgeInsets.all(10),
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(6), borderSide: BorderSide.none),
                      ),
                    ),
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text(
                        "Restart Video from 0:00 for Outro / Sign-off",
                        style: TextStyle(color: Colors.white, fontSize: 12),
                      ),
                      value: _config.restartOutroFootage,
                      activeColor: Colors.redAccent,
                      onChanged: (val) => setState(() => _config.restartOutroFootage = val ?? false),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildStudioTab(int index, IconData icon, String label) {
    final active = _activeStudioTab == index;
    return Expanded(
      child: InkWell(
        onTap: () => setState(() => _activeStudioTab = index),
        borderRadius: BorderRadius.circular(8),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 8),
          decoration: BoxDecoration(
            color: active ? Colors.redAccent : Colors.transparent,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 17, color: active ? Colors.white : Colors.white60),
              const SizedBox(height: 2),
              Text(
                label,
                style: TextStyle(
                  color: active ? Colors.white : Colors.white60,
                  fontSize: 10,
                  fontWeight: active ? FontWeight.bold : FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildClipToolBtn(IconData icon, String label, VoidCallback onTap, {bool active = false}) {
    return Padding(
      padding: const EdgeInsets.only(right: 6),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(6),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            color: active ? Colors.amber.withOpacity(0.2) : Colors.white.withOpacity(0.06),
            borderRadius: BorderRadius.circular(6),
            border: Border.all(color: active ? Colors.amber : Colors.white12),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 14, color: active ? Colors.amber : Colors.white70),
              const SizedBox(width: 5),
              Text(
                label,
                style: TextStyle(
                  color: active ? Colors.amber : Colors.white,
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // Generate & Download Section
  Widget _buildGenerateSection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_isProcessing) ...[
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: const Color(0xFF111827),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: Colors.redAccent.withOpacity(0.5)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(_progressStatus,
                        style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 13)),
                    Text("${(_progressValue * 100).toInt()}%",
                        style: const TextStyle(color: Colors.amber, fontWeight: FontWeight.bold, fontSize: 13)),
                  ],
                ),
                const SizedBox(height: 10),
                LinearProgressIndicator(
                  value: _progressValue,
                  backgroundColor: const Color(0xFF0F172A),
                  valueColor: const AlwaysStoppedAnimation<Color>(Colors.redAccent),
                  minHeight: 8,
                  borderRadius: BorderRadius.circular(4),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
        ],

        // GENERATE BUTTON
        InkWell(
          onTap: _isProcessing ? null : _generateBroadcastVideo,
          child: Container(
            padding: const EdgeInsets.symmetric(vertical: 16),
            decoration: BoxDecoration(
              gradient: const LinearGradient(
                colors: [Color(0xFFE50914), Color(0xFFB81D24)],
              ),
              borderRadius: BorderRadius.circular(12),
              boxShadow: [
                BoxShadow(
                  color: Colors.redAccent.withOpacity(0.3),
                  blurRadius: 10,
                  offset: const Offset(0, 4),
                ),
              ],
            ),
            alignment: Alignment.center,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: const [
                Icon(Icons.bolt, color: Colors.white, size: 24),
                SizedBox(width: 8),
                Text(
                  "GENERATE NEWS VIDEO",
                  style: TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.w900,
                    fontSize: 16,
                    letterSpacing: 0.5,
                  ),
                ),
              ],
            ),
          ),
        ),

        // DOWNLOAD / SAVE BUTTON (When Generated)
        if (_finalVideoPath != null) ...[
          const SizedBox(height: 20),
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: const Color(0xFF064E3B),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: Colors.greenAccent),
            ),
            child: Column(
              children: [
                const Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(Icons.check_circle, color: Colors.greenAccent, size: 26),
                    SizedBox(width: 8),
                    Text(
                      "BROADCAST VIDEO READY!",
                      style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 16),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                Row(
                  children: [
                    Expanded(
                      child: ElevatedButton.icon(
                        onPressed: _saveVideoToDownloads,
                        icon: const Icon(Icons.download_rounded, size: 20),
                        label: const Text(
                          "SAVE TO DOWNLOADS",
                          style: TextStyle(fontSize: 12, fontWeight: FontWeight.w900),
                        ),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: Colors.greenAccent.shade700,
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(vertical: 14),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: ElevatedButton.icon(
                        onPressed: () {
                          OpenFile.open(_finalVideoPath!);
                        },
                        icon: const Icon(Icons.play_circle_fill, size: 20),
                        label: const Text(
                          "OPEN VIDEO",
                          style: TextStyle(fontSize: 12, fontWeight: FontWeight.w900),
                        ),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: const Color(0xFF3B82F6),
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(vertical: 14),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildStepHeader(String stepNum, String title) {
    return Row(
      children: [
        Container(
          width: 26,
          height: 26,
          decoration: BoxDecoration(
            color: Colors.redAccent,
            borderRadius: BorderRadius.circular(13),
          ),
          alignment: Alignment.center,
          child: Text(
            stepNum,
            style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 13),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            title,
            style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 15),
          ),
        ),
      ],
    );
  }

  Widget _buildCheckbox({
    required String label,
    required bool value,
    required Function(bool?) onChanged,
  }) {
    return CheckboxListTile(
      contentPadding: EdgeInsets.zero,
      dense: true,
      title: Text(label, style: const TextStyle(color: Colors.white, fontSize: 11)),
      value: value,
      activeColor: Colors.redAccent,
      onChanged: onChanged,
    );
  }

  Widget _buildDurationChip(String label, double seconds) {
    final effectiveSeconds = seconds.clamp(3.0, _groundSliderMax);
    final isSelected = (_config.groundClipDuration - effectiveSeconds).abs() < 1.0;
    return InkWell(
      onTap: () {
        setState(() {
          _config.groundClipDuration = effectiveSeconds;
        });
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: isSelected ? Colors.redAccent : const Color(0xFF111827),
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: isSelected ? Colors.redAccent : Colors.white24),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: isSelected ? Colors.white : Colors.white70,
            fontSize: 10,
            fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
          ),
        ),
      ),
    );
  }

  List<NewsVoice> get _allAvailableVoices {
    final list = List<NewsVoice>.from(kNewsVoices);
    for (final v in _customFishVoices) {
      final rawId = (v['id'] ?? '').trim();
      final name = (v['name'] ?? 'Custom Voice').trim();
      if (rawId.isEmpty) continue;
      final prefixed = rawId.startsWith('fish:') ? rawId : 'fish:$rawId';
      final shortId = rawId.replaceFirst('fish:', '');
      final label = shortId.length > 8
          ? '🐟 $name (${shortId.substring(0, 8)}...)'
          : '🐟 $name ($shortId)';
      if (!list.any((item) => item.id == prefixed)) {
        list.insert(1, NewsVoice(id: prefixed, name: label, lang: 'Fish Custom'));
      }
    }
    return list;
  }

  void _showFishSettingsDialog() {
    final tokenCtrl = TextEditingController(text: _fishApiToken);
    final aiKeyCtrl = TextEditingController(text: _apiKeyController.text);
    final voiceNameCtrl = TextEditingController();
    final voiceIdCtrl = TextEditingController();
    final searchCtrl = TextEditingController(text: 'news');
    String draftAiModel = _selectedAiModel;
    bool obscureToken = true;
    bool obscureAiKey = true;
    bool isSearching = false;
    List<Map<String, String>> fetchedModels = [];
    String statusMsg = '';

    showDialog(
      context: context,
      builder: (dialogCtx) {
        return StatefulBuilder(
          builder: (context, setModalState) {
            final hasEnvToken = TtsService.defaultFishToken.isNotEmpty;
            return AlertDialog(
              backgroundColor: const Color(0xFF0F172A),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
                side: const BorderSide(color: Color(0xFF334155)),
              ),
              title: const Row(
                children: [
                  Icon(Icons.settings, color: Colors.amberAccent, size: 22),
                  SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Studio Settings (API & Voices)',
                      style: TextStyle(color: Colors.white, fontSize: 15.5, fontWeight: FontWeight.bold),
                    ),
                  ),
                ],
              ),
              content: SizedBox(
                width: double.maxFinite,
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          const Text(
                            '1. Fish Audio API Token',
                            style: TextStyle(color: Colors.amberAccent, fontSize: 12, fontWeight: FontWeight.bold),
                          ),
                          if (hasEnvToken)
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                              decoration: BoxDecoration(
                                color: Colors.green.withOpacity(0.2),
                                borderRadius: BorderRadius.circular(4),
                                border: Border.all(color: Colors.greenAccent.withOpacity(0.5)),
                              ),
                              child: const Text('.env Active', style: TextStyle(color: Colors.greenAccent, fontSize: 10)),
                            ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Default Anchor: ${TtsService.resolvedDefaultAnchorLabel}',
                        style: const TextStyle(color: Colors.white60, fontSize: 10.5),
                      ),
                      const SizedBox(height: 6),
                      TextField(
                        controller: tokenCtrl,
                        obscureText: obscureToken,
                        style: const TextStyle(color: Colors.white, fontSize: 12.5),
                        decoration: InputDecoration(
                          hintText: 'Fish_Audio_API_TOKEN (blank = .env default)',
                          hintStyle: const TextStyle(color: Colors.white30, fontSize: 11.5),
                          filled: true,
                          fillColor: const Color(0xFF1E293B),
                          contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(8),
                            borderSide: BorderSide.none,
                          ),
                          suffixIcon: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              IconButton(
                                tooltip: 'Paste',
                                icon: const Icon(Icons.paste, color: Colors.lightBlueAccent, size: 18),
                                onPressed: () async {
                                  final clip = await Clipboard.getData('text/plain');
                                  if (clip?.text != null && clip!.text!.trim().isNotEmpty) {
                                    setModalState(() => tokenCtrl.text = clip.text!.trim());
                                  }
                                },
                              ),
                              IconButton(
                                tooltip: obscureToken ? 'Show' : 'Hide',
                                icon: Icon(
                                  obscureToken ? Icons.visibility : Icons.visibility_off,
                                  color: Colors.white54,
                                  size: 18,
                                ),
                                onPressed: () => setModalState(() => obscureToken = !obscureToken),
                              ),
                            ],
                          ),
                        ),
                      ),

                      const SizedBox(height: 16),
                      const Divider(color: Color(0xFF243049), height: 1),
                      const SizedBox(height: 12),

                      const Text(
                        '2. Custom Fish Audio Voice IDs',
                        style: TextStyle(color: Colors.lightBlueAccent, fontSize: 12, fontWeight: FontWeight.bold),
                      ),
                      const SizedBox(height: 6),
                      TextField(
                        controller: voiceNameCtrl,
                        style: const TextStyle(color: Colors.white, fontSize: 12.5),
                        decoration: InputDecoration(
                          hintText: 'Anchor Name (e.g. Prime Time Male)',
                          hintStyle: const TextStyle(color: Colors.white30),
                          filled: true,
                          fillColor: const Color(0xFF1E293B),
                          contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
                          border: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide.none),
                        ),
                      ),
                      const SizedBox(height: 6),
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: voiceIdCtrl,
                              style: const TextStyle(color: Colors.white, fontSize: 12.5),
                              decoration: InputDecoration(
                                hintText: 'Reference ID (e.g. 7f92f8af...)',
                                hintStyle: const TextStyle(color: Colors.white30),
                                filled: true,
                                fillColor: const Color(0xFF1E293B),
                                contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
                                border: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide.none),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          ElevatedButton(
                            onPressed: () {
                              final rawId = voiceIdCtrl.text.trim().replaceFirst('fish:', '');
                              final name = voiceNameCtrl.text.trim().isEmpty
                                  ? 'Custom Anchor'
                                  : voiceNameCtrl.text.trim();
                              if (rawId.isEmpty) {
                                setModalState(() => statusMsg = 'Pehle Voice Reference ID dalein.');
                                return;
                              }
                              setState(() {
                                _customFishVoices.removeWhere((m) => m['id'] == rawId);
                                _customFishVoices.insert(0, {'id': rawId, 'name': name});
                                _selectedVoice = 'fish:$rawId';
                              });
                              setModalState(() {
                                voiceNameCtrl.clear();
                                voiceIdCtrl.clear();
                                statusMsg = 'Voice "$name" add aur select ho gayi!';
                              });
                              _saveSettings();
                            },
                            style: ElevatedButton.styleFrom(
                              backgroundColor: Colors.amber,
                              foregroundColor: Colors.black,
                              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
                            ),
                            child: const Text('Add ID', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                          ),
                        ],
                      ),

                      if (_customFishVoices.isNotEmpty) ...[
                        const SizedBox(height: 10),
                        const Text(
                          'Saved Custom Voices:',
                          style: TextStyle(color: Colors.white70, fontSize: 11, fontWeight: FontWeight.w600),
                        ),
                        const SizedBox(height: 4),
                        ..._customFishVoices.map((v) {
                          final vId = 'fish:${v['id']}';
                          final isActive = _selectedVoice == vId;
                          return Container(
                            margin: const EdgeInsets.only(bottom: 4),
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                            decoration: BoxDecoration(
                              color: isActive ? const Color(0xFF1E3A8A) : const Color(0xFF1E293B),
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(color: isActive ? Colors.amberAccent : Colors.white12),
                            ),
                            child: Row(
                              children: [
                                Expanded(
                                  child: InkWell(
                                    onTap: () {
                                      setState(() => _selectedVoice = vId);
                                      _saveSettings();
                                      setModalState(() => statusMsg = 'Selected: ${v['name']}');
                                    },
                                    child: Text(
                                      '${v['name']} (${v['id']})',
                                      style: const TextStyle(color: Colors.white, fontSize: 11.5),
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                ),
                                IconButton(
                                  constraints: const BoxConstraints(),
                                  padding: const EdgeInsets.all(4),
                                  icon: const Icon(Icons.delete_outline, color: Colors.redAccent, size: 16),
                                  onPressed: () {
                                    setState(() {
                                      _customFishVoices.removeWhere((m) => m['id'] == v['id']);
                                      if (_selectedVoice == vId) _selectedVoice = 'hi-IN-MadhurNeural';
                                    });
                                    _saveSettings();
                                    setModalState(() {});
                                  },
                                ),
                              ],
                            ),
                          );
                        }),
                      ],

                      const SizedBox(height: 14),
                      const Divider(color: Color(0xFF243049), height: 1),
                      const SizedBox(height: 12),

                      const Text(
                        '3. Browse Fish Audio Hindi Voices (language=hi)',
                        style: TextStyle(color: Colors.greenAccent, fontSize: 12, fontWeight: FontWeight.bold),
                      ),
                      const SizedBox(height: 6),
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: searchCtrl,
                              style: const TextStyle(color: Colors.white, fontSize: 12.5),
                              decoration: InputDecoration(
                                hintText: 'news / anchor / male (ya khali chhodein)',
                                hintStyle: const TextStyle(color: Colors.white30, fontSize: 11),
                                filled: true,
                                fillColor: const Color(0xFF1E293B),
                                contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
                                border: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide.none),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          ElevatedButton(
                            onPressed: isSearching
                                ? null
                                : () async {
                                    final key = tokenCtrl.text.trim().isNotEmpty
                                        ? tokenCtrl.text.trim()
                                        : TtsService.defaultFishToken;
                                    if (key.isEmpty) {
                                      setModalState(() => statusMsg = 'Browse karne ke liye API Token dalein.');
                                      return;
                                    }
                                    setModalState(() {
                                      isSearching = true;
                                      statusMsg = 'Hindi Fish Audio voices load ho rahi hain...';
                                    });
                                    var list = await TtsService.fetchFishAudioModels(
                                      key,
                                      query: searchCtrl.text.trim(),
                                      language: 'hi',
                                    );
                                    if (list.isEmpty && searchCtrl.text.trim().isNotEmpty) {
                                      list = await TtsService.fetchFishAudioModels(key, query: '', language: 'hi');
                                    }
                                    setModalState(() {
                                      isSearching = false;
                                      fetchedModels = list;
                                      statusMsg = list.isEmpty
                                          ? 'Koi voice nahi mili — query khali rakh kar Browse karein.'
                                          : '${list.length} Hindi voices milin! Use par tap karein.';
                                    });
                                  },
                            style: ElevatedButton.styleFrom(
                              backgroundColor: const Color(0xFF059669),
                              foregroundColor: Colors.white,
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 11),
                            ),
                            child: isSearching
                                ? const SizedBox(
                                    width: 14,
                                    height: 14,
                                    child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                                  )
                                : const Text('Browse', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                          ),
                        ],
                      ),

                      if (fetchedModels.isNotEmpty) ...[
                        const SizedBox(height: 8),
                        Container(
                          constraints: const BoxConstraints(maxHeight: 150),
                          decoration: BoxDecoration(
                            color: const Color(0xFF1E293B),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: ListView.separated(
                            shrinkWrap: true,
                            itemCount: fetchedModels.length,
                            separatorBuilder: (_, __) => const Divider(color: Colors.white10, height: 1),
                            itemBuilder: (_, idx) {
                              final item = fetchedModels[idx];
                              return ListTile(
                                dense: true,
                                title: Text(
                                  item['title'] ?? 'Fish Voice',
                                  style: const TextStyle(color: Colors.white, fontSize: 12),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                subtitle: Text(
                                  item['id'] ?? '',
                                  style: const TextStyle(color: Colors.white54, fontSize: 10),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                trailing: TextButton(
                                  onPressed: () {
                                    final id = item['id'] ?? '';
                                    final title = item['title'] ?? 'Fish Voice';
                                    if (id.isEmpty) return;
                                    setState(() {
                                      _customFishVoices.removeWhere((m) => m['id'] == id);
                                      _customFishVoices.insert(0, {'id': id, 'name': title});
                                      _selectedVoice = 'fish:$id';
                                    });
                                    _saveSettings();
                                    setModalState(() => statusMsg = 'Selected "$title"!');
                                  },
                                  child: const Text('Use', style: TextStyle(color: Colors.amberAccent, fontSize: 11.5)),
                                ),
                              );
                            },
                          ),
                        ),
                      ],

                      const SizedBox(height: 14),
                      const Divider(color: Color(0xFF243049), height: 1),
                      const SizedBox(height: 12),

                      const Text(
                        '4. AI Script Engine & API Key',
                        style: TextStyle(color: Colors.purpleAccent, fontSize: 12, fontWeight: FontWeight.bold),
                      ),
                      const SizedBox(height: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        decoration: BoxDecoration(
                          color: const Color(0xFF1E293B),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: DropdownButtonHideUnderline(
                          child: DropdownButton<String>(
                            value: const [
                              'llama-3.3-70b-versatile',
                              'qwen/qwen3.8-27b',
                              'openai/gpt-oss-120b',
                              'openai/gpt-oss-20b',
                              'mistral-small-latest',
                            ].contains(draftAiModel)
                                ? draftAiModel
                                : 'llama-3.3-70b-versatile',
                            isExpanded: true,
                            dropdownColor: const Color(0xFF1E293B),
                            style: const TextStyle(color: Colors.white, fontSize: 12),
                            items: const [
                              DropdownMenuItem(
                                value: 'llama-3.3-70b-versatile',
                                child: Text('Groq (Llama 3.3 70B - Best Hindi Anchor)'),
                              ),
                              DropdownMenuItem(
                                value: 'qwen/qwen3.8-27b',
                                child: Text('Groq (Qwen 3.8 27B)'),
                              ),
                              DropdownMenuItem(
                                value: 'openai/gpt-oss-120b',
                                child: Text('Groq (GPT-OSS 120B)'),
                              ),
                              DropdownMenuItem(
                                value: 'openai/gpt-oss-20b',
                                child: Text('Groq (GPT-OSS 20B)'),
                              ),
                              DropdownMenuItem(
                                value: 'mistral-small-latest',
                                child: Text('Mistral Small (Cloud Backup)'),
                              ),
                            ],
                            onChanged: (val) {
                              if (val != null) setModalState(() => draftAiModel = val);
                            },
                          ),
                        ),
                      ),
                      const SizedBox(height: 6),
                      TextField(
                        controller: aiKeyCtrl,
                        obscureText: obscureAiKey,
                        style: const TextStyle(color: Colors.white, fontSize: 12),
                        decoration: InputDecoration(
                          hintText: 'Optional custom Groq/Mistral API key...',
                          hintStyle: const TextStyle(color: Colors.white30, fontSize: 11),
                          filled: true,
                          fillColor: const Color(0xFF1E293B),
                          contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
                          border: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide.none),
                          suffixIcon: IconButton(
                            icon: Icon(
                              obscureAiKey ? Icons.visibility : Icons.visibility_off,
                              color: Colors.white54,
                              size: 18,
                            ),
                            onPressed: () => setModalState(() => obscureAiKey = !obscureAiKey),
                          ),
                        ),
                      ),

                      if (statusMsg.isNotEmpty) ...[
                        const SizedBox(height: 8),
                        Text(
                          statusMsg,
                          style: const TextStyle(color: Colors.amberAccent, fontSize: 11.5),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(dialogCtx).pop(),
                  child: const Text('Cancel', style: TextStyle(color: Colors.white54)),
                ),
                ElevatedButton(
                  onPressed: () async {
                    final enteredFish = tokenCtrl.text.trim();
                    setState(() {
                      _fishApiToken = enteredFish.isNotEmpty ? enteredFish : TtsService.defaultFishToken;
                      _selectedAiModel = draftAiModel;
                      _selectedAiProvider = draftAiModel.contains('mistral') ? 'mistral' : 'groq';
                      _apiKeyController.text = aiKeyCtrl.text.trim();
                    });
                    await _saveSettings();
                    if (dialogCtx.mounted) Navigator.of(dialogCtx).pop();
                    if (mounted) {
                      ScaffoldMessenger.of(this.context).showSnackBar(
                        const SnackBar(
                          content: Text('Settings & Voices saved!'),
                          backgroundColor: Colors.green,
                        ),
                      );
                    }
                  },
                  style: ElevatedButton.styleFrom(backgroundColor: Colors.redAccent),
                  child: const Text('Save Settings', style: TextStyle(color: Colors.white)),
                ),
              ],
            );
          },
        );
      },
    );
  }
}
