import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;
import 'package:crypto/crypto.dart' as crypto_pkg;
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';
import '../constants.dart';
import '../main.dart' show rootNavigatorKey;
import '../models/connected_device.dart';
import '../services/biometric_service.dart';
import '../services/brand_icon_service.dart';
import '../services/crypto_service.dart';
import '../services/native_bridge_service.dart';
import '../services/offline_storage_service.dart';
import '../services/pairing_service.dart';
import '../services/security_log_service.dart';
import '../services/supabase_service.dart';
import '../services/totp_ticker_service.dart';

enum VaultLockStatus {
  needsSetup,
  lockedWithPass,
  mfaRequired,
  unlocked,
}

class AuthProvider with ChangeNotifier {
  final CryptoService _cryptoService;
  final SupabaseService _supabaseService;
  final BiometricService _biometricService;
  final SecurityLogService _securityLogService;
  final FlutterSecureStorage _secureStorage;
  final GlobalKey<NavigatorState>? _navigatorKey;

  AuthProvider({
    CryptoService? cryptoService,
    SupabaseService? supabaseService,
    BiometricService? biometricService,
    SecurityLogService? securityLogService,
    FlutterSecureStorage? secureStorage,
    GlobalKey<NavigatorState>? navigatorKey,
  })  : _cryptoService = cryptoService ?? CryptoService(),
        _supabaseService = supabaseService ?? SupabaseService(),
        _biometricService = biometricService ?? BiometricService(),
        _securityLogService = securityLogService ?? SecurityLogService(),
        _secureStorage = secureStorage ??
            const FlutterSecureStorage(
              aOptions: AndroidOptions(encryptedSharedPreferences: true),
              mOptions: MacOsOptions(useDataProtectionKeyChain: false),
            ),
        _navigatorKey = navigatorKey;

  VaultLockStatus _status = VaultLockStatus.needsSetup;
  List<int>? _masterKey;
  String? _currentUserEmail;
  String? _currentSalt;
  bool _canUseBiometrics = false;
  bool _isBiometricEnabled = false;
  bool _biometricDisabledDueToFailures = false;
  bool _isQuickPinEnabled = false;
  bool _isDuressEnabled = false;
  bool _isDuressMode = false;
  bool _preferArgon2id = true;
  bool _hasVerifiedMfa = false;
  DateTime? _twoFactorLastVerified;
  int _twoFactorRepromptDays = 30;
  int _globalPasswordExpiryDays = 90;
  int _failedAttempts = 0;
  DateTime? _lockoutUntil;
  int _autoLockSuppressionDepth = 0;
  int _suppressUntilResumedCount = 0;
  Timer? _resumeGraceTimer;
  Timer? _resumeFallbackTimer;
  String? _errorMessage;
  bool _isDisposed = false;
  bool _isInitialLocalStateLoaded = false;
  bool _isBiometricUnlockInFlight = false;
  int _sessionEpoch = 0;
  Future<bool>? _cloudInitFuture;
  String? _localDeviceId;
  DateTime? _lastDeviceRegisterAt;
  bool _isRevocationSignOutInFlight = false;

  VaultLockStatus get status => _status;
  bool get isInitialLocalStateLoaded => _isInitialLocalStateLoaded;
  CryptoService get cryptoService => _cryptoService;
  bool get isUnlocked =>
      _status == VaultLockStatus.unlocked && _masterKey != null;
  List<int>? get masterKey => _masterKey;
  String? get currentUserEmail => _currentUserEmail;
  String? get currentSalt => _currentSalt;
  bool get canUseBiometrics => _canUseBiometrics;
  bool get isBiometricEnabled => _isBiometricEnabled;
  bool get isBiometricTemporarilyDisabled => _biometricDisabledDueToFailures;
  bool get canUseBiometricsNow =>
      _canUseBiometrics &&
      _isBiometricEnabled &&
      !_biometricDisabledDueToFailures &&
      remainingLockout == Duration.zero;
  bool get isQuickPinEnabled => _isQuickPinEnabled;
  bool get isDuressEnabled => _isDuressEnabled;
  bool get isDuressMode => _isDuressMode;
  bool get preferArgon2id => _preferArgon2id;
  bool get isArgon2idActive =>
      _currentSalt != null && CryptoService.isArgon2idSalt(_currentSalt!);
  bool get hasVerifiedMfa => _hasVerifiedMfa;
  DateTime? get twoFactorLastVerified => _twoFactorLastVerified;
  int get twoFactorRepromptDays => _twoFactorRepromptDays;
  int get globalPasswordExpiryDays => _globalPasswordExpiryDays;
  int get failedAttempts => _failedAttempts;
  DateTime? get lockoutUntil => _lockoutUntil;
  bool get isAutoLockSuppressed =>
      _autoLockSuppressionDepth > 0 || _suppressUntilResumedCount > 0;
  String? get errorMessage => _errorMessage;
  String? get localDeviceId => _localDeviceId;

  static String get currentPlatformName {
    if (kIsWeb) return 'web';
    if (Platform.isMacOS) return 'macos';
    if (Platform.isWindows) return 'windows';
    if (Platform.isLinux) return 'linux';
    if (Platform.isAndroid) return 'android';
    if (Platform.isIOS) return 'ios';
    return 'unknown';
  }

  static String get currentFriendlyDeviceName {
    if (kIsWeb) return 'Web Browser';
    final platformLabel = switch (currentPlatformName) {
      'macos' => 'macOS',
      'windows' => 'Windows',
      'linux' => 'Linux',
      'android' => 'Android',
      'ios' => 'iOS',
      _ => 'MultiPad',
    };
    if (Platform.isMacOS || Platform.isWindows || Platform.isLinux) {
      try {
        var host = Platform.localHostname.trim();
        if (host.toLowerCase().endsWith('.local')) {
          host = host.substring(0, host.length - 6);
        }
        if (host.isNotEmpty) {
          return '$platformLabel • $host';
        }
      } catch (_) {}
    }
    return '$platformLabel Cihazı';
  }

  Future<String> getOrCreateLocalDeviceId() async {
    if (_localDeviceId != null && _localDeviceId!.isNotEmpty) {
      return _localDeviceId!;
    }
    final prefs = await SharedPreferences.getInstance();
    var existing = prefs.getString(AppConstants.keyLocalDeviceId)?.trim();
    if (existing == null || existing.isEmpty) {
      existing = const Uuid().v4();
      await prefs.setString(AppConstants.keyLocalDeviceId, existing);
    }
    _localDeviceId = existing;
    return existing;
  }

  /// Registers or refreshes the current device session in `public.user_devices`.
  Future<void> registerCurrentDeviceSession({bool force = false}) async {
    if (_isDisposed || _isDuressMode) return;
    if (!_supabaseService.hasActiveSession) {
      return;
    }
    final now = DateTime.now().toUtc();
    if (!force &&
        _lastDeviceRegisterAt != null &&
        now.difference(_lastDeviceRegisterAt!) < const Duration(minutes: 5)) {
      return;
    }
    try {
      final deviceId = await getOrCreateLocalDeviceId();
      final ok = await _supabaseService.registerCurrentDevice(
        deviceId: deviceId,
        deviceName: currentFriendlyDeviceName,
        platform: currentPlatformName,
        appVersion: AppConstants.appVersion,
      );
      if (ok) {
        _lastDeviceRegisterAt = now;
      }
    } catch (e) {
      debugPrint('registerCurrentDeviceSession warning: $e');
    }
  }

  /// Verifies device is not revoked, and if still active registers/refreshes its heartbeat.
  Future<void> _verifyActiveDeviceAndRegister({bool forceRegister = false}) async {
    if (_isDisposed || _isDuressMode || !isUnlocked) return;
    final revoked = await checkCurrentDeviceRevocation();
    if (revoked || _isDisposed || !isUnlocked) return;
    await registerCurrentDeviceSession(force: forceRegister);
  }

  /// Verifies whether this device was remotely revoked from another device.
  /// If revoked, immediately signs out locally and clears keys.
  Future<bool> checkCurrentDeviceRevocation() async {
    if (_isDisposed || _isDuressMode) {
      return false;
    }
    if (_isRevocationSignOutInFlight) {
      return true;
    }
    if (!_supabaseService.hasActiveSession) {
      return false;
    }
    try {
      final deviceId = await getOrCreateLocalDeviceId();
      final revoked = await _supabaseService.isDeviceRevoked(deviceId);
      if (revoked) {
        await handleRemoteDeviceRevocation();
        return true;
      }
    } catch (e) {
      debugPrint('checkCurrentDeviceRevocation notice: $e');
    }
    return false;
  }

