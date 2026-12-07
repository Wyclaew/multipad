import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:multipad/constants.dart';
import 'package:multipad/l10n/app_localizations.dart';
import 'package:multipad/main.dart';
import 'package:multipad/providers/auth_provider.dart';
import 'package:multipad/providers/settings_provider.dart';
import 'package:multipad/providers/vault_provider.dart';
import 'package:multipad/screens/auth_screen.dart';
import 'package:multipad/screens/home_screen.dart';
import 'package:multipad/screens/splash_screen.dart';
import 'package:multipad/services/biometric_service.dart';
import 'package:multipad/services/database_service.dart';
import 'package:multipad/services/native_bridge_service.dart';
import 'package:multipad/services/pairing_service.dart';
import 'package:multipad/services/security_log_service.dart';
import 'package:multipad/services/supabase_service.dart';
import 'package:multipad/services/totp_ticker_service.dart';
import 'package:multipad/services/update_service.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class _ControlledBiometricService extends BiometricService {
  bool canCheck = true;
  bool enabled = true;
  List<int>? keyToReturn;
  BiometricRetrieveStatus? statusToSimulate;
  Completer<void>? retrieveGate;
  int calls = 0;

  @override
  Future<bool> canCheckBiometrics() async => canCheck;

  @override
  Future<bool> isBiometricUnlockEnabled() async => enabled;

  @override
  BiometricRetrieveStatus? get lastRetrieveStatus => statusToSimulate;

  @override
  Future<List<int>?> retrieveBiometricMasterKey() async {
    calls++;
    if (retrieveGate != null) {
      await retrieveGate!.future;
    }
    return keyToReturn;
  }
}

class _TrackingSupabaseService extends SupabaseService {
  int signInCalls = 0;
  int fetchSaltCalls = 0;
  String? saltToReturn;
  Completer<void>? signInGate;

  @override
  Future<String?> fetchUserMasterSalt(String email) async {
    fetchSaltCalls++;
    return saltToReturn;
  }

  @override
  Future<AuthResponse> signIn({
    required String email,
    required String authPassword,
  }) async {
    signInCalls++;
    if (signInGate != null) {
      await signInGate!.future;
    }
    return AuthResponse();
  }

  @override
  Future<AuthResponse> signUp({
    required String email,
    required String authPassword,
    required String masterSalt,
  }) async {
    return AuthResponse();
  }

  @override
  bool requiresMfaVerification() => false;

  @override
  Future<List<Factor>> listTotpFactors() async => const [];
}

class _SilentSecurityLogService extends SecurityLogService {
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const nativeChannel = MethodChannel('com.multipad.multipad/native');
  const localAuthChannel = MethodChannel('plugins.flutter.io/local_auth');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  late Directory tempDir;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    tempDir = Directory.systemTemp.createTempSync('multipad_p0_test_');
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    NativeBridgeService.resetForTesting();
    SupabaseService.resetForTesting();
    TotpTickerService.instance.resetForTesting();
    SplashScreen.debugDisableAnimations = false;
    DatabaseService.configureForTesting(dbPath: inMemoryDatabasePath);

