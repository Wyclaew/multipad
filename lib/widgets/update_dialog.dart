import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:markdown/markdown.dart' as md;
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../l10n/app_localizations.dart';
import '../providers/auth_provider.dart';
import '../services/native_bridge_service.dart';
import '../services/update_service.dart';

class UpdateDialog extends StatefulWidget {
  final UpdateInfo info;
  @visibleForTesting
  final Future<String> Function(
    ReleaseAsset asset, {
    required bool installImmediately,
    void Function(double progress)? onProgress,
    void Function(String status)? onStatus,
  })? installExecutor;

  const UpdateDialog({
    super.key,
    required this.info,
    this.installExecutor,
  });

  /// Displays the standalone responsive UpdateDialog.
  static Future<void> show(BuildContext context, UpdateInfo info) {
    return showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => UpdateDialog(info: info),
    );
  }

  @override
  State<UpdateDialog> createState() => _UpdateDialogState();
}

class _UpdateDialogState extends State<UpdateDialog> {
  bool _downloading = false;
  bool _installing = false;
  double _progress = 0.0;
  String? _statusMessage;
  String? _errorMessage;
  bool _isReadyToInstall = false;
  bool _permissionRequired = false;
  final ScrollController _scrollController = ScrollController();

  bool get _isBusy => _downloading || _installing;

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  AuthProvider? _tryReadAuth(BuildContext context) {
    try {
      return context.read<AuthProvider?>();
    } catch (_) {
      return null;
    }
  }

  Future<void> _openExternalUrl(String rawUrl) async {
    final uri = Uri.tryParse(rawUrl.trim());
    if (uri == null ||
        (uri.scheme != 'https' && uri.scheme != 'http') ||
        uri.host.isEmpty) {
      return;
    }
    final auth = _tryReadAuth(context);
    if (auth != null) {
      await auth.runWithoutAutoLockUntilResumed(
        () => launchUrl(uri, mode: LaunchMode.externalApplication),
      );
    } else {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    }
  }

  Future<void> _startDownload() async {
    if (_isBusy) return;
    final asset = widget.info.platformAsset;
    if (asset == null) return;

    setState(() {
      _downloading = true;
      _progress = 0.0;
      _errorMessage = null;
      _permissionRequired = false;
      _statusMessage = context.l10n.tr(
        'İndirme hazırlanıyor...',
        'Preparing download...',
      );
    });

    try {
      Future<String> action() {
        final executor = widget.installExecutor;
        if (executor != null) {
          return executor(
            asset,
            installImmediately: false,
            onProgress: (p) {
              if (mounted) setState(() => _progress = p);
            },
            onStatus: (s) {
              if (mounted) setState(() => _statusMessage = s);
            },
          );
        }
        return UpdateService.downloadAndInstall(
          asset,
          inPlace: true,
          installImmediately: false,
          onProgress: (p) {
            if (mounted) setState(() => _progress = p);
          },
          onStatus: (s) {
            if (mounted) setState(() => _statusMessage = s);
          },
        );
      }

      final auth = _tryReadAuth(context);
      if (auth != null) {
        await auth.runWithoutAutoLockUntilResumed(action);
      } else {
        await action();
      }

      if (!mounted) return;
      setState(() {
        _downloading = false;
        _isReadyToInstall = true;
        _progress = 1.0;
        _statusMessage = context.l10n.tr(
          'Güncelleme hazır. Kuruluma geçebilirsiniz.',
          'Update ready to install.',
        );
      });
    } catch (e) {
      if (!mounted) return;
      final errStr = e.toString();
      final isPerm = errStr.contains('PERMISSION_REQUIRED') ||
          (e is PlatformException && e.code == 'PERMISSION_REQUIRED');
      setState(() {
        _downloading = false;
        _errorMessage = errStr;
        _permissionRequired = isPerm;
      });
    }
  }