  /// Invoked when Realtime or sync detects that this device's session was revoked.
  Future<void> handleRemoteDeviceRevocation() async {
    if (_isDisposed || _isRevocationSignOutInFlight) return;
    _isRevocationSignOutInFlight = true;
    try {
      await _securityLogService.logEvent(
        SecurityEventType.otherSessionsSignedOut,
        'Bu cihazın oturumu başka bir cihaz tarafından sonlandırıldı.',
        isWarning: true,
      );
      await logout();
      _errorMessage =
          'Bu cihazın oturumu başka bir cihaz tarafından sonlandırıldı. Tekrar giriş yapın.';
      if (!_isDisposed) {
        notifyListeners();
      }
    } finally {
      _isRevocationSignOutInFlight = false;
    }
  }

  /// Loads active connected devices for the current cloud account.
  Future<({List<ConnectedDevice> devices, bool tableUnavailable})>
      fetchConnectedDevices() async {
    final currentId = await getOrCreateLocalDeviceId();
    // Always verify revocation BEFORE heartbeating/registering so a remotely
    // revoked device never refreshes or attempts to resurrect its row.
    final wasRevoked = await checkCurrentDeviceRevocation();
    if (wasRevoked || _isDisposed || !isUnlocked) {
      return (devices: const <ConnectedDevice>[], tableUnavailable: false);
    }
    // Ensure current device appears even on first visit to Connected Devices screen
    await registerCurrentDeviceSession(force: false);
    final rows = await _supabaseService.fetchConnectedDevices();
    if (rows == null) {
      return (devices: const <ConnectedDevice>[], tableUnavailable: true);
    }
    final devices = rows
        .map((r) => ConnectedDevice.fromMap(r, currentDeviceId: currentId))
        .toList();
    // Pin current device at the top of the list
    devices.sort((a, b) {
      if (a.isCurrentDevice && !b.isCurrentDevice) return -1;
      if (!a.isCurrentDevice && b.isCurrentDevice) return 1;
      return b.lastSeenAt.compareTo(a.lastSeenAt);
    });
    return (devices: devices, tableUnavailable: false);
  }

  /// Revokes a single connected device session by [targetDeviceId].
  Future<bool> revokeSpecificDevice(String targetDeviceId) async {
    _errorMessage = null;
    try {
      final currentId = await getOrCreateLocalDeviceId();
      final ok = await _supabaseService.revokeDeviceSession(targetDeviceId);
      if (!ok) {
        _errorMessage = 'Cihaz oturumu bulunamadı veya zaten kapatılmış.';
        notifyListeners();
        return false;
      }
      await _securityLogService.logEvent(
        SecurityEventType.otherSessionsSignedOut,
        'Belirli bir cihazın oturumu sonlandırıldı.',
      );
      if (targetDeviceId == currentId) {
        await logout();
        return true;
      }
      notifyListeners();
      return true;
    } catch (e) {
      _errorMessage = 'Cihaz oturumu kapatılamadı: $e';
      notifyListeners();
      return false;
    }
  }

  bool _isTwoFactorSignatureValid = true;
  bool get isTwoFactorSignatureValid => _isTwoFactorSignatureValid;

  /// Evaluates whether a Two-Factor Authentication prompt is due based on the configured interval.
  bool isTwoFactorPromptDue({DateTime? now, int? intervalDays}) {
    final days = intervalDays ?? _twoFactorRepromptDays;
    if (days <= 0) return true;
    if (_twoFactorLastVerified == null) return true;
    if (!_isTwoFactorSignatureValid) return true; // Tampered signature forces 2FA re-prompt
    final currentTime = now ?? DateTime.now().toUtc();
    final difference = currentTime.difference(_twoFactorLastVerified!);
    if (difference.isNegative) return false; // Clock skew protection
    return difference >= Duration(days: days);
  }

  static const String _keyMfaIntegrityDeviceKey = 'multipad_mfa_integrity_device_key_v1';

  /// Writes a value into secure storage after best-effort deleting any prior
  /// entry so macOS Legacy Keychain creates a fresh item (`SecItemAdd`) under
  /// the current binary's ACL instead of failing on stale `SecItemUpdate` ACLs.
  Future<void> _writeSecureFresh({
    required String key,
    required String value,
  }) async {
    try {
      await _secureStorage.delete(key: key);
    } catch (_) {}
    await _secureStorage.write(key: key, value: value);
  }

  /// Retrieves or generates a 256-bit persistent cryptographically random device key
  /// in FlutterSecureStorage used for signing and verifying 2FA integrity timestamps.
  Future<List<int>> _getOrCreateMfaIntegrityKey() async {
    try {
      final storedB64 = await _secureStorage.read(key: _keyMfaIntegrityDeviceKey);
      if (storedB64 != null && storedB64.isNotEmpty) {
        final decoded = base64Decode(storedB64);
        if (decoded.length >= 32) return decoded;
      }
    } catch (_) {}

    final newKey = _cryptoService.generateRandomBytes(32);
    try {
      await _writeSecureFresh(
        key: _keyMfaIntegrityDeviceKey,
        value: base64Encode(newKey),
      );
    } catch (_) {}
    return newKey;
  }

  /// Saves 2FA verification timestamp into FlutterSecureStorage protected by an HMAC-SHA256 signature.
  Future<void> saveTwoFactorVerification(DateTime timestamp) async {
    _twoFactorLastVerified = timestamp.toUtc();
    final iso = _twoFactorLastVerified!.toIso8601String();

    final hmacKey = await _getOrCreateMfaIntegrityKey();
    final hmac = crypto_pkg.Hmac(crypto_pkg.sha256, hmacKey);
    final signature = base64Encode(
      hmac.convert(utf8.encode('$iso:${_currentUserEmail ?? ""}')).bytes,
    );

    try {
      await _writeSecureFresh(
        key: AppConstants.keyTwoFactorLastVerifiedIso,
        value: iso,
      );
      await _writeSecureFresh(
        key: 'multipad_2fa_hmac_signature_v1',
        value: signature,
      );
      _isTwoFactorSignatureValid = true;
    } catch (e) {
      debugPrint('saveTwoFactorVerification secure storage error: $e');
      _isTwoFactorSignatureValid = false;
    }

    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(AppConstants.keyTwoFactorLastVerifiedIso, iso);
    notifyListeners();
  }

  /// Verifies integrity of the 2FA verification timestamp using the HMAC-SHA256 signature.
  /// Fails closed without crashing startup or unlock if Keychain/Keystore read throws.
  Future<bool> verifyTwoFactorTimestampIntegrity() async {
    try {
      final secureIso =
          await _secureStorage.read(key: AppConstants.keyTwoFactorLastVerifiedIso);
      final storedSignature =
          await _secureStorage.read(key: 'multipad_2fa_hmac_signature_v1');

      if (secureIso == null || storedSignature == null) {
        if (_twoFactorLastVerified != null) {
          _isTwoFactorSignatureValid = false;
          _twoFactorLastVerified = null;
          return false;
        }
        _isTwoFactorSignatureValid = true;
        return true;
      }

      if (_twoFactorLastVerified != null &&
          secureIso != _twoFactorLastVerified!.toIso8601String()) {
        _isTwoFactorSignatureValid = false;
        _twoFactorLastVerified = null;
        return false;
      }

      final hmacKey = await _getOrCreateMfaIntegrityKey();
      final hmac = crypto_pkg.Hmac(crypto_pkg.sha256, hmacKey);
      final expectedSignature = base64Encode(
        hmac.convert(utf8.encode('$secureIso:${_currentUserEmail ?? ""}')).bytes,
      );

      _isTwoFactorSignatureValid = CryptoService.constantTimeStringEquals(
        storedSignature,
        expectedSignature,
      );
      if (!_isTwoFactorSignatureValid) {
        _twoFactorLastVerified = null;
      }
      return _isTwoFactorSignatureValid;
    } catch (e) {
      debugPrint('verifyTwoFactorTimestampIntegrity storage error: $e');
      _isTwoFactorSignatureValid = false;
      _twoFactorLastVerified = null;
      return false;
    }
  }

  @visibleForTesting
  void setTwoFactorLastVerifiedForTesting(DateTime? timestamp, {bool signatureValid = true}) {
    _twoFactorLastVerified = timestamp;
    _isTwoFactorSignatureValid = signatureValid;
    notifyListeners();
  }

