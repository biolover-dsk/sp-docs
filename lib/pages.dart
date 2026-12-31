import 'dart:typed_data';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:printing/printing.dart';
import 'package:share_plus/share_plus.dart';
import 'package:syncfusion_flutter_pdf/pdf.dart';
import 'feedback.dart';
import 'settings.dart';
import 'theme.dart';
import 'utils.dart';

enum PagesMode { manage, deletePages, rotate }

/// Manage pages / Delete pages / Rotate — ek hi screen, teen kaam.
/// Manage: drag se order badlo, page hatao, ghumao.
/// Delete: page tap karke chuno, wo hat jayenge.
/// Rotate: page tap karo, har tap par 90° ghoomega.
class PagesTool extends StatefulWidget {
  final PagesMode mode;
  const PagesTool({super.key, required this.mode});

  String get title => switch (mode) {
        PagesMode.manage => 'Manage pages',
        PagesMode.deletePages => 'Delete pages',
        PagesMode.rotate => 'Rotate',
      };

  @override
  State<PagesTool> createState() => _PagesToolState();
}

class _PagesToolState extends State<PagesTool> {
  Uint8List? bytes;
  String fileName = 'Pick a PDF';
  int total = 0;
  bool busy = false;
  double? progress;
  String progressLabel = '';

  /// Lazy low-res thumbnails: only pages actually shown on screen are
  /// rendered (max 2 at a time). Rendering all 90 pages up front with a
  /// setState per page was freezing/ANR-ing the app.
  final Map<int, Future<Uint8List?>> _thumbFutures = {};
  int _thumbRunning = 0;

  Future<Uint8List?> _thumbFor(int page) {
    return _thumbFutures.putIfAbsent(page, () async {
      final data = bytes;
      if (data == null) return null;
      // Simple concurrency gate (2 renders at a time).
      while (_thumbRunning >= 2) {
        await Future<void>.delayed(const Duration(milliseconds: 40));
        if (!mounted || bytes != data) return null;
      }
      _thumbRunning++;
      try {
        await for (final raster
            in Printing.raster(data, pages: [page], dpi: 36)) {
          return await raster.toPng();
        }
      } catch (_) {
        return null;
      } finally {
        _thumbRunning--;
      }
      return null;
    });
  }

  /// Pages ka abhi ka order (original index).
  List<int> order = [];

  /// Hatane ke liye chune hue pages.
  final Set<int> toDelete = {};

