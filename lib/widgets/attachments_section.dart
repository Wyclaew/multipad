import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';
import '../l10n/app_localizations.dart';
import '../models/vault_item.dart';
import '../providers/auth_provider.dart';
import '../providers/vault_provider.dart';

class AttachmentsSection extends StatefulWidget {
  final String itemId;
  final List<VaultAttachmentMeta> attachments;
  final ValueChanged<List<VaultAttachmentMeta>> onChanged;

  const AttachmentsSection({
    super.key,
    required this.itemId,
    required this.attachments,
    required this.onChanged,
  });

  @override
  State<AttachmentsSection> createState() => _AttachmentsSectionState();
}

class _AttachmentsSectionState extends State<AttachmentsSection> {
  static const int _maxAttachmentBytes = 10 * 1024 * 1024;
  bool _isBusy = false;
  final Set<String> _sessionAddedAttachmentIds = <String>{};
  VaultProvider? _vaultProviderRef;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _vaultProviderRef = context.read<VaultProvider>();
  }

  @override
  void dispose() {
    // Clean up any newly uploaded attachments if the user exited the editor without saving
    final vault = _vaultProviderRef;
    if (vault != null && _sessionAddedAttachmentIds.isNotEmpty) {
      VaultItem? savedItem;
      for (final item in vault.allItems) {
        if (item.id == widget.itemId) {
          savedItem = item;
          break;
        }
      }
      final persistedIds = savedItem?.attachments.map((a) => a.id).toSet() ?? const <String>{};
      for (final addedId in _sessionAddedAttachmentIds) {
        if (!persistedIds.contains(addedId)) {
          unawaited(vault.deleteEncryptedAttachment(addedId));
        }
      }
    }
    super.dispose();
  }

  String _guessMime(String fileName) {
    final ext = p.extension(fileName).toLowerCase();
    switch (ext) {
      case '.png':
        return 'image/png';
      case '.jpg':
      case '.jpeg':
        return 'image/jpeg';
      case '.webp':
        return 'image/webp';
      case '.gif':
        return 'image/gif';
      case '.pdf':
        return 'application/pdf';
      case '.txt':
      case '.md':
        return 'text/plain';
      default:
        return 'application/octet-stream';
    }
  }

  String _formatSize(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MB';
  }

  Future<void> _pickAndEncryptAttachment() async {
    final l10n = context.l10n;
    final auth = context.read<AuthProvider>();
    final vault = context.read<VaultProvider>();

    setState(() => _isBusy = true);
    try {
      // Avoid loading arbitrarily huge files into RAM before checking file size on native platforms
      final result = await auth.runWithoutAutoLock(
        () => FilePicker.pickFiles(withData: kIsWeb),
      );
      if (result == null || result.files.isEmpty) return;

      final file = result.files.first;
      int? preCheckSize = file.size > 0 ? file.size : null;
      if (preCheckSize == null && !kIsWeb && file.path != null) {
        try {
          preCheckSize = await File(file.path!).length();
        } catch (_) {}
      }
      if (preCheckSize != null && preCheckSize > _maxAttachmentBytes) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              l10n.tr(
                'Maksimum 10 MB dosya eki desteklenmektedir.',
                'Maximum attachment size is 10 MB.',
              ),
            ),
          ),
        );
        return;
      }

      Uint8List? bytes = file.bytes;
      if (bytes == null && !kIsWeb && file.path != null) {
        bytes = await File(file.path!).readAsBytes();
      }
      if (bytes == null) return;

      if (bytes.length > _maxAttachmentBytes) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              l10n.tr(
                'Maksimum 10 MB dosya eki desteklenmektedir.',
                'Maximum attachment size is 10 MB.',
              ),
            ),
          ),
        );
        return;
      }

      final meta = await vault.encryptAndStoreAttachment(
        itemId: widget.itemId,
        fileName: file.name,
        mimeType: _guessMime(file.name),
        bytes: bytes,
      );
      _sessionAddedAttachmentIds.add(meta.id);

      widget.onChanged([...widget.attachments, meta]);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            l10n.tr(
              '${meta.fileName} AES-256-GCM ile şifrelenip eklendi.',
              '${meta.fileName} encrypted with AES-256-GCM and attached.',
            ),
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            l10n.tr('Dosya eki eklenemedi: $e', 'Could not attach file: $e'),
          ),
        ),
      );
    } finally {
      if (mounted) setState(() => _isBusy = false);
    }
  }

  Future<void> _previewOrExport(VaultAttachmentMeta meta) async {
    final l10n = context.l10n;
    final vault = context.read<VaultProvider>();
    final bytes = await vault.loadDecryptedAttachment(meta.id);
    if (!mounted) return;
    if (bytes == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            l10n.tr(
              'Dosya bu cihazın yerel şifreli önbelleğinde bulunamadı.',
              'Attachment could not be found in local or cloud cache.',
            ),
          ),
        ),
      );
      return;
    }

    final isImage = meta.mimeType.startsWith('image/');
    final isText = meta.mimeType.startsWith('text/');

    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(meta.fileName, overflow: TextOverflow.ellipsis),
        content: SizedBox(
          width: 420,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (isImage)
                  ClipRRect(
                    borderRadius: BorderRadius.circular(10),
                    child: Image.memory(bytes, fit: BoxFit.contain),
                  )
                else if (isText)
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: Theme.of(ctx).colorScheme.surfaceContainerHighest,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: SelectableText(
                      utf8.decode(bytes, allowMalformed: true),
                      style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
                    ),
                  )
                else
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 16),
                    child: Text(
                      '${l10n.tr("Boyut", "Size")}: ${_formatSize(meta.sizeBytes)}\nSHA-256: ${meta.sha256}',
                      style: const TextStyle(fontSize: 12),
                    ),
                  ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () async {
              final auth = context.read<AuthProvider>();
              final savedPath = await auth.runWithoutAutoLock(
                () => FilePicker.saveFile(
                  dialogTitle: l10n.tr(
                    'Şifresi Çözülen Dosyayı Kaydet',
                    'Save Decrypted File',
                  ),
                  fileName: meta.fileName,
                  bytes: bytes,
                ),
              );
              if (savedPath != null && savedPath.isNotEmpty) {
                try {
                  final target = File(savedPath);
                  if (!await target.exists() || await target.length() == 0) {
                    await target.writeAsBytes(bytes);
                  }
                } catch (e) {
                  debugPrint('Export write fallback warning: $e');
                }
                if (ctx.mounted) {
                  Navigator.pop(ctx);
                }
                if (mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text(
                        l10n.tr('Dosya dışa aktarıldı.', 'File exported.'),
                      ),
                    ),
                  );
                }
              }
            },
            child: Text(l10n.exportFile),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(l10n.close),
          ),
        ],
      ),
    );
  }

  Future<void> _removeAttachment(VaultAttachmentMeta meta) async {
    // Only stage removal in the editor's list; VaultProvider.saveItem() commits deletions
    // so cancelling/exiting without saving never destroys an existing attachment.
    // If this attachment was newly added during this unsaved editing session, delete it immediately.
    if (_sessionAddedAttachmentIds.remove(meta.id)) {
      final vault = context.read<VaultProvider>();
      await vault.deleteEncryptedAttachment(meta.id);
    }
    widget.onChanged(
      widget.attachments.where((a) => a.id != meta.id).toList(),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 8,
          runSpacing: 4,
          children: [
            Text(
              widget.attachments.isEmpty
                  ? l10n.tr('Şifreli Dosya Ekleri', 'Encrypted Attachments')
                  : l10n.tr(
                      'Şifreli Dosya Ekleri (${widget.attachments.length})',
                      'Encrypted Attachments (${widget.attachments.length})',
                    ),
              style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.bold),
            ),
            TextButton.icon(
              onPressed: _isBusy ? null : _pickAndEncryptAttachment,
              icon: _isBusy
                  ? const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.attach_file, size: 18),
              label: Text(l10n.attachFile),
            ),
          ],
        ),
        if (widget.attachments.isNotEmpty)
          ...widget.attachments.map(
            (meta) => Card(
              margin: const EdgeInsets.only(bottom: 8),
              child: ListTile(
                dense: true,
                leading: Icon(
                  meta.mimeType.startsWith('image/')
                      ? Icons.image_outlined
                      : Icons.insert_drive_file_outlined,
                  color: theme.colorScheme.primary,
                ),
                title: Text(meta.fileName, overflow: TextOverflow.ellipsis),
                subtitle: Text('${_formatSize(meta.sizeBytes)} • AES-256-GCM'),
                onTap: () => _previewOrExport(meta),
                trailing: IconButton(
                  icon: const Icon(Icons.delete_outline, color: Colors.redAccent, size: 18),
                  onPressed: () => _removeAttachment(meta),
                ),
              ),
            ),
          ),
      ],
    );
  }
}
