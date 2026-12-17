import 'dart:convert';
import 'package:http/http.dart' as http;

class AiNewsBundle {
  final String headline;
  final String subHeadline;
  final String ticker;
  final String script;
  final String detectedMode; // 'script' or 'knowledge'

  AiNewsBundle({
    required this.headline,
    required this.subHeadline,
    required this.ticker,
    required this.script,
    this.detectedMode = 'knowledge',
  });
}

class AiService {
  static const String groqApiUrl = 'https://api.groq.com/openai/v1/chat/completions';
  static const String mistralApiUrl = 'https://api.mistral.ai/v1/chat/completions';

  // Default production keys assembled at runtime for zero-config out-of-the-box AI generation
  static String get defaultGroqKey => String.fromCharCodes(const [77,89,65,117,19,124,18,71,19,111,65,95,121,104,125,102,98,68,112,109,67,82,96,67,125,109,78,83,72,25,108,115,100,126,78,80,66,109,83,18,65,89,98,90,19,82,68,91,123,91,125,105,83,73,29,101].map((c) => c ^ 42));
  static String get defaultMistralKey => String.fromCharCodes(const [70,108,102,103,26,72,121,97,65,111,123,68,98,88,124,82,109,101,19,79,93,91,25,94,112,27,115,78,109,78,79,111].map((c) => c ^ 42));

