// ignore_for_file: invalid_use_of_visible_for_testing_member
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:multipad/constants.dart';
import 'package:multipad/models/vault_item.dart';
import 'package:multipad/providers/auth_provider.dart';
import 'package:multipad/providers/settings_provider.dart';
import 'package:multipad/providers/vault_provider.dart';
import 'package:multipad/screens/auth_screen.dart';
import 'package:multipad/screens/splash_screen.dart';
import 'package:multipad/services/audit_service.dart';
import 'package:multipad/services/backup_service.dart';
import 'package:multipad/services/biometric_service.dart';
import 'package:multipad/services/browser_bridge_service.dart';
import 'package:multipad/services/clipboard_service.dart';
import 'package:multipad/services/crypto_service.dart';
import 'package:multipad/services/database_service.dart';
import 'package:multipad/services/extension_installer_service.dart';
import 'package:multipad/services/native_bridge_service.dart';
import 'package:multipad/services/offline_storage_service.dart';
import 'package:multipad/services/pairing_service.dart';
import 'package:multipad/services/totp_service.dart';
import 'package:multipad/services/update_service.dart';
import 'package:multipad/widgets/desktop_title_bar.dart';
import 'package:multipad/widgets/pending_capture_dialog.dart';
import 'package:multipad/widgets/quick_search_dialog.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'test_helpers.dart';

class _MockDmgHttpClient extends http.BaseClient {
  final Uint8List bytes;
  _MockDmgHttpClient(this.bytes);

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    return http.StreamedResponse(
      Stream<List<int>>.value(bytes),
      200,
      contentLength: bytes.length,
    );
  }
}

