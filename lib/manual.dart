// App Manual: locked, read-only, separate viewer (main reader me nahi
// khulta — edit/save/share kuch nahi, sirf scroll, zoom aur search
// highlight). Manual PDF app ke andar hi banta hai, offline.
import 'dart:typed_data';
import 'dart:ui' show Rect;
import 'package:flutter/material.dart';
import 'package:syncfusion_flutter_pdf/pdf.dart';
import 'theme.dart';

class _Section {
  final String title;
  final List<String> diagram; // 3 boxes, arrow se jude
  final List<String> lines;
  const _Section(this.title, this.diagram, this.lines);
}

const _sections = <_Section>[
  _Section('1. SP Docs Pro - Shuruaat', ['Reader tab', 'Tools tab', 'Drawer'],
      [
        'App khulte hi Reader tab aata hai: Open PDF / PPT / Word / Excel button se koi bhi file kholo.',
        'WhatsApp, Files ya kisi app se file par tap karke SP Docs Pro chuno, file seedha yahi khulegi.',
        'Recent me pichli files dikhti hain; tap karte hi wahi file wapas khul jati hai, chahe phone me kahin bhi ho.',
        'Recent file ko left swipe karne par Delete aata hai; ye sirf list se hatata hai, phone wali asli file nahi.',
        'Star dabakar file Favorite banao. Search box se Recent aur Favorite files dhundo.',
        'Upar kone wali photo dabane se drawer khulta hai: Account, Private Folder, Settings, Instagram aur Email support.',
        'Tools tab me saare PDF tools hain, har tool ka apna logo aur naam.',
      ]),
  _Section('2. PDF Reader - Padhna', ['Scroll', 'Tap = page', 'Pinch = zoom'],
      [
        'Default continuous scroll hai: ek ungli se upar-neeche smooth scroll karo, page side me nahi bhagega.',
        'Kisi page par tap karne se single-page mode: left swipe = agla page, right swipe = pichla page.',
        'Zoom do ungliyon se pinch karke hota hai; zoom me text sharp re-render hota hai, blur nahi.',
        'Phone aada (landscape) karne par page poori chaudi screen par aata hai; tools tap karne par aate-jate hain.',
        'Neeche wali safed patti: pichla/agla page, page number aur percent, pen, add page, speaker, tune, save.',
        'Page number par tap karke seedha kisi bhi page par jao.',
        'App band karke wapas kholo to Continue popup purani file wahi page se khol deta hai; Cancel se popup hat jata hai.',
        'Upar menu se Pages, Contents aur Bookmarks ki side list khulti hai; thumbnail tap = us page par jao.',
      ]),
  _Section('3. Reader me Edit Karna', ['Pen tool', 'Select', 'Save'],
      [
        'Pen icon se edit bar khulta hai: Pen, Highlighter, Underline, Box, Circle, Line, Arrow, Sticky note, Eraser.',
        'Rang aur thickness (moti-patli line) neeche se badlo; pen chalte time page hilta nahi.',
        'Select tool se kisi drawing, photo ya note par tap karo: use ghumao, bada-chhota karo, Lock karo ya Delete karo.',
        'Locked cheez eraser ya Clear se nahi mit ti.',
        'Do pages ke beech + dabakar blank page ya gallery photo page jodo; upar Image+ se photo page ke upar lagao.',
        'Rotate se current page ghumta hai, Crop se chaaron side ke dots andar karke page kaato.',
        'Undo/Redo poori PDF ke liye hai: pen, photo, crop, rotate, add page sab wapas ho sakta hai.',
        'Book icon dabate hi edit band, wapas padhne par — wahi page, wahi zoom.',
        'Save Original = usi PDF me edit save; Save Copy = nayi alag PDF banti hai.',
      ]),
  _Section('4. Additional Feature (3-dot)', ['3-dot', 'Additional Feature', 'Group kholo'],
      [
        'Reader ke upar 3-dot me sab hai: Additional Feature, Speed Reading, Auto-scroll, Focus ruler, Bookmark, Search, Open, Save, Share, Print, File information aur Reader settings.',
        'Ek group khulne par dusra apne aap band ho jata hai (accordion), isliye list lambi nahi hoti.',
        'Additional Feature ke andar bahar wale repeat nahi hain; sirf extra modes, filters aur aids hain.',
        'Layout aur reading mode neeche tune icon wali Reader settings se badlo.',
        'Reading aids: guide line, tap zones, keyboard navigation, reading stats, eye-rest reminder, immersive mode.',
        'Text: Copy page text, Dictionary aur reflow text options.',
        'Split page, cache aur performance options bhi yahi hain.',
        'Upar search box me feature ka naam likho, feature turant mil jayega.',
        'Keep screen on ON karne se reader khula rehne tak screen sleep nahi hoti.',
      ]),
  _Section('5. Read Aloud (Speaker)', ['Speaker', 'Hindi/English', 'Auto voice'],
      [
        'Neeche speaker icon dabate hi PDF bolkar sunata hai; jahan Hindi hai wahan Hindi voice, jahan English hai wahan English voice — apne aap badalti hai.',
        'Headline dheere aur zor se, normal text normal speed se padha jata hai.',
        'Numbers, percent, rupaye aur abbreviations sahi shabdon me bole jate hain.',
        'Tools me Read aloud tool se koi bhi PDF chun kar sun sakte ho.',
        'PPT, Word aur Excel files me bhi read aloud chalta hai.',
      ]),
  _Section('6. Tools - Convert', ['File chuno', 'Tool chalao', 'Save sheet'],
      [
        'Image to PDF: gallery/camera se photos, crop, filter, rotate, order badlo, phir PDF banao.',
        'Scan to PDF: camera se page scan karke saaf PDF banao.',
        'Text to PDF: likho, bold/italic/rang/size badlo, page size chuno, PDF banao. Hindi font bhi chalta hai.',
        'Word to PDF, Excel to PDF, PDF to Word: office files aur PDF aapas me badlo.',
        'PDF to Image: har page ki JPG gallery me save; Long Image: saare pages ek lambi image me.',
        'OCR: photo/PDF ke Hindi-English text ko pehchankar copy ya PDF banao.',
      ]),
  _Section('7. Tools - Edit aur Manage', ['PDF chuno', 'Pages chuno', 'Save'],
      [
        'Split PDF: page range (jaise 1-3,5) ya thumbnail tap karke hisse banao, naam badlo, save karo.',
        'Merge PDF: kai PDFs jodo, drag karke order badlo.',
        'Manage pages: pages ka order badlo; Delete pages: chune pages hatao; Rotate: pages ghumao.',
        'Compress: size kam karo, quality slider aur target size ke saath pehle estimate dikhta hai.',
        'Add watermark, Page numbers, Add text, Annotate, Sign: live preview ke saath page par lagao.',
        'Edit text: PDF ki line par tap karke wahi jagah naya text likho, font/size/rang adjust karo.',
        'Lock PDF: password lagao; Unlock: password wali PDF kholo.',
        'Batch: ek saath kai PDFs par watermark, compress, lock, rotate ya page numbers.',
        'Recent, Favorite, Folder, Import, Recycle bin aur Print bhi Tools me hain.',
      ]),
  _Section('8. PPT, Word, Excel Files', ['File kholo', 'Padho/Edit', 'Save'],
      [
        'PPTX do style me khulta hai: PowerPoint style (asli design, rang, font) aur Card style (bada saaf card).',
        'Landscape me slide poori screen par; tap karne se upar-neeche ke tools aate-jate hain.',
        'Pencil se slide edit karo: text, photo, shape badlo, slide jodo/hatao, notes, theme, transition.',
        'Present mode me tap/swipe se slide badalti hai, animation ke saath.',
        'Word (DOCX) me paragraph edit, heading, photo jodo; Excel (XLSX) me table grid dikhta hai.',
        'Teeno me search, read aloud, bookmark, share aur Convert to PDF hai.',
        'Purani PPT/DOC/XLS files ka text padha ja sakta hai.',
      ]),
  _Section('9. Save and Share Sheet', ['Save dabao', 'Option chuno', 'Done'],
      [
        'Kahin se bhi save karo, pehle Save and Share sheet aati hai: naam badlo, watermark on/off, page size, compress, password.',
        'WhatsApp dabane se seedha WhatsApp ki chat list khulti hai; Telegram se seedha Telegram.',
        'Phone Storage se file Downloads/SP Docs Pro me save hoti hai, size ke saath.',
        'Gallery se pages ki JPG banti hai; Private Folder me file chhup jati hai.',
        'Save in App se file app ke andar rehti hai; Drive/More se dusre apps me bhejo.',
        'Save Original usi file me, Save Copy nayi file me save karta hai.',
      ]),
  _Section('10. Private Folder aur PIN', ['Lock ON', 'PIN banao', 'PIN se kholo'],
      [
        'Drawer se Private Folder khulta hai; andar ki files gallery/file manager me nahi dikhti.',
        'Private folder lock ON karte hi PIN banta hai: New PIN, Confirm PIN, PIN hint, phir Done.',
        'Kholte time upar hint dikhta hai; sahi PIN dalte hi folder khul jata hai. Fingerprint nahi lagta, sirf PIN.',
        'PIN badalna ho to pehle lock OFF karo (PIN lagega), phir ON karke naya PIN banao.',
        'Forgot PIN dabane par warning aati hai: OK karne se andar ki saari files delete aur PIN reset ho jata hai.',
        'Private Folder ke andar screenshot aur screen recording band rehti hai.',
        'File remove karne se pehle app poochta hai kahan move karna hai; Storage section se private files delete nahi hoti.',
      ]),
  _Section('11. Settings', ['Settings', 'Option badlo', 'Save auto'],
      [
        'Watermark: PDF par lagne wala naam pencil se badlo; app ke andar ka SHUBHAM KUMAWAT naam hamesha fixed rehta hai.',
        'Sound folder: har feature ka sound on/off, volume, pitch aur tone alag se set karo, preview suno.',
        'Festival theme default OFF rehti hai; Settings se ON karne par hi festival wale din theme aati hai.',
        'Animation on/off aur App lock (fingerprint/PIN) yahi se chalta hai.',
        'Permissions section me Camera, Photos, Files aur Storage ki permission ka status dikhta hai; koi feature pehli baar use karne par hi Android Allow popup aata hai.',
        'Storage me app size, saved files aur cache dikhta hai; Clear cache aur Delete saved yahi hai.',
        'Neeche App Manual hai: yehi guide — sirf padh sakte ho, edit nahi.',
      ]),
  _Section('12. Festival Theme', ['Date aayi', 'Theme lagi', '? details'],
      [
        'Festival theme ON ho to festival wale din Reader home par usi festival ke rang aur side-wall sajawat aati hai.',
        'App khulte hi ek baar badhai popup aata hai; neeche ? dabane se festival ki jaankari Hindi-English me milti hai.',
        'Khuli PDF ke andar festival sajawat nahi aati, padhai me rukawat nahi hoti.',
        'Agle din theme apne aap normal ho jati hai.',
        'Diwali, Holi, Makar Sankranti, Rakhi, Janmashtami, Navratri, 15 August, 26 January, New Year, Christmas samait bade festival shamil hain; 14 February ko Black Day theme aati hai.',
        'Band karna ho to Settings me Festival theme OFF kar do.',
      ]),
  _Section('13. Account aur Support', ['Photo tap', 'Pencil edit', 'Instagram / Email'],
      [
        'Drawer ke upar ek hi box me photo aur naam hai; kone wali chhoti pencil se photo aur naam edit karo.',
        'Photo gallery se lagao ya hatao; naam apna rakho.',
        'Support ke liye Instagram par message karo: @shubham.kumawat__ ya email karo: Shubhamkmwt68@gmail.com',
        'App poori offline chalti hai; OCR/TTS ki language data pehli baar download ho sakti hai.',
      ]),
  _Section('14. Dikkat Aaye To', ['Problem', 'Ye karo', 'Phir dekho'],
      [
        'APK install error aaye to purani download files delete karke nayi version wali file hi install karo; naam ke peeche (1) (2) wali file error deti hai.',
        'PDF na khule to file dusri jagah move/delete ho sakti hai; Recent se kholo ya file dobara chuno.',
        'Password wali PDF pehle Unlock tool se kholo.',
        'Save na ho to phone me jagah (storage) check karo aur dobara try karo.',
        'Badi PDF me thoda samay lag sakta hai; page apne aap load ho jayega, app band mat karo.',
        'Koi feature na mile to reader ke 3-dot me Additional Feature kholo aur upar search karo.',
      ]),
];

