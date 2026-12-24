import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import '../l10n/app_localizations.dart';
import '../models/vault_item.dart';
import '../providers/auth_provider.dart';
import '../providers/settings_provider.dart';
import '../providers/vault_provider.dart';
import '../services/browser_bridge_service.dart';
import '../services/clipboard_service.dart';
import '../services/native_bridge_service.dart';
import '../services/totp_service.dart';
import '../services/totp_ticker_service.dart';
import 'vault_item_icon.dart';

class _QuickSearchAction {
  final String label;
  final String value;
  final IconData icon;
  final String tooltip;
  final bool isTotp;

  const _QuickSearchAction({
    required this.label,
    required this.value,
    required this.icon,
    required this.tooltip,
    this.isTotp = false,
  });
}

class QuickSearchDialog extends StatefulWidget {
  final QuickSearchContext? quickSearchContext;
  final bool autoFillSingleMatch;

  const QuickSearchDialog({
    super.key,
    this.quickSearchContext,
    this.autoFillSingleMatch = false,
  });

  static const Set<String> _packageNoiseTokens = {
    'com',
    'org',
    'net',
    'io',
    'co',
    'app',
    'android',
    'mobile',
    'client',
    'ui',
    'lite',
    'free',
    'pro',
    'tr',
    'de',
    'uk',
    'us',
    'gov',
    'edu',
    'www',
    'google',
    'inc',
    'ltd',
  };

  /// Derives strict reverse-DNS candidate domains from an Android package name
  /// (e.g. `com.github.android` -> `github.com`, `tr.com.garanti.cepsubesi` -> `garanti.com.tr`).
  /// Never produces arbitrary substring tokens so `com.evil.pay` cannot match `paypal.com`.
  static List<String> _deriveCandidateDomainsFromPackage(String pkg) {
    final clean = pkg.trim().toLowerCase();
    if (clean.isEmpty || !clean.contains('.')) return const [];
    final segments = clean.split('.');
    if (segments.length < 2) return const [];

    final tld = segments[0];
    if (!RegExp(r'^[a-z]{2,6}$').hasMatch(tld)) return const [];

    final candidates = <String>[];
    final second = segments[1];
    if (RegExp(r'^[a-z0-9][a-z0-9-]{0,61}[a-z0-9]?$').hasMatch(second) &&
        second.length >= 2) {
      final twoLabel = '$second.$tld';
      final twoLabelRoot = BrowserBridgeService.extractETldPlusOne(twoLabel);
      if (twoLabelRoot.isNotEmpty &&
          !_packageNoiseTokens.contains(second)) {
        candidates.add(twoLabel);
      } else if (twoLabelRoot.isEmpty && segments.length >= 3) {
        // Multi-part public suffix like tr.com.<brand> -> <brand>.com.tr
        final third = segments[2];
        if (RegExp(r'^[a-z0-9][a-z0-9-]{0,61}[a-z0-9]?$').hasMatch(third) &&
            third.length >= 2 &&
            !_packageNoiseTokens.contains(third)) {
          final threeLabel = '$third.$second.$tld';
          if (BrowserBridgeService.extractETldPlusOne(threeLabel).isNotEmpty) {
            candidates.add(threeLabel);
          }
        }
      }
    }
    return candidates;
  }

  /// Computes a match priority score for [item] against [ctx].
  /// Lower score = stronger match (`<= 3` means a strong context match; `>= 99` means no match).
  static int contextMatchScore(VaultItem item, QuickSearchContext ctx) {
    if (item.isDeleted || item.isTrash) return 999;

    int best = 999;
    final dom = ctx.domain?.trim() ?? '';
    if (dom.isNotEmpty) {
      if (item.website.trim().isNotEmpty &&
          BrowserBridgeService.isDomainMatch(dom, item.website)) {
        final p = BrowserBridgeService.matchPriority(dom, item.website);
        if (p < best) best = p;
      }
      for (final field in item.customFields) {
        if (field.isHidden || field.value.trim().isEmpty) continue;
        if (BrowserBridgeService.isDomainMatch(dom, field.value)) {
          final p = BrowserBridgeService.matchPriority(dom, field.value);
          if (p < best) best = p;
        }
      }
    }

    final pkg = ctx.packageName?.toLowerCase().trim() ?? '';
    if (pkg.isNotEmpty) {
      // Exact Android package binding (e.g. androidapp://com.example.app or exact package)
      final webLower = item.website.trim().toLowerCase();
      if (webLower == pkg ||
          webLower == 'androidapp://$pkg' ||
          webLower == 'android://$pkg') {
        if (0 < best) best = 0;
      }
      for (final field in item.customFields) {
        if (field.isHidden) continue;
        final valLower = field.value.toLowerCase().trim();
        if (valLower == pkg ||
            valLower == 'androidapp://$pkg' ||
            valLower == 'android://$pkg') {
          if (0 < best) best = 0;
        }
      }

      // Only derive reverse-DNS domain equivalence for native apps without a web domain
      // so a browser's package name (e.g. org.mozilla.firefox) never matches vendor logins
      // on unrelated websites.
      if (dom.isEmpty) {
        final derivedDomains = _deriveCandidateDomainsFromPackage(pkg);
        for (final candidateDomain in derivedDomains) {
          if (item.website.trim().isNotEmpty &&
              BrowserBridgeService.isDomainMatch(candidateDomain, item.website)) {
            final p = BrowserBridgeService.matchPriority(
              candidateDomain,
              item.website,
            );
            final adjusted = (p + 1).clamp(1, 3);
            if (adjusted < best) best = adjusted;
          }
        }
      }
    }

    return best;
  }

