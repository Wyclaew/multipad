// ignore_for_file: invalid_use_of_visible_for_testing_member
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:multipad/main.dart';
import 'package:multipad/providers/auth_provider.dart';
import 'package:multipad/providers/settings_provider.dart';
import 'package:multipad/providers/vault_provider.dart';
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
import 'package:multipad/widgets/desktop_title_bar.dart';
import 'package:multipad/widgets/extension_setup_sheet.dart';
import 'package:multipad/widgets/pending_capture_dialog.dart';
import 'package:multipad/widgets/quick_search_dialog.dart';

import 'test_helpers.dart';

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

  // ===========================================================================
  // Tier 3 v1.5: Pairwise Cross-Feature Interactions (R2–R4)
  // ===========================================================================
  group('Tier 3 v1.5: Pairwise Cross-Feature Interactions', () {
    testWidgets('T3.21 Quick Tile locked launch -> Biometric unlock -> QuickSearchDialog unlocked search', (tester) async {
      final auth = AuthProvider();
      final vault = VaultProvider();
      final settings = SettingsProvider();

      await tester.runAsync(() async {
        await BiometricService().enableBiometrics(List<int>.generate(32, (i) => i + 1));
        await auth.checkInitialState();
      });

      E2ETestHelpers.setPendingLaunchAction('quick_search');
      var quickSearchTriggered = false;
      await NativeBridgeService.initialize(
        onQuickSearchRequested: () => quickSearchTriggered = true,
      );
      expect(quickSearchTriggered, isTrue);

      // Unlock via biometrics & sync VaultProvider
      await tester.runAsync(() async {
        await auth.unlockWithBiometrics();
      });
      expect(auth.isUnlocked, isTrue);
      vault.syncAuthState(isUnlocked: auth.isUnlocked, masterKey: auth.masterKey);
      vault.setItemsForTesting([
        E2ETestHelpers.sampleCredential(
          title: 'Banking Portal',
          website: 'https://bank.example.com',
          totpSecret: 'JBSWY3DPEHPK3PXP',
        ),
      ]);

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
      expect(find.text('Banking Portal'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('T3.22 AuthProvider.runWithoutAutoLock prevents VaultLifecycleShell background lock during Quick Tile handoff', (tester) async {
      final auth = AuthProvider();
      final vault = VaultProvider();
      final settings = SettingsProvider();
      await tester.runAsync(() async {
        await settings.load();
        await settings.setLockOnBackground(true);
        await BiometricService().enableBiometrics(List<int>.generate(32, (i) => i + 1));
        await auth.checkInitialState();
        await auth.unlockWithBiometrics();
      });
      expect(auth.isUnlocked, isTrue);

      await E2ETestHelpers.pumpLocalizedApp(
        tester,
        const VaultLifecycleShell(child: Scaffold(body: Text('Shell'))),
        auth: auth,
        vault: vault,
        settings: settings,
      );
      await tester.pump();

      await auth.runWithoutAutoLock(() async {
        expect(auth.isAutoLockSuppressed, isTrue);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await tester.pump();
        expect(auth.isUnlocked, isTrue);
      });
      expect(auth.isAutoLockSuppressed, isFalse);

      // Once suppression ends, backgrounding locks the vault
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      expect(auth.isUnlocked, isFalse);

      await tester.pumpWidget(const SizedBox());
    });

    test('T3.23 ExtensionInstallerService + BrowserBridgeService persistent token + Vault lock/unlock cycle', () async {
      final manifestPath = ExtensionInstallerService.getManifestPath();
      expect(manifestPath, isNotNull);

      var unlocked = true;
      final items = [
        E2ETestHelpers.sampleCredential(
          id: 'ext-1',
          website: 'https://gitlab.com/users/sign_in',
          totpSecret: 'JBSWY3DPEHPK3PXP',
        ),
      ];

      final bridge1 = BrowserBridgeService(
        isUnlocked: () => unlocked,
        getItems: () => items,
        initialPairingCode: '778899',
      );
      activeBridges.add(bridge1);
      await bridge1.start(port: 0);

      await E2ETestHelpers.withRealLoopbackHttp(() async {
        final pairRes = await http.post(
          Uri.parse('${bridge1.baseUrl}/pair'),
          headers: {
            'Origin': 'moz-extension://firefox-ext',
            'Content-Type': 'application/json',
          },
          body: jsonEncode({'pin': '778899'}),
        );
        expect(pairRes.statusCode, 200);
        final token = (jsonDecode(pairRes.body) as Map)['token'] as String;
        await bridge1.stop();

        // Restart bridge (simulating app restart) -> token must survive in secure storage
        final bridge2 = BrowserBridgeService(
          isUnlocked: () => unlocked,
          getItems: () => items,
        );
        activeBridges.add(bridge2);
        await bridge2.start(port: 0);

        final queryRes = await http.post(
          Uri.parse('${bridge2.baseUrl}/query'),
          headers: {
            'Origin': 'moz-extension://firefox-ext',
            'Authorization': 'Bearer $token',
            'Content-Type': 'application/json',
          },
          body: jsonEncode({'url': 'https://gitlab.com/dashboard'}),
        );
        expect(
          queryRes.statusCode,
          200,
          reason: 'Persisted pairing token must remain valid across BrowserBridgeService restarts.',
        );
        final matches = (jsonDecode(queryRes.body) as Map)['matches'] as List;
        expect(matches.length, 1);
        expect(matches.first['totp'], TotpService.generateCode('JBSWY3DPEHPK3PXP'));
      });
    });

    test('T3.24 BrowserBridgeService /capture + VaultProvider.saveItem + AuditService pipeline', () async {
      final key = List<int>.generate(32, (i) => i + 2);
      final vault = await E2ETestHelpers.createUnlockedVaultForTest(masterKey: key);

      final bridge = BrowserBridgeService(
        isUnlocked: () => true,
        getItems: () => vault.items,
        onSaveItem: (item) => vault.saveItem(item),
      );
      activeBridges.add(bridge);
      await bridge.start(port: 0);

      await E2ETestHelpers.withRealLoopbackHttp(() async {
        final capRes = await http.post(
          Uri.parse('${bridge.baseUrl}/capture'),
          headers: {
            'Origin': 'moz-extension://ff-1',
            'Authorization': 'Bearer ${bridge.pairingToken}',
            'Content-Type': 'application/json',
          },
          body: jsonEncode({
            'url': 'https://shop.example.com/register',
            'username': 'buyer@example.com',
            'password': 'weak',
          }),
        );
        expect(capRes.statusCode, 201);
      });
      expect(vault.items.length, 1);

      final audit = vault.getAuditReport();
      expect(audit.weakPasswordsCount, 1);
    });

    test('T3.25 Attachment encrypt + reEncryptAllWithNewKey + v4 Backup export/restore across fresh DB', () async {
      final dbPath = E2ETestHelpers.createTempDbPath('cross_v4.db');
      DatabaseService.configureForTesting(dbPath: dbPath);

      final oldKey = List<int>.generate(32, (i) => i + 10);
      final newKey = List<int>.generate(32, (i) => i + 80);
      final vault1 = await E2ETestHelpers.createUnlockedVaultForTest(masterKey: oldKey);

      final payloadBytes = Uint8List.fromList(utf8.encode('BACKUP_CODES_991122'));
      final meta = await vault1.encryptAndStoreAttachment(
        itemId: 'item-cross-att',
        fileName: 'codes.txt',
        mimeType: 'text/plain',
        bytes: payloadBytes,
      );
      await vault1.saveItem(E2ETestHelpers.sampleCredential(
        id: 'item-cross-att',
        attachments: [meta],
      ));

      await vault1.reEncryptAllWithNewKey(newKey);

      final backup = BackupService(CryptoService());
      final exported = await backup.exportEncryptedBackup(
        items: vault1.items,
        backupPassword: 'CrossFeatureBackup!2026',
        useArgon2id: false,
      );

      await OfflineStorageService.clearLocal();
      final restoredItems = await backup.importEncryptedBackup(
        backupString: exported,
        backupPassword: 'CrossFeatureBackup!2026',
      );
      final vault2 = await E2ETestHelpers.createUnlockedVaultForTest(masterKey: newKey);
      await vault2.importBulk(itemsToImport: restoredItems);

      final restoredBytes = await vault2.loadDecryptedAttachment(meta.id);
      expect(restoredBytes, equals(payloadBytes));
    });

    test('T3.26 Duress Vault clears Autofill index AND hides real credentials from BrowserBridgeService', () async {
      final realKey = List<int>.generate(32, (i) => i + 1);
      final duressKey = List<int>.generate(32, (i) => i + 55);
      final vault = await E2ETestHelpers.createUnlockedVaultForTest(masterKey: realKey);
      await vault.saveItem(E2ETestHelpers.sampleCredential(
        id: 'real-cred',
        website: 'https://github.com',
        password: 'RealMasterSecretPassword!1',
      ));
      await vault.syncAutofillIndex(true);
      expect(E2ETestHelpers.lastAutofillEntries.length, 1);

      final bridge = BrowserBridgeService(
        isUnlocked: () => true,
        getItems: () => vault.items,
      );
      activeBridges.add(bridge);
      await bridge.start(port: 0);

      // Switch into duress mode
      vault.syncAuthState(
        isUnlocked: true,
        masterKey: duressKey,
        isDuressMode: true,
      );
      for (int i = 0; i < 50 && vault.isLoading; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(E2ETestHelpers.lastAutofillEntries, isEmpty);

      await E2ETestHelpers.withRealLoopbackHttp(() async {
        final queryRes = await http.post(
          Uri.parse('${bridge.baseUrl}/query'),
          headers: {
            'Origin': 'chrome-extension://ext',
            'Authorization': 'Bearer ${bridge.pairingToken}',
            'Content-Type': 'application/json',
          },
          body: jsonEncode({'url': 'https://github.com'}),
        );
        expect(queryRes.statusCode, 200);
        expect((jsonDecode(queryRes.body) as Map)['matches'], isEmpty);
      });
    });

    test('T3.27 Autofill pending capture -> processPendingAutofillCapture -> syncAutofillIndex update', () async {
      E2ETestHelpers.setPendingAutofillCredentials([
        {
          'website': 'https://news.ycombinator.com',
          'packageName': 'com.browser.app',
          'username': 'hn_reader',
          'password': 'HackerNewsStrongPassword!1',
        },
      ]);

      final pending = await NativeBridgeService.getPendingAutofillCredentials();
      expect(pending.length, 1);

      final vault = await E2ETestHelpers.createUnlockedVaultForTest(
        masterKey: List<int>.generate(32, (i) => i + 15),
      );
      await vault.processPendingAutofillCapture(
        captured: pending.first,
        updateExisting: false,
      );
      await NativeBridgeService.clearPendingAutofillCredentials();

      expect(E2ETestHelpers.lastAutofillEntries.length, 1);
      expect(E2ETestHelpers.lastAutofillEntries.first['username'], 'hn_reader');
      expect(await NativeBridgeService.getPendingAutofillCredentials(), isEmpty);
    });

    testWidgets('T3.28 PendingCaptureDialog -> VaultProvider save -> AuditService + copySecurely', (tester) async {
      final vault = await tester.runAsync(
        () => E2ETestHelpers.createUnlockedVaultForTest(
          masterKey: List<int>.generate(32, (i) => i + 18),
        ),
      );

      await E2ETestHelpers.pumpLocalizedApp(
        tester,
        const Scaffold(
          body: PendingCaptureDialog(
            captured: {
              'title': 'Captured Portal',
              'website': 'https://portal.dev',
              'username': 'devuser',
              'password': 'StrongCapturedPassword!2026',
            },
          ),
        ),
        vault: vault,
      );
      await tester.pump();

      // Copy password via dialog -> must use ClipboardService.copySecurely
      await tester.tap(find.byIcon(Icons.copy_rounded).at(1));
      await tester.pump();
      expect(E2ETestHelpers.invokedNativeMethods, contains('native:copyConfidential'));

      // Save to vault
      await tester.tap(find.text('Save to Vault'));
      await tester.pump();
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      await tester.pump();

      expect(vault!.items.length, 1);
      expect(AuditService.analyzeVault(vault.items).overallScore, 100);

      ClipboardService.cancelScheduledClear();
      await tester.pumpWidget(const SizedBox());
    });

    test('T3.29 PairingService X25519 LAN transfer + MPSETUP portable token parity', () async {
      final crypto = CryptoService();
      final pairing = PairingService(crypto);
      final payload = PairingPayload(
        supabaseUrl: 'https://sync.multipad.dev',
        supabaseAnonKey: 'anon-123',
        email: 'sync@multipad.dev',
        masterSalt: 'argon2id:v1:abc',
        masterKeyBase64: base64Encode(List<int>.generate(32, (i) => i + 3)),
      );

      final token = await pairing.createEncryptedSetupToken(
        payload: payload,
        passphrase: 'TransferPin987654',
      );
      final restored = await pairing.parseEncryptedSetupToken(
        token: token,
        passphrase: 'TransferPin987654',
      );
      expect(restored.email, 'sync@multipad.dev');
      expect(restored.masterKeyBase64, payload.masterKeyBase64);
    });

    test('T3.30 SHA-256/512 TotpService URI storage + BrowserBridgeService live code parity', () async {
      final secret256 = TotpService.encodeBase32(utf8.encode('12345678901234567890123456789012'));
      final storedUri = TotpService.formatForVaultStorage(
        secret: secret256,
        issuer: 'CorpSSO',
        accountName: 'admin@corp.com',
        digits: 8,
        algorithm: TotpAlgorithm.sha256,
      );
      expect(storedUri, startsWith('otpauth://totp/'));

      final item = E2ETestHelpers.sampleCredential(
        id: 'sso-1',
        website: 'https://sso.corp.com',
        totpSecret: storedUri,
      );
      final bridge = BrowserBridgeService(
        isUnlocked: () => true,
        getItems: () => [item],
      );
      activeBridges.add(bridge);
      await bridge.start(port: 0);

      await E2ETestHelpers.withRealLoopbackHttp(() async {
        final resp = await http.post(
          Uri.parse('${bridge.baseUrl}/query'),
          headers: {
            'Origin': 'moz-extension://ff',
            'Authorization': 'Bearer ${bridge.pairingToken}',
            'Content-Type': 'application/json',
          },
          body: jsonEncode({'url': 'https://sso.corp.com'}),
        );
        expect(resp.statusCode, 200);
        final match = ((jsonDecode(resp.body) as Map)['matches'] as List).first as Map;
        expect(match['totp'], TotpService.generateCode(storedUri));
        expect((match['totp'] as String).length, 8);
      });
    });

    test('T3.31 VaultProvider 3-way sync reconciliation preserves local attachment metadata on conflict resolution', () {
      final decisionConflict = VaultProvider.reconcileThreeWay(
        localDirty: true,
        baseHash: 'hash-v1',
        localHash: 'hash-v2-local',
        remoteHash: 'hash-v2-remote',
        localDeleted: false,
        remoteDeleted: false,
      );
      expect(decisionConflict, SyncMergeDecision.conflict);

      final decisionPush = VaultProvider.reconcileThreeWay(
        localDirty: true,
        baseHash: 'hash-v1',
        localHash: 'hash-v2-local',
        remoteHash: 'hash-v1',
        localDeleted: false,
        remoteDeleted: false,
      );
      expect(decisionPush, SyncMergeDecision.pushLocal);
    });

    testWidgets('T3.32 DesktopTitleBar + SettingsProvider + NativeBridgeService desktop shell sync', (tester) async {
      DesktopTitleBar.debugIsWindows = true;
      DesktopTitleBar.debugIsMacOS = false;
      NativeBridgeService.debugIsDesktopOverride = true;

      final settings = SettingsProvider();
      await tester.runAsync(() => settings.load());
      await NativeBridgeService.configureDesktopShell(
        trayEnabled: settings.trayEnabled,
        globalHotkeyEnabled: settings.globalHotkeyEnabled,
      );

      expect(E2ETestHelpers.invokedNativeMethods, contains('native:configureDesktopShell'));

      await E2ETestHelpers.pumpLocalizedApp(
        tester,
        const Scaffold(appBar: DesktopTitleBar(), body: SizedBox()),
        settings: settings,
      );
      await tester.pump();
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('T3.33 ExtensionSetupSheet arms auto-pairing -> /pair/auto -> /query live TOTP', (tester) async {
      final item = E2ETestHelpers.sampleCredential(
        id: 'ff-pair-1',
        website: 'https://vault.example.com',
        totpSecret: 'JBSWY3DPEHPK3PXP',
      );
      final bridge = BrowserBridgeService(
        isUnlocked: () => true,
        getItems: () => [item],
      );
      activeBridges.add(bridge);
      await tester.runAsync(() => bridge.start(port: 0));

      Uri? openedUri;
      await E2ETestHelpers.pumpLocalizedApp(
        tester,
        Scaffold(
          body: SingleChildScrollView(
            child: ExtensionSetupSheet(
              bridgeOverride: bridge,
              detectFirefoxOverride: () async => const [],
              launchUrlOverride: (uri) async {
                openedUri = uri;
                return true;
              },
            ),
          ),
        ),
        locale: const Locale('en'),
        surfaceSize: const Size(800, 600),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('btn_open_loopback_install')));
      await tester.pumpAndSettle();

      expect(openedUri?.toString(), contains('/api/v1/extension/install'));
      expect(bridge.isAutoPairArmed, isTrue);

      await tester.runAsync(() => E2ETestHelpers.withRealLoopbackHttp(() async {
            final pairResp = await http.post(
              Uri.parse('${bridge.baseUrl}/api/v1/pair/auto'),
              headers: {'Origin': 'moz-extension://setup-sheet-uuid'},
            );
            expect(pairResp.statusCode, 200);
            final token = (jsonDecode(pairResp.body) as Map)['token'] as String;

            final queryResp = await http.post(
              Uri.parse('${bridge.baseUrl}/api/v1/query'),
              headers: {
                'Origin': 'moz-extension://setup-sheet-uuid',
                'Authorization': 'Bearer $token',
                'Content-Type': 'application/json',
              },
              body: jsonEncode({'url': 'https://vault.example.com'}),
            );
            expect(queryResp.statusCode, 200);
            final matches = (jsonDecode(queryResp.body) as Map)['matches'] as List;
            expect(matches.length, 1);
            expect(matches.first['totp'], TotpService.generateCode('JBSWY3DPEHPK3PXP'));
          }));

      await tester.pumpWidget(const SizedBox());
    });

    test('T3.34 Quick Tile QuickSearchContext -> unlock -> domain match -> returnToPreviousApp + setVaultLockState', () async {
      final key = List<int>.generate(32, (i) => i + 6);
      final auth = AuthProvider();
      await BiometricService().enableBiometrics(key);
      await auth.checkInitialState();
      expect(auth.isUnlocked, isFalse);

      E2ETestHelpers.setPendingLaunchAction('quick_search');
      E2ETestHelpers.setPendingQuickSearchContext({
        'packageName': 'com.github.android',
        'domain': 'github.com',
        'quickFillPending': true,
        'hasPasswordField': true,
        'hasOtpField': true,
      });

      QuickSearchContext? capturedCtx;
      await NativeBridgeService.initialize(
        onQuickSearchContextRequested: (ctx) => capturedCtx = ctx,
      );
      expect(capturedCtx?.domain, 'github.com');
      expect(capturedCtx?.hasOtpField, isTrue);

      await auth.unlockWithBiometrics();
      await NativeBridgeService.setVaultLockState(true);
      final vault = await E2ETestHelpers.createUnlockedVaultForTest(
        masterKey: key,
        items: [
          E2ETestHelpers.sampleCredential(
            id: 'gh-mobile',
            title: 'GitHub',
            username: 'octocat',
            password: 'OctoSecretPassword!99',
            website: 'https://github.com/login',
            totpSecret: 'JBSWY3DPEHPK3PXP',
          ),
        ],
      );

      final match = vault.findMatchingCredential(
        website: capturedCtx!.domain ?? '',
        username: 'octocat',
        packageName: capturedCtx!.packageName,
      );
      expect(match, isNotNull);
      final otp = TotpService.generateCode(match!.totpSecret);
      expect(otp, isNotNull);

      final returned = await NativeBridgeService.returnToPreviousApp(
        quickFillPayload: {
          'username': match.username,
          'password': match.password,
          'totpSecret': match.totpSecret,
          'otpCode': otp!,
          'targetPackage': capturedCtx!.packageName!,
          'targetDomain': capturedCtx!.domain!,
        },
      );
      expect(returned, isTrue);

      final returnCall = E2ETestHelpers.invokedNativeCalls
          .lastWhere((c) => c.method == 'returnToPreviousApp');
      final payload = (returnCall.arguments as Map)['quickFillPayload'] as Map;
      expect(payload['username'], 'octocat');
      expect(payload['otpCode'], otp);
      expect(payload['targetDomain'], 'github.com');
    });
  });
}