Uint8List? _manualCache;

Uint8List buildManualPdf() {
  if (_manualCache != null) return _manualCache!;
  final doc = PdfDocument();
  doc.pageSettings.size = PdfPageSize.a4;
  doc.pageSettings.margins.all = 42;
  final titleFont =
      PdfStandardFont(PdfFontFamily.helvetica, 22, style: PdfFontStyle.bold);
  final headFont =
      PdfStandardFont(PdfFontFamily.helvetica, 16, style: PdfFontStyle.bold);
  final bodyFont = PdfStandardFont(PdfFontFamily.helvetica, 11.5);
  final smallFont = PdfStandardFont(PdfFontFamily.helvetica, 9.5);
  final ink = PdfSolidBrush(PdfColor(45, 36, 64));
  final muted = PdfSolidBrush(PdfColor(110, 100, 130));
  final accent = PdfSolidBrush(PdfColor(124, 58, 237));
  final boxBrush = PdfSolidBrush(PdfColor(237, 233, 254));
  final boxPen = PdfPen(PdfColor(124, 58, 237), width: 1.4);

  // Cover page
  var page = doc.pages.add();
  var size = page.getClientSize();
  page.graphics.drawRectangle(
      brush: accent, bounds: Rect.fromLTWH(0, 60, size.width, 6));
  page.graphics.drawString('SP Docs Pro', titleFont,
      brush: ink, bounds: Rect.fromLTWH(0, 90, size.width, 34));
  page.graphics.drawString('App Manual', headFont,
      brush: accent, bounds: Rect.fromLTWH(0, 132, size.width, 26));
  page.graphics.drawString(
      'Har section aur feature ki poori jaankari, diagram ke saath.\n'
      'Ye manual sirf padhne ke liye hai: padho, scroll karo,\n'
      'zoom karo aur search karke highlight dekho.',
      bodyFont,
      brush: ink,
      bounds: Rect.fromLTWH(0, 180, size.width, 70));
  var y = 280.0;
  for (final s in _sections) {
    page.graphics.drawString(s.title, bodyFont,
        brush: ink, bounds: Rect.fromLTWH(8, y, size.width, 18));
    y += 21;
  }
  page.graphics.drawString('SHUBHAM KUMAWAT', smallFont,
      brush: muted,
      bounds: Rect.fromLTWH(0, size.height - 30, size.width, 16),
      format: PdfStringFormat(alignment: PdfTextAlignment.center));

  for (final s in _sections) {
    page = doc.pages.add();
    size = page.getClientSize();
    y = 0;
    page.graphics.drawString(s.title, headFont,
        brush: ink, bounds: Rect.fromLTWH(0, y, size.width, 26));
    y += 38;
    // Diagram: 3 boxes arrow se jude hue
    final bw = (size.width - 56) / 3;
    for (var i = 0; i < 3; i++) {
      final double x = i * (bw + 28);
      page.graphics.drawRectangle(
          brush: boxBrush, pen: boxPen, bounds: Rect.fromLTWH(x, y, bw, 46));
      page.graphics.drawString(s.diagram[i], smallFont,
          brush: ink,
          bounds: Rect.fromLTWH(x + 4, y + 15, bw - 8, 18),
          format: PdfStringFormat(alignment: PdfTextAlignment.center));
      if (i < 2) {
        page.graphics.drawString('>', headFont,
            brush: accent,
            bounds: Rect.fromLTWH(x + bw + 4, y + 12, 22, 22),
            format: PdfStringFormat(alignment: PdfTextAlignment.center));
      }
    }
    y += 66;
    for (final line in s.lines) {
      // Word-wrap by hand (approx 88 chars per line at 11.5pt)
      final words = '- $line'.split(' ');
      var cur = '';
      final wrapped = <String>[];
      for (final w in words) {
        if ((cur + ' ' + w).trim().length > 88 && cur.isNotEmpty) {
          wrapped.add(cur.trim());
          cur = w;
        } else {
          cur = '$cur $w';
        }
      }
      if (cur.trim().isNotEmpty) wrapped.add(cur.trim());
      for (final wl in wrapped) {
        if (y > size.height - 40) {
          page = doc.pages.add();
          size = page.getClientSize();
          y = 0;
        }
        page.graphics.drawString(wl, bodyFont,
            brush: ink, bounds: Rect.fromLTWH(0, y, size.width, 17));
        y += 17;
      }
      y += 7;
    }
    page.graphics.drawString('SP Docs Pro - App Manual', smallFont,
        brush: muted,
        bounds: Rect.fromLTWH(0, size.height - 24, size.width, 14),
        format: PdfStringFormat(alignment: PdfTextAlignment.center));
  }
  final bytes = Uint8List.fromList(doc.saveSync());
  doc.dispose();
  _manualCache = bytes;
  return bytes;
}