  static List<VaultItem> findStrongContextMatches(
    List<VaultItem> items,
    QuickSearchContext ctx,
  ) {
    final scored = <(VaultItem item, int score)>[];
    for (final item in items) {
      if (item.isDeleted || item.isTrash) continue;
      if (item.type != VaultItemType.credential &&
          item.username.isEmpty &&
          item.password.isEmpty &&
          item.totpSecret.isEmpty) {
        continue;
      }
      final score = contextMatchScore(item, ctx);
      if (score <= 3) {
        scored.add((item, score));
      }
    }
    scored.sort((a, b) => a.$2.compareTo(b.$2));
    return scored.map((e) => e.$1).toList();
  }

  @override
  State<QuickSearchDialog> createState() => _QuickSearchDialogState();
}

class _QuickSearchDialogState extends State<QuickSearchDialog> {
  final TextEditingController _queryController = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  final TextEditingController _emailController = TextEditingController();
  final TextEditingController _passwordController = TextEditingController();
  final TextEditingController _pinController = TextEditingController();
  final TextEditingController _mfaController = TextEditingController();
  late final FocusNode _focusNode;
  StreamSubscription<int>? _totpTickerSub;

  QuickSearchContext? _quickContext;
  bool _showAllItems = false;
  bool _isUnlocking = false;
  bool _usePinMode = true;
  bool _obscurePassword = true;
  String? _unlockError;

  int _selectedIndex = 0;
  int _selectedActionIndex = 0;

