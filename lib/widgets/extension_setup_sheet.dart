import 'dart:async';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:multipad/l10n/app_localizations.dart';
import 'package:multipad/services/browser_bridge_service.dart';
import 'package:multipad/services/clipboard_service.dart';
import 'package:multipad/services/extension_installer_service.dart';

/// Self-contained modal bottom sheet / dialog content for 1-step storeless
/// Firefox extension installation, loopback setup, and pairing diagnostics.
class ExtensionSetupSheet extends StatefulWidget {
  final BrowserBridgeService? bridgeOverride;
  final Future<List<FirefoxInstallation>> Function()? detectFirefoxOverride;
  final Future<ExtensionInstallResult> Function()? installForFirefoxOverride;
  final Future<bool> Function()? installPolicyOverride;
  final Future<bool> Function()? launchDebuggingOverride;
  final Future<bool> Function(Uri uri)? launchUrlOverride;

  const ExtensionSetupSheet({
    super.key,
    this.bridgeOverride,
    this.detectFirefoxOverride,
    this.installForFirefoxOverride,
    this.installPolicyOverride,
    this.launchDebuggingOverride,
    this.launchUrlOverride,
  });

  static Future<void> show(
    BuildContext context, {
    BrowserBridgeService? bridgeOverride,
  }) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (ctx) => Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.of(ctx).viewInsets.bottom,
        ),
        child: SingleChildScrollView(
          child: ExtensionSetupSheet(bridgeOverride: bridgeOverride),
        ),
      ),
    );
  }

  @override
  State<ExtensionSetupSheet> createState() => _ExtensionSetupSheetState();
}

class _ExtensionSetupSheetState extends State<ExtensionSetupSheet> {
  List<FirefoxInstallation> _installations = const [];
  bool _loadingEditions = true;
  bool _busy = false;
  bool _pinCopied = false;
  Timer? _copyTimer;
  String? _statusMessage;
  ExtensionInstallResult? _lastResult;

  BrowserBridgeService? get _bridge =>
      widget.bridgeOverride ?? BrowserBridgeService.instance;

  @override
  void initState() {
    super.initState();
    _bridge?.addListener(_onBridgeChanged);
    _detectEditions();
  }

  @override
  void dispose() {
    _copyTimer?.cancel();
    _bridge?.removeListener(_onBridgeChanged);
    super.dispose();
  }