/// Read-only manual viewer. Main reader se bilkul alag:
/// edit, save, share kuch nahi — sirf scroll, pinch/button zoom aur
/// search highlight (agle/pichle match wale section par jump).
/// Native text rendering hai, isliye PDF viewer blank/loading par
/// atke bina manual turant khulta hai.
class AppManualPage extends StatefulWidget {
  const AppManualPage({super.key});
  @override
  State<AppManualPage> createState() => _AppManualPageState();
}

class _AppManualPageState extends State<AppManualPage> {
  final _queryCtrl = TextEditingController();
  final _sectionKeys =
      List<GlobalKey>.generate(_sections.length, (_) => GlobalKey());
  String _query = '';
  int _current = 0;
  double _scale = 1;
  double _baseScale = 1;

  @override
  void dispose() {
    _queryCtrl.dispose();
    super.dispose();
  }

  bool _sectionMatches(_Section s, String q) =>
      s.title.toLowerCase().contains(q) ||
      s.diagram.any((d) => d.toLowerCase().contains(q)) ||
      s.lines.any((l) => l.toLowerCase().contains(q));

  List<int> get _matchSections {
    final q = _query.trim().toLowerCase();
    if (q.isEmpty) return const [];
    return [
      for (var i = 0; i < _sections.length; i++)
        if (_sectionMatches(_sections[i], q)) i,
    ];
  }

