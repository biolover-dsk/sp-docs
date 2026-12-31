// Smart Hindi/English read-aloud for SP Docs Pro (reader + tools).
//
// Plain TTS used to read a whole page in one breath: chapter name,
// topic name and body all run together, Hindi words mispronounced,
// numbers read digit-by-digit. This engine instead:
//  - knows headings (bigger/bold font from extractTextLines, or
//    chapter/unit patterns in plain text) and reads them slower,
//    slightly higher pitch, with a real pause before/after — the way
//    a person reads a headline, then the content under it;
//  - joins wrapped lines back into sentences, splits on । . ? !
//    and pauses between sentences/paragraphs;
//  - picks Hindi or English voice per segment (mixed pages switch
//    voice mid-page instead of forcing one language on everything);
//  - speaks numbers as words (Indian system for Hindi: lakh/crore),
//    expands %, ₹, abbreviations, dates and common symbols;
//  - cleans extraction junk that breaks Hindi pronunciation
//    (stray spaces before matras, broken joins, duplicate danda).
import 'package:flutter_tts/flutter_tts.dart';

import 'text_clean.dart';

/// One extracted line with the style info we could get from the PDF.
/// fontSize 0 / bold false when the source is plain text.
class TtsLine {
  final String text;
  final double fontSize;
  final bool bold;
  const TtsLine(this.text, {this.fontSize = 0, this.bold = false});
}

class _Seg {
  final String text;
  final String lang; // hi-IN, en-IN, bn-IN, ta-IN, ... (auto per run)
  final bool heading;
  final int pauseAfterMs;
  const _Seg(this.text, this.lang, this.heading, this.pauseAfterMs);
  bool get hindi => lang.startsWith('hi');
}

class SmartTts {
  final FlutterTts _tts = FlutterTts();
  bool _stop = false;
  bool _paused = false;
  String? _lang;
  double? _rate;
  double? _pitch;
  bool _voiceTried = false;
  final Map<String, Map<String, String>> _voices = {};

  bool get stopped => _stop;

  Future<void> stop() async {
    _stop = true;
    _paused = false;
    try {
      await _tts.stop();
    } catch (_) {}
  }

  Future<void> pause() async {
    _paused = true;
    try {
      await _tts.pause();
    } catch (_) {}
  }

  /// forceHindi: true = Hindi voice for everything, false = English,
  /// null = auto per segment (recommended for mixed study PDFs).
  Future<void> speakLines(
    List<TtsLine> lines, {
    double baseRate = 0.48,
    bool? forceHindi,
    void Function(int done, int total)? onProgress,
  }) async {
    final segs = _buildSegments(lines, forceHindi);
    if (segs.isEmpty) return;
    _stop = false;
    _paused = false;
    try {
      await _tts.awaitSpeakCompletion(true);
    } catch (_) {}
    await _pickVoices();
    _lang = null; // force voice+language apply on first segment
    for (var i = 0; i < segs.length; i++) {
      if (_stop) break;
      while (_paused && !_stop) {
        await Future<void>.delayed(const Duration(milliseconds: 200));
      }
      if (_stop) break;
      final s = segs[i];
      final lang = s.lang;
      if (_lang != lang) {
        // Switch BOTH language and voice. Pinning only a Hindi voice
        // (old behaviour) made the Hindi voice spell English words
        // letter by letter even after setLanguage('en-IN').
        try {
          final ok = await _tts.setLanguage(lang);
          if (ok != 1 && lang.startsWith('en')) {
            await _tts.setLanguage('en-US');
          }
          final v = _voices[lang] ?? _voices[lang.split('-').first];
          if (v != null) await _tts.setVoice(v);
        } catch (_) {}
        _lang = lang;
      }
      // Headline: dheere + halka zor (pitch). Body: normal.
      final rate = s.heading ? baseRate * 0.82 : baseRate;
      final pitch = s.heading ? 1.08 : 1.0;
      if (_rate == null || (_rate! - rate).abs() > 0.01) {
        try {
          await _tts.setSpeechRate(rate.clamp(0.2, 0.9));
        } catch (_) {}
        _rate = rate;
      }
      if (_pitch == null || (_pitch! - pitch).abs() > 0.01) {
        try {
          await _tts.setPitch(pitch);
        } catch (_) {}
        _pitch = pitch;
      }
      final r = await _tts.speak(s.text);
      onProgress?.call(i + 1, segs.length);
      if (r != 1 && _stop) break;
      if (s.pauseAfterMs > 0 && i < segs.length - 1 && !_stop) {
        await Future<void>.delayed(Duration(milliseconds: s.pauseAfterMs));
      }
    }
  }

