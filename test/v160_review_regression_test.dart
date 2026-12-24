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
import 'package:multipad/models/vault_item.dart';
import 'package:multipad/providers/auth_provider.dart';
import 'package:multipad/providers/settings_provider.dart';
import 'package:multipad/providers/vault_provider.dart';
import 'package:multipad/screens/secret_editor_screen.dart';
import 'package:multipad/screens/settings_screen.dart';
import 'package:multipad/services/biometric_service.dart';
import 'package:multipad/services/brand_icon_service.dart';
import 'package:multipad/services/security_log_service.dart';
import 'package:multipad/services/supabase_service.dart';
import 'package:multipad/services/update_service.dart';
import 'package:multipad/widgets/update_dialog.dart';
import 'package:multipad/widgets/vault_item_icon.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class _RecordingSecureStorage extends FlutterSecureStorage {
  final Map<String, String> store = {};
  final List<String> ops = [];
  bool throwOnRead = false;
  bool throwOnWrite = false;
  bool throwOnDelete = false;

  _RecordingSecureStorage();

  @override
  Future<String?> read({
    required String key,
    IOSOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    MacOsOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    ops.add('read:$key');
    if (throwOnRead) {
      throw PlatformException(
        code: 'errSecAuthFailed',
        message: 'OSStatus -25293 stale ad-hoc Keychain ACL',
      );
    }
    return store[key];
  }

  @override
  Future<void> write({
    required String key,
    required String? value,
    IOSOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    MacOsOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    ops.add('write:$key');
    if (throwOnWrite) {
      throw PlatformException(
        code: 'errSecAuthFailed',
        message: 'OSStatus -25293 Keychain write denied',
      );
    }
    if (value == null) {
      store.remove(key);
    } else {
      store[key] = value;
    }
  }

  @override
  Future<void> delete({
    required String key,
    IOSOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    MacOsOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    ops.add('delete:$key');
    if (throwOnDelete) {
      throw PlatformException(
        code: 'errSecAuthFailed',
        message: 'OSStatus -25293 Keychain delete denied',
      );
    }
    store.remove(key);
  }
}

class _StubBiometricService extends BiometricService {
  bool canCheck = true;
  bool enabled = true;
  bool authResult = true;
  List<int>? retrievedKey;
  bool throwOnEnable = false;

  _StubBiometricService({super.secureStorage});

  @override
  Future<bool> canCheckBiometrics() async => canCheck;

  @override
  Future<bool> isBiometricUnlockEnabled() async => enabled;

  @override
  Future<bool> authenticate({
    String reason = 'MultiPad kasanızı açmak için onaylayın',
  }) async =>
      authResult;

  @override
  Future<List<int>?> retrieveBiometricMasterKey() async => retrievedKey;

  @override
  Future<void> enableBiometrics(List<int> masterKey) async {
    if (throwOnEnable) {
      throw PlatformException(
        code: 'errSecAuthFailed',
        message: 'OSStatus -25293',
      );
    }
    await super.enableBiometrics(masterKey);
  }
}

class _OrderedRevocationSupabaseService extends SupabaseService {
  final List<String> callOrder = [];
  bool activeSession = true;
  bool revoked = false;
  List<Map<String, dynamic>> rows = [];

  @override
  bool get hasActiveSession => activeSession;

  @override
  Future<bool> isDeviceRevoked(String deviceId) async {
    callOrder.add('isDeviceRevoked:$deviceId');
    return revoked;
  }

  @override
  Future<bool> registerCurrentDevice({
    required String deviceId,
    required String deviceName,
    required String platform,
    required String appVersion,
  }) async {
    callOrder.add('registerCurrentDevice:$deviceId');
    return true;
  }

  @override
  Future<List<Map<String, dynamic>>?> fetchConnectedDevices() async {
    callOrder.add('fetchConnectedDevices');
    return rows;
  }

  @override
  Future<void> signOut({SignOutScope scope = SignOutScope.local}) async {
    callOrder.add('signOut');
  }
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

Widget _localizedApp(
  Widget child, {
  AuthProvider? auth,
  VaultProvider? vault,
  SettingsProvider? settings,
  Locale locale = const Locale('tr'),
}) {
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AuthProvider>.value(value: auth ?? AuthProvider()),
      ChangeNotifierProvider<VaultProvider>.value(
        value: vault ?? VaultProvider(),
      ),
      ChangeNotifierProvider<SettingsProvider>.value(
        value: settings ?? SettingsProvider(),
      ),
    ],
    child: MaterialApp(
      locale: locale,
      localizationsDelegates: const [
        AppLocalizations.delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      supportedLocales: const [Locale('tr'), Locale('en')],
      home: child,
    ),
  );
}

// Valid 1x1 transparent PNG
final Uint8List _valid1x1Png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    SupabaseService.resetForTesting();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('com.multipad.multipad/native'),
      (call) async => null,
    );
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('com.multipad.multipad/native'),
      null,
    );
  });

  group('Bug 1: macOS Keychain PlatformException resilience & ACL refresh', () {
    test(
      'checkInitialState and unlockWithBiometrics succeed even when Keychain read throws in 2FA integrity check',
      () async {
        SharedPreferences.setMockInitialValues({
          AppConstants.keyMasterSalt: base64Encode(List<int>.filled(16, 7)),
          AppConstants.keyCachedEmail: 'touchid@example.com',
          AppConstants.keyTwoFactorLastVerifiedIso:
              DateTime.now().toUtc().toIso8601String(),
        });

        final failingStorage = _RecordingSecureStorage()..throwOnRead = true;
        final bio = _StubBiometricService(secureStorage: failingStorage)
          ..canCheck = true
          ..enabled = true
          ..retrievedKey = List<int>.filled(32, 42);

        final auth = AuthProvider(
          biometricService: bio,
          securityLogService: _NoOpSecurityLogService(),
          secureStorage: failingStorage,
        );
        addTearDown(auth.dispose);

        await auth.checkInitialState();
        expect(auth.isInitialLocalStateLoaded, isTrue);
        expect(auth.isTwoFactorSignatureValid, isFalse);

        final unlocked = await auth.unlockWithBiometrics();
        expect(unlocked, isTrue);
        expect(auth.isUnlocked, isTrue);
        expect(auth.errorMessage, isNull);
        expect(auth.isTwoFactorSignatureValid, isFalse);
      },
    );

    test(
      'unlockWithQuickPin handles Keychain PlatformException gracefully without crashing',
      () async {
        SharedPreferences.setMockInitialValues({
          AppConstants.keyMasterSalt: base64Encode(List<int>.filled(16, 3)),
          AppConstants.keyCachedEmail: 'pin@example.com',
          AppConstants.keyQuickPinEnabled: true,
          AppConstants.keyQuickPinSalt: base64Encode(List<int>.filled(16, 9)),
        });

        final failingStorage = _RecordingSecureStorage()
          ..throwOnRead = true
          ..throwOnDelete = true;
        final auth = AuthProvider(
          securityLogService: _NoOpSecurityLogService(),
          secureStorage: failingStorage,
        );
        addTearDown(auth.dispose);

        await auth.checkInitialState();
        final ok = await auth.unlockWithQuickPin('123456');
        expect(ok, isFalse);
        expect(auth.isQuickPinEnabled, isFalse);
        expect(auth.errorMessage, isNotNull);
      },
    );

    test(
      'BiometricService.enableBiometrics deletes stale Keychain keys before writing, and toggleBiometrics catches PlatformException',
      () async {
        final storage = _RecordingSecureStorage();
        final bio = BiometricService(secureStorage: storage);
        await bio.enableBiometrics(List<int>.filled(32, 9));

        final delKeyIdx = storage.ops.indexOf(
          'delete:${AppConstants.keyBiometricMasterKey}',
        );
        final delFlagIdx = storage.ops.indexOf(
          'delete:${AppConstants.keyBiometricEnabled}',
        );
        final writeKeyIdx = storage.ops.indexOf(
          'write:${AppConstants.keyBiometricMasterKey}',
        );
        final writeFlagIdx = storage.ops.indexOf(
          'write:${AppConstants.keyBiometricEnabled}',
        );

        expect(delKeyIdx, greaterThanOrEqualTo(0));
        expect(delFlagIdx, greaterThanOrEqualTo(0));
        expect(writeKeyIdx, greaterThan(delKeyIdx));
        expect(writeFlagIdx, greaterThan(delFlagIdx));

        // toggleBiometrics(true) must catch PlatformException and return false
        final throwingBio = _StubBiometricService(secureStorage: storage)
          ..authResult = true
          ..throwOnEnable = true;
        final auth = AuthProvider(
          biometricService: throwingBio,
          securityLogService: _NoOpSecurityLogService(),
          secureStorage: storage,
        );
        addTearDown(auth.dispose);

        await auth.register(
          email: 'bioerr@example.com',
          masterPassword: 'MasterPassword#2026',
          useArgon2id: false,
        );
        final enabled = await auth.toggleBiometrics(true);
        expect(enabled, isFalse);
        expect(auth.isBiometricEnabled, isFalse);
        expect(auth.errorMessage, contains('Biyometrik'));
      },
    );

    test(
      'SecurityLogService.loadLogs survives Keychain PlatformException and returns empty list',
      () async {
        final failingStorage = _RecordingSecureStorage()
          ..throwOnRead = true
          ..throwOnWrite = true
          ..throwOnDelete = true;
        final logService = SecurityLogService(secureStorage: failingStorage);
        final logs = await logService.loadLogs();
        expect(logs, isEmpty);
      },
    );
  });

  group('Bug 2: Remotely revoked device cannot self-resurrect session', () {
    test(
      'fetchConnectedDevices checks revocation BEFORE registering and signs out revoked device without calling registerCurrentDevice',
      () async {
        final supa = _OrderedRevocationSupabaseService()
          ..activeSession = false
          ..revoked = true;
        final auth = AuthProvider(
          supabaseService: supa,
          securityLogService: _NoOpSecurityLogService(),
        );
        addTearDown(auth.dispose);

        await auth.register(
          email: 'revoked@example.com',
          masterPassword: 'MasterPassword#2026',
          useArgon2id: false,
        );
        supa.callOrder.clear();
        supa.activeSession = true;

        final result = await auth.fetchConnectedDevices();
        expect(result.devices, isEmpty);
        expect(result.tableUnavailable, isFalse);
        expect(auth.isUnlocked, isFalse);
        expect(
          supa.callOrder.any((c) => c.startsWith('isDeviceRevoked:')),
          isTrue,
        );
        expect(
          supa.callOrder.any((c) => c.startsWith('registerCurrentDevice:')),
          isFalse,
        );
        expect(supa.callOrder, contains('signOut'));
      },
    );

    test(
      'fetchConnectedDevices verifies revocation strictly before heartbeat when device is active',
      () async {
        final supa = _OrderedRevocationSupabaseService()
          ..activeSession = false
          ..revoked = false;
        final auth = AuthProvider(
          supabaseService: supa,
          securityLogService: _NoOpSecurityLogService(),
        );
        addTearDown(auth.dispose);

        await auth.register(
          email: 'active@example.com',
          masterPassword: 'MasterPassword#2026',
          useArgon2id: false,
        );
        final deviceId = await auth.getOrCreateLocalDeviceId();
        supa.rows = [
          {
            'id': 'r1',
            'device_id': deviceId,
            'device_name': 'macOS • Test',
            'platform': 'macos',
            'app_version': AppConstants.appVersion,
            'is_revoked': false,
            'last_seen_at': DateTime.now().toUtc().toIso8601String(),
            'created_at': DateTime.now().toUtc().toIso8601String(),
          },
        ];
        supa.callOrder.clear();
        supa.activeSession = true;

        final res = await auth.fetchConnectedDevices();
        expect(res.devices.length, 1);
        final checkIdx = supa.callOrder.indexWhere(
          (c) => c.startsWith('isDeviceRevoked:'),
        );
        final regIdx = supa.callOrder.indexWhere(
          (c) => c.startsWith('registerCurrentDevice:'),
        );
        expect(checkIdx, greaterThanOrEqualTo(0));
        expect(regIdx, greaterThan(checkIdx));
      },
    );

    test(
      'supabase/schema.sql register_user_device guards ON CONFLICT DO UPDATE against same-session un-revocation',
      () {
        final sql = File('supabase/schema.sql').readAsStringSync();
        expect(sql, contains('where not public.user_devices.is_revoked'));
        expect(
          sql,
          contains(
            'public.user_devices.session_id is distinct from excluded.session_id',
          ),
        );
      },
    );
  });

  group('Bug 3: SecretEditorScreen strict contextMenu allowlist while masked', () {
    testWidgets(
      'strips copy, cut, share, lookUp, searchWeb, and custom PROCESS_TEXT when masked; restores all when revealed',
      (tester) async {
        final auth = AuthProvider();
        final vault = VaultProvider();
        final settings = SettingsProvider();
        addTearDown(() {
          auth.dispose();
          vault.dispose();
          settings.dispose();
        });

        await tester.pumpWidget(
          _localizedApp(
            const SecretEditorScreen(),
            auth: auth,
            vault: vault,
            settings: settings,
          ),
        );
        await tester.pumpAndSettle();

        final fieldFinder = find.byKey(const Key('secret_value_field'));
        expect(fieldFinder, findsOneWidget);
        await tester.enterText(fieldFinder, 'sk_live_secret_token_1234567890');
        await tester.pump();

        EditableTextState editableState = tester.state<EditableTextState>(
          find.descendant(
            of: fieldFinder,
            matching: find.byType(EditableText),
          ),
        );

        // Select full text so copy/cut/share/etc. would all appear in a real menu
        editableState.userUpdateTextEditingValue(
          editableState.textEditingValue.copyWith(
            selection: const TextSelection(baseOffset: 0, extentOffset: 30),
          ),
          SelectionChangedCause.longPress,
        );
        await tester.pump();

        // Build context menu with full OS action set including share/lookUp/searchWeb/custom
        TextField tf = tester.widget<TextField>(fieldFinder);
        expect(tf.contextMenuBuilder, isNotNull);

        // Verify directly via a synthetic EditableTextState wrapper? Better:
        // verify the real built toolbar widget's buttonItems when masked vs revealed,
        // plus test every ContextMenuButtonType against the allowlist contract.
        final fakeState = _FakeEditableTextState(editableState);
        final maskedToolbar =
            tf.contextMenuBuilder!(editableState.context, fakeState)
                as AdaptiveTextSelectionToolbar;
        final maskedTypes =
            maskedToolbar.buttonItems!.map((b) => b.type).toSet();

        expect(maskedTypes, contains(ContextMenuButtonType.paste));
        expect(maskedTypes, contains(ContextMenuButtonType.selectAll));
        expect(maskedTypes, contains(ContextMenuButtonType.delete));
        expect(maskedTypes, isNot(contains(ContextMenuButtonType.copy)));
        expect(maskedTypes, isNot(contains(ContextMenuButtonType.cut)));
        expect(maskedTypes, isNot(contains(ContextMenuButtonType.share)));
        expect(maskedTypes, isNot(contains(ContextMenuButtonType.lookUp)));
        expect(maskedTypes, isNot(contains(ContextMenuButtonType.searchWeb)));
        expect(maskedTypes, isNot(contains(ContextMenuButtonType.custom)));

        // Reveal secret and confirm full menu is restored
        await tester.tap(find.byKey(const Key('secret_visibility_toggle')));
        await tester.pump();

        tf = tester.widget<TextField>(fieldFinder);
        editableState = tester.state<EditableTextState>(
          find.descendant(
            of: fieldFinder,
            matching: find.byType(EditableText),
          ),
        );
        final revealedToolbar =
            tf.contextMenuBuilder!(editableState.context, fakeState)
                as AdaptiveTextSelectionToolbar;
        final revealedTypes =
            revealedToolbar.buttonItems!.map((b) => b.type).toSet();
        expect(revealedTypes, contains(ContextMenuButtonType.copy));
        expect(revealedTypes, contains(ContextMenuButtonType.share));
        expect(revealedTypes, contains(ContextMenuButtonType.custom));
      },
    );
  });

  group('Bug 4: UpdateInfo.selectPlatformAsset & UpdateDialog install lock', () {
    test(
      'selectPlatformAsset never chooses Browser-Extension.zip over platform bundles on Windows or macOS',
      () {
        final extFirstAssets = [
          ReleaseAsset(
            name: 'MultiPad-Android.apk',
            downloadUrl: 'https://example.invalid/MultiPad-Android.apk',
            size: 100,
          ),
          ReleaseAsset(
            name: 'MultiPad-Browser-Extension.zip',
            downloadUrl:
                'https://example.invalid/MultiPad-Browser-Extension.zip',
            size: 100,
          ),
          ReleaseAsset(
            name: 'MultiPad-Firefox-Extension.xpi',
            downloadUrl:
                'https://example.invalid/MultiPad-Firefox-Extension.xpi',
            size: 100,
          ),
          ReleaseAsset(
            name: 'MultiPad-Windows.zip',
            downloadUrl: 'https://example.invalid/MultiPad-Windows.zip',
            size: 100,
          ),
          ReleaseAsset(
            name: 'MultiPad-macOS.zip',
            downloadUrl: 'https://example.invalid/MultiPad-macOS.zip',
            size: 100,
          ),
        ];

        final info = UpdateInfo(
          hasUpdate: true,
          currentVersion: '1.5.0',
          latestVersion: '1.6.0',
          releaseNotes: 'notes',
          htmlUrl: 'https://github.com/Wyclaew/multipad/releases/tag/v1.6.0',
          assets: extFirstAssets,
        );

        expect(
          info.selectPlatformAsset(targetPlatform: 'windows')?.name,
          'MultiPad-Windows.zip',
        );
        expect(
          info.selectPlatformAsset(targetPlatform: 'macos')?.name,
          'MultiPad-macOS.zip',
        );
        expect(
          info.selectPlatformAsset(targetPlatform: 'android')?.name,
          'MultiPad-Android.apk',
        );
      },
    );

    testWidgets(
      'UpdateDialog prevents concurrent duplicate install invocations when tapped twice',
      (tester) async {
        final installGate = Completer<String>();
        int downloadCalls = 0;
        int installCalls = 0;

        final info = UpdateInfo(
          hasUpdate: true,
          currentVersion: '1.5.0',
          latestVersion: '1.6.0',
          releaseNotes: '## Changes\n- Fixed install race',
          htmlUrl: 'https://github.com/Wyclaew/multipad/releases/tag/v1.6.0',
          assets: [
            ReleaseAsset(
              name: 'MultiPad-macOS.dmg',
              downloadUrl: 'https://example.invalid/MultiPad-macOS.dmg',
              size: 10 * 1024 * 1024,
              expectedSha256: 'a' * 64,
            ),
          ],
        );

        final auth = AuthProvider();
        final vault = VaultProvider();
        final settings = SettingsProvider();
        addTearDown(() {
          auth.dispose();
          vault.dispose();
          settings.dispose();
        });

        await tester.pumpWidget(
          _localizedApp(
            Scaffold(
              body: UpdateDialog(
                info: info,
                installExecutor: (
                  asset, {
                  required bool installImmediately,
                  void Function(double progress)? onProgress,
                  void Function(String status)? onStatus,
                }) async {
                  if (!installImmediately) {
                    downloadCalls++;
                    onProgress?.call(1.0);
                    return 'ready';
                  }
                  installCalls++;
                  return installGate.future;
                },
              ),
            ),
            auth: auth,
            vault: vault,
            settings: settings,
          ),
        );
        await tester.pumpAndSettle();

        // Step 1: Download & Prepare
        await tester.tap(find.text('İndir & Hazırla'));
        await tester.pumpAndSettle();
        expect(downloadCalls, 1);
        expect(installCalls, 0);

        // Step 2: Tap Install twice while first install future is still pending
        final installBtn = find.byType(FilledButton);
        expect(installBtn, findsOneWidget);
        await tester.tap(installBtn);
        await tester.pump();
        expect(installCalls, 1);

        // Button should now be disabled (onPressed == null) and Close disabled
        final disabledFilled = tester.widget<FilledButton>(installBtn);
        expect(disabledFilled.onPressed, isNull);
        final closeBtn = tester.widget<TextButton>(
          find.widgetWithText(TextButton, 'Kapat'),
        );
        expect(closeBtn.onPressed, isNull);

        await tester.tap(installBtn, warnIfMissed: false);
        await tester.pump();
        expect(installCalls, 1);

        // Complete install and confirm dialog recovers cleanly
        installGate.complete('Kurulum başlatıldı');
        await tester.pumpAndSettle();
        expect(find.text('Kurulum başlatıldı'), findsOneWidget);
        final reenabledClose = tester.widget<TextButton>(
          find.widgetWithText(TextButton, 'Kapat'),
        );
        expect(reenabledClose.onPressed, isNotNull);

        // Cancel AuthProvider's resume-suppression safety timer before widget teardown
        auth.notifyAppResumed();
        await tester.pump(const Duration(milliseconds: 600));
      },
    );
  });

  group('Bug 5: VaultItemIcon updates when bankName/productName/serverHost change', () {
    late Directory tempCacheDir;

    setUp(() {
      tempCacheDir = Directory.systemTemp.createTempSync('vault_icon_update_');
      BrandIconService.instance.resetForTesting();
      File(
        '${tempCacheDir.path}/${BrandIconService.hashedCacheFileName("github.com")}',
      ).writeAsBytesSync(_valid1x1Png);
      BrandIconService.instance.debugCacheDirOverride = tempCacheDir;
    });

    tearDown(() {
      BrandIconService.instance.resetForTesting();
      if (tempCacheDir.existsSync()) {
        tempCacheDir.deleteSync(recursive: true);
      }
    });

    testWidgets(
      're-resolves icon when serverHost or productName changes on existing VaultItemIcon',
      (tester) async {
        final settings = SettingsProvider();
        await settings.load();
        await settings.setShowWebsiteIcons(true);
        addTearDown(settings.dispose);

        final initialItem = VaultItem(
          id: 'srv-1',
          type: VaultItemType.server,
          title: 'My Box',
          serverHost: '',
        );

        await tester.pumpWidget(
          _localizedApp(
            Scaffold(body: VaultItemIcon(item: initialItem)),
            settings: settings,
          ),
        );
        await tester.pump();
        expect(find.byType(Image), findsNothing);

        // Update ONLY serverHost -> must trigger brand icon fetch & render Image
        final updatedItem = VaultItem(
          id: 'srv-1',
          type: VaultItemType.server,
          title: 'My Box',
          serverHost: 'github.com',
        );
        await tester.pumpWidget(
          _localizedApp(
            Scaffold(body: VaultItemIcon(item: updatedItem)),
            settings: settings,
          ),
        );
        for (int i = 0; i < 6; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump();
        }
        expect(find.byType(Image), findsOneWidget);

        // Clear serverHost -> must clear stale brand icon back to fallback
        await tester.pumpWidget(
          _localizedApp(
            Scaffold(body: VaultItemIcon(item: initialItem)),
            settings: settings,
          ),
        );
        await tester.pump();
        expect(find.byType(Image), findsNothing);
      },
    );
  });

  group('Bug 6: Settings 2FA interval syncs live into AuthProvider', () {
    testWidgets(
      'selecting 60 days updates both SettingsProvider and AuthProvider in memory',
      (tester) async {
        final auth = AuthProvider();
        final vault = VaultProvider();
        final settings = SettingsProvider();
        await settings.load();
        await settings.setShowWebsiteIcons(true);
        addTearDown(() {
          auth.dispose();
          vault.dispose();
          settings.dispose();
        });

        await tester.binding.setSurfaceSize(const Size(800, 900));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(
          _localizedApp(
            const SettingsScreen(),
            auth: auth,
            vault: vault,
            settings: settings,
          ),
        );
        await tester.pumpAndSettle();

        final tile = find.text('2FA Yeniden İsteme Sıklığı');
        await tester.scrollUntilVisible(
          tile,
          300,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(tile);
        await tester.pumpAndSettle();

        await tester.tap(find.text('60 gün'));
        await tester.pumpAndSettle();

        expect(settings.twoFactorRepromptDays, 60);
        expect(auth.twoFactorRepromptDays, 60);
      },
    );
  });
}

