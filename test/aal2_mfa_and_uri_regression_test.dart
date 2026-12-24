import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:multipad/constants.dart';
import 'package:multipad/models/vault_item.dart';
import 'package:multipad/providers/auth_provider.dart';
import 'package:multipad/providers/vault_provider.dart';
import 'package:multipad/services/biometric_service.dart';
import 'package:multipad/services/crypto_service.dart';
import 'package:multipad/services/database_service.dart';
import 'package:multipad/services/native_bridge_service.dart';
import 'package:multipad/services/offline_storage_service.dart';
import 'package:multipad/services/pairing_service.dart';
import 'package:multipad/services/security_log_service.dart';
import 'package:multipad/services/supabase_service.dart';
import 'package:multipad/services/totp_ticker_service.dart';
import 'package:multipad/widgets/credential_detail_pane.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class _AalFakeSupabaseService extends SupabaseService {
  bool activeSession = false;
  String? userId = 'user-1';
  bool mfaRequired = false;
  bool signInElevatesToAal1RequiringMfa = false;
  String? saltToReturn;
  List<Factor> factorsToReturn = const [];

  final List<String> callLog = [];
  final List<String> verifiedFactorIds = [];
  final List<Map<String, dynamic>> remoteItems = [];
  final List<Map<String, dynamic>> remoteAttachments = [];
  final List<Map<String, dynamic>> upsertedItems = [];
  final List<Map<String, dynamic>> upsertedAttachments = [];
  final List<String> deletedItemIds = [];
  final List<String> deletedAttachmentIds = [];
  final List<String> deletedAttachmentsForItemIds = [];
  int fetchItemsCalls = 0;
  int fetchAttachmentsCalls = 0;
  int fetchAttachmentByIdCalls = 0;
  int subscribeVaultCalls = 0;
  int subscribeAttachmentCalls = 0;
  int subscribeDeviceCalls = 0;
  int registerDeviceCalls = 0;
  int checkRevokedCalls = 0;
  bool deviceRevoked = false;
  bool failSignInOffline = false;

  @override
  bool get hasActiveSession => activeSession;

  @override
  String? get activeUserId => activeSession ? userId : null;

  @override
  bool requiresMfaVerification() => activeSession && mfaRequired;

  @override
  Future<String?> fetchUserMasterSalt(String email) async {
    callLog.add('fetchUserMasterSalt');
    return saltToReturn;
  }

  @override
  Future<AuthResponse> signIn({
    required String email,
    required String authPassword,
  }) async {
    callLog.add('signIn');
    if (failSignInOffline) {
      throw Exception('SocketException: offline');
    }
    activeSession = true;
    if (signInElevatesToAal1RequiringMfa) {
      mfaRequired = true;
    }
    return AuthResponse();
  }

  @override
  Future<AuthResponse> signUp({
    required String email,
    required String authPassword,
    required String masterSalt,
  }) async {
    callLog.add('signUp');
    activeSession = true;
    return AuthResponse();
  }

  @override
  Future<void> signOut({SignOutScope scope = SignOutScope.local}) async {
    callLog.add('signOut');
    activeSession = false;
    mfaRequired = false;
  }

  @override
  Future<List<Factor>> listTotpFactors() async {
    callLog.add('listTotpFactors');
    return List<Factor>.from(factorsToReturn);
  }

  @override
  Future<AuthMFAVerifyResponse> verifyTotpMfa({
    required String factorId,
    required String code,
  }) async {
    callLog.add('verifyTotpMfa:$factorId');
    verifiedFactorIds.add(factorId);
    mfaRequired = false;
    return AuthMFAVerifyResponse(
      accessToken: 'aal2-jwt',
      tokenType: 'bearer',
      expiresIn: const Duration(hours: 1),
      refreshToken: 'refresh-token',
      user: User(
        id: userId ?? 'user-1',
        appMetadata: const {},
        userMetadata: const {},
        aud: 'authenticated',
        createdAt: DateTime.utc(2026, 1, 1).toIso8601String(),
      ),
    );
  }

  @override
  Future<bool> registerCurrentDevice({
    required String deviceId,
    required String deviceName,
    required String platform,
    required String appVersion,
  }) async {
    callLog.add('registerCurrentDevice');
    registerDeviceCalls++;
    if (requiresMfaVerification()) {
      throw Exception('MFA (aal2) required');
    }
    return true;
  }

  @override
  Future<bool> isDeviceRevoked(String deviceId) async {
    callLog.add('isDeviceRevoked');
    checkRevokedCalls++;
    if (requiresMfaVerification()) {
      throw Exception('MFA (aal2) required');
    }
    return deviceRevoked;
  }

  @override
  Future<List<Map<String, dynamic>>> fetchVaultItems() async {
    callLog.add('fetchVaultItems');
    fetchItemsCalls++;
    // Simulate Supabase is_aal_satisfied() RLS returning [] on aal1!
    if (requiresMfaVerification()) {
      return [];
    }
    return List<Map<String, dynamic>>.from(remoteItems);
  }

  @override
  Future<void> upsertVaultItem(Map<String, dynamic> itemMap) async {
    callLog.add('upsertVaultItem:${itemMap['id']}');
    upsertedItems.add(Map<String, dynamic>.from(itemMap));
  }

  @override
  Future<void> deleteVaultItem(String itemId) async {
    callLog.add('deleteVaultItem:$itemId');
    deletedItemIds.add(itemId);
  }

  @override
  Future<List<Map<String, dynamic>>> fetchVaultAttachments() async {
    callLog.add('fetchVaultAttachments');
    fetchAttachmentsCalls++;
    if (requiresMfaVerification()) {
      return [];
    }
    return List<Map<String, dynamic>>.from(remoteAttachments);
  }

  @override
  Future<Map<String, dynamic>?> fetchVaultAttachmentById(
    String attachmentId,
  ) async {
    callLog.add('fetchVaultAttachmentById:$attachmentId');
    fetchAttachmentByIdCalls++;
    return null;
  }

  @override
  Future<void> upsertVaultAttachment(Map<String, dynamic> attachmentMap) async {
    callLog.add('upsertVaultAttachment:${attachmentMap['id']}');
    upsertedAttachments.add(Map<String, dynamic>.from(attachmentMap));
  }

  @override
  Future<void> deleteVaultAttachment(String attachmentId) async {
    callLog.add('deleteVaultAttachment:$attachmentId');
    deletedAttachmentIds.add(attachmentId);
  }

  @override
  Future<void> deleteVaultAttachmentsForItem(String itemId) async {
    callLog.add('deleteVaultAttachmentsForItem:$itemId');
    deletedAttachmentsForItemIds.add(itemId);
  }

  @override
  RealtimeChannel? subscribeToVaultChanges(
    void Function(PostgresChangePayload payload) onData,
  ) {
    callLog.add('subscribeToVaultChanges');
    subscribeVaultCalls++;
    return null;
  }

  @override
  RealtimeChannel? subscribeToVaultAttachmentChanges(
    void Function(PostgresChangePayload payload) onData,
  ) {
    callLog.add('subscribeToVaultAttachmentChanges');
    subscribeAttachmentCalls++;
    return null;
  }

  @override
  RealtimeChannel? subscribeToDeviceChanges(
    void Function(PostgresChangePayload payload) onData,
  ) {
    callLog.add('subscribeToDeviceChanges');
    subscribeDeviceCalls++;
    return null;
  }
}