void main() {
  final List<BrowserBridgeService> activeBridges = [];

  setUp(() async {
    await E2ETestHelpers.setupE2ETestEnvironment();
  });

  tearDown(() async {
    for (final b in activeBridges) {
      await b.stop();
    }
    activeBridges.clear();
    await E2ETestHelpers.teardownE2ETestEnvironment();
  });

  group('Tier 4 v1.5: End-to-End Real-World User Journeys (Scenarios 6–8)', () {
    // -------------------------------------------------------------------------
    // Scenario 6: Android R2 Quick Tile Banking Flow
    // (Locked -> Context -> Biometric Unlock -> Filtered Match -> User/Pass + 2FA)
    // -------------------------------------------------------------------------
    testWidgets('Scenario 6: Android R2 Quick Tile banking unlock, credential match & 2FA handoff', (tester) async {
      final crypto = CryptoService();
      final auth = AuthProvider();
      final vault = VaultProvider();
      final settings = SettingsProvider();

      // Stage 1: Provision locked vault with biometrics & banking credential + SHA-256 TOTP
      final masterKey = List<int>.generate(32, (i) => i + 7);
      final bankSecret = TotpService.encodeBase32(utf8.encode('12345678901234567890123456789012'));
      final bankTotpUri = TotpService.formatForVaultStorage(
        secret: bankSecret,
        issuer: 'GarantiBank',
        accountName: 'mobile@multipad.io',
        digits: 6,
        algorithm: TotpAlgorithm.sha256,
      );
      final bankItem = E2ETestHelpers.sampleCredential(
        id: 'bank-1',
        title: 'Garanti BBVA Mobile',
        username: '9876543210',
        password: 'BankStrongPassword!2026',
        website: 'https://sube.garantibbva.com.tr',
        totpSecret: bankTotpUri,
      );

      await tester.runAsync(() async {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(AppConstants.keyMasterSalt, crypto.generateSalt(useArgon2id: false));
        await prefs.setString(AppConstants.keyCachedEmail, 'mobile@multipad.io');
        await BiometricService().enableBiometrics(masterKey);
        await auth.checkInitialState();

        // Persist encrypted item in SQLite before lock
        final tempVault = await E2ETestHelpers.createUnlockedVaultForTest(masterKey: masterKey);
        await tempVault.saveItem(bankItem);
        await tempVault.syncAutofillIndex(true);
      });
      expect(auth.isUnlocked, isFalse);
      expect(E2ETestHelpers.lastAutofillEntries.length, 1);

      // Stage 2: User taps Quick Tile in banking app while vault is locked (2-step contract)
      E2ETestHelpers.setPendingLaunchAction('quick_search');
      E2ETestHelpers.setPendingQuickSearchContext(<String, dynamic>{
        'packageName': 'com.garanti.cepsubesi',
        'domain': 'garantibbva.com.tr',
        'quickFillPending': true,
        'hasPasswordField': true,
        'hasOtpField': true,
      });

      var quickSearchRequested = false;
      QuickSearchContext? quickContext;
      await NativeBridgeService.initialize(
        onQuickSearchRequested: () => quickSearchRequested = true,
        onQuickSearchContextRequested: (ctx) => quickContext = ctx,
      );
      expect(
        quickSearchRequested,
        isTrue,
        reason: 'Quick Tile context launch must trigger Quick Search / Unlock flow.',
      );
      expect(quickContext?.packageName, 'com.garanti.cepsubesi');
      expect(quickContext?.domain, 'garantibbva.com.tr');
      expect(quickContext?.hasOtpField, isTrue);

      // Stage 3: User unlocks via biometrics & loads decrypted vault
      final unlocked = await tester.runAsync(() => auth.unlockWithBiometrics());
      expect(unlocked, isTrue);
      await NativeBridgeService.setVaultLockState(true);
      vault.syncAuthState(isUnlocked: true, masterKey: auth.masterKey);
      await tester.runAsync(() async {
        for (int i = 0; i < 100 && vault.isLoading; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        await Future<void>.delayed(const Duration(milliseconds: 20));
      });

      // Stage 4: QuickSearchDialog renders cleanly on 360x640 phone with live 2FA
      await E2ETestHelpers.pumpLocalizedApp(
        tester,
        const Scaffold(body: QuickSearchDialog()),
        locale: const Locale('en'),
        surfaceSize: const Size(360, 640),
        auth: auth,
        vault: vault,
        settings: settings,
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.text('Garanti BBVA Mobile'), findsOneWidget);

      final liveTotp = TotpService.generateCode(bankTotpUri);
      expect(liveTotp, isNotNull);
      expect(find.text(TotpService.formatCode(liveTotp!)), findsOneWidget);

      // Stage 5: Handoff fill + TOTP payload back to banking app, then lock preserving Keystore cache
      await NativeBridgeService.returnToPreviousApp(
        quickFillPayload: {
          'username': bankItem.username,
          'password': bankItem.password,
          'totpSecret': bankItem.totpSecret,
          'otpCode': liveTotp,
          'targetPackage': quickContext!.packageName!,
          'targetDomain': quickContext!.domain!,
        },
      );
      await tester.pumpWidget(const SizedBox());
      vault.lockVault();
      auth.lockVault();
      await NativeBridgeService.setVaultLockState(false);
      expect(auth.isUnlocked, isFalse);
      expect(
        E2ETestHelpers.invokedNativeMethods.where((m) => m == 'native:clearAutofillIndex'),
        isEmpty,
      );
    });

    // -------------------------------------------------------------------------
    // Scenario 7: Desktop R3 Onboarding Journey
    // (Localized Splash -> Frameless Chrome -> Storeless Firefox Pair -> Capture -> SHA-256 Update)
    // -------------------------------------------------------------------------
    testWidgets('Scenario 7: Desktop R3 onboarding, Firefox pairing, capture & SHA-256 update', (tester) async {
      DesktopTitleBar.debugIsWindows = false;
      DesktopTitleBar.debugIsMacOS = true;
      NativeBridgeService.debugIsDesktopOverride = true;

      final auth = AuthProvider();
      final vault = (await tester.runAsync(
        () => E2ETestHelpers.createUnlockedVaultForTest(
          masterKey: List<int>.generate(32, (i) => i + 25),
        ),
      ))!;
      final settings = SettingsProvider();

      // Stage 1: Localized English SplashScreen transitions to AuthScreen with brand logo
      await E2ETestHelpers.pumpLocalizedApp(
        tester,
        const SplashScreen(
          nextScreen: AuthScreen(),
          minDuration: Duration(milliseconds: 2500),
        ),
        locale: const Locale('en'),
        surfaceSize: const Size(1024, 720),
        auth: auth,
        vault: vault,
        settings: settings,
      );
      await tester.pump();
      expect(
        find.text('Sıfır-Bilgi Dijital Kasa & Kimlik Yöneticisi'),
        findsNothing,
        reason: 'Desktop English onboarding SplashScreen must be localized.',
      );

      await tester.tap(find.byType(GestureDetector).first);
      await tester.pumpAndSettle();

      // AuthScreen brand logo check
      expect(
        find.byWidgetPredicate(
          (w) => w is Image && w.image is AssetImage && (w.image as AssetImage).assetName == 'assets/images/multipad_logo.png',
        ),
        findsOneWidget,
      );

      // Stage 2: Frameless DesktopTitleBar renders logo & reacts to native maximize event
      await NativeBridgeService.initialize();
      await E2ETestHelpers.pumpLocalizedApp(
        tester,
        const Scaffold(
          appBar: DesktopTitleBar(),
          body: PendingCaptureDialog(
            captured: {
              'title': 'Firefox Captured Account',
              'website': 'https://console.cloud.example',
              'username': 'cloud-admin',
              'password': 'DesktopOnboardedPassword!99',
            },
          ),
        ),
        locale: const Locale('en'),
        surfaceSize: const Size(1024, 720),
        auth: auth,
        vault: vault,
        settings: settings,
      );
      await tester.pump();

      // Stage 3: Verify Firefox extension package & real BrowserBridgeService restart persistence
      expect(File(ExtensionInstallerService.getXpiPath()!).existsSync(), isTrue);

      await tester.runAsync(() => E2ETestHelpers.withRealLoopbackHttp(() async {
            final bridge1 = BrowserBridgeService(
              isUnlocked: () => true,
              getItems: () => vault.items,
              initialPairingCode: '314159',
            );
            activeBridges.add(bridge1);
            await bridge1.start(port: 0);

            final pairResp = await http.post(
              Uri.parse('${bridge1.baseUrl}/pair'),
              headers: {
                'Origin': 'moz-extension://desktop-ff',
                'Content-Type': 'application/json',
              },
              body: jsonEncode({'pin': '314159'}),
            );
            expect(pairResp.statusCode, 200);
            final token = (jsonDecode(pairResp.body) as Map)['token'] as String;

            final statusResp = await http.get(Uri.parse('${bridge1.baseUrl}/status'));
            expect((jsonDecode(statusResp.body) as Map)['version'], AppConstants.appVersion);
            await bridge1.stop();

            // Simulated app restart: persisted token still authorizes /capture
            final bridge2 = BrowserBridgeService(
              isUnlocked: () => true,
              getItems: () => vault.items,
              onSaveItem: (item) => vault.saveItem(item),
            );
            activeBridges.add(bridge2);
            await bridge2.start(port: 0);

            final capResp = await http.post(
              Uri.parse('${bridge2.baseUrl}/capture'),
              headers: {
                'Origin': 'moz-extension://desktop-ff',
                'Authorization': 'Bearer $token',
                'Content-Type': 'application/json',
              },
              body: jsonEncode({
                'url': 'https://console.cloud.example/login',
                'username': 'cloud-admin',
                'password': 'DesktopOnboardedPassword!99',
              }),
            );
            expect(capResp.statusCode, 201);
          }));

      // Stage 4: Copy captured password securely & verify SHA-256 in-place update flow
      await tester.tap(find.byIcon(Icons.copy_rounded).at(1));
      await tester.pump();
      expect(E2ETestHelpers.invokedNativeMethods, contains('native:copyConfidential'));

      final dmgBytes = Uint8List.fromList(utf8.encode('MULTIPAD_V150_DMG_BYTES'));
      final dmgSha = CryptoService.sha256HexBytes(dmgBytes);
      final launched = <(String, List<String>)>[];
      final tmpDir = E2ETestHelpers.ensureTestTempDir();

      final updateMsg = await tester.runAsync(() => UpdateService.downloadAndInstall(
            ReleaseAsset(
              name: 'MultiPad-macOS.dmg',
              downloadUrl: 'https://example.invalid/MultiPad-macOS.dmg',
              size: dmgBytes.length,
              expectedSha256: dmgSha,
            ),
            httpClient: _MockDmgHttpClient(dmgBytes),
            tempDirProvider: () async => tmpDir,
            inPlace: true,
            isMacOsOverride: true,
            detachedProcessStarter: (exe, args) async => launched.add((exe, args)),
          ));
      expect(updateMsg, contains('SHA-256 doğrulandı'));
      expect(launched.length, 1);

      ClipboardService.cancelScheduledClear();
      await tester.pumpWidget(const SizedBox());
    });

    // -------------------------------------------------------------------------
    // Scenario 8: Cross-Device R4 Zero-Knowledge Attachment Sync, Key Rotation & v4 Backup Restore
    // -------------------------------------------------------------------------
    test('Scenario 8: Zero-knowledge attachment encryption, audit, key rotation, pairing & v4 backup restore', () async {
      final dbPath1 = E2ETestHelpers.createTempDbPath('device_a.db');
      DatabaseService.configureForTesting(dbPath: dbPath1);

      final crypto = CryptoService();
      final keyV1 = List<int>.generate(32, (i) => i + 40);
      final keyV2 = List<int>.generate(32, (i) => 240 - i);
      final vaultA = await E2ETestHelpers.createUnlockedVaultForTest(masterKey: keyV1);

      // Stage 1: Create credential + passkey + encrypted attachment
      final recoveryBytes = Uint8List.fromList(utf8.encode('GITHUB_RECOVERY_CODES_ALPHA_BETA_GAMMA'));
      final attMeta = await vaultA.encryptAndStoreAttachment(
        itemId: 'item-sc8-1',
        fileName: 'github-recovery-codes.txt',
        mimeType: 'text/plain',
        bytes: recoveryBytes,
      );
      final item = E2ETestHelpers.sampleCredential(
        id: 'item-sc8-1',
        title: 'GitHub Root Org',
        password: 'EnterpriseUnique#Password2026!',
        attachments: [attMeta],
      ).copyWith(
        passkeys: [
          VaultPasskey(
            id: 'pk-sc8-1',
            credentialId: 'yubikey-cred-1',
            rpId: 'github.com',
            userName: 'octocat',
            createdAt: DateTime.now().toUtc(),
          ),
        ],
      );
      await vaultA.saveItem(item);

      // Stage 2: Audit vault -> strong score 100
      expect(AuditService.analyzeVault(vaultA.items).overallScore, 100);

      // Stage 3: Rotate master key atomically across items & attachments
      await vaultA.reEncryptAllWithNewKey(keyV2);
      expect(await vaultA.loadDecryptedAttachment(attMeta.id), equals(recoveryBytes));

      // Stage 4: Export v4 encrypted backup & verify zero plaintext leakage
      final backup = BackupService(crypto);
      final backupStr = await backup.exportEncryptedBackup(
        items: vaultA.items,
        backupPassword: 'ArchiveMasterPass!2026',
        useArgon2id: false,
      );
      expect(backupStr, isNot(contains('GITHUB_RECOVERY_CODES_ALPHA_BETA_GAMMA')));
      expect(backupStr, isNot(contains('EnterpriseUnique#Password2026!')));

      // Stage 5: Transfer setup payload over X25519 LAN pairing to Device B & restore v4 backup
      final pairing = PairingService(crypto);
      final host = await pairing.startHostSession(
        payload: PairingPayload(
          supabaseUrl: 'https://db.multipad.dev',
          supabaseAnonKey: 'anon',
          email: 'enterprise@multipad.io',
          masterSalt: 'argon2id:v1:ent',
          masterKeyBase64: base64Encode(keyV2),
        ),
        onStatusChanged: (_, __) {},
      );
      addTearDown(() => host.stop());

      final receivedPayload = await E2ETestHelpers.withRealLoopbackHttp(
        () => pairing.connectAndPair(
          hostIp: '127.0.0.1',
          port: host.serverPort!,
          pin: host.pin,
        ),
      );
      final deviceBKey = base64Decode(receivedPayload.masterKeyBase64!);

      // Device B fresh SQLite DB
      await DatabaseService.closeForTesting();
      final dbPath2 = E2ETestHelpers.createTempDbPath('device_b.db');
      DatabaseService.configureForTesting(dbPath: dbPath2);
      OfflineStorageService.resetLockForTesting();

      final restoredItems = await backup.importEncryptedBackup(
        backupString: backupStr,
        backupPassword: 'ArchiveMasterPass!2026',
      );
      final vaultB = await E2ETestHelpers.createUnlockedVaultForTest(masterKey: deviceBKey);
      await vaultB.importBulk(itemsToImport: restoredItems);

      expect(vaultB.items.length, 1);
      expect(vaultB.items.first.passkeys.length, 1);
      expect(
        await vaultB.loadDecryptedAttachment(attMeta.id),
        equals(recoveryBytes),
        reason: 'Device B must decrypt restored v4 attachment bytes identically.',
      );
    });
  });
}