    messenger.setMockMethodCallHandler(nativeChannel, (call) async {
      switch (call.method) {
        case 'consumePendingLaunchAction':
          return null;
        case 'getPendingAutofillCredentials':
          return <dynamic>[];
        case 'isWindowMaximized':
          return false;
        default:
          return true;
      }
    });
    messenger.setMockMethodCallHandler(localAuthChannel, (call) async {
      switch (call.method) {
        case 'isDeviceSupported':
        case 'canCheckBiometrics':
        case 'authenticate':
          return true;
        case 'getAvailableBiometrics':
          return ['fingerprint'];
        default:
          return null;
      }
    });
  });

  tearDown(() async {
    TotpTickerService.instance.resetForTesting();
    NativeBridgeService.resetForTesting();
    SupabaseService.resetForTesting();
    SplashScreen.debugDisableAnimations = false;
    messenger.setMockMethodCallHandler(nativeChannel, null);
    messenger.setMockMethodCallHandler(localAuthChannel, null);
    await DatabaseService.closeForTesting();
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  group('P0-1: Reactive _VaultRootGate after SplashScreen & Biometric Diagnostics', () {
    testWidgets(
      'MultiPadApp(showSplash: true) transitions Splash -> Auth -> unlock -> Home -> lock -> Auth -> re-pair -> Home',
      (tester) async {
        final fakeBio = _ControlledBiometricService()
          ..canCheck = true
          ..enabled = false;
        final auth = AuthProvider(
          biometricService: fakeBio,
          securityLogService: _SilentSecurityLogService(),
          navigatorKey: rootNavigatorKey,
        );
        final vault = VaultProvider();
        final settings = SettingsProvider();

        await tester.runAsync(() async {
          await settings.load();
          await auth.register(
            email: 'p0gate@example.com',
            masterPassword: 'MasterPassword#2026',
            useArgon2id: false,
          );
          final savedKey = List<int>.from(auth.masterKey!);
          fakeBio.keyToReturn = savedKey;
          auth.lockVault();
        });

        await tester.pumpWidget(
          MultiPadApp(
            authProvider: auth,
            vaultProvider: vault,
            settingsProvider: settings,
            showSplash: true,
          ),
        );
        await tester.pump();
        expect(find.byType(SplashScreen), findsOneWidget);

        // Complete the 1800ms SplashScreen + 400ms FadeTransition
        await tester.pump(const Duration(milliseconds: 1850));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        await tester.pump();

        expect(find.byType(SplashScreen), findsNothing);
        expect(find.byType(AuthScreen), findsOneWidget);
        expect(find.byType(HomeScreen), findsNothing);

        // Unlock with biometrics -> HomeScreen MUST mount reactively!
        final unlocked = await tester.runAsync(() => auth.unlockWithBiometrics());
        expect(unlocked, isTrue);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        expect(find.byType(HomeScreen), findsOneWidget);
        expect(find.byType(AuthScreen), findsNothing);

        // Lock vault -> AuthScreen MUST return reactively!
        auth.lockVault();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        expect(find.byType(AuthScreen), findsOneWidget);
        expect(find.byType(HomeScreen), findsNothing);

        // Re-pair with unlocked key -> HomeScreen MUST mount reactively!
        final paired = await tester.runAsync(
          () => auth.completePairingSetup(
            PairingPayload(
              supabaseUrl: '',
              supabaseAnonKey: '',
              email: 'p0gate@example.com',
              masterSalt: auth.currentSalt ?? 'legacy_salt',
              masterKeyBase64: base64Encode(fakeBio.keyToReturn!),
              offlineItems: const [],
              offlineAttachments: const [],
            ),
          ),
        );
        expect(paired, isTrue);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        expect(find.byType(HomeScreen), findsOneWidget);
        expect(find.byType(AuthScreen), findsNothing);

        await tester.pumpWidget(const SizedBox.shrink());
        auth.dispose();
        vault.dispose();
        settings.dispose();
      },
    );

    test('BiometricService distinguishes disabled, auth cancel, Keychain missing/corrupt, and success', () async {
      final bio = BiometricService();

      // 1. Disabled
      final disabledRes = await bio.retrieveBiometricMasterKeyDetailed();
      expect(disabledRes.status, BiometricRetrieveStatus.disabled);
      expect(bio.lastRetrieveStatus, BiometricRetrieveStatus.disabled);

      // 2. Enabled, auth succeeds, key missing from Keychain (post-update ACL reset)
      FlutterSecureStorage.setMockInitialValues({
        AppConstants.keyBiometricEnabled: 'true',
      });
      final missingRes = await bio.retrieveBiometricMasterKeyDetailed();
      expect(missingRes.status, BiometricRetrieveStatus.keyMissingOrUnreadable);
      expect(bio.lastRetrieveStatus, BiometricRetrieveStatus.keyMissingOrUnreadable);

      // 3. Enabled, auth succeeds, key corrupted
      FlutterSecureStorage.setMockInitialValues({
        AppConstants.keyBiometricEnabled: 'true',
        AppConstants.keyBiometricMasterKey: '%%%INVALID_BASE64%%%',
      });
      final corruptRes = await bio.retrieveBiometricMasterKeyDetailed();
      expect(corruptRes.status, BiometricRetrieveStatus.keyMissingOrUnreadable);

      // 4. Enabled, auth cancelled/rejected by OS
      messenger.setMockMethodCallHandler(localAuthChannel, (call) async {
        if (call.method == 'authenticate') return false;
        return true;
      });
      final cancelRes = await bio.retrieveBiometricMasterKeyDetailed();
      expect(cancelRes.status, BiometricRetrieveStatus.authFailedOrCancelled);

      // 5. Enabled, auth succeeds, valid key
      messenger.setMockMethodCallHandler(localAuthChannel, (call) async {
        if (call.method == 'authenticate') return true;
        return true;
      });
      final expectedKey = List<int>.generate(32, (i) => i + 7);
      await bio.enableBiometrics(expectedKey);
      final okRes = await bio.retrieveBiometricMasterKeyDetailed();
      expect(okRes.isSuccess, isTrue);
      expect(okRes.masterKey, equals(expectedKey));
    });

    test('AuthProvider shows actionable Keychain recovery message on keyMissingOrUnreadable even on silent auto-trigger', () async {
      final fakeBio = _ControlledBiometricService()
        ..keyToReturn = null
        ..statusToSimulate = BiometricRetrieveStatus.keyMissingOrUnreadable;

      final auth = AuthProvider(
        biometricService: fakeBio,
        securityLogService: _SilentSecurityLogService(),
      );
      auth.setBiometricsEnabledForTesting(true);

      final ok = await auth.unlockWithBiometrics(isSilentAutoTrigger: true);
      expect(ok, isFalse);
      expect(auth.errorMessage, isNotNull);
      expect(auth.errorMessage, contains('anahtara erişilemedi'));

      auth.dispose();
    });
  });

  group('P0-2: Fast Local State Load & AuthScreen Reactive Sync', () {
    testWidgets(
      'AuthScreen syncs cached email and Quick PIN mode when checkInitialState completes without overwriting user edits',
      (tester) async {
        SharedPreferences.setMockInitialValues({
          AppConstants.keyCachedEmail: 'returning@example.com',
          AppConstants.keyMasterSalt: 'test_salt_v1',
          AppConstants.keyQuickPinEnabled: true,
        });

        final fakeBio = _ControlledBiometricService()
          ..canCheck = false
          ..enabled = false;
        final auth = AuthProvider(
          biometricService: fakeBio,
          securityLogService: _SilentSecurityLogService(),
        );
        final settings = SettingsProvider();
        await tester.runAsync(() => settings.load());

        // Mount AuthScreen BEFORE checkInitialState completes
        await tester.pumpWidget(
          MultiProvider(
            providers: [
              ChangeNotifierProvider<AuthProvider>.value(value: auth),
              ChangeNotifierProvider<SettingsProvider>.value(value: settings),
              ChangeNotifierProvider<VaultProvider>(create: (_) => VaultProvider()),
            ],
            child: const MaterialApp(
              locale: Locale('en'),
              localizationsDelegates: [
                AppLocalizations.delegate,
                GlobalMaterialLocalizations.delegate,
                GlobalWidgetsLocalizations.delegate,
                GlobalCupertinoLocalizations.delegate,
              ],
              home: AuthScreen(),
            ),
          ),
        );
        await tester.pump();
        expect(auth.isInitialLocalStateLoaded, isFalse);

        // Complete local state load -> Quick PIN mode & email MUST sync reactively
        await tester.runAsync(() => auth.checkInitialState());
        await tester.pump();

        expect(auth.isInitialLocalStateLoaded, isTrue);
        expect(auth.isQuickPinEnabled, isTrue);
        expect(find.byIcon(Icons.dialpad), findsOneWidget);

        // Switch manually to Master Password mode -> cached email should be populated
        await tester.tap(find.text('Master Password'));
        await tester.pump();

        expect(find.text('returning@example.com'), findsOneWidget);

        // User edits email -> subsequent auth notifications must NOT overwrite it
        final emailField = find.byWidgetPredicate(
          (w) => w is TextField && w.keyboardType == TextInputType.emailAddress,
        );
        await tester.enterText(emailField, 'custom@example.com');
        await tester.pump();

        await tester.runAsync(() => auth.refreshSecurityState());
        await tester.pump();

        // Still on Master Password mode (not reverted to PIN) with user's email intact
        expect(find.byIcon(Icons.dialpad), findsNothing);
        expect(find.text('custom@example.com'), findsOneWidget);

        await tester.pumpWidget(const SizedBox.shrink());
        auth.dispose();
        settings.dispose();
      },
    );

    test('unlockWithBiometrics unlocks immediately when local vault exists and MFA is not due', () async {
      SharedPreferences.setMockInitialValues({
        AppConstants.keyCachedEmail: 'fast@example.com',
        AppConstants.keyMasterSalt: 'local_salt_fast',
      });
      final expectedKey = List<int>.generate(32, (i) => i ^ 0x5A);
      final fakeBio = _ControlledBiometricService()
        ..canCheck = true
        ..enabled = true
        ..keyToReturn = expectedKey;

      final auth = AuthProvider(
        biometricService: fakeBio,
        securityLogService: _SilentSecurityLogService(),
      );
      await auth.checkInitialState();
      expect(auth.canUseBiometricsNow, isTrue);

      final sw = Stopwatch()..start();
      final ok = await auth.unlockWithBiometrics();
      sw.stop();

      expect(ok, isTrue);
      expect(auth.isUnlocked, isTrue);
      expect(auth.masterKey, equals(expectedKey));
      expect(sw.elapsedMilliseconds, lessThan(2000));

      auth.dispose();
    });
  });

  group('P0-3: macOS Guarded One-Time Legacy Database Migration', () {
    test('fresh user never touches legacy ~/Documents path and marks migrated', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final targetPath = p.join(tempDir.path, 'support', 'multipad_vault.db');
      var legacyProviderCalled = false;

      final migrated = await DatabaseService.migrateLegacyMacOsDatabaseIfNeeded(
        targetDbPath: targetPath,
        prefsOverride: prefs,
        legacyDatabasesPathProvider: () async {
          legacyProviderCalled = true;
          return p.join(tempDir.path, 'legacy');
        },
      );

      expect(migrated, isFalse);
      expect(legacyProviderCalled, isFalse);
      expect(prefs.getBool(AppConstants.keyMacOsDbMigrated), isTrue);
    });

    test('already migrated user never touches legacy path', () async {
      SharedPreferences.setMockInitialValues({
        AppConstants.keyMasterSalt: 'existing_salt',
        AppConstants.keyMacOsDbMigrated: true,
      });
      final prefs = await SharedPreferences.getInstance();
      final targetPath = p.join(tempDir.path, 'support', 'multipad_vault.db');
      var legacyProviderCalled = false;

      final migrated = await DatabaseService.migrateLegacyMacOsDatabaseIfNeeded(
        targetDbPath: targetPath,
        prefsOverride: prefs,
        legacyDatabasesPathProvider: () async {
          legacyProviderCalled = true;
          return p.join(tempDir.path, 'legacy');
        },
      );

      expect(migrated, isFalse);
      expect(legacyProviderCalled, isFalse);
    });

    test('target already present never touches legacy path and marks migrated', () async {
      SharedPreferences.setMockInitialValues({
        AppConstants.keyMasterSalt: 'existing_salt',
      });
      final prefs = await SharedPreferences.getInstance();
      final targetFile = File(p.join(tempDir.path, 'support', 'multipad_vault.db'))
        ..createSync(recursive: true)
        ..writeAsStringSync('EXISTING_TARGET');
      var legacyProviderCalled = false;

      final migrated = await DatabaseService.migrateLegacyMacOsDatabaseIfNeeded(
        targetDbPath: targetFile.path,
        prefsOverride: prefs,
        legacyDatabasesPathProvider: () async {
          legacyProviderCalled = true;
          return p.join(tempDir.path, 'legacy');
        },
      );

      expect(migrated, isFalse);
      expect(legacyProviderCalled, isFalse);
      expect(prefs.getBool(AppConstants.keyMacOsDbMigrated), isTrue);
    });

    test('returning user migrates legacy DB + WAL + SHM once and leaves legacy intact', () async {
      SharedPreferences.setMockInitialValues({
        AppConstants.keyMasterSalt: 'returning_salt',
      });
      final prefs = await SharedPreferences.getInstance();
      final legacyDir = Directory(p.join(tempDir.path, 'legacy_docs'))
        ..createSync(recursive: true);
      final legacyDb = File(p.join(legacyDir.path, 'multipad_vault.db'))
        ..writeAsBytesSync([1, 2, 3, 4, 5]);
      final legacyWal = File('${legacyDb.path}-wal')..writeAsBytesSync([9, 8, 7]);
      final legacyShm = File('${legacyDb.path}-shm')..writeAsBytesSync([6, 5]);

      final targetPath = p.join(tempDir.path, 'support', 'multipad_vault.db');
      var legacyCalls = 0;

      final migrated = await DatabaseService.migrateLegacyMacOsDatabaseIfNeeded(
        targetDbPath: targetPath,
        prefsOverride: prefs,
        legacyDatabasesPathProvider: () async {
          legacyCalls++;
          return legacyDir.path;
        },
      );

      expect(migrated, isTrue);
      expect(legacyCalls, 1);
      expect(File(targetPath).readAsBytesSync(), [1, 2, 3, 4, 5]);
      expect(File('$targetPath-wal').readAsBytesSync(), [9, 8, 7]);
      expect(File('$targetPath-shm').readAsBytesSync(), [6, 5]);
      // Legacy files preserved (copy, not destructive move)
      expect(legacyDb.existsSync(), isTrue);
      expect(legacyWal.existsSync(), isTrue);
      expect(legacyShm.existsSync(), isTrue);
      expect(prefs.getBool(AppConstants.keyMacOsDbMigrated), isTrue);

      // Second call must NOT touch legacy dir again
      final secondRun = await DatabaseService.migrateLegacyMacOsDatabaseIfNeeded(
        targetDbPath: targetPath,
        prefsOverride: prefs,
        legacyDatabasesPathProvider: () async {
          legacyCalls++;
          return legacyDir.path;
        },
      );
      expect(secondRun, isFalse);
      expect(legacyCalls, 1);
    });

    test('permission error during legacy migration is caught gracefully and marks migrated', () async {
      SharedPreferences.setMockInitialValues({
        AppConstants.keyMasterSalt: 'returning_salt',
      });
      final prefs = await SharedPreferences.getInstance();
      final targetPath = p.join(tempDir.path, 'support', 'multipad_vault.db');

      final migrated = await DatabaseService.migrateLegacyMacOsDatabaseIfNeeded(
        targetDbPath: targetPath,
        prefsOverride: prefs,
        legacyDatabasesPathProvider: () async {
          throw const FileSystemException('Operation not permitted');
        },
      );

      expect(migrated, isFalse);
      expect(prefs.getBool(AppConstants.keyMacOsDbMigrated), isTrue);
      expect(File('$targetPath.migrating').existsSync(), isFalse);
    });
  });

  group('P0-4 & P0-5: FilePicker Entitlements Bypass, Window Visibility & macOS Dock Hide', () {
    test('main.dart invokes FilePicker.skipEntitlementsChecks on macOS and returns-user splash gate', () {
      final mainSrc = File('lib/main.dart').readAsStringSync();
      expect(mainSrc, contains('FilePicker.skipEntitlementsChecks()'));
      expect(mainSrc, contains('AppConstants.keyMasterSalt'));
      expect(mainSrc, contains('showSplash: !isReturningUser'));
    });

    test('NativeBridgeService dispatches onWindowVisibilityChanged and setFlagSecure supports macOS', () async {
      final singleEvents = <bool>[];
      final listenerEvents = <bool>[];
      final outboundCalls = <String>[];

      messenger.setMockMethodCallHandler(nativeChannel, (call) async {
        outboundCalls.add(call.method);
        return true;
      });

      void listener(bool visible) => listenerEvents.add(visible);
      NativeBridgeService.addWindowVisibilityListener(listener);
      NativeBridgeService.addWindowVisibilityListener(listener); // deduped

      await NativeBridgeService.initialize(
        onWindowVisibilityChanged: singleEvents.add,
      );
      // Partial re-init preserves existing callback
      await NativeBridgeService.initialize();

      const codec = StandardMethodCodec();
      await messenger.handlePlatformMessage(
        nativeChannel.name,
        codec.encodeMethodCall(
          const MethodCall('onWindowVisibilityChanged', {'isVisible': false}),
        ),
        (_) {},
      );
      await messenger.handlePlatformMessage(
        nativeChannel.name,
        codec.encodeMethodCall(
          const MethodCall('onWindowVisibilityChanged', true),
        ),
        (_) {},
      );

      expect(singleEvents, [false, true]);
      expect(listenerEvents, [false, true]);

      NativeBridgeService.removeWindowVisibilityListener(listener);
      await messenger.handlePlatformMessage(
        nativeChannel.name,
        codec.encodeMethodCall(
          const MethodCall('onWindowVisibilityChanged', {'isVisible': false}),
        ),
        (_) {},
      );
      expect(listenerEvents, [false, true]);

      await NativeBridgeService.setFlagSecure(true);
      if (Platform.isAndroid || Platform.isMacOS) {
        expect(outboundCalls, contains('setFlagSecure'));
      }
    });

    testWidgets(
      'VaultLifecycleShell pauses TOTP ticker and honors lockOnBackground on onWindowVisibilityChanged',
      (tester) async {
      final fakeBio = _ControlledBiometricService()
        ..keyToReturn = List<int>.generate(32, (i) => i);
      final auth = AuthProvider(
        biometricService: fakeBio,
        securityLogService: _SilentSecurityLogService(),
      );
      final settings = SettingsProvider();
      await tester.runAsync(() async {
        await settings.load();
        await settings.setAutoLockMinutes(0);
        await settings.setLockOnBackground(true);
        await auth.unlockWithBiometrics();
      });
      expect(auth.isUnlocked, isTrue);

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<AuthProvider>.value(value: auth),
            ChangeNotifierProvider<SettingsProvider>.value(value: settings),
          ],
          child: const MaterialApp(
            home: VaultLifecycleShell(
              child: Scaffold(body: Text('Visible Shell')),
            ),
          ),
        ),
      );
      await tester.pump();

      final sub = TotpTickerService.instance.tickStream.listen((_) {});
      expect(TotpTickerService.instance.isRunning, isTrue);

      const codec = StandardMethodCodec();
      await messenger.handlePlatformMessage(
        nativeChannel.name,
        codec.encodeMethodCall(
          const MethodCall('onWindowVisibilityChanged', {'isVisible': false}),
        ),
        (_) {},
      );
      await tester.pump();

      expect(TotpTickerService.instance.isPaused, isTrue);
      expect(auth.isUnlocked, isFalse);

      await messenger.handlePlatformMessage(
        nativeChannel.name,
        codec.encodeMethodCall(
          const MethodCall('onWindowVisibilityChanged', {'isVisible': true}),
        ),
        (_) {},
      );
      await tester.pump();
      expect(TotpTickerService.instance.isPaused, isFalse);

      await tester.runAsync(() async {
        await sub.cancel();
      });
      TotpTickerService.instance.pause();
      await tester.pumpWidget(const SizedBox.shrink());
      auth.dispose();
      settings.dispose();
    }, timeout: const Timeout(Duration(seconds: 15)));

    testWidgets(
      'VaultLifecycleShell keeps vault unlocked on onWindowVisibilityChanged(false) when lockOnBackground is false',
      (tester) async {
      final fakeBio = _ControlledBiometricService()
        ..keyToReturn = List<int>.generate(32, (i) => i);
      final auth = AuthProvider(
        biometricService: fakeBio,
        securityLogService: _SilentSecurityLogService(),
      );
      final settings = SettingsProvider();
      await tester.runAsync(() async {
        await settings.load();
        await settings.setAutoLockMinutes(0);
        await settings.setLockOnBackground(false);
        await auth.unlockWithBiometrics();
      });
      expect(auth.isUnlocked, isTrue);

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<AuthProvider>.value(value: auth),
            ChangeNotifierProvider<SettingsProvider>.value(value: settings),
          ],
          child: const MaterialApp(
            home: VaultLifecycleShell(
              child: Scaffold(body: Text('Background Running Shell')),
            ),
          ),
        ),
      );
      await tester.pump();

      const codec = StandardMethodCodec();
      await messenger.handlePlatformMessage(
        nativeChannel.name,
        codec.encodeMethodCall(
          const MethodCall('onWindowVisibilityChanged', {'isVisible': false}),
        ),
        (_) {},
      );
      await tester.pump();

      expect(TotpTickerService.instance.isPaused, isTrue);
      expect(auth.isUnlocked, isTrue);

      await tester.pumpWidget(const SizedBox.shrink());
      auth.dispose();
      settings.dispose();
    }, timeout: const Timeout(Duration(seconds: 15)));

    test('macOS AppDelegate & Windows FlutterWindow implement Dock hide and onWindowVisibilityChanged', () {
      final appDelegate = File('macos/Runner/AppDelegate.swift').readAsStringSync();
      expect(appDelegate, contains('NSApp.setActivationPolicy(.accessory)'));
      expect(appDelegate, contains('NSApp.setActivationPolicy(.regular)'));
      expect(appDelegate, contains('"onWindowVisibilityChanged"'));

      final flutterWin = File('windows/runner/flutter_window.cpp').readAsStringSync();
      expect(flutterWin, contains('"onWindowVisibilityChanged"'));
      expect(flutterWin, contains('NotifyWindowVisibilityChanged(false)'));
      expect(flutterWin, contains('NotifyWindowVisibilityChanged(true)'));
    });
  });

  group('P0-6: macOS Auto-Updater TCC EPERM Fallthrough & Diagnostics', () {
    test('installMacOsInPlace falls through cleanly when unprivileged mv fails with EPERM on writable dir', () async {
      if (!Platform.isMacOS) return;

      final simRoot = Directory(p.join(tempDir.path, 'sim_eperm'))..createSync();
      final writableApps = Directory(p.join(simRoot.path, 'Applications'))..createSync();
      final targetApp = Directory(p.join(writableApps.path, 'MultiPad.app'))..createSync();
      final targetPlist = File(p.join(targetApp.path, 'Contents', 'Info.plist'))
        ..createSync(recursive: true)
        ..writeAsStringSync('OLD_V15');
      final fakeHome = Directory(p.join(simRoot.path, 'home'))..createSync();
      final simTmp = Directory(p.join(simRoot.path, 'tmp'))..createSync();
      final dmgPayload = Directory(p.join(simRoot.path, 'payload', 'MultiPad.app'))
        ..createSync(recursive: true);
      File(p.join(dmgPayload.path, 'Contents', 'Info.plist'))
        ..createSync(recursive: true)
        ..writeAsStringSync('NEW_V16');
      final dmgFile = File(p.join(simRoot.path, 'MultiPad-macOS.dmg'))
        ..writeAsStringSync('fake-dmg');

      final shimBin = Directory(p.join(simRoot.path, 'bin'))..createSync();
      Future<void> writeShim(String name, String body) async {
        final f = File(p.join(shimBin.path, name))..writeAsStringSync('#!/bin/bash\n$body\n');
        await Process.run('chmod', ['+x', f.path]);
      }

      await writeShim('hdiutil', '''
if [ "\$1" = "attach" ]; then
  MOUNT_PT=""
  for arg in "\$@"; do
    if [ "\$prev" = "-mountpoint" ]; then MOUNT_PT="\$arg"; fi
    prev="\$arg"
  done
  cp -R "${dmgPayload.path}" "\$MOUNT_PT/MultiPad.app"
fi
exit 0
''');
      await writeShim('open', 'echo "open \$*" >> "${simRoot.path}/open.log"; exit 0');
      await writeShim('ditto', '''
rm -rf "\$2"
mkdir -p "\$(dirname "\$2")"
cp -R "\$1" "\$2"
''');
      // Simulate macOS App Management TCC EPERM when unprivileged `mv` touches targetApp
      await writeShim('mv', '''
if [ "\${ELEVATED_CONTEXT:-0}" != "1" ] && [ "\$1" = "${targetApp.path}" ]; then
  echo "mv: rename \$1: Operation not permitted" >&2
  exit 1
fi
exec /bin/mv "\$@"
''');
      await writeShim('osascript', '''
ELEVATED_CONTEXT=1 sed 's/ with administrator privileges//' | ELEVATED_CONTEXT=1 /usr/bin/osascript "\$@"
rc=\$?
echo "osascript_rc=\$rc" >> "${simRoot.path}/osascript.log"
exit \$rc
''');

      final launched = <(String, List<String>)>[];
      await UpdateService.installMacOsInPlace(
        dmgFile.path,
        targetAppPath: targetApp.path,
        processPid: 0,
        exitOnComplete: false,
        tempDirProvider: () async => tempDir,
        detachedStarter: (exe, args) async => launched.add((exe, args)),
      );

      final scriptPath = launched.single.$2.first;
      final scriptContent = File(scriptPath).readAsStringSync();
      expect(scriptContent, contains('WAIT_TICKS'));
      expect(scriptContent, contains('Library/Logs/MultiPad'));
      expect(scriptContent, contains(r'open -n "$TARGET"'));
      expect(scriptContent, isNot(contains(r'xattr -cr "$STAGE_DIR"')));
      expect(scriptContent, isNot(contains(r'xattr -cr "$STAGE_APP"')));

      final env = {
        ...Platform.environment,
        'PATH': '${shimBin.path}:${Platform.environment['PATH']}',
        'HOME': fakeHome.path,
        'TMPDIR': simTmp.path,
      };
      final res = await Process.run('/bin/bash', [scriptPath], environment: env);
      expect(res.exitCode, 0, reason: '${res.stderr}');
      expect(File(p.join(simRoot.path, 'osascript.log')).readAsStringSync().trim(), 'osascript_rc=0');
      expect(targetPlist.readAsStringSync(), 'NEW_V16');
      expect(File(p.join(simRoot.path, 'open.log')).readAsStringSync(), contains('-n ${targetApp.path}'));
      expect(File(p.join(fakeHome.path, 'Library', 'Logs', 'MultiPad', 'updater.log')).existsSync(), isTrue);
      expect(simTmp.listSync(), isEmpty);
      expect(
        writableApps.listSync().where((e) => e.path.contains('.MultiPad_')),
        isEmpty,
      );
    });
  });

  group('P0-7: macOS Inside-Out Signing, Notarization & Duplicate App Prevention', () {
    test('build-and-release.yml uses inside-out signing with Release.entitlements and notarization', () {
      final workflow = File('.github/workflows/build-and-release.yml').readAsStringSync();
      expect(workflow, isNot(contains('codesign --force --deep')));
      expect(workflow, contains('macos/Runner/Release.entitlements'));
      expect(workflow, contains('--entitlements "\$ENTITLEMENTS"'));
      expect(workflow, contains('MACOS_CERT_P12_BASE64'));
      expect(workflow, contains('MACOS_CERT_PASSWORD'));
      expect(workflow, contains('APPLE_ID'));
      expect(workflow, contains('APPLE_TEAM_ID'));
      expect(workflow, contains('APPLE_APP_SPECIFIC_PASSWORD'));
      expect(workflow, contains('xcrun notarytool submit'));
      expect(workflow, contains('xcrun stapler staple'));
      expect(workflow, contains('com.apple.security.files.user-selected.read-write'));
    });

    test('LaunchServices cleanup helper and Xcode metadata_never_index guard exist', () async {
      final script = File('tool/clean_macos_launchservices.sh');
      expect(script.existsSync(), isTrue);
      final scriptBody = script.readAsStringSync();
      expect(scriptBody, contains('.metadata_never_index'));
      expect(scriptBody, contains('lsregister'));
      if (Platform.isMacOS || Platform.isLinux) {
        final check = await Process.run('/bin/bash', ['-n', script.path]);
        expect(check.exitCode, 0, reason: '${check.stderr}');
      }

      final pbxproj = File('macos/Runner.xcodeproj/project.pbxproj').readAsStringSync();
      expect(pbxproj, contains('.metadata_never_index'));
    });
  });

  group('Adversarial Hardening Regression Tests (Defects 1-9)', () {
    test('Defect 1: Concurrent SupabaseService.initialize calls coalesce onto a single SDK init', () async {
      SharedPreferences.setMockInitialValues({
        AppConstants.keySupabaseUrl: 'https://example.supabase.co',
        AppConstants.keySupabaseAnonKey: 'anon-key-123',
      });
      var sdkInitCalls = 0;
      final gate = Completer<void>();
      SupabaseService.debugSdkInitializer = (url, key) async {
        sdkInitCalls++;
        await gate.future;
      };

      final f1 = SupabaseService.initialize();
      final f2 = SupabaseService.initialize();
      await Future<void>.delayed(const Duration(milliseconds: 15));
      expect(sdkInitCalls, 1);

      gate.complete();
      final results = await Future.wait([f1, f2]);
      expect(results, [true, true]);
      expect(sdkInitCalls, 1);
      expect(SupabaseService.isInitialized, isTrue);
    });

    testWidgets(
      'Defect 2: MultiPadApp with real ChangeNotifierProxyProvider2 unlocks, reacts to Settings/Auth updates, and locks without build-phase exceptions',
      (tester) async {
        final fakeBio = _ControlledBiometricService()
          ..canCheck = true
          ..enabled = false;
        final auth = AuthProvider(
          biometricService: fakeBio,
          securityLogService: _SilentSecurityLogService(),
          navigatorKey: rootNavigatorKey,
        );
        final settings = SettingsProvider();

        await tester.runAsync(() async {
          await settings.load();
          await auth.register(
            email: 'proxy@example.com',
            masterPassword: 'MasterPassword#2026',
            useArgon2id: false,
          );
          fakeBio.keyToReturn = List<int>.from(auth.masterKey!);
          auth.lockVault();
        });

        // Do NOT pass vaultProvider -> exercises real ChangeNotifierProxyProvider2!
        await tester.pumpWidget(
          MultiPadApp(
            authProvider: auth,
            settingsProvider: settings,
            showSplash: false,
          ),
        );
        await tester.pump();
        expect(find.byType(AuthScreen), findsOneWidget);

        // Unlock -> HomeScreen mounts and watches VaultProvider
        final unlocked = await tester.runAsync(() => auth.unlockWithBiometrics());
        expect(unlocked, isTrue);
        await tester.pump();
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
        await tester.pump();
        expect(find.byType(HomeScreen), findsOneWidget);

        // Trigger ProxyProvider update via SettingsProvider while HomeScreen watches VaultProvider
        await tester.runAsync(() => settings.setFontScale(1.1));
        await tester.pump();
        expect(tester.takeException(), isNull);

        // Lock via AuthProvider -> ProxyProvider wipes synchronously & defers notify cleanly
        auth.lockVault();
        await tester.pump();
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(find.byType(AuthScreen), findsOneWidget);

        await tester.pumpWidget(const SizedBox.shrink());
        auth.dispose();
        settings.dispose();
      },
    );

    test('Defect 3: login() awaits in-flight background Supabase initialization before fetching cloud salt', () async {
      SharedPreferences.setMockInitialValues({
        AppConstants.keySupabaseUrl: 'https://cloud.supabase.co',
        AppConstants.keySupabaseAnonKey: 'anon-cloud-key',
      });
      final initGate = Completer<void>();
      SupabaseService.debugSdkInitializer = (url, key) async {
        await initGate.future;
      };

      final fakeSupa = _TrackingSupabaseService();
      final auth = AuthProvider(
        biometricService: _ControlledBiometricService()
          ..canCheck = false
          ..enabled = false,
        supabaseService: fakeSupa,
        securityLogService: _SilentSecurityLogService(),
      );

      // Start startup local state + background cloud init
      await auth.checkInitialState();
      expect(auth.isInitialLocalStateLoaded, isTrue);
      expect(SupabaseService.isInitialized, isFalse);

      // Immediately call login() on new device (no local salt) while cloud init is still running
      final loginFuture = auth.login(
        email: 'newdevice@example.com',
        masterPassword: 'MasterPassword#2026',
      );
      await Future<void>.delayed(const Duration(milliseconds: 15));
      expect(fakeSupa.fetchSaltCalls, 0);

      // Complete cloud init -> login proceeds to query Supabase for remote salt
      fakeSupa.saltToReturn = auth.cryptoService.generateSalt(useArgon2id: false);
      initGate.complete();
      final ok = await loginFuture;

      expect(SupabaseService.isInitialized, isTrue);
      expect(fakeSupa.fetchSaltCalls, 1);
      expect(fakeSupa.signInCalls, 1);
      expect(ok, isTrue);
      expect(auth.isUnlocked, isTrue);

      auth.dispose();
    });

    test('Defect 4a: unlockWithBiometrics deduplicates concurrent in-flight biometric prompts', () async {
      final gate = Completer<void>();
      final fakeBio = _ControlledBiometricService()
        ..canCheck = true
        ..enabled = true
        ..keyToReturn = List<int>.generate(32, (i) => i + 1)
        ..retrieveGate = gate;

      final auth = AuthProvider(
        biometricService: fakeBio,
        securityLogService: _SilentSecurityLogService(),
      );
      auth.setBiometricsEnabledForTesting(true);

      final first = auth.unlockWithBiometrics(isSilentAutoTrigger: true);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      // Second overlapping tap while first prompt is still open must return false without invoking local_auth again
      final second = await auth.unlockWithBiometrics();
      expect(second, isFalse);
      expect(fakeBio.calls, 1);
      expect(auth.errorMessage, isNull);

      gate.complete();
      expect(await first, isTrue);
      expect(fakeBio.calls, 1);
      expect(auth.isUnlocked, isTrue);

      auth.dispose();
    });

    test('Defect 4b: Stale background biometric reconnect aborts after lock + duress unlock', () async {
      final fakeSupa = _TrackingSupabaseService();
      final fakeBio = _ControlledBiometricService()
        ..canCheck = true
        ..enabled = true
        ..keyToReturn = List<int>.generate(32, (i) => i + 3);
      final auth = AuthProvider(
        biometricService: fakeBio,
        supabaseService: fakeSupa,
        securityLogService: _SilentSecurityLogService(),
      );
      SharedPreferences.setMockInitialValues({
        AppConstants.keySupabaseUrl: 'https://cloud.supabase.co',
        AppConstants.keySupabaseAnonKey: 'anon-cloud-key',
        AppConstants.keyCachedEmail: 'real@example.com',
        AppConstants.keyMasterSalt: auth.cryptoService.generateSalt(useArgon2id: false),
      });
      final initGate = Completer<void>();
      SupabaseService.debugSdkInitializer = (url, key) async {
        await initGate.future;
      };
      await auth.checkInitialState();

      // Biometric unlock immediately succeeds and starts background reconnect awaiting initGate
      expect(await auth.unlockWithBiometrics(), isTrue);
      expect(auth.isUnlocked, isTrue);

      // Configure duress password, lock, and unlock into duress mode BEFORE background init finishes
      expect(await auth.configureDuressPassword('DuressPass#1'), isTrue);
      auth.lockVault();
      expect(
        await auth.login(
          email: 'real@example.com',
          masterPassword: 'DuressPass#1',
        ),
        isTrue,
      );
      expect(auth.isDuressMode, isTrue);

      // Now complete background Supabase init -> stale biometric reconnect MUST abort without signing in real user!
      initGate.complete();
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(fakeSupa.signInCalls, 0);
      expect(auth.isDuressMode, isTrue);

      auth.dispose();
    });

    testWidgets(
      'Defect 5: AuthScreen suppresses auto-biometrics while hidden in tray and triggers once window becomes visible',
      (tester) async {
        if (!(Platform.isAndroid || Platform.isIOS || Platform.isMacOS)) return;

        SharedPreferences.setMockInitialValues({
          AppConstants.keyCachedEmail: 'hidden@example.com',
          AppConstants.keyMasterSalt: 'hidden_salt',
        });
        final fakeBio = _ControlledBiometricService()
          ..canCheck = true
          ..enabled = true
          ..keyToReturn = List<int>.generate(32, (i) => i + 5);

        final auth = AuthProvider(
          biometricService: fakeBio,
          securityLogService: _SilentSecurityLogService(),
        );
        final settings = SettingsProvider();
        await tester.runAsync(() async {
          await settings.load();
          await auth.checkInitialState();
          await NativeBridgeService.initialize();
        });

        // Simulate window hidden in macOS menu bar BEFORE AuthScreen mounts
        const codec = StandardMethodCodec();
        await messenger.handlePlatformMessage(
          nativeChannel.name,
          codec.encodeMethodCall(
            const MethodCall('onWindowVisibilityChanged', {'isVisible': false}),
          ),
          (_) {},
        );
        expect(NativeBridgeService.isWindowVisible, isFalse);

        await tester.pumpWidget(
          MultiProvider(
            providers: [
              ChangeNotifierProvider<AuthProvider>.value(value: auth),
              ChangeNotifierProvider<SettingsProvider>.value(value: settings),
              ChangeNotifierProvider<VaultProvider>(create: (_) => VaultProvider()),
            ],
            child: const MaterialApp(
              locale: Locale('en'),
              localizationsDelegates: [
                AppLocalizations.delegate,
                GlobalMaterialLocalizations.delegate,
                GlobalWidgetsLocalizations.delegate,
                GlobalCupertinoLocalizations.delegate,
              ],
              home: AuthScreen(),
            ),
          ),
        );
        await tester.pump();
        await tester.pump();

        // Must NOT fire phantom Touch ID while hidden!
        expect(fakeBio.calls, 0);
        expect(auth.isUnlocked, isFalse);

        // User reopens window from menu bar -> biometrics now auto-trigger once!
        await messenger.handlePlatformMessage(
          nativeChannel.name,
          codec.encodeMethodCall(
            const MethodCall('onWindowVisibilityChanged', {'isVisible': true}),
          ),
          (_) {},
        );
        await tester.pump();
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump();

        expect(fakeBio.calls, 1);
        expect(auth.isUnlocked, isTrue);

        await tester.pumpWidget(const SizedBox.shrink());
        auth.dispose();
        settings.dispose();
      },
    );

    test('Defect 6: macOS AppDelegate handles fullscreen hide, deferred focus restore & unstranded tray disable', () {
      final appDelegate = File('macos/Runner/AppDelegate.swift').readAsStringSync();
      expect(appDelegate, contains('pendingHideAfterExitFullScreen'));
      expect(appDelegate, contains('hideMainWindowToTray'));
      expect(appDelegate, contains('if wasAccessory'));
      expect(appDelegate, contains('self.showMainWindow()'));

      final flutterWin = File('windows/runner/flutter_window.cpp').readAsStringSync();
      expect(flutterWin, contains('IsWindowVisible(hwnd)'));
    });

    test('Defect 7: macOS updater degrades unwritable LOG_FILE to /dev/null and skips HOME/Applications self-overwrite', () async {
      if (!Platform.isMacOS) return;

      final simRoot = Directory(p.join(tempDir.path, 'sim_d7'))..createSync();
      final simTmp = Directory(p.join(simRoot.path, 'tmp'))..createSync();
      final fakeHome = Directory(p.join(simRoot.path, 'home'))..createSync();
      final userApps = Directory(p.join(fakeHome.path, 'Applications'))..createSync();
      final targetApp = Directory(p.join(userApps.path, 'MultiPad.app'))..createSync();
      final targetPlist = File(p.join(targetApp.path, 'Contents', 'Info.plist'))
        ..createSync(recursive: true)
        ..writeAsStringSync('OLD_V15_USER_APPS');
      final dmgPayload = Directory(p.join(simRoot.path, 'payload', 'MultiPad.app'))
        ..createSync(recursive: true);
      File(p.join(dmgPayload.path, 'Contents', 'Info.plist'))
        ..createSync(recursive: true)
        ..writeAsStringSync('NEW_V16_USER_APPS');
      final dmgFile = File(p.join(simRoot.path, 'MultiPad-macOS.dmg'))
        ..writeAsStringSync('fake-dmg');

      final shimBin = Directory(p.join(simRoot.path, 'bin'))..createSync();
      Future<void> writeShim(String name, String body) async {
        final f = File(p.join(shimBin.path, name))..writeAsStringSync('#!/bin/bash\n$body\n');
        await Process.run('chmod', ['+x', f.path]);
      }

      await writeShim('hdiutil', '''
if [ "\$1" = "attach" ]; then
  MOUNT_PT=""
  for arg in "\$@"; do
    if [ "\$prev" = "-mountpoint" ]; then MOUNT_PT="\$arg"; fi
    prev="\$arg"
  done
  cp -R "${dmgPayload.path}" "\$MOUNT_PT/MultiPad.app"
fi
exit 0
''');
      await writeShim('open', 'echo "open \$*" >> "${simRoot.path}/open.log"; exit 0');
      await writeShim('ditto', '''
rm -rf "\$2"
mkdir -p "\$(dirname "\$2")"
cp -R "\$1" "\$2"
''');
      // 1) Test unwritable HOME -> LOG_FILE falls back to /dev/null and unprivileged install STILL succeeds!
      final launched1 = <(String, List<String>)>[];
      await UpdateService.installMacOsInPlace(
        dmgFile.path,
        targetAppPath: targetApp.path,
        processPid: 0,
        exitOnComplete: false,
        tempDirProvider: () async => tempDir,
        detachedStarter: (exe, args) async => launched1.add((exe, args)),
      );
      final scriptPath = launched1.single.$2.first;
      final resUnwritableHome = await Process.run(
        '/bin/bash',
        [scriptPath],
        environment: {
          ...Platform.environment,
          'PATH': '${shimBin.path}:${Platform.environment['PATH']}',
          'HOME': '/dev/null/unwritable_home',
          'TMPDIR': simTmp.path,
        },
      );
      expect(resUnwritableHome.exitCode, 0, reason: '${resUnwritableHome.stderr}');
      expect(targetPlist.readAsStringSync(), 'NEW_V16_USER_APPS');
      expect(simTmp.listSync(), isEmpty);

      // 2) Reset target to OLD_V15, simulate EPERM on mv + user cancelling osascript ->
      //    must NOT rm -rf targetApp via HOME/Applications fallback, must preserve OLD_V15 and open DMG!
      targetPlist.writeAsStringSync('OLD_V15_USER_APPS');
      await writeShim('mv', '''
if [ "\$1" = "${targetApp.path}" ]; then
  echo "mv: Operation not permitted" >&2
  exit 1
fi
exec /bin/mv "\$@"
''');
      await writeShim('osascript', 'exit 1');

      final resCancelled = await Process.run(
        '/bin/bash',
        [scriptPath],
        environment: {
          ...Platform.environment,
          'PATH': '${shimBin.path}:${Platform.environment['PATH']}',
          'HOME': fakeHome.path,
          'TMPDIR': simTmp.path,
        },
      );
      expect(resCancelled.exitCode, 1);
      expect(targetPlist.readAsStringSync(), 'OLD_V15_USER_APPS');
      expect(File(p.join(simRoot.path, 'open.log')).readAsStringSync(), contains(dmgFile.path));
    });

    test('Defect 8: build-and-release.yml hardens notarization status checks, app+DMG stapling, ditto, and SIGPIPE safety', () {
      final workflow = File('.github/workflows/build-and-release.yml').readAsStringSync();
      expect(workflow, contains('notarize_and_check()'));
      expect(workflow, contains('--output-format json'));
      expect(workflow, contains('xcrun notarytool log'));
      expect(workflow, contains('xcrun stapler staple "\$APP_PATH"'));
      expect(workflow, contains('xcrun stapler staple MultiPad-macOS.dmg'));
      expect(workflow, contains('ditto "\$APP_PATH" "dmg_staging/MultiPad.app"'));
      expect(workflow, contains("tr -d '[:space:]'"));
      expect(workflow, isNot(contains('grep "Developer ID Application" | head -n 1')));
    });

    test('Defect 9: Atomic macOS DB migration cleans staged sidecar files and never leaves orphaned WAL/SHM', () async {
      SharedPreferences.setMockInitialValues({
        AppConstants.keyMasterSalt: 'returning_salt',
      });
      final prefs = await SharedPreferences.getInstance();
      final legacyDir = Directory(p.join(tempDir.path, 'legacy_atomic'))
        ..createSync(recursive: true);
      final legacyDb = File(p.join(legacyDir.path, 'multipad_vault.db'))
        ..writeAsBytesSync([10, 20, 30]);
      // Create valid -wal (copies cleanly to .migrating) and unreadable -shm to force failure mid-migration
      File('${legacyDb.path}-wal').writeAsBytesSync([1, 2, 3]);
      final legacyShm = File('${legacyDb.path}-shm')..writeAsBytesSync([4, 5]);

      final targetDir = Directory(p.join(tempDir.path, 'support_atomic'))
        ..createSync(recursive: true);
      final targetPath = p.join(targetDir.path, 'multipad_vault.db');

      if (Platform.isMacOS || Platform.isLinux) {
        await Process.run('chmod', ['000', legacyShm.path]);
      }
      try {
        final migrated = await DatabaseService.migrateLegacyMacOsDatabaseIfNeeded(
          targetDbPath: targetPath,
          prefsOverride: prefs,
          legacyDatabasesPathProvider: () async => legacyDir.path,
        );

        if (Platform.isMacOS || Platform.isLinux) {
          expect(migrated, isFalse);
          expect(File(targetPath).existsSync(), isFalse);
        }
        expect(File('$targetPath.migrating').existsSync(), isFalse);
        expect(File('$targetPath-wal').existsSync(), isFalse);
        expect(File('$targetPath-wal.migrating').existsSync(), isFalse);
        expect(File('$targetPath-shm').existsSync(), isFalse);
        expect(File('$targetPath-shm.migrating').existsSync(), isFalse);
      } finally {
        if (Platform.isMacOS || Platform.isLinux) {
          await Process.run('chmod', ['644', legacyShm.path]);
        }
      }
    });
  });
}
