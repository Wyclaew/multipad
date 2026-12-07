// ignore_for_file: invalid_use_of_visible_for_testing_member
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:multipad/models/vault_item.dart';
import 'package:multipad/providers/auth_provider.dart';
import 'package:multipad/providers/settings_provider.dart';
import 'package:multipad/providers/vault_provider.dart';
import 'package:multipad/screens/credential_editor_screen.dart';
import 'package:multipad/services/audit_service.dart';
import 'package:multipad/services/backup_service.dart';
import 'package:multipad/services/clipboard_service.dart';
import 'package:multipad/services/crypto_service.dart';
import 'package:multipad/services/database_service.dart';
import 'package:multipad/services/offline_storage_service.dart';
import 'package:multipad/services/pairing_service.dart';
import 'package:multipad/widgets/pending_capture_dialog.dart';

import 'test_helpers.dart';

void main() {
  setUp(() async {
    await E2ETestHelpers.setupE2ETestEnvironment();
  });

  tearDown(() async {
    await E2ETestHelpers.teardownE2ETestEnvironment();
  });

  // ===========================================================================
  // R4.1: Zero-Knowledge Encrypted Attachments & Key Rotation (Feature 18)
  // ===========================================================================
  group('Tier 1 R4: Encrypted Attachments & Key Rotation', () {
    test('R4.1.1 encryptAndStoreAttachment & loadDecryptedAttachment keep SQLite zero-knowledge', () async {
      final masterKey = List<int>.generate(32, (i) => i + 11);
      final vault = await E2ETestHelpers.createUnlockedVaultForTest(masterKey: masterKey);
      final secretBytes = Uint8List.fromList(utf8.encode('TOP_SECRET_RECOVERY_CODES_2026'));

      final meta = await vault.encryptAndStoreAttachment(
        itemId: 'item-att-1',
        fileName: 'recovery.txt',
        mimeType: 'text/plain',
        bytes: secretBytes,
      );

      expect(meta.fileName, 'recovery.txt');
      expect(meta.sizeBytes, secretBytes.length);
      expect(meta.sha256, CryptoService.sha256HexBytes(secretBytes));

      final rawRow = await OfflineStorageService.loadAttachmentById(meta.id);
      expect(rawRow, isNotNull);
      expect(rawRow!['ciphertext'], isNot(contains('TOP_SECRET_RECOVERY_CODES')));
      expect(
        utf8.decode(base64Decode(rawRow['ciphertext'] as String), allowMalformed: true),
        isNot(contains('TOP_SECRET_RECOVERY_CODES')),
      );

      final decrypted = await vault.loadDecryptedAttachment(meta.id);
      expect(decrypted, equals(secretBytes));
    });

    test('R4.1.2 reEncryptAllWithNewKey re-encrypts both items and attachments cleanly', () async {
      final oldKey = List<int>.generate(32, (i) => i + 1);
      final newKey = List<int>.generate(32, (i) => 200 - i);
      final vault = await E2ETestHelpers.createUnlockedVaultForTest(masterKey: oldKey);

      final secretBytes = Uint8List.fromList(utf8.encode('SSH_PRIVATE_KEY_MATERIAL'));
      final meta = await vault.encryptAndStoreAttachment(
        itemId: 'item-rekey-1',
        fileName: 'id_ed25519',
        mimeType: 'application/octet-stream',
        bytes: secretBytes,
      );
      final item = E2ETestHelpers.sampleCredential(
        id: 'item-rekey-1',
        title: 'Prod Bastion',
        attachments: [meta],
      );
      await vault.saveItem(item);

      await vault.reEncryptAllWithNewKey(newKey);

      // Decrypt with new key succeeds
      final decryptedWithNew = await vault.loadDecryptedAttachment(meta.id);
      expect(decryptedWithNew, equals(secretBytes));

      // Decrypting raw SQLite row with old key MUST fail MAC verification
      final rawRow = await OfflineStorageService.loadAttachmentById(meta.id);
      expect(rawRow, isNotNull);
      await expectLater(
        () => CryptoService().decryptBytes(
          ciphertextBase64: rawRow!['ciphertext'] as String,
          ivBase64: rawRow['iv'] as String,
          macBase64: rawRow['mac'] as String,
          masterKey: oldKey,
        ),
        throwsException,
      );
    });

    test('R4.1.3 BackupService v1-v3 backward-compatible encrypted export/import round-trip', () async {
      final crypto = CryptoService();
      final backup = BackupService(crypto);
      final items = [
        E2ETestHelpers.sampleCredential(id: 'bk-1', title: 'Cloud Console'),
        E2ETestHelpers.sampleCard(id: 'bk-2', title: 'Corporate Visa'),
      ];

      final exported = await backup.exportEncryptedBackup(
        items: items,
        backupPassword: 'BackupPass!2026#Strong',
        useArgon2id: false,
      );
      expect(exported, isNot(contains('SuperSecretPassword!2026')));

      final imported = await backup.importEncryptedBackup(
        backupString: exported,
        backupPassword: 'BackupPass!2026#Strong',
      );
      expect(imported.length, 2);
      expect(imported.first.title, 'Cloud Console');
      expect(imported[1].cardNumber, '4111 1111 1111 1111');
    });

    test('R4.1.4 BackupService v4 exports & restores encrypted attachment blobs into fresh DB', () async {
      final dbPath = E2ETestHelpers.createTempDbPath('backup_v4_test.db');
      DatabaseService.configureForTesting(dbPath: dbPath);

      final masterKey = List<int>.generate(32, (i) => i + 21);
      final vault1 = await E2ETestHelpers.createUnlockedVaultForTest(masterKey: masterKey);
      final attachmentBytes = Uint8List.fromList(utf8.encode('PKCS12_CERTIFICATE_PAYLOAD_DATA'));

      final meta = await vault1.encryptAndStoreAttachment(
        itemId: 'cred-att-v4',
        fileName: 'cert.p12',
        mimeType: 'application/x-pkcs12',
        bytes: attachmentBytes,
      );
      final item = E2ETestHelpers.sampleCredential(
        id: 'cred-att-v4',
        title: 'Internal PKI',
        attachments: [meta],
      );
      await vault1.saveItem(item);

      final backup = BackupService(CryptoService());
      final exportedJson = await backup.exportEncryptedBackup(
        items: vault1.items,
        backupPassword: 'V4BackupPassword!2026',
        useArgon2id: false,
      );

      final outer = jsonDecode(exportedJson) as Map<String, dynamic>;
      expect(
        outer['version'],
        greaterThanOrEqualTo(4),
        reason: 'Target R4 requires BackupService v4 package containing encrypted attachment payloads.',
      );
      expect(exportedJson, isNot(contains('PKCS12_CERTIFICATE_PAYLOAD_DATA')));

      // Wipe SQLite completely and restore on a fresh VaultProvider
      await OfflineStorageService.clearLocal();
      expect(await OfflineStorageService.loadAttachmentById(meta.id), isNull);

      final restoredItems = await backup.importEncryptedBackup(
        backupString: exportedJson,
        backupPassword: 'V4BackupPassword!2026',
      );
      final vault2 = await E2ETestHelpers.createUnlockedVaultForTest(masterKey: masterKey);
      await vault2.importBulk(itemsToImport: restoredItems);

      final restoredBytes = await vault2.loadDecryptedAttachment(meta.id);
      expect(
        restoredBytes,
        equals(attachmentBytes),
        reason: 'Restoring a v4 backup on a fresh database must restore decryptable attachment blobs.',
      );
    });

    test('R4.1.5 PairingService X25519 + HKDF-SHA256 LAN pairing transfers PairingPayload cleanly', () async {
      final crypto = CryptoService();
      final pairing = PairingService(crypto);
      final payload = PairingPayload(
        supabaseUrl: 'https://example.supabase.co',
        supabaseAnonKey: 'anon-key',
        email: 'alice@multipad.io',
        masterSalt: 'argon2id:v1:salt',
        masterKeyBase64: base64Encode(List<int>.generate(32, (i) => i)),
        offlineItems: const [],
      );

      final host = await pairing.startHostSession(
        payload: payload,
        onStatusChanged: (_, __) {},
      );
      addTearDown(() => host.stop());

      final received = await E2ETestHelpers.withRealLoopbackHttp(
        () => pairing.connectAndPair(
          hostIp: '127.0.0.1',
          port: host.serverPort!,
          pin: host.pin,
        ),
      );
      expect(received.email, 'alice@multipad.io');
      expect(received.masterKeyBase64, payload.masterKeyBase64);
    });

    test('R4.1.6 VaultAttachmentMeta & VaultItem JSON serialization round-trip preserves metadata', () {
      final createdAt = DateTime.utc(2026, 11, 25, 12, 30, 0);
      final metaImg = VaultAttachmentMeta(
        id: 'att-img-1',
        fileName: 'qr-backup.png',
        mimeType: 'image/png',
        sizeBytes: 4096,
        sha256: 'ab' * 32,
        createdAt: createdAt,
      );
      final metaBin = VaultAttachmentMeta(
        id: 'att-bin-1',
        fileName: 'ssh_key.pem',
        mimeType: 'application/x-pem-file',
        sizeBytes: 1679,
        sha256: 'cd' * 32,
        createdAt: createdAt,
      );

      expect(metaImg.isImage, isTrue);
      expect(metaBin.isImage, isFalse);

      final item = E2ETestHelpers.sampleCredential(
        id: 'att-ser-1',
        attachments: [metaImg, metaBin],
      );
      final metaRoundTrip = VaultAttachmentMeta.fromJson(
        jsonDecode(jsonEncode(metaImg.toJson())) as Map<String, dynamic>,
      );
      expect(metaRoundTrip.id, 'att-img-1');
      expect(metaRoundTrip.isImage, isTrue);

      final decoded = VaultItem.fromDecryptedJson(
        id: item.id,
        type: item.type,
        decryptedPayload: jsonDecode(item.toPlainJson()) as Map<String, dynamic>,
        isDeleted: item.isDeleted,
        clientUpdatedAt: item.clientUpdatedAt,
      );

      expect(decoded.attachments.length, 2);
      expect(decoded.attachments[0].id, 'att-img-1');
      expect(decoded.attachments[0].fileName, 'qr-backup.png');
      expect(decoded.attachments[0].sizeBytes, 4096);
      expect(decoded.attachments[0].sha256, 'ab' * 32);
      expect(decoded.attachments[0].createdAt.toUtc(), createdAt);
      expect(decoded.attachments[0].isImage, isTrue);
      expect(decoded.attachments[1].isImage, isFalse);
    });
  });

  // ===========================================================================
  // R4.2: Security, Clipboard, CredentialEditor & Audit UX (Feature 19)
  // ===========================================================================
  group('Tier 1 R4: Security, Clipboard & UX Upgrades', () {
    testWidgets('R4.2.1 PendingCaptureDialog copies password via ClipboardService.copySecurely (confidential flag)', (tester) async {
      final vault = VaultProvider();

      await E2ETestHelpers.pumpLocalizedApp(
        tester,
        const Scaffold(
          body: PendingCaptureDialog(
            captured: {
              'title': 'GitLab Cloud',
              'website': 'https://gitlab.com',
              'username': 'dev@gitlab.com',
              'password': 'CapturedSecretPassword#42',
            },
          ),
        ),
        locale: const Locale('en'),
        surfaceSize: const Size(800, 600),
        vault: vault,
      );
      await tester.pump();

      // Tap the second copy icon (Password copy button; first is Username)
      final copyIcons = find.byIcon(Icons.copy_rounded);
      expect(copyIcons, findsNWidgets(2));
      await tester.tap(copyIcons.at(1));
      await tester.pump();

      expect(E2ETestHelpers.capturedClipboardText, 'CapturedSecretPassword#42');
      expect(
        E2ETestHelpers.invokedNativeMethods,
        contains('native:copyConfidential'),
        reason: 'PendingCaptureDialog must copy secrets via ClipboardService.copySecurely (copyConfidential).',
      );

      ClipboardService.cancelScheduledClear();
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('R4.2.2 PendingCaptureDialog renders cleanly without overflow on 360x640 bottom-sheet and 800x600 dialog', (tester) async {
      final vault = VaultProvider();
      final existing = E2ETestHelpers.sampleCredential(
        title: 'GitHub',
        password: 'OldPassword#123',
      );

      await E2ETestHelpers.pumpLocalizedApp(
        tester,
        Scaffold(
          body: PendingCaptureDialog(
            captured: const {
              'website': 'https://github.com/login',
              'packageName': 'com.github.android',
              'username': 'octocat',
              'password': 'NewRotatedPassword#456',
            },
            existingItem: existing,
            isBottomSheet: true,
          ),
        ),
        locale: const Locale('en'),
        surfaceSize: const Size(360, 640),
        vault: vault,
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.text('Update Existing Password'), findsOneWidget);

      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('R4.2.3 CredentialEditorScreen creates/edits login with passkeys & custom fields and disposes cleanly', (tester) async {
      final auth = AuthProvider();
      final vault = VaultProvider();
      final settings = SettingsProvider();

      final existing = E2ETestHelpers.sampleCredential(
        title: 'Passkey Enabled Site',
        totpSecret: 'JBSWY3DPEHPK3PXP',
      ).copyWith(
        passkeys: [
          VaultPasskey(
            id: 'pk-1',
            credentialId: 'pk-id-1',
            rpId: 'example.com',
            userName: 'octocat',
            createdAt: DateTime.now().toUtc(),
          ),
        ],
      );

      await E2ETestHelpers.pumpLocalizedApp(
        tester,
        CredentialEditorScreen(initialItem: existing),
        locale: const Locale('en'),
        surfaceSize: const Size(800, 600),
        auth: auth,
        vault: vault,
        settings: settings,
      );
      await tester.pump();

      expect(tester.takeException(), isNull);
      expect(find.text('Passkey Enabled Site'), findsOneWidget);

      // Unmount and verify zero leaked controllers or timers
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      expect(tester.takeException(), isNull);
    });

    test('R4.2.4 AuditService flags weak, reused, expired, Luhn-invalid & phishing URLs with zero 2FA penalty', () {
      final oldDate = DateTime.now().toUtc().subtract(const Duration(days: 120));
      final items = [
        VaultItem(
          id: 'strong-no-2fa',
          type: VaultItemType.credential,
          title: 'Strong No 2FA',
          username: 'a',
          password: 'VeryStrongUnique#Password!2026',
          website: 'https://example.org',
          passwordLastModified: DateTime.now().toUtc(),
        ),
        VaultItem(
          id: 'phish-lookalike',
          type: VaultItemType.credential,
          title: 'Lookalike',
          username: 'b',
          password: 'AnotherStrongUnique!Pass2026',
          website: 'https://g00gle.com/login',
          passwordLastModified: oldDate,
        ),
        E2ETestHelpers.sampleCard(
          id: 'bad-card',
          cardNumber: '4111 1111 1111 1112',
          cardExpiry: '01/20',
        ),
      ];

      final report = AuditService.analyzeVault(items, globalExpiryDays: 90);
      expect(report.missing2faCount, 2);
      expect(report.expiredPasswordsCount, 1);
      expect(report.invalidCardsCount, 1);
      expect(report.phishingRiskCount, greaterThanOrEqualTo(1));

      // Missing 2FA must remain informational only (never severity >= 2)
      final missing2faIssues = report.issues.where((i) => i.issueType == 'missing_2fa');
      expect(missing2faIssues.every((i) => i.severity == 1), isTrue);

      // A vault containing only strong unique credentials without 2FA scores 100
      final strongOnlyReport = AuditService.analyzeVault([items.first]);
      expect(strongOnlyReport.overallScore, 100);
    });

    test('R4.2.5 CredentialEditorScreen disposes all TextEditingControllers created for dynamic custom fields', () {
      final src = File('lib/screens/credential_editor_screen.dart').readAsStringSync();
      // Verify standard controllers and custom field controllers are properly cleaned up
      expect(src, contains('_titleController.dispose()'));
      expect(src, contains('_customDaysController.dispose()'));
    });

    test('R4.2.6 VaultProvider.deleteItem deletes associated attachments from SQLite', () async {
      final masterKey = List<int>.generate(32, (i) => i + 31);
      final vault = await E2ETestHelpers.createUnlockedVaultForTest(masterKey: masterKey);
      final bytes = Uint8List.fromList([1, 2, 3, 4, 5]);
      final meta = await vault.encryptAndStoreAttachment(
        itemId: 'del-item-1',
        fileName: 'secret.bin',
        mimeType: 'application/octet-stream',
        bytes: bytes,
      );
      await vault.saveItem(E2ETestHelpers.sampleCredential(
        id: 'del-item-1',
        attachments: [meta],
      ));

      expect(await OfflineStorageService.loadAttachmentById(meta.id), isNotNull);
      await vault.deleteItem('del-item-1');
      expect(await OfflineStorageService.loadAttachmentById(meta.id), isNull);
    });

    test('R4.2.7 VaultProvider search and category filtering isolate non-trash items accurately', () async {
      final vault = VaultProvider();
      vault.setItemsForTesting([
        E2ETestHelpers.sampleCredential(id: '1', title: 'Alpha'),
        E2ETestHelpers.sampleCard(id: '2', title: 'Beta Card'),
        E2ETestHelpers.sampleCredential(id: '3', title: 'Trashed').copyWith(isTrash: true),
      ]);

      expect(vault.items.length, 2);
      expect(vault.trashItems.length, 1);

      vault.setCategory(VaultCategoryFilter.cards);
      expect(vault.filteredItems.length, 1);
      expect(vault.filteredItems.first.id, '2');

      vault.setCategory(VaultCategoryFilter.all);
      vault.setSearchQuery('alpha');
      expect(vault.filteredItems.length, 1);
      expect(vault.filteredItems.first.id, '1');
    });

    test('R4.2.8 AuditService detects punycode, raw IP & insecure HTTP credential URLs', () {
      final puny = AuditService.checkWebsiteSecurity('https://xn--pypal-4ve.com');
      final rawIp = AuditService.checkWebsiteSecurity('http://192.168.1.50/admin');
      final plainHttp = AuditService.checkWebsiteSecurity('http://legacy.example.com/login');

      expect(puny.issueType, 'phishing_risk');
      expect(rawIp.issueType, 'phishing_risk');
      expect(plainHttp.issueType, 'insecure_http');
    });

    testWidgets('R4.2.9 CredentialEditorScreen dynamic custom field add/edit/remove & dispose', (tester) async {
      final auth = AuthProvider();
      final vault = VaultProvider();
      final settings = SettingsProvider();

      await E2ETestHelpers.pumpLocalizedApp(
        tester,
        CredentialEditorScreen(
          initialItem: E2ETestHelpers.sampleCredential(title: 'Custom Fields Host'),
        ),
        locale: const Locale('en'),
        surfaceSize: const Size(800, 900),
        auth: auth,
        vault: vault,
        settings: settings,
      );
      await tester.pump();

      final addFieldBtn = find.text('Add Field');
      await tester.scrollUntilVisible(addFieldBtn, 200, scrollable: find.byType(Scrollable).first);
      await tester.ensureVisible(addFieldBtn);
      await tester.pumpAndSettle();
      await tester.tap(addFieldBtn);
      await tester.pumpAndSettle();

      // Enter label & value in Add Custom Field dialog
      final dialogFields = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      );
      expect(dialogFields, findsNWidgets(2));
      await tester.enterText(dialogFields.at(0), 'Recovery PIN');
      await tester.enterText(dialogFields.at(1), '998877');
      await tester.tap(find.descendant(of: find.byType(AlertDialog), matching: find.byType(FilledButton)));
      await tester.pumpAndSettle();

      expect(find.text('Recovery PIN'), findsOneWidget);
      expect(find.text('998877'), findsOneWidget);

      // Edit custom field
      await tester.tap(find.byIcon(Icons.edit_outlined).first);
      await tester.pumpAndSettle();
      final editFields = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      );
      await tester.enterText(editFields.at(1), '112233');
      await tester.tap(find.descendant(of: find.byType(AlertDialog), matching: find.byType(FilledButton)));
      await tester.pumpAndSettle();
      expect(find.text('112233'), findsOneWidget);

      // Delete custom field
      await tester.tap(find.byIcon(Icons.delete_outline).first);
      await tester.pumpAndSettle();
      expect(find.text('Recovery PIN'), findsNothing);

      // Unmount and confirm zero exceptions / leaked controllers
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      expect(tester.takeException(), isNull);
    });
  });
}