class _FakeEditableTextState implements EditableTextState {
  final EditableTextState _delegate;
  _FakeEditableTextState(this._delegate);

  @override
  List<ContextMenuButtonItem> get contextMenuButtonItems => [
        ContextMenuButtonItem(type: ContextMenuButtonType.copy, onPressed: () {}),
        ContextMenuButtonItem(type: ContextMenuButtonType.cut, onPressed: () {}),
        ContextMenuButtonItem(type: ContextMenuButtonType.paste, onPressed: () {}),
        ContextMenuButtonItem(
          type: ContextMenuButtonType.selectAll,
          onPressed: () {},
        ),
        ContextMenuButtonItem(type: ContextMenuButtonType.delete, onPressed: () {}),
        ContextMenuButtonItem(type: ContextMenuButtonType.share, onPressed: () {}),
        ContextMenuButtonItem(type: ContextMenuButtonType.lookUp, onPressed: () {}),
        ContextMenuButtonItem(
          type: ContextMenuButtonType.searchWeb,
          onPressed: () {},
        ),
        ContextMenuButtonItem(
          type: ContextMenuButtonType.custom,
          label: 'Translate',
          onPressed: () {},
        ),
      ];

  @override
  TextSelectionToolbarAnchors get contextMenuAnchors =>
      _delegate.contextMenuAnchors;

  @override
  String toString({DiagnosticLevel minLevel = DiagnosticLevel.info}) =>
      _delegate.toString(minLevel: minLevel);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