class _FakeBiometricService extends BiometricService {
  List<int>? keyToReturn;

  @override
  Future<bool> canCheckBiometrics() async => true;

  @override
  Future<bool> isBiometricUnlockEnabled() async => true;

  @override
  Future<List<int>?> retrieveBiometricMasterKey() async =>
      keyToReturn != null ? List<int>.from(keyToReturn!) : null;
}

class _NoOpSecurityLogService extends SecurityLogService {
  @override
  Future<void> logEvent(
    SecurityEventType type,
    String detail, {
    bool isWarning = false,
  }) async {}

  @override
  Future<void> resetFailedAttempts({bool clearBiometricDisable = true}) async {}

  @override
  Future<int> getFailedAttempts() async => 0;

  @override
  Future<bool> isBiometricTemporarilyDisabled() async => false;

  @override
  Future<Duration> getRemainingLockout() async => Duration.zero;
}

Factor _totpFactor(String id, FactorStatus status) => Factor(
      id: id,
      friendlyName: 'Authenticator-$id',
      factorType: FactorType.totp,
      status: status,
      createdAt: DateTime.utc(2026, 1, 1),
      updatedAt: DateTime.utc(2026, 1, 1),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const nativeChannel = MethodChannel('com.multipad.multipad/native');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    NativeBridgeService.resetForTesting();
    SupabaseService.resetForTesting();
    TotpTickerService.instance.resetForTesting();
    DatabaseService.configureForTesting(dbPath: inMemoryDatabasePath);
    messenger.setMockMethodCallHandler(nativeChannel, (call) async => null);
  });

  tearDown(() async {
    SupabaseService.resetForTesting();
    messenger.setMockMethodCallHandler(nativeChannel, null);
    await DatabaseService.closeForTesting();
  });

  group('Item 1: AAL1 vs AAL2 MFA enforcement in AuthProvider', () {
    test(
      'login() forces mfaRequired on fresh aal1 session even inside 30-day 2FA window',
      () async {
        final fakeSupa = _AalFakeSupabaseService()
          ..signInElevatesToAal1RequiringMfa = true
          ..factorsToReturn = [_totpFactor('verified-1', FactorStatus.verified)];

        SupabaseService.debugSdkInitializer = (_, __) async {};
        final auth = AuthProvider(
          supabaseService: fakeSupa,
          securityLogService: _NoOpSecurityLogService(),
        );
        addTearDown(auth.dispose);

        await auth.register(
          email: 'mfa@example.com',
          masterPassword: 'MasterPassword#2026',
          useArgon2id: false,
        );
        // Simulate recent 2FA verification (1 day ago -> isTwoFactorPromptDue() == false)
        await auth.saveTwoFactorVerification(
          DateTime.now().toUtc().subtract(const Duration(days: 1)),
        );
        expect(auth.isTwoFactorPromptDue(), isFalse);
        auth.lockVault();
        fakeSupa.activeSession = false;
        fakeSupa.callLog.clear();
        fakeSupa.registerDeviceCalls = 0;

        // Initialize cloud so login signs into Supabase on fresh aal1
        await SupabaseService.initialize(
          customUrl: 'https://example.supabase.co',
          customAnonKey: 'anon-key',
        );

        final ok = await auth.login(
          email: 'mfa@example.com',
          masterPassword: 'MasterPassword#2026',
        );

        expect(ok, isTrue);
        expect(auth.isTwoFactorPromptDue(), isFalse);
        expect(auth.status, VaultLockStatus.mfaRequired);
        expect(auth.isUnlocked, isFalse);
        expect(fakeSupa.registerDeviceCalls, 0);
      },
    );

    test(
      'unlockWithQuickPin() forces mfaRequired when active session is aal1 even inside 30-day window, and unlocks cleanly when already aal2',
      () async {
        final fakeSupa = _AalFakeSupabaseService()
          ..factorsToReturn = [_totpFactor('verified-1', FactorStatus.verified)];

        final auth = AuthProvider(
          supabaseService: fakeSupa,
          securityLogService: _NoOpSecurityLogService(),
        );
        addTearDown(auth.dispose);

        await auth.register(
          email: 'pin-mfa@example.com',
          masterPassword: 'MasterPassword#2026',
          useArgon2id: false,
        );
        expect(await auth.enableQuickPin('654321'), isTrue);
        await auth.saveTwoFactorVerification(
          DateTime.now().toUtc().subtract(const Duration(days: 1)),
        );
        auth.lockVault();

        // Case A: Active aal1 session -> MUST require MFA regardless of 30-day window
        fakeSupa.activeSession = true;
        fakeSupa.mfaRequired = true;
        fakeSupa.registerDeviceCalls = 0;
        fakeSupa.checkRevokedCalls = 0;

        expect(await auth.unlockWithQuickPin('654321'), isTrue);
        expect(auth.status, VaultLockStatus.mfaRequired);
        expect(auth.isUnlocked, isFalse);
        expect(fakeSupa.registerDeviceCalls, 0);
        expect(fakeSupa.checkRevokedCalls, 0);

        // Case B: Session already aal2 and within 30-day window -> unlocks immediately
        auth.cancelMfaAndLock();
        fakeSupa.mfaRequired = false;
        expect(await auth.unlockWithQuickPin('654321'), isTrue);
        expect(auth.status, VaultLockStatus.unlocked);
        expect(auth.isUnlocked, isTrue);
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(fakeSupa.checkRevokedCalls, greaterThanOrEqualTo(1));
        expect(fakeSupa.registerDeviceCalls, greaterThanOrEqualTo(1));

        // Case C: Session already aal2, but 30-day periodic re-prompt expired -> still requires MFA
        auth.lockVault();
        await auth.saveTwoFactorVerification(
          DateTime.now().toUtc().subtract(const Duration(days: 35)),
        );
        expect(auth.isTwoFactorPromptDue(), isTrue);
        expect(await auth.unlockWithQuickPin('654321'), isTrue);
        expect(auth.status, VaultLockStatus.mfaRequired);
      },
    );

    test(
      'unlockWithBiometrics() forces mfaRequired on active aal1 session even inside 30-day window',
      () async {
        final fakeSupa = _AalFakeSupabaseService()
          ..factorsToReturn = [_totpFactor('verified-1', FactorStatus.verified)];
        final fakeBio = _FakeBiometricService();
        final auth = AuthProvider(
          supabaseService: fakeSupa,
          biometricService: fakeBio,
          securityLogService: _NoOpSecurityLogService(),
        );
        addTearDown(auth.dispose);

        await auth.register(
          email: 'bio-mfa@example.com',
          masterPassword: 'MasterPassword#2026',
          useArgon2id: false,
        );
        fakeBio.keyToReturn = List<int>.from(auth.masterKey!);
        await auth.saveTwoFactorVerification(
          DateTime.now().toUtc().subtract(const Duration(hours: 12)),
        );
        auth.lockVault();

        fakeSupa.activeSession = true;
        fakeSupa.mfaRequired = true;

        expect(await auth.unlockWithBiometrics(), isTrue);
        expect(auth.status, VaultLockStatus.mfaRequired);
        expect(auth.isUnlocked, isFalse);
        expect(fakeSupa.registerDeviceCalls, 0);
        expect(fakeSupa.checkRevokedCalls, 0);
      },
    );

    test(
      'background biometric reconnect checks requiresMfaVerification() BEFORE device revocation/registration RPCs and forces mfaRequired on aal1',
      () async {
        final fakeSupa = _AalFakeSupabaseService()
          ..signInElevatesToAal1RequiringMfa = true
          ..factorsToReturn = [_totpFactor('verified-1', FactorStatus.verified)];
        final fakeBio = _FakeBiometricService();
        SupabaseService.debugSdkInitializer = (_, __) async {};

        final auth = AuthProvider(
          supabaseService: fakeSupa,
          biometricService: fakeBio,
          securityLogService: _NoOpSecurityLogService(),
        );
        addTearDown(auth.dispose);

        await auth.register(
          email: 'reconnect@example.com',
          masterPassword: 'MasterPassword#2026',
          useArgon2id: false,
        );
        fakeBio.keyToReturn = List<int>.from(auth.masterKey!);
        await auth.saveTwoFactorVerification(
          DateTime.now().toUtc().subtract(const Duration(days: 2)),
        );
        // Save Supabase config so unlockWithBiometrics triggers background reconnect
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(
          AppConstants.keySupabaseUrl,
          'https://example.supabase.co',
        );
        await prefs.setString(AppConstants.keySupabaseAnonKey, 'anon-key');
        auth.lockVault();
        fakeSupa.activeSession = false;
        fakeSupa.callLog.clear();
        fakeSupa.registerDeviceCalls = 0;
        fakeSupa.checkRevokedCalls = 0;

        // Unlocks locally first, then _reconnectSupabaseAfterBiometricUnlock signs in on aal1
        expect(await auth.unlockWithBiometrics(), isTrue);
        // Allow background reconnect microtasks/futures to settle
        await Future<void>.delayed(const Duration(milliseconds: 50));

        expect(auth.isTwoFactorPromptDue(), isFalse);
        expect(auth.status, VaultLockStatus.mfaRequired);
        expect(auth.isUnlocked, isFalse);
        // CRITICAL: Neither checkCurrentDeviceRevocation nor registerCurrentDeviceSession ran on aal1!
        expect(fakeSupa.checkRevokedCalls, 0);
        expect(fakeSupa.registerDeviceCalls, 0);
        expect(fakeSupa.callLog, contains('signIn'));
        expect(fakeSupa.callLog, isNot(contains('isDeviceRevoked')));
        expect(fakeSupa.callLog, isNot(contains('registerCurrentDevice')));

        // Elevating via verifyLoginMfa() completes aal2 and THEN runs device registration + revocation check
        expect(await auth.verifyLoginMfa('123456'), isTrue);
        await Future<void>.delayed(const Duration(milliseconds: 30));
        expect(auth.status, VaultLockStatus.unlocked);
        expect(fakeSupa.registerDeviceCalls, 1);
        expect(fakeSupa.checkRevokedCalls, 1);
      },
    );

    test(
      'completePairingSetup() forces mfaRequired on fresh aal1 sign-in even inside 30-day window',
      () async {
        final fakeSupa = _AalFakeSupabaseService()
          ..signInElevatesToAal1RequiringMfa = true
          ..factorsToReturn = [_totpFactor('verified-1', FactorStatus.verified)];
        SupabaseService.debugSdkInitializer = (_, __) async {};

        final auth = AuthProvider(
          supabaseService: fakeSupa,
          securityLogService: _NoOpSecurityLogService(),
        );
        addTearDown(auth.dispose);

        await auth.saveTwoFactorVerification(
          DateTime.now().toUtc().subtract(const Duration(hours: 1)),
        );
        final payload = PairingPayload(
          supabaseUrl: 'https://example.supabase.co',
          supabaseAnonKey: 'anon-key',
          email: 'paired@example.com',
          masterSalt: auth.cryptoService.generateSalt(useArgon2id: false),
          masterKeyBase64: base64Encode(List<int>.filled(32, 7)),
        );

        final ok = await auth.completePairingSetup(payload);
        expect(ok, isTrue);
        expect(auth.status, VaultLockStatus.mfaRequired);
        expect(auth.isUnlocked, isFalse);
        expect(fakeSupa.registerDeviceCalls, 0);
      },
    );

    test(
      'connectCloudWhileUnlocked() transitions to mfaRequired when account requires aal2 and skips device RPC on aal1',
      () async {
        final fakeSupa = _AalFakeSupabaseService()
          ..signInElevatesToAal1RequiringMfa = true
          ..factorsToReturn = [_totpFactor('verified-1', FactorStatus.verified)];
        SupabaseService.debugSdkInitializer = (_, __) async {};

        final auth = AuthProvider(
          supabaseService: fakeSupa,
          securityLogService: _NoOpSecurityLogService(),
        );
        addTearDown(auth.dispose);

        await auth.register(
          email: 'connect@example.com',
          masterPassword: 'MasterPassword#2026',
          useArgon2id: false,
        );
        fakeSupa.activeSession = false;
        fakeSupa.registerDeviceCalls = 0;

        final ok = await auth.connectCloudWhileUnlocked(
          url: 'https://example.supabase.co',
          anonKey: 'anon-key',
        );

        expect(ok, isTrue);
        expect(auth.status, VaultLockStatus.mfaRequired);
        expect(auth.isUnlocked, isFalse);
        expect(fakeSupa.registerDeviceCalls, 0);
      },
    );

    test(
      'changeMasterPassword() fails closed while an active cloud session still requires aal2',
      () async {
        final fakeSupa = _AalFakeSupabaseService();
        final auth = AuthProvider(
          supabaseService: fakeSupa,
          securityLogService: _NoOpSecurityLogService(),
        );
        addTearDown(auth.dispose);

        await auth.register(
          email: 'rekey-aal1@example.com',
          masterPassword: 'MasterPassword#2026',
          useArgon2id: false,
        );
        fakeSupa.activeSession = true;
        fakeSupa.mfaRequired = true;

        var callbackInvoked = false;
        final changed = await auth.changeMasterPassword(
          currentPassword: 'MasterPassword#2026',
          newPassword: 'NewMasterPassword#2026',
          onReEncryptVault: (_) async {
            callbackInvoked = true;
          },
        );
        expect(changed, isFalse);
        expect(callbackInvoked, isFalse);
        expect(auth.errorMessage, isNotNull);
      },
    );

    test(
      'offline unlock preserves 30-day window when no live aal1 session exists and fails closed when expired',
      () async {
        final fakeSupa = _AalFakeSupabaseService()..failSignInOffline = true;
        final fakeBio = _FakeBiometricService();
        final auth = AuthProvider(
          supabaseService: fakeSupa,
          biometricService: fakeBio,
          securityLogService: _NoOpSecurityLogService(),
        );
        addTearDown(auth.dispose);

        await auth.register(
          email: 'offline-mfa@example.com',
          masterPassword: 'MasterPassword#2026',
          useArgon2id: false,
        );
        fakeBio.keyToReturn = List<int>.from(auth.masterKey!);
        // Simulate verified MFA known locally
        fakeSupa.activeSession = true;
        fakeSupa.factorsToReturn = [_totpFactor('v1', FactorStatus.verified)];
        await auth.refreshMfaStatus();
        expect(auth.hasVerifiedMfa, isTrue);

        // Verified 2 days ago, now completely offline (no live session) -> unlocks offline
        await auth.saveTwoFactorVerification(
          DateTime.now().toUtc().subtract(const Duration(days: 2)),
        );
        fakeSupa.activeSession = false;
        auth.lockVault();
        expect(await auth.unlockWithBiometrics(), isTrue);
        expect(auth.status, VaultLockStatus.unlocked);

        // Expired (>30 days ago) while offline -> fails closed to mfaRequired
        auth.lockVault();
        await auth.saveTwoFactorVerification(
          DateTime.now().toUtc().subtract(const Duration(days: 40)),
        );
        expect(await auth.unlockWithBiometrics(), isTrue);
        expect(auth.status, VaultLockStatus.mfaRequired);
      },
    );
  });

  group('Item 2: AuthProvider.verifyLoginMfa() verified-factor filtering', () {
    test(
      'verifyLoginMfa() skips abandoned FactorStatus.unverified factor and verifies against FactorStatus.verified factor',
      () async {
        final fakeSupa = _AalFakeSupabaseService()
          ..activeSession = true
          ..mfaRequired = true
          ..factorsToReturn = [
            _totpFactor('abandoned-unverified', FactorStatus.unverified),
            _totpFactor('real-verified', FactorStatus.verified),
          ];
        final auth = AuthProvider(
          supabaseService: fakeSupa,
          securityLogService: _NoOpSecurityLogService(),
        );
        addTearDown(auth.dispose);

        await auth.register(
          email: 'factor-filter@example.com',
          masterPassword: 'MasterPassword#2026',
          useArgon2id: false,
        );
        fakeSupa.activeSession = true;
        fakeSupa.mfaRequired = true;

        final ok = await auth.verifyLoginMfa('123456');
        expect(ok, isTrue);
        expect(auth.status, VaultLockStatus.unlocked);
        expect(fakeSupa.verifiedFactorIds, ['real-verified']);
        expect(fakeSupa.verifiedFactorIds, isNot(contains('abandoned-unverified')));
      },
    );

    test(
      'verifyLoginMfa() and refreshMfaStatus() treat unverified-only factors as no active MFA',
      () async {
        final fakeSupa = _AalFakeSupabaseService()
          ..activeSession = true
          ..mfaRequired = false
          ..factorsToReturn = [
            _totpFactor('abandoned-only', FactorStatus.unverified),
          ];
        final auth = AuthProvider(
          supabaseService: fakeSupa,
          securityLogService: _NoOpSecurityLogService(),
        );
        addTearDown(auth.dispose);

        await auth.register(
          email: 'unverified-only@example.com',
          masterPassword: 'MasterPassword#2026',
          useArgon2id: false,
        );
        fakeSupa.activeSession = true;

        await auth.refreshMfaStatus();
        expect(auth.hasVerifiedMfa, isFalse);

        final ok = await auth.verifyLoginMfa('654321');
        expect(ok, isTrue);
        expect(auth.status, VaultLockStatus.unlocked);
        expect(auth.hasVerifiedMfa, isFalse);
        expect(fakeSupa.verifiedFactorIds, isEmpty);
      },
    );
  });

  group('Item 1 (Defense in Depth): VaultProvider blocks cloud sync, Realtime, and cloud writes on aal1', () {
    Future<void> seedCleanSyncedLocalItem({
      required List<int> masterKey,
      required VaultItem item,
    }) async {
      final crypto = CryptoService();
      final enc = await crypto.encryptData(
        item.toPlainJson(),
        masterKey,
        aad: CryptoService.vaultItemAad(item.id, item.type.storageKey),
      );
      final map = item.toStorageMap(
        encryptedPayload: enc.ciphertext,
        iv: enc.iv,
        mac: enc.mac,
      );
      await OfflineStorageService.upsertLocalItem(
        map,
        dirty: false,
        baseHash: item.computeContentHash(),
      );
    }

    test(
      'loadVault() on aal1 session NEVER calls fetchVaultItems/Realtime and NEVER wipes cleanly synced local SQLite items or attachments',
      () async {
        final masterKey = List<int>.generate(32, (i) => i + 11);
        final item = VaultItem(
          id: 'item-clean-1',
          type: VaultItemType.credential,
          title: 'GitHub',
          username: 'alice',
          password: 'SuperSecretPassword#1',
          website: 'https://github.com',
        );
        await seedCleanSyncedLocalItem(masterKey: masterKey, item: item);
        await OfflineStorageService.upsertAttachment(
          {
            'id': 'att-clean-1',
            'item_id': item.id,
            'file_name': 'encrypted',
            'mime_type': 'application/octet-stream',
            'size_bytes': 0,
            'sha256': 'hash123',
            'ciphertext': 'Y2lwaGVy',
            'iv': 'aXY=',
            'mac': 'bWFj',
            'is_deleted': false,
            'dirty': false,
            'created_at': DateTime.utc(2026, 1, 1).toIso8601String(),
            'updated_at': DateTime.utc(2026, 1, 1).toIso8601String(),
          },
          dirty: false,
        );

        final fakeSupa = _AalFakeSupabaseService()
          ..activeSession = true
          ..mfaRequired = true; // aal1 session! fetchVaultItems would return [] under RLS!

        var revocationHookCalls = 0;
        final vault = VaultProvider(supabaseService: fakeSupa)
          ..configureDeviceRevocationHooks(
            onCheckDeviceRevocation: () async {
              revocationHookCalls++;
            },
          );
        addTearDown(vault.dispose);

        vault.syncAuthState(isUnlocked: true, masterKey: masterKey);
        await Future<void>.delayed(const Duration(milliseconds: 50));
        await vault.loadVault();

        // Phase 1 loaded local SQLite item cleanly; Phase 2 did NOT run on aal1!
        expect(vault.items.map((i) => i.id), ['item-clean-1']);
        expect(vault.isOnlineSyncActive, isFalse);
        expect(fakeSupa.fetchItemsCalls, 0);
        expect(fakeSupa.fetchAttachmentsCalls, 0);
        expect(fakeSupa.subscribeVaultCalls, 0);
        expect(fakeSupa.subscribeAttachmentCalls, 0);
        expect(fakeSupa.subscribeDeviceCalls, 0);
        expect(revocationHookCalls, 0);

        // Local SQLite item and attachment MUST STILL EXIST!
        final remainingLocalItems = await OfflineStorageService.loadLocalItems();
        expect(remainingLocalItems.map((r) => r['id']), ['item-clean-1']);
        final remainingAttachment =
            await OfflineStorageService.loadAttachmentById('att-clean-1');
        expect(remainingAttachment, isNotNull);

        // Even explicit syncAttachmentsWithCloudForTesting must skip on aal1
        await vault.syncAttachmentsWithCloudForTesting();
        expect(fakeSupa.fetchAttachmentsCalls, 0);
        expect(
          await OfflineStorageService.loadAttachmentById('att-clean-1'),
          isNotNull,
        );
      },
    );

    test(
      'VaultProvider defers cloud writes/deletes and blocks rekey while session is aal1, then syncs cleanly after elevating to aal2',
      () async {
        final masterKey = List<int>.generate(32, (i) => i + 21);
        final fakeSupa = _AalFakeSupabaseService()
          ..activeSession = true
          ..mfaRequired = true;

        final vault = VaultProvider(supabaseService: fakeSupa);
        addTearDown(vault.dispose);

        vault.syncAuthState(isUnlocked: true, masterKey: masterKey);
        await Future<void>.delayed(const Duration(milliseconds: 40));

        final note = VaultItem(
          id: 'note-aal1',
          type: VaultItemType.note,
          title: 'Local Draft While AAL1',
          content: 'Must stay dirty locally',
        );
        await vault.saveItem(note);
        expect(fakeSupa.upsertedItems, isEmpty);

        // Attachment encrypt/store & delete must NOT push to Supabase on aal1
        final meta = await vault.encryptAndStoreAttachment(
          itemId: note.id,
          fileName: 'secret.txt',
          mimeType: 'text/plain',
          bytes: Uint8List.fromList(utf8.encode('hello')),
        );
        expect(fakeSupa.upsertedAttachments, isEmpty);

        await vault.deleteEncryptedAttachment(meta.id);
        expect(fakeSupa.deletedAttachmentIds, isEmpty);

        // Rekeying master password while active cloud session is aal1 MUST fail closed
        await expectLater(
          () => vault.reEncryptAllWithNewKey(List<int>.filled(32, 99)),
          throwsA(isA<Exception>()),
        );

        // Deleting an item on aal1 keeps local dirty tombstone without calling cloud
        final second = VaultItem(
          id: 'note-del-aal1',
          type: VaultItemType.note,
          title: 'Temp',
          content: 'Temp',
        );
        await vault.saveItem(second);
        await vault.deleteItem(second.id);
        expect(fakeSupa.deletedItemIds, isEmpty);
        expect(fakeSupa.deletedAttachmentsForItemIds, isEmpty);

        // Now elevate session to aal2 -> syncAuthState subscribes Realtime and pushes dirty mutations!
        fakeSupa.mfaRequired = false;
        vault.syncAuthState(isUnlocked: true, masterKey: masterKey);
        await Future<void>.delayed(const Duration(milliseconds: 80));

        expect(fakeSupa.subscribeVaultCalls, 1);
        expect(fakeSupa.subscribeAttachmentCalls, 1);
        expect(fakeSupa.subscribeDeviceCalls, 1);
        expect(fakeSupa.fetchItemsCalls, greaterThanOrEqualTo(1));
        expect(
          fakeSupa.upsertedItems.map((m) => m['id']),
          contains('note-aal1'),
        );
        expect(fakeSupa.deletedItemIds, contains('note-del-aal1'));
        expect(vault.isOnlineSyncActive, isTrue);
      },
    );
  });

  group('Item 3: CredentialDetailPane.parseSafeExternalUri bare loopback host handling', () {
    test('defaults scheme-less loopback hosts (localhost, 127.0.0.1, [::1]) to http://', () {
      final expectedHttp = <String, String>{
        'localhost': 'http://localhost',
        'LOCALHOST/admin': 'http://localhost/admin',
        'localhost:3000': 'http://localhost:3000',
        'localhost:3000/admin?tab=1#top': 'http://localhost:3000/admin?tab=1#top',
        '127.0.0.1': 'http://127.0.0.1',
        '127.0.0.1/login': 'http://127.0.0.1/login',
        '127.0.0.1:8080/api?x=1': 'http://127.0.0.1:8080/api?x=1',
        '[::1]': 'http://[::1]',
        '[::1]/status': 'http://[::1]/status',
        '[::1]?ping=1': 'http://[::1]?ping=1',
        '[::1]:3000/admin': 'http://[::1]:3000/admin',
        '  localhost:5173/dev  ': 'http://localhost:5173/dev',
      };

      for (final entry in expectedHttp.entries) {
        final parsed = CredentialDetailPane.parseSafeExternalUri(entry.key);
        expect(
          parsed,
          Uri.parse(entry.value),
          reason: 'Expected "${entry.key}" -> "${entry.value}"',
        );
      }
    });

    test('preserves explicit https:// on loopback hosts and defaults external scheme-less hosts to https://', () {
      final expectedHttps = <String, String>{
        'https://localhost:3000/admin': 'https://localhost:3000/admin',
        'https://127.0.0.1:8443/login': 'https://127.0.0.1:8443/login',
        'https://[::1]:8443/app': 'https://[::1]:8443/app',
        'example.com/login': 'https://example.com/login',
        'example.com:8443/login': 'https://example.com:8443/login',
        'localhost.evil.com/login': 'https://localhost.evil.com/login',
        '127.0.0.1.evil.com/login': 'https://127.0.0.1.evil.com/login',
        '127.0.0.2:8080/admin': 'https://127.0.0.2:8080/admin',
        '192.168.1.1:8080/router': 'https://192.168.1.1:8080/router',
        'localhost@evil.com/phish': 'https://localhost@evil.com/phish',
        '[2001:db8::1]:8443/app': 'https://[2001:db8::1]:8443/app',
      };

      for (final entry in expectedHttps.entries) {
        final parsed = CredentialDetailPane.parseSafeExternalUri(entry.key);
        expect(
          parsed,
          Uri.parse(entry.value),
          reason: 'Expected "${entry.key}" -> "${entry.value}"',
        );
      }
    });

    test('strictly rejects non-http(s) schemes and malformed loopback/IPv6 inputs', () {
      for (final bad in [
        '',
        '   ',
        '//localhost/admin',
        'javascript:alert(1)',
        'javascript:localhost',
        'file://localhost/etc/passwd',
        'ftp://127.0.0.1/pub',
        'smb://[::1]/share',
        'mailto:admin@localhost',
        'tel:8080',
        'http:localhost',
        '::1',
        '[::1]:',
        '[::1]:0',
        '[::1]:99999',
        '[::1]:abc',
        '[:::1]',
        '[::1]evil',
        'localhost:',
        'localhost:0',
        'localhost:99999',
        '127.0.0.1:70000',
      ]) {
        expect(
          CredentialDetailPane.parseSafeExternalUri(bad),
          isNull,
          reason: 'Expected "$bad" to be rejected',
        );
      }
    });
  });
}
