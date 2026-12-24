// ignore_for_file: invalid_use_of_visible_for_testing_member
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:multipad/providers/auth_provider.dart';
import 'package:multipad/providers/settings_provider.dart';
import 'package:multipad/providers/vault_provider.dart';
import 'package:multipad/screens/auth_screen.dart';
import 'package:multipad/screens/settings_screen.dart';
import 'package:multipad/services/backup_service.dart';
import 'package:multipad/services/biometric_service.dart';
import 'package:multipad/services/browser_bridge_service.dart';
import 'package:multipad/services/crypto_service.dart';
import 'package:multipad/services/extension_installer_service.dart';
import 'package:multipad/services/native_bridge_service.dart';
import 'package:multipad/services/offline_storage_service.dart';
import 'package:multipad/services/totp_service.dart';
import 'package:multipad/services/update_service.dart';
import 'package:multipad/widgets/desktop_title_bar.dart';
import 'package:multipad/widgets/extension_setup_sheet.dart';
import 'package:multipad/widgets/pending_capture_dialog.dart';
import 'package:multipad/widgets/quick_search_dialog.dart';
import 'package:multipad/widgets/update_dialog.dart';

import 'test_helpers.dart';

class _StatusCodeHttpClient extends http.BaseClient {
  final int statusCode;
  final Uint8List body;
  _StatusCodeHttpClient(this.statusCode, this.body);

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    return http.StreamedResponse(
      Stream<List<int>>.value(body),
      statusCode,
      contentLength: body.length,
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

  // ===========================================================================
  // B-R2: Quick Tile, TOTP & Autofill Boundaries
  // ===========================================================================
  group('Tier 2 v1.5: B-R2 Quick Tile, TOTP & Autofill Boundaries', () {
    test('B-R2.1 TotpService rejects empty, malformed, and non-totp otpauth URIs safely', () {
      expect(TotpService.generateCode(''), isNull);
      expect(TotpService.generateCode('   '), isNull);
      expect(TotpService.generateCode('INVALID!1089'), isNull);
      expect(TotpService.parseOtpAuthUri('otpauth://hotp/Test?secret=JBSWY3DPEHPK3PXP'), isNull);
      expect(TotpService.parseOtpAuthUri('otpauth://totp/Test?secret='), isNull);
      expect(TotpService.generateCode('JBSWY3DPEHPK3PXP', period: 0), isNull);
    });

    test('B-R2.2 TotpService supports 4/6/8-digit codes and 60s custom period step boundaries', () {
      const secret = 'JBSWY3DPEHPK3PXP';
      final code4 = TotpService.generateCode(secret, digits: 4, period: 60, timeMs: 59000);
      final code4Same = TotpService.generateCode(secret, digits: 4, period: 60, timeMs: 1000);
      final code4Next = TotpService.generateCode(secret, digits: 4, period: 60, timeMs: 60000);

      expect(code4?.length, 4);
      expect(code4, code4Same);
      expect(code4Next, isNot(code4));

      final code8 = TotpService.generateCode(secret, digits: 8, period: 30, timeMs: 59000);
      expect(code8?.length, 8);
    });

    test('B-R2.3 TotpService.formatCode formats 6-digit, 8-digit, empty, and odd-length codes safely', () {
      expect(TotpService.formatCode('123456'), '123 456');
      expect(TotpService.formatCode('12345678'), '1234 5678');
      expect(TotpService.formatCode(''), '');
      expect(TotpService.formatCode('12345'), '12345');
    });

    test('B-R2.4 syncAutofillIndex excludes trashed items and non-credential item types', () async {
      final vault = await E2ETestHelpers.createUnlockedVaultForTest(
        masterKey: List<int>.generate(32, (i) => i + 1),
        items: [
          E2ETestHelpers.sampleCredential(id: 'active-1', title: 'Active'),
          E2ETestHelpers.sampleCredential(id: 'trash-1', title: 'Trash').copyWith(isTrash: true),
          E2ETestHelpers.sampleCard(id: 'card-1'),
          E2ETestHelpers.sampleFolder(id: 'folder-1').toVaultItem(),
        ],
      );

      await vault.syncAutofillIndex(true);
      expect(E2ETestHelpers.lastAutofillEntries.length, 1);
      expect(E2ETestHelpers.lastAutofillEntries.first['id'], 'active-1');
    });

    test('B-R2.5 processPendingAutofillCapture handles blank title & missing website gracefully', () async {
      final vault = await E2ETestHelpers.createUnlockedVaultForTest(
        masterKey: List<int>.generate(32, (i) => i + 2),
      );
      final saved = await vault.processPendingAutofillCapture(
        captured: {
          'packageName': 'com.vendor.app',
          'username': 'user@vendor.com',
          'password': 'VendorPassword!234',
        },
        updateExisting: false,
      );
      expect(saved.title, isNotEmpty);
      expect(saved.username, 'user@vendor.com');
    });

    test('B-R2.6 NativeBridgeService ignores unknown/empty pending launch actions', () async {
      E2ETestHelpers.setPendingLaunchAction('');
      var triggered = false;
      await NativeBridgeService.initialize(
        onQuickSearchRequested: () => triggered = true,
      );
      expect(triggered, isFalse);

      NativeBridgeService.resetForTesting();
      E2ETestHelpers.setPendingLaunchAction('unknown_action_xyz');
      await NativeBridgeService.initialize(
        onQuickSearchRequested: () => triggered = true,
      );
      expect(triggered, isFalse);
    });

    test('B-R2.7 QuickSearchContext.fromMap handles null/invalid/partial maps and returnToPreviousApp without payload', () async {
      expect(QuickSearchContext.fromMap(null), isNull);
      expect(QuickSearchContext.fromMap('invalid'), isNull);

      final empty = QuickSearchContext.fromMap(<String, dynamic>{});
      expect(empty, isNotNull);
      expect(empty!.packageName, isNull);
      expect(empty.domain, isNull);
      expect(empty.quickFillPending, isFalse);
      expect(empty.hasPasswordField, isFalse);
      expect(empty.hasOtpField, isFalse);

      final partial = QuickSearchContext.fromMap(<dynamic, dynamic>{
        'packageName': 'com.app',
        'hasOtpField': true,
      });
      expect(partial!.packageName, 'com.app');
      expect(partial.hasOtpField, isTrue);
      expect(partial.hasPasswordField, isFalse);
      expect(partial.toMap()['packageName'], 'com.app');

      final ok = await NativeBridgeService.returnToPreviousApp();
      expect(ok, isTrue);
      final call = E2ETestHelpers.invokedNativeCalls
          .lastWhere((c) => c.method == 'returnToPreviousApp');
      expect(call.arguments, isNull);
    });
  });

  // ===========================================================================
  // B-R3-Bridge: Real BrowserBridgeService Adversarial Boundaries
  // ===========================================================================
  group('Tier 2 v1.5: B-R3 Real BrowserBridgeService Boundaries', () {
    test('B-R3.1 BrowserBridgeService enforces exact 256KB body limit (accept <=256KB, 413 on >256KB)', () async {
      final bridge = BrowserBridgeService(
        isUnlocked: () => true,
        getItems: () => const [],
      );
      activeBridges.add(bridge);
      await bridge.start(port: 0);

      final exact256k = jsonEncode({
        'url': 'https://example.com',
        'pad': 'x' * (BrowserBridgeService.maxBodyBytes - 40),
      });
      expect(utf8.encode(exact256k).length, lessThanOrEqualTo(BrowserBridgeService.maxBodyBytes));

      await E2ETestHelpers.withRealLoopbackHttp(() async {
        final okResp = await http.post(
          Uri.parse('${bridge.baseUrl}/query'),
          headers: {
            'Origin': 'moz-extension://test-id',
            'Authorization': 'Bearer ${bridge.pairingToken}',
            'Content-Type': 'application/json',
          },
          body: exact256k,
        );
        expect(okResp.statusCode, 200);

        final overLimit = 'x' * (BrowserBridgeService.maxBodyBytes + 1);
        final errResp = await http.post(
          Uri.parse('${bridge.baseUrl}/query'),
          headers: {
            'Origin': 'moz-extension://test-id',
            'Authorization': 'Bearer ${bridge.pairingToken}',
            'Content-Type': 'application/json',
          },
          body: overLimit,
        );
        expect(errResp.statusCode, 413);
      });
    });

    test('B-R3.2 PSL eTLD+1 isolates multi-tenant platforms (github.io) and bare suffixes (co.uk)', () {
      expect(BrowserBridgeService.extractETldPlusOne('co.uk'), '');
      expect(BrowserBridgeService.extractETldPlusOne('login.amazon.co.uk'), 'amazon.co.uk');
      expect(BrowserBridgeService.isDomainMatch('https://login.amazon.co.uk', 'https://amazon.co.uk'), isTrue);
      expect(BrowserBridgeService.isDomainMatch('https://alice.github.io', 'https://bob.github.io'), isFalse);
      expect(BrowserBridgeService.isDomainMatch('https://127.0.0.1:8080', 'http://127.0.0.2:8080'), isFalse);
    });

    test('B-R3.3 /query with empty or scheme-only URL returns empty matches', () async {
      final bridge = BrowserBridgeService(
        isUnlocked: () => true,
        getItems: () => [E2ETestHelpers.sampleCredential()],
      );
      activeBridges.add(bridge);
      await bridge.start(port: 0);

      await E2ETestHelpers.withRealLoopbackHttp(() async {
        for (final rawUrl in ['', 'https://', 'http://']) {
          final resp = await http.post(
            Uri.parse('${bridge.baseUrl}/query'),
            headers: {
              'Origin': 'chrome-extension://ext-id',
              'Authorization': 'Bearer ${bridge.pairingToken}',
              'Content-Type': 'application/json',
            },
            body: jsonEncode({'url': rawUrl}),
          );
          expect(resp.statusCode, 200);
          expect((jsonDecode(resp.body) as Map)['matches'], isEmpty);
        }
      });
    });

    test('B-R3.4 /query returns 400 on malformed JSON and 404 on unknown routes', () async {
      final bridge = BrowserBridgeService(
        isUnlocked: () => true,
        getItems: () => const [],
      );
      activeBridges.add(bridge);
      await bridge.start(port: 0);

      await E2ETestHelpers.withRealLoopbackHttp(() async {
        final badJson = await http.post(
          Uri.parse('${bridge.baseUrl}/query'),
          headers: {
            'Origin': 'extension://safari-id',
            'Authorization': 'Bearer ${bridge.pairingToken}',
            'Content-Type': 'application/json',
          },
          body: '{not-valid-json',
        );
        expect(badJson.statusCode, 400);

        final notFound = await http.get(Uri.parse('${bridge.baseUrl}/api/v1/does-not-exist'));
        expect(notFound.statusCode, 404);
      });
    });

    test('B-R3.5 /pair enforces extension origin when no Bearer token provided', () async {
      final bridge = BrowserBridgeService(
        isUnlocked: () => true,
        getItems: () => const [],
        initialPairingCode: '112233',
      );
      activeBridges.add(bridge);
      await bridge.start(port: 0);

      await E2ETestHelpers.withRealLoopbackHttp(() async {
        // Missing Origin header and no Bearer -> 403 Forbidden
        final noOrigin = await http.post(
          Uri.parse('${bridge.baseUrl}/pair'),
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode({'pin': '112233'}),
        );
        expect(noOrigin.statusCode, 403);
      });
    });

    test('B-R3.6 /query excludes trashed and deleted credentials even on exact domain match', () async {
      final bridge = BrowserBridgeService(
        isUnlocked: () => true,
        getItems: () => [
          E2ETestHelpers.sampleCredential(
            id: 'trashed',
            website: 'https://github.com',
          ).copyWith(isTrash: true),
          E2ETestHelpers.sampleCredential(
            id: 'deleted',
            website: 'https://github.com',
          ).copyWith(isDeleted: true),
        ],
      );
      activeBridges.add(bridge);
      await bridge.start(port: 0);

      await E2ETestHelpers.withRealLoopbackHttp(() async {
        final resp = await http.post(
          Uri.parse('${bridge.baseUrl}/query'),
          headers: {
            'Origin': 'moz-extension://test',
            'Authorization': 'Bearer ${bridge.pairingToken}',
            'Content-Type': 'application/json',
          },
          body: jsonEncode({'url': 'https://github.com/login'}),
        );
        expect(resp.statusCode, 200);
        expect((jsonDecode(resp.body) as Map)['matches'], isEmpty);
      });
    });

    test('B-R3.7 /pair/auto rejects non-extension Origin (403), disarmed/expired TTL (401) & replay (401)', () async {
      final bridge = BrowserBridgeService(
        isUnlocked: () => true,
        getItems: () => const [],
      );
      activeBridges.add(bridge);
      await bridge.start(port: 0);

      await E2ETestHelpers.withRealLoopbackHttp(() async {
        // Non-extension origin rejected even when armed
        bridge.armAutoPairing();
        final badOrigin = await http.post(
          Uri.parse('${bridge.baseUrl}/pair/auto'),
          headers: {'Origin': 'https://attacker.example'},
        );
        expect(badOrigin.statusCode, 403);

        // Missing origin rejected
        final noOrigin = await http.post(Uri.parse('${bridge.baseUrl}/pair/auto'));
        expect(noOrigin.statusCode, 403);

        // Expired TTL rejected with 401
        bridge.armAutoPairing(ttl: Duration.zero);
        await Future<void>.delayed(const Duration(milliseconds: 5));
        final expired = await http.post(
          Uri.parse('${bridge.baseUrl}/pair/auto'),
          headers: {'Origin': 'moz-extension://ff-ttl'},
        );
        expect(expired.statusCode, 401);

        // Single-use replay rejected with 401
        bridge.armAutoPairing(ttl: const Duration(minutes: 2));
        final first = await http.post(
          Uri.parse('${bridge.baseUrl}/pair/auto'),
          headers: {'Origin': 'moz-extension://ff-ttl'},
        );
        expect(first.statusCode, 200);

        final replay = await http.post(
          Uri.parse('${bridge.baseUrl}/pair/auto'),
          headers: {'Origin': 'moz-extension://ff-ttl'},
        );
        expect(replay.statusCode, 401);
      });
    });

    test('B-R3.8 ExtensionInstallerService.buildMergedPolicyJson handles corrupt JSON & Windows/POSIX Uri.file', () {
      final winJson = ExtensionInstallerService.buildMergedPolicyJson(
        xpiPath: r'C:\Program Files\MultiPad\extension\multipad-firefox.xpi',
        existingJson: '{not-valid-json',
        disableSignatureCheckForUnlisted: false,
      );
      final winParsed = jsonDecode(winJson) as Map<String, dynamic>;
      expect(
        winParsed['policies']['ExtensionSettings'][ExtensionInstallerService.extensionId]['install_url'],
        'file:///C:/Program%20Files/MultiPad/extension/multipad-firefox.xpi',
      );
      expect(winParsed['policies'].containsKey('Preferences'), isFalse);

      final macJson = ExtensionInstallerService.buildMergedPolicyJson(
        xpiPath: '/Applications/MultiPad.app/Contents/Resources/extension/multipad-firefox.xpi',
        existingJson: jsonEncode({
          'policies': {'DisablePocket': true}
        }),
        disableSignatureCheckForUnlisted: true,
      );
      final macParsed = jsonDecode(macJson) as Map<String, dynamic>;
      expect(macParsed['policies']['DisablePocket'], isTrue);
      // S9 hardening: never globally disable Firefox extension signature checks
      expect(
        (macParsed['policies']['Preferences'] as Map?)
                ?.containsKey('xpinstall.signatures.required') ??
            false,
        isFalse,
      );
    });
  });

  // ===========================================================================
  // B-R3-Updater: UpdateService Version & Checksum Boundaries
  // ===========================================================================
  group('Tier 2 v1.5: B-R3 UpdateService Boundaries', () {
    test('B-R3-U.1 isVersionNewer handles multi-digit segments and equal/downgrade versions', () {
      expect(UpdateService.isVersionNewer('1.5.0', '1.4.1'), isTrue);
      expect(UpdateService.isVersionNewer('1.10.0', '1.9.9'), isTrue);
      expect(UpdateService.isVersionNewer('2.0.0', '1.99.99'), isTrue);
      expect(UpdateService.isVersionNewer('1.5.0', '1.5.0'), isFalse);
      expect(UpdateService.isVersionNewer('1.4.1', '1.5.0'), isFalse);
    });

    test('B-R3-U.2 parseSha256Sums normalizes binary * markers, paths, uppercase, and ignores invalid lines', () {
      const raw = '''
# comment line
ABCDEF0123456789ABCDEF0123456789ABCDEF0123456789ABCDEF0123456789 *dist/MultiPad-Windows-Setup.exe
0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef  MultiPad-Android.apk
short_invalid_hash  bad.zip
''';
      final parsed = UpdateService.parseSha256Sums(raw);
      expect(parsed.length, 2);
      expect(
        parsed['MultiPad-Windows-Setup.exe'],
        'abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789',
      );
      expect(
        parsed['MultiPad-Android.apk'],
        '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef',
      );
      expect(parsed.containsKey('bad.zip'), isFalse);
    });

    test('B-R3-U.3 downloadAndInstall throws on HTTP 404/500 and rejects 0-byte payload against SHA-256', () async {
      final tmpDir = E2ETestHelpers.ensureTestTempDir();
      final asset = ReleaseAsset(
        name: 'MultiPad-macOS.dmg',
        downloadUrl: 'https://example.invalid/missing.dmg',
        size: 100,
        expectedSha256: 'a' * 64,
      );

      await expectLater(
        () => UpdateService.downloadAndInstall(
          asset,
          httpClient: _StatusCodeHttpClient(404, Uint8List(0)),
          tempDirProvider: () async => tmpDir,
          installImmediately: false,
        ),
        throwsException,
      );

      await expectLater(
        () => UpdateService.downloadAndInstall(
          asset,
          httpClient: _StatusCodeHttpClient(200, Uint8List(0)),
          tempDirProvider: () async => tmpDir,
          installImmediately: false,
        ),
        throwsException,
      );
    });

    test('B-R3-U.4 getMacOsAppBundlePath resolves .app ancestor and falls back cleanly', () {
      expect(
        UpdateService.getMacOsAppBundlePath(
          executablePath: '/Users/dev/Applications/MultiPad.app/Contents/MacOS/multipad',
        ),
        '/Users/dev/Applications/MultiPad.app',
      );
      expect(
        UpdateService.getMacOsAppBundlePath(executablePath: '/usr/bin/multipad'),
        '/Applications/MultiPad.app',
      );
    });

    test('B-R3-U.5 UpdateInfo.platformAsset returns null when assets list is empty', () {
      final info = UpdateInfo(
        hasUpdate: false,
        currentVersion: 'v1.5.0',
        latestVersion: 'v1.5.0',
        releaseNotes: '',
        htmlUrl: 'https://github.com/Wyclaew/multipad',
        assets: const [],
      );
      expect(info.platformAsset, isNull);
    });
  });

  // ===========================================================================
  // B-R4-Attachments: Zero-Knowledge Attachments, Backup & Re-Key Boundaries
  // ===========================================================================
  group('Tier 2 v1.5: B-R4 Attachments & Backup Boundaries', () {
    test('B-R4.1 0-byte attachment encrypts and decrypts back to empty Uint8List', () async {
      final vault = await E2ETestHelpers.createUnlockedVaultForTest(
        masterKey: List<int>.generate(32, (i) => i + 5),
      );
      final meta = await vault.encryptAndStoreAttachment(
        itemId: 'empty-att-item',
        fileName: 'empty.txt',
        mimeType: 'text/plain',
        bytes: Uint8List(0),
      );
      expect(meta.sizeBytes, 0);
      final dec = await vault.loadDecryptedAttachment(meta.id);
      expect(dec, isNotNull);
      expect(dec!.length, 0);
    });

    test('B-R4.2 1 MB binary attachment encrypts, stores, and decrypts byte-for-byte intact', () async {
      final vault = await E2ETestHelpers.createUnlockedVaultForTest(
        masterKey: List<int>.generate(32, (i) => i + 9),
      );
      final large = Uint8List.fromList(List<int>.generate(1024 * 1024, (i) => (i * 31) & 0xFF));
      final meta = await vault.encryptAndStoreAttachment(
        itemId: 'large-att-item',
        fileName: 'keyfile.bin',
        mimeType: 'application/octet-stream',
        bytes: large,
      );
      final dec = await vault.loadDecryptedAttachment(meta.id);
      expect(dec, equals(large));
    });

    test('B-R4.3 corrupted attachment MAC in SQLite returns null safely on decrypt', () async {
      final vault = await E2ETestHelpers.createUnlockedVaultForTest(
        masterKey: List<int>.generate(32, (i) => i + 13),
      );
      final meta = await vault.encryptAndStoreAttachment(
        itemId: 'tamper-item',
        fileName: 'secret.txt',
        mimeType: 'text/plain',
        bytes: Uint8List.fromList(utf8.encode('secret')),
      );

      final row = await OfflineStorageService.loadAttachmentById(meta.id);
      await OfflineStorageService.upsertAttachment({
        ...row!,
        'mac': base64Encode(List<int>.filled(16, 0xAA)),
      });

      final dec = await vault.loadDecryptedAttachment(meta.id);
      expect(dec, isNull);
    });

    test('B-R4.4 BackupService rejects wrong password, wrong format header, and malformed JSON', () async {
      final backup = BackupService(CryptoService());
      final exported = await backup.exportEncryptedBackup(
        items: [E2ETestHelpers.sampleCredential()],
        backupPassword: 'CorrectPassword!2026',
        useArgon2id: false,
      );

      await expectLater(
        () => backup.importEncryptedBackup(
          backupString: exported,
          backupPassword: 'WrongPassword!2026',
        ),
        throwsException,
      );

      await expectLater(
        () => backup.importEncryptedBackup(
          backupString: jsonEncode({'format': 'other_app_v1'}),
          backupPassword: 'CorrectPassword!2026',
        ),
        throwsException,
      );

      await expectLater(
        () => backup.importEncryptedBackup(
          backupString: '{corrupt-json',
          backupPassword: 'CorrectPassword!2026',
        ),
        throwsFormatException,
      );
    });

    test('B-R4.5 reEncryptAllWithNewKey is blocked in duress mode', () async {
      final vault = await E2ETestHelpers.createUnlockedVaultForTest(
        masterKey: List<int>.generate(32, (i) => i + 1),
        isDuressMode: true,
      );
      await expectLater(
        () => vault.reEncryptAllWithNewKey(List<int>.generate(32, (i) => i + 2)),
        throwsException,
      );
    });

    test('B-R4.6 reEncryptAllWithNewKey aborts atomically when an attachment fails decryption', () async {
      final oldKey = List<int>.generate(32, (i) => i + 17);
      final newKey = List<int>.generate(32, (i) => i + 99);
      final vault = await E2ETestHelpers.createUnlockedVaultForTest(masterKey: oldKey);

      final item = E2ETestHelpers.sampleCredential(id: 'atomic-1', title: 'Atomic Test');
      await vault.saveItem(item);

      // Insert an attachment encrypted with an incompatible key (corrupt/un-decryptable under oldKey)
      final foreignEnc = await CryptoService().encryptBytes(
        Uint8List.fromList([1, 2, 3]),
        List<int>.generate(32, (i) => 250 - i),
      );
      await OfflineStorageService.upsertAttachment({
        'id': 'bad-att-1',
        'item_id': 'atomic-1',
        'file_name': 'corrupt.bin',
        'mime_type': 'application/octet-stream',
        'size_bytes': 3,
        'sha256': '0' * 64,
        'ciphertext': foreignEnc.ciphertext,
        'iv': foreignEnc.iv,
        'mac': foreignEnc.mac,
        'created_at': DateTime.now().toUtc().toIso8601String(),
      });

      await expectLater(
        () => vault.reEncryptAllWithNewKey(newKey),
        throwsException,
        reason: 'Atomic re-encryption must fail cleanly instead of silently skipping un-decryptable attachments.',
      );
    });
  });

  // ===========================================================================
  // B-UI: Responsive Overflow Boundaries (320x568 & 1440x900, TR & EN)
  // ===========================================================================
  group('Tier 2 v1.5: B-UI Responsive Layout Boundaries', () {
    testWidgets('B-UI.1 QuickSearchDialog at extreme narrow 320x568 Turkish has zero overflow', (tester) async {
      final auth = AuthProvider();
      final vault = VaultProvider();
      await tester.runAsync(() async {
        await BiometricService().enableBiometrics(List<int>.generate(32, (i) => i + 1));
        await auth.unlockWithBiometrics();
      });
      vault.setItemsForTesting([E2ETestHelpers.sampleCredential()]);

      await E2ETestHelpers.pumpLocalizedApp(
        tester,
        const Scaffold(body: QuickSearchDialog()),
        locale: const Locale('tr'),
        surfaceSize: const Size(320, 568),
        auth: auth,
        vault: vault,
        settings: SettingsProvider(),
      );
      await tester.pump();

      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('B-UI.2 QuickSearchDialog at 1440x900 with 120-char title/username has zero overflow', (tester) async {
      final auth = AuthProvider();
      final vault = VaultProvider();
      await tester.runAsync(() async {
        await BiometricService().enableBiometrics(List<int>.generate(32, (i) => i + 1));
        await auth.unlockWithBiometrics();
      });
      vault.setItemsForTesting([
        E2ETestHelpers.sampleCredential(
          title: 'LongTitle_' * 12,
          username: 'longuser_' * 12,
        ),
      ]);

      await E2ETestHelpers.pumpLocalizedApp(
        tester,
        const Scaffold(body: QuickSearchDialog()),
        locale: const Locale('en'),
        surfaceSize: const Size(1440, 900),
        auth: auth,
        vault: vault,
        settings: SettingsProvider(),
      );
      await tester.pump();

      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('B-UI.3 PendingCaptureDialog at 320x568 Turkish with long domain & package has zero overflow', (tester) async {
      final vault = VaultProvider();

      await E2ETestHelpers.pumpLocalizedApp(
        tester,
        const Scaffold(
          body: PendingCaptureDialog(
            isBottomSheet: true,
            captured: {
              'title': 'Kurumsal Hesap Çok Uzun Başlık Denemesi',
              'website': 'https://auth.sub.enterprise.example.com/oauth2/authorize',
              'packageName': 'com.enterprise.mobile.authenticator.production',
              'username': 'kurumsal.kullanici@enterprise.example.com',
              'password': 'VeryLongCapturedPassword!2026',
            },
          ),
        ),
        locale: const Locale('tr'),
        surfaceSize: const Size(320, 568),
        vault: vault,
      );
      await tester.pump();

      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('B-UI.4 UpdateDialog at 320x568 Turkish renders without layout overflow', (tester) async {
      final info = UpdateInfo(
        hasUpdate: true,
        currentVersion: 'v1.4.1',
        latestVersion: 'v1.5.0',
        releaseNotes: 'Uzun sürüm notları satırı ' * 20,
        htmlUrl: 'https://github.com/Wyclaew/multipad',
        assets: [
          ReleaseAsset(
            name: 'MultiPad-Android.apk',
            downloadUrl: 'https://example.invalid/app.apk',
            size: 25 * 1024 * 1024,
            expectedSha256: 'a' * 64,
          ),
        ],
      );

      await E2ETestHelpers.pumpLocalizedApp(
        tester,
        Scaffold(body: UpdateDialog(info: info)),
        locale: const Locale('tr'),
        surfaceSize: const Size(320, 568),
      );
      await tester.pump();

      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('B-UI.5 DesktopTitleBar Windows mode at 320x568 narrow width renders without overflow', (tester) async {
      DesktopTitleBar.debugIsWindows = true;
      DesktopTitleBar.debugIsMacOS = false;
      NativeBridgeService.debugIsDesktopOverride = true;

      await E2ETestHelpers.pumpLocalizedApp(
        tester,
        const Scaffold(appBar: DesktopTitleBar(), body: SizedBox()),
        surfaceSize: const Size(320, 568),
      );
      await tester.pump();

      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('B-UI.6 ExtensionSetupSheet renders without overflow at 360x640 and 800x600 in TR & EN', (tester) async {
      final bridge = BrowserBridgeService(
        isUnlocked: () => true,
        getItems: () => const [],
        initialPairingCode: '654321',
      );
      activeBridges.add(bridge);
      await tester.runAsync(() => bridge.start(port: 0));

      for (final size in [const Size(360, 640), const Size(800, 600)]) {
        for (final locale in [const Locale('tr'), const Locale('en')]) {
          await E2ETestHelpers.pumpLocalizedApp(
            tester,
            Scaffold(
              body: SingleChildScrollView(
                child: ExtensionSetupSheet(
                  bridgeOverride: bridge,
                  detectFirefoxOverride: () async => const [],
                ),
              ),
            ),
            locale: locale,
            surfaceSize: size,
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox());
        }
      }
    });

    testWidgets('B-UI.7 AuthScreen & SettingsScreen render cleanly at 360x640 and 800x600 in TR & EN', (tester) async {
      final auth = AuthProvider();
      await tester.runAsync(() => auth.checkInitialState());
      final vault = VaultProvider();
      final settings = SettingsProvider();

      for (final size in [const Size(360, 640), const Size(800, 600)]) {
        for (final locale in [const Locale('tr'), const Locale('en')]) {
          await E2ETestHelpers.pumpLocalizedApp(
            tester,
            const AuthScreen(),
            locale: locale,
            surfaceSize: size,
            auth: auth,
            vault: vault,
            settings: settings,
          );
          await tester.pump();
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox());

          await E2ETestHelpers.pumpLocalizedApp(
            tester,
            const SettingsScreen(),
            locale: locale,
            surfaceSize: size,
            auth: auth,
            vault: vault,
            settings: settings,
          );
          await tester.pump();
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox());
        }
      }
    });
  });
}
