import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/vault_item.dart';
import '../providers/settings_provider.dart';
import '../services/brand_icon_service.dart';

/// Displays a cached website/brand icon for a [VaultItem] (Bitwarden-style)
/// with instant memory cache hits, privacy-hashed disk cache, and clean
/// fallback to a category icon or custom widget.
class VaultItemIcon extends StatefulWidget {
  final VaultItem item;
  final double size;
  final double borderRadius;
  final bool circular;
  final IconData? fallbackIcon;
  final Color? fallbackColor;
  final Widget? fallbackChild;
  final String? totpIssuerOverride;

  const VaultItemIcon({
    super.key,
    required this.item,
    this.size = 42,
    this.borderRadius = 10,
    this.circular = false,
    this.fallbackIcon,
    this.fallbackColor,
    this.fallbackChild,
    this.totpIssuerOverride,
  });

  static IconData defaultIconForType(VaultItemType type) {
    switch (type) {
      case VaultItemType.credential:
        return Icons.key;
      case VaultItemType.card:
        return Icons.credit_card;
      case VaultItemType.secret:
        return Icons.enhanced_encryption;
      case VaultItemType.wifi:
        return Icons.wifi;
      case VaultItemType.identity:
        return Icons.badge_outlined;
      case VaultItemType.license:
        return Icons.verified_user_outlined;
      case VaultItemType.bankAccount:
        return Icons.account_balance;
      case VaultItemType.server:
        return Icons.dns;
      case VaultItemType.database:
        return Icons.storage;
      case VaultItemType.cryptoWallet:
        return Icons.account_balance_wallet;
      case VaultItemType.note:
      case VaultItemType.folder:
        return Icons.description_outlined;
    }
  }

  static Color defaultColorForType(VaultItemType type) {
    switch (type) {
      case VaultItemType.credential:
        return Colors.indigoAccent;
      case VaultItemType.card:
        return Colors.tealAccent.shade700;
      case VaultItemType.secret:
        return Colors.purpleAccent;
      case VaultItemType.wifi:
        return Colors.lightBlueAccent;
      case VaultItemType.identity:
        return Colors.orangeAccent;
      case VaultItemType.license:
        return Colors.greenAccent.shade700;
      case VaultItemType.bankAccount:
        return Colors.tealAccent.shade400;
      case VaultItemType.server:
        return Colors.blueGrey;
      case VaultItemType.database:
        return Colors.cyanAccent.shade700;
      case VaultItemType.cryptoWallet:
        return Colors.amberAccent.shade400;
      case VaultItemType.note:
      case VaultItemType.folder:
        return Colors.amberAccent.shade700;
    }
  }

  @override
  State<VaultItemIcon> createState() => _VaultItemIconState();
}

class _VaultItemIconState extends State<VaultItemIcon> {
  String? _resolvedDomain;
  String? _inFlightDomain;
  Uint8List? _iconBytes;
  bool _lastShowIcons = true;
  bool _lastPowerSaving = false;
  int _loadGeneration = 0;

  @override
  void initState() {
    super.initState();
    _syncDomainAndLoad(showIcons: true, powerSaving: false, allowAsync: false);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final settings = _tryDependOnSettings(context);
    final showIcons = settings?.showWebsiteIcons ?? true;
    final powerSaving = settings?.powerSavingMode ?? false;
    final domain = _computeDomain();

    final needsLoad = domain != _resolvedDomain ||
        showIcons != _lastShowIcons ||
        powerSaving != _lastPowerSaving ||
        (showIcons &&
            domain != null &&
            _iconBytes == null &&
            _inFlightDomain != domain);

    if (needsLoad) {
      _syncDomainAndLoad(
        showIcons: showIcons,
        powerSaving: powerSaving,
        allowAsync: true,
      );
    }
  }

