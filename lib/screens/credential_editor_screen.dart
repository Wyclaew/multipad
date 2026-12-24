import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import 'package:uuid/uuid.dart';
import '../l10n/app_localizations.dart';
import '../models/vault_item.dart';
import '../providers/auth_provider.dart';
import '../providers/settings_provider.dart';
import '../providers/vault_provider.dart';
import '../services/audit_service.dart';
import '../services/clipboard_service.dart';
import '../services/hibp_service.dart';
import '../services/totp_migration_service.dart';
import '../services/totp_service.dart';
import '../services/totp_ticker_service.dart';
import '../widgets/custom_fields_editor.dart';
import '../widgets/folder_selector.dart';
import '../widgets/password_generator_dialog.dart';
import '../widgets/qr_scanner_dialog.dart';
import '../widgets/revision_history_sheet.dart';
import 'secret_editor_screen.dart';

class CredentialEditorScreen extends StatefulWidget {
  final VaultItem? initialItem;
  final String? initialFolderId;
  final VaultItemType initialType;

  const CredentialEditorScreen({
    super.key,
    this.initialItem,
    this.initialFolderId,
    this.initialType = VaultItemType.credential,
  });

  @override
  State<CredentialEditorScreen> createState() => _CredentialEditorScreenState();
}

class _CredentialEditorScreenState extends State<CredentialEditorScreen> {
  late TextEditingController _titleController;
  late TextEditingController _usernameController;
  late TextEditingController _passwordController;
  late TextEditingController _websiteController;
  late TextEditingController _totpController;
  late TextEditingController _notesController;
  late TextEditingController _tagInputController;
  late TextEditingController _customDaysController;

  // Bank Account controllers
  late TextEditingController _bankNameController;
  late TextEditingController _bankHolderController;
  late TextEditingController _bankIbanController;
  late TextEditingController _bankBicController;
  late TextEditingController _bankAccountNumberController;
  late TextEditingController _bankRoutingController;
  bool _obscureBankAccountNumber = true;

  // Server / SSH controllers
  late TextEditingController _serverHostController;
  late TextEditingController _serverPortController;
  late TextEditingController _serverUsernameController;
  late TextEditingController _serverPasswordController;
  late MaskedSecretEditingController _serverKeyController;
  bool _obscureServerPassword = true;
  bool _obscureServerKey = true;

  // Database controllers
  late TextEditingController _dbTypeController;
  late TextEditingController _dbHostController;
  late TextEditingController _dbPortController;
  late TextEditingController _dbNameController;
  late TextEditingController _dbUserController;
  late TextEditingController _dbPasswordController;
  bool _obscureDbPassword = true;

  // Crypto Wallet controllers
  late TextEditingController _cryptoNetworkController;
  late TextEditingController _cryptoAddressController;
  late MaskedSecretEditingController _cryptoSeedController;
  bool _obscureCryptoSeed = true;

  VaultItemType get _effectiveType =>
      widget.initialItem?.type ?? widget.initialType;
  bool get _isStandardCredential => _effectiveType == VaultItemType.credential;

  late List<String> _tags;
  late List<CustomField> _customFields;
  late List<VaultItemRevision> _revisions;
  late List<VaultPasskey> _passkeys;
  String? _folderId;
  late bool _isFavorite;
  late bool _isPinned;
  late bool _showTotpField;
  bool _obscurePassword = true;
  bool _isSaving = false;

  int _reminderMode = 0; // 0: Global, 1: Custom Days, 2: Specific Date, 3: Disabled
  DateTime? _selectedReminderDate;
  DateTime? _passwordLastModified;

  bool _isCheckingBreach = false;
  int? _breachCount;
  String? _breachError;

  late String _originalTitle;
  late String _originalUsername;
  late String _initialPassword;
  late String _originalWebsite;
  late String _originalTotp;
  late String _originalNotes;
  late String? _originalFolderId;
  late int _originalReminderMode;
  late String _originalCustomDays;
  DateTime? _originalReminderDate;
  late String _originalSpecialSnapshot;
  late String _originalMetaSnapshot;
  StreamSubscription<int>? _totpTickerSub;

  String _computeMetaSnapshot() {
    final fieldsSig = _customFields
        .map((f) => '${f.id}\u0001${f.label}\u0001${f.value}\u0001${f.type.name}\u0001${f.isHidden}')
        .join('\u0002');
    final passkeysSig = _passkeys
        .map((p) => '${p.id}\u0001${p.credentialId}\u0001${p.rpId}\u0001${p.userName}')
        .join('\u0002');
    return [
      _tags.join('\u0001'),
      fieldsSig,
      passkeysSig,
      _isFavorite ? '1' : '0',
      _isPinned ? '1' : '0',
    ].join('\u0000');
  }

  String _computeSpecialSnapshot() {
    switch (_effectiveType) {
      case VaultItemType.bankAccount:
        return [
          _bankNameController.text,
          _bankHolderController.text,
          _bankIbanController.text,
          _bankBicController.text,
          _bankAccountNumberController.text,
          _bankRoutingController.text,
        ].join('\u0000');
      case VaultItemType.server:
        return [
          _serverHostController.text,
          _serverPortController.text,
          _serverUsernameController.text,
          _serverPasswordController.text,
          _serverKeyController.text,
        ].join('\u0000');
      case VaultItemType.database:
        return [
          _dbTypeController.text,
          _dbHostController.text,
          _dbPortController.text,
          _dbNameController.text,
          _dbUserController.text,
          _dbPasswordController.text,
        ].join('\u0000');
      case VaultItemType.cryptoWallet:
        return [
          _cryptoNetworkController.text,
          _cryptoAddressController.text,
          _cryptoSeedController.text,
        ].join('\u0000');
      default:
        return '';
    }
  }