  Duration get remainingLockout {
    if (_lockoutUntil == null) return Duration.zero;
    final rem = _lockoutUntil!.difference(DateTime.now());
    return rem.isNegative ? Duration.zero : rem;
  }

  void clearError() {
    _errorMessage = null;
    notifyListeners();
  }

  void beginSuppressAutoLock() {
    _autoLockSuppressionDepth++;
  }

  void endSuppressAutoLock() {
    if (_autoLockSuppressionDepth > 0) {
      _autoLockSuppressionDepth--;
    }
  }

  void beginSuppressAutoLockUntilResumed() {
    _resumeGraceTimer?.cancel();
    _resumeGraceTimer = null;
    _resumeFallbackTimer?.cancel();
    _suppressUntilResumedCount++;
  }

  void endSuppressAutoLockUntilResumed({bool immediate = false}) {
    if (immediate) {
      _resumeGraceTimer?.cancel();
      _resumeGraceTimer = null;
      _resumeFallbackTimer?.cancel();
      _resumeFallbackTimer = null;
      if (_suppressUntilResumedCount > 0) {
        _suppressUntilResumedCount = 0;
        notifyListeners();
      }
      return;
    }
    notifyAppResumed();
  }

  void notifyAppResumed() {
    if (_suppressUntilResumedCount > 0) {
      _resumeFallbackTimer?.cancel();
      _resumeFallbackTimer = null;
      _resumeGraceTimer?.cancel();
      _resumeGraceTimer = Timer(const Duration(milliseconds: 500), () {
        _suppressUntilResumedCount = 0;
        _resumeGraceTimer = null;
        notifyListeners();
      });
    }
  }

  Future<T> runWithoutAutoLock<T>(Future<T> Function() action) async {
    beginSuppressAutoLock();
    try {
      return await action();
    } finally {
      endSuppressAutoLock();
    }
  }

  Future<T> runWithoutAutoLockUntilResumed<T>(
    Future<T> Function() action, {
    Duration fallbackTimeout = const Duration(minutes: 5),
  }) async {
    beginSuppressAutoLockUntilResumed();
    _resumeFallbackTimer?.cancel();
    _resumeFallbackTimer = Timer(fallbackTimeout, () {
      if (_suppressUntilResumedCount > 0) {
        _suppressUntilResumedCount = 0;
        _resumeGraceTimer?.cancel();
        _resumeGraceTimer = null;
        notifyListeners();
      }
    });

    try {
      return await action();
    } catch (_) {
      notifyAppResumed();
      rethrow;
    }
  }

  @visibleForTesting
  void setBiometricsEnabledForTesting(bool enabled) {
    _canUseBiometrics = enabled;
    _isBiometricEnabled = enabled;
    _biometricDisabledDueToFailures = false;
    notifyListeners();
  }

  @override
  void dispose() {
    _isDisposed = true;
    _resumeGraceTimer?.cancel();
    _resumeFallbackTimer?.cancel();
    super.dispose();
  }

  Future<void> _loadSecurityPreferences(SharedPreferences prefs) async {
    _currentUserEmail = prefs.getString(AppConstants.keyCachedEmail);
    _currentSalt = prefs.getString(AppConstants.keyMasterSalt);
    _globalPasswordExpiryDays =
        prefs.getInt(AppConstants.keyGlobalPasswordExpiryDays) ?? 90;
    _preferArgon2id = prefs.getBool(AppConstants.keyPreferArgon2id) ?? true;
    _isQuickPinEnabled = prefs.getBool(AppConstants.keyQuickPinEnabled) ?? false;
    _isDuressEnabled = prefs.getBool(AppConstants.keyDuressEnabled) ?? false;
    final lockoutIso = prefs.getString(AppConstants.keyLockoutUntilIso);
    _lockoutUntil = lockoutIso != null ? DateTime.tryParse(lockoutIso) : null;
    final lastVerifiedIso = prefs.getString(AppConstants.keyTwoFactorLastVerifiedIso);
    _twoFactorLastVerified = lastVerifiedIso != null ? DateTime.tryParse(lastVerifiedIso) : null;
    _twoFactorRepromptDays = prefs.getInt(AppConstants.keyTwoFactorRepromptDays) ?? 30;

    final securityChecks = await Future.wait<dynamic>([
      _securityLogService.getFailedAttempts(),
      _securityLogService.isBiometricTemporarilyDisabled(),
      verifyTwoFactorTimestampIntegrity(),
    ]);
    _failedAttempts = securityChecks[0] as int;
    _biometricDisabledDueToFailures = securityChecks[1] as bool;
    final isSignatureValid = securityChecks[2] as bool;
    if (!isSignatureValid) {
      _twoFactorLastVerified = null;
    }
  }

  Future<void> refreshSecurityState() async {
    final prefs = await SharedPreferences.getInstance();
    await _loadSecurityPreferences(prefs);
    if (!_isDisposed) {
      notifyListeners();
    }
  }

  Future<void> checkInitialState() async {
    final initialResults = await Future.wait<dynamic>([
      SharedPreferences.getInstance(),
      _biometricService.canCheckBiometrics(),
      _biometricService.isBiometricUnlockEnabled(),
    ]);
    if (_isDisposed) return;

    final prefs = initialResults[0] as SharedPreferences;
    _canUseBiometrics = initialResults[1] as bool;
    _isBiometricEnabled = initialResults[2] as bool;

    await _loadSecurityPreferences(prefs);
    if (_isDisposed) return;

    if (_status != VaultLockStatus.unlocked) {
      _status = VaultLockStatus.lockedWithPass;
    }
    _isInitialLocalStateLoaded = true;
    notifyListeners();

    if (!_hasSupabaseConfig(prefs)) {
      return;
    }

    _cloudInitFuture = _initializeCloudInBackground();
    unawaited(_cloudInitFuture!);
  }

  bool _hasSupabaseConfig(SharedPreferences prefs) {
    final hasCustomConfig =
        (prefs.getString(AppConstants.keySupabaseUrl) ?? '').isNotEmpty &&
        (prefs.getString(AppConstants.keySupabaseAnonKey) ?? '').isNotEmpty;
    final hasDefaultConfig =
        AppConstants.defaultSupabaseUrl.isNotEmpty &&
        AppConstants.defaultSupabaseAnonKey.isNotEmpty;
    return hasCustomConfig || hasDefaultConfig;
  }

  Future<void> _ensureCloudInitializedIfConfigured(
    SharedPreferences prefs,
  ) async {
    if (SupabaseService.isInitialized) return;
    final pending = _cloudInitFuture;
    if (pending != null) {
      await pending;
      return;
    }
    if (_hasSupabaseConfig(prefs)) {
      final fut = _initializeCloudInBackground();
      _cloudInitFuture = fut;
      await fut;
    }
  }

  Future<bool> _initializeCloudInBackground() async {
    try {
      final initialized = await SupabaseService.initialize();
      if (_isDisposed) return false;
      if (initialized) {
        await refreshMfaStatus();
        if (_isDisposed) return false;
        notifyListeners();
      }
      return initialized;
    } catch (e) {
      debugPrint('Background Supabase initialization notice: $e');
      return false;
    }
  }

  Future<void> refreshMfaStatus() async {
    if (!SupabaseService.isInitialized || SupabaseService.currentUser == null) {
      _hasVerifiedMfa = false;
      return;
    }
    try {
      final factors = await _supabaseService.listTotpFactors();
      _hasVerifiedMfa = factors.isNotEmpty;
    } catch (_) {
      _hasVerifiedMfa = false;
    }
  }

  Future<void> setGlobalPasswordExpiryDays(int days) async {
    _globalPasswordExpiryDays = days;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(AppConstants.keyGlobalPasswordExpiryDays, days);
    notifyListeners();
  }

  Future<void> setPreferArgon2id(bool prefer) async {
    _preferArgon2id = prefer;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(AppConstants.keyPreferArgon2id, prefer);
    notifyListeners();
  }

  Future<bool> configureSupabase(String url, String anonKey) async {
    _errorMessage = null;
    final success = await SupabaseService.initialize(
      customUrl: url,
      customAnonKey: anonKey,
    );
    if (success) {
      await refreshMfaStatus();
      if (_status == VaultLockStatus.needsSetup) {
        _status = VaultLockStatus.lockedWithPass;
      }
      notifyListeners();
      return true;
    } else {
      _errorMessage =
          'Supabase bağlantısı başarısız oldu. URL ve API Anahtarını kontrol edin.';
      notifyListeners();
      return false;
    }
  }

