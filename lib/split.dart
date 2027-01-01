import 'dart:io';
import 'dart:typed_data';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:printing/printing.dart';
import 'package:share_plus/share_plus.dart';
import 'package:syncfusion_flutter_pdf/pdf.dart';
import 'errors.dart';
import 'fast_jobs.dart';
import 'feedback.dart';
import 'settings.dart';
import 'theme.dart';
import 'utils.dart';

/// Ek output file: naam + chune hue pages (order ke saath).
class OutputPart {
  final TextEditingController name;
  final List<int> pages;
  OutputPart(String defaultName, this.pages)
      : name = TextEditingController(text: defaultName);
}

List<int> parsePages(String text, int total) {
  final result = <int>{};
  for (final item in text.split(',')) {
    final t = item.trim();
    if (t.isEmpty) continue;
    if (t.contains('-')) {
      final bits = t.split('-');
      final start = int.tryParse(bits[0].trim());
      final end = int.tryParse(bits.length > 1 ? bits[1].trim() : '');
      if (start == null || end == null) continue;
      final s = start < 1 ? 1 : start;
      final e = end > total ? total : end;
      for (int i = s; i <= e; i++) {
        result.add(i - 1);
      }
    } else {
      final n = int.tryParse(t);
      if (n != null && n >= 1 && n <= total) result.add(n - 1);
    }
  }
  return result.toList()..sort();
}

class Split extends StatefulWidget {
  const Split({super.key});
  @override
  State<Split> createState() => _SplitState();
}

class _SplitState extends State<Split> {
  Uint8List? bytes;
  String fileName = 'Pick a PDF';
  int total = 0;
  bool busy = false;
  bool loadingThumbs = false;

  /// Har page ki chhoti tasveer (thumbnail) — sirf dikhne wale pages
  /// bante hain (lazy), isliye 1000+ page wali PDF bhi atakti nahi.
  final Map<int, Future<Uint8List?>> _thumbFutures = {};
  final Map<int, Uint8List> thumbs = {};

  Future<Uint8List?> _thumb(int i) {
    return _thumbFutures.putIfAbsent(i, () async {
      try {
        await for (final page in Printing.raster(bytes!, pages: [i], dpi: 55)) {
          final png = await page.toPng();
          thumbs[i] = png;
          return png;
        }
      } catch (_) {}
      return null;
    });
  }

  /// Abhi chune hue pages, chunne ke order me.
  final List<int> selection = [];

  /// Continue dabane par bani output files.
  final List<OutputPart> outputs = [];

  final _rangeController = TextEditingController();
  final _scroll = ScrollController();

  @override
  void dispose() {
    _rangeController.dispose();
    _scroll.dispose();
    for (final o in outputs) {
      o.name.dispose();
    }
    super.dispose();
  }

  Future<void> pick() async {
    const group = XTypeGroup(label: 'PDF', extensions: ['pdf']);
    final file = await openFile(acceptedTypeGroups: [group]);
    if (file == null) return;
    try {
      final data = await file.readAsBytes();
      final doc = PdfDocument(inputBytes: data);
      final count = doc.pages.count;
      doc.dispose();
      setState(() {
        bytes = data;
        fileName = file.name;
        total = count;
        thumbs.clear();
        _thumbFutures.clear();
        selection.clear();
        outputs.clear();
        loadingThumbs = false;
      });
      if (mounted) {
        showActionFeedback(context, FeedbackKind.add,
            message: '$count pages found');
      }
    } catch (e) {
      if (mounted) {
        await showError(context, e);
      }
    }
  }

  Future<Uint8List?> _bigPage(int index) async {
    if (bytes == null) return null;
    await for (final page
        in Printing.raster(bytes!, pages: [index], dpi: 150)) {
      return page.toPng();
    }
    return null;
  }

  void _toggle(int index) {
    setState(() {
      if (selection.contains(index)) {
        selection.remove(index);
        showActionFeedback(context, FeedbackKind.tap, big: false);
      } else {
        selection.add(index);
        showActionFeedback(context, FeedbackKind.select, big: false);
      }
    });
  }

