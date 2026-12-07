import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../l10n/app_localizations.dart';
import '../models/connected_device.dart';
import '../providers/auth_provider.dart';

class ConnectedDevicesScreen extends StatefulWidget {
  const ConnectedDevicesScreen({super.key});

  @override
  State<ConnectedDevicesScreen> createState() => _ConnectedDevicesScreenState();
}

class _ConnectedDevicesScreenState extends State<ConnectedDevicesScreen> {
  bool _loading = true;
  bool _busyAction = false;
  bool _tableUnavailable = false;
  String? _error;
  List<ConnectedDevice> _devices = const [];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadDevices());
  }

  Future<void> _loadDevices() async {
    if (!mounted) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final auth = context.read<AuthProvider>();
      final result = await auth.fetchConnectedDevices();
      if (!mounted) return;
      setState(() {
        _devices = result.devices;
        _tableUnavailable = result.tableUnavailable;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString().replaceFirst('Exception: ', '');
        _loading = false;
      });
    }
  }

  IconData _iconForPlatform(String platform) {
    switch (platform.toLowerCase()) {
      case 'macos':
        return Icons.laptop_mac_rounded;
      case 'windows':
        return Icons.desktop_windows_rounded;
      case 'linux':
        return Icons.computer_rounded;
      case 'android':
        return Icons.phone_android_rounded;
      case 'ios':
        return Icons.phone_iphone_rounded;
      case 'web':
        return Icons.public_rounded;
      default:
        return Icons.devices_other_rounded;
    }
  }

  String _platformLabel(String platform) {
    switch (platform.toLowerCase()) {
      case 'macos':
        return 'macOS';
      case 'windows':
        return 'Windows';
      case 'linux':
        return 'Linux';
      case 'android':
        return 'Android';
      case 'ios':
        return 'iOS';
      case 'web':
        return 'Web';
      default:
        return platform.isEmpty ? 'MultiPad' : platform;
    }
  }

  String _formatLastSeen(DateTime dt, AppLocalizations l10n) {
    final local = dt.toLocal();
    final diff = DateTime.now().difference(local);
    if (diff.inMinutes < 2) {
      return l10n.tr('Şimdi aktif', 'Active now');
    }
    if (diff.inHours < 1) {
      return l10n.tr(
        '${diff.inMinutes} dk önce',
        '${diff.inMinutes}m ago',
      );
    }
    if (diff.inDays < 1) {
      return l10n.tr(
        '${diff.inHours} sa önce',
        '${diff.inHours}h ago',
      );
    }
    return DateFormat('dd.MM.yyyy HH:mm').format(local);
  }

  Future<void> _confirmRevokeSingle(ConnectedDevice device) async {
    final l10n = context.l10n;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l10n.tr('Cihazdan Çıkış Yap', 'Sign Out Device')),
        content: Text(
          l10n.tr(
            '"${device.deviceName}" cihazının bulut oturumu sonlandırılsın mı?',
            'Sign out "${device.deviceName}" from your cloud vault?',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.redAccent),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(l10n.logout),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _busyAction = true);
    final auth = context.read<AuthProvider>();
    final messenger = ScaffoldMessenger.of(context);
    final ok = await auth.revokeSpecificDevice(device.deviceId);
    if (!mounted) return;
    setState(() => _busyAction = false);

    messenger.showSnackBar(
      SnackBar(
        content: Text(
          ok
              ? l10n.tr(
                  '"${device.deviceName}" oturumu kapatıldı.',
                  'Signed out "${device.deviceName}".',
                )
              : (auth.errorMessage ?? l10n.tr('İşlem başarısız.', 'Action failed.')),
        ),
      ),
    );
    if (ok && auth.isUnlocked) {
      await _loadDevices();
    }
  }

  Future<void> _confirmSignOutOthers() async {
    final l10n = context.l10n;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
          l10n.tr(
            'Diğer Tüm Cihazlardan Çıkış Yap',
            'Sign Out All Other Devices',
          ),
        ),
        content: Text(
          l10n.tr(
            'Bu cihaz hariç bağlı tüm diğer cihazların oturumları kapatılacak. Devam edilsin mi?',
            'All other connected devices except this one will be signed out. Continue?',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.redAccent),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(l10n.confirm),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _busyAction = true);
    final auth = context.read<AuthProvider>();
    final messenger = ScaffoldMessenger.of(context);
    final ok = await auth.signOutOtherDevices();
    if (!mounted) return;
    setState(() => _busyAction = false);

    messenger.showSnackBar(
      SnackBar(
        content: Text(
          ok
              ? l10n.tr(
                  'Diğer tüm cihaz oturumları kapatıldı.',
                  'Signed out all other devices.',
                )
              : (auth.errorMessage ?? l10n.tr('İşlem başarısız.', 'Action failed.')),
        ),
      ),
    );
    if (ok) {
      await _loadDevices();
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final otherDevicesCount = _devices.where((d) => !d.isCurrentDevice).length;

    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.tr('Bağlı Cihazlar', 'Connected Devices')),
        actions: [
          IconButton(
            tooltip: l10n.tr('Yenile', 'Refresh'),
            icon: const Icon(Icons.refresh_rounded),
            onPressed: (_loading || _busyAction) ? null : _loadDevices,
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.cloud_off_rounded,
                          size: 48,
                          color: theme.colorScheme.outline,
                        ),
                        const SizedBox(height: 12),
                        Text(
                          _error!,
                          textAlign: TextAlign.center,
                          style: theme.textTheme.bodyMedium,
                        ),
                        const SizedBox(height: 16),
                        FilledButton.icon(
                          onPressed: _loadDevices,
                          icon: const Icon(Icons.refresh_rounded),
                          label: Text(l10n.tr('Tekrar Dene', 'Retry')),
                        ),
                      ],
                    ),
                  ),
                )
              : ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    if (_tableUnavailable)
                      Card(
                        child: Padding(
                          padding: const EdgeInsets.all(16),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Icon(
                                Icons.info_outline_rounded,
                                color: theme.colorScheme.primary,
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Text(
                                  l10n.tr(
                                    'Cihaz bazlı liste için Supabase şemasını (user_devices) güncelleyin. Diğer tüm cihazlardan çıkış yapma seçeneğini yine de kullanabilirsiniz.',
                                    'Update your Supabase schema (user_devices) to list individual devices. You can still sign out all other devices below.',
                                  ),
                                  style: theme.textTheme.bodySmall,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    if (!_tableUnavailable && _devices.isEmpty)
                      Card(
                        child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: Column(
                            children: [
                              Icon(
                                Icons.devices_rounded,
                                size: 42,
                                color: theme.colorScheme.outline,
                              ),
                              const SizedBox(height: 10),
                              Text(
                                l10n.tr(
                                  'Kayıtlı aktif cihaz bulunamadı.',
                                  'No registered active devices found.',
                                ),
                                textAlign: TextAlign.center,
                                style: theme.textTheme.bodyMedium,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ..._devices.map((device) {
                      final metaParts = <String>[
                        _platformLabel(device.platform),
                        if (device.appVersion.isNotEmpty)
                          'v${device.appVersion}',
                        _formatLastSeen(device.lastSeenAt, l10n),
                      ];
                      return Card(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 12,
                          ),
                          child: Row(
                            children: [
                              Container(
                                width: 42,
                                height: 42,
                                decoration: BoxDecoration(
                                  color: device.isCurrentDevice
                                      ? theme.colorScheme.primaryContainer
                                      : theme.colorScheme.surfaceContainerHigh,
                                  borderRadius: BorderRadius.circular(12),
                                ),
                                child: Icon(
                                  _iconForPlatform(device.platform),
                                  color: device.isCurrentDevice
                                      ? theme.colorScheme.primary
                                      : theme.colorScheme.onSurfaceVariant,
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Wrap(
                                      spacing: 8,
                                      runSpacing: 4,
                                      crossAxisAlignment:
                                          WrapCrossAlignment.center,
                                      children: [
                                        Text(
                                          device.deviceName,
                                          style: theme.textTheme.titleSmall
                                              ?.copyWith(
                                            color: theme.colorScheme.onSurface,
                                            fontWeight: FontWeight.w700,
                                          ),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                        if (device.isCurrentDevice)
                                          Container(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 8,
                                              vertical: 2,
                                            ),
                                            decoration: BoxDecoration(
                                              color: theme
                                                  .colorScheme.primaryContainer,
                                              borderRadius:
                                                  BorderRadius.circular(99),
                                            ),
                                            child: Text(
                                              l10n.tr(
                                                'Bu Cihaz',
                                                'This Device',
                                              ),
                                              style: theme.textTheme.labelSmall
                                                  ?.copyWith(
                                                color: theme.colorScheme
                                                    .onPrimaryContainer,
                                                fontWeight: FontWeight.w700,
                                              ),
                                            ),
                                          ),
                                      ],
                                    ),
                                    const SizedBox(height: 3),
                                    Text(
                                      metaParts.join(' • '),
                                      style: theme.textTheme.bodySmall,
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ],
                                ),
                              ),
                              if (!device.isCurrentDevice) ...[
                                const SizedBox(width: 8),
                                OutlinedButton(
                                  onPressed: _busyAction
                                      ? null
                                      : () => _confirmRevokeSingle(device),
                                  style: OutlinedButton.styleFrom(
                                    foregroundColor: Colors.redAccent,
                                    side: BorderSide(
                                      color: Colors.redAccent
                                          .withValues(alpha: 0.5),
                                    ),
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 12,
                                      vertical: 8,
                                    ),
                                  ),
                                  child: Text(l10n.logout),
                                ),
                              ],
                            ],
                          ),
                        ),
                      );
                    }),
                    const SizedBox(height: 12),
                    FilledButton.tonalIcon(
                      onPressed: (_busyAction ||
                              (!_tableUnavailable && otherDevicesCount == 0))
                          ? null
                          : _confirmSignOutOthers,
                      style: FilledButton.styleFrom(
                        foregroundColor: Colors.redAccent,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 14,
                        ),
                      ),
                      icon: const Icon(Icons.logout_rounded),
                      label: Text(
                        l10n.tr(
                          'Diğer Tüm Cihazlardan Çıkış Yap',
                          'Sign Out All Other Devices',
                        ),
                        textAlign: TextAlign.center,
                      ),
                    ),
                  ],
                ),
    );
  }
}