  Future<bool> connectCloudWhileUnlocked({
    required String url,
    required String anonKey,
    String? accountEmail,
  }) async {
    _errorMessage = null;
    if (!isUnlocked || _masterKey == null || _isDuressMode) {
      _errorMessage =
          _isDuressMode ? 'Bu işlem mevcut modda kullanılamaz.' : 'Önce kasanın kilidini açın.';
      notifyListeners();
      return false;
    }

    final initialized = await SupabaseService.initialize(
      customUrl: url,
      customAnonKey: anonKey,
    );
    if (!initialized) {
      _errorMessage =
          'Supabase bağlantısı başarısız oldu. URL ve API Anahtarını kontrol edin.';
      notifyListeners();
      return false;
    }

    final prefs = await SharedPreferences.getInstance();
    final email = (accountEmail ?? _currentUserEmail ?? '').trim().toLowerCase();
    final salt = prefs.getString(AppConstants.keyMasterSalt);

    if (email.isEmpty || !email.contains('@')) {
      _errorMessage =
          'Bulut hesabı oluşturmak için geçerli bir e-posta ile giriş yapmış olmalısınız.';
      notifyListeners();
      return false;
    }
    if (salt == null || salt.isEmpty) {
      _errorMessage = 'Yerel kasa tuzu bulunamadı.';
      notifyListeners();
      return false;
    }

    final authPassword = _cryptoService.deriveAuthPassword(_masterKey!);

    try {
      await _supabaseService.signIn(email: email, authPassword: authPassword);
    } catch (_) {
      try {
        await _supabaseService.signUp(
          email: email,
          authPassword: authPassword,
          masterSalt: salt,
        );
      } catch (e) {
        _errorMessage = 'Bulut oturumu açılamadı: $e';
        notifyListeners();
        return false;
      }
    }

    await prefs.setString(AppConstants.keyCachedEmail, email);
    _currentUserEmail = email;
    await refreshMfaStatus();
    unawaited(registerCurrentDeviceSession(force: true));
    notifyListeners();
    return true;
  }

  Future<bool> _checkLockoutBeforeAttempt() async {
    final rem = await _securityLogService.getRemainingLockout();
    final prefs = await SharedPreferences.getInstance();
    await _loadSecurityPreferences(prefs);
    if (rem > Duration.zero) {
      final secs = rem.inSeconds + 1;
      _errorMessage =
          'Çok fazla hatalı deneme yapıldı. Güvenlik için $secs sn bekleyin.';
      notifyListeners();
      return true;
    }
    return false;
  }

  Future<void> _recordFailure(String sourceLabel, String baseError) async {
    final res = await _securityLogService.recordFailedAttempt(
      sourceLabel: sourceLabel,
    );
    final prefs = await SharedPreferences.getInstance();
    await _loadSecurityPreferences(prefs);
    if (res.lockoutDuration > Duration.zero) {
      _errorMessage =
          '$baseError (${res.failedCount}. hata — ${res.lockoutDuration.inSeconds} sn bekleme uygulanıyor.)';
    } else {
      _errorMessage = baseError;
    }
  }

  Future<bool> register({
    required String email,
    required String masterPassword,
    bool? useArgon2id,
  }) async {
    _errorMessage = null;
    try {
      final cleanEmail = email.trim().toLowerCase();
      final effectiveArgon = useArgon2id ?? _preferArgon2id;
      final salt = _cryptoService.generateSalt(
        useArgon2id: effectiveArgon,
      );
      final derivedKey = await _cryptoService.deriveMasterKey(
        masterPassword,
        salt,
      );
      final authPassword = _cryptoService.deriveAuthPassword(derivedKey);

      final prefs = await SharedPreferences.getInstance();
      await _ensureCloudInitializedIfConfigured(prefs);
      if (SupabaseService.isInitialized) {
        await _supabaseService.signUp(
          email: cleanEmail,
          authPassword: authPassword,
          masterSalt: salt,
        );
      }

      await prefs.setString(AppConstants.keyMasterSalt, salt);
      await prefs.setString(AppConstants.keyCachedEmail, cleanEmail);
      await _securityLogService.resetFailedAttempts();
      await _loadSecurityPreferences(prefs);

      _sessionEpoch++;
      CryptoService.wipe(_masterKey);
      _currentUserEmail = cleanEmail;
      _currentSalt = salt;
      _masterKey = derivedKey;
      _isDuressMode = false;
      _status = VaultLockStatus.unlocked;
      await _securityLogService.logEvent(
        SecurityEventType.unlockSuccess,
        'Yeni hesap ve kasa oluşturuldu (${CryptoService.isArgon2idSalt(salt) ? "Argon2id" : "PBKDF2"}).',
      );
      unawaited(registerCurrentDeviceSession(force: true));
      notifyListeners();
      return true;
    } catch (e) {
      _errorMessage = 'Kayıt hatası: ${e.toString().replaceAll("Exception: ", "")}';
      notifyListeners();
      return false;
    }
  }

  Future<bool> _verifyLocalMasterKeyAgainstStoredItems(List<int> key) async {
    final localRows = await OfflineStorageService.loadLocalItems();
    if (localRows.isEmpty) {
      return true;
    }
    for (final row in localRows) {
      final ciphertext = row['encrypted_payload'] as String?;
      final iv = row['iv'] as String?;
      final mac = row['mac'] as String?;
      if (ciphertext != null && iv != null && mac != null) {
        try {
          await _cryptoService.decryptData(
            ciphertextBase64: ciphertext,
            ivBase64: iv,
            macBase64: mac,
            masterKey: key,
          );
          return true;
        } catch (_) {
          return false;
        }
      }
    }
    return true;
  }

  Future<bool> login({
    required String email,
    required String masterPassword,
  }) async {
    _errorMessage = null;
    if (await _checkLockoutBeforeAttempt()) {
      return false;
    }

    try {
      final prefs = await SharedPreferences.getInstance();
      final cleanEmail = email.trim().toLowerCase();
      final cachedEmail = prefs.getString(AppConstants.keyCachedEmail);

      // 1. Check Duress / Panic Password first (for the cached/local account)
      final duressEnabled = prefs.getBool(AppConstants.keyDuressEnabled) ?? false;
      final duressSalt = prefs.getString(AppConstants.keyDuressSalt);
      final duressVerifier = prefs.getString(AppConstants.keyDuressVerifier);
      if (duressEnabled &&
          duressSalt != null &&
          duressVerifier != null &&
          (cachedEmail == null || cachedEmail == cleanEmail)) {
        final candidateDuressKey = await _cryptoService.deriveMasterKey(
          masterPassword,
          duressSalt,
        );
        final candidateVerifier = _cryptoService.deriveDuressVerifier(
          candidateDuressKey,
        );
        if (CryptoService.constantTimeStringEquals(
          candidateVerifier,
          duressVerifier,
        )) {
          _sessionEpoch++;
          CryptoService.wipe(_masterKey);
          _currentUserEmail = cleanEmail;
          _masterKey = candidateDuressKey;
          _isDuressMode = true;
          _status = VaultLockStatus.unlocked;
          await _securityLogService.logEvent(
            SecurityEventType.duressUnlocked,
            'Panik/Sahte kasa parolası ile oturum açıldı.',
            isWarning: true,
          );
          notifyListeners();
          return true;
        }
      }

      // Ensure background Supabase init settles before login looks up salt or signs in
      await _ensureCloudInitializedIfConfigured(prefs);

      // 2. Normal login: locate salt (local cache or Supabase)
      String? salt = (cachedEmail == cleanEmail)
          ? prefs.getString(AppConstants.keyMasterSalt)
          : null;

      bool onlineReachable = false;
      if (salt == null && SupabaseService.isInitialized) {
        try {
          salt = await _supabaseService.fetchUserMasterSalt(cleanEmail);
          onlineReachable = true;
        } catch (e) {
          debugPrint('fetchUserMasterSalt fallback check: $e');
        }
      }

      if (salt == null) {
        if (!SupabaseService.isInitialized &&
            prefs.getString(AppConstants.keyMasterSalt) != null &&
            cachedEmail == null) {
          salt = prefs.getString(AppConstants.keyMasterSalt);
        }
      }

      if (salt == null) {
        await _recordFailure(
          'Ana Parola',
          'Kullanıcı hesabı veya kasa tuzu bulunamadı.',
        );
        notifyListeners();
        return false;
      }

      final derivedKey = await _cryptoService.deriveMasterKey(
        masterPassword,
        salt,
      );
      final authPassword = _cryptoService.deriveAuthPassword(derivedKey);

      if (SupabaseService.isInitialized) {
        try {
          await _supabaseService.signIn(
            email: cleanEmail,
            authPassword: authPassword,
          );
          onlineReachable = true;
        } on AuthException catch (authErr) {
          await _recordFailure(
            'Ana Parola',
            'Giriş başarısız: ${authErr.message}',
          );
          notifyListeners();
          return false;
        } catch (netErr) {
          // Offline network error with matching local cached account: allow offline verify!
          if (cachedEmail == cleanEmail &&
              prefs.getString(AppConstants.keyMasterSalt) != null) {
            final validLocal = await _verifyLocalMasterKeyAgainstStoredItems(
              derivedKey,
            );
            if (!validLocal) {
              await _recordFailure('Ana Parola', 'Ana parola hatalı.');
              notifyListeners();
              return false;
            }
          } else {
            _errorMessage = 'Sunucuya erişilemedi: $netErr';
            notifyListeners();
            return false;
          }
        }
      } else {
        // Pure local mode: verify key if items exist
        final validLocal = await _verifyLocalMasterKeyAgainstStoredItems(
          derivedKey,
        );
        if (!validLocal) {
          await _recordFailure('Ana Parola', 'Ana parola hatalı.');
          notifyListeners();
          return false;
        }
      }

      await prefs.setString(AppConstants.keyMasterSalt, salt);
      await prefs.setString(AppConstants.keyCachedEmail, cleanEmail);
      await _securityLogService.resetFailedAttempts();
      await _loadSecurityPreferences(prefs);

      _sessionEpoch++;
      CryptoService.wipe(_masterKey);
      _currentUserEmail = cleanEmail;
      _currentSalt = salt;
      _masterKey = derivedKey;
      _isDuressMode = false;

      if (onlineReachable &&
          _supabaseService.requiresMfaVerification() &&
          isTwoFactorPromptDue()) {
        _hasVerifiedMfa = true;
        _status = VaultLockStatus.mfaRequired;
      } else {
        if (onlineReachable) {
          await refreshMfaStatus();
        }
        _status = VaultLockStatus.unlocked;
        await _securityLogService.logEvent(
          SecurityEventType.unlockSuccess,
          'Ana parola ile kasa açıldı.',
        );
        if (onlineReachable) {
          unawaited(registerCurrentDeviceSession(force: true));
        }
      }

      notifyListeners();
      return true;
    } catch (e) {
      await _recordFailure(
        'Ana Parola',
        'Giriş hatası: ${e.toString().replaceAll("Exception: ", "")}',
      );
      notifyListeners();
      return false;
    }
  }

