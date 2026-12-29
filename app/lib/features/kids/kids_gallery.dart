import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../../core/i18n/i18n.dart';
import '../../core/i18n/number_format.dart';
import '../../core/services/kids_canvas.dart';
import '../common/widgets.dart';

/// The kids canvas gallery (final screen audit A9): saved drawings
/// used to be counted on the canvas card ("3 saved") with no way to
/// ever look at them again. Here they are shown as a grid of the
/// actual PNGs, open full-screen on tap, and can be deleted (with
/// confirmation) via [KidsCanvasService.deleteDrawing].
class KidsGalleryScreen extends StatefulWidget {
  const KidsGalleryScreen({super.key, required this.canvasDir});

  final Directory canvasDir;

  @override
  State<KidsGalleryScreen> createState() => _KidsGalleryScreenState();
}

class _KidsGalleryScreenState extends State<KidsGalleryScreen> {
  late final KidsCanvasService _service = KidsCanvasService(widget.canvasDir);
  List<KidsSavedDrawing> _drawings = const [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load() async {
    final drawings = await _service.listDrawings();
    if (!mounted) return;
    setState(() {
      _drawings = drawings;
      _loading = false;
    });
  }

  File _fileOf(KidsSavedDrawing drawing) =>
      File(p.join(widget.canvasDir.path, drawing.fileName));

  Future<void> _delete(KidsSavedDrawing drawing) async {
    final t = context.tr;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(t('common.are_you_sure')),
        content: Text(t('kids.drawing_delete_confirm')),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(t('common.no_keep')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(t('common.yes_delete')),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await _service.deleteDrawing(drawing.fileName);
    if (!mounted) return;
    showAppSnack(context, t('common.deleted'));
    await _load();
  }

  void _openDrawing(KidsSavedDrawing drawing) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => _DrawingViewScreen(
          file: _fileOf(drawing),
          createdAt: drawing.createdAt,
          onDelete: () async {
            await _delete(drawing);
          },
        ),
      ),
    ).then((_) => _load());
  }

  @override
  Widget build(BuildContext context) {
    final t = context.tr;
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: Text(t('kids.gallery'))),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _drawings.isEmpty
              ? EmptyHint(
                  icon: Icons.photo_library_outlined,
                  title: t('kids.gallery_empty'),
                )
              : GridView.builder(
                  padding: const EdgeInsets.all(16),
                  gridDelegate:
                      const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 2,
                    crossAxisSpacing: 12,
                    mainAxisSpacing: 12,
                    childAspectRatio: 0.85,
                  ),
                  itemCount: _drawings.length,
                  itemBuilder: (context, index) {
                    final drawing = _drawings[index];
                    final file = _fileOf(drawing);
                    return Card(
                      clipBehavior: Clip.antiAlias,
                      child: InkWell(
                        onTap: () => _openDrawing(drawing),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Expanded(
                              child: file.existsSync()
                                  ? Image.file(file, fit: BoxFit.cover)
                                  : const Icon(Icons.broken_image_outlined),
                            ),
                            Padding(
                              padding: const EdgeInsets.fromLTRB(10, 6, 2, 2),
                              child: Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      formatDateTimeForLang(
                                        drawing.createdAt,
                                        context.lang,
                                      ),
                                      style: theme.textTheme.bodySmall,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                  IconButton(
                                    tooltip: t('common.delete'),
                                    icon:
                                        const Icon(Icons.delete_outline),
                                    onPressed: () => _delete(drawing),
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
    );
  }
}

/// Full-screen view of one saved drawing.
class _DrawingViewScreen extends StatelessWidget {
  const _DrawingViewScreen({
    required this.file,
    required this.createdAt,
    required this.onDelete,
  });

  final File file;
  final String createdAt;
  final Future<void> Function() onDelete;

  @override
  Widget build(BuildContext context) {
    final t = context.tr;
    return Scaffold(
      appBar: AppBar(
        title: Text(formatDateTimeForLang(createdAt, context.lang)),
        actions: [
          IconButton(
            tooltip: t('common.delete'),
            icon: const Icon(Icons.delete_outline),
            onPressed: () async {
              await onDelete();
              if (context.mounted) Navigator.of(context).pop();
            },
          ),
        ],
      ),
      body: Center(
        child: file.existsSync()
            ? InteractiveViewer(child: Image.file(file))
            : const Icon(Icons.broken_image_outlined, size: 64),
      ),
    );
  }
}
