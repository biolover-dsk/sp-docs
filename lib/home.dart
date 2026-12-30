import 'package:flutter/material.dart' hide Split;
import 'export.dart';
import 'feedback.dart';
import 'merge.dart';
import 'pages.dart';
import 'part5.dart';
import 'part6.dart';
import 'part7.dart';
import 'part8.dart';
import 'password.dart';
import 'settings.dart';
import 'theme.dart';
import 'split.dart';
import 'tool_logo.dart';

class Home extends StatelessWidget {
  const Home({super.key});

  void _open(BuildContext context, Widget page) =>
      Navigator.push(context, MaterialPageRoute(builder: (_) => page));

  /// Har tool ki apni animation + sound style.
  FeedbackKind _feedbackFor(LogoKind kind) => switch (kind) {
        LogoKind.wordToPdf || LogoKind.pdfToWord || LogoKind.excelToPdf =>
          FeedbackKind.convert,
        LogoKind.imageToPdf || LogoKind.pdfToImage || LogoKind.longImage =>
          FeedbackKind.image,
        LogoKind.scan => FeedbackKind.scan,
        LogoKind.textToPdf || LogoKind.addText => FeedbackKind.text,
        LogoKind.editText => FeedbackKind.edit,
        LogoKind.annotate => FeedbackKind.annotate,
        LogoKind.sign => FeedbackKind.sign,
        LogoKind.watermark => FeedbackKind.watermark,
        LogoKind.pageNumbers || LogoKind.managePages => FeedbackKind.page,
        LogoKind.rotate => FeedbackKind.rotate,
        LogoKind.split => FeedbackKind.split,
        LogoKind.merge => FeedbackKind.merge,
        LogoKind.deletePages => FeedbackKind.delete,
        LogoKind.compress => FeedbackKind.compress,
        LogoKind.lock => FeedbackKind.lock,
        LogoKind.unlock => FeedbackKind.unlock,
        LogoKind.recent => FeedbackKind.open,
        LogoKind.favorite => FeedbackKind.star,
        LogoKind.folder => FeedbackKind.folder,
        LogoKind.importFile => FeedbackKind.importFile,
        LogoKind.recycle => FeedbackKind.recycle,
        LogoKind.printDoc => FeedbackKind.print,
        LogoKind.ocr => FeedbackKind.scan,
        LogoKind.readAloud => FeedbackKind.text,
        LogoKind.batch => FeedbackKind.success,
        LogoKind.privateFolder => FeedbackKind.lock,
        LogoKind.settings => FeedbackKind.tap,
      };

