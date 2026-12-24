import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../l10n/app_localizations.dart';
import '../models/vault_item.dart';
import '../providers/settings_provider.dart';
import '../providers/vault_provider.dart';
import '../services/clipboard_service.dart';
import '../widgets/custom_fields_editor.dart';
import '../widgets/folder_selector.dart';
import '../widgets/revision_history_sheet.dart';

/// Custom [TextEditingController] that visually masks every non-newline
/// UTF-16 code unit with `•` while preserving `\n` / `\r` byte-for-byte in
/// multi-line [TextField]s (avoiding Flutter's singleLineFormatter newline
/// stripping when `obscureText: true` / `maxLines: 1` is used).
class MaskedSecretEditingController extends TextEditingController {
  bool _obscured;

  MaskedSecretEditingController({
    super.text,
    bool obscured = true,
  }) : _obscured = obscured;

  bool get obscured => _obscured;

  set obscured(bool value) {
    if (_obscured == value) return;
    _obscured = value;
    notifyListeners();
  }

  /// Replaces every UTF-16 code unit except `\n` and `\r` with `•`, keeping
  /// string length identical to [input] so selection offsets remain exact.
  static String maskPreservingNewlines(String input) {
    if (input.isEmpty) return '';
    final units = List<int>.filled(input.length, 0x2022); // '•'
    for (int i = 0; i < input.length; i++) {
      final cu = input.codeUnitAt(i);
      if (cu == 0x0A || cu == 0x0D) {
        units[i] = cu;
      }
    }
    return String.fromCharCodes(units);
  }

  @override
  TextSpan buildTextSpan({
    required BuildContext context,
    TextStyle? style,
    required bool withComposing,
  }) {
    if (!_obscured) {
      return super.buildTextSpan(
        context: context,
        style: style,
        withComposing: withComposing,
      );
    }
    return TextSpan(
      style: style,
      text: maskPreservingNewlines(value.text),
    );
  }
}

/// Silently detects the most likely secret subtype from a pasted or typed value.
class SecretTypeDetector {
  static const String general = 'Genel Gizli Bilgi';
  static const String apiKey = 'API Anahtarı / Token';
  static const String seedPhrase = 'Kurtarma İfadesi (Seed Phrase)';
  static const String sshKey = 'SSH Özel Anahtarı';
  static const String licenseKey = 'Lisans Kodu';
  static const String databaseUrl = 'Veritabanı Bağlantısı';

  static const List<String> allTypes = [
    general,
    apiKey,
    seedPhrase,
    sshKey,
    licenseKey,
    databaseUrl,
  ];

  static final RegExp _sshPublicPattern = RegExp(
    r'^(ssh-rsa|ssh-ed25519|ssh-dss|ecdsa-sha2-nistp\d+|sk-ssh-ed25519@openssh\.com|sk-ecdsa-sha2-nistp256@openssh\.com)\s+[A-Za-z0-9+/=]{16,}',
  );

  static final RegExp _dbUriPattern = RegExp(
    r'^(postgres|postgresql|mysql|mariadb|mongodb(\+srv)?|redis|rediss|mssql|sqlserver|sqlite|amqp|amqps)://\S{4,}',
    caseSensitive: false,
  );

  static final RegExp _jdbcPattern = RegExp(
    r'^jdbc:[a-z0-9]+:',
    caseSensitive: false,
  );

  static final RegExp _dbConnHost = RegExp(
    r'(server|host|data source)\s*=',
    caseSensitive: false,
  );

  static final RegExp _dbConnDb = RegExp(
    r'(database|initial catalog|uid|user id)\s*=',
    caseSensitive: false,
  );

  static final RegExp _seedNumberToken = RegExp(r'^\d+[.):\-]?$');
  static final RegExp _seedNumberPrefix = RegExp(r'^\d+[.):\-]+');
  static final RegExp _seedWordToken = RegExp(r'^[a-zA-Z]{3,12}$');

  static final RegExp _licensePattern = RegExp(
    r'^[A-Z0-9]{4,6}(?:-[A-Z0-9]{4,6}){2,5}$',
  );

  static final RegExp _jwtPattern = RegExp(
    r'^eyJ[A-Za-z0-9_-]{8,}\.eyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}$',
  );