  void _showBig(int index) {
    showActionFeedback(context, FeedbackKind.tap, big: false);
    showDialog<void>(
      context: context,
      builder: (ctx) => Dialog(
        backgroundColor: Colors.white,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('Page ${index + 1}',
                  style: const TextStyle(
                      fontWeight: FontWeight.w800, color: kInk, fontSize: 16)),
              const SizedBox(height: 10),
              FutureBuilder<Uint8List?>(
                future: _bigPage(index),
                builder: (ctx, snap) {
                  if (snap.connectionState != ConnectionState.done) {
                    return const SizedBox(
                      height: 320,
                      child: Center(child: CircularProgressIndicator()),
                    );
                  }
                  final img = snap.data ?? thumbs[index];
                  if (img == null) {
                    return const SizedBox(
                      height: 200,
                      child: Center(child: Text('Could not create the preview')),
                    );
                  }
                  return ConstrainedBox(
                    constraints: BoxConstraints(
                      maxHeight: MediaQuery.of(ctx).size.height * 0.62,
                    ),
                    child: InteractiveViewer(
                      child: Image.memory(img, fit: BoxFit.contain),
                    ),
                  );
                },
              ),
              const SizedBox(height: 10),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: [
                  TextButton(
                    onPressed: () => Navigator.pop(ctx),
                    child: const Text('Close'),
                  ),
                  FilledButton(
                    onPressed: () {
                      _toggle(index);
                      Navigator.pop(ctx);
                    },
                    child: Text(selection.contains(index)
                        ? 'Clear selection'
                        : 'Select this page'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Continue: chune hue pages ek output file ban jate hain.
  void _continue() {
    if (selection.isEmpty) {
      showActionFeedback(context, FeedbackKind.error,
          message: 'Select a page first');
      return;
    }
    setState(() {
      outputs.add(OutputPart(
          'part-${outputs.length + 1}', List<int>.from(selection)));
      selection.clear();
    });
    showActionFeedback(context, FeedbackKind.add,
        message: 'File ${outputs.length} ready');
  }

  /// Add: aur pages chun kar dusri file banao (usi PDF se).
  void _addMore() {
    if (selection.isNotEmpty) _continue();
    _scroll.animateTo(0,
        duration: const Duration(milliseconds: 450), curve: Curves.easeOut);
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('Now select pages from the next file, then tap Continue')));
  }

  void _applyRange() {
    final pages = parsePages(_rangeController.text, total);
    if (pages.isEmpty) {
      showActionFeedback(context, FeedbackKind.error,
          message: 'Could not read the pages');
      return;
    }
    setState(() {
      selection
        ..clear()
        ..addAll(pages);
    });
    showActionFeedback(context, FeedbackKind.select,
        message: '${pages.length} pages selected');
  }

  Future<void> save() async {
    if (bytes == null) return;
    // Agar Continue nahi dabaya par pages chune hain, wo bhi file ban jaye.
    final all = <OutputPart>[
      ...outputs,
      if (selection.isNotEmpty)
        OutputPart('part-${outputs.length + 1}', List<int>.from(selection)),
    ];
    if (all.isEmpty) {
      showActionFeedback(context, FeedbackKind.error,
          message: 'Select a page first');
      return;
    }
    setState(() => busy = true);
    final progress = ProgressBox()..show(context, 'Splitting…');
    try {
      final files = <XFile>[];
      var donePages = 0;
      final totalPages = all.fold<int>(0, (s, e) => s + e.pages.length);
      for (final part in all) {
        progress.update(
            '$donePages / $totalPages pages done',
            totalPages == 0 ? null : donePages / totalPages);
        // UI ko saans lene do, app atke nahi.
        await Future<void>.delayed(Duration.zero);
        if (part.pages.isEmpty) continue;
        progress.update(
            'Making ${part.name.text} in background…',
            totalPages == 0 ? null : donePages / totalPages);
        final outBytes = await extractPagesFast(bytes!, part.pages,
            watermark: AppSettings.watermarkOn.value);
        final file = await writePdfBytes(outBytes, part.name.text);
        files.add(XFile(file.path));
        donePages += part.pages.length;
      }
      progress.close(context);
      if (files.isNotEmpty && mounted) {
        showActionFeedback(context, FeedbackKind.split);
        await Future<void>.delayed(const Duration(milliseconds: 650));
        for (final f in files) {
          if (!mounted) break;
          await saveFileFlow(context, File(f.path));
        }
        if (mounted) {
          showActionFeedback(context, FeedbackKind.save,
              message: '${files.length} file(s) saved');
        }
      }
    } catch (e) {
      progress.close(context);
      if (mounted) {
        await showError(context, e);
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Widget _thumbCell(int i) {
    final order = selection.indexOf(i);
    final chosen = order >= 0;
    final img = thumbs[i];
    return GestureDetector(
      onTap: () => _toggle(i),
      onLongPress: () => _showBig(i),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: chosen ? kPrimary : const Color(0xFFE3D9F7),
            width: chosen ? 3 : 1.2,
          ),
          boxShadow: [
            BoxShadow(
              color: (chosen ? kPrimary : const Color(0xFFB9A8E8))
                  .withValues(alpha: chosen ? 0.35 : 0.18),
              blurRadius: chosen ? 10 : 5,
              offset: const Offset(0, 3),
            ),
          ],
        ),
        child: Stack(
          children: [
            Positioned.fill(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: img != null
                    ? Image.memory(img, fit: BoxFit.cover)
                    : FutureBuilder<Uint8List?>(
                        future: _thumb(i),
                        builder: (_, snap) => snap.data != null
                            ? Image.memory(snap.data!, fit: BoxFit.cover)
                            : Container(
                        color: const Color(0xFFF3EEFF),
                        child: const Center(
                          child: Icon(Icons.picture_as_pdf,
                              color: Color(0xFFF15BB5), size: 34),
                        ),
                      ),
                      ),
              ),
            ),
            if (chosen)
              Positioned(
                top: 5,
                right: 5,
                child: Container(
                  width: 24,
                  height: 24,
                  decoration: const BoxDecoration(
                    color: kPrimary,
                    shape: BoxShape.circle,
                  ),
                  child: Center(
                    child: Text('${order + 1}',
                        style: const TextStyle(
                            color: Colors.white,
                            fontSize: 12,
                            fontWeight: FontWeight.w900)),
                  ),
                ),
              ),
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: Container(
                padding: const EdgeInsets.symmetric(vertical: 2),
                decoration: BoxDecoration(
                  color: (chosen ? kPrimary : Colors.white)
                      .withValues(alpha: 0.88),
                  borderRadius: const BorderRadius.vertical(
                      bottom: Radius.circular(12)),
                ),
                child: Text(
                  'Page ${i + 1}',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: chosen ? Colors.white : kMuted,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Split PDF')),
      body: PastelBackground(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              OutlinedButton.icon(
                onPressed: busy ? null : pick,
                icon: const Icon(Icons.upload_file),
                label: Text(total > 0 ? '$fileName · $total pages' : fileName,
                    maxLines: 1, overflow: TextOverflow.ellipsis),
              ),
              if (total == 0)
                const Expanded(
                  child: Center(
                    child: Text(
                      'Pick a PDF, then tap page thumbnails to select them.\n'
                      'Long-press to see a page larger.\n'
                      'PDFs with 1000+ pages work too.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: kMuted, height: 1.5),
                    ),
                  ),
                )
              else ...[
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 10),
                  child: Text(
                    selection.isEmpty
                        ? 'Tap pages to select them'
                        : '${selection.length} page(s) selected',
                    style: const TextStyle(
                        color: kInk, fontWeight: FontWeight.w700),
                  ),
                ),
                // Lazy grid: sirf dikhne wale pages render hote hain.
                Expanded(
                  child: GridView.builder(
                    controller: _scroll,
                    gridDelegate:
                        const SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: 3,
                      mainAxisSpacing: 12,
                      crossAxisSpacing: 12,
                      childAspectRatio: 0.72,
                    ),
                    itemCount: total,
                    itemBuilder: (_, i) => _thumbCell(i),
                  ),
                ),
                ExpansionTile(
                  title: const Text('Select by number (1-3,5)'),
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                      child: Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: _rangeController,
                              decoration: const InputDecoration(
                                  hintText: 'e.g. 1-3,5'),
                            ),
                          ),
                          const SizedBox(width: 10),
                          FilledButton(
                            onPressed: _applyRange,
                            style: FilledButton.styleFrom(
                                minimumSize: const Size(90, 50)),
                            child: const Text('Select'),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                Row(
                  children: [
                    Expanded(
                      child: FilledButton.icon(
                        onPressed: busy ? null : _continue,
                        icon: const Icon(Icons.arrow_forward),
                        label: const Text('Continue'),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: busy ? null : _addMore,
                        icon: const Icon(Icons.add),
                        label: const Text('Add'),
                      ),
                    ),
                  ],
                ),
              ],
              if (outputs.isNotEmpty)
                ExpansionTile(
                  title: Text('Created files (${outputs.length})'),
                  children: [
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 180),
                      child: ListView.builder(
                        shrinkWrap: true,
                        itemCount: outputs.length,
                        itemBuilder: (_, i) => ListTile(
                          leading: const Icon(Icons.picture_as_pdf,
                              color: Color(0xFFF15BB5)),
                          title: TextField(
                            controller: outputs[i].name,
                            decoration: const InputDecoration(
                                labelText: 'File name', isDense: true),
                          ),
                          subtitle: Text(
                              'Pages: ${outputs[i].pages.map((e) => e + 1).join(', ')}'),
                          trailing: IconButton(
                            icon: const Icon(Icons.delete_outline,
                                color: Color(0xFFF15BB5)),
                            onPressed: () {
                              setState(() {
                                outputs[i].name.dispose();
                                outputs.removeAt(i);
                              });
                              showActionFeedback(
                                  context, FeedbackKind.delete);
                            },
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              const SizedBox(height: 12),
              FilledButton.icon(
                onPressed: (busy || bytes == null) ? null : save,
                icon: const Icon(Icons.call_split),
                label: Text(busy ? 'Creating…' : 'Split & Save'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
