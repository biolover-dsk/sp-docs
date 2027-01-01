import 'dart:typed_data';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:syncfusion_flutter_pdf/pdf.dart';
import 'errors.dart';
import 'fast_jobs.dart';
import 'feedback.dart';
import 'settings.dart';
import 'theme.dart';
import 'utils.dart';

class Merge extends StatefulWidget {
  final bool images;
  const Merge({super.key, this.images = false});
  @override
  State<Merge> createState() => _MergeState();
}

class _MergeState extends State<Merge> {
  final List<XFile> files = [];
  bool busy = false;

  Future<void> pick() async {
    final group = XTypeGroup(
      label: widget.images ? 'Images' : 'PDF',
      extensions: widget.images ? ['jpg', 'jpeg', 'png'] : ['pdf'],
    );
    final chosen = await openFiles(acceptedTypeGroups: [group]);
    if (chosen.isNotEmpty) {
      setState(() => files.addAll(chosen));
      if (mounted) {
        showActionFeedback(context, FeedbackKind.add,
            message: '${chosen.length} file(s) added');
      }
    }
  }

  Future<void> make() async {
    if (files.isEmpty) return;
    setState(() => busy = true);
    final progress = ProgressBox()..show(context, 'Preparing files…');
    try {
      final allBytes = <Uint8List>[];
      for (var i = 0; i < files.length; i++) {
        progress.update('Reading file ${i + 1} of ${files.length}…',
            files.isEmpty ? null : i / files.length);
        allBytes.add(await files[i].readAsBytes());
      }
      progress.update(
          widget.images ? 'Making PDF in background…' : 'Merging in background…',
          null);
      // Heavy page copying off the UI thread: screen stays responsive.
      final bytes = await mergePdfFast(allBytes,
          images: widget.images,
          watermark: AppSettings.watermarkOn.value);
      progress.close(context);
      if (mounted) {
        showActionFeedback(
            context,
            widget.images ? FeedbackKind.success : FeedbackKind.merge,
            message: widget.images ? 'PDF created' : 'Merged');
        final file = await writePdfBytes(
            bytes, widget.images ? 'images' : 'merged');
        if (mounted) await saveFileFlow(context, file);
        if (mounted) showActionFeedback(context, FeedbackKind.save);
      }
    } catch (e) {
      progress.close(context);
      if (mounted) {
        showActionFeedback(context, FeedbackKind.error);
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Error: $e')));
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(widget.images ? 'Image to PDF' : 'Merge PDF')),
      body: PastelBackground(
        child: ReorderableListView.builder(
        padding: const EdgeInsets.all(16),
        header: OutlinedButton.icon(
          onPressed: pick,
          icon: const Icon(Icons.add),
          label: Text(widget.images ? 'Pick images' : 'Pick PDF files'),
        ),
        footer: const Padding(
          padding: EdgeInsets.only(top: 12),
          child: Text('Drag files up or down to change the order.',
              style: TextStyle(color: kMuted)),
        ),
        itemCount: files.length,
        onReorder: (oldIndex, newIndex) {
          setState(() {
            if (newIndex > oldIndex) newIndex--;
            final item = files.removeAt(oldIndex);
            files.insert(newIndex, item);
          });
        },
        itemBuilder: (context, i) {
          final f = files[i];
          return Card(
            key: ObjectKey(f),
            child: ListTile(
              leading: const Icon(Icons.drag_handle),
              title: Text(f.name, maxLines: 1, overflow: TextOverflow.ellipsis),
              trailing: IconButton(
                icon: const Icon(Icons.delete_outline),
                onPressed: () {
                    setState(() => files.removeAt(i));
                    showActionFeedback(context, FeedbackKind.delete);
                  },
              ),
            ),
          );
        },
        ),
      ),
      bottomNavigationBar: Padding(
        padding: const EdgeInsets.all(16),
        child: FilledButton(
          onPressed: (busy || files.isEmpty) ? null : make,
          child: Text(busy
              ? 'Creating…'
              : (widget.images ? 'Make PDF' : 'Merge & Save')),
        ),
      ),
    );
  }
}