  Widget _tool(BuildContext context, LogoKind kind, String name, Color color, [Widget? page]) {
    return InkWell(
      borderRadius: BorderRadius.circular(16),
      onTap: () async {
        // Har tool khulte waqt usi style ki animation + halki sound.
        showActionFeedback(context, _feedbackFor(kind), message: name);
        if (page != null) {
          await Future<void>.delayed(const Duration(milliseconds: 380));
          if (context.mounted) _open(context, page);
        } else {
          await Future<void>.delayed(const Duration(milliseconds: 380));
          if (context.mounted) {
            ScaffoldMessenger.of(context)
                .showSnackBar(SnackBar(content: Text('$name jald aayega')));
          }
        }
      },
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ToolLogo(kind: kind, color: color),
          const SizedBox(height: 6),
          Text(
            name,
            textAlign: TextAlign.center,
             style: const TextStyle(fontSize: 12, color: kInk, fontWeight: FontWeight.w600),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
    );
  }

  Widget _section(String title, List<Widget> tools) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 22, bottom: 12),
          child: Text(title,
              style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800, color: kInk)),
        ),
        GridView.count(
          crossAxisCount: 4,
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          mainAxisSpacing: 14,
          crossAxisSpacing: 8,
          childAspectRatio: 0.78,
          children: tools,
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('PDF Tools SHUBH'),
        actions: [
          ValueListenableBuilder<bool>(
            valueListenable: SoundSettings.muted,
            builder: (context, muted, _) => IconButton(
              tooltip: muted ? 'Sound on karo' : 'Sound band karo',
              icon: Icon(muted ? Icons.volume_off : Icons.volume_up,
                  color: kPrimary),
              onPressed: () {
                SoundSettings.muted.value = !muted;
                AppSettings.setSound(muted);
                if (!muted) {
                  // band karte waqt chup, on karte waqt chhoti si awaaz
                } else {
                  showActionFeedback(context, FeedbackKind.tap, big: false);
                }
              },
            ),
          ),
        ],
      ),
      body: PastelBackground(
        child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          _section('Convert', [
            _tool(context, LogoKind.wordToPdf, 'Word to PDF', Colors.blue, const OfficeTool(mode: OfficeMode.wordToPdf)),
            _tool(context, LogoKind.pdfToWord, 'PDF to Word', Colors.red, const OfficeTool(mode: OfficeMode.pdfToWord)),
            _tool(context, LogoKind.imageToPdf, 'Image to PDF', Colors.green, const Merge(images: true)),
            _tool(context, LogoKind.scan, 'Scan to PDF', Colors.teal, const ScanToPdf()),
            _tool(context, LogoKind.textToPdf, 'Text to PDF', Colors.orange, const TextToPdf()),
            _tool(context, LogoKind.pdfToImage, 'PDF to image', Colors.purple, const ExportTool(long: false)),
            _tool(context, LogoKind.longImage, 'Long image', Colors.indigo, const ExportTool(long: true)),
            _tool(context, LogoKind.excelToPdf, 'Excel to PDF', Colors.green, const OfficeTool(mode: OfficeMode.excelToPdf)),
          ]),
          _section('Edit', [
            _tool(context, LogoKind.editText, 'Edit text', Colors.blue, const DrawTool(mode: DrawMode.editText)),
            _tool(context, LogoKind.addText, 'Add text', Colors.teal, const DrawTool(mode: DrawMode.addText)),
            _tool(context, LogoKind.annotate, 'Annotate', Colors.purple, const DrawTool(mode: DrawMode.annotate)),
            _tool(context, LogoKind.sign, 'Sign', Colors.pink, const DrawTool(mode: DrawMode.sign)),
            _tool(context, LogoKind.watermark, 'Add watermark', Colors.cyan, const StampTool(mode: StampMode.watermark)),
            _tool(context, LogoKind.pageNumbers, 'Page numbers', Colors.orange, const StampTool(mode: StampMode.pageNumbers)),
            _tool(context, LogoKind.rotate, 'Rotate', Colors.indigo, const PagesTool(mode: PagesMode.rotate)),
          ]),
          _section('Manage', [
            _tool(context, LogoKind.split, 'Split', Colors.blue, const Split()),
            _tool(context, LogoKind.merge, 'Merge', Colors.purple, const Merge()),
            _tool(context, LogoKind.managePages, 'Manage pages', Colors.teal, const PagesTool(mode: PagesMode.manage)),
            _tool(context, LogoKind.deletePages, 'Delete pages', Colors.red, const PagesTool(mode: PagesMode.deletePages)),
            _tool(context, LogoKind.compress, 'Compress', Colors.orange, const PdfConvertTool(mode: ConvertMode.compress)),
            _tool(context, LogoKind.lock, 'Lock', Colors.pink, const PasswordTool(lock: true)),
            _tool(context, LogoKind.unlock, 'Unlock', Colors.green, const PasswordTool(lock: false)),
          ]),
          _section('Other', [
            _tool(context, LogoKind.recent, 'Recent', Colors.blue, const LibraryTool(mode: LibraryMode.recent)),
            _tool(context, LogoKind.favorite, 'Favorite', Colors.red, const LibraryTool(mode: LibraryMode.favorite)),
            _tool(context, LogoKind.folder, 'Folder', Colors.amber, const LibraryTool(mode: LibraryMode.folder)),
            _tool(context, LogoKind.importFile, 'Import', Colors.teal, const LibraryTool(mode: LibraryMode.importFile)),
            _tool(context, LogoKind.recycle, 'Recycle bin', Colors.grey, const LibraryTool(mode: LibraryMode.recycle)),
            _tool(context, LogoKind.printDoc, 'Print', Colors.indigo, const PrintTool()),
          ]),
          _section(AppSettings.t('More — naye tools', 'More — new tools'), [
            _tool(context, LogoKind.ocr, 'OCR', Colors.teal, const OcrTool()),
            _tool(context, LogoKind.readAloud, 'Read aloud', Colors.deepOrange, const ReadAloudTool()),
            _tool(context, LogoKind.batch, 'Batch', Colors.indigo, const BatchTool()),
            _tool(context, LogoKind.privateFolder, 'Private folder', Colors.brown, const PrivateFolderTool()),
            _tool(context, LogoKind.settings, 'Settings', Colors.blueGrey, const SettingsPage()),
          ]),
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 28),
            child: Center(
              child: Text('SHUBHAM KUMAWAT',
                  style: TextStyle(color: kMuted, letterSpacing: 3, fontWeight: FontWeight.bold)),
            ),
          ),
        ],
        ),
      ),
    );
  }
}