  static final RegExp _knownApiKeyPattern = RegExp(
    r'^(sk-[A-Za-z0-9_-]{10,}|sk_(live|test)_[A-Za-z0-9]{10,}|pk_(live|test)_[A-Za-z0-9]{10,}|rk_(live|test)_[A-Za-z0-9]{10,}|whsec_[A-Za-z0-9]{16,}|sb_(secret|publishable)_[A-Za-z0-9_-]{16,}|gh[pousr]_[A-Za-z0-9_]{12,}|github_pat_[A-Za-z0-9_]{16,}|AIza[0-9A-Za-z_-]{20,}|AKIA[0-9A-Z]{16}|ASIA[0-9A-Z]{16}|xox[baprs]-[0-9A-Za-z-]{10,}|xapp-[0-9A-Za-z-]{10,}|sbp_[A-Za-z0-9]{16,}|hf_[A-Za-z0-9]{16,}|npm_[A-Za-z0-9]{16,}|pypi-[A-Za-z0-9_-]{16,}|glpat-[A-Za-z0-9_-]{16,}|dop_v1_[A-Za-z0-9]{16,}|SG\.[A-Za-z0-9_-]{16,}|lin_api_[A-Za-z0-9]{16,}|xai-[A-Za-z0-9]{16,}|gsk_[A-Za-z0-9]{16,}|pat_[A-Za-z0-9_-]{16,}|re_[A-Za-z0-9_]{16,}|Bearer\s+[A-Za-z0-9._-]{16,})$',
  );

  static final RegExp _genericTokenChars = RegExp(r'^[A-Za-z0-9_\-:.+/=]+$');

  /// Returns a detected subtype from [allTypes], or `null` when not yet
  /// confidently identifiable.
  static String? detect(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;

    // 1. SSH / PEM / PuTTY private or public keys
    if (trimmed.contains('-----BEGIN') &&
        (trimmed.contains('PRIVATE KEY') ||
            trimmed.contains('PUBLIC KEY') ||
            trimmed.contains('OPENSSH') ||
            trimmed.contains('RSA') ||
            trimmed.contains('PGP'))) {
      return sshKey;
    }
    if (trimmed.startsWith('PuTTY-User-Key-File-') ||
        _sshPublicPattern.hasMatch(trimmed)) {
      return sshKey;
    }

    // 2. Database connection strings
    if (_dbUriPattern.hasMatch(trimmed) ||
        _jdbcPattern.hasMatch(trimmed) ||
        (_dbConnHost.hasMatch(trimmed) && _dbConnDb.hasMatch(trimmed))) {
      return databaseUrl;
    }

    // 3. Recovery / Seed phrases (12, 15, 18, 21, or 24 alpha words; supports space, newline, comma, semicolon, and numbered lists)
    final rawTokens = trimmed
        .split(RegExp(r'[\s,;]+'))
        .where((t) => t.isNotEmpty)
        .toList();
    final words = <String>[];
    for (final token in rawTokens) {
      if (_seedNumberToken.hasMatch(token)) continue;
      final cleaned = token.replaceFirst(_seedNumberPrefix, '');
      if (cleaned.isNotEmpty) {
        words.add(cleaned);
      }
    }
    if ((words.length == 12 ||
            words.length == 15 ||
            words.length == 18 ||
            words.length == 21 ||
            words.length == 24) &&
        words.every(_seedWordToken.hasMatch)) {
      return seedPhrase;
    }

    // 4. License keys (e.g. XXXXX-XXXXX-XXXXX-XXXXX)
    if (!trimmed.contains(RegExp(r'\s')) &&
        _licensePattern.hasMatch(trimmed) &&
        !trimmed.startsWith('AKIA') &&
        !trimmed.startsWith('ASIA')) {
      return licenseKey;
    }

    // 5. API Keys / JWT / Opaque tokens
    if (_jwtPattern.hasMatch(trimmed) || _knownApiKeyPattern.hasMatch(trimmed)) {
      return apiKey;
    }
    if (!trimmed.contains(RegExp(r'\s')) &&
        !RegExp(r'^https?://', caseSensitive: false).hasMatch(trimmed) &&
        trimmed.length >= 24 &&
        _genericTokenChars.hasMatch(trimmed) &&
        RegExp(r'[A-Za-z]').hasMatch(trimmed) &&
        RegExp(r'[0-9]').hasMatch(trimmed)) {
      return apiKey;
    }

    return null;
  }

  static String displayLabel(String canonical, AppLocalizations l10n) {
    if (!l10n.isEnglish) {
      if (canonical == seedPhrase) return 'Kurtarma İfadesi';
      return canonical;
    }
    switch (canonical) {
      case general:
        return 'General Secret';
      case apiKey:
        return 'API Key / Token';
      case seedPhrase:
        return 'Recovery Phrase';
      case sshKey:
        return 'SSH Private Key';
      case licenseKey:
        return 'License Key';
      case databaseUrl:
        return 'Database Connection';
      default:
        return canonical;
    }
  }
}