  Future<bool> verifyLoginMfa(String code) async {
    _errorMessage = null;
    if (await _checkLockoutBeforeAttempt()) {
      return false;
    }
    try {
      final cleanCode = code.replaceAll(RegExp(r'\s+'), '');
      if (cleanCode.length != 6) {
        _errorMessage = '6 haneli doğrulama kodunu girin.';
        notifyListeners();
        return false;
      }
      final factors = await _supabaseService.listTotpFactors();
      if (factors.isEmpty) {
        _status = VaultLockStatus.unlocked;
        notifyListeners();
        return true;
      }
      await _supabaseService.verifyTotpMfa(
        factorId: factors.first.id,
        code: cleanCode,
      );
      await _securityLogService.resetFailedAttempts();
      await saveTwoFactorVerification(DateTime.now().toUtc());

      _hasVerifiedMfa = true;
      _status = VaultLockStatus.unlocked;
      await _securityLogService.logEvent(
        SecurityEventType.unlockSuccess,
        '2FA TOTP doğrulaması ile kasa açıldı.',
      );
      unawaited(
        registerCurrentDeviceSession(force: true)
            .then((_) => checkCurrentDeviceRevocation()),
      );
      notifyListeners();
      return true;
    } catch (e) {
      await _recordFailure(
        '2FA Doğrulama',
        '2FA kodu geçersiz veya süresi dolmuş: $e',
      );
      notifyListeners();
      return false;
    }
  }

  void cancelMfaAndLock() {
    _sessionEpoch++;
    final nav = _navigatorKey ?? rootNavigatorKey;
    nav.currentState?.popUntil((route) => route.isFirst);

    CryptoService.wipe(_masterKey);
    _masterKey = null;
    _isDuressMode = false;
    _lastDeviceRegisterAt = null;
    BrandIconService.instance.clearMemoryCache();
    _status = VaultLockStatus.lockedWithPass;
    notifyListeners();
  }

  Future<AuthMFAEnrollResponse> startTotpMfaEnrollment({
    String friendlyName = 'MultiPad Authenticator',
  }) async {
    return await _supabaseService.enrollTotpMfa(friendlyName: friendlyName);
  }

  Future<bool> confirmTotpMfaEnrollment({
    required String factorId,
    required String code,
  }) async {
    _errorMessage = null;
    try {
      final cleanCode = code.replaceAll(RegExp(r'\s+'), '');
      await _supabaseService.verifyTotpMfa(
        factorId: factorId,
        code: cleanCode,
      );
      await refreshMfaStatus();
      await _securityLogService.logEvent(
        SecurityEventType.mfaChanged,
        'Hesap seviyesi TOTP 2FA aktifleştirildi.',
      );
      notifyListeners();
      return true;
    } catch (e) {
      _errorMessage = '2FA doğrulama hatası: $e';
      notifyListeners();
      return false;
    }
  }

  Future<bool> disableMfa(String factorId) async {
    _errorMessage = null;
    try {
      await _supabaseService.unenrollMfa(factorId);
      await refreshMfaStatus();
      await _securityLogService.logEvent(
        SecurityEventType.mfaChanged,
        'Hesap seviyesi TOTP 2FA devre dışı bırakıldı.',
        isWarning: true,
      );
      notifyListeners();
      return true;
    } catch (e) {
      _errorMessage = '2FA kaldırılamadı: $e';
      notifyListeners();
      return false;
    }
  }

  Future<List<Factor>> listAllMfaFactors() async {
    return await _supabaseService.listAllMfaFactors();
  }

  Future<bool> signOutOtherDevices() async {
    _errorMessage = null;
    try {
      final currentId = await getOrCreateLocalDeviceId();
      await _supabaseService.markOtherDevicesRevoked(currentId);
      await _supabaseService.signOutOtherDevices();
      await _securityLogService.logEvent(
        SecurityEventType.otherSessionsSignedOut,
        'Diğer tüm cihazlardaki aktif oturumlar kapatıldı.',
      );
      notifyListeners();
      return true;
    } catch (e) {
      _errorMessage = 'Diğer oturumlar sonlandırılamadı: $e';
      notifyListeners();
      return false;
    }
  }

  // --- Quick PIN ---

  Future<bool> enableQuickPin(String pin) async {
    _errorMessage = null;
    if (!isUnlocked || _masterKey == null || _isDuressMode) {
      _errorMessage = 'Önce gerçek kasanızı açın.';
      notifyListeners();
      return false;
    }
    final cleanPin = pin.trim();
    if (!RegExp(r'^\d{4,12}$').hasMatch(cleanPin)) {
      _errorMessage = 'PIN 4 ile 12 arasında rakamdan oluşmalıdır.';
      notifyListeners();
      return false;
    }

    try {
      final saltBytes = _cryptoService.generateRandomBytes(16);
      final saltB64 = base64Encode(saltBytes);
      final wrappingKey = await _cryptoService.derivePinWrappingKey(
        cleanPin,
        saltB64,
      );
      try {
        final wrapped = await _cryptoService.encryptData(
          base64Encode(_masterKey!),
          wrappingKey,
        );
        final wrappedJson = jsonEncode(wrapped);
        await _writeSecureFresh(
          key: AppConstants.keyQuickPinWrappedMasterKey,
          value: wrappedJson,
        );
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(AppConstants.keyQuickPinSalt, saltB64);
        await prefs.setBool(AppConstants.keyQuickPinEnabled, true);
        await prefs.setInt(AppConstants.keyQuickPinFailedAttempts, 0);
        _isQuickPinEnabled = true;
        notifyListeners();
        return true;
      } finally {
        CryptoService.wipe(wrappingKey);
      }
    } catch (e) {
      _errorMessage = 'Hızlı PIN ayarlanamadı: $e';
      notifyListeners();
      return false;
    }
  }