  @override
  void didUpdateWidget(covariant VaultItemIcon oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.item.website != widget.item.website ||
        oldWidget.item.title != widget.item.title ||
        oldWidget.item.totpSecret != widget.item.totpSecret ||
        oldWidget.item.type != widget.item.type ||
        oldWidget.item.bankName != widget.item.bankName ||
        oldWidget.item.productName != widget.item.productName ||
        oldWidget.item.serverHost != widget.item.serverHost ||
        oldWidget.totpIssuerOverride != widget.totpIssuerOverride) {
      final settings = _tryReadSettings(context);
      _syncDomainAndLoad(
        showIcons: settings?.showWebsiteIcons ?? true,
        powerSaving: settings?.powerSavingMode ?? false,
        allowAsync: true,
      );
    }
  }

  SettingsProvider? _tryDependOnSettings(BuildContext context) {
    try {
      return Provider.of<SettingsProvider>(context, listen: true);
    } catch (_) {
      return null;
    }
  }

  SettingsProvider? _tryReadSettings(BuildContext context) {
    try {
      return Provider.of<SettingsProvider>(context, listen: false);
    } catch (_) {
      return null;
    }
  }

  String? _computeDomain() {
    return BrandIconService.extractCanonicalDomainForItem(
      widget.item,
      totpIssuerOverride: widget.totpIssuerOverride,
    );
  }

  void _syncDomainAndLoad({
    required bool showIcons,
    required bool powerSaving,
    required bool allowAsync,
  }) {
    _lastShowIcons = showIcons;
    _lastPowerSaving = powerSaving;
    final domain = _computeDomain();
    _resolvedDomain = domain;
    _loadGeneration++;
    final gen = _loadGeneration;

    if (!showIcons || domain == null) {
      _inFlightDomain = null;
      _iconBytes = null;
      return;
    }

    final memHit = BrandIconService.instance.getMemoryCached(domain);
    if (memHit != null) {
      _inFlightDomain = null;
      _iconBytes = memHit;
      return;
    }

    _iconBytes = null;
    if (!allowAsync) return;

    _inFlightDomain = domain;
    BrandIconService.instance
        .getIconBytes(domain, allowNetwork: !powerSaving)
        .then((bytes) {
      if (!mounted || gen != _loadGeneration) return;
      _inFlightDomain = null;
      if (bytes == null) return;
      setState(() {
        _iconBytes = bytes;
      });
    });
  }

  Widget _buildFallback(BuildContext context) {
    final color =
        widget.fallbackColor ?? VaultItemIcon.defaultColorForType(widget.item.type);
    final icon =
        widget.fallbackIcon ?? VaultItemIcon.defaultIconForType(widget.item.type);

    return Container(
      width: widget.size,
      height: widget.size,
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        shape: widget.circular ? BoxShape.circle : BoxShape.rectangle,
        borderRadius:
            widget.circular ? null : BorderRadius.circular(widget.borderRadius),
      ),
      alignment: Alignment.center,
      child: widget.fallbackChild ??
          Icon(
            icon,
            color: color,
            size: (widget.size * 0.52).clamp(16.0, 28.0),
          ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final bytes = _iconBytes;
    if (!_lastShowIcons || bytes == null) {
      return _buildFallback(context);
    }

    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final pad = (widget.size * 0.14).clamp(4.0, 8.0);
    final imgDim = (widget.size - pad * 2).clamp(16.0, widget.size);

    return Container(
      width: widget.size,
      height: widget.size,
      padding: EdgeInsets.all(pad),
      decoration: BoxDecoration(
        // Neutral light backdrop ensures dark brand logos (GitHub, X, Apple) stay sharp in dark/AMOLED themes.
        color: isDark
            ? Colors.white.withValues(alpha: 0.92)
            : theme.colorScheme.surfaceContainerLow,
        shape: widget.circular ? BoxShape.circle : BoxShape.rectangle,
        borderRadius:
            widget.circular ? null : BorderRadius.circular(widget.borderRadius),
        border: Border.all(
          color: theme.colorScheme.outlineVariant.withValues(alpha: 0.5),
          width: 0.6,
        ),
      ),
      alignment: Alignment.center,
      child: Image.memory(
        bytes,
        width: imgDim,
        height: imgDim,
        fit: BoxFit.contain,
        filterQuality: FilterQuality.medium,
        gaplessPlayback: true,
        errorBuilder: (_, __, ___) => _buildFallback(context),
      ),
    );
  }
}