  Future<void> speakText(
    String text, {
    double baseRate = 0.48,
    bool? forceHindi,
    void Function(int done, int total)? onProgress,
  }) =>
      speakLines(
        [for (final l in text.split('\n')) TtsLine(l)],
        baseRate: baseRate,
        forceHindi: forceHindi,
        onProgress: onProgress,
      );

  int segmentCount(List<TtsLine> lines, {bool? forceHindi}) =>
      _buildSegments(lines, forceHindi).length;

  Future<void> _pickVoices() async {
    if (_voiceTried) return;
    _voiceTried = true;
    try {
      final voices = await _tts.getVoices;
      if (voices is List) {
        for (final v in voices) {
          if (v is! Map) continue;
          final locale = '${v['locale']}'.replaceAll('_', '-');
          final name = '${v['name']}';
          if (locale.isEmpty || name.isEmpty) continue;
          final entry = {'name': name, 'locale': locale};
          // Prefer exact Indian locale, then any voice of that language.
          // Prefer on-device (non-network) voices so it works offline.
          final network = '${v['networkConnectionRequired']}' == 'true' ||
              name.toLowerCase().contains('network');
          for (final key in [locale, locale.split('-').first]) {
            final cur = _voices[key];
            if (cur == null ||
                (!network &&
                    cur['name']!.toLowerCase().contains('network'))) {
              _voices[key] = entry;
            }
          }
        }
      }
    } catch (_) {}
  }

  // ---------- segment building ----------

  static final _chapterRe = RegExp(
      r'^(chapter|unit|lesson|part|section|topic|अध्याय|इकाई|पाठ|भाग|खंड|विषय)\b',
      caseSensitive: false);
  static final _numberedHeadRe =
      RegExp(r'^(\d+(\.\d+)*|[०-९]+(\.[०-९]+)*)[\.\)\:\-]\s+\S');
  static final _sentenceEnd = RegExp(r'[।॥\.\?\!…]\s*$');