  Future<void> disableQuickPin() async {
    try {
      await _secureStorage.delete(key: AppConstants.keyQuickPinWrappedMasterKey);
    } catch (e) {
      debugPrint('disableQuickPin secure storage delete error: $e');
    }
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(AppConstants.keyQuickPinEnabled, false);
    await prefs.remove(AppConstants.keyQuickPinSalt);
    await prefs.setInt(AppConstants.keyQuickPinFailedAttempts, 0);
    _isQuickPinEnabled = false;
    notifyListeners();
  }

  Future<bool> unlockWithQuickPin(String pin) async {
    _errorMessage = null;
    if (await _checkLockoutBeforeAttempt()) {
      return false;
    }

    final prefs = await SharedPreferences.getInstance();
    final saltB64 = prefs.getString(AppConstants.keyQuickPinSalt);
    String? wrappedJson;
    try {
      wrappedJson = await _secureStorage.read(
        key: AppConstants.keyQuickPinWrappedMasterKey,
      );
    } catch (e) {
      debugPrint('unlockWithQuickPin secure storage read error: $e');
      wrappedJson = null;
    }
    if (!_isQuickPinEnabled ||
        saltB64 == null ||
        wrappedJson == null ||
        wrappedJson.isEmpty) {
      await disableQuickPin();
      _errorMessage = 'Hızlı PIN kullanılamıyor; ana parolanızı girin.';
      notifyListeners();
      return false;
    }

    List<int>? wrappingKey;
    try {
      wrappingKey = await _cryptoService.derivePinWrappingKey(
        pin.trim(),
        saltB64,
      );
      final wrapped = jsonDecode(wrappedJson) as Map<String, dynamic>;
      final masterB64 = await _cryptoService.decryptData(
        ciphertextBase64: wrapped['ciphertext'] as String,
        ivBase64: wrapped['iv'] as String,
        macBase64: wrapped['mac'] as String,
        masterKey: wrappingKey,
      );
      final unlockedKey = base64Decode(masterB64);

      await prefs.setInt(AppConstants.keyQuickPinFailedAttempts, 0);
      await _securityLogService.resetFailedAttempts();
      await _loadSecurityPreferences(prefs);

      _sessionEpoch++;
      final unlockEpoch = _sessionEpoch;
      CryptoService.wipe(_masterKey);
      _masterKey = unlockedKey;
      _isDuressMode = false;

      final hasLocalVault = _currentSalt != null && _currentSalt!.isNotEmpty;
      final mfaAlreadyRequired = SupabaseService.isInitialized &&
          _supabaseService.requiresMfaVerification() &&
          isTwoFactorPromptDue();

      if (mfaAlreadyRequired) {
        _status = VaultLockStatus.mfaRequired;
        notifyListeners();
        return true;
      }

      final needsCloudReconnect =
          _hasSupabaseConfig(prefs) &&
          _currentUserEmail != null &&
          _currentUserEmail!.isNotEmpty &&
          (!SupabaseService.isInitialized ||
              SupabaseService.currentUser == null);
      final mfaLocallyDue = _hasVerifiedMfa && isTwoFactorPromptDue();

      if ((hasLocalVault && !mfaLocallyDue) || !needsCloudReconnect) {
        _status = VaultLockStatus.unlocked;
        await _securityLogService.logEvent(
          SecurityEventType.pinUnlockSuccess,
          'Hızlı PIN ile kasa açıldı.',
        );
        notifyListeners();

        if (needsCloudReconnect) {
          final authPass = _cryptoService.deriveAuthPassword(unlockedKey);
          final email = _currentUserEmail!;
          unawaited(
            _reconnectSupabaseAfterBiometricUnlock(
              email: email,
              authPassword: authPass,
              sessionEpoch: unlockEpoch,
            ),
          );
        } else {
          unawaited(_verifyActiveDeviceAndRegister());
        }
        return true;
      }

      if (SupabaseService.isInitialized &&
          SupabaseService.currentUser == null &&
          _currentUserEmail != null &&
          _currentUserEmail!.isNotEmpty) {
        try {
          final authPass = _cryptoService.deriveAuthPassword(unlockedKey);
          await _supabaseService.signIn(
            email: _currentUserEmail!,
            authPassword: authPass,
          );
        } catch (e) {
          debugPrint('Quick PIN silent Supabase reconnect warning: $e');
        }
      }

      if (SupabaseService.isInitialized &&
          _supabaseService.requiresMfaVerification() &&
          isTwoFactorPromptDue()) {
        _status = VaultLockStatus.mfaRequired;
      } else {
        _status = VaultLockStatus.unlocked;
        await _securityLogService.logEvent(
          SecurityEventType.pinUnlockSuccess,
          'Hızlı PIN ile kasa açıldı.',
        );
        unawaited(_verifyActiveDeviceAndRegister());
      }

      notifyListeners();
      return true;
    } catch (_) {
      final pinFails =
          (prefs.getInt(AppConstants.keyQuickPinFailedAttempts) ?? 0) + 1;
      await prefs.setInt(AppConstants.keyQuickPinFailedAttempts, pinFails);
      await _recordFailure('Hızlı PIN', 'Hatalı PIN kodu.');
      if (pinFails >= 3) {
        await disableQuickPin();
        _errorMessage =
            '3 kez hatalı PIN girildi. Güvenlik için Hızlı PIN devre dışı bırakıldı; ana parolanızı girin.';
      }
      notifyListeners();
      return false;
    } finally {
      CryptoService.wipe(wrappingKey);
    }
  }

  // --- Duress / Panic Password ---

  Future<bool> configureDuressPassword(String duressPassword) async {
    _errorMessage = null;
    if (!isUnlocked || _masterKey == null || _isDuressMode) {
      _errorMessage = 'Bu işlem için gerçek kasanızın kilidi açık olmalıdır.';
      notifyListeners();
      return false;
    }
    if (duressPassword.length < 6) {
      _errorMessage = 'Panik parolası en az 6 karakter olmalıdır.';
      notifyListeners();
      return false;
    }

    try {
      // Ensure duress password doesn't match the real master password
      if (_currentSalt != null && _currentSalt!.isNotEmpty) {
        final testReal = await _cryptoService.deriveMasterKey(
          duressPassword,
          _currentSalt!,
        );
        final isSame = CryptoService.constantTimeEquals(testReal, _masterKey!);
        CryptoService.wipe(testReal);
        if (isSame) {
          _errorMessage =
              'Panik parolası gerçek ana parolanızla aynı olamaz.';
          notifyListeners();
          return false;
        }
      }

      final duressSalt = _cryptoService.generateSalt(useArgon2id: true);
      final duressKey = await _cryptoService.deriveMasterKey(
        duressPassword,
        duressSalt,
      );
      final verifier = _cryptoService.deriveDuressVerifier(duressKey);
      CryptoService.wipe(duressKey);

      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(AppConstants.keyDuressSalt, duressSalt);
      await prefs.setString(AppConstants.keyDuressVerifier, verifier);
      await prefs.setBool(AppConstants.keyDuressEnabled, true);
      await prefs.remove(AppConstants.keyDuressEncryptedItems);

      _isDuressEnabled = true;
      notifyListeners();
      return true;
    } catch (e) {
      _errorMessage = 'Panik parolası kaydedilemedi: $e';
      notifyListeners();
      return false;
    }
  }