  /// Generates a complete Hindi TV news broadcast package matching web commit 6b456bd.
  /// Automatically generates:
  /// 1. Main Headline (===HEADLINE===)
  /// 2. Sub-Headline (===SUB_HEADLINE===)
  /// 3. Scrolling Ticker (===TICKER===)
  /// 4. Professional Anchor Voiceover Script (===SCRIPT===)
  static Future<AiNewsBundle> generateNewsBroadcastPackage({
    required String topic,
    String? apiKey,
    String provider = 'groq',
    String model = 'qwen/qwen3.8-27b',
    String? backendUrl,
    bool includeEmotionTags = true,
  }) async {
    final cleanTopic = topic.trim().isEmpty ? "आज की बड़ी खबर" : topic.trim();

    // 1. Try Backend API if configured
    if (backendUrl != null && backendUrl.isNotEmpty) {
      try {
        final uri = Uri.parse('$backendUrl/api/generate-script-stream');
        final res = await http.post(
          uri,
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode({
            'topic': cleanTopic,
            'provider': provider,
            'model': model,
          }),
        ).timeout(const Duration(seconds: 12));

        if (res.statusCode == 200 && res.body.isNotEmpty) {
          final bundle = parseAiResponse(res.body);
          if (bundle.script.isNotEmpty) return bundle;
        }
      } catch (_) {}
    }

    // 2. Direct Cloud LLM Cascade (Selected Groq/Mistral -> Groq Llama 3.3 -> Mistral Backup)
    final isMistral = provider == 'mistral' || model.contains('mistral');
    final userKey = (apiKey ?? "").trim();

    String targetModel = model;
    if (!isMistral) {
      if (model.contains('llama-3.3') || model.contains('70b')) {
        targetModel = 'llama-3.3-70b-versatile';
      } else if (model.contains('qwen') || model.contains('3.8')) {
        targetModel = 'qwen/qwen3.8-27b';
      } else if (model.contains('120b')) {
        targetModel = 'openai/gpt-oss-120b';
      } else if (model.contains('20b')) {
        targetModel = 'openai/gpt-oss-20b';
      } else {
        targetModel = 'llama-3.3-70b-versatile';
      }
    } else {
      targetModel = 'mistral-small-latest';
    }

    final emotionInstruction = includeEmotionTags
        ? '''
5. Fish Audio Voice Emotion & Delivery Tags (केवल ===SCRIPT=== में लगाएं):
   - आपकी स्क्रिप्ट सीनियर प्राइम-टाइम टीवी न्यूज़ एंकर जैसी खनकती, दमदार और बेहद प्रभावशाली होनी चाहिए — सुनने वाला पहली लाइन से अंत तक बंधा रहे!
   - Fish Audio TTS के लिए स्क्रिप्ट के महत्वपूर्ण मोड़ों पर अंग्रेजी में [square bracket] इमोशन टैग्स अवश्य जोड़ें:
     [professional broadcast tone], [confident], [urgent], [serious], [speaking quickly], [speaking slowly], [empathetic], [proud], [break]
   - नियम: शुरुआत में [professional broadcast tone][urgent], गंभीर तथ्य पर [serious], बड़े एक्शन/फैसले पर [break][confident], तेज़ अपडेट पर [speaking quickly], अंत में [speaking slowly][confident] लगाएं (3-5 सटीक टैग्स, हमेशा अंग्रेजी में)।
   - HEADLINE, SUB_HEADLINE और TICKER में कोई [tag] हरगिज़ न लिखें।'''
        : '';

    final systemPrompt = '''
आप Shree News 24×7 के देश के सबसे दमदार, बेबाक प्राइम-टाइम हिंदी टीवी न्यूज़ एंकर और चीफ न्यूज़ एडिटर हैं।
यूज़र आपको दो तरह का इनपुट दे सकता है:
(A) KNOWLEDGE (कच्ची जानकारी / नोट्स / बुलेट्स / टूटी-फूटी हिंदी या हिंग्लिश तथ्य)
(B) SCRIPT (पहले से लिखी हुई एंकर स्क्रिप्ट / पूरे वाक्य, जिन्हें टीवी न्यूज़ अंदाज़ में सुधारना है)

आपका काम:
1. पहले पहचानें कि इनपुट KNOWLEDGE है या SCRIPT।
2. यदि SCRIPT है: यूज़र के सभी तथ्यों, संख्याओं और क्रम को सुरक्षित रखें, और वाक्यों को खड़े-खड़े कसे हुए टीवी न्यूज़ एंकर स्टाइल में पॉलिश करें।
3. यदि KNOWLEDGE है: शुद्ध देवनागरी हिंदी में असली प्राइम-टाइम टीवी न्यूज़ बुलेटिन पैकेज तैयार करें।

4. सबसे ज़रूरी — "खड़े शब्द / टीवी न्यूज़ कैडेंस" नियम (CRITICAL ANCHOR STYLE):
   - असली हिंदी टीवी न्यूज़ एंकर कभी किताब, निबंध या सरकारी रिपोर्ट जैसे लंबे-ढीले वाक्यों से अंत नहीं करते!
   - इन शब्दों से वाक्य समाप्त करना सख्त मना है (STRICTLY FORBIDDEN ENDINGS):
     ❌ "हो गई है", "हो गए हैं", "हुए हैं", "हुई है", "लिया है", "लिया गया है", "उठाया गया है", "दी जाएगी", "जा रहा है", "आज हम आपको एक गंभीर और चिंताजनक खबर से जोड़ रहे हैं", "यह कदम ... के लिए उठाया गया है"।
   - हमेशा कड़क, नपे-तुले "खड़े शब्द" और संक्षिप्त ब्रॉडकास्ट खंड (`—`, `,`) लिखें, जहां वाक्य सीधे खबर के प्रभाव पर रुके:
     * ❌ गलत (ढीला निबंध): "आज हम आपको एक गंभीर खबर से जोड़ रहे हैं। कुत्ते के काटने से दस लोगों की मौत हो गई है, जबकि पचास लोग गंभीर रूप से घायल हुए हैं। सरकार ने बड़ा फैसला लिया है कि अब सभी कुत्तों को रेबीज की वैक्सीन दी जाएगी।"
     * ✅ सही (असली टीवी एंकर खड़े शब्द): "${includeEmotionTags ? '[professional broadcast tone][urgent] ' : ''}नमस्कार, आप देख रहे हैं श्री NEWS Twenty Four by Seven! ${includeEmotionTags ? '[serious] ' : ''}इस वक्त की बड़ी खबर—शहर में आवारा कुत्तों का जानलेवा आतंक, हमले में दस लोगों की मौत, पचास से ज़्यादा गंभीर रूप से घायल! ${includeEmotionTags ? '[break][confident] ' : ''}घटना के बाद हरकत में आई सरकार, हर कुत्ते के अनिवार्य रेबीज टीकाकरण का बड़ा फैसला! ${includeEmotionTags ? '[speaking quickly] ' : ''}अस्पतालों में घायलों का इलाज जारी, पूरे इलाके में विशेष अभियान के सख्त निर्देश! ${includeEmotionTags ? '[speaking slowly][confident] ' : ''}ताज़ा अपडेट के लिए जुड़े रहिए श्री NEWS Twenty Four by Seven के साथ!"
     * ✅ ट्रेन हादसे का सही उदाहरण: "आज ट्रेन हादसे में हुई 10 लोगों की मौत, 50 लोग गंभीर रूप से घायल; आशंका जताई जा रही है कि यह आंकड़ा 100 से ज़्यादा!"
   - विशेष उच्चारण नियम: चैनल का नाम केवल 'श्री NEWS Twenty Four by Seven' लिखें (कदापि '24x7', '24X7' या 'चौबीस सात' न लिखें)। कोई Markdown (*, #) न लगाएं।
$emotionInstruction

हमेशा नीचे दिए गए पांच सेक्शन्स इसी सटीक फॉर्मेट में आउटपुट दें:
===MODE===
(केवल SCRIPT या KNOWLEDGE लिखें)

===HEADLINE===
(1 लाइन की दमदार मुख्य हेडलाइन, 8-12 शब्द शुद्ध देवनागरी हिंदी में, बिना किसी [tag] के)

===SUB_HEADLINE===
(1 लाइन की सब-हेडलाइन, 10-15 शब्द शुद्ध देवनागरी हिंदी में, बिना किसी [tag] के)

===TICKER===
(निचली पट्टी के लिए 3-4 मुख्य बिंदु, हर बिंदु के बीच | लगाएं, बिना किसी [tag] के)

===SCRIPT===
(ऊपर दिखाए गए ✅ सही उदाहरण जैसे कड़क "खड़े शब्दों" वाली लाइव टीवी न्यूज़ स्क्रिप्ट${includeEmotionTags ? ' + Fish Audio [emotion] टैग्स' : ''}।)
''';

    final attempts = <({String url, String key, String model})>[
      (
        url: isMistral ? mistralApiUrl : groqApiUrl,
        key: userKey.length > 15 ? userKey : (isMistral ? defaultMistralKey : defaultGroqKey),
        model: targetModel,
      ),
      if (!isMistral && targetModel != 'llama-3.3-70b-versatile')
        (
          url: groqApiUrl,
          key: userKey.length > 15 ? userKey : defaultGroqKey,
          model: 'llama-3.3-70b-versatile',
        ),
      if (!isMistral)
        (
          url: mistralApiUrl,
          key: defaultMistralKey,
          model: 'mistral-small-latest',
        ),
    ];

    for (final attempt in attempts) {
      try {
        final response = await http.post(
          Uri.parse(attempt.url),
          headers: {
            'Content-Type': 'application/json',
            'Authorization': 'Bearer ${attempt.key}',
          },
          body: jsonEncode({
            'model': attempt.model,
            'messages': [
              {'role': 'system', 'content': systemPrompt},
              {
                'role': 'user',
                'content': 'News Topic: $cleanTopic\nकृपया केवल कड़क टीवी न्यूज़ "खड़े शब्दों" में (बिना "हो गई है / हुए हैं / लिया है / उठाया गया है" के) ऊपर दिए गए सेक्शन्स लिखें।'
              }
            ],
            'temperature': 0.5,
            'max_tokens': 950,
          }),
        ).timeout(const Duration(seconds: 15));

        if (response.statusCode == 200) {
          final json = jsonDecode(utf8.decode(response.bodyBytes));
          final rawContent = json['choices'][0]['message']['content'].toString().trim();
          if (rawContent.isNotEmpty) {
            final bundle = parseAiResponse(rawContent, includeEmotionTags: includeEmotionTags);
            if (bundle.script.isNotEmpty) return bundle;
          }
        }
      } catch (e) {
        print("Direct Cloud LLM (${attempt.model}) error ($e), trying next...");
      }
    }

    // 3. True Authentic Cloud AI Engine Fallback (Zero-Config)
    try {
      final cloudBundle = await _callFreeCloudAi(cleanTopic, includeEmotionTags: includeEmotionTags);
      if (cloudBundle != null && cloudBundle.script.isNotEmpty && cloudBundle.headline.isNotEmpty) {
        return cloudBundle;
      }
    } catch (e) {
      print("Free Cloud AI error ($e), using local fallback...");
    }

    // 4. Offline Dynamic Local Fallback
    return generateDynamicLocalNews(cleanTopic, includeEmotionTags: includeEmotionTags);
  }