  List<_Seg> _buildSegments(List<TtsLine> rawLines, bool? forceHindi) {
    // Clean + drop junk lines (page numbers alone, dotted leaders).
    final lines = <TtsLine>[];
    for (final l in rawLines) {
      var t = cleanExtractedText(l.text).replaceAll(RegExp(r'\s+'), ' ').trim();
      if (t.isEmpty) {
        lines.add(const TtsLine('')); // paragraph break marker
        continue;
      }
      if (RegExp(r'^[\d०-९\.\-\s]{1,6}$').hasMatch(t)) continue;
      if (RegExp(r'^[\.\-_•·\s]{4,}$').hasMatch(t)) continue;
      lines.add(TtsLine(t, fontSize: l.fontSize, bold: l.bold));
    }

    // Body font size = median of sized lines; bigger = heading.
    final sizes = [
      for (final l in lines)
        if (l.fontSize > 0 && l.text.length > 25) l.fontSize
    ]..sort();
    final bodySize = sizes.isEmpty ? 0.0 : sizes[sizes.length ~/ 2];

    bool isHeading(TtsLine l) {
      final t = l.text;
      if (t.isEmpty || t.length > 110) return false;
      if (_chapterRe.hasMatch(t)) return true;
      if (bodySize > 0 && l.fontSize >= bodySize * 1.22) return true;
      if (l.bold && t.length <= 80 && !_sentenceEnd.hasMatch(t)) return true;
      if (_numberedHeadRe.hasMatch(t) &&
          t.length <= 80 &&
          !_sentenceEnd.hasMatch(t)) return true;
      // Plain-text fallback: short line, no sentence end, mostly
      // title-case / Devanagari, followed by longer body.
      if (bodySize == 0 &&
          t.length <= 60 &&
          !_sentenceEnd.hasMatch(t) &&
          !t.contains(',')) {
        final words = t.split(' ');
        if (words.length <= 8) return true;
      }
      return false;
    }

    // Join wrapped lines into paragraphs; headings stand alone.
    final blocks = <(String, bool)>[]; // (text, heading)
    var buf = StringBuffer();
    void flush() {
      final t = buf.toString().trim();
      if (t.isNotEmpty) blocks.add((t, false));
      buf = StringBuffer();
    }

    for (final l in lines) {
      if (l.text.isEmpty) {
        flush();
        continue;
      }
      if (isHeading(l)) {
        flush();
        blocks.add((l.text, true));
        continue;
      }
      if (buf.isNotEmpty) {
        final prev = buf.toString().trimRight();
        // Hyphenated wrap: "pustak-\nalaya" -> one word.
        if (prev.endsWith('-') && !prev.endsWith(' -')) {
          final s = buf.toString();
          buf = StringBuffer(s.substring(0, s.lastIndexOf('-')));
        } else {
          buf.write(' ');
        }
      }
      buf.write(l.text);
      if (_sentenceEnd.hasMatch(l.text) && l.text.length > 90) flush();
    }
    flush();

    final segs = <_Seg>[];
    for (var b = 0; b < blocks.length; b++) {
      final (text, heading) = blocks[b];
      final sentences = heading ? [text] : _splitSentences(text);
      for (var i = 0; i < sentences.length; i++) {
        final last = i == sentences.length - 1;
        final pause = heading
            ? 700
            : last
                ? 450
                : 180;
        final pieces = _splitScriptRuns(sentences[i]);
        for (var pi = 0; pi < pieces.length; pi++) {
          final piece = pieces[pi];
          final lang = forceHindi == null
              ? piece.$2
              : (forceHindi ? 'hi-IN' : 'en-IN');
          final spoken = _normalizeForSpeech(piece.$1, lang.startsWith('hi'));
          if (spoken.trim().isEmpty) continue;
          final chunks = _chunk(spoken);
          for (var ci = 0; ci < chunks.length; ci++) {
            // Pause only at the real sentence end, not at every
            // language switch inside the sentence.
            final isLast = pi == pieces.length - 1 && ci == chunks.length - 1;
            segs.add(_Seg(chunks[ci], lang, heading, isLast ? pause : 0));
          }
        }
      }
    }
    return segs;
  }

  List<String> _splitSentences(String s) {
    final out = <String>[];
    final re = RegExp(r'[^।॥\.\?\!…]+[।॥\.\?\!…]*');
    for (final m in re.allMatches(s)) {
      var t = m.group(0)!.trim();
      if (t.isEmpty) continue;
      // Don't split abbreviations/decimals into fake sentences:
      // "Dr." / "3.5" pieces get merged back below.
      if (out.isNotEmpty &&
          (RegExp(r'\b(Dr|Mr|Mrs|Ms|Prof|Sr|Jr|St|No|Fig|e\.g|i\.e)\.$',
                      caseSensitive: false)
                  .hasMatch(out.last) ||
              RegExp(r'\d\.$').hasMatch(out.last))) {
        out[out.length - 1] = '${out.last} $t';
      } else {
        out.add(t);
      }
    }
    return out.isEmpty ? [s] : out;
  }

