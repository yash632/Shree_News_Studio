import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import '../models/broadcast_config.dart';

class FrameLayout {
  final double x;
  final double y;
  final double w;
  final double h;
  final double anchorX;
  FrameLayout({
    required this.x,
    required this.y,
    required this.w,
    required this.h,
    required this.anchorX,
  });
}

class OverlayRendererService {
  /// Calculates footage frame & anchor coordinates matching web app.js 1:1
  static FrameLayout calculateFrameLayout(BroadcastConfig config) {
    final scaleVal = config.frameScale;
    final scale = scaleVal / 100.0;
    const stdW = 770.0;
    const stdH = 567.0;
    final showTop = config.enableTopBar;
    final showSidebar = config.enableSidebar;
    final showAnchor = config.enableAnchor;
    final showTicker = config.enableTicker;
    final brkTop = showTicker ? 768.0 : 900.0;

    final topNavBottom = showTop ? 148.0 : 0.0;
    final availH = math.max(100.0, brkTop - topNavBottom);
    final centerVerticalY = math.max(0.0, topNavBottom + (availH - stdH) / 2.0);

    double frameW = stdW;
    double frameH = stdH;
    double frameX = (1920.0 - stdW) / 2.0;
    double frameY = centerVerticalY;
    double anchorX = 100.0;

    if (scaleVal >= 100.0) {
      final t = math.min(1.0, (scaleVal - 100.0) / 150.0);
      frameW = stdW + (1920.0 - stdW) * t;
      frameH = stdH + (1080.0 - stdH) * t;
      final targetCenterY = (1080.0 - frameH) / 2.0;
      frameY = centerVerticalY + (targetCenterY - centerVerticalY) * t;
    } else {
      frameW = stdW * scale;
      frameH = stdH * scale;
      frameY = centerVerticalY + (stdH - frameH) / 2.0;
    }

    if (!showSidebar && !showAnchor) {
      frameX = (1920.0 - frameW) / 2.0;
      final freeH = brkTop - topNavBottom;
      frameY = topNavBottom + (freeH - frameH) / 2.0;
    } else if (showAnchor && showSidebar) {
      const openRight = 1000.0;
      final stdX = math.max(0.0, openRight + (1920.0 - openRight - stdW) / 2.0);
      final targetCenterX = (1920.0 - frameW) / 2.0;
      final t = scaleVal >= 100.0 ? math.min(1.0, (scaleVal - 100.0) / 150.0) : 0.0;
      frameX = stdX * (1.0 - t) + targetCenterX * t;
      anchorX = 380.0;
    } else if (!showAnchor && showSidebar) {
      const openStart = 400.0;
      final openWidth = 1920.0 - openStart;
      final stdX = math.max(0.0, openStart + (openWidth - stdW) / 2.0);
      final targetCenterX = (1920.0 - frameW) / 2.0;
      final t = scaleVal >= 100.0 ? math.min(1.0, (scaleVal - 100.0) / 150.0) : 0.0;
      frameX = stdX * (1.0 - t) + targetCenterX * t;
    } else if (showAnchor && !showSidebar) {
      anchorX = 100.0;
      const rightStart = 650.0;
      final rightWidth = 1920.0 - rightStart;
      final stdX = math.max(0.0, rightStart + (rightWidth - stdW) / 2.0);
      final targetCenterX = (1920.0 - frameW) / 2.0;
      final t = scaleVal >= 100.0 ? math.min(1.0, (scaleVal - 100.0) / 150.0) : 0.0;
      frameX = stdX * (1.0 - t) + targetCenterX * t;
    }

    return FrameLayout(
      x: frameX,
      y: frameY,
      w: frameW,
      h: frameH,
      anchorX: anchorX,
    );
  }

  static Future<ui.Image?> _tryLoadImage(String path) async {
    try {
      Uint8List bytes;
      if (path.startsWith('assets/')) {
        final ByteData data = await rootBundle.load(path);
        bytes = data.buffer.asUint8List();
      } else {
        bytes = await File(path).readAsBytes();
      }
      final ui.Codec codec = await ui.instantiateImageCodec(bytes);
      final ui.FrameInfo frameInfo = await codec.getNextFrame();
      return frameInfo.image;
    } catch (_) {
      return null;
    }
  }

  /// Returns true if [config.subHeadline] overflows the sub-headline bar and should scroll.
  static bool shouldScrollSubHeadline(BroadcastConfig config) {
    final text = config.subHeadline.trim();
    if (text.isEmpty) return false;
    final isVertical = config.aspectRatio == "9:16";
    final double fontSize = isVertical ? 34.0 : 38.0;
    final double maxBoxW = isVertical ? 870.0 : 1280.0;
    final painter = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(fontSize: fontSize, fontWeight: FontWeight.w800, fontFamily: 'Hind'),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    return painter.width > maxBoxW;
  }

  /// Pure 100% Dynamic Broadcast Overlay Renderer
  /// Zero pre-rendered static plates. Everything is responsive to user toggles!
  static Future<String> generateOverlay({
    required BroadcastConfig config,
    required int targetWidth,
    required int targetHeight,
    String? customLogoPath,
    bool renderTickerText = true,
    bool renderSubHeadlineText = true,
  }) async {
    final isVertical = config.aspectRatio == "9:16";
    final double baseWidth = isVertical ? 941.0 : 1920.0;
    final double baseHeight = isVertical ? 1672.0 : 1080.0;

    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(
      recorder,
      ui.Rect.fromLTWH(0, 0, targetWidth.toDouble(), targetHeight.toDouble()),
    );

    final double scaleX = targetWidth / baseWidth;
    final double scaleY = targetHeight / baseHeight;

    // Current time & date calculations
    final now = DateTime.now();
    final hour = now.hour % 12 == 0 ? 12 : now.hour % 12;
    final minute = now.minute.toString().padLeft(2, '0');
    final ampm = now.hour >= 12 ? 'PM' : 'AM';
    final timeStr = "$hour:$minute $ampm";

    const months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];
    const hindiDays = ["रविवार", "सोमवार", "मंगलवार", "बुधवार", "गुरुवार", "शुक्रवार", "शनिवार"];
    final dateStr = "${now.day.toString().padLeft(2, '0')} ${months[now.month - 1]} ${now.year}";
    final dayStr = hindiDays[now.weekday % 7];

    // Load necessary channel assets
    final logoImg = await _tryLoadImage(customLogoPath ?? 'assets/web/logo.png') ??
        await _tryLoadImage('assets/web/logo.png');
    final palaceImg = await _tryLoadImage('assets/web/palace.jpg');
    final globeImg = await _tryLoadImage('assets/web/globe.jpg');
    final highwayImg = await _tryLoadImage('assets/web/highway.jpg');