  /// Page -> kitne degree ghumana hai (0/90/180/270).
  final Map<int, int> rotations = {};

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
        _thumbFutures.clear();
        order = List.generate(count, (i) => i);
        toDelete.clear();
        rotations.clear();
      });
      if (mounted) {
        showActionFeedback(context, FeedbackKind.page,
            message: '$count pages found');
      }
      // Thumbnails render lazily as tiles scroll into view (_thumbFor).
    } catch (e) {
      if (mounted) {
        showActionFeedback(context, FeedbackKind.error);
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Could not open the PDF: $e')));
      }
    }
  }

  void _rotatePage(int page) {
    setState(() {
      rotations[page] = ((rotations[page] ?? 0) + 90) % 360;
    });
    showActionFeedback(context, FeedbackKind.rotate,
        message: 'Page ${page + 1} · ${rotations[page]}°', big: false);
    playFeedbackSound(FeedbackKind.rotate);
  }

  void _toggleDelete(int page) {
    // No animation/sound per tap: selecting many pages stays instant.
    setState(() {
      if (!toDelete.remove(page)) toDelete.add(page);
    });
  }

  void _selectAll() => setState(() => toDelete.addAll(order));
  void _clearSelection() => setState(toDelete.clear);

  Future<void> save() async {
    if (bytes == null) return;
    final keep = order.where((p) => !toDelete.contains(p)).toList();
    if (keep.isEmpty) {
      showActionFeedback(context, FeedbackKind.error,
          message: 'You cannot remove every page');
      return;
    }
    setState(() {
      busy = true;
      progress = 0;
      progressLabel = 'Preparing pages…';
    });
    try {
      // Let the progress UI paint before heavy work starts.
      await Future<void>.delayed(const Duration(milliseconds: 50));
      final src = PdfDocument(inputBytes: bytes!);
      final out = PdfDocument();
      await copyPagesRotatedChunked(src, out, keep, rotations,
          onProgress: (v) {
        if (mounted) {
          setState(() {
            progress = v * 0.7;
            progressLabel =
                'Copying page ${(v * keep.length).ceil()} of ${keep.length}…';
          });
        }
      });
      src.dispose();
      if (AppSettings.watermarkOn.value) {
        await addWatermarkChunked(out, onProgress: (v) {
          if (mounted) {
            setState(() {
              progress = 0.7 + v * 0.2;
              progressLabel = 'Adding watermark…';
            });
          }
        });
      }
      if (mounted) {
        setState(() {
          progress = 0.92;
          progressLabel = 'Finishing file…';
        });
      }
      await Future<void>.delayed(Duration.zero);
      final name = switch (widget.mode) {
        PagesMode.manage => 'managed',
        PagesMode.deletePages => 'pages-deleted',
        PagesMode.rotate => 'rotated',
      };
      final file = await writePdf(out, name, applyWatermark: false);
      if (!mounted) return;
      final kind = switch (widget.mode) {
        PagesMode.manage => FeedbackKind.success,
        PagesMode.deletePages => FeedbackKind.delete,
        PagesMode.rotate => FeedbackKind.rotate,
      };
      showActionFeedback(context, kind);
      await Future<void>.delayed(const Duration(milliseconds: 650));
      if (mounted) await saveFileFlow(context, file);
      if (mounted) showActionFeedback(context, FeedbackKind.save);
    } catch (e) {
      if (mounted) {
        showActionFeedback(context, FeedbackKind.error);
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Error: $e')));
      }
    } finally {
      if (mounted) {
        setState(() {
          busy = false;
          progress = null;
          progressLabel = '';
        });
      }
    }
  }

  Widget _thumb(int page, {double size = 54}) {
    final angle = (rotations[page] ?? 0) * 3.14159265 / 180;
    return AnimatedRotation(
      turns: angle / (2 * 3.14159265),
      duration: const Duration(milliseconds: 300),
      child: Container(
        width: size,
        height: size * 1.3,
        decoration: BoxDecoration(
          color: const Color(0xFFF3EEFF),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: const Color(0xFFE3D9F7)),
        ),
        child: FutureBuilder<Uint8List?>(
          future: _thumbFor(page),
          builder: (context, snap) {
            final img = snap.data;
            if (img == null) {
              return const Icon(Icons.picture_as_pdf,
                  color: Color(0xFFF15BB5));
            }
            return ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: Image.memory(img,
                  fit: BoxFit.cover, cacheWidth: 220, gaplessPlayback: true),
            );
          },
        ),
      ),
    );
  }

  String get _hint => switch (widget.mode) {
        PagesMode.manage =>
          'Drag to reorder. Use the trash button to remove a page and the rotate button to rotate it.',
        PagesMode.deletePages =>
          'Tap the pages to remove, then tap Save.',
        PagesMode.rotate =>
          'Tap a page — each tap rotates it by 90°.',
      };

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(widget.title)),
      body: PastelBackground(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  OutlinedButton.icon(
                    onPressed: busy ? null : pick,
                    icon: const Icon(Icons.upload_file),
                    label: Text(
                        total > 0 ? '$fileName · $total pages' : fileName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis),
                  ),
                  if (total > 0)
                    Padding(
                      padding: const EdgeInsets.only(top: 10),
                      child: Text(_hint,
                          style: const TextStyle(color: kMuted, height: 1.4)),
                    ),
                  if (total > 0 && widget.mode == PagesMode.deletePages)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Row(
                        children: [
                          OutlinedButton.icon(
                            onPressed: busy ? null : _selectAll,
                            icon: const Icon(Icons.select_all, size: 18),
                            label: const Text('Select all'),
                          ),
                          const SizedBox(width: 10),
                          OutlinedButton.icon(
                            onPressed: busy || toDelete.isEmpty
                                ? null
                                : _clearSelection,
                            icon: const Icon(Icons.deselect, size: 18),
                            label: const Text('Clear'),
                          ),
                          const Spacer(),
                          Text('${toDelete.length} selected',
                              style: const TextStyle(
                                  color: kMuted,
                                  fontWeight: FontWeight.w700)),
                        ],
                      ),
                    ),
                  if (busy && progress != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          LinearProgressIndicator(value: progress),
                          const SizedBox(height: 6),
                          Text(progressLabel,
                              style: const TextStyle(color: kMuted)),
                        ],
                      ),
                    ),
                ],
              ),
            ),
            Expanded(
              child: total == 0
                  ? const Center(
                      child: Text('Pick a PDF first',
                          style: TextStyle(color: kMuted)))
                  : widget.mode == PagesMode.manage
                      ? ReorderableListView.builder(
                          padding: const EdgeInsets.all(16),
                          itemCount: order.length,
                          onReorder: (oldIndex, newIndex) {
                            setState(() {
                              if (newIndex > oldIndex) newIndex--;
                              final item = order.removeAt(oldIndex);
                              order.insert(newIndex, item);
                            });
                            showActionFeedback(context, FeedbackKind.page,
                                big: false);
                          },
                          itemBuilder: (context, i) {
                            final page = order[i];
                            final deleted = toDelete.contains(page);
                            return Card(
                              key: ValueKey('page-$page'),
                              child: ListTile(
                                leading: _thumb(page, size: 40),
                                title: Text('Page ${page + 1}',
                                    style: TextStyle(
                                      fontWeight: FontWeight.w700,
                                      color: deleted ? kMuted : kInk,
                                      decoration: deleted
                                          ? TextDecoration.lineThrough
                                          : null,
                                    )),
                                subtitle: Text(
                                  deleted
                                      ? 'Will be removed'
                                      : 'Nayi jagah: ${i + 1}${(rotations[page] ?? 0) > 0 ? ' · ${rotations[page]}° ghuma' : ''}',
                                  style: const TextStyle(color: kMuted),
                                ),
                                trailing: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    IconButton(
                                      icon: const Icon(Icons.rotate_right,
                                          color: Color(0xFF5B8DEF)),
                                      onPressed: () => _rotatePage(page),
                                    ),
                                    IconButton(
                                      icon: Icon(
                                          deleted
                                              ? Icons.undo
                                              : Icons.delete_outline,
                                          color: const Color(0xFFF15BB5)),
                                      onPressed: () => _toggleDelete(page),
                                    ),
                                    const Icon(Icons.drag_handle,
                                        color: kMuted),
                                  ],
                                ),
                              ),
                            );
                          },
                        )
                      : GridView.builder(
                          cacheExtent: 300,
                          padding: const EdgeInsets.all(16),
                          gridDelegate:
                              const SliverGridDelegateWithFixedCrossAxisCount(
                            crossAxisCount: 3,
                            mainAxisSpacing: 12,
                            crossAxisSpacing: 12,
                            childAspectRatio: 0.72,
                          ),
                          itemCount: order.length,
                          itemBuilder: (context, i) {
                            final page = order[i];
                            final deleted = toDelete.contains(page);
                            return GestureDetector(
                              onTap: () => widget.mode == PagesMode.rotate
                                  ? _rotatePage(page)
                                  : _toggleDelete(page),
                              child: Container(
                                decoration: BoxDecoration(
                                  color: Colors.white,
                                  borderRadius: BorderRadius.circular(14),
                                  border: Border.all(
                                    color: deleted
                                        ? const Color(0xFFF15BB5)
                                        : const Color(0xFFE3D9F7),
                                    width: deleted ? 3 : 1.2,
                                  ),
                                ),
                                child: Stack(
                                  children: [
                                    Positioned.fill(
                                      child: Padding(
                                        padding: const EdgeInsets.all(8),
                                        child: _thumb(page, size: 90),
                                      ),
                                    ),
                                    if (deleted)
                                      const Positioned.fill(
                                        child: Center(
                                          child: Icon(Icons.delete,
                                              color: Color(0xFFF15BB5),
                                              size: 40),
                                        ),
                                      ),
                                    Positioned(
                                      left: 0,
                                      right: 0,
                                      bottom: 4,
                                      child: Text(
                                        'Page ${page + 1}${(rotations[page] ?? 0) > 0 ? ' · ${rotations[page]}°' : ''}',
                                        textAlign: TextAlign.center,
                                        style: const TextStyle(
                                            fontSize: 11,
                                            fontWeight: FontWeight.w700,
                                            color: kMuted),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            );
                          },
                        ),
            ),
            Padding(
              padding: const EdgeInsets.all(16),
              child: FilledButton.icon(
                onPressed: (busy || bytes == null) ? null : save,
                icon: Icon(switch (widget.mode) {
                  PagesMode.manage => Icons.grid_view,
                  PagesMode.deletePages => Icons.delete,
                  PagesMode.rotate => Icons.rotate_right,
                }),
                label: Text(busy ? 'Creating…' : 'Save'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