  /// Split a mixed-language sentence into script runs so EVERY run,
  /// even a single English word inside a Hindi sentence (or one Hindi
  /// word inside English), is read by its own voice — never spelled
  /// letter-by-letter by the wrong voice. Other Indian scripts
  /// (Bengali, Punjabi, Gujarati, Tamil, ...) get their own locale too.
  List<(String, String)> _splitScriptRuns(String s) {
    String? scriptOf(int r) {
      if (r >= 0x0900 && r <= 0x097F) return 'hi-IN'; // Devanagari
      if (r >= 0x0980 && r <= 0x09FF) return 'bn-IN'; // Bengali
      if (r >= 0x0A00 && r <= 0x0A7F) return 'pa-IN'; // Gurmukhi
      if (r >= 0x0A80 && r <= 0x0AFF) return 'gu-IN'; // Gujarati
      if (r >= 0x0B00 && r <= 0x0B7F) return 'or-IN'; // Odia
      if (r >= 0x0B80 && r <= 0x0BFF) return 'ta-IN'; // Tamil
      if (r >= 0x0C00 && r <= 0x0C7F) return 'te-IN'; // Telugu
      if (r >= 0x0C80 && r <= 0x0CFF) return 'kn-IN'; // Kannada
      if (r >= 0x0D00 && r <= 0x0D7F) return 'ml-IN'; // Malayalam
      if (r >= 0x0600 && r <= 0x06FF) return 'ur-PK'; // Arabic/Urdu
      if ((r >= 0x41 && r <= 0x5A) || (r >= 0x61 && r <= 0x7A) ||
          (r >= 0xC0 && r <= 0x24F)) {
        return 'en-IN'; // Latin
      }
      if (r >= 0x0400 && r <= 0x04FF) return 'ru-RU';
      if (r >= 0x0370 && r <= 0x03FF) return 'el-GR';
      if (r >= 0x0590 && r <= 0x05FF) return 'he-IL';
      if (r >= 0x0E00 && r <= 0x0E7F) return 'th-TH';
      if (r >= 0x3040 && r <= 0x30FF) return 'ja-JP';
      if (r >= 0x4E00 && r <= 0x9FFF) return 'zh-CN';
      if (r >= 0xAC00 && r <= 0xD7AF) return 'ko-KR';
      return null; // digits, punctuation, spaces: neutral
    }

    final runs = <(String, String)>[];
    var buf = StringBuffer();
    String? cur;
    void flush() {
      final t = buf.toString().trim();
      if (t.isNotEmpty && cur != null) runs.add((t, cur!));
      buf = StringBuffer();
    }

    for (final r in s.runes) {
      final sc = scriptOf(r);
      if (sc != null && cur != null && sc != cur) {
        flush();
        cur = sc;
      }
      cur ??= sc;
      buf.writeCharCode(r);
    }
    flush();
    if (runs.isEmpty) return [(s, 'en-IN')];
    // Neutral-only tail (punctuation) merges into previous run.
    return runs;
  }

  List<String> _chunk(String s) {
    if (s.length <= 240) return [s];
    final out = <String>[];
    var rest = s;
    while (rest.length > 240) {
      var cut = rest.lastIndexOf(', ', 240);
      if (cut < 90) cut = rest.lastIndexOf('; ', 240);
      if (cut < 90) cut = rest.lastIndexOf(' ', 240);
      if (cut < 90) cut = 240;
      out.add(rest.substring(0, cut + 1).trim());
      rest = rest.substring(cut + 1).trim();
    }
    if (rest.isNotEmpty) out.add(rest);
    return out;
  }

  // ---------- speech normalization ----------