class SecretEditorScreen extends StatefulWidget {
  final VaultItem? initialItem;
  final String? initialFolderId;

  const SecretEditorScreen({
    super.key,
    this.initialItem,
    this.initialFolderId,
  });

  @override
  State<SecretEditorScreen> createState() => _SecretEditorScreenState();
}

class _SecretEditorScreenState extends State<SecretEditorScreen> {
  late TextEditingController _titleController;
  late MaskedSecretEditingController _secretController;
  late TextEditingController _notesController;
  late TextEditingController _tagInputController;
  late String _secretType;
  late List<String> _tags;
  late List<CustomField> _customFields;
  late List<VaultItemRevision> _revisions;
  String? _folderId;

  late bool _isFavorite;
  late bool _isPinned;
  late bool _obscureSecret;
  late bool _autoDetectConsumed;
  bool _isSaving = false;

  late String _originalSnapshot;
  bool _lastDirtyState = false;

  final List<String> _secretTypes = List<String>.from(SecretTypeDetector.allTypes);

  String _computeSnapshot() {
    final fieldsSig = _customFields
        .map((f) => '${f.id}\u0001${f.label}\u0001${f.value}\u0001${f.type.name}\u0001${f.isHidden}')
        .join('\u0002');
    return [
      _titleController.text,
      _secretController.text,
      _notesController.text,
      widget.initialItem != null ? _secretType : '',
      _folderId ?? '',
      _tags.join('\u0001'),
      fieldsSig,
      _isFavorite ? '1' : '0',
      _isPinned ? '1' : '0',
    ].join('\u0000');
  }

  void _syncDirtyState() {
    final dirty = _hasUnsavedChanges;
    if (dirty != _lastDirtyState && mounted) {
      setState(() => _lastDirtyState = dirty);
    }
  }

  @override
  void initState() {
    super.initState();
    final item = widget.initialItem;

    bool initialObscured = true;
    try {
      initialObscured = context.read<SettingsProvider>().secretValueObscured;
    } catch (_) {}
    _obscureSecret = initialObscured;

    // Auto-detection runs at most once, only for brand-new secrets.
    _autoDetectConsumed = item != null;

    _titleController = TextEditingController(text: item?.title ?? '');
    _secretController = MaskedSecretEditingController(
      text: item?.password ?? '',
      obscured: _obscureSecret,
    );
    _notesController = TextEditingController(text: item?.content ?? '');
    _tagInputController = TextEditingController();
    _secretType = item?.secretType ?? _secretTypes.first;
    if (!_secretTypes.contains(_secretType)) {
      _secretTypes.add(_secretType);
    }
    _tags = List<String>.from(item?.tags ?? const []);
    _customFields = List<CustomField>.from(item?.customFields ?? const []);
    _revisions = List<VaultItemRevision>.from(item?.revisions ?? const []);
    _folderId = item?.folderId ?? widget.initialFolderId;

    _isFavorite = item?.isFavorite ?? false;
    _isPinned = item?.isPinned ?? false;
    _originalSnapshot = _computeSnapshot();

    _titleController.addListener(_syncDirtyState);
    _secretController.addListener(_syncDirtyState);
    _notesController.addListener(_syncDirtyState);
  }

  @override
  void dispose() {
    _titleController.removeListener(_syncDirtyState);
    _secretController.removeListener(_syncDirtyState);
    _notesController.removeListener(_syncDirtyState);
    _titleController.dispose();
    _secretController.dispose();
    _notesController.dispose();
    _tagInputController.dispose();
    super.dispose();
  }

  bool get _hasUnsavedChanges => _computeSnapshot() != _originalSnapshot;

  void _toggleObscureSecret() {
    final next = !_obscureSecret;
    setState(() {
      _obscureSecret = next;
      _secretController.obscured = next;
    });
    try {
      context.read<SettingsProvider>().setSecretValueObscured(next);
    } catch (_) {}
  }

  void _handleSecretValueChanged(String value) {
    if (_autoDetectConsumed) return;
    final detected = SecretTypeDetector.detect(value);
    if (detected != null) {
      setState(() {
        _secretType = detected;
        _autoDetectConsumed = true;
      });
    }
  }