  int get _matchCount {
    final q = _query.trim().toLowerCase();
    if (q.isEmpty) return 0;
    var count = 0;
    for (final s in _sections) {
      for (final text in [s.title, ...s.diagram, ...s.lines]) {
        var start = 0;
        final lower = text.toLowerCase();
        while (true) {
          final at = lower.indexOf(q, start);
          if (at < 0) break;
          count++;
          start = at + q.length;
        }
      }
    }
    return count;
  }

  void _jumpToMatch(int delta) {
    final matches = _matchSections;
    if (matches.isEmpty) return;
    setState(() {
      _current = (_current + delta) % matches.length;
      if (_current < 0) _current += matches.length;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final ctx = _sectionKeys[matches[_current]].currentContext;
      if (ctx != null) {
        Scrollable.ensureVisible(ctx,
            duration: const Duration(milliseconds: 350),
            alignment: 0.05);
      }
    });
  }

  Widget _highlighted(String text, TextStyle style) {
    final q = _query.trim();
    if (q.isEmpty) return Text(text, style: style);
    final lower = text.toLowerCase();
    final needle = q.toLowerCase();
    final spans = <TextSpan>[];
    var start = 0;
    while (true) {
      final at = lower.indexOf(needle, start);
      if (at < 0) {
        spans.add(TextSpan(text: text.substring(start)));
        break;
      }
      if (at > start) spans.add(TextSpan(text: text.substring(start, at)));
      spans.add(TextSpan(
        text: text.substring(at, at + q.length),
        style: const TextStyle(
            backgroundColor: Color(0xFFFFEB3B),
            color: kInk,
            fontWeight: FontWeight.w800),
      ));
      start = at + q.length;
    }
    return RichText(text: TextSpan(style: style, children: spans));
  }