  String _normalizeForSpeech(String s, bool hindi) {
    var t = s;
    // Hindi pronunciation repair: stray space before matra/virama,
    // space after halant, double danda, nukta spacing.
    t = t.replaceAllMapped(
        RegExp(r'\s+([ािीुूृेैोौँंः्])'), (m) => m.group(1)!);
    t = t.replaceAll('् ', '्');
    t = t.replaceAll('॥', '।').replaceAll('।।', '।');
    t = t.replaceAll(RegExp(r'\s+([,;:।\?\!])'), r'$1');
    // Symbols a person would say out loud.
    t = t.replaceAll('&', hindi ? ' और ' : ' and ');
    t = t.replaceAll('%', hindi ? ' प्रतिशत' : ' percent');
    t = t.replaceAll('₹', hindi ? 'रुपये ' : 'rupees ');
    t = t.replaceAll('°C', hindi ? ' डिग्री सेल्सियस' : ' degrees Celsius');
    t = t.replaceAll('°', hindi ? ' डिग्री' : ' degrees');
    t = t.replaceAll(RegExp(r'\s*/\s*'), ', ');
    t = t.replaceAll(RegExp(r'[\(\)\[\]\{\}]'), ', ');
    t = t.replaceAll(RegExp(r'[*#_~^<>=+|\\]'), ' ');
    // Abbreviations.
    const abbr = {
      'Dr.': 'Doctor',
      'Mr.': 'Mister',
      'Mrs.': 'Missus',
      'Prof.': 'Professor',
      'e.g.': 'for example',
      'i.e.': 'that is',
      'etc.': 'etcetera',
      'Fig.': 'Figure',
      'No.': 'Number',
      'St.': 'Saint',
    };
    abbr.forEach((k, v) {
      t = t.replaceAll(
          RegExp('\\b${RegExp.escape(k)}', caseSensitive: false), v);
    });
    // Numbers -> words (Devanagari digits first).
    t = t.replaceAllMapped(RegExp(r'[०-९]'),
        (m) => '${'०१२३४५६७८९'.indexOf(m.group(0)!)}');
    t = t.replaceAllMapped(
        RegExp(r'\d{1,3}(?:,\d{2,3})+(?:\.\d+)?|\d+(?:\.\d+)?'), (m) {
      final raw = m.group(0)!.replaceAll(',', '');
      final dot = raw.indexOf('.');
      if (dot >= 0) {
        final whole = int.tryParse(raw.substring(0, dot)) ?? 0;
        final frac = raw.substring(dot + 1);
        final fracWords = frac
            .split('')
            .map((d) => hindi ? _hiOnes[int.parse(d)] : _enOnes[int.parse(d)])
            .join(' ');
        return hindi
            ? '${_hindiNumber(whole)} दशमलव $fracWords'
            : '${_englishNumber(whole)} point $fracWords';
      }
      final n = int.tryParse(raw);
      if (n == null || raw.length > 9) return raw; // phone/ID: leave
      // Years in English read as years; Hindi reads them as numbers.
      if (!hindi && n >= 1000 && n <= 2099 && raw.length == 4) {
        return _englishYear(n);
      }
      return hindi ? _hindiNumber(n) : _englishNumber(n);
    });
    t = t.replaceAll(RegExp(r'\s+'), ' ').trim();
    t = t.replaceAll(RegExp(r'(,\s*){2,}'), ', ');
    if (t.isNotEmpty && !RegExp(r'[।\.\?\!]$').hasMatch(t)) {
      t = hindi ? '$t।' : '$t.';
    }
    return t;
  }

