import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../l10n/app_localizations.dart';
import '../providers/auth_provider.dart';
import '../providers/vault_provider.dart';
import '../services/backup_service.dart';
import '../services/clipboard_service.dart';

class BackupScreen extends StatefulWidget {
  const BackupScreen({super.key});

  @override
  State<BackupScreen> createState() => _BackupScreenState();
}

class _BackupScreenState extends State<BackupScreen> {
  final _exportPasswordController = TextEditingController();
  final _importDataController = TextEditingController();
  final _importPasswordController = TextEditingController();

  String? _exportedPackage;
  bool _isWorking = false;

  @override
  void dispose() {
    _exportPasswordController.dispose();
    _importDataController.dispose();
    _importPasswordController.dispose();
    super.dispose();
  }

  Future<void> _exportBackup() async {
    final l10n = context.l10n;
    final pass = _exportPasswordController.text.trim();
    if (pass.length < 8) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            l10n.tr(
              'Yedekleme şifresi en az 8 karakter olmalıdır.',
              'Backup password must be at least 8 characters.',
            ),
          ),
        ),
      );
      return;
    }

    setState(() => _isWorking = true);
    try {
      final auth = context.read<AuthProvider>();
      final vault = context.read<VaultProvider>();
      final backupService = BackupService(auth.cryptoService);
      final pkg = await backupService.exportEncryptedBackup(
        items: vault.allItems,
        backupPassword: pass,
        vaultMasterKey: auth.isDuressMode ? null : auth.masterKey,
        attachmentsOverride: auth.isDuressMode ? const [] : null,
      );
      setState(() => _exportedPackage = pkg);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              l10n.tr(
                'Şifreli Argon2id/AES-GCM yedeği oluşturuldu!',
                'Encrypted Argon2id/AES-GCM backup created!',
              ),
            ),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(l10n.tr('Yedekleme hatası: $e', 'Backup error: $e')),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isWorking = false);
    }
  }

  Future<void> _importBackup() async {
    final l10n = context.l10n;
    final pkg = _importDataController.text.trim();
    final pass = _importPasswordController.text.trim();
    if (pkg.isEmpty || pass.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            l10n.tr(
              'Yedek verisini ve şifresini eksiksiz girin.',
              'Enter both the backup payload and backup password.',
            ),
          ),
        ),
      );
      return;
    }

    setState(() => _isWorking = true);
    try {
      final auth = context.read<AuthProvider>();
      final vault = context.read<VaultProvider>();
      final backupService = BackupService(auth.cryptoService);
      final importedItems = await backupService.importEncryptedBackup(
        backupString: pkg,
        backupPassword: pass,
        vaultMasterKey: auth.masterKey,
        restoreAttachmentsToLocalStorage: !auth.isDuressMode,
      );

      final count = await vault.importBulk(itemsToImport: importedItems);

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              l10n.tr(
                '$count öğe başarıyla kasanıza aktarıldı!',
                '$count items successfully imported into your vault!',
              ),
            ),
          ),
        );
        _importDataController.clear();
        _importPasswordController.clear();
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              l10n.tr(
                'Geri yükleme hatası: ${e.toString().replaceAll("Exception: ", "")}',
                'Restore error: ${e.toString().replaceAll("Exception: ", "")}',
              ),
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isWorking = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(title: Text(l10n.backup)),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 700),
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          const Icon(Icons.cloud_upload_outlined, color: Colors.indigoAccent),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              l10n.createBackupTitle,
                              style: const TextStyle(
                                fontWeight: FontWeight.bold,
                                fontSize: 16,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Text(
                        l10n.tr(
                          'Tüm notlar, şifreler, kartlar, klasörler, özel alanlar ve şifreli dosya ekleri Argon2id + AES-256-GCM ile şifrelenerek taşınabilir pakete dönüştürülür.',
                          'All notes, logins, cards, folders, custom fields, and encrypted attachments are packaged with Argon2id + AES-256-GCM.',
                        ),
                        style: TextStyle(fontSize: 13, color: theme.hintColor),
                      ),
                      const SizedBox(height: 16),
                      TextField(
                        controller: _exportPasswordController,
                        obscureText: true,
                        decoration: InputDecoration(
                          labelText: l10n.tr(
                            'Yedek Şifresi (en az 8 karakter)',
                            'Backup Password (min 8 characters)',
                          ),
                          prefixIcon: const Icon(Icons.lock_outline),
                        ),
                      ),
                      const SizedBox(height: 12),
                      FilledButton.icon(
                        onPressed: _isWorking ? null : _exportBackup,
                        icon: const Icon(Icons.download),
                        label: Text(
                          l10n.tr(
                            'Şifreli Yedek Paketi Üret',
                            'Generate Encrypted Backup',
                          ),
                        ),
                      ),
                      if (_exportedPackage != null) ...[
                        const SizedBox(height: 14),
                        Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: theme.colorScheme.surfaceContainerHighest,
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: SelectableText(
                            _exportedPackage!,
                            maxLines: 5,
                            style: const TextStyle(
                              fontFamily: 'monospace',
                              fontSize: 11,
                            ),
                          ),
                        ),
                        const SizedBox(height: 8),
                        OutlinedButton.icon(
                          onPressed: () async {
                            await ClipboardService.copySecurely(
                              _exportedPackage!,
                              timeoutSeconds: 120,
                            );
                            if (!context.mounted) return;
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text(
                                  l10n.copiedWithTimeout(
                                    l10n.tr('Yedek paketi', 'Backup package'),
                                    120,
                                  ),
                                ),
                              ),
                            );
                          },
                          icon: const Icon(Icons.copy),
                          label: Text(
                            l10n.tr('Yedeği Panoya Kopyala', 'Copy Backup to Clipboard'),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 20),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          const Icon(Icons.restore_page_outlined, color: Colors.teal),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              l10n.restoreBackupTitle,
                              style: const TextStyle(
                                fontWeight: FontWeight.bold,
                                fontSize: 16,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 14),
                      TextField(
                        controller: _importDataController,
                        maxLines: 4,
                        style: const TextStyle(
                          fontFamily: 'monospace',
                          fontSize: 12,
                        ),
                        decoration: InputDecoration(
                          labelText: l10n.tr(
                            'JSON Yedek Verisini Buraya Yapıştırın',
                            'Paste Encrypted JSON Backup Here',
                          ),
                          alignLabelWithHint: true,
                        ),
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: _importPasswordController,
                        obscureText: true,
                        decoration: InputDecoration(
                          labelText: l10n.tr('Yedekleme Şifresi', 'Backup Password'),
                          prefixIcon: const Icon(Icons.vpn_key_outlined),
                        ),
                      ),
                      const SizedBox(height: 14),
                      FilledButton.tonalIcon(
                        onPressed: _isWorking ? null : _importBackup,
                        icon: _isWorking
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Icon(Icons.upload_file),
                        label: Text(
                          l10n.tr('Yedeği Çöz ve Kasaya Ekle', 'Decrypt & Import Backup'),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