    if (!isVertical) {
      // -------------------------------------------------------------
      // 16:9 LANDSCAPE BROADCAST MODE
      // -------------------------------------------------------------
      final layout = calculateFrameLayout(config);
      final brkTop = config.enableTicker ? 768.0 : 900.0;

      // 1. Top Bar (Header + Cards + Channel Logo)
      if (config.enableTopBar) {
        _drawLandscapeTopBar(
          canvas: canvas,
          scaleX: scaleX,
          scaleY: scaleY,
          logoImg: logoImg,
          palaceImg: palaceImg,
          globeImg: globeImg,
          highwayImg: highwayImg,
        );
      }

      // 2. Left Sidebar (Dynamic 1 to 5 Points)
      if (config.enableSidebar) {
        _drawLandscapeSidebar(
          canvas: canvas,
          scaleX: scaleX,
          scaleY: scaleY,
          items: config.sidebarItems,
        );
      }

      // 3. Studio Anchor Window (Picture-in-Picture)
      if (config.enableAnchor) {
        final anchorImg = await _tryLoadImage('assets/web/anchor.png');
        if (anchorImg != null) {
          final anchorY = (brkTop - 620.0) * scaleY;
          final anchorX = layout.anchorX * scaleX;
          final anchorW = 720.0 * scaleX;
          final anchorH = 620.0 * scaleY;
          canvas.drawImageRect(
            anchorImg,
            ui.Rect.fromLTWH(0, 0, anchorImg.width.toDouble(), anchorImg.height.toDouble()),
            ui.Rect.fromLTWH(anchorX, anchorY, anchorW, anchorH),
            ui.Paint(),
          );
        }
      }

      // 4. Location Pin Tag (never overlap Top Bar when footage is full-screen)
      if (config.enableLocation && config.locationText.trim().isNotEmpty) {
        final locX = (layout.x + 8.0) * scaleX;
        final minLocY = config.enableTopBar ? 158.0 : 10.0;
        final locY = math.max(layout.y + 10.0, minLocY) * scaleY;
        _drawLocationTag(
          canvas: canvas,
          scaleX: scaleX,
          scaleY: scaleY,
          locX: locX,
          locY: locY,
          locationText: config.locationText,
        );
      }

      // 5. Breaking News Lower Third (Band + Text)
      _drawBreakingNewsBand(
        canvas: canvas,
        isVertical: false,
        scaleX: scaleX,
        scaleY: scaleY,
        brkTop: brkTop,
        headlineText: config.headlineText,
        subHeadlineText: config.subHeadline,
        renderSubHeadlineText: renderSubHeadlineText,
      );

      // 6. Bottom Ticker & Date/Time
      if (config.enableTicker) {
        _drawLandscapeBottomTicker(
          canvas: canvas,
          scaleX: scaleX,
          scaleY: scaleY,
          enableDateTime: config.enableDateTime,
          timeStr: timeStr,
          dateStr: dateStr,
          dayStr: dayStr,
          tickerTag: config.tickerTag,
          tickerText: config.tickerText,
          renderTickerText: renderTickerText,
        );
      }
    } else {
      // -------------------------------------------------------------
      // 9:16 VERTICAL REEL / SHORT BROADCAST MODE
      // -------------------------------------------------------------
      final topBound = config.enableTopBar ? 340.0 : 20.0;
      final brkTop = config.enableTicker ? 1150.0 : 1372.0;
      final availH = brkTop - topBound;
      final scaleVal = config.frameScale;
      final scale = scaleVal / 100.0;
      const stdW = 898.0;
      final stdH = math.min(717.0, availH * 0.88);

      double w, h;
      if (scaleVal >= 100.0) {
        final t = math.min(1.0, (scaleVal - 100.0) / 150.0);
        w = stdW + (941.0 - stdW) * t;
        h = stdH + (availH - stdH) * t;
      } else {
        w = stdW * scale;
        h = stdH * scale;
      }
      final x = (941.0 - w) / 2.0;
      final y = ((topBound + brkTop) / 2.0) - (h / 2.0);

      // 1. Portrait Top Bar
      if (config.enableTopBar) {
        _drawPortraitTopBar(
          canvas: canvas,
          scaleX: scaleX,
          scaleY: scaleY,
          logoImg: logoImg,
          palaceImg: palaceImg,
          globeImg: globeImg,
          highwayImg: highwayImg,
        );
      }

      // 2. Portrait Location Pin Tag
      if (config.enableLocation && config.locationText.trim().isNotEmpty) {
        final locX = math.max(22.0, x + 10.0) * scaleX;
        final locY = math.max(topBound + 15.0, y + 17.0) * scaleY;
        _drawLocationTag(
          canvas: canvas,
          scaleX: scaleX,
          scaleY: scaleY,
          locX: locX,
          locY: locY,
          locationText: config.locationText,
        );
      }

      // 3. Portrait Breaking News Lower Third
      _drawBreakingNewsBand(
        canvas: canvas,
        isVertical: true,
        scaleX: scaleX,
        scaleY: scaleY,
        brkTop: brkTop,
        headlineText: config.headlineText,
        subHeadlineText: config.subHeadline,
        renderSubHeadlineText: renderSubHeadlineText,
      );

      // 4. Portrait Bottom Ticker & Date/Time
      if (config.enableTicker) {
        _drawPortraitBottomTicker(
          canvas: canvas,
          scaleX: scaleX,
          scaleY: scaleY,
          enableDateTime: config.enableDateTime,
          timeStr: timeStr,
          dateStr: dateStr,
          dayStr: dayStr,
          tickerTag: config.tickerTag,
          tickerText: config.tickerText,
          renderTickerText: renderTickerText,
        );
      }
    }

    final picture = recorder.endRecording();
    final img = await picture.toImage(targetWidth, targetHeight);
    final pngBytes = await img.toByteData(format: ui.ImageByteFormat.png);

    if (pngBytes == null) {
      throw Exception('Failed to encode broadcast overlay PNG.');
    }

    final tempDir = await getTemporaryDirectory();
    final timestamp = DateTime.now().millisecondsSinceEpoch;
    final overlayFile = File('${tempDir.path}/dynamic_broadcast_overlay_$timestamp.png');
    await overlayFile.writeAsBytes(pngBytes.buffer.asUint8List());

