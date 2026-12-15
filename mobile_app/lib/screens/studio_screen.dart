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
  double _pipX = 0.68; // normalized 0..1 inside video frame
  double _pipY = 0.06;
  double _pipScale = 0.28;

  // Real-time InShot Native Preview + Playhead Scrubbing
  VideoPlayerController? _previewVideoController;
  String? _previewLoadedPath;
  double _playheadSec = 0.0;
  bool _isLiveFullPreviewPlaying = false;
  bool _isLoadingLiveFullPreview = false;
  Timer? _livePreviewTimer;
  int _livePreviewClipIdx = 0;

  // Undo / Redo history stacks
  final List<Map<String, dynamic>> _undoStack = [];
  final List<Map<String, dynamic>> _redoStack = [];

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
  String _selectedAiModel = 'qwen/qwen3.8-27b';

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
          if (json['selectedVoice'] != null) _selectedVoice = json['selectedVoice'];
          if (json['ttsSpeed'] != null) _ttsSpeed = (json['ttsSpeed'] as num).toDouble();
          if (json['aiModel'] != null) _selectedAiModel = json['aiModel'];
          if (json['aiProvider'] != null) _selectedAiProvider = json['aiProvider'];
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
    final jsCall =
        'if (window.setPreviewData) { window.setPreviewData(${jsonEncode(data)}); } '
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

    setState(() {
      _isLoadingVoicePreview = true;
    });

    try {
      final audioPath = await TtsService.generateSpeech(
        text: script,
        voice: _selectedVoice,
        speed: _ttsSpeed,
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
      'pipScale': _pipScale,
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
      _pipScale = snap['pipScale'] as double;
      _config.frameScale = snap['frameScale'] as double;
      _syncLegacyMediaLists();
    });
    _syncConfigToWeb();
    _syncNativePreviewToPlayhead();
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

    if (clip.isImage) {
      if (_previewVideoController != null && _previewVideoController!.value.isPlaying) {
        await _previewVideoController!.pause();
      }
      if (mounted) setState(() {});
      return;
    }

    if (forceReload || _previewLoadedPath != clip.path || _previewVideoController == null) {
      await _previewVideoController?.dispose();
      _previewVideoController = VideoPlayerController.file(File(clip.path));
      _previewLoadedPath = clip.path;
      await _previewVideoController!.initialize();
      await _previewVideoController!.setVolume(clip.volume);
    }

    final targetSourceSec = (clip.trimStartSec + resolved.localSec * clip.speed)
        .clamp(clip.trimStartSec, clip.trimEndSec);
    if (!_isLiveFullPreviewPlaying) {
      await _previewVideoController!.seekTo(Duration(milliseconds: (targetSourceSec * 1000).round()));
    }
    if (mounted) setState(() {});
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
    }
  }

  void _clearVideo() {
    _pushUndoState();
    _stopFullLivePreview();
    setState(() {
      _timelineClips.clear();
      _syncLegacyMediaLists();
    });
    LocalVideoServer.setVideoPath(null);
    _syncConfigToWeb();
    _syncNativePreviewToPlayhead();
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
    double trimStart = clip.trimStartSec;
    double trimEnd = clip.trimEndSec;
    double speed = clip.speed;
    double volume = clip.volume;
    bool kenBurns = clip.kenBurns;
    double photoDur = clip.playbackDurationSec;

    await showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xFF1E293B),
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(16))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModalState) => Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '${clip.isImage ? "Photo" : "Video"} Settings: ${clip.fileName}',
                style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 14),
                overflow: TextOverflow.ellipsis,
              ),
              const SizedBox(height: 12),
              if (clip.isImage) ...[
                Text('Photo Duration: ${photoDur.toStringAsFixed(1)}s',
                    style: const TextStyle(color: Colors.white70, fontSize: 12)),
                Slider(
                  value: photoDur.clamp(1.0, 15.0),
                  min: 1.0,
                  max: 15.0,
                  divisions: 28,
                  activeColor: Colors.amber,
                  onChanged: (v) => setModalState(() => photoDur = v),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Smooth Zoom Motion (Ken Burns)',
                      style: TextStyle(color: Colors.white, fontSize: 13)),
                  value: kenBurns,
                  activeColor: Colors.amber,
                  onChanged: (v) => setModalState(() => kenBurns = v),
                ),
              ] else ...[
                Text('Trim: ${trimStart.toStringAsFixed(1)}s - ${trimEnd.toStringAsFixed(1)}s (Max ${clip.sourceDurationSec.toStringAsFixed(1)}s)',
                    style: const TextStyle(color: Colors.white70, fontSize: 12)),
                RangeSlider(
                  values: RangeValues(
                    trimStart.clamp(0.0, clip.sourceDurationSec),
                    trimEnd.clamp(0.2, clip.sourceDurationSec),
                  ),
                  min: 0.0,
                  max: math.max(0.5, clip.sourceDurationSec),
                  activeColor: Colors.blueAccent,
                  onChanged: (rv) {
                    if (rv.end - rv.start >= 0.3) {
                      setModalState(() {
                        trimStart = rv.start;
                        trimEnd = rv.end;
                      });
                    }
                  },
                ),
                Text('Clip Speed: ${speed.toStringAsFixed(2)}x',
                    style: const TextStyle(color: Colors.white70, fontSize: 12)),
                Slider(
                  value: speed.clamp(0.5, 2.0),
                  min: 0.5,
                  max: 2.0,
                  divisions: 15,
                  activeColor: Colors.amber,
                  onChanged: (v) => setModalState(() => speed = v),
                ),
                Text('Clip Audio Volume: ${(volume * 100).round()}%',
                    style: const TextStyle(color: Colors.white70, fontSize: 12)),
                Slider(
                  value: volume.clamp(0.0, 1.0),
                  min: 0.0,
                  max: 1.0,
                  divisions: 10,
                  activeColor: Colors.greenAccent,
                  onChanged: (v) => setModalState(() => volume = v),
                ),
              ],
              const SizedBox(height: 8),
              SizedBox(
                width: double.infinity,
                child: ElevatedButton(
                  style: ElevatedButton.styleFrom(backgroundColor: Colors.amber, foregroundColor: Colors.black),
                  onPressed: () {
                    setState(() {
                      if (clip.isImage) {
                        clip.trimStartSec = 0.0;
                        clip.trimEndSec = photoDur;
                        clip.kenBurns = kenBurns;
                      } else {
                        clip.trimStartSec = trimStart;
                        clip.trimEndSec = trimEnd;
                        clip.speed = speed;
                        clip.volume = volume;
                      }
                      _syncLegacyMediaLists();
                    });
                    Navigator.pop(ctx);
                  },
                  child: const Text('Apply Changes', style: TextStyle(fontWeight: FontWeight.bold)),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _pickPipLayer() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['mp4', 'mov', 'mkv', 'webm', 'jpg', 'jpeg', 'png', 'webp'],
      allowMultiple: false,
    );
    if (result != null && result.files.isNotEmpty && result.files.first.path != null) {
      setState(() {
        _pipLayerPath = result.files.first.path;
        _pipLayerName = result.files.first.name;
      });
    }
  }

  void _clearPipLayer() {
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
    if (mounted) {
      setState(() {
        _isLiveFullPreviewPlaying = false;
        _isPlayingVoicePreview = false;
      });
    }
  }

  Future<void> _toggleFullLivePreview() async {
    if (_isLiveFullPreviewPlaying) {
      _stopFullLivePreview();
      return;
    }

    if (_timelineClips.isEmpty && _scriptController.text.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Add at least 1 clip/photo or a script to preview.')),
      );
      return;
    }

    setState(() => _isLoadingLiveFullPreview = true);
    try {
      String? audioPath = _selectedAudioPath;
      if ((audioPath == null || !File(audioPath).existsSync()) &&
          _scriptController.text.trim().isNotEmpty) {
        audioPath = await TtsService.generateSpeech(
          text: _scriptController.text.trim(),
          voice: _selectedVoice,
          speed: _ttsSpeed,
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

      if (_timelineClips.isNotEmpty) {
        await _syncNativePreviewToPlayhead();
        final clip = _timelineClips[_livePreviewClipIdx];
        if (!clip.isImage && _previewVideoController != null && _previewVideoController!.value.isInitialized) {
          await _previewVideoController!.setPlaybackSpeed(clip.speed.clamp(0.5, 2.0));
          await _previewVideoController!.play();
        }
      }

      setState(() {
        _isLiveFullPreviewPlaying = true;
        _isPlayingVoicePreview = audioPath != null;
      });

      _livePreviewTimer?.cancel();
      _livePreviewTimer = Timer.periodic(const Duration(milliseconds: 100), (t) async {
        if (!mounted || !_isLiveFullPreviewPlaying) {
          t.cancel();
          return;
        }
        final totalLoop = _timelineClips.fold<double>(0.0, (s, c) => s + c.effectiveDurationSec);
        setState(() {
          _playheadSec += 0.1;
          if (totalLoop > 0 && _playheadSec >= totalLoop) {
            _playheadSec = 0.0;
          }
        });

        if (_timelineClips.isNotEmpty) {
          final prevIdx = _livePreviewClipIdx;
          final resolved = _resolvePlayheadClip();
          if (resolved.index != prevIdx) {
            await _syncNativePreviewToPlayhead(forceReload: true);
            final newClip = _timelineClips[resolved.index];
            if (!newClip.isImage && _previewVideoController != null && _previewVideoController!.value.isInitialized) {
              await _previewVideoController!.setPlaybackSpeed(newClip.speed.clamp(0.5, 2.0));
              await _previewVideoController!.play();
            }
          }
        }

        final vp = _voicePreviewPlayer;
        if (vp != null && vp.value.isInitialized) {
          if (vp.value.position >= vp.value.duration && vp.value.duration > Duration.zero) {
            _stopFullLivePreview();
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

  void _showApiKeyDialog() {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1E293B),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        title: const Row(
          children: [
            Icon(Icons.vpn_key_rounded, color: Colors.amber, size: 20),
            SizedBox(width: 8),
            Text('Custom AI API Key', style: TextStyle(color: Colors.white, fontSize: 15)),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Default built-in Groq key is active. To use your personal Groq/Mistral key, paste it below:',
              style: TextStyle(color: Colors.white70, fontSize: 12),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _apiKeyController,
              style: const TextStyle(color: Colors.white, fontSize: 12),
              decoration: InputDecoration(
                hintText: 'gsk_... (Groq) or Mistral key',
                hintStyle: const TextStyle(color: Colors.white38, fontSize: 11),
                filled: true,
                fillColor: const Color(0xFF0F172A),
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () {
              _apiKeyController.clear();
              _saveSettings();
              Navigator.pop(ctx);
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('Reverted to default built-in Groq key')),
              );
            },
            child: const Text('Reset Default', style: TextStyle(color: Colors.white60)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: Colors.blueAccent),
            onPressed: () {
              _saveSettings();
              Navigator.pop(ctx);
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('Custom API key saved!')),
              );
            },
            child: const Text('Save', style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );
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
            backgroundColor: const Color(0xFF1E293B),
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
          backgroundColor: const Color(0xFF1E293B),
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
      );

      final outputPath = await VideoEngineService.renderVideo(
        videoPath: _selectedVideoPath!,
        videoPaths: _selectedVideoPaths,
        timelineClips: _timelineClips,
        pipVideoPath: _pipLayerPath,
        pipX: _pipX,
        pipY: _pipY,
        pipScale: _pipScale,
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
          backgroundColor: const Color(0xFF1E293B),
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
      backgroundColor: const Color(0xFF0B1120),
      appBar: AppBar(
        backgroundColor: const Color(0xFF0F172A),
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
        ],
      ),
      body: SingleChildScrollView(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // ==========================================
              // LIVE LAYOUT & OUTPUT MONITOR
              // ==========================================
              _buildMonitorCard(monitorRatio, isVertical),

              const SizedBox(height: 16),

              // ==========================================
              // 1. VIDEO FOOTAGE & CHANNEL LOGO
              // ==========================================
              _buildStep1Card(),

              const SizedBox(height: 16),

              // ==========================================
              // 2. AUDIO & VOICEOVER ENGINE
              // ==========================================
              _buildStep2Card(),

              const SizedBox(height: 16),

              // ==========================================
              // 3. BROADCAST LAYOUT, HEADLINES & TOGGLES
              // ==========================================
              _buildStep3Card(isVertical),

              const SizedBox(height: 16),

              // ==========================================
              // 4. BROADCAST AUDIO MIXING & VIDEO TIMELINE
              // ==========================================
              _buildStep4Card(),

              const SizedBox(height: 20),

              // ==========================================
              // GENERATE / DOWNLOAD BUTTON
              // ==========================================
              _buildGenerateSection(),

              const SizedBox(height: 40),
            ],
          ),
        ),
      ),
    );
  }

  // Monitor Card
  Widget _buildMonitorCard(double monitorRatio, bool isVertical) {
    return Container(
      decoration: BoxDecoration(
        color: const Color(0xFF1E293B),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFF334155)),
      ),
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Text(
                'Live Layout & Output Monitor',
                style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 15),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: isVertical ? Colors.amber.withOpacity(0.15) : Colors.red.withOpacity(0.15),
                  borderRadius: BorderRadius.circular(4),
                  border: Border.all(
                    color: isVertical ? Colors.amber : Colors.redAccent,
                  ),
                ),
                child: Text(
                  isVertical ? '9:16 VERTICAL' : '16:9 LANDSCAPE',
                  style: TextStyle(
                    color: isVertical ? Colors.amber : Colors.redAccent,
                    fontSize: 10,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),

          // Live WebView Monitor (Exact 16:9 or 9:16 layout)
          Center(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: Container(
                color: Colors.black,
                constraints: BoxConstraints(
                  maxHeight: isVertical ? 420 : 220,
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

                      // Exact video frame box matching export 1:1
                      double frameL, frameT, frameW, frameH;
                      if (!isVertical) {
                        final layout = OverlayRendererService.calculateFrameLayout(_config);
                        frameL = layout.x * (monW / 1920.0);
                        frameT = layout.y * (monH / 1080.0);
                        frameW = layout.w * (monW / 1920.0);
                        frameH = layout.h * (monH / 1080.0);
                      } else {
                        final topB = _config.enableTopBar ? (340.0 * monH / 1672.0) : (20.0 * monH / 1672.0);
                        final botB = (_config.enableTicker ? 1150.0 : 1372.0) * monH / 1672.0;
                        frameL = 0;
                        frameT = topB;
                        frameW = monW;
                        frameH = math.max(40.0, botB - topB);
                      }

                      final crop = activeClip.cropRect;
                      Widget mediaWidget;
                      if (activeClip.isImage) {
                        mediaWidget = Image.file(File(activeClip.path), fit: BoxFit.contain);
                      } else if (_previewVideoController != null && _previewVideoController!.value.isInitialized) {
                        mediaWidget = FittedBox(
                          fit: BoxFit.contain,
                          child: SizedBox(
                            width: _previewVideoController!.value.size.width,
                            height: _previewVideoController!.value.size.height,
                            child: VideoPlayer(_previewVideoController!),
                          ),
                        );
                      } else {
                        mediaWidget = const Center(child: CircularProgressIndicator(color: Colors.amber));
                      }

                      // Apply real-time crop preview
                      if (activeClip.hasCrop) {
                        mediaWidget = ClipRect(
                          child: Align(
                            alignment: Alignment(
                              (crop.left + crop.width / 2 - 0.5) * 2,
                              (crop.top + crop.height / 2 - 0.5) * 2,
                            ),
                            widthFactor: crop.width.clamp(0.15, 1.0),
                            heightFactor: crop.height.clamp(0.15, 1.0),
                            child: mediaWidget,
                          ),
                        );
                      }

                      return Stack(
                        fit: StackFit.expand,
                        children: [
                          // Layer 1: Background Waves (16:9 Glossy Red / 9:16 Waves)
                          if (_config.frameScale < 250.0)
                            Image.asset(
                              isVertical ? 'assets/web/waves.png' : 'assets/web/Glossy Red News Waves.png',
                              fit: BoxFit.cover,
                            ),

                          // Layer 2: Real-Time Native Video/Photo + Crop inside exact frame
                          Positioned(
                            left: frameL,
                            top: frameT,
                            width: frameW,
                            height: frameH,
                            child: Container(
                              color: Colors.black54,
                              child: Center(child: mediaWidget),
                            ),
                          ),

                          // Layer 3: Transparent News Graphics Overlay (WebView)
                          IgnorePointer(
                            child: WebViewWidget(controller: _webViewController),
                          ),

                          // Layer 4: Draggable PiP Layer (drag anywhere on monitor!)
                          if (_pipLayerPath != null)
                            Positioned(
                              left: frameL + (_pipX.clamp(0.0, 0.85) * frameW),
                              top: frameT + (_pipY.clamp(0.0, 0.85) * frameH),
                              width: frameW * _pipScale.clamp(0.12, 0.70),
                              height: frameH * _pipScale.clamp(0.12, 0.70),
                              child: GestureDetector(
                                onPanUpdate: (details) {
                                  setState(() {
                                    _pipX = (_pipX + details.delta.dx / frameW).clamp(0.0, 1.0 - _pipScale);
                                    _pipY = (_pipY + details.delta.dy / frameH).clamp(0.0, 1.0 - _pipScale);
                                  });
                                },
                                child: Container(
                                  decoration: BoxDecoration(
                                    border: Border.all(color: Colors.purpleAccent, width: 2),
                                    borderRadius: BorderRadius.circular(4),
                                    color: Colors.black87,
                                  ),
                                  child: TimelineClip.isImagePath(_pipLayerPath!)
                                      ? Image.file(File(_pipLayerPath!), fit: BoxFit.cover)
                                      : const Center(
                                          child: Column(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              Icon(Icons.layers, color: Colors.purpleAccent, size: 18),
                                              Text('PiP Video', style: TextStyle(color: Colors.white, fontSize: 9)),
                                            ],
                                          ),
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

          // InShot-Style Playhead Transport Bar (Play/Pause + Scrub Slider + Exact Split)
          if (_timelineClips.isNotEmpty) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                color: const Color(0xFF0F172A),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: Colors.white12),
              ),
              child: Row(
                children: [
                  IconButton(
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(minWidth: 34, minHeight: 34),
                    icon: _isLoadingLiveFullPreview
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2, color: Colors.amber),
                          )
                        : Icon(
                            _isLiveFullPreviewPlaying ? Icons.pause_circle_filled : Icons.play_circle_filled,
                            color: _isLiveFullPreviewPlaying ? Colors.redAccent : Colors.amber,
                            size: 28,
                          ),
                    onPressed: _isLoadingLiveFullPreview ? null : _toggleFullLivePreview,
                  ),
                  Text(
                    '${_playheadSec.toStringAsFixed(1)}s',
                    style: const TextStyle(color: Colors.amber, fontSize: 11, fontWeight: FontWeight.bold),
                  ),
                  Expanded(
                    child: Slider(
                      value: _playheadSec.clamp(0.0, math.max(0.1, _selectedVideoDuration)),
                      min: 0.0,
                      max: math.max(0.1, _selectedVideoDuration),
                      activeColor: Colors.amber,
                      inactiveColor: Colors.white24,
                      onChanged: (v) {
                        if (_isLiveFullPreviewPlaying) _stopFullLivePreview();
                        setState(() => _playheadSec = v);
                        _syncNativePreviewToPlayhead();
                      },
                    ),
                  ),
                  Text(
                    '${_selectedVideoDuration.toStringAsFixed(1)}s',
                    style: const TextStyle(color: Colors.white54, fontSize: 11),
                  ),
                  const SizedBox(width: 6),
                  InkWell(
                    onTap: () => _splitClipAt(_selectedClipIndex),
                    borderRadius: BorderRadius.circular(6),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                      decoration: BoxDecoration(
                        color: Colors.white10,
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(color: Colors.amber.withOpacity(0.5)),
                      ),
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.content_cut, color: Colors.amber, size: 14),
                          SizedBox(width: 4),
                          Text('Split', style: TextStyle(color: Colors.amber, fontSize: 11, fontWeight: FontWeight.bold)),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],

          const SizedBox(height: 12),

          // Video Footage Screen Size Slider (70% - 250%) directly below monitor
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Text("📺 Video Footage Screen Size",
                  style: TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.bold)),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: Colors.amber.withOpacity(0.2),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Text(
                  "${_config.frameScale.toInt()}% ${_config.frameScale == 100 ? '(Default)' : (_config.frameScale >= 250 ? '(Full Screen)' : (_config.frameScale >= 180 ? '(Wide)' : '(Compact)'))}",
                  style: const TextStyle(color: Colors.amber, fontWeight: FontWeight.bold, fontSize: 11),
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
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: const [
              Text("70% (Compact)", style: TextStyle(color: Colors.white38, fontSize: 10)),
              Text("100% (Default)", style: TextStyle(color: Colors.white38, fontSize: 10)),
              Text("180% (Wide)", style: TextStyle(color: Colors.white38, fontSize: 10)),
              Text("250% (Full Screen)", style: TextStyle(color: Colors.white38, fontSize: 10)),
            ],
          ),
        ],
      ),
    );
  }

  // Step 1: Media Files Card
  Widget _buildStep1Card() {
    return Container(
      decoration: BoxDecoration(
        color: const Color(0xFF1E293B),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFF334155)),
      ),
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildStepHeader("1", "Video Footage & Channel Logo"),
          const SizedBox(height: 14),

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
            // Optional PiP / Layer Overlay (2nd Video or Photo)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: const Color(0xFF0F172A),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: Colors.purpleAccent.withOpacity(0.4)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const Icon(Icons.layers, color: Colors.purpleAccent, size: 18),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          _pipLayerName != null
                              ? 'PiP Layer: $_pipLayerName (Drag on Monitor to Move)'
                              : 'Optional PiP / B-Roll Layer (Video or Photo)',
                          style: const TextStyle(color: Colors.white70, fontSize: 11),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      if (_pipLayerPath != null)
                        IconButton(
                          icon: const Icon(Icons.close, color: Colors.redAccent, size: 16),
                          padding: EdgeInsets.zero,
                          constraints: const BoxConstraints(),
                          onPressed: _clearPipLayer,
                        )
                      else
                        TextButton(
                          onPressed: _pickPipLayer,
                          style: TextButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 8)),
                          child: const Text('Add Layer', style: TextStyle(color: Colors.purpleAccent, fontSize: 11)),
                        ),
                    ],
                  ),
                  if (_pipLayerPath != null) ...[
                    const SizedBox(height: 4),
                    Row(
                      children: [
                        Text(
                          'PiP Size: ${(_pipScale * 100).round()}%',
                          style: const TextStyle(color: Colors.purpleAccent, fontSize: 11),
                        ),
                        Expanded(
                          child: Slider(
                            value: _pipScale.clamp(0.15, 0.65),
                            min: 0.15,
                            max: 0.65,
                            divisions: 20,
                            activeColor: Colors.purpleAccent,
                            onChanged: (v) => setState(() => _pipScale = v),
                          ),
                        ),
                      ],
                    ),
                  ],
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
                            color: const Color(0xFF1E293B),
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
                            color: const Color(0xFF1E293B),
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
        color: const Color(0xFF1E293B),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFF334155)),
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
                border: Border.all(color: const Color(0xFF334155)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text(
                        "AI Script & Elements Writer",
                        style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 12),
                      ),
                      Row(
                        children: [
                          IconButton(
                            icon: const Icon(Icons.vpn_key_rounded, size: 16, color: Colors.amber),
                            tooltip: "Custom API Key Settings",
                            padding: const EdgeInsets.only(right: 6),
                            constraints: const BoxConstraints(),
                            onPressed: _showApiKeyDialog,
                          ),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                            decoration: BoxDecoration(
                              color: const Color(0xFF1E293B),
                              borderRadius: BorderRadius.circular(4),
                              border: Border.all(color: const Color(0xFF334155)),
                            ),
                            child: DropdownButtonHideUnderline(
                              child: DropdownButton<String>(
                                value: _selectedAiModel,
                                dropdownColor: const Color(0xFF0F172A),
                                isDense: true,
                                style: const TextStyle(color: Colors.white, fontSize: 11),
                                items: const [
                                  DropdownMenuItem(
                                    value: "qwen/qwen3.8-27b",
                                    child: Text("Groq (Qwen 3.8 - Recommended)"),
                                  ),
                                  DropdownMenuItem(
                                    value: "openai/gpt-oss-120b",
                                    child: Text("Groq (GPT-OSS 120B)"),
                                  ),
                                  DropdownMenuItem(
                                    value: "openai/gpt-oss-20b",
                                    child: Text("Groq (GPT-OSS 20B)"),
                                  ),
                                ],
                                onChanged: (val) {
                                  if (val != null) {
                                    setState(() {
                                      _selectedAiModel = val;
                                      _selectedAiProvider = "groq";
                                    });
                                  }
                                },
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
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
                            fillColor: const Color(0xFF1E293B),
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

            // Voice Selector (All 9 Voices)
            const Text(
              "Anchor Voice (9 Professional TV Broadcasters)",
              style: TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 6),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              decoration: BoxDecoration(
                color: const Color(0xFF0F172A),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: const Color(0xFF334155)),
              ),
              child: DropdownButtonHideUnderline(
                child: DropdownButton<String>(
                  value: _selectedVoice,
                  isExpanded: true,
                  dropdownColor: const Color(0xFF0F172A),
                  style: const TextStyle(color: Colors.white, fontSize: 13),
                  items: kNewsVoices.map((voice) {
                    return DropdownMenuItem<String>(
                      value: voice.id,
                      child: Text(voice.name, overflow: TextOverflow.ellipsis),
                    );
                  }).toList(),
                  onChanged: (val) {
                    if (val != null) setState(() => _selectedVoice = val);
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
        color: const Color(0xFF1E293B),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFF334155)),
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
              border: Border.all(color: const Color(0xFF334155)),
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
        color: const Color(0xFF1E293B),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFF334155)),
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
              border: Border.all(color: const Color(0xFF334155)),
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
                border: Border.all(color: const Color(0xFF334155), style: BorderStyle.solid),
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
                        fillColor: const Color(0xFF1E293B),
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
              color: const Color(0xFF1E293B),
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
          color: isSelected ? Colors.redAccent : const Color(0xFF1E293B),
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
}