  static const _hiOnes = [
    'शून्य', 'एक', 'दो', 'तीन', 'चार', 'पाँच', 'छह', 'सात', 'आठ', 'नौ',
    'दस', 'ग्यारह', 'बारह', 'तेरह', 'चौदह', 'पंद्रह', 'सोलह', 'सत्रह',
    'अठारह', 'उन्नीस', 'बीस', 'इक्कीस', 'बाईस', 'तेईस', 'चौबीस', 'पच्चीस',
    'छब्बीस', 'सत्ताईस', 'अट्ठाईस', 'उनतीस', 'तीस', 'इकतीस', 'बत्तीस',
    'तैंतीस', 'चौंतीस', 'पैंतीस', 'छत्तीस', 'सैंतीस', 'अड़तीस', 'उनतालीस',
    'चालीस', 'इकतालीस', 'बयालीस', 'तैंतालीस', 'चौवालीस', 'पैंतालीस',
    'छियालीस', 'सैंतालीस', 'अड़तालीस', 'उनचास', 'पचास', 'इक्यावन',
    'बावन', 'तिरपन', 'चौवन', 'पचपन', 'छप्पन', 'सत्तावन', 'अट्ठावन',
    'उनसठ', 'साठ', 'इकसठ', 'बासठ', 'तिरसठ', 'चौंसठ', 'पैंसठ', 'छियासठ',
    'सड़सठ', 'अड़सठ', 'उनहत्तर', 'सत्तर', 'इकहत्तर', 'बहत्तर', 'तिहत्तर',
    'चौहत्तर', 'पचहत्तर', 'छिहत्तर', 'सतहत्तर', 'अठहत्तर', 'उनासी',
    'अस्सी', 'इक्यासी', 'बयासी', 'तिरासी', 'चौरासी', 'पचासी', 'छियासी',
    'सत्तासी', 'अट्ठासी', 'नवासी', 'नब्बे', 'इक्यानवे', 'बानवे', 'तिरानवे',
    'चौरानवे', 'पचानवे', 'छियानवे', 'सत्तानवे', 'अट्ठानवे', 'निन्यानवे',
  ];

  String _hindiNumber(int n) {
    if (n < 100) return _hiOnes[n];
    final parts = <String>[];
    final crore = n ~/ 10000000;
    final lakh = (n % 10000000) ~/ 100000;
    final hazar = (n % 100000) ~/ 1000;
    final sau = (n % 1000) ~/ 100;
    final rest = n % 100;
    if (crore > 0) parts.add('${_hindiNumber(crore)} करोड़');
    if (lakh > 0) parts.add('${_hiOnes[lakh]} लाख');
    if (hazar > 0) parts.add('${_hiOnes[hazar]} हज़ार');
    if (sau > 0) parts.add('${_hiOnes[sau]} सौ');
    if (rest > 0) parts.add(_hiOnes[rest]);
    return parts.join(' ');
  }

  static const _enOnes = [
    'zero', 'one', 'two', 'three', 'four', 'five', 'six', 'seven',
    'eight', 'nine', 'ten', 'eleven', 'twelve', 'thirteen', 'fourteen',
    'fifteen', 'sixteen', 'seventeen', 'eighteen', 'nineteen',
  ];
  static const _enTens = [
    '', '', 'twenty', 'thirty', 'forty', 'fifty', 'sixty', 'seventy',
    'eighty', 'ninety',
  ];

  String _englishNumber(int n) {
    if (n < 20) return _enOnes[n];
    if (n < 100) {
      final r = n % 10;
      return r == 0 ? _enTens[n ~/ 10] : '${_enTens[n ~/ 10]} ${_enOnes[r]}';
    }
    if (n < 1000) {
      final r = n % 100;
      return '${_enOnes[n ~/ 100]} hundred${r == 0 ? '' : ' ${_englishNumber(r)}'}';
    }
    const scales = [(10000000, 'crore'), (100000, 'lakh'), (1000, 'thousand')];
    for (final (v, name) in scales) {
      if (n >= v) {
        final r = n % v;
        return '${_englishNumber(n ~/ v)} $name${r == 0 ? '' : ' ${_englishNumber(r)}'}';
      }
    }
    return '$n';
  }

  String _englishYear(int n) {
    if (n == 2000) return 'two thousand';
    if (n > 2000 && n < 2010) return 'two thousand ${_enOnes[n - 2000]}';
    return '${_englishNumber(n ~/ 100)} ${_englishNumber(n % 100)}';
  }
}
