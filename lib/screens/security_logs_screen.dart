import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import '../l10n/app_localizations.dart';
import '../providers/auth_provider.dart';
import '../services/security_log_service.dart';

class SecurityLogsScreen extends StatefulWidget {
  const SecurityLogsScreen({super.key});

  @override
  State<SecurityLogsScreen> createState() => _SecurityLogsScreenState();
}

class _SecurityLogsScreenState extends State<SecurityLogsScreen> {
  final SecurityLogService _service = SecurityLogService();
  List<SecurityLogEntry> _logs = [];
  bool _loading = true;
  bool _warningsOnly = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  bool _isDuressSession() {
    try {
      return context.read<AuthProvider>().isDuressMode;
    } catch (_) {
      return false;
    }
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    if (_isDuressSession()) {
      if (mounted) {
        setState(() {
          _logs = [
            SecurityLogEntry(
              id: 'decoy-session-unlock',
              timestamp: DateTime.now().toUtc(),
              type: SecurityEventType.unlockSuccess,
              detail: 'Kasa ana parola ile açıldı.',
            ),
          ];
          _loading = false;
        });
      }
      return;
    }
    final list = await _service.loadLogs();
    if (mounted) {
      setState(() {
        _logs = list;
        _loading = false;
      });
    }
  }

  Future<void> _clearLogs() async {
    final l10n = context.l10n;
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l10n.tr('Güvenlik Günlüğünü Temizle', 'Clear Security Logs')),
        content: Text(
          l10n.tr(
            'Tüm şifreli yerel güvenlik kayıtları silinsin mi?',
            'Delete all encrypted local security log entries?',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.redAccent),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(l10n.tr('Temizle', 'Clear')),
          ),
        ],
      ),
    );
    if (confirm == true) {
      if (_isDuressSession()) {
        if (mounted) setState(() => _logs = []);
        return;
      }
      await _service.clearLogs();
      await _load();
    }
  }

  IconData _iconFor(SecurityEventType t) {
    switch (t) {
      case SecurityEventType.unlockSuccess:
      case SecurityEventType.pinUnlockSuccess:
      case SecurityEventType.biometricSuccess:
        return Icons.lock_open;
      case SecurityEventType.unlockFailed:
      case SecurityEventType.pinUnlockFailed:
      case SecurityEventType.lockoutTriggered:
      case SecurityEventType.biometricDisabledByFailures:
        return Icons.gpp_bad;
      case SecurityEventType.duressUnlocked:
        return Icons.warning_amber;
      case SecurityEventType.vaultLocked:
        return Icons.lock_outline;
      case SecurityEventType.masterPasswordChanged:
      case SecurityEventType.kdfUpgradedToArgon2id:
      case SecurityEventType.mfaChanged:
      case SecurityEventType.otherSessionsSignedOut:
        return Icons.admin_panel_settings;
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final fmt = DateFormat('dd.MM.yyyy HH:mm:ss');
    final visible =
        _warningsOnly ? _logs.where((e) => e.isWarning).toList() : _logs;

    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.securityLogs),
        actions: [
          FilterChip(
            label: Text(l10n.tr('Uyarılar', 'Warnings')),
            selected: _warningsOnly,
            onSelected: (v) => setState(() => _warningsOnly = v),
          ),
          const SizedBox(width: 8),
          if (_logs.isNotEmpty)
            IconButton(
              icon: const Icon(Icons.delete_sweep_outlined),
              tooltip: 'Temizle',
              onPressed: _clearLogs,
            ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : visible.isEmpty
              ? Center(
                  child: Text(
                    l10n.tr(
                      'Henüz güvenlik olayı kaydedilmemiş.',
                      'No security events recorded yet.',
                    ),
                    style: TextStyle(color: theme.hintColor),
                  ),
                )
              : Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 760),
                    child: ListView.separated(
                      padding: const EdgeInsets.all(16),
                      itemCount: visible.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 8),
                      itemBuilder: (ctx, i) {
                        final entry = visible[i];
                        final color = entry.isWarning
                            ? Colors.orangeAccent
                            : Colors.indigoAccent;
                        return Card(
                          child: ListTile(
                            leading: CircleAvatar(
                              backgroundColor: color.withValues(alpha: 0.14),
                              child: Icon(_iconFor(entry.type), color: color),
                            ),
                            title: Text(entry.detail),
                            subtitle: Text(
                              fmt.format(entry.timestamp.toLocal()),
                              style: TextStyle(
                                fontSize: 12,
                                color: theme.hintColor,
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ),
    );
  }
}