  @override
  Widget build(BuildContext context) {
    final matches = _matchSections;
    final count = _matchCount;
    return Scaffold(
      appBar: AppBar(
        title: const Text('App Manual'),
        actions: [
          IconButton(
            tooltip: 'Zoom out',
            icon: const Icon(Icons.zoom_out),
            onPressed: () =>
                setState(() => _scale = (_scale - 0.15).clamp(0.75, 2.2)),
          ),
          IconButton(
            tooltip: 'Zoom in',
            icon: const Icon(Icons.zoom_in),
            onPressed: () =>
                setState(() => _scale = (_scale + 0.15).clamp(0.75, 2.2)),
          ),
        ],
      ),
      body: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 6),
          child: Row(children: [
            Expanded(
              child: TextField(
                controller: _queryCtrl,
                decoration: const InputDecoration(
                  prefixIcon: Icon(Icons.search),
                  hintText: 'Manual me search karo… (PIN, festival, save)',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
                onChanged: (v) => setState(() {
                  _query = v;
                  _current = 0;
                }),
                onSubmitted: (_) => _jumpToMatch(0),
              ),
            ),
            IconButton(
              tooltip: 'Previous match',
              icon: const Icon(Icons.keyboard_arrow_up),
              onPressed: matches.isEmpty ? null : () => _jumpToMatch(-1),
            ),
            IconButton(
              tooltip: 'Next match',
              icon: const Icon(Icons.keyboard_arrow_down),
              onPressed: matches.isEmpty ? null : () => _jumpToMatch(1),
            ),
          ]),
        ),
        if (_query.trim().isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Text(
                count == 0
                    ? 'Koi match nahi mila'
                    : '$count match mile — peela highlight dekho',
                style: const TextStyle(color: kMuted, fontSize: 12.5)),
          ),
        Expanded(
          child: GestureDetector(
            onScaleStart: (_) => _baseScale = _scale,
            onScaleUpdate: (d) {
              if (d.pointerCount >= 2) {
                setState(
                    () => _scale = (_baseScale * d.scale).clamp(0.75, 2.2));
              }
            },
            child: ListView.builder(
              padding: const EdgeInsets.fromLTRB(14, 8, 14, 28),
              itemCount: _sections.length + 1,
              itemBuilder: (context, index) {
                if (index == 0) {
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('SP Docs Pro',
                            style: TextStyle(
                                fontSize: 26 * _scale,
                                fontWeight: FontWeight.w900,
                                color: kInk)),
                        const SizedBox(height: 4),
                        Text(
                            'Har section aur feature ki poori jaankari, diagram ke saath.',
                            style: TextStyle(
                                fontSize: 15 * _scale, color: kMuted)),
                      ],
                    ),
                  );
                }
                final s = _sections[index - 1];
                return Card(
                  key: _sectionKeys[index - 1],
                  margin: const EdgeInsets.only(bottom: 14),
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _highlighted(
                            s.title,
                            TextStyle(
                                fontSize: 19 * _scale,
                                fontWeight: FontWeight.w900,
                                color: kInk)),
                        const SizedBox(height: 12),
                        Row(children: [
                          for (var i = 0; i < s.diagram.length; i++) ...[
                            if (i > 0)
                              const Padding(
                                padding: EdgeInsets.symmetric(horizontal: 4),
                                child: Icon(Icons.arrow_forward,
                                    size: 18, color: Color(0xFF7C3AED)),
                              ),
                            Expanded(
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 6, vertical: 12),
                                decoration: BoxDecoration(
                                  color: const Color(0xFFEDE9FE),
                                  border: Border.all(
                                      color: const Color(0xFF7C3AED)),
                                  borderRadius: BorderRadius.circular(12),
                                ),
                                child: Center(
                                  child: _highlighted(
                                      s.diagram[i],
                                      TextStyle(
                                          fontSize: 12.5 * _scale,
                                          fontWeight: FontWeight.w700,
                                          color: kInk)),
                                ),
                              ),
                            ),
                          ],
                        ]),
                        const SizedBox(height: 12),
                        for (final line in s.lines)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 8),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text('•  ',
                                    style: TextStyle(
                                        fontSize: 15 * _scale, color: kInk)),
                                Expanded(
                                  child: _highlighted(
                                      line,
                                      TextStyle(
                                          fontSize: 15 * _scale,
                                          height: 1.35,
                                          color: kInk)),
                                ),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ]),
    );
  }
}