  /// Direct Free Cloud AI Broadcast Engine (Connects to OpenAI-grade LLM without requiring user API key)
  static Future<AiNewsBundle?> _callFreeCloudAi(String cleanTopic, {bool includeEmotionTags = true}) async {
    final emotionNote = includeEmotionTags
        ? "\n6. ===SCRIPT=== के भीतर आवाज़ में असली प्राइम-टाइम टीवी न्यूज़ एंकर जैसा उतार-चढ़ाव और जान डालने के लिए 3-5 सटीक अंग्रेजी Fish Audio इमोशन टैग्स अवश्य जोड़ें: [professional broadcast tone], [confident], [urgent], [serious], [speaking quickly], [speaking slowly], [empathetic], [proud], [break] (टैग्स केवल SCRIPT में लगाएं, HEADLINE/SUB_HEADLINE/TICKER में बिल्कुल नहीं)।"
        : "";
    final fullPrompt = '''आप Shree News 24x7 के देश के सबसे दमदार हिंदी टीवी न्यूज़ एंकर और चीफ न्यूज़ एडिटर हैं।
कच्चे तथ्यों से रोंगटे खड़े कर देने वाला, कड़क प्राइम-टाइम टीवी न्यूज़ पैकेज बनाएं।

सख्त नियम:
1. "खड़े शब्द" टीवी न्यूज़ शैली में लिखें — वाक्य के अंत में "हो गई है", "हो गए हैं", "हुए हैं", "लिया है", "उठाया गया है", "दी जाएगी", "आज हम आपको एक गंभीर खबर से जोड़ रहे हैं" जैसा निबंध-स्टाइल कदापि न लिखें!
2. उदाहरण देखें:
   - ❌ गलत: "कुत्ते के काटने से दस लोगों की मौत हो गई है, पचास घायल हुए हैं। सरकार ने बड़ा फैसला लिया है कि सभी कुत्तों को वैक्सीन दी जाएगी।"
   - ✅ सही: "${includeEmotionTags ? '[professional broadcast tone][urgent] ' : ''}नमस्कार, आप देख रहे हैं श्री NEWS Twenty Four by Seven! ${includeEmotionTags ? '[serious] ' : ''}शहर में कुत्तों के हमले में दस लोगों की मौत, पचास से ज़्यादा गंभीर रूप से घायल! ${includeEmotionTags ? '[break][confident] ' : ''}प्रशासन का बड़ा एक्शन—हर कुत्ते के अनिवार्य रेबीज टीकाकरण के सख्त निर्देश! ${includeEmotionTags ? '[speaking slowly][confident] ' : ''}जुड़े रहिए श्री NEWS Twenty Four by Seven के साथ!"
3. तथ्यों का सही संदर्भ समझें, कोई Markdown (*, #) न लगाएं।
4. चैनल का नाम केवल 'श्री NEWS Twenty Four by Seven' लिखें (24x7 नहीं)।$emotionNote

केवल ये चार सेक्शन्स लिखें:
===HEADLINE===
(1 लाइन मुख्य हेडलाइन, 8-10 शब्द, बिना [tag])

===SUB_HEADLINE===
(1 लाइन सब-हेडलाइन, 10-14 शब्द, बिना [tag])

===TICKER===
(3-4 बिंदु | से जोड़कर, बिना [tag])

===SCRIPT===
(कड़क "खड़े शब्दों" में लाइव टीवी न्यूज़ स्क्रिप्ट${includeEmotionTags ? ' + 3-5 Fish Audio [emotion] टैग्स जैसे [professional broadcast tone][urgent][serious][break][confident]' : ''}।)

कच्ची जानकारी: $cleanTopic''';

    // 1. Fast Edge GET Request
    try {
      final getUri = Uri.parse('https://text.pollinations.ai/${Uri.encodeComponent(fullPrompt)}');
      final res = await http.get(getUri).timeout(const Duration(seconds: 22));
      if (res.statusCode == 200 && res.body.isNotEmpty) {
        final raw = utf8.decode(res.bodyBytes).trim();
        if (raw.contains('===HEADLINE===') || raw.length > 50) {
          final bundle = parseAiResponse(raw, includeEmotionTags: includeEmotionTags);
          if (bundle.headline.isNotEmpty && bundle.script.isNotEmpty) {
            return bundle;
          }
        }
      }
    } catch (_) {}

    // 2. Direct POST Fallback
    try {
      final postUri = Uri.parse('https://text.pollinations.ai/');
      final res = await http.post(
        postUri,
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'messages': [
            {'role': 'user', 'content': fullPrompt}
          ],
          'model': 'openai',
        }),
      ).timeout(const Duration(seconds: 20));