  Future<void> _copySecret(String value, String label) async {
    final timeout = context.read<SettingsProvider>().clipboardTimeoutSeconds;
    await ClipboardService.copySecurely(value, timeoutSeconds: timeout);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(context.l10n.copiedWithTimeout(label, timeout))),
    );
  }

  Future<void> _saveSecret() async {
    final title = _titleController.text.trim();
    if (title.isEmpty && _secretController.text.isEmpty) {
      Navigator.pop(context);
      return;
    }

    setState(() => _isSaving = true);
    final vault = context.read<VaultProvider>();
    final updated = (widget.initialItem ?? vault.createNewSecret()).copyWith(
      title: title.isEmpty ? 'Adsız Gizli Kayıt' : title,
      secretType: _secretType,
      password: _secretController.text.trim(),
      content: _notesController.text.trim(),
      folderId: _folderId,
      clearFolderId: _folderId == null,
      tags: _tags,
      customFields: _customFields,
      revisions: _revisions,
      isFavorite: _isFavorite,
      isPinned: _isPinned,
    );

    await vault.saveItem(updated);
    _originalSnapshot = _computeSnapshot();
    _lastDirtyState = false;

    if (mounted) {
      setState(() => _isSaving = false);
      Navigator.pop(context);
    }
  }

  void _addTag(String rawTag) {
    final tag = rawTag.trim().replaceAll('#', '');
    if (tag.isNotEmpty && !_tags.contains(tag)) {
      setState(() {
        _tags.add(tag);
        _tagInputController.clear();
      });
    }
  }

  void _removeTag(String tag) => setState(() => _tags.remove(tag));

  Future<bool> _confirmDiscard() async {
    if (!_hasUnsavedChanges) return true;
    final l10n = context.l10n;
    final res = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l10n.tr('Kaydedilmemiş Değişiklikler', 'Unsaved Changes')),
        content: Text(
          l10n.tr(
            'Değişiklikleri kaydetmeden çıkmak istiyor musunuz?',
            'Discard unsaved changes?',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(l10n.tr('Kal', 'Keep Editing')),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: TextButton.styleFrom(foregroundColor: Colors.red),
            child: Text(l10n.tr('Çık', 'Discard')),
          ),
        ],
      ),
    );
    return res ?? false;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);

    return PopScope(
      canPop: !_hasUnsavedChanges,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        final discard = await _confirmDiscard();
        if (discard && context.mounted) {
          Navigator.of(context).pop();
        }
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(
            widget.initialItem == null
                ? l10n.tr('Yeni Gizli Anahtar', 'New Secret')
                : l10n.tr('Gizli Kaydı Düzenle', 'Edit Secret'),
          ),
          actions: [
            if (widget.initialItem != null)
              IconButton(
                icon: const Icon(Icons.history),
                tooltip: l10n.tr('Sürüm Geçmişi', 'Version History'),
                onPressed: () {
                  RevisionHistorySheet.show(
                    context,
                    item: widget.initialItem!.copyWith(
                      title: _titleController.text,
                      password: _secretController.text,
                      content: _notesController.text,
                      revisions: _revisions,
                    ),
                    onRestore: (rev) {
                      setState(() {
                        _titleController.text = rev.title;
                        if (rev.password.isNotEmpty) {
                          _secretController.text = rev.password;
                        }
                        _notesController.text = rev.content;
                      });
                    },
                  );
                },
              ),
            IconButton(
              icon: Icon(_isPinned ? Icons.push_pin : Icons.push_pin_outlined),
              color: _isPinned ? theme.colorScheme.primary : null,
              onPressed: () => setState(() => _isPinned = !_isPinned),
            ),
            IconButton(
              icon: Icon(_isFavorite ? Icons.star : Icons.star_border),
              color: _isFavorite ? Colors.amber : null,
              onPressed: () => setState(() => _isFavorite = !_isFavorite),
            ),
            if (_isSaving)
              const Padding(
                padding: EdgeInsets.all(14),
                child: SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              )
            else
              IconButton(icon: const Icon(Icons.check), onPressed: _saveSecret),
          ],
        ),
        body: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                TextField(
                  controller: _titleController,
                  decoration: InputDecoration(
                    labelText: l10n.tr('Başlık', 'Title'),
                    prefixIcon: const Icon(Icons.enhanced_encryption),
                  ),
                ),
                FolderSelector(
                  padding: const EdgeInsets.only(top: 12),
                  selectedFolderId: _folderId,
                  onChanged: (v) => setState(() => _folderId = v),
                ),
                const SizedBox(height: 16),
                DropdownButtonFormField<String>(
                  key: ValueKey('secret_type_$_secretType'),
                  initialValue: _secretType,
                  decoration: InputDecoration(
                    labelText: l10n.tr('Tür', 'Type'),
                    prefixIcon: const Icon(Icons.category_outlined),
                  ),
                  items: _secretTypes
                      .map(
                        (t) => DropdownMenuItem(
                          value: t,
                          child: Text(SecretTypeDetector.displayLabel(t, l10n)),
                        ),
                      )
                      .toList(),
                  onChanged: (val) {
                    if (val != null) {
                      setState(() {
                        _secretType = val;
                        // User manual choice locks out any future auto-detection.
                        _autoDetectConsumed = true;
                      });
                    }
                  },
                ),
                const SizedBox(height: 16),
                Actions(
                  actions: <Type, Action<Intent>>{
                    if (_obscureSecret)
                      CopySelectionTextIntent: DoNothingAction(),
                  },
                  child: ValueListenableBuilder<TextEditingValue>(
                    valueListenable: _secretController,
                    builder: (ctx, secretVal, child) => Semantics(
                      obscured: _obscureSecret,
                      excludeSemantics: _obscureSecret,
                      label: l10n.tr('Gizli Değer', 'Secret Value'),
                      value: _obscureSecret
                          ? MaskedSecretEditingController.maskPreservingNewlines(
                              secretVal.text,
                            )
                          : null,
                      child: child,
                    ),
                    child: TextField(
                      key: const Key('secret_value_field'),
                      controller: _secretController,
                      maxLines: 5,
                      minLines: 1,
                      obscureText: false,
                      autocorrect: false,
                      enableSuggestions: false,
                      enableIMEPersonalizedLearning: false,
                      spellCheckConfiguration:
                          const SpellCheckConfiguration.disabled(),
                      keyboardType: _obscureSecret
                          ? TextInputType.visiblePassword
                          : TextInputType.multiline,
                      textInputAction: TextInputAction.newline,
                      contextMenuBuilder: (ctx, editableTextState) {
                        final items = editableTextState.contextMenuButtonItems;
                        // Strict allowlist when masked: strips copy, cut, share,
                        // lookUp, searchWeb, and Android PROCESS_TEXT (custom)
                        // actions so plaintext secrets cannot be exfiltrated.
                        const allowedWhenMasked = <ContextMenuButtonType>{
                          ContextMenuButtonType.paste,
                          ContextMenuButtonType.selectAll,
                          ContextMenuButtonType.delete,
                        };
                        final filtered = _obscureSecret
                            ? items
                                .where(
                                  (item) => allowedWhenMasked.contains(item.type),
                                )
                                .toList()
                            : items;
                        return AdaptiveTextSelectionToolbar.buttonItems(
                          anchors: editableTextState.contextMenuAnchors,
                          buttonItems: filtered,
                        );
                      },
                      onChanged: _handleSecretValueChanged,
                      style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
                      decoration: InputDecoration(
                        labelText: l10n.tr('Gizli Değer', 'Secret Value'),
                        alignLabelWithHint: true,
                        suffixIcon: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IconButton(
                              key: const Key('secret_visibility_toggle'),
                              icon: Icon(
                                _obscureSecret
                                    ? Icons.visibility
                                    : Icons.visibility_off,
                              ),
                              tooltip: _obscureSecret
                                  ? l10n.tr('Göster', 'Show')
                                  : l10n.tr('Gizle', 'Hide'),
                              onPressed: _toggleObscureSecret,
                            ),
                            IconButton(
                              key: const Key('secret_secure_copy_btn'),
                              icon: const Icon(Icons.copy),
                              onPressed: () {
                                if (_secretController.text.isNotEmpty) {
                                  _copySecret(
                                    _secretController.text,
                                    l10n.tr('Gizli anahtar', 'Secret'),
                                  );
                                }
                              },
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    ..._tags.map(
                      (tag) => Chip(
                        label: Text('#$tag', style: const TextStyle(fontSize: 12)),
                        onDeleted: () => _removeTag(tag),
                        visualDensity: VisualDensity.compact,
                      ),
                    ),
                    SizedBox(
                      width: 150,
                      child: TextField(
                        controller: _tagInputController,
                        decoration: InputDecoration(
                          hintText: l10n.tr('+ Etiket', '+ Tag'),
                          isDense: true,
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 8,
                          ),
                        ),
                        onSubmitted: _addTag,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                TextField(
                  controller: _notesController,
                  maxLines: 4,
                  decoration: InputDecoration(
                    labelText: l10n.tr('Notlar', 'Notes'),
                    alignLabelWithHint: true,
                  ),
                ),
                const SizedBox(height: 20),
                CustomFieldsEditor(
                  fields: _customFields,
                  onChanged: (next) => setState(() => _customFields = next),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