    return overlayFile.path;
  }

  // ---------------------------------------------------------------------------
  // 1. LANDSCAPE TOP BAR
  // ---------------------------------------------------------------------------
  static void _drawLandscapeTopBar({
    required ui.Canvas canvas,
    required double scaleX,
    required double scaleY,
    ui.Image? logoImg,
    ui.Image? palaceImg,
    ui.Image? globeImg,
    ui.Image? highwayImg,
  }) {
    // Solid White Top Bar matching index.html (#header: #ffffff -> #f4f4f4 + 5px #c4121f border)
    canvas.drawRect(
      ui.Rect.fromLTWH(0, 0, 1920 * scaleX, 148 * scaleY),
      ui.Paint()
        ..shader = ui.Gradient.linear(
          ui.Offset(0, 0),
          ui.Offset(0, 148 * scaleY),
          [
            const Color(0xFFFFFFFF),
            const Color(0xFFF4F4F4),
          ],
          const [0.0, 1.0],
        ),
    );
    canvas.drawRect(
      ui.Rect.fromLTWH(0, 143 * scaleY, 1920 * scaleX, 5 * scaleY),
      ui.Paint()..color = const Color(0xFFC4121F),
    );

    // #banner: left:28 top:22 width:580 height:104 rounded yellow gradient + red left polygon
    canvas.drawRRect(
      ui.RRect.fromRectAndRadius(
        ui.Rect.fromLTWH(28 * scaleX, 22 * scaleY, 580 * scaleX, 104 * scaleY),
        ui.Radius.circular(10 * scaleX),
      ),
      ui.Paint()
        ..shader = ui.Gradient.linear(
          ui.Offset(28 * scaleX, 22 * scaleY),
          ui.Offset(28 * scaleX, 126 * scaleY),
          [const Color(0xFFFFF27A), const Color(0xFFFFD21F), const Color(0xFFFFB000)],
          const [0.0, 0.4, 1.0],
        ),
    );

    canvas.save();
    canvas.clipRRect(
      ui.RRect.fromRectAndRadius(
        ui.Rect.fromLTWH(28 * scaleX, 22 * scaleY, 580 * scaleX, 104 * scaleY),
        ui.Radius.circular(10 * scaleX),
      ),
    );
    final pathRed = ui.Path()
      ..moveTo(28 * scaleX, 22 * scaleY)
      ..lineTo(288 * scaleX, 22 * scaleY)
      ..lineTo(303 * scaleX, 74 * scaleY)
      ..lineTo(285 * scaleX, 126 * scaleY)
      ..lineTo(28 * scaleX, 126 * scaleY)
      ..close();
    canvas.drawPath(
      pathRed,
      ui.Paint()
        ..shader = ui.Gradient.linear(
          ui.Offset(28 * scaleX, 22 * scaleY),
          ui.Offset(303 * scaleX, 126 * scaleY),
          [const Color(0xFFF2131F), const Color(0xFFC30D18), const Color(0xFF960812)],
          const [0.0, 0.55, 1.0],
        ),
    );
    canvas.restore();

    _paintCenteredText(
      canvas: canvas,
      text: "आज की",
      rect: ui.Rect.fromLTWH(28 * scaleX, 22 * scaleY, 260 * scaleX, 104 * scaleY),
      style: TextStyle(
        color: Colors.white,
        fontSize: 54 * scaleY,
        fontWeight: FontWeight.w900,
        fontFamily: 'Hind',
        shadows: const [Shadow(color: Color(0x73000000), offset: Offset(0, 3), blurRadius: 3)],
      ),
    );
    _paintCenteredText(
      canvas: canvas,
      text: "बड़ी खबर",
      rect: ui.Rect.fromLTWH(300 * scaleX, 22 * scaleY, 308 * scaleX, 104 * scaleY),
      style: TextStyle(color: const Color(0xFF120606), fontSize: 54 * scaleY, fontWeight: FontWeight.w900, fontFamily: 'Hind'),
    );

    // 3 Header Cards matching exact index.html layout
    final cardSpecs = [
      {'img': palaceImg, 'x': 618.0, 'w': 334.0, 'padL': 140.0, 'thumbW': 120.0, 'circle': false, 'line1': 'प्रदेश की हर खबर', 'line2': 'सबसे पहले'},
      {'img': globeImg, 'x': 958.0, 'w': 294.0, 'padL': 116.0, 'thumbW': 88.0, 'circle': true, 'line1': 'देश-दुनिया की', 'line2': 'ताजा अपडेट'},
      {'img': highwayImg, 'x': 1258.0, 'w': 350.0, 'padL': 140.0, 'thumbW': 120.0, 'circle': false, 'line1': 'आपके शहर की', 'line2': 'हर छोटी-बड़ी खबर'},
    ];

    for (final spec in cardSpecs) {
      final cardX = (spec['x'] as double) * scaleX;
      final cardY = 24.0 * scaleY;
      final cardW = (spec['w'] as double) * scaleX;
      final cardH = 100.0 * scaleY;
      final padL = (spec['padL'] as double) * scaleX;
      final thumbW = (spec['thumbW'] as double) * scaleX;
      final isCircle = spec['circle'] as bool;

      // Card Gradient Background
      canvas.drawRect(
        ui.Rect.fromLTWH(cardX, cardY, cardW, cardH),
        ui.Paint()
          ..shader = ui.Gradient.linear(
            ui.Offset(cardX, cardY),
            ui.Offset(cardX, cardY + cardH),
            [const Color(0xFFFFFFFF), const Color(0xFFF0F0F0)],
            const [0.0, 1.0],
          ),
      );
      // 4px Red Left Border (#c4121f)
      canvas.drawRect(
        ui.Rect.fromLTWH(cardX, cardY, 4 * scaleX, cardH),
        ui.Paint()..color = const Color(0xFFC4121F),
      );

      // Card Thumbnail
      final cImg = spec['img'] as ui.Image?;
      if (cImg != null) {
        final tRect = ui.Rect.fromLTWH(cardX + 12 * scaleX, cardY + 6 * scaleY, thumbW, 88 * scaleY);
        canvas.save();
        if (isCircle) {
          canvas.clipPath(ui.Path()..addOval(tRect));
        } else {
          canvas.clipRRect(ui.RRect.fromRectAndRadius(tRect, ui.Radius.circular(4 * scaleX)));
        }
        canvas.drawImageRect(
          cImg,
          ui.Rect.fromLTWH(0, 0, cImg.width.toDouble(), cImg.height.toDouble()),
          tRect,
          ui.Paint(),
        );
        canvas.restore();
      }

      // Card Text
      _paintText(
        canvas: canvas,
        text: spec['line1'] as String,
        offset: ui.Offset(cardX + padL, cardY + 14 * scaleY),
        style: TextStyle(color: const Color(0xFF1C1C1C), fontSize: 22 * scaleY, fontWeight: FontWeight.w600, fontFamily: 'Hind'),
      );
      _paintText(
        canvas: canvas,
        text: spec['line2'] as String,
        offset: ui.Offset(cardX + padL, cardY + 48 * scaleY),
        style: TextStyle(color: const Color(0xFFC4121F), fontSize: 25 * scaleY, fontWeight: FontWeight.w800, fontFamily: 'Hind'),
      );
    }

    // Top Right Channel Logo (#logo: left:1625, top:0, w:295, h:172)
    if (logoImg != null) {
      final logoRect = ui.Rect.fromLTWH(1625 * scaleX, 0, 295 * scaleX, 172 * scaleY);
      canvas.drawImageRect(
        logoImg,
        ui.Rect.fromLTWH(0, 0, logoImg.width.toDouble(), logoImg.height.toDouble()),
        logoRect,
        ui.Paint(),
      );
    }
  }

  // ---------------------------------------------------------------------------
  // 2. PORTRAIT TOP BAR
  // ---------------------------------------------------------------------------
  static void _drawPortraitTopBar({
    required ui.Canvas canvas,
    required double scaleX,
    required double scaleY,
    ui.Image? logoImg,
    ui.Image? palaceImg,
    ui.Image? globeImg,
    ui.Image? highwayImg,
  }) {
    // Top background gradient
    canvas.drawRect(
      ui.Rect.fromLTWH(0, 0, 941 * scaleX, 352 * scaleY),
      ui.Paint()
        ..shader = ui.Gradient.linear(
          const ui.Offset(0, 0),
          ui.Offset(0, 352 * scaleY),
          const [Color(0xFF99000A), Color(0xFFBD0202), Color(0xFF800101)],
          const [0.0, 0.5, 1.0],
        ),
    );

    // Title Box: "आज की बड़ी खबर"
    final pathRed = ui.Path()
      ..moveTo(22 * scaleX, 64 * scaleY)
      ..lineTo(304 * scaleX, 64 * scaleY)
      ..lineTo(270 * scaleX, 181 * scaleY)
      ..lineTo(22 * scaleX, 181 * scaleY)
      ..close();
    canvas.drawPath(
      pathRed,
      ui.Paint()
        ..shader = ui.Gradient.linear(
          ui.Offset(22 * scaleX, 64 * scaleY),
          ui.Offset(304 * scaleX, 181 * scaleY),
          [const Color(0xFFD30202), const Color(0xFF8B0000)],
          const [0.0, 1.0],
        ),
    );

    final pathYellow = ui.Path()
      ..moveTo(288 * scaleX, 64 * scaleY)
      ..lineTo(610 * scaleX, 64 * scaleY)
      ..lineTo(576 * scaleX, 181 * scaleY)
      ..lineTo(270 * scaleX, 181 * scaleY)
      ..close();
    canvas.drawPath(
      pathYellow,
      ui.Paint()
        ..shader = ui.Gradient.linear(
          ui.Offset(288 * scaleX, 64 * scaleY),
          ui.Offset(610 * scaleX, 181 * scaleY),
          [const Color(0xFFFFEB3B), const Color(0xFFFBC02D)],
          const [0.0, 1.0],
        ),
    );

    _paintText(
      canvas: canvas,
      text: "आज की",
      offset: ui.Offset(55 * scaleX, 90 * scaleY),
      style: TextStyle(color: Colors.white, fontSize: 52 * scaleY, fontWeight: FontWeight.w900, fontFamily: 'Hind'),
    );
    _paintText(
      canvas: canvas,
      text: "बड़ी खबर",
      offset: ui.Offset(320 * scaleX, 90 * scaleY),
      style: TextStyle(color: Colors.black, fontSize: 52 * scaleY, fontWeight: FontWeight.w900, fontFamily: 'Hind'),
    );

    // Channel Logo Box at Top Right
    final logoCardX = 622 * scaleX;
    final logoCardY = 45 * scaleY;
    final logoCardW = 310 * scaleX;
    final logoCardH = 165 * scaleY;

    canvas.drawRRect(
      ui.RRect.fromRectAndRadius(ui.Rect.fromLTWH(logoCardX, logoCardY, logoCardW, logoCardH), ui.Radius.circular(24 * scaleX)),
      ui.Paint()..color = Colors.white,
    );
    if (logoImg != null) {
      canvas.drawImageRect(
        logoImg,
        ui.Rect.fromLTWH(0, 0, logoImg.width.toDouble(), logoImg.height.toDouble()),
        ui.Rect.fromLTWH(logoCardX + 10 * scaleX, logoCardY + 8 * scaleY, logoCardW - 20 * scaleX, logoCardH - 16 * scaleY),
        ui.Paint(),
      );
    }

    // 3 Cards Strip at y = 228 (Width 941)
    canvas.drawRect(
      ui.Rect.fromLTWH(0, 228 * scaleY, 941 * scaleX, 112 * scaleY),
      ui.Paint()..color = const Color(0xFFFAF2F4),
    );

    // Card 1: Palace (Left 17)
    if (palaceImg != null) {
      canvas.drawImageRect(
        palaceImg,
        ui.Rect.fromLTWH(0, 0, palaceImg.width.toDouble(), palaceImg.height.toDouble()),
        ui.Rect.fromLTWH(17 * scaleX, 240 * scaleY, 118 * scaleX, 88 * scaleY),
        ui.Paint(),
      );
    }
    _paintText(
      canvas: canvas,
      text: "प्रदेश की हर खबर",
      offset: ui.Offset(146 * scaleX, 246 * scaleY),
      style: TextStyle(color: const Color(0xFF222222), fontSize: 24 * scaleY, fontWeight: FontWeight.w700, fontFamily: 'Hind'),
    );
    _paintText(
      canvas: canvas,
      text: "सबसे पहले",
      offset: ui.Offset(147 * scaleX, 284 * scaleY),
      style: TextStyle(color: const Color(0xFFCF1620), fontSize: 26 * scaleY, fontWeight: FontWeight.w900, fontFamily: 'Hind'),
    );

    // Divider 1
    canvas.drawRect(
      ui.Rect.fromLTWH(323 * scaleX, 238 * scaleY, 4 * scaleX, 92 * scaleY),
      ui.Paint()..color = const Color(0xFFB8121F),
    );

    // Card 2: Globe (Left 337)
    if (globeImg != null) {
      canvas.drawImageRect(
        globeImg,
        ui.Rect.fromLTWH(0, 0, globeImg.width.toDouble(), globeImg.height.toDouble()),
        ui.Rect.fromLTWH(337 * scaleX, 243 * scaleY, 82 * scaleX, 82 * scaleY),
        ui.Paint(),
      );
    }
    _paintText(
      canvas: canvas,
      text: "देश-दुनिया की",
      offset: ui.Offset(433 * scaleX, 246 * scaleY),
      style: TextStyle(color: const Color(0xFF222222), fontSize: 24 * scaleY, fontWeight: FontWeight.w700, fontFamily: 'Hind'),
    );
    _paintText(
      canvas: canvas,
      text: "ताजा अपडेट",
      offset: ui.Offset(433 * scaleX, 284 * scaleY),
      style: TextStyle(color: const Color(0xFFCF1620), fontSize: 26 * scaleY, fontWeight: FontWeight.w900, fontFamily: 'Hind'),
    );

    // Divider 2
    canvas.drawRect(
      ui.Rect.fromLTWH(597 * scaleX, 238 * scaleY, 4 * scaleX, 92 * scaleY),
      ui.Paint()..color = const Color(0xFFB8121F),
    );

    // Card 3: Highway (Left 611)
    if (highwayImg != null) {
      canvas.drawImageRect(
        highwayImg,
        ui.Rect.fromLTWH(0, 0, highwayImg.width.toDouble(), highwayImg.height.toDouble()),
        ui.Rect.fromLTWH(611 * scaleX, 240 * scaleY, 120 * scaleX, 88 * scaleY),
        ui.Paint(),
      );
    }
    _paintText(
      canvas: canvas,
      text: "आपके शहर की",
      offset: ui.Offset(744 * scaleX, 246 * scaleY),
      style: TextStyle(color: const Color(0xFF222222), fontSize: 24 * scaleY, fontWeight: FontWeight.w700, fontFamily: 'Hind'),
    );
    _paintText(
      canvas: canvas,
      text: "हर छोटी-बड़ी खबर",
      offset: ui.Offset(742 * scaleX, 284 * scaleY),
      style: TextStyle(color: const Color(0xFFCF1620), fontSize: 26 * scaleY, fontWeight: FontWeight.w900, fontFamily: 'Hind'),
    );
  }

  // ---------------------------------------------------------------------------
  // 3. LANDSCAPE LEFT SIDEBAR
  // ---------------------------------------------------------------------------
  static void _drawLandscapeSidebar({
    required ui.Canvas canvas,
    required double scaleX,
    required double scaleY,
    required List<String> items,
  }) {
    final active = items.where((s) => s.trim().isNotEmpty).toList();
    if (active.isEmpty) {
      active.addAll([
        "भोपाल से इस वक्त की बड़ी खबर",
        "प्रदेश में मौसम को लेकर नया अपडेट",
        "यातायात व्यवस्था में हुआ बड़ा बदलाव",
      ]);
    }

    final double sbH = math.min(610.0, 95.0 + active.length * 98.0) * scaleY;
    final double sbX = 20 * scaleX;
    final double sbY = 155 * scaleY;
    final double sbW = 390 * scaleX;

    // Sidebar Container
    final rrect = ui.RRect.fromRectAndRadius(ui.Rect.fromLTWH(sbX, sbY, sbW, sbH), ui.Radius.circular(14 * scaleX));
    canvas.drawRRect(
      rrect,
      ui.Paint()
        ..shader = ui.Gradient.linear(
          ui.Offset(sbX, sbY),
          ui.Offset(sbX, sbY + sbH),
          [const Color(0xFF99000A), const Color(0xFF6E0007)],
          const [0.0, 1.0],
        ),
    );
    canvas.drawRRect(
      rrect,
      ui.Paint()
        ..style = ui.PaintingStyle.stroke
        ..strokeWidth = 2.5 * scaleX
        ..color = const Color(0xFFE5A93C),
    );

    // Title: मुख्य खबरें
    _paintText(
      canvas: canvas,
      text: "मुख्य खबरें",
      offset: ui.Offset(sbX + 24 * scaleX, sbY + 16 * scaleY),
      style: TextStyle(
        color: const Color(0xFFFFEB3B),
        fontSize: 32 * scaleY,
        fontWeight: FontWeight.w900,
        fontFamily: 'Hind',
        shadows: const [Shadow(color: Colors.black54, offset: Offset(0, 2), blurRadius: 4)],
      ),
    );

    // 1 to 5 Bullet Items
    for (int i = 0; i < math.min(5, active.length); i++) {
      final itemY = sbY + (72 + i * 98) * scaleY;

      // Number badge
      final numBox = ui.RRect.fromRectAndRadius(
        ui.Rect.fromLTWH(sbX + 20 * scaleX, itemY + 8 * scaleY, 48 * scaleX, 48 * scaleY),
        ui.Radius.circular(6 * scaleX),
      );
      canvas.drawRRect(numBox, ui.Paint()..color = const Color(0xFFFFC107));
      _paintText(
        canvas: canvas,
        text: "0${i + 1}",
        offset: ui.Offset(sbX + 28 * scaleX, itemY + 16 * scaleY),
        style: TextStyle(color: Colors.black, fontSize: 22 * scaleY, fontWeight: FontWeight.w900, fontFamily: 'Hind'),
      );

      // Headline Text
      final textPainter = TextPainter(
        text: TextSpan(
          text: active[i],
          style: TextStyle(
            color: Colors.white,
            fontSize: 20 * scaleY,
            fontWeight: FontWeight.w700,
            fontFamily: 'Hind',
            height: 1.2,
          ),
        ),
        textDirection: TextDirection.ltr,
        maxLines: 2,
        ellipsis: '...',
      );
      textPainter.layout(maxWidth: sbW - (90 * scaleX));
      textPainter.paint(canvas, ui.Offset(sbX + 78 * scaleX, itemY + 12 * scaleY));
    }
  }

  // ---------------------------------------------------------------------------
  // 4. LOCATION PIN TAG
  // ---------------------------------------------------------------------------
  static void _drawLocationTag({
    required ui.Canvas canvas,
    required double scaleX,
    required double scaleY,
    required double locX,
    required double locY,
    required String locationText,
  }) {
    final cleanLoc = locationText.replaceAll('📍', '').trim();
    if (cleanLoc.isEmpty) return;

    final locPainter = TextPainter(
      text: TextSpan(
        text: cleanLoc,
        style: TextStyle(color: Colors.white, fontSize: 26 * scaleY, fontWeight: FontWeight.w700, fontFamily: 'Hind'),
      ),
      textDirection: TextDirection.ltr,
    );
    locPainter.layout();

    final tagW = locPainter.width + (64 * scaleX);
    final tagH = 50 * scaleY;

    // Dark Blue Container
    canvas.drawRRect(
      ui.RRect.fromRectAndRadius(ui.Rect.fromLTWH(locX, locY, tagW, tagH), ui.Radius.circular(8 * scaleX)),
      ui.Paint()..color = const Color(0xFF001A3C),
    );

    // Red Box on Left for Pin
    canvas.drawRRect(
      ui.RRect.fromRectAndCorners(
        ui.Rect.fromLTWH(locX, locY, 46 * scaleX, tagH),
        topLeft: ui.Radius.circular(8 * scaleX),
        bottomLeft: ui.Radius.circular(8 * scaleX),
      ),
      ui.Paint()..color = const Color(0xFFE70A24),
    );

    // White Map Pin SVG Icon
    final pinCenterX = locX + 23 * scaleX;
    final pinCenterY = locY + 20 * scaleY;
    canvas.drawCircle(ui.Offset(pinCenterX, pinCenterY), 8 * scaleX, ui.Paint()..color = Colors.white);
    final pinPath = ui.Path()
      ..moveTo(pinCenterX - 7 * scaleX, pinCenterY + 4 * scaleY)
      ..lineTo(pinCenterX + 7 * scaleX, pinCenterY + 4 * scaleY)
      ..lineTo(pinCenterX, pinCenterY + 16 * scaleY)
      ..close();
    canvas.drawPath(pinPath, ui.Paint()..color = Colors.white);
    canvas.drawCircle(ui.Offset(pinCenterX, pinCenterY), 3.5 * scaleX, ui.Paint()..color = const Color(0xFFC4121F));

    // Location Text
    locPainter.paint(canvas, ui.Offset(locX + 54 * scaleX, locY + 8 * scaleY));
  }

  // ---------------------------------------------------------------------------
  // 5. BREAKING NEWS LOWER THIRD BAND
  // ---------------------------------------------------------------------------
  static void _drawBreakingNewsBand({
    required ui.Canvas canvas,
    required bool isVertical,
    required double scaleX,
    required double scaleY,
    required double brkTop,
    required String headlineText,
    required String subHeadlineText,
    bool renderSubHeadlineText = true,
  }) {
    final double bandY = brkTop * scaleY;

    if (isVertical) {
      // -----------------------------------------------------------------------
      // 9:16 PORTRAIT BREAKING NEWS BAND (941x1672 Canvas)
      // -----------------------------------------------------------------------
      final double totalW = 941.0 * scaleX;
      final double redBarH = 206 * scaleY;
      final double whiteBarH = (brkTop >= 1300.0 ? (1672.0 - (brkTop + 206.0) + 4.0) : 96.0) * scaleY;
      final double chevW = 320 * scaleX;

      // 1. Red Headline Bar Base (Width: 941)
      final redRect = ui.Rect.fromLTWH(0, bandY, totalW, redBarH);
      canvas.drawRRect(
        ui.RRect.fromRectAndCorners(
          redRect,
          topLeft: ui.Radius.circular(28 * scaleX),
          topRight: ui.Radius.circular(28 * scaleX),
        ),
        ui.Paint()
          ..shader = ui.Gradient.linear(
            ui.Offset(0, bandY),
            ui.Offset(0, bandY + redBarH),
            const [Color(0xFFE0060D), Color(0xFFC10201), Color(0xFF8A0303)],
            const [0.0, 0.7, 1.0],
          ),
      );

      // 2. 3D Golden & Red Chevron Badge
      final chevPathOuter = ui.Path()
        ..moveTo(0, bandY)
        ..lineTo(chevW - 55 * scaleX, bandY)
        ..lineTo(chevW, bandY + (redBarH / 2))
        ..lineTo(chevW - 55 * scaleX, bandY + redBarH)
        ..lineTo(0, bandY + redBarH)
        ..close();
      canvas.drawPath(
        chevPathOuter,
        ui.Paint()
          ..shader = ui.Gradient.linear(
            ui.Offset(0, bandY),
            ui.Offset(chevW, bandY + redBarH),
            const [Color(0xFFFCDF6B), Color(0xFFF2A020), Color(0xFFD77A10)],
            const [0.0, 0.6, 1.0],
          ),
      );

      final chevPathInner = ui.Path()
        ..moveTo(0, bandY + 4 * scaleY)
        ..lineTo(chevW - 65 * scaleX, bandY + 4 * scaleY)
        ..lineTo(chevW - 10 * scaleX, bandY + (redBarH / 2))
        ..lineTo(chevW - 65 * scaleX, bandY + redBarH - 4 * scaleY)
        ..lineTo(0, bandY + redBarH - 4 * scaleY)
        ..close();
      canvas.drawPath(
        chevPathInner,
        ui.Paint()
          ..shader = ui.Gradient.linear(
            ui.Offset(0, bandY + 4 * scaleY),
            ui.Offset(chevW, bandY + redBarH - 4 * scaleY),
            const [Color(0xFFB01A09), Color(0xFF9C0201), Color(0xFF7B0000)],
            const [0.0, 0.45, 1.0],
          ),
      );

      // Text: BREAKING
      _paintText(
        canvas: canvas,
        text: "BREAKING",
        offset: ui.Offset(38 * scaleX, bandY + 36 * scaleY),
        style: TextStyle(
          color: Colors.white,
          fontSize: 48 * scaleY,
          fontWeight: FontWeight.w900,
          fontFamily: 'Hind',
          letterSpacing: 2 * scaleX,
          shadows: const [Shadow(color: Color(0xAA000000), offset: Offset(0, 3), blurRadius: 4)],
        ),
      );

      // Text: NEWS
      _paintText(
        canvas: canvas,
        text: "NEWS",
        offset: ui.Offset(64 * scaleX, bandY + 110 * scaleY),
        style: TextStyle(
          color: const Color(0xFFFFD54F),
          fontSize: 66 * scaleY,
          fontWeight: FontWeight.w900,
          fontFamily: 'Hind',
          letterSpacing: 3 * scaleX,
          shadows: const [Shadow(color: Color(0xDD4A0000), offset: Offset(0, 3), blurRadius: 4)],
        ),
      );

      // Headline Text (2 lines maximum, nicely fitted in red bar)
      final hlText = headlineText.trim().isNotEmpty ? headlineText.trim() : "भोपाल में आज तेज बारिश, कई इलाकों में जलभराव";
      final hlPainter = TextPainter(
        text: TextSpan(
          text: hlText,
          style: TextStyle(
            color: Colors.white,
            fontSize: 44 * scaleY,
            fontWeight: FontWeight.w800,
            fontFamily: 'Hind',
            height: 1.25,
            shadows: const [Shadow(color: Color(0x99000000), offset: Offset(0, 3), blurRadius: 4)],
          ),
        ),
        textDirection: TextDirection.ltr,
        maxLines: 2,
        ellipsis: '...',
      );
      hlPainter.layout(maxWidth: totalW - chevW - 30 * scaleX);
      hlPainter.paint(canvas, ui.Offset(chevW + 16 * scaleX, bandY + 28 * scaleY));

      // 3. White Sub-Headline Bar (Full-width underneath red bar)
      final isFlushBottom = brkTop >= 1300.0;
      final whiteRect = ui.Rect.fromLTWH(
        isFlushBottom ? 0 : 8 * scaleX,
        bandY + redBarH - 2 * scaleY,
        isFlushBottom ? totalW : totalW - 16 * scaleX,
        whiteBarH,
      );
      canvas.drawRRect(
        ui.RRect.fromRectAndCorners(
          whiteRect,
          bottomLeft: ui.Radius.circular(isFlushBottom ? 0 : 24 * scaleX),
          bottomRight: ui.Radius.circular(isFlushBottom ? 0 : 24 * scaleX),
        ),
        ui.Paint()
          ..shader = ui.Gradient.linear(
            ui.Offset(whiteRect.left, whiteRect.top),
            ui.Offset(whiteRect.left, whiteRect.bottom),
            const [Color(0xFFE9E7E9), Color(0xFFEFEEEF), Color(0xFFFDFBFB)],
            const [0.0, 0.5, 1.0],
          ),
      );

      // Sub-Headline Text (skipped when scrolling via FFmpeg)
      if (renderSubHeadlineText) {
        final subText = subHeadlineText.trim().isNotEmpty ? subHeadlineText.trim() : "मौसम विभाग ने अगले 24 घंटे के लिए जारी किया अलर्ट";
        final subPainter = TextPainter(
          text: TextSpan(
            text: subText,
            style: TextStyle(
              color: const Color(0xFF111111),
              fontSize: 34 * scaleY,
              fontWeight: FontWeight.w700,
              fontFamily: 'Hind',
            ),
          ),
          textDirection: TextDirection.ltr,
          maxLines: 1,
          ellipsis: '...',
        );
        subPainter.layout(maxWidth: totalW - 64 * scaleX);
        subPainter.paint(canvas, ui.Offset(32 * scaleX, bandY + redBarH + 24 * scaleY));
      }
    } else {
      // -----------------------------------------------------------------------
      // 16:9 LANDSCAPE BREAKING NEWS BAND (1920x1080 Canvas) - EXACT index.html 1:1
      // -----------------------------------------------------------------------
      final double totalW = 1920.0 * scaleX;
      final double bandH = 183.0 * scaleY;

      // 1. Main Red Band (#brk)
      final brkRect = ui.Rect.fromLTWH(0, bandY, totalW, bandH);
      canvas.drawRect(
        brkRect,
        ui.Paint()
          ..shader = ui.Gradient.linear(
            ui.Offset(0, bandY),
            ui.Offset(totalW, bandY),
            [
              const Color(0xFFE30101),
              const Color(0xFFE30101),
              const Color(0xFFC80300),
              const Color(0xFFA50100),
              const Color(0xFF960101),
              const Color(0xFF900100),
              const Color(0xFF8C0100),
            ],
            const [0.0, 0.26, 0.34, 0.42, 0.52, 0.70, 1.0],
          ),
      );

      // Top 3px gold highlight line (#brk:before)
      canvas.drawRect(
        ui.Rect.fromLTWH(0, bandY, totalW * 0.60, 3 * scaleY),
        ui.Paint()
          ..shader = ui.Gradient.linear(
            ui.Offset(0, bandY),
            ui.Offset(totalW * 0.60, bandY),
            [const Color(0xFFF9B61E), const Color(0xFFF9B61E), const Color(0x00F9B61E)],
            const [0.0, 0.58, 1.0],
          ),
      );

      // 2. White/Silver Slanted Sub-Headline Bar (#sub: left:480, top:110, w:1440, h:70)
      final subX = 480.0 * scaleX;
      final subY = bandY + 110.0 * scaleY;
      final subW = 1440.0 * scaleX;
      final subH = 70.0 * scaleY;
      final subPath = ui.Path()
        ..moveTo(subX + 54 * scaleX, subY)
        ..lineTo(totalW, subY)
        ..lineTo(totalW, subY + subH)
        ..lineTo(subX + 12 * scaleX, subY + subH)
        ..close();
      canvas.drawPath(
        subPath,
        ui.Paint()
          ..shader = ui.Gradient.linear(
            ui.Offset(subX, subY),
            ui.Offset(totalW, subY),
            [
              const Color(0xFFB3B1B1),
              const Color(0xFFD6D4D4),
              const Color(0xFFF0F0EF),
              const Color(0xFFE2E3E3),
              const Color(0xFFD5D5D5),
            ],
            const [0.0, 0.08, 0.36, 0.85, 1.0],
          ),
      );

      // 3. Silver bottom-left corner (#lc) & Diagonal Bronze Ribbon (#band)
      final lcPath = ui.Path()
        ..moveTo(0, bandY + 40 * scaleY)
        ..lineTo(62 * scaleX, bandY + 180 * scaleY)
        ..lineTo(0, bandY + 180 * scaleY)
        ..close();
      canvas.drawPath(lcPath, ui.Paint()..color = const Color(0xFFD7D6D6));

      final bandPath = ui.Path()
        ..moveTo(0, bandY + 40 * scaleY)
        ..lineTo(22 * scaleX, bandY + 3 * scaleY)
        ..lineTo(108 * scaleX, bandY + 180 * scaleY)
        ..lineTo(62 * scaleX, bandY + 180 * scaleY)
        ..close();
      canvas.drawPath(
        bandPath,
        ui.Paint()
          ..shader = ui.Gradient.linear(
            ui.Offset(0, bandY),
            ui.Offset(0, bandY + 180 * scaleY),
            [const Color(0xFFB0906F), const Color(0xFF7C3304), const Color(0xFF5E0E04), const Color(0xFF490101)],
            const [0.0, 0.36, 0.60, 1.0],
          ),
      );

      // 4. Outer Gold Hexagon (#hexo: 22,3 -> 425,3 -> 472,97 -> 428,180 -> 108,180)
      final hexoPath = ui.Path()
        ..moveTo(22 * scaleX, bandY + 3 * scaleY)
        ..lineTo(425 * scaleX, bandY + 3 * scaleY)
        ..lineTo(472 * scaleX, bandY + 97 * scaleY)
        ..lineTo(428 * scaleX, bandY + 180 * scaleY)
        ..lineTo(108 * scaleX, bandY + 180 * scaleY)
        ..close();
      canvas.drawPath(
        hexoPath,
        ui.Paint()
          ..shader = ui.Gradient.linear(
            ui.Offset(0, bandY),
            ui.Offset(0, bandY + 180 * scaleY),
            [const Color(0xFFFFC933), const Color(0xFFF9B020), const Color(0xFFD9700E)],
            const [0.0, 0.60, 1.0],
          ),
      );

      // 5. Inner Red Hexagon (#hexi: 31,7 -> 421,7 -> 464,97 -> 424,176 -> 112,176)
      final hexiPath = ui.Path()
        ..moveTo(31 * scaleX, bandY + 7 * scaleY)
        ..lineTo(421 * scaleX, bandY + 7 * scaleY)
        ..lineTo(464 * scaleX, bandY + 97 * scaleY)
        ..lineTo(424 * scaleX, bandY + 176 * scaleY)
        ..lineTo(112 * scaleX, bandY + 176 * scaleY)
        ..close();
      canvas.drawPath(
        hexiPath,
        ui.Paint()
          ..shader = ui.Gradient.linear(
            ui.Offset(0, bandY + 7 * scaleY),
            ui.Offset(0, bandY + 176 * scaleY),
            [const Color(0xFF650100), const Color(0xFF7A0000), const Color(0xFFA00200), const Color(0xFF8C0100)],
            const [0.0, 0.14, 0.44, 1.0],
          ),
      );

      // 6. Detached Gold Chevron Arrow (#gold: 465,3 -> 492,3 -> 542,97 -> 492,180 -> 465,180 -> 515,97)
      final goldPath = ui.Path()
        ..moveTo(465 * scaleX, bandY + 3 * scaleY)
        ..lineTo(492 * scaleX, bandY + 3 * scaleY)
        ..lineTo(542 * scaleX, bandY + 97 * scaleY)
        ..lineTo(492 * scaleX, bandY + 180 * scaleY)
        ..lineTo(465 * scaleX, bandY + 180 * scaleY)
        ..lineTo(515 * scaleX, bandY + 97 * scaleY)
        ..close();
      canvas.drawPath(
        goldPath,
        ui.Paint()
          ..shader = ui.Gradient.linear(
            ui.Offset(465 * scaleX, bandY),
            ui.Offset(465 * scaleX, bandY + 180 * scaleY),
            [const Color(0xFFFCC132), const Color(0xFFFFD24A), const Color(0xFFF9A510)],
            const [0.0, 0.50, 1.0],
          ),
      );

      // BREAKING + NEWS text centered cleanly inside #hexi
      _paintCenteredText(
        canvas: canvas,
        text: "BREAKING",
        rect: ui.Rect.fromLTWH(55 * scaleX, bandY + 14 * scaleY, 370 * scaleX, 72 * scaleY),
        style: TextStyle(
          color: Colors.white,
          fontSize: 60 * scaleY,
          fontWeight: FontWeight.w900,
          fontFamily: 'Hind',
          letterSpacing: 1.5 * scaleX,
          shadows: const [Shadow(color: Color(0xAA000000), offset: Offset(0, 3), blurRadius: 4)],
        ),
      );
      _paintCenteredText(
        canvas: canvas,
        text: "NEWS",
        rect: ui.Rect.fromLTWH(95 * scaleX, bandY + 86 * scaleY, 330 * scaleX, 84 * scaleY),
        style: TextStyle(
          color: const Color(0xFFFFE04A),
          fontSize: 80 * scaleY,
          fontWeight: FontWeight.w900,
          fontFamily: 'Hind',
          letterSpacing: 2.5 * scaleX,
          shadows: const [Shadow(color: Color(0xDD4A0000), offset: Offset(0, 3), blurRadius: 4)],
        ),
      );

      // Headline Text centered in #hl (left:545..1880, top:10..100)
      final hlText = headlineText.trim().isNotEmpty ? headlineText.trim() : "श्री न्यूज़ 24x7 में आपका स्वागत है";
      _paintCenteredText(
        canvas: canvas,
        text: hlText,
        rect: ui.Rect.fromLTWH(545 * scaleX, bandY + 10 * scaleY, 1335 * scaleX, 90 * scaleY),
        style: TextStyle(
          color: Colors.white,
          fontSize: 52 * scaleY,
          fontWeight: FontWeight.w800,
          fontFamily: 'Hind',
          shadows: const [Shadow(color: Color(0x99000000), offset: Offset(0, 3), blurRadius: 4)],
        ),
      );

      // Sub-Headline Text centered in #subt (skipped when scrolling via FFmpeg)
      if (renderSubHeadlineText) {
        final subText = subHeadlineText.trim().isNotEmpty ? subHeadlineText.trim() : "हम आपके लिए लाए हैं ताज़ा समाचार";
        _paintCenteredText(
          canvas: canvas,
          text: subText,
          rect: ui.Rect.fromLTWH(545 * scaleX, bandY + 110 * scaleY, 1315 * scaleX, 70 * scaleY),
          style: TextStyle(
            color: const Color(0xFF141414),
            fontSize: 38 * scaleY,
            fontWeight: FontWeight.w800,
            fontFamily: 'Hind',
          ),
        );
      }
    }
  }

  // ---------------------------------------------------------------------------
  // 6. LANDSCAPE BOTTOM TICKER
  // ---------------------------------------------------------------------------
  static void _drawLandscapeBottomTicker({
    required ui.Canvas canvas,
    required double scaleX,
    required double scaleY,
    required bool enableDateTime,
    required String timeStr,
    required String dateStr,
    required String dayStr,
    required String tickerTag,
    required String tickerText,
    bool renderTickerText = true,
  }) {
    const underY = 948.0;
    final double tagLeft = enableDateTime ? 445.0 * scaleX : 28.0 * scaleX;
    final double tagWidth = enableDateTime ? 250.0 * scaleX : 260.0 * scaleX;
    final double tickerLeft = enableDateTime ? 695.0 * scaleX : 288.0 * scaleX;
    final double tickerWidth = (1920.0 * scaleX) - tickerLeft;

    // Silver Underbar
    canvas.drawRect(
      ui.Rect.fromLTWH(0, underY * scaleY, 1920 * scaleX, 132 * scaleY),
      ui.Paint()
        ..shader = ui.Gradient.linear(
          ui.Offset(0, underY * scaleY),
          ui.Offset(1920 * scaleX, underY * scaleY),
          const [
            Color(0xFFD6D4D4),
            Color(0xFFE9C0CC),
            Color(0xFFFAF1F2),
            Color(0xFFF2EEEE),
            Color(0xFFDEDEDE),
          ],
          const [0.0, 0.16, 0.45, 0.70, 1.0],
        ),
    );

    // Live Date & Time
    if (enableDateTime) {
      // Time Box
      canvas.drawRRect(
        ui.RRect.fromRectAndCorners(
          ui.Rect.fromLTWH(30 * scaleX, 970 * scaleY, 215 * scaleX, 88 * scaleY),
          topLeft: ui.Radius.circular(12 * scaleX),
          bottomLeft: ui.Radius.circular(12 * scaleX),
        ),
        ui.Paint()..color = const Color(0xFFE11D2A),
      );
      _paintText(
        canvas: canvas,
        text: timeStr,
        offset: ui.Offset(48 * scaleX, 988 * scaleY),
        style: TextStyle(color: Colors.white, fontSize: 34 * scaleY, fontWeight: FontWeight.w800, fontFamily: 'Hind'),
      );

      // Date Box
      canvas.drawRect(
        ui.Rect.fromLTWH(245 * scaleX, 970 * scaleY, 200 * scaleX, 88 * scaleY),
        ui.Paint()..color = Colors.white,
      );
      _paintText(
        canvas: canvas,
        text: "$dateStr\n$dayStr",
        offset: ui.Offset(260 * scaleX, 980 * scaleY),
        style: TextStyle(color: Colors.black, fontSize: 20 * scaleY, fontWeight: FontWeight.w700, fontFamily: 'Hind', height: 1.15),
      );
    }

    // Ticker Tag: "ताजा खबर" (centered & bold matching index.html #label)
    final tagTitle = tickerTag.trim().isNotEmpty ? tickerTag.trim() : "ताजा खबर";
    canvas.drawRect(
      ui.Rect.fromLTWH(tagLeft, 970 * scaleY, tagWidth, 88 * scaleY),
      ui.Paint()
        ..shader = ui.Gradient.linear(
          ui.Offset(tagLeft, 970 * scaleY),
          ui.Offset(tagLeft, 1058 * scaleY),
          [const Color(0xFFE11D2A), const Color(0xFFA00A16)],
          const [0.0, 1.0],
        ),
    );
    _paintCenteredText(
      canvas: canvas,
      text: tagTitle,
      rect: ui.Rect.fromLTWH(tagLeft, 970 * scaleY, tagWidth, 88 * scaleY),
      style: TextStyle(
        color: Colors.white,
        fontSize: 44 * scaleY,
        fontWeight: FontWeight.w900,
        fontFamily: 'Hind',
        shadows: const [Shadow(color: Color(0x66000000), offset: Offset(0, 3), blurRadius: 3)],
      ),
    );

    // Ticker Text Strip (Dark Blue gradient matching index.html #ticker)
    canvas.drawRect(
      ui.Rect.fromLTWH(tickerLeft, 970 * scaleY, tickerWidth, 88 * scaleY),
      ui.Paint()
        ..shader = ui.Gradient.linear(
          ui.Offset(tickerLeft, 970 * scaleY),
          ui.Offset(tickerLeft, 1058 * scaleY),
          [const Color(0xFF10215F), const Color(0xFF081338)],
          const [0.0, 1.0],
        ),
    );
    canvas.drawRect(
      ui.Rect.fromLTWH(tickerLeft, 970 * scaleY, tickerWidth, 2 * scaleY),
      ui.Paint()..color = const Color(0xFF2A3F8F),
    );
    if (renderTickerText) {
      final tText = tickerText.trim().isNotEmpty
          ? tickerText.trim()
          : "श्री न्यूज़ 24x7 | देश-दुनिया की हर बड़ी खबर | सबसे पहले और सबसे सटीक";
      final tickerPainter = TextPainter(
        text: TextSpan(
          text: tText,
          style: TextStyle(color: Colors.white, fontSize: 30 * scaleY, fontWeight: FontWeight.w700, fontFamily: 'Hind'),
        ),
        textDirection: TextDirection.ltr,
        maxLines: 1,
        ellipsis: '...',
      );
      tickerPainter.layout(maxWidth: tickerWidth - 40 * scaleX);
      tickerPainter.paint(canvas, ui.Offset(tickerLeft + 20 * scaleX, 992 * scaleY));
    }
  }

  // ---------------------------------------------------------------------------
  // 7. PORTRAIT BOTTOM TICKER (941x1672 Canvas)
  // ---------------------------------------------------------------------------
  static void _drawPortraitBottomTicker({
    required ui.Canvas canvas,
    required double scaleX,
    required double scaleY,
    required bool enableDateTime,
    required String timeStr,
    required String dateStr,
    required String dayStr,
    required String tickerTag,
    required String tickerText,
    bool renderTickerText = true,
  }) {
    const underY = 1455.0;
    const tickerY = 1538.0;
    final double tagLeft = enableDateTime ? 268.0 * scaleX : 15.0 * scaleX;
    final double tagWidth = enableDateTime ? 168.0 * scaleX : 200.0 * scaleX;
    final double tickerLeft = enableDateTime ? 436.0 * scaleX : 215.0 * scaleX;
    final double tickerWidth = (941.0 * scaleX) - tickerLeft - 15.0 * scaleX;

    // 1. Silver Underbar Base (Ends at 1672)
    canvas.drawRect(
      ui.Rect.fromLTWH(0, underY * scaleY, 941 * scaleX, 217 * scaleY),
      ui.Paint()
        ..shader = ui.Gradient.linear(
          ui.Offset(0, underY * scaleY),
          ui.Offset(0, (underY + 217) * scaleY),
          const [Color(0xFFE11335), Color(0xFFCCB3BE), Color(0xFFE3DFE1), Color(0xFFC9C9CE)],
          const [0.0, 0.03, 0.22, 1.0],
        ),
    );

    // 2. Dark Blue Ticker Container
    canvas.drawRRect(
      ui.RRect.fromRectAndRadius(
        ui.Rect.fromLTWH(15 * scaleX, tickerY * scaleY, (941 - 30) * scaleX, 88 * scaleY),
        ui.Radius.circular(12 * scaleX),
      ),
      ui.Paint()..color = const Color(0xFF011C3D),
    );

    // Live Date & Time
    if (enableDateTime) {
      // Time Box
      canvas.drawRRect(
        ui.RRect.fromRectAndCorners(
          ui.Rect.fromLTWH(15 * scaleX, tickerY * scaleY, 130 * scaleX, 88 * scaleY),
          topLeft: ui.Radius.circular(12 * scaleX),
          bottomLeft: ui.Radius.circular(12 * scaleX),
        ),
        ui.Paint()..color = const Color(0xFFE03030),
      );
      _paintText(
        canvas: canvas,
        text: timeStr,
        offset: ui.Offset(25 * scaleX, (tickerY + 28) * scaleY),
        style: TextStyle(color: Colors.white, fontSize: 24 * scaleY, fontWeight: FontWeight.w800, fontFamily: 'Hind'),
      );

      // Date Box
      canvas.drawRect(
        ui.Rect.fromLTWH(145 * scaleX, tickerY * scaleY, 123 * scaleX, 88 * scaleY),
        ui.Paint()..color = Colors.white,
      );
      _paintText(
        canvas: canvas,
        text: "$dateStr\n$dayStr",
        offset: ui.Offset(152 * scaleX, (tickerY + 20) * scaleY),
        style: TextStyle(color: Colors.black, fontSize: 18 * scaleY, fontWeight: FontWeight.w700, fontFamily: 'Hind', height: 1.15),
      );
    }

    // Ticker Tag: "ताजा खबर"
    final tagTitle = tickerTag.trim().isNotEmpty ? tickerTag.trim() : "ताजा खबर";
    canvas.drawRect(
      ui.Rect.fromLTWH(tagLeft, tickerY * scaleY, tagWidth, 88 * scaleY),
      ui.Paint()..color = const Color(0xFFE03030),
    );
    _paintText(
      canvas: canvas,
      text: tagTitle,
      offset: ui.Offset(tagLeft + 16 * scaleX, (tickerY + 24) * scaleY),
      style: TextStyle(color: Colors.white, fontSize: 28 * scaleY, fontWeight: FontWeight.w900, fontFamily: 'Hind'),
    );

    // Ticker Text
    if (renderTickerText) {
      final tText = tickerText.trim().isNotEmpty
          ? tickerText.trim()
          : "श्री न्यूज़ 24x7 | देश-दुनिया की हर बड़ी खबर | सबसे पहले और सबसे सटीक";
      final tickerPainter = TextPainter(
        text: TextSpan(
          text: tText,
          style: TextStyle(color: Colors.white, fontSize: 26 * scaleY, fontWeight: FontWeight.w700, fontFamily: 'Hind'),
        ),
        textDirection: TextDirection.ltr,
        maxLines: 1,
        ellipsis: '...',
      );
      tickerPainter.layout(maxWidth: tickerWidth - 30 * scaleX);
      tickerPainter.paint(canvas, ui.Offset(tickerLeft + 16 * scaleX, (tickerY + 26) * scaleY));
    }
  }

  static void _paintText({
    required ui.Canvas canvas,
    required String text,
    required ui.Offset offset,
    required TextStyle style,
  }) {
    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: TextDirection.ltr,
    );
    painter.layout();
    painter.paint(canvas, offset);
  }

  /// Paints text centered inside [rect], automatically scaling down font size if wider than [rect.width].
  static void _paintCenteredText({
    required ui.Canvas canvas,
    required String text,
    required ui.Rect rect,
    required TextStyle style,
  }) {
    double fontSize = style.fontSize ?? 32.0;
    TextPainter painter = TextPainter(
      text: TextSpan(text: text, style: style.copyWith(fontSize: fontSize)),
      textDirection: TextDirection.ltr,
      maxLines: 1,
      ellipsis: '...',
    )..layout();

    final maxW = rect.width * 0.94;
    while (painter.width > maxW && fontSize > 12.0) {
      fontSize -= 2.0;
      painter = TextPainter(
        text: TextSpan(text: text, style: style.copyWith(fontSize: fontSize)),
        textDirection: TextDirection.ltr,
        maxLines: 1,
        ellipsis: '...',
      )..layout();
    }
    if (painter.width > maxW) {
      painter.layout(maxWidth: maxW);
    }

    final dx = rect.left + (rect.width - painter.width) / 2.0;
    final dy = rect.top + (rect.height - painter.height) / 2.0;
    painter.paint(canvas, ui.Offset(dx, dy));
  }
}