  @override
  void initState() {
    super.initState();
    _quickContext = widget.quickSearchContext ??
        NativeBridgeService.consumeLastQuickSearchContext();
    _focusNode = FocusNode(onKeyEvent: _handleKeyEvent);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final auth = context.read<AuthProvider>();
      if (auth.currentUserEmail != null && auth.currentUserEmail!.isNotEmpty) {
        _emailController.text = auth.currentUserEmail!;
      }
      if (_usePinMode != auth.isQuickPinEnabled) {
        setState(() {
          _usePinMode = auth.isQuickPinEnabled;
        });
      }
    });
  }

  void _syncTotpTicker(bool hasVisibleTotp) {
    if (hasVisibleTotp && _totpTickerSub == null) {
      _totpTickerSub = TotpTickerService.instance.subscribe((_) {
        if (mounted) setState(() {});
      });
    } else if (!hasVisibleTotp && _totpTickerSub != null) {
      _totpTickerSub?.cancel();
      _totpTickerSub = null;
    }
  }

  @override
  void dispose() {
    _totpTickerSub?.cancel();
    _totpTickerSub = null;
    _queryController.dispose();
    _scrollController.dispose();
    _emailController.dispose();
    _passwordController.dispose();
    _pinController.dispose();
    _mfaController.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  bool get _hasContextFilterTarget {
    final ctx = _quickContext;
    if (ctx == null) return false;
    return (ctx.domain?.isNotEmpty ?? false) ||
        (ctx.packageName?.isNotEmpty ?? false);
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;

    if (event.logicalKey == LogicalKeyboardKey.escape) {
      Navigator.of(context).maybePop();
      return KeyEventResult.handled;
    }

    final auth = context.read<AuthProvider>();
    if (!auth.isUnlocked) return KeyEventResult.ignored;

    final vault = context.read<VaultProvider>();
    final q = _queryController.text.trim().toLowerCase();
    final matches = _filterMatches(vault.items, q);

    if (matches.isEmpty) return KeyEventResult.ignored;

    if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
      setState(() {
        _selectedIndex = (_selectedIndex + 1).clamp(0, matches.length - 1);
        _selectedActionIndex = 0;
      });
      _scrollToIndex(_selectedIndex);
      return KeyEventResult.handled;
    }

    if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
      setState(() {
        _selectedIndex = (_selectedIndex - 1).clamp(0, matches.length - 1);
        _selectedActionIndex = 0;
      });
      _scrollToIndex(_selectedIndex);
      return KeyEventResult.handled;
    }

    if (event.logicalKey == LogicalKeyboardKey.tab) {
      if (_selectedIndex >= 0 && _selectedIndex < matches.length) {
        final item = matches[_selectedIndex];
        final totp = item.totpSecret.trim().isNotEmpty
            ? (TotpService.generateCode(item.totpSecret) ?? '')
            : '';
        final actions = _getActionsForItem(item, totp, context.l10n);
        if (actions.isNotEmpty) {
          final isShift = HardwareKeyboard.instance.isShiftPressed;
          setState(() {
            if (isShift) {
              _selectedActionIndex =
                  (_selectedActionIndex - 1 + actions.length) % actions.length;
            } else {
              _selectedActionIndex =
                  (_selectedActionIndex + 1) % actions.length;
            }
          });
        }
      }
      return KeyEventResult.handled;
    }

    if (event.logicalKey == LogicalKeyboardKey.enter ||
        event.logicalKey == LogicalKeyboardKey.numpadEnter) {
      if (_selectedIndex >= 0 && _selectedIndex < matches.length) {
        final item = matches[_selectedIndex];
        if ((_quickContext?.quickFillPending ?? false) &&
            Navigator.canPop(context)) {
          _performQuickFillAndReturn(item);
          return KeyEventResult.handled;
        }
        final totp = item.totpSecret.trim().isNotEmpty
            ? (TotpService.generateCode(item.totpSecret) ?? '')
            : '';
        final actions = _getActionsForItem(item, totp, context.l10n);
        if (actions.isNotEmpty) {
          final action =
              actions[_selectedActionIndex.clamp(0, actions.length - 1)];
          _copy(action.value, action.label);
          Navigator.of(context).maybePop();
        }
      }
      return KeyEventResult.handled;
    }

    return KeyEventResult.ignored;
  }

  void _scrollToIndex(int index) {
    if (!_scrollController.hasClients) return;
    const itemHeight = 72.0;
    final target = (index * itemHeight) - 80.0;
    _scrollController.animateTo(
      target.clamp(0.0, _scrollController.position.maxScrollExtent),
      duration: const Duration(milliseconds: 150),
      curve: Curves.easeOutCubic,
    );
  }

  List<VaultItem> _filterMatches(List<VaultItem> items, String q) {
    final active = items.where((i) => !i.isDeleted && !i.isTrash).toList();
    final ctx = _quickContext;

    if (q.isNotEmpty) {
      final queried = active.where((i) {
        final inCustom = i.customFields.any(
          (f) =>
              f.label.toLowerCase().contains(q) ||
              (!f.isHidden && f.value.toLowerCase().contains(q)),
        );
        return i.title.toLowerCase().contains(q) ||
            i.username.toLowerCase().contains(q) ||
            i.website.toLowerCase().contains(q) ||
            i.wifiSsid.toLowerCase().contains(q) ||
            i.productName.toLowerCase().contains(q) ||
            i.fullName.toLowerCase().contains(q) ||
            inCustom;
      }).toList();
      if (ctx != null && _hasContextFilterTarget) {
        queried.sort((a, b) => QuickSearchDialog.contextMatchScore(a, ctx)
            .compareTo(QuickSearchDialog.contextMatchScore(b, ctx)));
      }
      return queried.take(12).toList();
    }

    if (ctx != null && _hasContextFilterTarget && !_showAllItems) {
      final strong = QuickSearchDialog.findStrongContextMatches(active, ctx);
      if (strong.isNotEmpty) {
        return strong.take(12).toList();
      }
    }

    if (ctx != null && _hasContextFilterTarget) {
      active.sort((a, b) => QuickSearchDialog.contextMatchScore(a, ctx)
          .compareTo(QuickSearchDialog.contextMatchScore(b, ctx)));
    }
    return active.take(12).toList();
  }

  Future<void> _performQuickFillAndReturn(VaultItem item) async {
    final otp = item.totpSecret.trim().isNotEmpty
        ? (TotpService.generateCode(item.totpSecret) ?? '')
        : '';
    final payload = <String, String>{
      if (item.username.isNotEmpty) 'username': item.username,
      if (item.password.isNotEmpty) 'password': item.password,
      if (item.totpSecret.trim().isNotEmpty)
        'totpSecret': item.totpSecret.trim(),
      if (otp.isNotEmpty) 'otpCode': otp,
      if (_quickContext?.packageName != null &&
          _quickContext!.packageName!.isNotEmpty)
        'targetPackage': _quickContext!.packageName!,
      if (_quickContext?.domain != null && _quickContext!.domain!.isNotEmpty)
        'targetDomain': _quickContext!.domain!,
    };
    await NativeBridgeService.returnToPreviousApp(quickFillPayload: payload);
    if (mounted && Navigator.canPop(context)) {
      Navigator.of(context).pop();
    }
  }

  Future<void> _handleUnlockedTransition(AuthProvider auth) async {
    if (!auth.isUnlocked) return;
    await NativeBridgeService.setVaultLockState(true);
    if (!mounted) return;
    final vault = context.read<VaultProvider>();
    if (vault.items.isEmpty && !vault.isLoading && auth.masterKey != null) {
      vault.syncAuthState(
        isUnlocked: true,
        masterKey: auth.masterKey,
        isDuressMode: auth.isDuressMode,
      );
    }
  }

  Future<void> _unlockWithBiometrics(AuthProvider auth) async {
    setState(() {
      _isUnlocking = true;
      _unlockError = null;
    });
    final ok = await auth.unlockWithBiometrics();
    if (!mounted) return;
    setState(() {
      _isUnlocking = false;
      if (!ok) _unlockError = auth.errorMessage;
    });
    if (ok && auth.isUnlocked) {
      await _handleUnlockedTransition(auth);
    }
  }

  Future<void> _submitUnlock(AuthProvider auth, AppLocalizations l10n) async {
    setState(() {
      _isUnlocking = true;
      _unlockError = null;
    });

    bool ok = false;
    if (auth.status == VaultLockStatus.mfaRequired) {
      final code = _mfaController.text.trim();
      if (code.length != 6) {
        setState(() {
          _isUnlocking = false;
          _unlockError = l10n.tr(
            '6 haneli doğrulama kodunu girin.',
            'Enter the 6-digit verification code.',
          );
        });
        return;
      }
      ok = await auth.verifyLoginMfa(code);
    } else if (auth.isQuickPinEnabled && _usePinMode) {
      final pin = _pinController.text.trim();
      if (pin.length < 4) {
        setState(() {
          _isUnlocking = false;
          _unlockError = l10n.tr(
            'Lütfen PIN kodunuzu girin.',
            'Enter your PIN code.',
          );
        });
        return;
      }
      ok = await auth.unlockWithQuickPin(pin);
      if (!ok && !auth.isQuickPinEnabled) {
        _usePinMode = false;
      }
    } else {
      final email = _emailController.text.trim().isNotEmpty
          ? _emailController.text.trim()
          : (auth.currentUserEmail ?? '');
      final pass = _passwordController.text;
      if (email.isEmpty || pass.isEmpty) {
        setState(() {
          _isUnlocking = false;
          _unlockError = l10n.tr(
            'Geçerli e-posta ve ana parola girin.',
            'Enter a valid email and master password.',
          );
        });
        return;
      }
      ok = await auth.login(email: email, masterPassword: pass);
    }

    if (!mounted) return;
    setState(() {
      _isUnlocking = false;
      if (!ok) {
        _unlockError = auth.errorMessage ??
            l10n.tr('Doğrulama başarısız.', 'Authentication failed.');
      }
    });

    if (ok) {
      _pinController.clear();
      _passwordController.clear();
      _mfaController.clear();
      if (auth.isUnlocked) {
        await _handleUnlockedTransition(auth);
      }
    }
  }

  List<_QuickSearchAction> _getActionsForItem(
    VaultItem item,
    String totp,
    AppLocalizations l10n,
  ) {
    final actions = <_QuickSearchAction>[];
    if (item.password.isNotEmpty) {
      actions.add(
        _QuickSearchAction(
          label: l10n.tr('Parola', 'Password'),
          value: item.password,
          icon: Icons.password,
          tooltip: l10n.tr('Şifreyi Kopyala', 'Copy Password'),
        ),
      );
    }
    if (item.username.isNotEmpty) {
      actions.add(
        _QuickSearchAction(
          label: l10n.tr('Kullanıcı adı', 'Username'),
          value: item.username,
          icon: Icons.person_outline,
          tooltip: l10n.tr('Kullanıcı Adını Kopyala', 'Copy Username'),
        ),
      );
    }
    if (totp.isNotEmpty) {
      actions.add(
        _QuickSearchAction(
          label: l10n.tr('2FA Kodu', '2FA Code'),
          value: totp,
          icon: Icons.timer_outlined,
          tooltip: l10n.tr('2FA Kodunu Kopyala', 'Copy 2FA Code'),
          isTotp: true,
        ),
      );
    }
    if (item.type == VaultItemType.wifi && item.wifiPassword.isNotEmpty) {
      actions.add(
        _QuickSearchAction(
          label: l10n.tr('Wi-Fi Parolası', 'Wi-Fi Password'),
          value: item.wifiPassword,
          icon: Icons.wifi_password,
          tooltip: l10n.tr('Wi-Fi Parolasını Kopyala', 'Copy Wi-Fi Password'),
        ),
      );
    }
    if (item.type == VaultItemType.card && item.cardNumber.isNotEmpty) {
      actions.add(
        _QuickSearchAction(
          label: l10n.tr('Kart Numarası', 'Card Number'),
          value: item.cardNumber,
          icon: Icons.credit_card,
          tooltip: l10n.tr('Kart Numarasını Kopyala', 'Copy Card Number'),
        ),
      );
    }
    if (item.type == VaultItemType.license && item.licenseKey.isNotEmpty) {
      actions.add(
        _QuickSearchAction(
          label: l10n.tr('Lisans Anahtarı', 'License Key'),
          value: item.licenseKey,
          icon: Icons.vpn_key_outlined,
          tooltip: l10n.tr('Lisans Anahtarını Kopyala', 'Copy License Key'),
        ),
      );
    }
    if (actions.isEmpty && item.content.isNotEmpty) {
      actions.add(
        _QuickSearchAction(
          label: l10n.catNotes,
          value: item.content,
          icon: Icons.description_outlined,
          tooltip: l10n.tr('Notu Kopyala', 'Copy Note'),
        ),
      );
    }
    return actions;
  }

  Future<void> _copy(String value, String label) async {
    final timeout = context.read<SettingsProvider>().clipboardTimeoutSeconds;
    await ClipboardService.copySecurely(value, timeoutSeconds: timeout);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(context.l10n.copiedWithTimeout(label, timeout)),
        duration: const Duration(seconds: 2),
      ),
    );
  }

  IconData _iconFor(VaultItemType type) {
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
        return Icons.badge;
      case VaultItemType.license:
        return Icons.verified_user;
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
        return Icons.description;
    }
  }

  Widget _buildKeyBadge(
    String symbol, {
    String? label,
    bool isPrimary = false,
    required ThemeData theme,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
      decoration: BoxDecoration(
        color: isPrimary
            ? theme.colorScheme.primary
            : theme.colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(4),
        border: Border.all(
          color: isPrimary
              ? theme.colorScheme.primary
              : theme.colorScheme.outlineVariant,
          width: 1,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.08),
            offset: const Offset(0, 1),
            blurRadius: 1,
          ),
        ],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            symbol,
            style: TextStyle(
              fontFamily: 'monospace',
              fontWeight: FontWeight.bold,
              fontSize: 11,
              color: isPrimary
                  ? theme.colorScheme.onPrimary
                  : theme.colorScheme.onSurfaceVariant,
            ),
          ),
          if (label != null) ...[
            const SizedBox(width: 4),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.w600,
                  color: isPrimary
                      ? theme.colorScheme.onPrimary
                      : theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildLockedDialog(
    BuildContext context,
    AuthProvider auth,
    ThemeData theme,
    AppLocalizations l10n,
  ) {
    final targetLabel = (_quickContext?.domain?.isNotEmpty ?? false)
        ? _quickContext!.domain!
        : (_quickContext?.packageName ?? '');
    final showPinEntry =
        auth.status != VaultLockStatus.mfaRequired &&
        auth.isQuickPinEnabled &&
        _usePinMode;
    final remLockout = auth.remainingLockout;
    final isLockedOut = remLockout > Duration.zero;

    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 24),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Icon(Icons.lock_outline, color: theme.colorScheme.primary),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      l10n.tr('MultiPad Hızlı Arama', 'MultiPad Quick Search'),
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close),
                    tooltip: l10n.close,
                    onPressed: () => Navigator.of(context).maybePop(),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                l10n.tr(
                  'Kasa şu anda kilitli. Devam etmek için aşağıdan kilidi açın.',
                  'Vault is currently locked. Sign in below to continue.',
                ),
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              if (targetLabel.isNotEmpty) ...[
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.primaryContainer.withValues(alpha: 0.4),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.bolt_rounded,
                        size: 16,
                        color: theme.colorScheme.primary,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          l10n.tr('Hedef: $targetLabel', 'Target: $targetLabel'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 14),
              if (auth.status == VaultLockStatus.mfaRequired) ...[
                Text(
                  l10n.mfaPrompt,
                  style: theme.textTheme.bodySmall,
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: _mfaController,
                  keyboardType: TextInputType.number,
                  maxLength: 6,
                  textAlign: TextAlign.center,
                  decoration: InputDecoration(
                    labelText: l10n.tr('2FA Kodu', '2FA Code'),
                    counterText: '',
                    prefixIcon: const Icon(Icons.pin_outlined),
                  ),
                  onSubmitted: (_) {
                    if (!_isUnlocking && !isLockedOut) {
                      _submitUnlock(auth, l10n);
                    }
                  },
                ),
              ] else ...[
                if (auth.canUseBiometricsNow) ...[
                  OutlinedButton.icon(
                    onPressed: _isUnlocking
                        ? null
                        : () => _unlockWithBiometrics(auth),
                    icon: const Icon(Icons.fingerprint),
                    label: Text(
                      l10n.tr(
                        'Biyometrik ile Aç',
                        'Unlock with Biometrics',
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  const SizedBox(height: 12),
                ],
                if (auth.isQuickPinEnabled) ...[
                  SegmentedButton<bool>(
                    segments: [
                      ButtonSegment<bool>(
                        value: true,
                        icon: const Icon(Icons.pin_outlined, size: 16),
                        label: Text(
                          l10n.quickPin,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      ButtonSegment<bool>(
                        value: false,
                        icon: const Icon(Icons.password, size: 16),
                        label: Text(
                          l10n.tr('Ana Parola', 'Master Password'),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                    selected: {_usePinMode},
                    onSelectionChanged: (s) {
                      setState(() {
                        _usePinMode = s.first;
                        _unlockError = null;
                      });
                    },
                  ),
                  const SizedBox(height: 12),
                ],
                if (showPinEntry) ...[
                  TextField(
                    controller: _pinController,
                    keyboardType: TextInputType.number,
                    obscureText: true,
                    maxLength: 12,
                    textAlign: TextAlign.center,
                    decoration: InputDecoration(
                      labelText: l10n.unlockWithPin,
                      counterText: '',
                      prefixIcon: const Icon(Icons.dialpad),
                    ),
                    onSubmitted: (_) {
                      if (!_isUnlocking && !isLockedOut) {
                        _submitUnlock(auth, l10n);
                      }
                    },
                  ),
                ] else ...[
                  if (auth.currentUserEmail == null ||
                      auth.currentUserEmail!.isEmpty) ...[
                    TextField(
                      controller: _emailController,
                      keyboardType: TextInputType.emailAddress,
                      decoration: InputDecoration(
                        labelText: l10n.tr('E-posta Adresi', 'Email Address'),
                        prefixIcon: const Icon(Icons.email_outlined),
                      ),
                    ),
                    const SizedBox(height: 10),
                  ],
                  TextField(
                    controller: _passwordController,
                    obscureText: _obscurePassword,
                    decoration: InputDecoration(
                      labelText: l10n.tr('Ana Parola', 'Master Password'),
                      prefixIcon: const Icon(Icons.lock_outline),
                      suffixIcon: IconButton(
                        icon: Icon(
                          _obscurePassword
                              ? Icons.visibility
                              : Icons.visibility_off,
                        ),
                        onPressed: () => setState(
                          () => _obscurePassword = !_obscurePassword,
                        ),
                      ),
                    ),
                    onSubmitted: (_) {
                      if (!_isUnlocking && !isLockedOut) {
                        _submitUnlock(auth, l10n);
                      }
                    },
                  ),
                ],
              ],
              if (_unlockError != null) ...[
                const SizedBox(height: 10),
                Text(
                  _unlockError!,
                  style: TextStyle(
                    color: theme.colorScheme.error,
                    fontSize: 12,
                  ),
                ),
              ],
              const SizedBox(height: 16),
              Wrap(
                alignment: WrapAlignment.end,
                spacing: 8,
                runSpacing: 8,
                children: [
                  TextButton(
                    onPressed: () => Navigator.of(context).maybePop(),
                    child: Text(l10n.close),
                  ),
                  FilledButton.icon(
                    onPressed: (_isUnlocking || isLockedOut)
                        ? null
                        : () => _submitUnlock(auth, l10n),
                    icon: _isUnlocking
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.lock_open, size: 18),
                    label: Text(
                      auth.status == VaultLockStatus.mfaRequired
                          ? l10n.tr('Doğrula ve Aç', 'Verify & Unlock')
                          : l10n.tr('Kilidi Aç', 'Unlock'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final auth = context.watch<AuthProvider>();
    final vault = context.watch<VaultProvider>();

    if (!auth.isUnlocked) {
      _syncTotpTicker(false);
      return _buildLockedDialog(context, auth, theme, l10n);
    }

    final q = _queryController.text.trim().toLowerCase();
    final matches = _filterMatches(vault.items, q);
    final hasVisibleTotp = matches.any((m) => m.totpSecret.trim().isNotEmpty);
    _syncTotpTicker(hasVisibleTotp);
    final strongContextCount = (_quickContext != null && _hasContextFilterTarget)
        ? QuickSearchDialog.findStrongContextMatches(
            vault.items,
            _quickContext!,
          ).length
        : 0;
    final targetDisplay = (_quickContext?.domain?.isNotEmpty ?? false)
        ? _quickContext!.domain!
        : (_quickContext?.packageName ?? '');

    if (_selectedIndex >= matches.length) {
      _selectedIndex = matches.isEmpty ? 0 : matches.length - 1;
    }

    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 24),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 580, maxHeight: 540),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                controller: _queryController,
                focusNode: _focusNode,
                autofocus: true,
                onChanged: (_) => setState(() {
                  _selectedIndex = 0;
                  _selectedActionIndex = 0;
                }),
                decoration: InputDecoration(
                  hintText: l10n.tr(
                    'Hızlı arama & tek tıkla kopyala (Cmd/Ctrl+Shift+Space)...',
                    'Quick search & 1-click copy...',
                  ),
                  prefixIcon: const Icon(Icons.bolt),
                  suffixIcon: IconButton(
                    icon: const Icon(Icons.close),
                    onPressed: () => Navigator.of(context).maybePop(),
                  ),
                ),
              ),
              if (targetDisplay.isNotEmpty) ...[
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  alignment: WrapAlignment.spaceBetween,
                  children: [
                    Chip(
                      visualDensity: VisualDensity.compact,
                      avatar: Icon(
                        Icons.bolt_rounded,
                        size: 16,
                        color: theme.colorScheme.primary,
                      ),
                      label: Text(
                        targetDisplay,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    if (strongContextCount > 0 && q.isEmpty)
                      TextButton(
                        style: TextButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                        ),
                        onPressed: () => setState(() {
                          _showAllItems = !_showAllItems;
                          _selectedIndex = 0;
                          _selectedActionIndex = 0;
                        }),
                        child: Text(
                          _showAllItems
                              ? l10n.tr('Eşleşenleri Göster', 'Matched Only')
                              : l10n.tr('Tümünü Göster', 'Show All'),
                        ),
                      ),
                  ],
                ),
              ],
              const SizedBox(height: 10),
              Expanded(
                child: matches.isEmpty
                    ? Center(
                        child: Text(
                          l10n.tr('Eşleşen kayıt bulunamadı.', 'No matching entries.'),
                          style: TextStyle(color: theme.hintColor),
                        ),
                      )
                    : ListView.separated(
                        controller: _scrollController,
                        itemCount: matches.length,
                        separatorBuilder: (_, __) => const SizedBox(height: 4),
                        itemBuilder: (ctx, idx) {
                          final item = matches[idx];
                          final totp = item.totpSecret.trim().isNotEmpty
                              ? (TotpService.generateCode(item.totpSecret) ?? '')
                              : '';
                          final isCardSelected = idx == _selectedIndex;
                          final actions = _getActionsForItem(item, totp, l10n);
                          final isQuickFillPending =
                              _quickContext?.quickFillPending ?? false;

                          final actionButtons = <Widget>[
                            if (isQuickFillPending)
                              IconButton(
                                icon: Icon(
                                  Icons.bolt_rounded,
                                  size: 20,
                                  color: theme.colorScheme.primary,
                                ),
                                tooltip: l10n.tr(
                                  'Otomatik Doldur',
                                  'Quick Fill',
                                ),
                                onPressed: () => _performQuickFillAndReturn(item),
                              ),
                            ...actions.asMap().entries.map((entry) {
                              final aIdx = entry.key;
                              final act = entry.value;
                              final isActionFocused =
                                  isCardSelected && aIdx == _selectedActionIndex;
                              return Material(
                                color: isActionFocused
                                    ? theme.colorScheme.primaryContainer
                                    : Colors.transparent,
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(8),
                                  side: isActionFocused
                                      ? BorderSide(color: theme.colorScheme.primary)
                                      : BorderSide.none,
                                ),
                                clipBehavior: Clip.antiAlias,
                                child: IconButton(
                                  icon: act.isTotp
                                      ? Text(
                                          TotpService.formatCode(act.value),
                                          style: const TextStyle(
                                            fontFamily: 'monospace',
                                            fontWeight: FontWeight.bold,
                                            fontSize: 11,
                                          ),
                                        )
                                      : Icon(act.icon, size: 18),
                                  tooltip: act.tooltip,
                                  onPressed: () {
                                    _copy(act.value, act.label);
                                    Navigator.of(context).maybePop();
                                  },
                                ),
                              );
                            }),
                          ];

                          return Material(
                            color: isCardSelected
                                ? theme.colorScheme.primaryContainer.withValues(alpha: 0.35)
                                : Colors.transparent,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(10),
                              side: BorderSide(
                                color: isCardSelected
                                    ? theme.colorScheme.primary.withValues(alpha: 0.6)
                                    : Colors.transparent,
                                width: 1.5,
                              ),
                            ),
                            clipBehavior: Clip.antiAlias,
                            child: LayoutBuilder(
                              builder: (context, itemConstraints) {
                                final isNarrow = itemConstraints.maxWidth < 440;
                                return Column(
                                  mainAxisSize: MainAxisSize.min,
                                  crossAxisAlignment: CrossAxisAlignment.stretch,
                                  children: [
                                    ListTile(
                                      leading: VaultItemIcon(
                                        item: item,
                                        size: 36,
                                        borderRadius: 9,
                                        fallbackIcon: _iconFor(item.type),
                                        fallbackColor: isCardSelected
                                            ? theme.colorScheme.primary
                                            : VaultItemIcon.defaultColorForType(
                                                item.type,
                                              ),
                                      ),
                                      title: Text(
                                        item.title.isEmpty
                                            ? l10n.tr('(Başlıksız)', '(Untitled)')
                                            : item.title,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontWeight: isCardSelected
                                              ? FontWeight.bold
                                              : FontWeight.normal,
                                        ),
                                      ),
                                      subtitle: Text(
                                        item.username.isNotEmpty
                                            ? item.username
                                            : (item.website.isNotEmpty
                                                ? item.website
                                                : item.wifiSsid),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                      onTap: () {
                                        setState(() {
                                          _selectedIndex = idx;
                                          _selectedActionIndex = 0;
                                        });
                                      },
                                      trailing: isNarrow
                                          ? null
                                          : Wrap(
                                              spacing: 4,
                                              crossAxisAlignment:
                                                  WrapCrossAlignment.center,
                                              children: actionButtons,
                                            ),
                                    ),
                                    if (isNarrow && actionButtons.isNotEmpty)
                                      Padding(
                                        padding: const EdgeInsets.fromLTRB(
                                          14,
                                          0,
                                          14,
                                          6,
                                        ),
                                        child: Wrap(
                                          spacing: 4,
                                          runSpacing: 4,
                                          crossAxisAlignment:
                                              WrapCrossAlignment.center,
                                          children: actionButtons,
                                        ),
                                      ),
                                    if (isCardSelected && actions.isNotEmpty)
                                      Padding(
                                        padding: const EdgeInsets.fromLTRB(
                                          16,
                                          0,
                                          16,
                                          8,
                                        ),
                                        child: Wrap(
                                          spacing: 8,
                                          runSpacing: 6,
                                          crossAxisAlignment:
                                              WrapCrossAlignment.center,
                                          children: [
                                            _buildKeyBadge(
                                              '↵',
                                              label: actions[_selectedActionIndex
                                                      .clamp(0, actions.length - 1)]
                                                  .label,
                                              isPrimary: true,
                                              theme: theme,
                                            ),
                                            if (actions.length > 1)
                                              _buildKeyBadge(
                                                '⇥',
                                                label: l10n.tr('Değiştir', 'Cycle'),
                                                theme: theme,
                                              ),
                                            _buildKeyBadge(
                                              '⎋',
                                              label: l10n.tr('Kapat', 'Dismiss'),
                                              theme: theme,
                                            ),
                                          ],
                                        ),
                                      ),
                                  ],
                                );
                              },
                            ),
                          );
                        },
                      ),
              ),
              const Divider(height: 1),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                child: Wrap(
                  alignment: WrapAlignment.center,
                  spacing: 10,
                  runSpacing: 4,
                  children: [
                    Text(
                      '↑↓ ${l10n.tr("Gezin", "Navigate")}',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.outline,
                        fontSize: 11,
                      ),
                    ),
                    Text(
                      '↵ ${l10n.tr("Kopyala", "Copy")}',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.outline,
                        fontSize: 11,
                      ),
                    ),
                    Text(
                      '⇥ ${l10n.tr("İşlem Değiştir", "Cycle Action")}',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.outline,
                        fontSize: 11,
                      ),
                    ),
                    Text(
                      '⎋ ${l10n.tr("Kapat", "Dismiss")}',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.outline,
                        fontSize: 11,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