  Future<void> disableDuressPassword() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(AppConstants.keyDuressEnabled, false);
    await prefs.remove(AppConstants.keyDuressSalt);
    await prefs.remove(AppConstants.keyDuressVerifier);
    await prefs.remove(AppConstants.keyDuressEncryptedItems);
    _isDuressEnabled = false;
    notifyListeners();
  }

  // --- Pairing ---

  Future<PairingPayload> buildPairingPayload({
    required bool includeUnlockedKey,
  }) async {
    if (_isDuressMode) {
      throw Exception('Mevcut modda cihaz eşleştirme yapılamaz.');
    }
    final prefs = await SharedPreferences.getInstance();
    final salt = prefs.getString(AppConstants.keyMasterSalt) ?? '';
    final email = _currentUserEmail ??
        prefs.getString(AppConstants.keyCachedEmail) ??
        '';
    final localItems = await OfflineStorageService.loadLocalItems();
    final localAttachments = await OfflineStorageService.loadAllAttachments();

    return PairingPayload(
      supabaseUrl: prefs.getString(AppConstants.keySupabaseUrl) ??
          AppConstants.defaultSupabaseUrl,
      supabaseAnonKey: prefs.getString(AppConstants.keySupabaseAnonKey) ??
          AppConstants.defaultSupabaseAnonKey,
      email: email,
      masterSalt: salt,
      masterKeyBase64: (includeUnlockedKey && _masterKey != null)
          ? base64Encode(_masterKey!)
          : null,
      offlineItems: localItems,
      offlineAttachments: localAttachments,
    );
  }

  Future<bool> completePairingSetup(PairingPayload payload) async {
    _errorMessage = null;
    try {
      final prefs = await SharedPreferences.getInstance();
      final cleanEmail = payload.email.trim().toLowerCase();
      final prevSalt = prefs.getString(AppConstants.keyMasterSalt);

      if (payload.masterSalt.isNotEmpty) {
        if (prevSalt != null &&
            prevSalt.isNotEmpty &&
            prevSalt != payload.masterSalt) {
          await OfflineStorageService.clearLocal();
          await NativeBridgeService.clearAutofillIndex();
        }
        await prefs.setString(AppConstants.keyMasterSalt, payload.masterSalt);
        _currentSalt = payload.masterSalt;
      }
      if (cleanEmail.isNotEmpty) {
        await prefs.setString(AppConstants.keyCachedEmail, cleanEmail);
        _currentUserEmail = cleanEmail;
      }

      if (payload.supabaseUrl.trim().isNotEmpty &&
          payload.supabaseAnonKey.trim().isNotEmpty) {
        await SupabaseService.initialize(
          customUrl: payload.supabaseUrl.trim(),
          customAnonKey: payload.supabaseAnonKey.trim(),
        );
      }

      for (final rawItem in payload.offlineItems) {
        await OfflineStorageService.upsertLocalItem(
          rawItem,
          dirty: rawItem['dirty'] == true || rawItem['dirty'] == 1,
          baseHash: rawItem['base_hash']?.toString(),
        );
      }

      for (final rawAtt in payload.offlineAttachments) {
        await OfflineStorageService.upsertAttachment(
          rawAtt,
          dirty: rawAtt['dirty'] == true || rawAtt['dirty'] == 1,
        );
      }

      await _securityLogService.resetFailedAttempts();
      await _loadSecurityPreferences(prefs);

      if (payload.masterKeyBase64 != null &&
          payload.masterKeyBase64!.isNotEmpty) {
        final receivedKey = base64Decode(payload.masterKeyBase64!);
        _sessionEpoch++;
        CryptoService.wipe(_masterKey);
        _masterKey = receivedKey;
        _isDuressMode = false;

        if (SupabaseService.isInitialized && cleanEmail.isNotEmpty) {
          final authPassword = _cryptoService.deriveAuthPassword(receivedKey);
          try {
            await _supabaseService.signIn(
              email: cleanEmail,
              authPassword: authPassword,
            );
          } catch (signInErr) {
            debugPrint(
              'Pairing auto sign-in warning (continuing with local vault): $signInErr',
            );
          }
        }

        if (SupabaseService.isInitialized &&
            _supabaseService.requiresMfaVerification() &&
            isTwoFactorPromptDue()) {
          _status = VaultLockStatus.mfaRequired;
        } else {
          _status = VaultLockStatus.unlocked;
          await _securityLogService.logEvent(
            SecurityEventType.unlockSuccess,
            'Cihaz eşleştirme ile oturum ve kasa açıldı.',
          );
          unawaited(registerCurrentDeviceSession(force: true));
        }
      } else {
        _status = VaultLockStatus.lockedWithPass;
      }

      notifyListeners();
      return true;
    } catch (e) {
      _errorMessage = 'Eşleştirme uygulama hatası: $e';
      notifyListeners();
      return false;
    }
  }

  // --- Password Change & Argon2id Upgrade ---

  Future<bool> changeMasterPassword({
    required String currentPassword,
    required String newPassword,
    required Future<void> Function(List<int> newMasterKey) onReEncryptVault,
    bool forceArgon2id = false,
  }) async {
    _errorMessage = null;
    if (!isUnlocked || _masterKey == null || _isDuressMode) {
      _errorMessage = 'Kasa kilidi açık değil.';
      notifyListeners();
      return false;
    }

    final prefs = await SharedPreferences.getInstance();
    final currentSalt = prefs.getString(AppConstants.keyMasterSalt);
    if (currentSalt == null || currentSalt.isEmpty) {
      _errorMessage = 'Mevcut şifre tuzu bulunamadı.';
      notifyListeners();
      return false;
    }

    final derivedCheck = await _cryptoService.deriveMasterKey(
      currentPassword,
      currentSalt,
    );
    final matches = CryptoService.constantTimeEquals(derivedCheck, _masterKey!);
    CryptoService.wipe(derivedCheck);
    if (!matches) {
      _errorMessage = 'Mevcut ana parolanız yanlış.';
      notifyListeners();
      return false;
    }

    if (newPassword.length < 8) {
      _errorMessage = 'Yeni ana parola en az 8 karakter olmalıdır.';
      notifyListeners();
      return false;
    }

    final useArgon =
        forceArgon2id || _preferArgon2id || CryptoService.isArgon2idSalt(currentSalt);
    final newSalt = _cryptoService.generateSalt(useArgon2id: useArgon);
    final newMasterKey = await _cryptoService.deriveMasterKey(
      newPassword,
      newSalt,
    );
    final newAuthPassword = _cryptoService.deriveAuthPassword(newMasterKey);

    try {
      await onReEncryptVault(newMasterKey);

      if (SupabaseService.isInitialized && SupabaseService.currentUser != null) {
        await _supabaseService.updateMasterSaltAndAuthPassword(
          newMasterSalt: newSalt,
          newAuthPassword: newAuthPassword,
        );
      }

      if (_isBiometricEnabled) {
        await _biometricService.enableBiometrics(newMasterKey);
      }

      // If Quick PIN is enabled, user should re-enroll or keep synced?
      // We can't recover the PIN without prompting, so safely disable or warn;
      // Wait: if Quick PIN was wrapping the OLD masterKey, decrypting with OLD key won't work anyway without PIN!
      if (_isQuickPinEnabled) {
        await disableQuickPin();
      }

      CryptoService.wipe(_masterKey);
      _masterKey = newMasterKey;
      _currentSalt = newSalt;
      await prefs.setString(AppConstants.keyMasterSalt, newSalt);

      await _securityLogService.logEvent(
        forceArgon2id
            ? SecurityEventType.kdfUpgradedToArgon2id
            : SecurityEventType.masterPasswordChanged,
        forceArgon2id
            ? 'Anahtar türetme Argon2id algoritmasına yükseltildi ve kasa yeniden şifrelendi.'
            : 'Ana parola değiştirildi ve tüm kasa yeniden şifrelendi.',
      );

      notifyListeners();
      return true;
    } catch (e) {
      CryptoService.wipe(newMasterKey);
      _errorMessage = 'Şifre değiştirme hatası: $e';
      notifyListeners();
      return false;
    }
  }

  Future<bool> upgradeToArgon2id({
    required String currentPassword,
    required Future<void> Function(List<int> newMasterKey) onReEncryptVault,
  }) async {
    await setPreferArgon2id(true);
    return changeMasterPassword(
      currentPassword: currentPassword,
      newPassword: currentPassword,
      onReEncryptVault: onReEncryptVault,
      forceArgon2id: true,
    );
  }

  // --- Biometrics ---

  Future<bool> unlockWithBiometrics({bool isSilentAutoTrigger = false}) async {
    if (_isBiometricUnlockInFlight) {
      return false;
    }
    _isBiometricUnlockInFlight = true;
    _errorMessage = null;
    try {
      if (await _checkLockoutBeforeAttempt()) {
        return false;
      }
      if (_biometricDisabledDueToFailures) {
        if (!isSilentAutoTrigger) {
          _errorMessage =
              'Üst üste hatalı denemeler nedeniyle biyometrik kilit geçici olarak devre dışı. Ana parolanızı girin.';
          notifyListeners();
        }
        return false;
      }

      final retrievedKey = await runWithoutAutoLock(
        () => _biometricService.retrieveBiometricMasterKey(),
      );
      if (retrievedKey != null) {
        await _securityLogService.resetFailedAttempts();
        final prefs = await SharedPreferences.getInstance();
        await _loadSecurityPreferences(prefs);

        _sessionEpoch++;
        final unlockEpoch = _sessionEpoch;
        CryptoService.wipe(_masterKey);
        _masterKey = retrievedKey;
        _isDuressMode = false;

        final hasLocalVault = _currentSalt != null && _currentSalt!.isNotEmpty;
        final mfaAlreadyRequired = SupabaseService.isInitialized &&
            _supabaseService.requiresMfaVerification() &&
            isTwoFactorPromptDue();

        if (mfaAlreadyRequired) {
          _status = VaultLockStatus.mfaRequired;
          notifyListeners();
          return true;
        }

        final needsCloudReconnect =
            _hasSupabaseConfig(prefs) &&
            _currentUserEmail != null &&
            _currentUserEmail!.isNotEmpty &&
            (!SupabaseService.isInitialized ||
                SupabaseService.currentUser == null);

        final mfaLocallyDue = _hasVerifiedMfa && isTwoFactorPromptDue();

        if ((hasLocalVault && !mfaLocallyDue) || !needsCloudReconnect) {
          _status = VaultLockStatus.unlocked;
          await _securityLogService.logEvent(
            SecurityEventType.biometricSuccess,
            'Biyometrik doğrulama ile kasa açıldı.',
          );
          notifyListeners();

          if (needsCloudReconnect) {
            final authPass = _cryptoService.deriveAuthPassword(retrievedKey);
            final email = _currentUserEmail!;
            unawaited(
              _reconnectSupabaseAfterBiometricUnlock(
                email: email,
                authPassword: authPass,
                sessionEpoch: unlockEpoch,
              ),
            );
          } else {
            unawaited(_verifyActiveDeviceAndRegister());
          }
          return true;
        }

        if (SupabaseService.isInitialized &&
            SupabaseService.currentUser == null &&
            _currentUserEmail != null &&
            _currentUserEmail!.isNotEmpty) {
          try {
            final authPass = _cryptoService.deriveAuthPassword(retrievedKey);
            await _supabaseService.signIn(
              email: _currentUserEmail!,
              authPassword: authPass,
            );
          } catch (e) {
            debugPrint('Biometric silent Supabase reconnect warning: $e');
          }
        }

        if (SupabaseService.isInitialized &&
            _supabaseService.requiresMfaVerification() &&
            isTwoFactorPromptDue()) {
          _status = VaultLockStatus.mfaRequired;
        } else {
          _status = VaultLockStatus.unlocked;
          await _securityLogService.logEvent(
            SecurityEventType.biometricSuccess,
            'Biyometrik doğrulama ile kasa açıldı.',
          );
          unawaited(_verifyActiveDeviceAndRegister());
        }
        notifyListeners();
        return true;
      }

      final bioStatus = _biometricService.lastRetrieveStatus;
      if (bioStatus == BiometricRetrieveStatus.keyMissingOrUnreadable) {
        _errorMessage =
            'Biyometrik doğrulama onaylandı ancak kayıtlı anahtara erişilemedi (güncelleme sonrası anahtarlık sıfırlanmış olabilir). Ana parolanızla giriş yapıp Ayarlar\'dan biyometrik kilidi yeniden etkinleştirin.';
        notifyListeners();
      } else if (!isSilentAutoTrigger) {
        if (bioStatus == BiometricRetrieveStatus.disabled) {
          _errorMessage =
              'Biyometrik kilit etkin değil. Ana parolanızla giriş yapıp Ayarlar\'dan etkinleştirin.';
        } else {
          _errorMessage = 'Biyometrik doğrulama başarısız veya iptal edildi.';
        }
        notifyListeners();
      }
      return false;
    } catch (e) {
      if (!isSilentAutoTrigger) {
        _errorMessage = 'Biyometrik kilit açılamadı.';
        notifyListeners();
      }
      return false;
    } finally {
      _isBiometricUnlockInFlight = false;
    }
  }

  Future<void> _reconnectSupabaseAfterBiometricUnlock({
    required String email,
    required String authPassword,
    required int sessionEpoch,
  }) async {
    bool isStale() =>
        _isDisposed ||
        !isUnlocked ||
        _isDuressMode ||
        _sessionEpoch != sessionEpoch;

    try {
      if (!SupabaseService.isInitialized) {
        final ok = await SupabaseService.initialize();
        if (!ok || isStale()) return;
      }
      if (isStale()) return;

      if (SupabaseService.currentUser == null) {
        await _supabaseService.signIn(
          email: email,
          authPassword: authPassword,
        );
      }
      if (isStale()) return;

      await refreshMfaStatus();
      if (isStale()) return;

      final wasRevoked = await checkCurrentDeviceRevocation();
      if (wasRevoked || isStale()) return;
      unawaited(registerCurrentDeviceSession(force: false));

      if (_supabaseService.requiresMfaVerification() && isTwoFactorPromptDue()) {
        final nav = _navigatorKey ?? rootNavigatorKey;
        nav.currentState?.popUntil((route) => route.isFirst);
        _status = VaultLockStatus.mfaRequired;
      }
      notifyListeners();
    } catch (e) {
      debugPrint('Biometric background Supabase reconnect warning: $e');
    }
  }

  Future<bool> toggleBiometrics(bool enable) async {
    _errorMessage = null;
    if (_isDuressMode) {
      _errorMessage = 'Bu işlem mevcut modda kullanılamaz.';
      notifyListeners();
      return false;
    }
    try {
      if (enable) {
        if (_masterKey == null) return false;
        final authenticated = await runWithoutAutoLock(
          () => _biometricService.authenticate(
            reason: 'Biyometrik kilit açmayı aktifleştirmek için onaylayın',
          ),
        );
        if (authenticated) {
          await _biometricService.enableBiometrics(_masterKey!);
          _isBiometricEnabled = true;
          notifyListeners();
          return true;
        }
        return false;
      } else {
        await _biometricService.disableBiometrics();
        _isBiometricEnabled = false;
        notifyListeners();
        return true;
      }
    } catch (e) {
      _errorMessage = 'Biyometrik kilit ayarlanamadı: $e';
      notifyListeners();
      return false;
    }
  }

  void lockVault({String reason = 'Kullanıcı veya otomatik zamanlayıcı tarafından kilitlendi.'}) {
    if (_status != VaultLockStatus.unlocked && _status != VaultLockStatus.mfaRequired) {
      return;
    }
    _sessionEpoch++;
    // Dismiss all active sub-routes, credential/card editors, dialogs back to root AuthScreen
    final nav = _navigatorKey ?? rootNavigatorKey;
    nav.currentState?.popUntil((route) => route.isFirst);

    CryptoService.wipe(_masterKey);
    _masterKey = null;
    _isDuressMode = false;
    _lastDeviceRegisterAt = null;
    _status = VaultLockStatus.lockedWithPass;
    _securityLogService.logEvent(SecurityEventType.vaultLocked, reason);

    // Clear decoded image memory buffers (QR codes, avatars, attachments)
    BrandIconService.instance.clearMemoryCache();
    try {
      PaintingBinding.instance.imageCache.clear();
      PaintingBinding.instance.imageCache.clearLiveImages();
    } catch (_) {}

    // Pause centralized TOTP ticker
    TotpTickerService.instance.pause();

    // Advise runtime to clean old-generation garbage immediately
    try {
      WidgetsBinding.instance.handleMemoryPressure();
    } catch (_) {}

    notifyListeners();
  }

  Future<void> logout() async {
    _sessionEpoch++;
    final nav = _navigatorKey ?? rootNavigatorKey;
    nav.currentState?.popUntil((route) => route.isFirst);

    CryptoService.wipe(_masterKey);
    _masterKey = null;
    _isDuressMode = false;
    _lastDeviceRegisterAt = null;
    BrandIconService.instance.clearMemoryCache();
    await _biometricService.disableBiometrics();
    await disableQuickPin();
    await disableDuressPassword();
    _isBiometricEnabled = false;
    try {
      await _supabaseService.signOut();
    } catch (e) {
      debugPrint('logout signOut notice: $e');
    }
    try {
      await OfflineStorageService.clearLocal();
    } catch (e) {
      debugPrint('logout clearLocal notice: $e');
    }
    try {
      await NativeBridgeService.clearAutofillIndex();
    } catch (e) {
      debugPrint('logout clearAutofillIndex notice: $e');
    }

    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(AppConstants.keyMasterSalt);
    await prefs.remove(AppConstants.keyCachedEmail);
    await prefs.remove(AppConstants.keyTwoFactorLastVerifiedIso);
    _currentUserEmail = null;
    _currentSalt = null;
    _hasVerifiedMfa = false;
    _twoFactorLastVerified = null;

    _status = VaultLockStatus.lockedWithPass;
    notifyListeners();
  }
}