  @override
  void initState() {
    super.initState();
    final item = widget.initialItem;
    _originalTitle = item?.title ?? '';
    _originalUsername = item?.username ?? '';
    _initialPassword = item?.password ?? '';
    _originalWebsite = item?.website ?? '';
    _originalNotes = item?.content ?? '';

    _titleController = TextEditingController(text: _originalTitle);
    _usernameController = TextEditingController(text: _originalUsername);
    _passwordController = TextEditingController(text: _initialPassword);
    _websiteController = TextEditingController(text: _originalWebsite);
    _totpController = TextEditingController(text: item?.totpSecret ?? '');
    _originalTotp = _totpController.text;
    _notesController = TextEditingController(text: _originalNotes);
    _tagInputController = TextEditingController();

    _bankNameController = TextEditingController(text: item?.bankName ?? '');
    _bankHolderController = TextEditingController(text: item?.bankAccountHolder ?? '');
    _bankIbanController = TextEditingController(text: item?.bankIban ?? '');
    _bankBicController = TextEditingController(text: item?.bankBicSwift ?? '');
    _bankAccountNumberController =
        TextEditingController(text: item?.bankAccountNumber ?? '');
    _bankRoutingController =
        TextEditingController(text: item?.bankRoutingNumber ?? '');

    _serverHostController = TextEditingController(text: item?.serverHost ?? '');
    _serverPortController = TextEditingController(
      text: item != null
          ? item.serverPort
          : (_effectiveType == VaultItemType.server ? '22' : ''),
    );
    _serverUsernameController =
        TextEditingController(text: item?.serverUsername ?? '');
    _serverPasswordController =
        TextEditingController(text: item?.serverPassword ?? '');
    _serverKeyController = MaskedSecretEditingController(
      text: item?.serverKey ?? '',
      obscured: _obscureServerKey,
    );

    _dbTypeController = TextEditingController(text: item?.databaseType ?? '');
    _dbHostController = TextEditingController(text: item?.databaseHost ?? '');
    _dbPortController = TextEditingController(text: item?.databasePort ?? '');
    _dbNameController = TextEditingController(text: item?.databaseName ?? '');
    _dbUserController = TextEditingController(text: item?.databaseUser ?? '');
    _dbPasswordController =
        TextEditingController(text: item?.databasePassword ?? '');

    _cryptoNetworkController =
        TextEditingController(text: item?.cryptoNetwork ?? '');
    _cryptoAddressController =
        TextEditingController(text: item?.cryptoWalletAddress ?? '');
    _cryptoSeedController = MaskedSecretEditingController(
      text: item?.cryptoSeedPhrase ?? '',
      obscured: _obscureCryptoSeed,
    );
    _originalSpecialSnapshot = _computeSpecialSnapshot();

    _tags = List<String>.from(item?.tags ?? const []);
    _customFields = List<CustomField>.from(item?.customFields ?? const []);
    _revisions = List<VaultItemRevision>.from(item?.revisions ?? const []);
    _passkeys = List<VaultPasskey>.from(item?.passkeys ?? const []);
    _folderId = item?.folderId ?? widget.initialFolderId;
    _originalFolderId = _folderId;

    _isFavorite = item?.isFavorite ?? false;
    _isPinned = item?.isPinned ?? false;
    _originalMetaSnapshot = _computeMetaSnapshot();
    _showTotpField = _totpController.text.trim().isNotEmpty;
    _passwordLastModified = item?.passwordLastModified;
    _selectedReminderDate = item?.customReminderDate;

    if (item?.customExpiryDays == -1) {
      _reminderMode = 3;
      _customDaysController = TextEditingController();
    } else if (item?.customReminderDate != null) {
      _reminderMode = 2;
      _customDaysController = TextEditingController();
    } else if (item?.customExpiryDays != null && item!.customExpiryDays! > 0) {
      _reminderMode = 1;
      _customDaysController = TextEditingController(
        text: item.customExpiryDays.toString(),
      );
    } else {
      _reminderMode = 0;
      _customDaysController = TextEditingController();
    }

    _originalReminderMode = _reminderMode;
    _originalCustomDays = _customDaysController.text;
    _originalReminderDate = _selectedReminderDate;

    _totpController.addListener(_syncTotpTickerSubscription);
    _syncTotpTickerSubscription();
    for (final ctrl in [
      _titleController,
      _usernameController,
      _passwordController,
      _websiteController,
      _totpController,
      _notesController,
      _bankNameController,
      _bankHolderController,
      _bankIbanController,
      _bankBicController,
      _bankAccountNumberController,
      _bankRoutingController,
      _serverHostController,
      _serverPortController,
      _serverUsernameController,
      _serverPasswordController,
      _serverKeyController,
      _dbTypeController,
      _dbHostController,
      _dbPortController,
      _dbNameController,
      _dbUserController,
      _dbPasswordController,
      _cryptoNetworkController,
      _cryptoAddressController,
      _cryptoSeedController,
    ]) {
      ctrl.addListener(_syncDirtyState);
    }
  }

  bool _lastDirtyState = false;

  void _syncDirtyState() {
    final dirty = _hasUnsavedChanges;
    if (dirty != _lastDirtyState && mounted) {
      setState(() => _lastDirtyState = dirty);
    }
  }

  void _syncTotpTickerSubscription() {
    final hasTotp = _totpController.text.trim().isNotEmpty;
    if (hasTotp && _totpTickerSub == null) {
      _totpTickerSub = TotpTickerService.instance.subscribe((_) {
        if (mounted && _totpController.text.trim().isNotEmpty) {
          setState(() {});
        }
      });
    } else if (!hasTotp && _totpTickerSub != null) {
      _totpTickerSub?.cancel();
      _totpTickerSub = null;
    }
  }

  @override
  void dispose() {
    _totpController.removeListener(_syncTotpTickerSubscription);
    _totpTickerSub?.cancel();
    _totpTickerSub = null;
    _titleController.dispose();
    _usernameController.dispose();
    _passwordController.dispose();
    _websiteController.dispose();
    _totpController.dispose();
    _notesController.dispose();
    _tagInputController.dispose();
    _customDaysController.dispose();
    _bankNameController.dispose();
    _bankHolderController.dispose();
    _bankIbanController.dispose();
    _bankBicController.dispose();
    _bankAccountNumberController.dispose();
    _bankRoutingController.dispose();
    _serverHostController.dispose();
    _serverPortController.dispose();
    _serverUsernameController.dispose();
    _serverPasswordController.dispose();
    _serverKeyController.dispose();
    _dbTypeController.dispose();
    _dbHostController.dispose();
    _dbPortController.dispose();
    _dbNameController.dispose();
    _dbUserController.dispose();
    _dbPasswordController.dispose();
    _cryptoNetworkController.dispose();
    _cryptoAddressController.dispose();
    _cryptoSeedController.dispose();
    super.dispose();
  }

  bool get _hasActiveReminder {
    if (_reminderMode == 1) {
      final days = int.tryParse(_customDaysController.text.trim()) ?? 0;
      return days > 0;
    }
    if (_reminderMode == 2) {
      return _selectedReminderDate != null;
    }
    return false;
  }

  bool get _hasUnsavedChanges =>
      _titleController.text != _originalTitle ||
      _usernameController.text != _originalUsername ||
      _passwordController.text != _initialPassword ||
      _websiteController.text != _originalWebsite ||
      _totpController.text != _originalTotp ||
      _notesController.text != _originalNotes ||
      _folderId != _originalFolderId ||
      _reminderMode != _originalReminderMode ||
      _customDaysController.text != _originalCustomDays ||
      _selectedReminderDate != _originalReminderDate ||
      _computeSpecialSnapshot() != _originalSpecialSnapshot ||
      _computeMetaSnapshot() != _originalMetaSnapshot;