  Future<void> _triggerInstall() async {
    if (_isBusy) return;
    final asset = widget.info.platformAsset;
    if (asset == null) return;

    setState(() {
      _installing = true;
      _errorMessage = null;
      _permissionRequired = false;
      _statusMessage = context.l10n.tr(
        'Kurulum başlatılıyor...',
        'Starting installation...',
      );
    });

    try {
      Future<String> action() {
        final executor = widget.installExecutor;
        if (executor != null) {
          return executor(
            asset,
            installImmediately: true,
            onProgress: (p) {
              if (mounted) setState(() => _progress = p);
            },
            onStatus: (s) {
              if (mounted) setState(() => _statusMessage = s);
            },
          );
        }
        return UpdateService.downloadAndInstall(
          asset,
          inPlace: true,
          installImmediately: true,
          onProgress: (p) {
            if (mounted) setState(() => _progress = p);
          },
          onStatus: (s) {
            if (mounted) setState(() => _statusMessage = s);
          },
        );
      }

      final auth = _tryReadAuth(context);
      final String resultMsg = auth != null
          ? await auth.runWithoutAutoLockUntilResumed(action)
          : await action();

      if (!mounted) return;
      setState(() {
        _installing = false;
        _statusMessage = resultMsg;
      });
    } catch (e) {
      if (!mounted) return;
      final errStr = e.toString();
      final isPerm = errStr.contains('PERMISSION_REQUIRED') ||
          (e is PlatformException && e.code == 'PERMISSION_REQUIRED');
      setState(() {
        _installing = false;
        _errorMessage = errStr;
        _permissionRequired = isPerm;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    final asset = widget.info.platformAsset;
    final hasExpectedSha =
        asset?.expectedSha256 != null && asset!.expectedSha256!.isNotEmpty;
    final screenSize = MediaQuery.sizeOf(context);
    final isNarrow = screenSize.width < 400;
    final hPad = isNarrow ? 16.0 : 24.0;
    final isDark = theme.brightness == Brightness.dark;

    return AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
      insetPadding: EdgeInsets.symmetric(
        horizontal: isNarrow ? 14 : 40,
        vertical: 20,
      ),
      titlePadding: EdgeInsets.fromLTRB(hPad, isNarrow ? 18 : 22, hPad, 10),
      contentPadding: EdgeInsets.symmetric(horizontal: hPad, vertical: 6),
      actionsPadding: EdgeInsets.fromLTRB(hPad, 10, hPad, isNarrow ? 14 : 18),
      actionsOverflowButtonSpacing: 8,
      title: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Container(
            width: 42,
            height: 42,
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  theme.colorScheme.primary.withValues(alpha: 0.2),
                  theme.colorScheme.primaryContainer,
                ],
              ),
              borderRadius: BorderRadius.circular(13),
            ),
            child: Icon(
              Icons.auto_awesome_rounded,
              color: theme.colorScheme.primary,
              size: 22,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  l10n.tr('Yeni Sürüm Mevcut', 'Update Available'),
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                    letterSpacing: -0.2,
                  ),
                ),
                const SizedBox(height: 4),
                Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 6,
                  runSpacing: 4,
                  children: [
                    Text(
                      widget.info.currentVersion,
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                    Icon(
                      Icons.arrow_forward_rounded,
                      size: 13,
                      color: theme.colorScheme.primary,
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: theme.colorScheme.primaryContainer,
                        borderRadius: BorderRadius.circular(99),
                      ),
                      child: Text(
                        widget.info.latestVersion,
                        style: theme.textTheme.labelMedium?.copyWith(
                          color: theme.colorScheme.onPrimaryContainer,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
      content: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: 480,
          minWidth: isNarrow ? 0 : 300,
        ),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (asset != null) ...[
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    if (asset.size > 0)
                      _MetaBadge(
                        icon: Icons.download_for_offline_outlined,
                        label:
                            '${(asset.size / (1024 * 1024)).toStringAsFixed(1)} MB',
                        backgroundColor: theme.colorScheme.surfaceContainerHigh,
                        foregroundColor: theme.colorScheme.onSurfaceVariant,
                      ),
                    _MetaBadge(
                      icon: hasExpectedSha
                          ? (_isReadyToInstall
                              ? Icons.verified_user_rounded
                              : Icons.verified_outlined)
                          : Icons.info_outline_rounded,
                      label: !hasExpectedSha
                          ? l10n.tr('SHA-256 Özeti Yok', 'No SHA-256 Digest')
                          : _isReadyToInstall
                              ? l10n.tr('SHA-256 Doğrulandı', 'SHA-256 Verified')
                              : asset.isSignatureVerified
                                  ? l10n.tr(
                                      'İmzalı SHA-256 Hazır',
                                      'Signed SHA-256 Ready',
                                    )
                                  : l10n.tr(
                                      'SHA-256 Doğrulaması Hazır',
                                      'SHA-256 Check Ready',
                                    ),
                      backgroundColor: hasExpectedSha
                          ? Colors.green.withValues(alpha: isDark ? 0.16 : 0.1)
                          : Colors.orange.withValues(alpha: isDark ? 0.16 : 0.1),
                      foregroundColor: hasExpectedSha
                          ? (isDark
                              ? Colors.green.shade300
                              : Colors.green.shade800)
                          : (isDark
                              ? Colors.orange.shade300
                              : Colors.orange.shade800),
                      borderColor: hasExpectedSha
                          ? Colors.green.withValues(alpha: 0.35)
                          : Colors.orange.withValues(alpha: 0.35),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
              ],

              // Formatted Markdown Patch Notes
              if (widget.info.releaseNotes.trim().isNotEmpty) ...[
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Text(
                    l10n.tr('Yama Notları', "What's New"),
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                      fontWeight: FontWeight.w600,
                      letterSpacing: 0.2,
                    ),
                  ),
                ),
                Container(
                  width: double.infinity,
                  constraints: BoxConstraints(
                    maxHeight: isNarrow ? 175 : 240,
                  ),
                  padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.surfaceContainerLow,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: theme.colorScheme.outlineVariant
                          .withValues(alpha: 0.5),
                    ),
                  ),
                  child: Scrollbar(
                    controller: _scrollController,
                    thumbVisibility: true,
                    child: SingleChildScrollView(
                      controller: _scrollController,
                      padding: const EdgeInsets.only(right: 6),
                      child: ReleaseNotesMarkdownView(
                        markdown: widget.info.releaseNotes,
                        onOpenLink: _openExternalUrl,
                      ),
                    ),
                  ),
                ),
              ],

              // Download / Installation Progress Bar & Status
              if (_downloading || _progress > 0) ...[
                const SizedBox(height: 14),
                ClipRRect(
                  borderRadius: BorderRadius.circular(99),
                  child: LinearProgressIndicator(
                    value: _progress > 0 ? _progress : null,
                    minHeight: 6,
                  ),
                ),
                const SizedBox(height: 6),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Expanded(
                      child: Text(
                        _statusMessage ??
                            l10n.tr('İndiriliyor...', 'Downloading...'),
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: _isReadyToInstall
                              ? Colors.green
                              : theme.colorScheme.onSurfaceVariant,
                          fontWeight: _isReadyToInstall
                              ? FontWeight.w600
                              : FontWeight.normal,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    if (_downloading && _progress > 0) ...[
                      const SizedBox(width: 8),
                      Text(
                        '${(_progress * 100).toStringAsFixed(0)}%',
                        style: theme.textTheme.labelSmall?.copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ],
                  ],
                ),
              ],

              // Android Unknown Sources Permission Banner
              if (_permissionRequired) ...[
                const SizedBox(height: 12),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color:
                        theme.colorScheme.errorContainer.withValues(alpha: 0.6),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: theme.colorScheme.error.withValues(alpha: 0.4),
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(
                            Icons.security_update_warning_rounded,
                            size: 18,
                            color: theme.colorScheme.error,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              l10n.tr(
                                'Yükleme İzni Gerekli',
                                'Install Permission Required',
                              ),
                              style: theme.textTheme.labelMedium?.copyWith(
                                color: theme.colorScheme.error,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Text(
                        l10n.tr(
                          'Güncellemeleri yüklemek için "Bilinmeyen uygulamaları yükle" iznini açıp tekrar deneyin.',
                          'Allow "Install unknown apps" in Settings, then retry installation.',
                        ),
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onErrorContainer,
                        ),
                      ),
                      const SizedBox(height: 8),
                      SizedBox(
                        width: double.infinity,
                        child: Wrap(
                          alignment: WrapAlignment.end,
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            OutlinedButton(
                              onPressed: () async {
                                final auth = _tryReadAuth(context);
                                if (auth != null) {
                                  await auth.runWithoutAutoLockUntilResumed(
                                    () => NativeBridgeService
                                        .openUnknownAppSourcesSettings(),
                                  );
                                } else {
                                  await NativeBridgeService
                                      .openUnknownAppSourcesSettings();
                                }
                              },
                              child: Text(
                                l10n.tr('Ayarları Aç', 'Open Settings'),
                              ),
                            ),
                            FilledButton(
                              onPressed: _isBusy ? null : _triggerInstall,
                              child: Text(
                                l10n.tr('Tekrar Dene', 'Retry'),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ] else if (_errorMessage != null) ...[
                const SizedBox(height: 10),
                Text(
                  _errorMessage!,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.error,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _isBusy ? null : () => Navigator.of(context).pop(),
          child: Text(l10n.close),
        ),
        TextButton.icon(
          onPressed: () => _openExternalUrl(widget.info.htmlUrl),
          icon: const Icon(Icons.open_in_new_rounded, size: 15),
          label: Text(
            l10n.tr('GitHub Sürüm Notları', 'GitHub Release'),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        if (asset != null)
          FilledButton.icon(
            onPressed: _isBusy
                ? null
                : (_isReadyToInstall ? _triggerInstall : _startDownload),
            icon: _isBusy
                ? const SizedBox(
                    width: 15,
                    height: 15,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Colors.white,
                    ),
                  )
                : Icon(
                    _isReadyToInstall
                        ? (Platform.isAndroid
                            ? Icons.system_update_rounded
                            : Icons.restart_alt_rounded)
                        : Icons.download_rounded,
                    size: 18,
                  ),
            label: Text(
              _downloading
                  ? l10n.tr('İndiriliyor...', 'Downloading...')
                  : _installing
                      ? l10n.tr('Kuruluyor...', 'Installing...')
                      : (_isReadyToInstall
                          ? (Platform.isAndroid
                              ? l10n.tr('Yükle', 'Install')
                              : l10n.tr(
                                  'Yükle ve Yeniden Başlat',
                                  'Install & Relaunch',
                                ))
                          : l10n.tr('İndir & Hazırla', 'Download & Prepare')),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
      ],
    );
  }
}

class _MetaBadge extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color backgroundColor;
  final Color foregroundColor;
  final Color? borderColor;

  const _MetaBadge({
    required this.icon,
    required this.label,
    required this.backgroundColor,
    required this.foregroundColor,
    this.borderColor,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: backgroundColor,
        borderRadius: BorderRadius.circular(8),
        border: borderColor != null ? Border.all(color: borderColor!) : null,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13, color: foregroundColor),
          const SizedBox(width: 5),
          Flexible(
            child: Text(
              label,
              style: Theme.of(context).textTheme.labelSmall?.copyWith(
                    color: foregroundColor,
                    fontWeight: FontWeight.w600,
                  ),
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }
}

/// Renders GitHub-flavored Markdown release notes cleanly using `package:markdown`.
class ReleaseNotesMarkdownView extends StatefulWidget {
  final String markdown;
  final void Function(String url)? onOpenLink;

  const ReleaseNotesMarkdownView({
    super.key,
    required this.markdown,
    this.onOpenLink,
  });

  @override
  State<ReleaseNotesMarkdownView> createState() =>
      _ReleaseNotesMarkdownViewState();
}

class _ReleaseNotesMarkdownViewState extends State<ReleaseNotesMarkdownView> {
  final List<TapGestureRecognizer> _recognizers = [];

  @override
  void dispose() {
    _clearRecognizers();
    super.dispose();
  }

  void _clearRecognizers() {
    for (final r in _recognizers) {
      r.dispose();
    }
    _recognizers.clear();
  }

  @override
  Widget build(BuildContext context) {
    _clearRecognizers();
    final cleaned = widget.markdown.replaceAll('\r\n', '\n').trim();
    if (cleaned.isEmpty) {
      return const SizedBox.shrink();
    }

    final doc = md.Document(extensionSet: md.ExtensionSet.gitHubFlavored);
    final nodes = doc.parseLines(cleaned.split('\n'));

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (int i = 0; i < nodes.length; i++)
          _buildBlockNode(context, nodes[i], isFirst: i == 0),
      ],
    );
  }

  Widget _buildBlockNode(
    BuildContext context,
    md.Node node, {
    bool isFirst = false,
  }) {
    final theme = Theme.of(context);
    final baseBodyStyle = theme.textTheme.bodySmall?.copyWith(
          color: theme.colorScheme.onSurface,
          height: 1.48,
          fontSize: 13,
        ) ??
        const TextStyle(fontSize: 13, height: 1.48);

    if (node is md.Text) {
      final t = node.text.trim();
      if (t.isEmpty) return const SizedBox.shrink();
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Text(t, style: baseBodyStyle),
      );
    }
    if (node is! md.Element) {
      return const SizedBox.shrink();
    }

    switch (node.tag) {
      case 'h1':
      case 'h2':
      case 'h3':
      case 'h4':
      case 'h5':
      case 'h6':
        final level = int.tryParse(node.tag.substring(1)) ?? 3;
        final fontSize = switch (level) {
          1 => 16.0,
          2 => 14.5,
          3 => 13.5,
          _ => 13.0,
        };
        return Padding(
          padding: EdgeInsets.only(top: isFirst ? 0 : 10, bottom: 4),
          child: Text.rich(
            TextSpan(
              children: _buildInlineSpans(
                context,
                node.children ?? const [],
                inheritedStyle: theme.textTheme.titleSmall?.copyWith(
                  fontSize: fontSize,
                  fontWeight: FontWeight.w700,
                  color: level <= 2
                      ? theme.colorScheme.primary
                      : theme.colorScheme.onSurface,
                  height: 1.3,
                ),
              ),
            ),
          ),
        );
      case 'p':
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: Text.rich(
            TextSpan(
              children: _buildInlineSpans(
                context,
                node.children ?? const [],
                inheritedStyle: baseBodyStyle,
              ),
            ),
          ),
        );
      case 'ul':
      case 'ol':
        final items =
            (node.children ?? const []).whereType<md.Element>().toList();
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: List.generate(items.length, (idx) {
              final marker = node.tag == 'ol' ? '${idx + 1}.' : '•';
              return _buildListItem(
                context,
                items[idx],
                marker: marker,
                baseStyle: baseBodyStyle,
              );
            }),
          ),
        );
      case 'blockquote':
        return Container(
          margin: const EdgeInsets.symmetric(vertical: 5),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            border: Border(
              left: BorderSide(color: theme.colorScheme.primary, width: 3),
            ),
            color: theme.colorScheme.primary.withValues(alpha: 0.06),
            borderRadius: const BorderRadius.horizontal(
              right: Radius.circular(6),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: (node.children ?? const [])
                .map((c) => _buildBlockNode(context, c))
                .toList(),
          ),
        );
      case 'pre':
        return Container(
          margin: const EdgeInsets.symmetric(vertical: 5),
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: theme.colorScheme.surfaceContainerHighest
                .withValues(alpha: 0.8),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Text(
            node.textContent.trimRight(),
            style: TextStyle(
              fontFamily: 'monospace',
              fontSize: 12,
              height: 1.4,
              color: theme.colorScheme.onSurface,
            ),
          ),
        );
      case 'hr':
        return const Padding(
          padding: EdgeInsets.symmetric(vertical: 8),
          child: Divider(height: 1),
        );
      default:
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: Text.rich(
            TextSpan(
              children: _buildInlineSpans(
                context,
                node.children ?? const [],
                inheritedStyle: baseBodyStyle,
              ),
            ),
          ),
        );
    }
  }

  Widget _buildListItem(
    BuildContext context,
    md.Element li, {
    required String marker,
    required TextStyle baseStyle,
  }) {
    final theme = Theme.of(context);
    final children = li.children ?? const [];
    final inlineNodes = <md.Node>[];
    final nestedBlockWidgets = <Widget>[];

    for (final child in children) {
      if (child is md.Element &&
          (child.tag == 'ul' || child.tag == 'ol' || child.tag == 'pre')) {
        nestedBlockWidgets.add(_buildBlockNode(context, child));
      } else if (child is md.Element && child.tag == 'p') {
        inlineNodes.addAll(child.children ?? const []);
      } else {
        inlineNodes.add(child);
      }
    }

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2.5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 18,
            child: Text(
              marker,
              style: baseStyle.copyWith(
                fontWeight: FontWeight.w700,
                color: theme.colorScheme.primary,
              ),
            ),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (inlineNodes.isNotEmpty)
                  Text.rich(
                    TextSpan(
                      children: _buildInlineSpans(
                        context,
                        inlineNodes,
                        inheritedStyle: baseStyle,
                      ),
                    ),
                  ),
                ...nestedBlockWidgets,
              ],
            ),
          ),
        ],
      ),
    );
  }

  List<InlineSpan> _buildInlineSpans(
    BuildContext context,
    List<md.Node> nodes, {
    TextStyle? inheritedStyle,
  }) {
    final theme = Theme.of(context);
    final spans = <InlineSpan>[];

    for (final node in nodes) {
      if (node is md.Text) {
        spans.add(TextSpan(text: node.text, style: inheritedStyle));
      } else if (node is md.Element) {
        final style = inheritedStyle ?? const TextStyle();
        switch (node.tag) {
          case 'strong':
            spans.addAll(
              _buildInlineSpans(
                context,
                node.children ?? const [],
                inheritedStyle: style.copyWith(fontWeight: FontWeight.w700),
              ),
            );
            break;
          case 'em':
            spans.addAll(
              _buildInlineSpans(
                context,
                node.children ?? const [],
                inheritedStyle: style.copyWith(fontStyle: FontStyle.italic),
              ),
            );
            break;
          case 'del':
            spans.addAll(
              _buildInlineSpans(
                context,
                node.children ?? const [],
                inheritedStyle:
                    style.copyWith(decoration: TextDecoration.lineThrough),
              ),
            );
            break;
          case 'code':
            spans.add(
              TextSpan(
                text: ' ${node.textContent} ',
                style: style.copyWith(
                  fontFamily: 'monospace',
                  fontSize: (style.fontSize ?? 13) - 1,
                  backgroundColor: theme.colorScheme.surfaceContainerHighest,
                  color: theme.colorScheme.primary,
                ),
              ),
            );
            break;
          case 'a':
            final href = node.attributes['href'] ?? '';
            TapGestureRecognizer? recognizer;
            if (href.isNotEmpty && widget.onOpenLink != null) {
              recognizer = TapGestureRecognizer()
                ..onTap = () => widget.onOpenLink!(href);
              _recognizers.add(recognizer);
            }
            spans.add(
              TextSpan(
                text: node.textContent,
                recognizer: recognizer,
                style: style.copyWith(
                  color: theme.colorScheme.primary,
                  decoration: TextDecoration.underline,
                ),
              ),
            );
            break;
          case 'br':
            spans.add(const TextSpan(text: '\n'));
            break;
          default:
            spans.addAll(
              _buildInlineSpans(
                context,
                node.children ?? const [],
                inheritedStyle: style,
              ),
            );
            break;
        }
      }
    }
    return spans;
  }
}
