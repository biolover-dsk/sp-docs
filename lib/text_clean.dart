// Cleanup for extracted / AI / OCR / saved text.
//
// Hindi boxes (tofu) in AI MCQ & friends were mostly NOT a font
// problem: legacy-font PDFs extract stray runes between Devanagari
// letters - control codes, U+FFFE/U+FFFF, private-use glyphs,
// replacement chars, literal box chars, orphaned matras - and every
// one of those renders as a box. This strips the junk runes and
// repairs broken matra/virama joins, without ever splitting a word
// per-character (which would break Devanagari shaping).

bool _isDevanagari(int r) => r >= 0x0900 && r <= 0x097F;

/// Combining marks that must stay attached to the previous base
/// character (matras, nukta, candrabindu, virama, stress signs...).
bool _isCombining(int r) =>
    (r >= 0x0900 && r <= 0x0903) ||
    r == 0x093A ||
    r == 0x093C ||
    (r >= 0x093E && r <= 0x094F) ||
    (r >= 0x0951 && r <= 0x0957) ||
    (r >= 0x0962 && r <= 0x0963) ||
    (r >= 0x0300 && r <= 0x036F); // generic combining diacritics

bool _isJunkRune(int r) {
  if (r == 0x0A || r == 0x09) return false; // newline / tab kept
  if (r < 0x20 || (r >= 0x7F && r <= 0x9F)) return true; // C0/C1 control
  if (r >= 0xD800 && r <= 0xDFFF) return true; // lone surrogate
  if (r >= 0xE000 && r <= 0xF8FF) return true; // private use (legacy fonts)
  if (r >= 0xF0000) return true; // private planes + tag characters
  return switch (r) {
    0x00AD || // soft hyphen
    0x061C || // arabic letter mark
    0x180E || // mongolian vowel separator
    0x200B || // zero-width space
    0x200E || 0x200F || // LRM / RLM
    0x202A || 0x202B || 0x202C || 0x202D || 0x202E || // bidi controls
    0x2060 || // word joiner
    0x2066 || 0x2067 || 0x2068 || 0x2069 || // bidi isolates
    0xFE00 || 0xFE01 || 0xFE02 || 0xFE03 || 0xFE04 || 0xFE05 ||
    0xFE06 || 0xFE07 || 0xFE08 || 0xFE09 || 0xFE0A || 0xFE0B ||
    0xFE0C || 0xFE0D || 0xFE0E || 0xFE0F || // variation selectors
    0xFEFF || // BOM
    0xFFF9 || 0xFFFA || 0xFFFB || // interlinear annotation
    0xFFFC || // object replacement
    0xFFFD || // replacement character
    0xFFFE || 0xFFFF || // noncharacters
    0x25A1 || 0x25AF || 0x2B1C => // literal box glyphs from extraction
      true,
    _ => false,
  };
}

/// Clean extracted/AI/OCR/saved text so Devanagari renders without
/// boxes: junk runes dropped, matra/virama joins repaired, orphan
/// combining marks dropped, ZWJ/ZWNJ kept only inside Devanagari.
String cleanExtractedText(String input) {
  if (input.isEmpty) return input;
  final runes = input.runes.toList();
  final out = <int>[];
  for (var i = 0; i < runes.length; i++) {
    var r = runes[i];
    // Normalise odd spaces to a plain space.
    if (r == 0x00A0 || (r >= 0x2000 && r <= 0x200A) || r == 0x202F ||
        r == 0x205F || r == 0x3000) {
      r = 0x20;
    }
    if (r == 0x0D) continue; // CR (CRLF -> LF)
    if (_isJunkRune(r)) continue;
    // ZWJ/ZWNJ: keep only between Devanagari characters (conjuncts),
    // drop stray ones (they show as boxes in some fonts).
    if (r == 0x200C || r == 0x200D) {
      final prevOk = out.isNotEmpty && _isDevanagari(out.last);
      var nextOk = false;
      for (var j = i + 1; j < runes.length; j++) {
        if (_isJunkRune(runes[j])) continue;
        nextOk = _isDevanagari(runes[j]);
        break;
      }
      if (prevOk && nextOk) out.add(r);
      continue;
    }
    if (_isCombining(r)) {
      // Repair "क ि" -> "कि": drop spaces before a matra/virama.
      while (out.isNotEmpty && out.last == 0x20) {
        out.removeLast();
      }
      // Orphan matra (no base letter before it) renders as a
      // dotted-circle/box: drop it.
      if (out.isEmpty ||
          out.last == 0x0A ||
          _isCombining(out.last) && out.last != 0x094D) {
        // Keep stacked marks after a virama (conjunct + matra).
        if (out.isEmpty || out.last == 0x0A) continue;
      }
      out.add(r);
      continue;
    }
    // Repair "क् ष" -> "क्ष": no space right after a virama.
    if (r == 0x20 && out.isNotEmpty && out.last == 0x094D) continue;
    out.add(r);
  }
  var text = String.fromCharCodes(out);
  // Collapse runs of spaces/tabs, trim line ends, cap blank lines.
  text = text
      .replaceAll(RegExp(r'[ \t]+'), ' ')
      .replaceAll(RegExp(r' +\n'), '\n')
      .replaceAll(RegExp(r'\n{3,}'), '\n\n');
  return text.trim();
}

/// Truncate without splitting a surrogate pair or separating a
/// matra from its base letter (a split matra renders as a box).
String safeTruncate(String text, int maxChars) {
  if (text.length <= maxChars) return text;
  var cut = text.lastIndexOf(RegExp(r'\s'), maxChars);
  if (cut < maxChars ~/ 2) cut = maxChars;
  // Back off combining marks / surrogates at the boundary.
  while (cut > 0) {
    final r = text.codeUnitAt(cut - 1);
    if (_isCombining(r) || (r >= 0xD800 && r <= 0xDBFF)) {
      cut--;
    } else {
      break;
    }
  }
  return text.substring(0, cut).trimRight();
}
