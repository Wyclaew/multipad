import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:uuid/uuid.dart';
import '../l10n/app_localizations.dart';
import '../models/vault_item.dart';
import '../providers/settings_provider.dart';
import '../services/clipboard_service.dart';

class CustomFieldsEditor extends StatefulWidget {
  final List<CustomField> fields;
  final ValueChanged<List<CustomField>> onChanged;

  const CustomFieldsEditor({
    super.key,
    required this.fields,
    required this.onChanged,
  });

  @override
  State<CustomFieldsEditor> createState() => _CustomFieldsEditorState();
}

class _CustomFieldsEditorState extends State<CustomFieldsEditor> {
  final Set<String> _revealedIds = <String>{};

  Future<void> _showFieldDialog({CustomField? existing}) async {
    final result = await showDialog<CustomField>(
      context: context,
      builder: (_) => _CustomFieldDialog(existing: existing),
    );
    if (result == null) return;

    final next = List<CustomField>.from(widget.fields);
    if (existing == null) {
      next.add(result);
    } else {
      final idx = next.indexWhere((f) => f.id == existing.id);
      if (idx >= 0) {
        next[idx] = result;
      }
    }
    widget.onChanged(next);
  }

  Future<void> _copyValue(CustomField field) async {
    final timeout = context.read<SettingsProvider>().clipboardTimeoutSeconds;
    await ClipboardService.copySecurely(field.value, timeoutSeconds: timeout);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(context.l10n.copiedWithTimeout(field.label, timeout))),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Expanded(
              child: Text(
                l10n.tr('Özel Alanlar (${widget.fields.length})', 'Custom Fields (${widget.fields.length})'),
                style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.bold),
                overflow: TextOverflow.ellipsis,
              ),
            ),
            TextButton.icon(
              onPressed: () => _showFieldDialog(),
              icon: const Icon(Icons.add, size: 18),
              label: Text(l10n.tr('Alan Ekle', 'Add Field')),
            ),
          ],
        ),
        if (widget.fields.isEmpty)
          Text(
            l10n.tr(
              'IBAN, kurtarma kodu, güvenlik sorusu gibi ek alanlar ekleyebilirsiniz.',
              'Add extra fields like IBAN, recovery code, or security questions.',
            ),
            style: theme.textTheme.bodySmall?.copyWith(color: theme.hintColor),
          )
        else
          ...widget.fields.map((field) {
            final revealed = !field.isHidden || _revealedIds.contains(field.id);
            final actionButtons = <Widget>[
              if (field.isHidden)
                IconButton(
                  icon: Icon(
                    revealed ? Icons.visibility_off : Icons.visibility,
                    size: 18,
                  ),
                  tooltip: revealed
                      ? l10n.tr('Gizle', 'Hide')
                      : l10n.tr('Göster', 'Show'),
                  onPressed: () {
                    setState(() {
                      if (revealed) {
                        _revealedIds.remove(field.id);
                      } else {
                        _revealedIds.add(field.id);
                      }
                    });
                  },
                ),
              IconButton(
                icon: const Icon(Icons.copy, size: 18),
                tooltip: l10n.copy,
                onPressed: () => _copyValue(field),
              ),
              IconButton(
                icon: const Icon(Icons.edit_outlined, size: 18),
                tooltip: l10n.edit,
                onPressed: () => _showFieldDialog(existing: field),
              ),
              IconButton(
                icon: const Icon(Icons.delete_outline, size: 18, color: Colors.redAccent),
                tooltip: l10n.delete,
                onPressed: () {
                  final next = widget.fields
                      .where((f) => f.id != field.id)
                      .toList();
                  widget.onChanged(next);
                },
              ),
            ];
            return Card(
              margin: const EdgeInsets.only(bottom: 8),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final isNarrow = constraints.maxWidth < 380;
                  return Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      ListTile(
                        dense: true,
                        title: Text(
                          field.label,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
                        ),
                        subtitle: Text(
                          revealed ? field.value : '••••••••••••',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontFamily: field.isHidden ? 'monospace' : null,
                          ),
                        ),
                        trailing: isNarrow
                            ? null
                            : Row(
                                mainAxisSize: MainAxisSize.min,
                                children: actionButtons,
                              ),
                      ),
                      if (isNarrow)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(12, 0, 12, 4),
                          child: Wrap(
                            spacing: 2,
                            children: actionButtons,
                          ),
                        ),
                    ],
                  );
                },
              ),
            );
          }),
      ],
    );
  }
}

class _CustomFieldDialog extends StatefulWidget {
  final CustomField? existing;
  const _CustomFieldDialog({this.existing});

  @override
  State<_CustomFieldDialog> createState() => _CustomFieldDialogState();
}

class _CustomFieldDialogState extends State<_CustomFieldDialog> {
  late final TextEditingController _labelController;
  late final TextEditingController _valueController;
  late bool _isHidden;

  @override
  void initState() {
    super.initState();
    _labelController = TextEditingController(text: widget.existing?.label ?? '');
    _valueController = TextEditingController(text: widget.existing?.value ?? '');
    _isHidden = widget.existing?.isHidden ?? false;
  }

  @override
  void dispose() {
    _labelController.dispose();
    _valueController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return AlertDialog(
      title: Text(
        widget.existing == null
            ? l10n.tr('Özel Alan Ekle', 'Add Custom Field')
            : l10n.tr('Özel Alanı Düzenle', 'Edit Custom Field'),
      ),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _labelController,
              decoration: InputDecoration(
                labelText: l10n.tr('Alan Adı (örn. IBAN, Güvenlik Sorusu)', 'Field Label'),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _valueController,
              maxLines: _isHidden ? 1 : 3,
              obscureText: _isHidden,
              decoration: InputDecoration(
                labelText: l10n.tr('Değer', 'Value'),
              ),
            ),
            const SizedBox(height: 8),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(l10n.tr('Değeri Maskele (Gizli Alan)', 'Mask Value (Hidden)')),
              value: _isHidden,
              onChanged: (v) => setState(() => _isHidden = v),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          onPressed: () {
            final cleanLabel = _labelController.text.trim();
            if (cleanLabel.isEmpty) return;
            final cleanValue = _valueController.text;
            final result = widget.existing == null
                ? CustomField(
                    id: const Uuid().v4(),
                    label: cleanLabel,
                    value: cleanValue,
                    isHidden: _isHidden,
                  )
                : widget.existing!.copyWith(
                    label: cleanLabel,
                    value: cleanValue,
                    isHidden: _isHidden,
                  );
            Navigator.pop(context, result);
          },
          child: Text(l10n.save),
        ),
      ],
    );
  }
}