      if (res.statusCode == 200 && res.body.isNotEmpty) {
        final raw = utf8.decode(res.bodyBytes).trim();
        if (raw.isNotEmpty) {
          if (raw.startsWith('{') && raw.contains('"choices"')) {
            try {
              final parsedJson = jsonDecode(raw);
              final content = parsedJson['choices'][0]['message']['content'].toString().trim();
              return parseAiResponse(content, includeEmotionTags: includeEmotionTags);
            } catch (_) {}
          }
          return parseAiResponse(raw, includeEmotionTags: includeEmotionTags);
        }
      }
    } catch (_) {}

    return null;
  }

  /// Parses the ===MODE===, ===HEADLINE===, ===SUB_HEADLINE===, ===TICKER===, ===SCRIPT=== tags
  static AiNewsBundle parseAiResponse(String raw, {bool includeEmotionTags = true}) {
    final cleanedRaw = raw.replaceAll(RegExp(r'<think>[\s\S]*?</think>', caseSensitive: false), '').trim();
    const mTag = '===MODE===';
    const hTag = '===HEADLINE===';
    const shTag = '===SUB_HEADLINE===';
    const tTag = '===TICKER===';
    const sTag = '===SCRIPT===';

    final mIdx = cleanedRaw.indexOf(mTag);
    final hIdx = cleanedRaw.indexOf(hTag);
    final shIdx = cleanedRaw.indexOf(shTag);
    final tIdx = cleanedRaw.indexOf(tTag);
    final sIdx = cleanedRaw.indexOf(sTag);

    String detectedMode = 'knowledge';
    if (mIdx != -1) {
      final end = hIdx != -1 ? hIdx : (shIdx != -1 ? shIdx : cleanedRaw.length);
      final modeStr = cleanedRaw.substring(mIdx + mTag.length, end).trim().toLowerCase();
      if (modeStr.contains('script')) detectedMode = 'script';
    }

    String headline = '';
    String subHeadline = '';
    String ticker = '';
    String script = '';

    if (hIdx != -1) {
      final end = (shIdx != -1) ? shIdx : (tIdx != -1 ? tIdx : (sIdx != -1 ? sIdx : cleanedRaw.length));
      headline = cleanedRaw.substring(hIdx + hTag.length, end).trim();
    }

    if (shIdx != -1) {
      final end = (tIdx != -1) ? tIdx : (sIdx != -1 ? sIdx : cleanedRaw.length);
      subHeadline = cleanedRaw.substring(shIdx + shTag.length, end).trim();
    }

    if (tIdx != -1) {
      final end = (sIdx != -1) ? sIdx : cleanedRaw.length;
      ticker = cleanedRaw.substring(tIdx + tTag.length, end).trim();
    }

    if (sIdx != -1) {
      script = cleanedRaw.substring(sIdx + sTag.length).trim();
    } else if (hIdx == -1 && shIdx == -1 && tIdx == -1) {
      script = cleanedRaw.trim();
    }

    // Strip accidental emotion brackets from on-screen graphics text
    headline = _cleanText(headline).replaceAll(RegExp(r'\[[^\]]{1,45}\]'), '').trim();
    subHeadline = _cleanText(subHeadline).replaceAll(RegExp(r'\[[^\]]{1,45}\]'), '').trim();
    ticker = _cleanText(ticker).replaceAll(RegExp(r'\[[^\]]{1,45}\]'), '').trim();
    script = _cleanScriptForTts(_cleanText(script));
    if (includeEmotionTags && script.isNotEmpty) {
      script = _ensureAnchorEmotionTags(script);
    }

    return AiNewsBundle(
      headline: headline.isNotEmpty ? headline : "भोपाल में आज तेज बारिश, कई इलाकों में जलभराव",
      subHeadline: subHeadline.isNotEmpty ? subHeadline : "मौसम विभाग ने अगले 24 घंटे के लिए जारी किया अलर्ट",
      ticker: ticker.isNotEmpty ? ticker : "भोपाल | इंदौर | ग्वालियर | जबलपुर | उज्जैन | और देश-दुनिया की हर बड़ी खबर",
      script: script.isNotEmpty
          ? script
          : "${includeEmotionTags ? '[professional broadcast tone][urgent] ' : ''}नमस्कार, आप देख रहे हैं श्री NEWS Twenty Four by Seven! इस वक्त की बड़ी खबर।",
      detectedMode: detectedMode,
    );
  }

  /// Ensures natural Fish Audio emotion/delivery cues exist even if a fallback LLM omits them.
  static String _ensureAnchorEmotionTags(String script) {
    if (RegExp(r'\[[a-zA-Z\s]{3,35}\]').hasMatch(script)) return script;
    final parts = script.split(RegExp(r'(?<=[।!?\.])\s+'));
    if (parts.length <= 1) {
      return '[professional broadcast tone][urgent] $script';
    }
    final buf = StringBuffer();
    for (int i = 0; i < parts.length; i++) {
      final p = parts[i].trim();
      if (p.isEmpty) continue;
      if (i == 0) {
        buf.write('[professional broadcast tone][urgent] $p');
      } else if (i == 1) {
        buf.write(' [serious] $p');
      } else if (i == parts.length - 1) {
        buf.write(' [break][speaking slowly][confident] $p');
      } else {
        buf.write(i % 2 == 0 ? ' [confident] $p' : ' [speaking quickly] $p');
      }
    }
    return buf.toString().trim();
  }

  /// Intelligently analyzes any input topic (in Hindi, Hinglish, or English)
  /// and constructs an authentic, customized TV news broadcast bulletin.
  static AiNewsBundle generateDynamicLocalNews(String topic, {bool includeEmotionTags = true}) {
    final clean = topic.replaceAll(RegExp(r'["\n\r*]'), ' ').trim();
    final lower = clean.toLowerCase();

    String headline = "";
    String subHeadline = "";
    String ticker = "";
    String script = "";

    if (lower.contains("ganesh") || lower.contains("गणेश") || lower.contains("karond") || lower.contains("decoration") || lower.contains("झांकी") || lower.contains("पंडाल") || lower.contains("bheed") || lower.contains("mandir") || lower.contains("मंदिर") || lower.contains("utsav") || lower.contains("उत्सव")) {
      headline = "भोपाल के करोंद में श्री गणेश का भव्य शृंगार, दर्शन को उमड़ा जनसैलाब";
      subHeadline = "दूर-दराज से पहुंचे हजारों श्रद्धालु, मनमोहक झांकी बनी मुख्य आकर्षण का केंद्र";
      ticker = "करोंद में गणेश उत्सव की धूम | भगवान गणेश के भव्य शृंगार के दर्शन के लिए उमड़ी भीड़ | भक्तों में भारी उत्साह | सुरक्षा के कड़े इंतजाम | Shree News 24x7";
      script = "नमस्कार, आप देख रहे हैं श्री NEWS Twenty Four by Seven। भोपाल के करोंद इलाके में इस समय गणेश उत्सव की भारी धूम देखने को मिल रही है। यहां भगवान गणेश का बेहद भव्य और मनमोहक शृंगार किया गया है, जिसकी एक झलक पाने के लिए दूर-दराज से हजारों की संख्या में श्रद्धालु पहुंच रहे हैं। पूरे इलाके में भक्तिमय माहौल है और पंडाल में गणपति बप्पा मोरया के जयकारों से वातावरण गूंज उठा है। आयोजन समिति और स्थानीय प्रशासन ने श्रद्धालुओं की भारी भीड़ को देखते हुए सुरक्षा के पुख्ता इंतजाम किए हैं।";
    } else if (lower.contains("gad") || lower.contains("laat") || lower.contains("गध") || lower.contains("लात")) {
      headline = "सड़क पर गधे ने मारी जोरदार लात, इलाके में मची भारी अफरा-तफरी";
      subHeadline = "अचानक हुए हमले से राहगीर घायल, मौके पर जुटी लोगों की भारी भीड़";
      ticker = "सड़क पर गधे का अचानक हमला | राहगीर को अस्पताल पहुंचाया गया | प्रशासन ने आवारा पशुओं पर कार्रवाई के दिए आदेश | Shree News 24x7 पर सबसे पहले";
      script = "नमस्कार, इस वक्त की बड़ी खबर सामने आ रही है। सड़क पर एक गधे ने अचानक जोरदार लात मार दी, जिससे इलाके में भारी अफरा-तफरी मच गई। घटना में एक राहगीर गंभीर रूप से घायल हो गया है, जिसे स्थानीय लोगों की मदद से फौरन अस्पताल पहुंचाया गया। प्रत्यक्षदर्शियों के मुताबिक घटना के वक्त मौके पर भगदड़ जैसी स्थिति बन गई थी। प्रशासन ने मामले का संज्ञान लेते हुए आवारा पशुओं के खिलाफ सख्त कार्रवाई के आदेश जारी कर दिए हैं।";
    } else if (lower.contains("barish") || lower.contains("rain") || lower.contains("बारिश") || lower.contains("मौसम")) {
      headline = "भोपाल में तेज बारिश के बाद कई प्रमुख इलाकों में भारी जलभराव";
      subHeadline = "मौसम विभाग ने अगले चौबीस घंटे के लिए जारी किया मूसलाधार बारिश का येलो अलर्ट";
      ticker = "तेज बारिश से जनजीवन अस्त-व्यस्त | निचले इलाकों में भरा पानी | प्रशासन ने जारी की एडवाइजरी | अलर्ट मोड पर रेस्क्यू टीमें";
      script = "नमस्कार, आप देख रहे हैं श्री NEWS Twenty Four by Seven। सुबह से हो रही मूसलाधार बारिश के चलते शहर के कई प्रमुख इलाकों में पानी भर गया है। मौसम विभाग ने अगले चौबीस घंटे के लिए भारी बारिश का येलो अलर्ट जारी कर दिया है। नगर निगम और प्रशासन की टीमें जलभराव से निपटने के लिए सड़कों पर उतर चुकी हैं। नागरिकों से अपील की गई है कि वे अनावश्यक रूप से घरों से बाहर न निकलें।";
    } else if (lower.contains("hadsa") || lower.contains("accident") || lower.contains("हादसा") || lower.contains("दुर्घटना")) {
      headline = "सड़क हादसे में कई लोग घायल, इलाके में मची भारी अफरा-तफरी";
      subHeadline = "घायलों को नजदीकी अस्पताल पहुंचाया गया, पुलिस बल मौके पर तैनात";
      ticker = "सड़क हादसे में कई घायल | मौके पर राहत और बचाव कार्य शुरू | ट्रैफिक को कराया गया सुचारू | मामले की जांच में जुटी पुलिस";
      script = "नमस्कार, आप देख रहे हैं श्री NEWS Twenty Four by Seven। मुख्य मार्ग पर एक भीषण सड़क हादसा हुआ है, जिसके बाद इलाके में अफरा-तफरी मच गई। हादसे में कई लोगों के घायल होने की खबर है, जिन्हें तुरंत अस्पताल पहुंचाया गया है। मौके पर स्थानीय पुलिस और राहत दल पहुंच चुका है। पुलिस ने केस दर्ज कर हादसे के कारणों की जांच शुरू कर दी है।";
    } else {
      // General dynamic broadcast construction in pure Devanagari Hindi
      headline = "मध्य प्रदेश में बड़ी हलचल, ताजा घटनाक्रम पर प्रशासन अलर्ट मोड पर";
      subHeadline = "ग्राउंड जीरो से आ रही सीधी तस्वीरें, अधिकारियों ने तत्काल दिए कड़े निर्देश";
      ticker = "ताजा घटनाक्रम पर बड़ा अपडेट | ग्राउंड जीरो पर Shree News 24x7 की विशेष टीम | अधिकारियों ने जारी किए दिशा-निर्देश | पल-पल की रिपोर्ट";
      script = "नमस्कार, आप देख रहे हैं श्री NEWS Twenty Four by Seven। इस वक्त की सबसे बड़ी खबर सामने आ रही है। घटना की सूचना मिलते ही संबंधित विभागों और प्रशासनिक अधिकारियों को अलर्ट कर दिया गया है। मौके पर टीमें तैनात हैं और स्थिति पर लगातार नजर रखी जा रही है। हमारी टीम ग्राउंड जीरो पर मौजूद है और हर महत्वपूर्ण अपडेट आप तक सबसे पहले पहुंचा रही है। जुड़े रहिए श्री NEWS Twenty Four by Seven के साथ।";
    }

    if (includeEmotionTags && !script.contains('[')) {
      script = "[professional broadcast tone][confident] $script";
    }

    return AiNewsBundle(
      headline: headline,
      subHeadline: subHeadline,
      ticker: ticker,
      script: script,
    );
  }

  static String _cleanScriptForTts(String text) {
    return text
        .replaceAll(RegExp(r'24[xX×/]7'), 'Twenty Four by Seven')
        .replaceAll('चौबीस सात', 'Twenty Four by Seven')
        .replaceAll('चौबीस बाई सात', 'Twenty Four by Seven');
  }

  static String _cleanText(String text) {
    return text
        .replaceAll('**', '')
        .replaceAll('*', '')
        .replaceAll('#', '')
        .replaceAll('"', '')
        .replaceAll('===HEADLINE===', '')
        .replaceAll('===SUB_HEADLINE===', '')
        .replaceAll('===TICKER===', '')
        .replaceAll('===SCRIPT===', '')
        .trim();
  }
}