  void _onBridgeChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _detectEditions() async {
    try {
      final list = await (widget.detectFirefoxOverride?.call() ??
          ExtensionInstallerService.detectFirefoxInstallations());
      if (mounted) {
        setState(() {
          _installations = list;
          _loadingEditions = false;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() => _loadingEditions = false);
      }
    }
  }

  Future<void> _runOneStepInstall() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _statusMessage = null;
    });

    try {
      final result = await (widget.installForFirefoxOverride?.call() ??
          ExtensionInstallerService.installForFirefox(bridge: _bridge));
      if (!mounted) return;
      final l10n = context.l10n;
      setState(() {
        _lastResult = result;
        _busy = false;
        if (result.policyInstalled) {
          _statusMessage = l10n.tr(
            'İlke kaydedildi ve otomatik eşleştirme 2 dakikalığına etkinleştirildi.',
            'Policy saved and auto-pairing armed for 2 minutes.',
          );
        } else if (result.success) {
          _statusMessage = l10n.tr(
            'Manifest yolu panoya kopyalandı ve Firefox açıldı. Otomatik eşleştirme hazır.',
            'Manifest path copied and Firefox opened. Auto-pairing is armed.',
          );
        } else {
          _statusMessage = result.error ??
              l10n.tr(
                'Firefox otomatik başlatılamadı; kurulum sayfasını veya about:debugging yolunu kullanın.',
                'Could not launch Firefox automatically; use the install page or about:debugging.',
              );
        }
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _statusMessage = e.toString();
        });
      }
    }
  }

  Future<void> _openInstallPage(int port) async {
    if (port < 1024 || port > 65535) return;
    final uri = Uri.tryParse('http://127.0.0.1:$port/api/v1/extension/install');
    if (uri == null || uri.scheme != 'http' || uri.host != '127.0.0.1') return;
    _bridge?.armAutoPairing();
    if (widget.launchUrlOverride != null) {
      await widget.launchUrlOverride!(uri);
    } else {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    }
  }

  Future<void> _openDebugging() async {
    _bridge?.armAutoPairing();
    final ok = await (widget.launchDebuggingOverride?.call() ??
        ExtensionInstallerService.launchFirefoxDebugging());
    if (!mounted) return;
    final l10n = context.l10n;
    setState(() {
      _statusMessage = ok
          ? l10n.tr(
              'about:debugging açıldı ve manifest yolu kopyalandı.',
              'Opened about:debugging and copied manifest path.',
            )
          : l10n.tr(
              'Firefox açılamadı; manifest yolu kopyalandı.',
              'Could not open Firefox; manifest path copied.',
            );
    });
  }

  Future<void> _installPolicy() async {
    if (_busy) return;
    setState(() => _busy = true);
    final ok = await (widget.installPolicyOverride?.call() ??
        ExtensionInstallerService.installFirefoxPolicy());
    if (!mounted) return;
    final l10n = context.l10n;
    setState(() {
      _busy = false;
      _statusMessage = ok
          ? l10n.tr(
              'Firefox politikası kaydedildi. Eklentiyi etkinleştirmek için Firefox\'u yeniden başlatın.',
              'Firefox policy saved. Restart Firefox to activate.',
            )
          : l10n.tr(
              'Firefox politikası yazılamadı; about:debugging yöntemini deneyin.',
              'Could not write Firefox policy; try about:debugging.',
            );
    });
  }

  Future<void> _copyPin(String pin) async {
    if (pin.trim().isEmpty || pin == '------') return;
    await ClipboardService.copySecurely(pin, timeoutSeconds: 60);
    _copyTimer?.cancel();
    if (mounted) setState(() => _pinCopied = true);
    _copyTimer = Timer(const Duration(seconds: 2), () {
      if (mounted) setState(() => _pinCopied = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    final bridge = _bridge;

    final isRunning = bridge?.isRunning ?? false;
    final boundPort = (bridge != null && bridge.boundPort > 0)
        ? bridge.boundPort
        : BrowserBridgeService.defaultPort;
    final lastError = bridge?.lastError;
    final pairedCount = bridge?.pairedExtensionCount ?? 0;
    final lastPairedAt = bridge?.lastPairedAt;
    final autoPairArmed = bridge?.isAutoPairArmed ?? false;
    final pairingCode = bridge?.pairingCode ?? '------';

    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.extension_rounded, color: theme.colorScheme.primary),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  l10n.tr(
                    'Firefox Eklenti Kurulumu',
                    'Firefox Extension Setup',
                  ),
                  style: theme.textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              IconButton(
                onPressed: () => Navigator.of(context).maybePop(),
                icon: const Icon(Icons.close),
              ),
            ],
          ),
          const SizedBox(height: 12),

          // Bridge Diagnostics Card
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: theme.colorScheme.surfaceContainerHighest.withValues(
                alpha: 0.4,
              ),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: theme.colorScheme.outlineVariant.withValues(alpha: 0.5),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Chip(
                      key: const ValueKey('setup_sheet_bridge_status_chip'),
                      avatar: Icon(
                        isRunning ? Icons.check_circle : Icons.error_outline,
                        size: 16,
                        color: isRunning ? Colors.green : Colors.orange,
                      ),
                      label: Text(
                        isRunning
                            ? l10n.tr(
                                'Köprü Aktif (127.0.0.1:$boundPort)',
                                'Bridge Running (127.0.0.1:$boundPort)',
                              )
                            : l10n.tr('Köprü Kapalı', 'Bridge Stopped'),
                      ),
                    ),
                    Chip(
                      key: const ValueKey('setup_sheet_paired_count_chip'),
                      label: Text(
                        l10n.tr(
                          'Eşleşen: $pairedCount',
                          'Paired: $pairedCount',
                        ),
                      ),
                    ),
                    if (autoPairArmed)
                      Chip(
                        key: const ValueKey('setup_sheet_autopair_chip'),
                        backgroundColor: Colors.green.withValues(alpha: 0.15),
                        label: Text(
                          l10n.tr(
                            'Otomatik Eşleştirme Hazır',
                            'Auto-Pair Armed',
                          ),
                        ),
                      ),
                  ],
                ),
                if (lastPairedAt != null) ...[
                  const SizedBox(height: 6),
                  Text(
                    l10n.tr(
                      'Son eşleşme: ${lastPairedAt.toLocal().toIso8601String()}',
                      'Last paired: ${lastPairedAt.toLocal().toIso8601String()}',
                    ),
                    style: theme.textTheme.bodySmall,
                  ),
                ],
                if (lastError != null && lastError.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Text(
                    lastError,
                    key: const ValueKey('setup_sheet_last_error'),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.error,
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 12),

          // Detected Firefox Editions
          Text(
            l10n.tr('Algılanan Firefox Sürümleri', 'Detected Firefox Editions'),
            style: theme.textTheme.labelLarge?.copyWith(
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 6),
          if (_loadingEditions)
            const LinearProgressIndicator()
          else if (_installations.isEmpty)
            Text(
              l10n.tr(
                'Standart konumlarda Firefox bulunamadı; yerel kurulum sayfasını veya about:debugging kullanabilirsiniz.',
                'No Firefox installation detected in standard paths; use the local install page or about:debugging.',
              ),
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            )
          else
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: _installations
                  .map(
                    (inst) => Chip(
                      avatar: const Icon(Icons.travel_explore, size: 16),
                      label: Text(
                        inst.supportsUnsignedPolicy
                            ? '${inst.displayName} (Policy)'
                            : inst.displayName,
                      ),
                    ),
                  )
                  .toList(),
            ),
          const SizedBox(height: 16),

          // 1-Click Primary Action
          SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              key: const ValueKey('btn_one_step_firefox_install'),
              onPressed: _busy ? null : _runOneStepInstall,
              icon: _busy
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.bolt_rounded),
              label: Text(
                l10n.tr(
                  'Firefox\'u Kur ve Otomatik Eşleştir',
                  'Install & Auto-Pair Firefox',
                ),
              ),
            ),
          ),
          const SizedBox(height: 10),

          // Secondary Actions
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton.icon(
                key: const ValueKey('btn_open_loopback_install'),
                onPressed: _busy ? null : () => _openInstallPage(boundPort),
                icon: const Icon(Icons.open_in_browser, size: 18),
                label: Text(
                  l10n.tr('Kurulum Sayfasını Aç', 'Open Install Page'),
                ),
              ),
              OutlinedButton.icon(
                key: const ValueKey('btn_open_about_debugging'),
                onPressed: _busy ? null : _openDebugging,
                icon: const Icon(Icons.bug_report_outlined, size: 18),
                label: Text(
                  l10n.tr('about:debugging Aç', 'Open about:debugging'),
                ),
              ),
              OutlinedButton.icon(
                key: const ValueKey('btn_install_firefox_policy'),
                onPressed: _busy ? null : _installPolicy,
                icon: const Icon(Icons.policy_outlined, size: 18),
                label: Text(
                  l10n.tr('Politika Kur', 'Install Policy'),
                ),
              ),
            ],
          ),

          if (_statusMessage != null) ...[
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: theme.colorScheme.primaryContainer.withValues(alpha: 0.4),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                _statusMessage!,
                key: const ValueKey('setup_sheet_status_message'),
                style: theme.textTheme.bodySmall,
              ),
            ),
          ],

          if (_lastResult?.manifestPath != null) ...[
            const SizedBox(height: 8),
            SelectableText(
              _lastResult!.manifestPath!,
              style: theme.textTheme.bodySmall?.copyWith(
                fontFamily: 'monospace',
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],

          const SizedBox(height: 16),

          // Manual 6-digit PIN Fallback
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: theme.colorScheme.surfaceContainerLow,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: theme.colorScheme.outlineVariant.withValues(alpha: 0.4),
              ),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        l10n.tr('Manuel Eşleştirme PIN\'i', 'Manual Pairing PIN'),
                        style: theme.textTheme.labelSmall,
                      ),
                      const SizedBox(height: 4),
                      SelectableText(
                        pairingCode.split('').join(' '),
                        key: const ValueKey('setup_sheet_manual_pin'),
                        style: theme.textTheme.titleLarge?.copyWith(
                          fontFamily: 'monospace',
                          fontWeight: FontWeight.bold,
                          letterSpacing: 4,
                          color: theme.colorScheme.primary,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  key: const ValueKey('setup_sheet_copy_pin_btn'),
                  tooltip: l10n.copy,
                  onPressed: bridge == null || pairingCode == '------'
                      ? null
                      : () => _copyPin(pairingCode),
                  icon: Icon(_pinCopied ? Icons.check : Icons.copy),
                ),
                IconButton(
                  tooltip: l10n.tr('PIN\'i Yenile', 'Regenerate PIN'),
                  onPressed: bridge == null ? null : () => bridge.rotatePairingToken(),
                  icon: const Icon(Icons.refresh),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