  Future<void> _copyField(String value, String label) async {
    final timeout = context.read<SettingsProvider>().clipboardTimeoutSeconds;
    await ClipboardService.copySecurely(value, timeoutSeconds: timeout);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(context.l10n.copiedWithTimeout(label, timeout))),
    );
  }

  Future<void> _openPasswordGenerator() async {
    final generated = await PasswordGeneratorDialog.show(context);
    if (generated != null && generated.isNotEmpty) {
      setState(() {
        _passwordController.text = generated;
        _breachCount = null;
      });
    }
  }

  Future<void> _scanTotpQr() async {
    final raw = await QrScannerDialog.scan(
      context,
      title: '2FA QR Kod Tara',
      subtitle: 'Authenticator kurulum QR kodunu (otpauth://) tarayın veya ekran görüntüsü seçin.',
    );
    if (raw == null || raw.trim().isEmpty || !mounted) return;

    final trimmedRaw = raw.trim();
    if (trimmedRaw.toLowerCase().startsWith('otpauth-migration://')) {
      final mig = TotpMigrationService.parseGoogleMigrationUri(trimmedRaw);
      if (mig.accounts.length == 1) {
        final acc = mig.accounts.first;
        final normalized = TotpService.normalizeIssuerAndAccount(
          rawIssuer: acc.issuer,
          rawLabelOrAccount: acc.accountName,
        );
        setState(() {
          _showTotpField = true;
          _totpController.text = acc.storageTotpValue;
          if (_titleController.text.trim().isEmpty &&
              normalized.issuer.isNotEmpty) {
            _titleController.text = normalized.issuer;
          }
          if (_usernameController.text.trim().isEmpty &&
              normalized.accountName.isNotEmpty) {
            _usernameController.text = normalized.accountName;
          }
        });
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Google Authenticator 2FA hesabı aktarıldı.'),
          ),
        );
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              mig.accounts.isEmpty
                  ? (mig.error ?? 'Google Authenticator QR çözümlenemedi.')
                  : 'Bu Google Authenticator QR kodunda ${mig.accounts.length} hesap var. Hepsini aktarmak için 2FA Kodları -> Aktar ekranını kullanın.',
            ),
          ),
        );
      }
      return;
    }

    final parsed = TotpService.parseOtpAuthUri(trimmedRaw);
    if (parsed != null) {
      setState(() {
        _showTotpField = true;
        _totpController.text = TotpService.formatForVaultStorage(
          secret: parsed.secret,
          issuer: parsed.issuer,
          accountName: parsed.accountName,
          period: parsed.period,
          digits: parsed.digits,
          algorithm: parsed.algorithm,
        );
        if (_titleController.text.trim().isEmpty && parsed.issuer.isNotEmpty) {
          _titleController.text = parsed.issuer;
        }
        if (_usernameController.text.trim().isEmpty &&
            parsed.accountName.isNotEmpty) {
          _usernameController.text = parsed.accountName;
        }
      });
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('2FA (TOTP) anahtarı QR koddan aktarıldı.')),
      );
    } else if (TotpService.isValidBase32(trimmedRaw)) {
      setState(() {
        _showTotpField = true;
        _totpController.text = TotpService.normalizeBase32(trimmedRaw);
      });
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Base32 2FA anahtarı aktarıldı.')),
      );
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('QR kod geçerli bir otpauth:// veya Base32 TOTP anahtarı içermiyor.'),
        ),
      );
    }
  }

  Future<void> _showAddPasskeyDialog() async {
    String suggestedRpId = '';
    final web = _websiteController.text.trim();
    if (web.isNotEmpty) {
      try {
        final uri = Uri.parse(web.startsWith('http') ? web : 'https://$web');
        suggestedRpId = uri.host.replaceFirst(RegExp(r'^www\.'), '');
      } catch (_) {
        suggestedRpId = web;
      }
    }
    if (suggestedRpId.isEmpty) {
      final user = _usernameController.text.trim();
      if (user.contains('@')) {
        suggestedRpId = user.split('@').last;
      }
    }

    final newPasskey = await showDialog<VaultPasskey>(
      context: context,
      builder: (_) => _AddPasskeyDialog(
        suggestedRpId: suggestedRpId,
        initialUsername: _usernameController.text.trim(),
      ),
    );
    if (newPasskey != null && mounted) {
      setState(() {
        _passkeys.add(newPasskey);
      });
    }
  }

  Future<void> _pickReminderDate({StateSetter? dialogSetState}) async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: _selectedReminderDate ?? now.add(const Duration(days: 30)),
      firstDate: now,
      lastDate: now.add(const Duration(days: 365 * 5)),
    );
    if (picked != null && mounted) {
      setState(() => _selectedReminderDate = picked);
      dialogSetState?.call(() {});
    }
  }

  Future<void> _showReminderDialog(AuthProvider auth) async {
    final l10n = context.l10n;
    String? validationError;
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: Row(
            children: [
              const Icon(
                Icons.notifications_active_outlined,
                size: 20,
                color: Colors.amber,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  l10n.tr('Şifre Yenileme Hatırlatıcısı', 'Renewal Reminder'),
                ),
              ),
            ],
          ),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                DropdownButtonFormField<int>(
                  key: ValueKey('reminder_mode_$_reminderMode'),
                  initialValue: _reminderMode,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    isDense: true,
                    contentPadding: EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                  ),
                  items: [
                    DropdownMenuItem(
                      value: 0,
                      child: Text(
                        auth.globalPasswordExpiryDays == 0
                            ? l10n.tr('Varsayılan (Kapalı)', 'Default (Off)')
                            : l10n.tr(
                                'Varsayılan (${auth.globalPasswordExpiryDays} Gün)',
                                'Default (${auth.globalPasswordExpiryDays} Days)',
                              ),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    DropdownMenuItem(
                      value: 1,
                      child: Text(
                        l10n.tr('Özel Periyot', 'Custom Period'),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    DropdownMenuItem(
                      value: 2,
                      child: Text(
                        l10n.tr('Belirli Tarih', 'Specific Date'),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    DropdownMenuItem(
                      value: 3,
                      child: Text(
                        l10n.tr('Kapalı', 'Off'),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                  onChanged: (val) {
                    if (val != null) {
                      setState(() {
                        _reminderMode = val;
                        if (val == 1 &&
                            _customDaysController.text.trim().isEmpty) {
                          _customDaysController.text = '90';
                        }
                      });
                      setDlg(() => validationError = null);
                    }
                  },
                ),
                if (_reminderMode == 1) ...[
                  const SizedBox(height: 12),
                  TextField(
                    controller: _customDaysController,
                    keyboardType: TextInputType.number,
                    onChanged: (_) {
                      setState(() {});
                      setDlg(() => validationError = null);
                    },
                    decoration: InputDecoration(
                      labelText: l10n.tr('Gün Sayısı', 'Days'),
                      isDense: true,
                    ),
                  ),
                ],
                if (_reminderMode == 2) ...[
                  const SizedBox(height: 12),
                  OutlinedButton.icon(
                    onPressed: () async {
                      await _pickReminderDate(dialogSetState: setDlg);
                      if (_selectedReminderDate != null) {
                        setDlg(() => validationError = null);
                      }
                    },
                    icon: const Icon(Icons.calendar_today, size: 18),
                    label: Text(
                      _selectedReminderDate == null
                          ? l10n.tr('Tarih Seç', 'Pick Date')
                          : DateFormat('dd.MM.yyyy').format(_selectedReminderDate!),
                    ),
                  ),
                ],
                if (validationError != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    validationError!,
                    style: const TextStyle(
                      color: Colors.redAccent,
                      fontSize: 12,
                    ),
                  ),
                ],
              ],
            ),
          ),
          actions: [
            if (_reminderMode != 0)
              TextButton(
                onPressed: () {
                  setState(() {
                    _reminderMode = 0;
                    _selectedReminderDate = null;
                    _customDaysController.clear();
                  });
                  Navigator.pop(ctx);
                },
                child: Text(l10n.tr('Temizle', 'Clear')),
              ),
            FilledButton(
              onPressed: () {
                if (_reminderMode == 1) {
                  final parsed = int.tryParse(_customDaysController.text.trim());
                  if (parsed == null || parsed <= 0) {
                    setDlg(() {
                      validationError = l10n.tr(
                        'Lütfen 0\'dan büyük bir gün sayısı girin.',
                        'Please enter a positive number of days.',
                      );
                    });
                    return;
                  }
                } else if (_reminderMode == 2 &&
                    _selectedReminderDate == null) {
                  setDlg(() {
                    validationError = l10n.tr(
                      'Lütfen bir tarih seçin.',
                      'Please pick a date.',
                    );
                  });
                  return;
                }
                Navigator.pop(ctx);
              },
              child: Text(l10n.tr('Tamam', 'Done')),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _checkPasswordBreach() async {
    final pass = _passwordController.text;
    if (pass.isEmpty) return;

    setState(() {
      _isCheckingBreach = true;
      _breachCount = null;
      _breachError = null;
    });

    try {
      final result = await HibpService.checkPasswordBreach(pass);
      if (mounted) {
        setState(() {
          _isCheckingBreach = false;
          if (result.errorMessage != null) {
            _breachError = result.errorMessage;
          } else {
            _breachCount = result.breachCount;
          }
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _isCheckingBreach = false;
          _breachError = 'Sızıntı veritabanına ulaşılamadı (İnternet gerekli).';
        });
      }
    }
  }

  VaultItem _createBaseItem(VaultProvider vault) {
    switch (_effectiveType) {
      case VaultItemType.bankAccount:
        return vault.createNewBankAccount(folderId: _folderId);
      case VaultItemType.server:
        return vault.createNewServer(folderId: _folderId);
      case VaultItemType.database:
        return vault.createNewDatabase(folderId: _folderId);
      case VaultItemType.cryptoWallet:
        return vault.createNewCryptoWallet(folderId: _folderId);
      default:
        return vault.createNewCredential(folderId: _folderId);
    }
  }

  String _defaultTitleForType() {
    switch (_effectiveType) {
      case VaultItemType.bankAccount:
        return _bankNameController.text.trim().isNotEmpty
            ? _bankNameController.text.trim()
            : 'Banka Hesabı';
      case VaultItemType.server:
        return _serverHostController.text.trim().isNotEmpty
            ? _serverHostController.text.trim()
            : 'Sunucu (SSH)';
      case VaultItemType.database:
        return _dbNameController.text.trim().isNotEmpty
            ? _dbNameController.text.trim()
            : (_dbHostController.text.trim().isNotEmpty
                ? _dbHostController.text.trim()
                : 'Veritabanı');
      case VaultItemType.cryptoWallet:
        return _cryptoNetworkController.text.trim().isNotEmpty
            ? _cryptoNetworkController.text.trim()
            : 'Kripto Cüzdan';
      default:
        return _passkeys.isNotEmpty && _passkeys.first.rpId.isNotEmpty
            ? _passkeys.first.rpId
            : 'Adsız Hesap';
    }
  }

  bool _isFormCompletelyEmpty() {
    if (_titleController.text.trim().isNotEmpty ||
        _notesController.text.trim().isNotEmpty) {
      return false;
    }
    switch (_effectiveType) {
      case VaultItemType.bankAccount:
        return _bankNameController.text.trim().isEmpty &&
            _bankHolderController.text.trim().isEmpty &&
            _bankIbanController.text.trim().isEmpty &&
            _bankBicController.text.trim().isEmpty &&
            _bankAccountNumberController.text.trim().isEmpty &&
            _bankRoutingController.text.trim().isEmpty;
      case VaultItemType.server:
        return _serverHostController.text.trim().isEmpty &&
            _serverUsernameController.text.trim().isEmpty &&
            _serverPasswordController.text.isEmpty &&
            _serverKeyController.text.trim().isEmpty;
      case VaultItemType.database:
        return _dbTypeController.text.trim().isEmpty &&
            _dbHostController.text.trim().isEmpty &&
            _dbNameController.text.trim().isEmpty &&
            _dbUserController.text.trim().isEmpty &&
            _dbPasswordController.text.isEmpty;
      case VaultItemType.cryptoWallet:
        return _cryptoNetworkController.text.trim().isEmpty &&
            _cryptoAddressController.text.trim().isEmpty &&
            _cryptoSeedController.text.trim().isEmpty;
      default:
        return _usernameController.text.isEmpty &&
            _passwordController.text.isEmpty &&
            _totpController.text.trim().isEmpty &&
            _passkeys.isEmpty;
    }
  }

  String _editorScreenTitle(AppLocalizations l10n) {
    final isNew = widget.initialItem == null;
    switch (_effectiveType) {
      case VaultItemType.bankAccount:
        return isNew
            ? l10n.tr('Yeni Banka Hesabı', 'New Bank Account')
            : l10n.tr('Banka Hesabını Düzenle', 'Edit Bank Account');
      case VaultItemType.server:
        return isNew
            ? l10n.tr('Yeni Sunucu / SSH', 'New Server / SSH')
            : l10n.tr('Sunucuyu Düzenle', 'Edit Server');
      case VaultItemType.database:
        return isNew
            ? l10n.tr('Yeni Veritabanı', 'New Database')
            : l10n.tr('Veritabanını Düzenle', 'Edit Database');
      case VaultItemType.cryptoWallet:
        return isNew
            ? l10n.tr('Yeni Kripto Cüzdan', 'New Crypto Wallet')
            : l10n.tr('Kripto Cüzdanı Düzenle', 'Edit Crypto Wallet');
      default:
        return isNew
            ? l10n.tr('Yeni Hesap', 'New Login')
            : l10n.tr('Hesabı Düzenle', 'Edit Login');
    }
  }

  Future<void> _saveCredential() async {
    final title = _titleController.text.trim();
    if (_isFormCompletelyEmpty()) {
      Navigator.pop(context);
      return;
    }

    setState(() => _isSaving = true);
    final vault = context.read<VaultProvider>();

    final newPassword = _passwordController.text;
    final List<String> updatedHistory = List<String>.from(
      widget.initialItem?.passwordHistory ?? const [],
    );

    if (widget.initialItem != null &&
        _initialPassword.isNotEmpty &&
        newPassword != _initialPassword) {
      if (!updatedHistory.contains(_initialPassword)) {
        updatedHistory.insert(0, _initialPassword);
        if (updatedHistory.length > 10) updatedHistory.removeLast();
      }
      _passwordLastModified = DateTime.now().toUtc();
    } else if (widget.initialItem == null && newPassword.isNotEmpty) {
      _passwordLastModified = DateTime.now().toUtc();
    }

    int? customDays;
    DateTime? customDate;
    if (_reminderMode == 1) {
      final parsed = int.tryParse(_customDaysController.text.trim());
      if (parsed != null && parsed > 0) {
        customDays = parsed;
      }
    } else if (_reminderMode == 2) {
      customDate = _selectedReminderDate;
    } else if (_reminderMode == 3) {
      customDays = -1;
    }

    final fallbackTitle = _defaultTitleForType();

    final updatedItem = (widget.initialItem ?? _createBaseItem(vault))
        .copyWith(
          title: title.isEmpty ? fallbackTitle : title,
          username: _usernameController.text.trim(),
          password: newPassword,
          website: _websiteController.text.trim(),
          totpSecret: _totpController.text.trim(),
          passkeys: _passkeys,
          content: _notesController.text.trim(),
          bankName: _bankNameController.text.trim(),
          bankAccountHolder: _bankHolderController.text.trim(),
          bankIban: _bankIbanController.text.trim(),
          bankBicSwift: _bankBicController.text.trim(),
          bankAccountNumber: _bankAccountNumberController.text.trim(),
          bankRoutingNumber: _bankRoutingController.text.trim(),
          serverHost: _serverHostController.text.trim(),
          serverPort: _serverPortController.text.trim(),
          serverUsername: _serverUsernameController.text.trim(),
          serverPassword: _serverPasswordController.text,
          serverKey: _serverKeyController.text.trim(),
          databaseType: _dbTypeController.text.trim(),
          databaseHost: _dbHostController.text.trim(),
          databasePort: _dbPortController.text.trim(),
          databaseName: _dbNameController.text.trim(),
          databaseUser: _dbUserController.text.trim(),
          databasePassword: _dbPasswordController.text,
          cryptoNetwork: _cryptoNetworkController.text.trim(),
          cryptoWalletAddress: _cryptoAddressController.text.trim(),
          cryptoSeedPhrase: _cryptoSeedController.text.trim(),
          folderId: _folderId,
          clearFolderId: _folderId == null,
          tags: _tags,
          customFields: _customFields,
          revisions: _revisions,
          passwordHistory: updatedHistory,
          passwordLastModified: _passwordLastModified,
          customExpiryDays: customDays,
          clearCustomExpiryDays: customDays == null,
          customReminderDate: customDate,
          clearCustomReminderDate: customDate == null,
          isFavorite: _isFavorite,
          isPinned: _isPinned,
        );

    await vault.saveItem(updatedItem);

    _originalTitle = _titleController.text;
    _originalUsername = _usernameController.text;
    _initialPassword = _passwordController.text;
    _originalWebsite = _websiteController.text;
    _originalTotp = _totpController.text;
    _originalNotes = _notesController.text;
    _originalFolderId = _folderId;
    _originalReminderMode = _reminderMode;
    _originalCustomDays = _customDaysController.text;
    _originalReminderDate = _selectedReminderDate;
    _originalSpecialSnapshot = _computeSpecialSnapshot();
    _originalMetaSnapshot = _computeMetaSnapshot();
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
            'Hesap bilgilerindeki değişiklikler kaydedilmedi. Çıkmak istediğinize emin misiniz?',
            'Your login changes are unsaved. Discard and leave?',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(l10n.tr('Düzenlemeye Devam Et', 'Keep Editing')),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: TextButton.styleFrom(foregroundColor: Colors.red),
            child: Text(l10n.tr('Kaydetmeden Çık', 'Discard')),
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
    final auth = context.watch<AuthProvider>();
    final passHistory = widget.initialItem?.passwordHistory ?? const [];
    final liveTotp = TotpService.generateDetailed(_totpController.text.trim());
    final websiteCheck = AuditService.checkWebsiteSecurity(
      _websiteController.text,
    );

    final screenWidth = MediaQuery.sizeOf(context).width;
    final isCompactBar = screenWidth < 420;
    final actionStyle = isCompactBar
        ? IconButton.styleFrom(
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            minimumSize: const Size(30, 34),
            padding: EdgeInsets.zero,
            visualDensity: VisualDensity.compact,
          )
        : null;
    final actionIconSize = isCompactBar ? 19.0 : 22.0;
    final hasTotpActive =
        _showTotpField || _totpController.text.trim().isNotEmpty;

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
          leadingWidth: isCompactBar ? 38 : null,
          titleSpacing: isCompactBar ? 2 : null,
          title: Text(
            _editorScreenTitle(l10n),
            overflow: TextOverflow.ellipsis,
          ),
          actions: [
            if (widget.initialItem != null)
              IconButton(
                style: actionStyle,
                iconSize: actionIconSize,
                icon: const Icon(Icons.history),
                tooltip: l10n.tr('Sürüm Geçmişi', 'Version History'),
                onPressed: () {
                  RevisionHistorySheet.show(
                    context,
                    item: widget.initialItem!.copyWith(
                      title: _titleController.text,
                      password: _passwordController.text,
                      content: _notesController.text,
                      revisions: _revisions,
                    ),
                    onRestore: (rev) {
                      setState(() {
                        _titleController.text = rev.title;
                        if (rev.password.isNotEmpty) {
                          _passwordController.text = rev.password;
                        }
                        _notesController.text = rev.content;
                      });
                    },
                  );
                },
              ),
            if (_isStandardCredential) ...[
              IconButton(
                key: const Key('cred_action_2fa'),
                style: actionStyle,
                iconSize: actionIconSize,
                icon: const Icon(Icons.qr_code_2_rounded),
                color: hasTotpActive ? theme.colorScheme.primary : null,
                tooltip: l10n.tr('2FA Ekle', 'Add 2FA'),
                onPressed: () {
                  if (!_showTotpField) {
                    setState(() => _showTotpField = true);
                  } else if (_totpController.text.trim().isEmpty) {
                    setState(() => _showTotpField = false);
                  } else {
                    _scanTotpQr();
                  }
                },
              ),
              IconButton(
                key: const Key('cred_action_passkey'),
                style: actionStyle,
                iconSize: actionIconSize,
                icon: const Icon(Icons.fingerprint),
                color: _passkeys.isNotEmpty ? Colors.purpleAccent : null,
                tooltip: l10n.addPasskey,
                onPressed: _showAddPasskeyDialog,
              ),
              IconButton(
                key: const Key('cred_action_reminder'),
                style: actionStyle,
                iconSize: actionIconSize,
                icon: Icon(
                  _hasActiveReminder
                      ? Icons.notifications_active
                      : Icons.notifications_none_outlined,
                ),
                color: _hasActiveReminder ? Colors.amber : null,
                tooltip: l10n.tr(
                  'Şifre Yenileme Hatırlatıcısı',
                  'Password Renewal Reminder',
                ),
                onPressed: () => _showReminderDialog(auth),
              ),
            ],
            IconButton(
              style: actionStyle,
              iconSize: actionIconSize,
              icon: Icon(_isPinned ? Icons.push_pin : Icons.push_pin_outlined),
              tooltip: l10n.tr('Başa Sabitle', 'Pin'),
              color: _isPinned ? theme.colorScheme.primary : null,
              onPressed: () => setState(() => _isPinned = !_isPinned),
            ),
            IconButton(
              style: actionStyle,
              iconSize: actionIconSize,
              icon: Icon(_isFavorite ? Icons.star : Icons.star_border),
              tooltip: l10n.tr('Favorilere Ekle', 'Favorite'),
              color: _isFavorite ? Colors.amber : null,
              onPressed: () => setState(() => _isFavorite = !_isFavorite),
            ),
            if (_isSaving)
              const Padding(
                padding: EdgeInsets.all(10),
                child: SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              )
            else
              IconButton(
                style: actionStyle,
                iconSize: actionIconSize,
                icon: const Icon(Icons.check),
                tooltip: l10n.save,
                onPressed: _saveCredential,
              ),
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
                    prefixIcon: const Icon(Icons.label_outline),
                  ),
                ),
                FolderSelector(
                  padding: const EdgeInsets.only(top: 12),
                  selectedFolderId: _folderId,
                  onChanged: (v) => setState(() => _folderId = v),
                ),
                if (_effectiveType == VaultItemType.bankAccount) ...[
                  const SizedBox(height: 16),
                  TextField(
                    key: const Key('bank_name_field'),
                    controller: _bankNameController,
                    decoration: InputDecoration(
                      labelText: l10n.tr('Banka Adı', 'Bank Name'),
                      prefixIcon: const Icon(Icons.account_balance_outlined),
                    ),
                  ),
                  const SizedBox(height: 16),
                  TextField(
                    key: const Key('bank_holder_field'),
                    controller: _bankHolderController,
                    decoration: InputDecoration(
                      labelText: l10n.tr('Hesap Sahibi', 'Account Holder'),
                      prefixIcon: const Icon(Icons.person_outline),
                    ),
                  ),
                  const SizedBox(height: 16),
                  TextField(
                    key: const Key('bank_iban_field'),
                    controller: _bankIbanController,
                    onChanged: (_) => setState(() {}),
                    decoration: InputDecoration(
                      labelText: 'IBAN',
                      prefixIcon: const Icon(Icons.numbers),
                      helperText: _bankIbanController.text.trim().isEmpty
                          ? null
                          : (IbanValidator.isValid(_bankIbanController.text)
                              ? l10n.tr('Geçerli IBAN (ISO 7064)', 'Valid IBAN (ISO 7064)')
                              : l10n.tr('IBAN biçimi doğrulanamadı', 'IBAN checksum invalid')),
                      suffixIcon: IconButton(
                        icon: const Icon(Icons.copy),
                        onPressed: () {
                          if (_bankIbanController.text.trim().isNotEmpty) {
                            _copyField(_bankIbanController.text.trim(), 'IBAN');
                          }
                        },
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  TextField(
                    key: const Key('bank_bic_field'),
                    controller: _bankBicController,
                    decoration: const InputDecoration(
                      labelText: 'BIC / SWIFT',
                      prefixIcon: Icon(Icons.public),
                    ),
                  ),
                  const SizedBox(height: 16),
                  TextField(
                    key: const Key('bank_account_number_field'),
                    controller: _bankAccountNumberController,
                    obscureText: _obscureBankAccountNumber,
                    decoration: InputDecoration(
                      labelText: l10n.tr('Hesap Numarası', 'Account Number'),
                      prefixIcon: const Icon(Icons.tag),
                      suffixIcon: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            icon: Icon(
                              _obscureBankAccountNumber
                                  ? Icons.visibility
                                  : Icons.visibility_off,
                            ),
                            onPressed: () => setState(
                              () => _obscureBankAccountNumber = !_obscureBankAccountNumber,
                            ),
                          ),
                          IconButton(
                            icon: const Icon(Icons.copy),
                            onPressed: () {
                              if (_bankAccountNumberController.text.trim().isNotEmpty) {
                                _copyField(
                                  _bankAccountNumberController.text.trim(),
                                  l10n.tr('Hesap Numarası', 'Account Number'),
                                );
                              }
                            },
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  TextField(
                    key: const Key('bank_routing_field'),
                    controller: _bankRoutingController,
                    decoration: InputDecoration(
                      labelText: l10n.tr('Şube / Yönlendirme Kodu', 'Routing / Branch Code'),
                      prefixIcon: const Icon(Icons.alt_route),
                    ),
                  ),
                ] else if (_effectiveType == VaultItemType.server) ...[
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      Expanded(
                        flex: 3,
                        child: TextField(
                          key: const Key('server_host_field'),
                          controller: _serverHostController,
                          decoration: InputDecoration(
                            labelText: l10n.tr('Sunucu Adresi / Host', 'Server Host'),
                            prefixIcon: const Icon(Icons.dns_outlined),
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: TextField(
                          key: const Key('server_port_field'),
                          controller: _serverPortController,
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(
                            labelText: 'Port',
                            hintText: '22',
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  TextField(
                    key: const Key('server_username_field'),
                    controller: _serverUsernameController,
                    decoration: InputDecoration(
                      labelText: l10n.tr('SSH Kullanıcı Adı', 'SSH Username'),
                      prefixIcon: const Icon(Icons.person_outline),
                    ),
                  ),
                  const SizedBox(height: 16),
                  TextField(
                    key: const Key('server_password_field'),
                    controller: _serverPasswordController,
                    obscureText: _obscureServerPassword,
                    decoration: InputDecoration(
                      labelText: l10n.tr('SSH Parolası', 'SSH Password'),
                      prefixIcon: const Icon(Icons.lock_outline),
                      suffixIcon: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            icon: Icon(
                              _obscureServerPassword
                                  ? Icons.visibility
                                  : Icons.visibility_off,
                            ),
                            onPressed: () => setState(
                              () => _obscureServerPassword = !_obscureServerPassword,
                            ),
                          ),
                          IconButton(
                            icon: const Icon(Icons.auto_fix_high),
                            tooltip: l10n.tr('Güçlü Şifre Oluştur', 'Generate Password'),
                            onPressed: () async {
                              final gen = await PasswordGeneratorDialog.show(context);
                              if (gen != null && gen.isNotEmpty) {
                                setState(() => _serverPasswordController.text = gen);
                              }
                            },
                          ),
                          IconButton(
                            icon: const Icon(Icons.copy),
                            onPressed: () {
                              if (_serverPasswordController.text.isNotEmpty) {
                                _copyField(
                                  _serverPasswordController.text,
                                  l10n.tr('SSH Parolası', 'SSH Password'),
                                );
                              }
                            },
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Actions(
                    actions: <Type, Action<Intent>>{
                      if (_obscureServerKey)
                        CopySelectionTextIntent: DoNothingAction(),
                    },
                    child: ValueListenableBuilder<TextEditingValue>(
                      valueListenable: _serverKeyController,
                      builder: (ctx, val, child) => Semantics(
                        obscured: _obscureServerKey,
                        excludeSemantics: _obscureServerKey,
                        label: l10n.tr('SSH Özel Anahtarı', 'SSH Private Key'),
                        value: _obscureServerKey
                            ? MaskedSecretEditingController.maskPreservingNewlines(
                                val.text,
                              )
                            : null,
                        child: child,
                      ),
                      child: TextField(
                        key: const Key('server_key_field'),
                        controller: _serverKeyController,
                        maxLines: 5,
                        minLines: 2,
                        obscureText: false,
                        autocorrect: false,
                        enableSuggestions: false,
                        enableIMEPersonalizedLearning: false,
                        spellCheckConfiguration:
                            const SpellCheckConfiguration.disabled(),
                        keyboardType: _obscureServerKey
                            ? TextInputType.visiblePassword
                            : TextInputType.multiline,
                        textInputAction: TextInputAction.newline,
                        contextMenuBuilder: (ctx, editableTextState) {
                          final items = editableTextState.contextMenuButtonItems;
                          const allowedWhenMasked = <ContextMenuButtonType>{
                            ContextMenuButtonType.paste,
                            ContextMenuButtonType.selectAll,
                            ContextMenuButtonType.delete,
                          };
                          final filtered = _obscureServerKey
                              ? items
                                  .where((i) => allowedWhenMasked.contains(i.type))
                                  .toList()
                              : items;
                          return AdaptiveTextSelectionToolbar.buttonItems(
                            anchors: editableTextState.contextMenuAnchors,
                            buttonItems: filtered,
                          );
                        },
                        style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
                        decoration: InputDecoration(
                          labelText: l10n.tr('SSH Özel Anahtarı', 'SSH Private Key'),
                          alignLabelWithHint: true,
                          suffixIcon: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              IconButton(
                                icon: Icon(
                                  _obscureServerKey
                                      ? Icons.visibility
                                      : Icons.visibility_off,
                                ),
                                onPressed: () => setState(() {
                                  _obscureServerKey = !_obscureServerKey;
                                  _serverKeyController.obscured = _obscureServerKey;
                                }),
                              ),
                              IconButton(
                                icon: const Icon(Icons.copy),
                                onPressed: () {
                                  if (_serverKeyController.text.isNotEmpty) {
                                    _copyField(
                                      _serverKeyController.text,
                                      l10n.tr('SSH Özel Anahtarı', 'SSH Private Key'),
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
                ] else if (_effectiveType == VaultItemType.database) ...[
                  const SizedBox(height: 16),
                  TextField(
                    key: const Key('db_type_field'),
                    controller: _dbTypeController,
                    decoration: InputDecoration(
                      labelText: l10n.tr('Veritabanı Türü', 'Database Engine'),
                      hintText: 'PostgreSQL, MySQL, MongoDB, Redis...',
                      prefixIcon: const Icon(Icons.storage_outlined),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      Expanded(
                        flex: 3,
                        child: TextField(
                          key: const Key('db_host_field'),
                          controller: _dbHostController,
                          decoration: InputDecoration(
                            labelText: l10n.tr('Sunucu / Host', 'Host'),
                            prefixIcon: const Icon(Icons.dns_outlined),
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: TextField(
                          key: const Key('db_port_field'),
                          controller: _dbPortController,
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(
                            labelText: 'Port',
                            hintText: '5432',
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  TextField(
                    key: const Key('db_name_field'),
                    controller: _dbNameController,
                    decoration: InputDecoration(
                      labelText: l10n.tr('Veritabanı Adı', 'Database Name'),
                      prefixIcon: const Icon(Icons.dataset_outlined),
                    ),
                  ),
                  const SizedBox(height: 16),
                  TextField(
                    key: const Key('db_user_field'),
                    controller: _dbUserController,
                    decoration: InputDecoration(
                      labelText: l10n.tr('Kullanıcı Adı', 'Database User'),
                      prefixIcon: const Icon(Icons.person_outline),
                    ),
                  ),
                  const SizedBox(height: 16),
                  TextField(
                    key: const Key('db_password_field'),
                    controller: _dbPasswordController,
                    obscureText: _obscureDbPassword,
                    decoration: InputDecoration(
                      labelText: l10n.tr('Veritabanı Şifresi', 'Database Password'),
                      prefixIcon: const Icon(Icons.lock_outline),
                      suffixIcon: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            icon: Icon(
                              _obscureDbPassword
                                  ? Icons.visibility
                                  : Icons.visibility_off,
                            ),
                            onPressed: () => setState(
                              () => _obscureDbPassword = !_obscureDbPassword,
                            ),
                          ),
                          IconButton(
                            icon: const Icon(Icons.auto_fix_high),
                            tooltip: l10n.tr('Güçlü Şifre Oluştur', 'Generate Password'),
                            onPressed: () async {
                              final gen = await PasswordGeneratorDialog.show(context);
                              if (gen != null && gen.isNotEmpty) {
                                setState(() => _dbPasswordController.text = gen);
                              }
                            },
                          ),
                          IconButton(
                            icon: const Icon(Icons.copy),
                            onPressed: () {
                              if (_dbPasswordController.text.isNotEmpty) {
                                _copyField(
                                  _dbPasswordController.text,
                                  l10n.tr('Veritabanı Şifresi', 'Database Password'),
                                );
                              }
                            },
                          ),
                        ],
                      ),
                    ),
                  ),
                ] else if (_effectiveType == VaultItemType.cryptoWallet) ...[
                  const SizedBox(height: 16),
                  TextField(
                    key: const Key('crypto_network_field'),
                    controller: _cryptoNetworkController,
                    decoration: InputDecoration(
                      labelText: l10n.tr('Ağ / Blockchain', 'Network / Blockchain'),
                      hintText: 'Ethereum, Bitcoin, Solana...',
                      prefixIcon: const Icon(Icons.currency_bitcoin_rounded),
                    ),
                  ),
                  const SizedBox(height: 16),
                  TextField(
                    key: const Key('crypto_address_field'),
                    controller: _cryptoAddressController,
                    decoration: InputDecoration(
                      labelText: l10n.tr('Cüzdan Adresi', 'Wallet Address'),
                      prefixIcon: const Icon(Icons.account_balance_wallet_outlined),
                      suffixIcon: IconButton(
                        icon: const Icon(Icons.copy),
                        onPressed: () {
                          if (_cryptoAddressController.text.trim().isNotEmpty) {
                            _copyField(
                              _cryptoAddressController.text.trim(),
                              l10n.tr('Cüzdan Adresi', 'Wallet Address'),
                            );
                          }
                        },
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Actions(
                    actions: <Type, Action<Intent>>{
                      if (_obscureCryptoSeed)
                        CopySelectionTextIntent: DoNothingAction(),
                    },
                    child: ValueListenableBuilder<TextEditingValue>(
                      valueListenable: _cryptoSeedController,
                      builder: (ctx, val, child) => Semantics(
                        obscured: _obscureCryptoSeed,
                        excludeSemantics: _obscureCryptoSeed,
                        label: l10n.tr(
                          'Kurtarma İfadesi (Seed Phrase)',
                          'Recovery Seed Phrase',
                        ),
                        value: _obscureCryptoSeed
                            ? MaskedSecretEditingController.maskPreservingNewlines(
                                val.text,
                              )
                            : null,
                        child: child,
                      ),
                      child: TextField(
                        key: const Key('crypto_seed_field'),
                        controller: _cryptoSeedController,
                        maxLines: 4,
                        minLines: 2,
                        obscureText: false,
                        autocorrect: false,
                        enableSuggestions: false,
                        enableIMEPersonalizedLearning: false,
                        spellCheckConfiguration:
                            const SpellCheckConfiguration.disabled(),
                        keyboardType: _obscureCryptoSeed
                            ? TextInputType.visiblePassword
                            : TextInputType.multiline,
                        textInputAction: TextInputAction.newline,
                        contextMenuBuilder: (ctx, editableTextState) {
                          final items = editableTextState.contextMenuButtonItems;
                          const allowedWhenMasked = <ContextMenuButtonType>{
                            ContextMenuButtonType.paste,
                            ContextMenuButtonType.selectAll,
                            ContextMenuButtonType.delete,
                          };
                          final filtered = _obscureCryptoSeed
                              ? items
                                  .where((i) => allowedWhenMasked.contains(i.type))
                                  .toList()
                              : items;
                          return AdaptiveTextSelectionToolbar.buttonItems(
                            anchors: editableTextState.contextMenuAnchors,
                            buttonItems: filtered,
                          );
                        },
                        style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
                        decoration: InputDecoration(
                          labelText: l10n.tr(
                            'Kurtarma İfadesi (Seed Phrase)',
                            'Recovery Seed Phrase',
                          ),
                          alignLabelWithHint: true,
                          suffixIcon: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              IconButton(
                                icon: Icon(
                                  _obscureCryptoSeed
                                      ? Icons.visibility
                                      : Icons.visibility_off,
                                ),
                                onPressed: () => setState(() {
                                  _obscureCryptoSeed = !_obscureCryptoSeed;
                                  _cryptoSeedController.obscured = _obscureCryptoSeed;
                                }),
                              ),
                              IconButton(
                                icon: const Icon(Icons.copy),
                                onPressed: () {
                                  if (_cryptoSeedController.text.isNotEmpty) {
                                    _copyField(
                                      _cryptoSeedController.text,
                                      'Seed Phrase',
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
                ] else ...[
                  const SizedBox(height: 16),
                  TextField(
                    controller: _usernameController,
                    decoration: InputDecoration(
                      labelText: l10n.tr('Kullanıcı Adı', 'Username'),
                      prefixIcon: const Icon(Icons.person_outline),
                      suffixIcon: IconButton(
                        icon: const Icon(Icons.copy),
                        onPressed: () {
                          if (_usernameController.text.isNotEmpty) {
                            _copyField(
                              _usernameController.text,
                              l10n.tr('Kullanıcı adı', 'Username'),
                            );
                          }
                        },
                      ),
                    ),
                  ),
                const SizedBox(height: 16),
                TextField(
                  controller: _passwordController,
                  obscureText: _obscurePassword,
                  onChanged: (_) => setState(() {
                    _breachCount = null;
                    _breachError = null;
                  }),
                  decoration: InputDecoration(
                    labelText: l10n.tr('Şifre', 'Password'),
                    prefixIcon: const Icon(Icons.lock_outline),
                    suffixIcon: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          icon: Icon(
                            _obscurePassword
                                ? Icons.visibility
                                : Icons.visibility_off,
                          ),
                          onPressed: () => setState(
                            () => _obscurePassword = !_obscurePassword,
                          ),
                        ),
                        IconButton(
                          icon: const Icon(Icons.auto_fix_high),
                          tooltip: l10n.tr('Güçlü Şifre Oluştur', 'Generate Password'),
                          onPressed: _openPasswordGenerator,
                        ),
                        IconButton(
                          icon: const Icon(Icons.copy),
                          onPressed: () {
                            if (_passwordController.text.isNotEmpty) {
                              _copyField(
                                _passwordController.text,
                                l10n.tr('Parola', 'Password'),
                              );
                            }
                          },
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    TextButton.icon(
                      onPressed:
                          _isCheckingBreach ? null : _checkPasswordBreach,
                      icon: _isCheckingBreach
                          ? const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.security, size: 18),
                      label: Text(l10n.hibpCheckLabel),
                    ),
                    if (_passwordLastModified != null)
                      Text(
                        '${l10n.tr("Son değişim", "Last changed")}: ${DateFormat('dd.MM.yyyy').format(_passwordLastModified!)}',
                        style: TextStyle(fontSize: 12, color: theme.hintColor),
                      ),
                  ],
                ),
                if (_breachCount != null)
                  Container(
                    padding: const EdgeInsets.all(10),
                    margin: const EdgeInsets.only(bottom: 12),
                    decoration: BoxDecoration(
                      color: _breachCount! > 0
                          ? Colors.redAccent.withValues(alpha: 0.15)
                          : Colors.greenAccent.withValues(alpha: 0.15),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          _breachCount! > 0
                              ? Icons.warning_amber_rounded
                              : Icons.verified_user,
                          color: _breachCount! > 0
                              ? Colors.redAccent
                              : Colors.green,
                          size: 20,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            _breachCount! > 0
                                ? 'UYARI: Bu şifre $_breachCount kez veri sızıntılarında görülmüş! Değiştirmeniz önerilir.'
                                : 'Harika! Bu şifre bilinen sızıntılarda yer almıyor.',
                            style: TextStyle(
                              fontSize: 12,
                              color: _breachCount! > 0
                                  ? Colors.redAccent
                                  : Colors.green,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                if (_breachError != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: Text(
                      _breachError!,
                      style: const TextStyle(fontSize: 12, color: Colors.orange),
                    ),
                  ),
                const SizedBox(height: 8),
                TextField(
                  controller: _websiteController,
                  keyboardType: TextInputType.url,
                  onChanged: (_) => setState(() {}),
                  decoration: InputDecoration(
                    labelText: l10n.tr('Web Sitesi', 'Website'),
                    prefixIcon: const Icon(Icons.language),
                  ),
                ),
                if (websiteCheck.issueType != null &&
                    websiteCheck.reason != null) ...[
                  const SizedBox(height: 6),
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: Colors.orange.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: Colors.orange.withValues(alpha: 0.4),
                      ),
                    ),
                    child: Row(
                      children: [
                        const Icon(
                          Icons.phishing,
                          color: Colors.orange,
                          size: 18,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            websiteCheck.reason!,
                            style: const TextStyle(
                              fontSize: 12,
                              color: Colors.orange,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                if (_showTotpField || _totpController.text.trim().isNotEmpty) ...[
                  const SizedBox(height: 16),
                  TextField(
                    key: const Key('cred_totp_field'),
                    controller: _totpController,
                    onChanged: (_) => setState(() {}),
                    decoration: InputDecoration(
                      labelText: l10n.tr('2FA Anahtarı', '2FA Key'),
                      hintText: 'Base32 / otpauth://',
                      prefixIcon: const Icon(Icons.qr_code),
                      suffixIcon: IconButton(
                        icon: const Icon(Icons.qr_code_scanner),
                        tooltip: l10n.tr('QR Tara', 'Scan QR'),
                        onPressed: _scanTotpQr,
                      ),
                    ),
                  ),
                  if (liveTotp.isValid) ...[
                    const SizedBox(height: 8),
                    Card(
                      color: theme.colorScheme.primary.withValues(alpha: 0.08),
                      child: ListTile(
                        dense: true,
                        leading: const Icon(Icons.timer_outlined),
                        title: Text(
                          liveTotp.formattedCode,
                          style: const TextStyle(
                            fontFamily: 'monospace',
                            fontWeight: FontWeight.bold,
                            fontSize: 18,
                            letterSpacing: 2,
                          ),
                        ),
                        subtitle: Text(
                          '${liveTotp.remainingSeconds} / ${liveTotp.period} ${l10n.tr("sn", "s")}',
                        ),
                        trailing: IconButton(
                          icon: const Icon(Icons.copy, size: 18),
                          onPressed: () => _copyField(liveTotp.code, '2FA'),
                        ),
                      ),
                    ),
                  ],
                ],
                if (_passkeys.isNotEmpty) ...[
                  const SizedBox(height: 16),
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: theme.colorScheme.surfaceContainerHighest
                          .withValues(alpha: 0.35),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: Colors.purpleAccent.withValues(alpha: 0.3),
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            const Icon(
                              Icons.fingerprint,
                              color: Colors.purpleAccent,
                              size: 18,
                            ),
                            const SizedBox(width: 6),
                            const Expanded(
                              child: Text(
                                'Passkey',
                                style: TextStyle(
                                  fontWeight: FontWeight.bold,
                                  fontSize: 13.5,
                                ),
                              ),
                            ),
                            IconButton(
                              visualDensity: VisualDensity.compact,
                              icon: const Icon(Icons.add, size: 18),
                              tooltip: l10n.addPasskey,
                              onPressed: _showAddPasskeyDialog,
                            ),
                          ],
                        ),
                        ..._passkeys.asMap().entries.map((entry) {
                          final index = entry.key;
                          final p = entry.value;
                          return Card(
                            margin: const EdgeInsets.symmetric(vertical: 4),
                            color: theme.colorScheme.surface,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(10),
                              side: BorderSide(
                                color: Colors.purpleAccent.withValues(alpha: 0.2),
                              ),
                            ),
                            child: ListTile(
                              dense: true,
                              leading: const CircleAvatar(
                                radius: 15,
                                backgroundColor: Color(0x22AB47BC),
                                child: Icon(
                                  Icons.fingerprint,
                                  color: Colors.purpleAccent,
                                  size: 18,
                                ),
                              ),
                              title: Text(
                                p.rpId,
                                style: const TextStyle(fontWeight: FontWeight.w600),
                              ),
                              subtitle: Text(
                                p.userName.isNotEmpty
                                    ? p.userName
                                    : _usernameController.text,
                                style: const TextStyle(fontSize: 11),
                              ),
                              trailing: IconButton(
                                icon: const Icon(
                                  Icons.delete_outline,
                                  color: Colors.redAccent,
                                  size: 20,
                                ),
                                tooltip: l10n.delete,
                                onPressed: () {
                                  setState(() {
                                    _passkeys.removeAt(index);
                                  });
                                },
                              ),
                            ),
                          );
                        }),
                      ],
                    ),
                  ),
                ],
                ],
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
                  maxLines: 3,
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
                if (passHistory.isNotEmpty) ...[
                  const SizedBox(height: 24),
                  Text(
                    l10n.tr(
                      'Eski Şifre Geçmişi (${passHistory.length})',
                      'Password History (${passHistory.length})',
                    ),
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 8),
                  ...passHistory.map(
                    (oldPass) => Card(
                      child: ListTile(
                        dense: true,
                        title: Text(
                          '•' * oldPass.length,
                          style: const TextStyle(fontFamily: 'monospace'),
                        ),
                        subtitle: Text(l10n.tr('Önceki parola', 'Previous password')),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IconButton(
                              icon: const Icon(Icons.restore, size: 18),
                              tooltip: l10n.tr('Bu Parolayı Geri Yükle', 'Restore Password'),
                              onPressed: () {
                                setState(() {
                                  _passwordController.text = oldPass;
                                });
                              },
                            ),
                            IconButton(
                              icon: const Icon(Icons.copy, size: 18),
                              onPressed: () => _copyField(
                                oldPass,
                                l10n.tr('Eski parola', 'Previous password'),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _AddPasskeyDialog extends StatefulWidget {
  final String suggestedRpId;
  final String initialUsername;

  const _AddPasskeyDialog({
    required this.suggestedRpId,
    required this.initialUsername,
  });

  @override
  State<_AddPasskeyDialog> createState() => _AddPasskeyDialogState();
}

class _AddPasskeyDialogState extends State<_AddPasskeyDialog> {
  late final TextEditingController _rpController;
  late final TextEditingController _userController;
  late final TextEditingController _credIdController;
  String? _rpError;

  @override
  void initState() {
    super.initState();
    _rpController = TextEditingController(text: widget.suggestedRpId);
    _userController = TextEditingController(text: widget.initialUsername);
    _credIdController = TextEditingController();
  }

  @override
  void dispose() {
    _rpController.dispose();
    _userController.dispose();
    _credIdController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return AlertDialog(
      title: Row(
        children: [
          const Icon(Icons.fingerprint, color: Colors.purpleAccent),
          const SizedBox(width: 8),
          Expanded(child: Text(l10n.addPasskey)),
        ],
      ),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: _rpController,
              onChanged: (_) {
                if (_rpError != null) setState(() => _rpError = null);
              },
              decoration: InputDecoration(
                labelText: l10n.tr('Alan Adı', 'Domain'),
                errorText: _rpError,
                prefixIcon: const Icon(Icons.language),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _userController,
              decoration: InputDecoration(
                labelText: l10n.tr('Kullanıcı Adı', 'Username'),
                prefixIcon: const Icon(Icons.person_outline),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _credIdController,
              decoration: InputDecoration(
                labelText: l10n.tr('Kimlik ID', 'Credential ID'),
                hintText: l10n.tr('Otomatik', 'Auto'),
                prefixIcon: const Icon(Icons.key),
              ),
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
            final rpId = _rpController.text.trim();
            if (rpId.isEmpty) {
              setState(() {
                _rpError = l10n.tr('Alan adı gerekli', 'Domain is required');
              });
              return;
            }
            final rawCredId = _credIdController.text.trim();
            final credId = rawCredId.isNotEmpty
                ? rawCredId
                : base64UrlEncode(
                    List<int>.generate(16, (_) => Random.secure().nextInt(256)),
                  );
            final userName = _userController.text.trim();

            Navigator.pop(
              context,
              VaultPasskey(
                id: const Uuid().v4(),
                credentialId: credId,
                rpId: rpId,
                rpName: rpId,
                userName: userName,
                createdAt: DateTime.now().toUtc(),
              ),
            );
          },
          child: Text(l10n.add),
        ),
      ],
    );
  }
}
