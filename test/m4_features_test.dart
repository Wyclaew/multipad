import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:multipad/l10n/app_localizations.dart';
import 'package:multipad/main.dart';
import 'package:multipad/models/vault_folder.dart';
import 'package:multipad/models/vault_item.dart';
import 'package:multipad/providers/auth_provider.dart';
import 'package:multipad/providers/settings_provider.dart';
import 'package:multipad/providers/vault_provider.dart';
import 'package:multipad/screens/auth_screen.dart';
import 'package:multipad/screens/authenticator_screen.dart';
import 'package:multipad/screens/backup_screen.dart';
import 'package:multipad/screens/credential_editor_screen.dart';
import 'package:multipad/screens/settings_screen.dart';
import 'package:multipad/screens/splash_screen.dart';
import 'package:multipad/services/backup_service.dart';
import 'package:multipad/services/clipboard_service.dart';
import 'package:multipad/services/crypto_service.dart';
import 'package:multipad/services/database_service.dart';
import 'package:multipad/services/native_bridge_service.dart';
import 'package:multipad/services/offline_storage_service.dart';
import 'package:multipad/services/pairing_service.dart';
import 'package:multipad/services/totp_ticker_service.dart';
import 'package:multipad/services/update_service.dart';
import 'package:multipad/widgets/attachments_section.dart';
import 'package:multipad/widgets/custom_fields_editor.dart';
import 'package:multipad/widgets/pending_capture_dialog.dart';
import 'package:multipad/widgets/quick_search_dialog.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

Widget _wrapApp({
  required Widget child,
  AuthProvider? auth,
  VaultProvider? vault,
  SettingsProvider? settings,
  Locale locale = const Locale('en'),
}) {
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AuthProvider>.value(value: auth ?? AuthProvider()),
      ChangeNotifierProvider<VaultProvider>.value(value: vault ?? VaultProvider()),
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

void main() {
  const nativeChannel = MethodChannel('com.multipad.multipad/native');

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    ClipboardService.setDefaultTimeoutSeconds(30);
    NativeBridgeService.debugIsDesktopOverride = null;
    NativeBridgeService.resetForTesting();
    VaultLifecycleShell.debugStartupUpdateChecker = null;
    OfflineStorageService.resetLockForTesting();
    await DatabaseService.closeForTesting();
    DatabaseService.configureForTesting(dbPath: inMemoryDatabasePath);
  });

  tearDown(() async {
    ClipboardService.cancelScheduledClear();
    VaultLifecycleShell.debugStartupUpdateChecker = null;
    NativeBridgeService.debugIsDesktopOverride = null;
    NativeBridgeService.resetForTesting();
    TotpTickerService.instance.resetForTesting();
    OfflineStorageService.resetLockForTesting();
    await DatabaseService.closeForTesting();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(nativeChannel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
  });

  group('M4 Features 16 & 17 — QuickFill, QuickSearchDialog, AuthScreen & Clipboard', () {
    test('NativeBridgeService.copyConfidential invokes MethodChannel under FLUTTER_TEST', () async {
      String? copiedText;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(nativeChannel, (call) async {
        if (call.method == 'copyConfidential') {
          copiedText = (call.arguments as Map)['text'] as String?;
          return true;
        }
        return null;
      });

      final ok = await NativeBridgeService.copyConfidential('TopSecret!123');
      expect(ok, isTrue);
      expect(copiedText, 'TopSecret!123');
    });

    testWidgets('PendingCaptureDialog copies via ClipboardService.copySecurely even without SettingsProvider', (tester) async {
      String? nativeCopied;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(nativeChannel, (call) async {
        if (call.method == 'copyConfidential') {
          nativeCopied = (call.arguments as Map)['text'] as String?;
          return true;
        }
        return null;
      });

      await tester.pumpWidget(
        ChangeNotifierProvider<VaultProvider>.value(
          value: VaultProvider(),
          child: const MaterialApp(
            locale: Locale('en'),
            localizationsDelegates: [
              AppLocalizations.delegate,
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
            ],
            supportedLocales: [Locale('tr'), Locale('en')],
            home: Scaffold(
              body: PendingCaptureDialog(
                captured: {
                  'title': 'Example',
                  'website': 'https://example.com',
                  'username': 'alice',
                  'password': 'CapturedPassword#99',
                },
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byIcon(Icons.copy_rounded).at(1));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(nativeCopied, 'CapturedPassword#99');
      ClipboardService.cancelScheduledClear();
    });

    testWidgets('AuthScreen renders multipad_logo.png and QuickFill banner at 320x568 without overflow', (tester) async {
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(nativeChannel, (call) async {
        if (call.method == 'consumePendingLaunchAction') return 'quick_search';
        if (call.method == 'consumePendingQuickSearchContext') {
          return {
            'packageName': 'com.garanti.cepsubesi',
            'domain': 'garanti.com.tr',
            'quickFillPending': true,
            'hasPasswordField': true,
            'hasOtpField': true,
          };
        }
        return true;
      });
      await NativeBridgeService.initialize();

      for (final locale in const [Locale('tr'), Locale('en')]) {
        await tester.pumpWidget(
          _wrapApp(child: const AuthScreen(), locale: locale),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(
          find.byWidgetPredicate(
            (w) =>
                w is Image &&
                w.image is AssetImage &&
                (w.image as AssetImage).assetName ==
                    'assets/images/multipad_logo.png',
          ),
          findsOneWidget,
        );
        expect(find.textContaining('garanti.com.tr'), findsOneWidget);
      }
    });

    testWidgets('QuickSearchDialog locked state keeps single "locked" text, unlocks via PIN, and auto-fills single match with TOTP', (tester) async {
      final auth = AuthProvider();
      await tester.runAsync(() async {
        await auth.register(
          email: 'quicktile@example.com',
          masterPassword: 'MasterPassword#2026',
          useArgon2id: false,
        );
        await auth.enableQuickPin('432198');
        auth.lockVault();
      });

      final vault = VaultProvider();
      vault.setItemsForTesting([
        VaultItem(
          id: 'bank-1',
          type: VaultItemType.credential,
          title: 'Garanti BBVA Mobile',
          username: '12345678',
          password: 'BankPassword!99',
          website: 'https://garanti.com.tr',
          totpSecret: 'JBSWY3DPEHPK3PXP',
        ),
        VaultItem(
          id: 'other-1',
          type: VaultItemType.credential,
          title: 'Other Site',
          username: 'other',
          password: 'OtherPassword!1',
          website: 'https://other.example',
        ),
      ]);

      Map<String, dynamic>? returnedQuickFill;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(nativeChannel, (call) async {
        if (call.method == 'returnToPreviousApp') {
          returnedQuickFill = Map<String, dynamic>.from(
            (call.arguments as Map)['quickFillPayload'] as Map,
          );
          return true;
        }
        return true;
      });

      const ctx = QuickSearchContext(
        packageName: 'com.garanti.cepsubesi',
        domain: 'garanti.com.tr',
        quickFillPending: true,
        hasPasswordField: true,
        hasOtpField: true,
      );

      await tester.pumpWidget(
        _wrapApp(
          auth: auth,
          vault: vault,
          locale: const Locale('en'),
          child: Builder(
            builder: (buildCtx) => Scaffold(
              body: ElevatedButton(
                onPressed: () {
                  showDialog<void>(
                    context: buildCtx,
                    builder: (_) => const QuickSearchDialog(
                      quickSearchContext: ctx,
                      autoFillSingleMatch: true,
                    ),
                  );
                },
                child: const Text('OpenQuickSearch'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('OpenQuickSearch'));
      await tester.pumpAndSettle();

      // Exact single 'locked' text widget constraint
      expect(find.textContaining('locked'), findsOneWidget);
      expect(find.textContaining('garanti.com.tr'), findsOneWidget);

      await tester.enterText(find.byType(TextField).first, '432198');
      await tester.tap(find.widgetWithText(FilledButton, 'Unlock'));
      await tester.pump();
      await tester.runAsync(() async {
        for (int i = 0; i < 120 && !auth.isUnlocked; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 25));
        }
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pumpAndSettle();

      expect(auth.isUnlocked, isTrue);
      // S1: Zero-confirmation auto-fill after unlock must NOT send credentials automatically
      expect(returnedQuickFill, isNull);
      expect(find.text('Garanti BBVA Mobile'), findsOneWidget);

      // Explicit 1-tap Quick Fill confirmation sends the matched credential + live TOTP
      await tester.tap(find.byTooltip('Quick Fill'));
      await tester.pumpAndSettle();

      expect(returnedQuickFill, isNotNull);
      expect(returnedQuickFill!['username'], '12345678');
      expect(returnedQuickFill!['password'], 'BankPassword!99');
      expect(returnedQuickFill!['otpCode'], matches(RegExp(r'^\d{6}$')));
      expect(returnedQuickFill!['targetPackage'], 'com.garanti.cepsubesi');
      expect(returnedQuickFill!['targetDomain'], 'garanti.com.tr');
    });

    testWidgets('QuickSearchDialog unlocked renders at 320x568 TR without DecoratedBox assertion or RenderFlex overflow and supports Show All toggle', (tester) async {
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final auth = AuthProvider();
      await tester.runAsync(() async {
        await auth.register(
          email: 'qs@example.com',
          masterPassword: 'MasterPassword#2026',
          useArgon2id: false,
        );
      });

      final vault = VaultProvider();
      vault.setItemsForTesting([
        VaultItem(
          id: 'item-1',
          type: VaultItemType.credential,
          title: 'Very Long Garanti BBVA Corporate Banking Account Name For Narrow Viewport',
          username: 'very.long.username.for.narrow.viewport@garanti.com.tr',
          password: 'Password!123',
          website: 'https://garanti.com.tr',
          totpSecret: 'JBSWY3DPEHPK3PXP',
        ),
        VaultItem(
          id: 'item-2',
          type: VaultItemType.credential,
          title: 'GitHub Account',
          username: 'dev@github.com',
          password: 'GitPassword!123',
          website: 'https://github.com',
        ),
      ]);

      await tester.pumpWidget(
        _wrapApp(
          auth: auth,
          vault: vault,
          locale: const Locale('tr'),
          child: const Scaffold(
            body: QuickSearchDialog(
              quickSearchContext: QuickSearchContext(
                domain: 'garanti.com.tr',
                quickFillPending: true,
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(tester.takeException(), isNull);
      expect(find.textContaining('Garanti BBVA'), findsOneWidget);
      expect(find.text('GitHub Account'), findsNothing);

      // Toggle "Tümünü Göster"
      await tester.tap(find.text('Tümünü Göster'));
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.text('GitHub Account'), findsOneWidget);

      // Typing a search query must still find GitHub Account even when filtered
      await tester.tap(find.text('Eşleşenleri Göster'));
      await tester.pump();
      await tester.enterText(find.byType(TextField).first, 'GitHub');
      await tester.pump();
      expect(find.text('GitHub Account'), findsOneWidget);
    });
  });

  group('M4 Feature 18 — Zero-Knowledge Attachment Sync, Backup v4, Pairing & Atomic Re-Key', () {
    test('BackupService v4 exports encrypted attachments, restores on import, and remains compatible with v3 backups', () async {
      final crypto = CryptoService();
      final backup = BackupService(crypto);
      final masterKey = List<int>.generate(32, (i) => i + 7);

      final vault1 = VaultProvider(isUnlocked: true, masterKey: masterKey);
      await vault1.loadVault();

      final rawBytes = Uint8List.fromList(utf8.encode('SECRET_RECOVERY_CODES_v4'));
      final meta = await vault1.encryptAndStoreAttachment(
        itemId: 'item-att-1',
        fileName: 'recovery.txt',
        mimeType: 'text/plain',
        bytes: rawBytes,
      );
      final item = VaultItem(
        id: 'item-att-1',
        type: VaultItemType.credential,
        title: 'GitLab',
        username: 'dev',
        password: 'Password#1',
        attachments: [meta],
      );
      await vault1.saveItem(item);

      final exported = await backup.exportEncryptedBackup(
        items: vault1.items,
        backupPassword: 'BackupPass#2026',
        useArgon2id: false,
      );
      final envelope = jsonDecode(exported) as Map<String, dynamic>;
      expect(envelope['version'], 4);
      expect(exported.contains('SECRET_RECOVERY_CODES_v4'), isFalse);

      await OfflineStorageService.clearLocal();
      final restoredItems = await backup.importEncryptedBackup(
        backupString: exported,
        backupPassword: 'BackupPass#2026',
      );
      expect(restoredItems.length, 1);

      final vault2 = VaultProvider(isUnlocked: true, masterKey: masterKey);
      await vault2.importBulk(itemsToImport: restoredItems);
      final decrypted = await vault2.loadDecryptedAttachment(meta.id);
      expect(decrypted, rawBytes);

      // Verify legacy v3 backup without 'attachments' imports cleanly
      final salt = crypto.generateSalt(useArgon2id: false);
      final v3Key = await crypto.deriveMasterKey('LegacyPass#1', salt);
      final v3Inner = jsonEncode({
        'version': 3,
        'items': [
          {'id': 'legacy-1', 'type': 'note', 'title': 'Legacy Note', 'content': 'hello'},
        ],
      });
      final v3Enc = await crypto.encryptData(v3Inner, v3Key);
      CryptoService.wipe(v3Key);
      final v3Pkg = jsonEncode({
        'format': 'multipad_backup_e2ee',
        'version': 3,
        'salt': salt,
        'iv': v3Enc.iv,
        'mac': v3Enc.mac,
        'data': v3Enc.ciphertext,
      });
      final v3Restored = await backup.importEncryptedBackup(
        backupString: v3Pkg,
        backupPassword: 'LegacyPass#1',
      );
      expect(v3Restored.length, 1);
      expect(v3Restored.first.title, 'Legacy Note');
    });

    test('PairingPayload and AuthProvider transfer offlineAttachments and preserve legacy compatibility', () async {
      final legacyPayload = PairingPayload.fromJsonString(jsonEncode({
        'supabaseUrl': '',
        'supabaseAnonKey': '',
        'email': 'legacy@example.com',
        'masterSalt': 'salt123',
        'offlineItems': const [],
      }));
      expect(legacyPayload.offlineAttachments, isEmpty);

      final auth = AuthProvider();
      await auth.register(
        email: 'pair@example.com',
        masterPassword: 'PairMasterPassword#2026',
        useArgon2id: false,
      );
      final vault = VaultProvider(isUnlocked: true, masterKey: auth.masterKey);
      await vault.loadVault();

      final attBytes = Uint8List.fromList([10, 20, 30, 40, 50]);
      final meta = await vault.encryptAndStoreAttachment(
        itemId: 'pair-item-1',
        fileName: 'key.bin',
        mimeType: 'application/octet-stream',
        bytes: attBytes,
      );
      await vault.saveItem(
        VaultItem(
          id: 'pair-item-1',
          type: VaultItemType.note,
          title: 'Paired Note',
          content: 'paired',
          attachments: [meta],
        ),
      );

      final payload = await auth.buildPairingPayload(includeUnlockedKey: true);
      expect(payload.offlineAttachments.length, 1);

      await OfflineStorageService.clearLocal();
      final decoded = PairingPayload.fromJsonString(payload.toJsonString());
      final ok = await auth.completePairingSetup(decoded);
      expect(ok, isTrue);

      final vaultAfter = VaultProvider(isUnlocked: true, masterKey: auth.masterKey);
      await vaultAfter.loadVault();
      final restoredBytes = await vaultAfter.loadDecryptedAttachment(meta.id);
      expect(restoredBytes, attBytes);
    });

    test('reEncryptAllWithNewKey rolls back atomically on attachment MAC failure and applyAtomicRekey rolls back on DB constraint error', () async {
      final oldKey = List<int>.generate(32, (i) => i + 1);
      final newKey = List<int>.generate(32, (i) => i + 100);
      final vault = VaultProvider(isUnlocked: true, masterKey: oldKey);
      await vault.loadVault();

      final goodBytes = Uint8List.fromList(utf8.encode('VALID_ATT'));
      final goodMeta = await vault.encryptAndStoreAttachment(
        itemId: 'rekey-item-1',
        fileName: 'good.txt',
        mimeType: 'text/plain',
        bytes: goodBytes,
      );
      await vault.saveItem(
        VaultItem(
          id: 'rekey-item-1',
          type: VaultItemType.note,
          title: 'Original Title',
          content: 'Original Content',
          attachments: [goodMeta],
        ),
      );

      // Inject a tampered/wrong-key attachment row
      await OfflineStorageService.upsertAttachment({
        'id': 'corrupt-att-1',
        'item_id': 'rekey-item-1',
        'file_name': 'bad.bin',
        'mime_type': 'application/octet-stream',
        'size_bytes': 4,
        'sha256': '00',
        'ciphertext': base64Encode([1, 2, 3, 4]),
        'iv': base64Encode(List.filled(12, 1)),
        'mac': base64Encode(List.filled(16, 2)),
        'created_at': DateTime.now().toUtc().toIso8601String(),
      });

      final beforeRows = await OfflineStorageService.loadLocalItems();
      final beforePayload = beforeRows.first['encrypted_payload'];

      await expectLater(
        () => vault.reEncryptAllWithNewKey(newKey),
        throwsException,
      );

      // Verify SQLite items & good attachment remain untouched (still decryptable with oldKey)
      final afterRows = await OfflineStorageService.loadLocalItems();
      expect(afterRows.first['encrypted_payload'], beforePayload);
      expect(await vault.loadDecryptedAttachment(goodMeta.id), goodBytes);

      // Also test direct SQLite transaction rollback in applyAtomicRekey
      await expectLater(
        () => OfflineStorageService.applyAtomicRekey(
          items: [
            {
              'id': 'new-item-should-rollback',
              'item_type': 'note',
              'encrypted_payload': 'abc',
              'iv': 'def',
              'mac': 'ghi',
            },
          ],
          attachments: [
            {
              'id': '', // Invalid -> triggers StateError inside txn
              'item_id': 'rekey-item-1',
              'ciphertext': 'x',
              'iv': 'y',
              'mac': 'z',
            },
          ],
        ),
        throwsStateError,
      );

      final rolledBackRows = await OfflineStorageService.loadLocalItems();
      expect(rolledBackRows.any((r) => r['id'] == 'new-item-should-rollback'), isFalse);
      expect(rolledBackRows.any((r) => r['id'] == 'rekey-item-1'), isTrue);
    });
  });

  group('M4 Feature 19 — Controller Disposal, Startup Update, Window Geometry & Responsive L10n', () {
    testWidgets('CredentialEditorScreen Passkey dialog and CustomFieldsEditor dialog dispose controllers cleanly', (tester) async {
      final auth = AuthProvider();
      await tester.runAsync(() async {
        await auth.register(
          email: 'ctrl@example.com',
          masterPassword: 'MasterPassword#2026',
          useArgon2id: false,
        );
      });
      final vault = VaultProvider()..setItemsForTesting([]);
      List<CustomField> fields = [];

      await tester.pumpWidget(
        _wrapApp(
          auth: auth,
          vault: vault,
          locale: const Locale('en'),
          child: const CredentialEditorScreen(),
        ),
      );
      await tester.pump();

      await tester.tap(find.byTooltip('Add Passkey'));
      await tester.pumpAndSettle();

      await tester.enterText(
        find
            .descendant(
              of: find.byType(AlertDialog),
              matching: find.byType(TextField),
            )
            .at(0),
        'example.com',
      );
      await tester.tap(find.widgetWithText(FilledButton, 'Add'));
      await tester.pumpAndSettle();
      expect(find.text('example.com'), findsOneWidget);

      await tester.pumpWidget(
        _wrapApp(
          auth: auth,
          vault: vault,
          locale: const Locale('en'),
          child: Scaffold(
            body: CustomFieldsEditor(
              fields: fields,
              onChanged: (next) => fields = next,
            ),
          ),
        ),
      );
      await tester.pump();

      await tester.tap(find.text('Add Field'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).at(0), 'Recovery');
      await tester.enterText(find.byType(TextField).at(1), 'CODE-99');
      await tester.tap(find.widgetWithText(FilledButton, 'Save'));
      await tester.pumpAndSettle();
      expect(fields.length, 1);
      expect(tester.takeException(), isNull);
    });

    test('DatabaseService upgrades v1 vault_attachments schema to v2 preserving existing rows', () async {
      final tmpDir = Directory('${Directory.current.path}/.dart_tool/m4_tmp_db_v1')
        ..createSync(recursive: true);
      final dbPath = '${tmpDir.path}/legacy_v1.db';
      try {
        await DatabaseService.closeForTesting();
        final v1Db = await openDatabase(
          dbPath,
          version: 1,
          singleInstance: false,
          onCreate: (db, version) async {
            await db.execute('''
              CREATE TABLE vault_items (
                id TEXT PRIMARY KEY,
                user_id TEXT,
                item_type TEXT NOT NULL,
                encrypted_payload TEXT NOT NULL,
                iv TEXT NOT NULL,
                mac TEXT NOT NULL,
                is_deleted INTEGER NOT NULL DEFAULT 0,
                client_updated_at TEXT NOT NULL,
                dirty INTEGER NOT NULL DEFAULT 0,
                base_hash TEXT
              )
            ''');
            await db.execute('''
              CREATE TABLE vault_attachments (
                id TEXT PRIMARY KEY,
                item_id TEXT NOT NULL,
                file_name TEXT NOT NULL,
                mime_type TEXT NOT NULL,
                size_bytes INTEGER NOT NULL,
                sha256 TEXT NOT NULL,
                ciphertext TEXT NOT NULL,
                iv TEXT NOT NULL,
                mac TEXT NOT NULL,
                created_at TEXT NOT NULL
              )
            ''');
            await db.execute('''
              CREATE TABLE security_logs (
                id TEXT PRIMARY KEY,
                created_at TEXT NOT NULL,
                ciphertext TEXT NOT NULL,
                iv TEXT NOT NULL,
                mac TEXT NOT NULL
              )
            ''');
          },
        );
        await v1Db.insert('vault_attachments', {
          'id': 'v1-att-1',
          'item_id': 'item-1',
          'file_name': 'legacy.pdf',
          'mime_type': 'application/pdf',
          'size_bytes': 123,
          'sha256': 'abc',
          'ciphertext': 'cipher',
          'iv': 'iv',
          'mac': 'mac',
          'created_at': '2026-01-01T00:00:00Z',
        });
        await v1Db.close();

        DatabaseService.configureForTesting(dbPath: dbPath);
        final upgraded = await DatabaseService.database;
        final cols = await upgraded.rawQuery('PRAGMA table_info(vault_attachments)');
        final colNames = cols.map((c) => c['name']?.toString()).toSet();
        expect(colNames, containsAll(['user_id', 'is_deleted', 'dirty', 'updated_at']));

        final loaded = await OfflineStorageService.loadAttachmentById('v1-att-1');
        expect(loaded, isNotNull);
        expect(loaded!['file_name'], 'legacy.pdf');
        expect(loaded['is_deleted'], isFalse);
        expect(loaded['dirty'], isFalse);
      } finally {
        await DatabaseService.closeForTesting();
        DatabaseService.configureForTesting(dbPath: inMemoryDatabasePath);
        if (tmpDir.existsSync()) {
          tmpDir.deleteSync(recursive: true);
        }
      }
    });

    test('SettingsProvider persists autoCheckUpdates throttle and desktop window geometry', () async {
      final settings = SettingsProvider();
      await settings.load();

      expect(settings.autoCheckUpdates, isTrue);
      expect(settings.shouldRunStartupUpdateCheck(), isTrue);
      expect(settings.desktopWindowMaximized, isFalse);

      final now = DateTime.utc(2026, 12, 1, 12, 0);
      await settings.recordUpdateCheck(now);
      expect(
        settings.shouldRunStartupUpdateCheck(
          now: now.add(const Duration(hours: 2)),
        ),
        isFalse,
      );
      expect(
        settings.shouldRunStartupUpdateCheck(
          now: now.add(const Duration(hours: 13)),
        ),
        isTrue,
      );

      await settings.setAutoCheckUpdates(false);
      expect(
        settings.shouldRunStartupUpdateCheck(
          now: now.add(const Duration(hours: 24)),
        ),
        isFalse,
      );

      await settings.setDesktopWindowMaximized(true);
      await settings.setDesktopWindowSize(1280, 820);

      final reloaded = SettingsProvider();
      await reloaded.load();
      expect(reloaded.autoCheckUpdates, isFalse);
      expect(reloaded.desktopWindowMaximized, isTrue);
      expect(reloaded.desktopWindowWidth, 1280);
      expect(reloaded.desktopWindowHeight, 820);
    });

    testWidgets('VaultLifecycleShell restores desktop maximized state and runs non-blocking startup update check once', (tester) async {
      NativeBridgeService.debugIsDesktopOverride = true;
      bool maximizeCalled = false;
      bool isCurrentlyMaximized = false;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(nativeChannel, (call) async {
        if (call.method == 'isWindowMaximized') return isCurrentlyMaximized;
        if (call.method == 'windowMaximize') {
          maximizeCalled = true;
          isCurrentlyMaximized = true;
          return true;
        }
        if (call.method == 'getPendingAutofillCredentials') return <dynamic>[];
        return true;
      });

      final settings = SettingsProvider();
      await settings.load();
      await settings.setDesktopWindowMaximized(true);

      int updateChecks = 0;
      VaultLifecycleShell.debugStartupUpdateChecker = () async {
        updateChecks++;
        return UpdateInfo(
          hasUpdate: false,
          currentVersion: '1.4.1',
          latestVersion: '1.4.1',
          releaseNotes: '',
          htmlUrl: '',
          assets: const [],
        );
      };

      final auth = AuthProvider();
      await tester.runAsync(() async {
        await auth.register(
          email: 'upd@example.com',
          masterPassword: 'MasterPassword#2026',
          useArgon2id: false,
        );
      });
      final vault = VaultProvider()..setItemsForTesting([]);

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<AuthProvider>.value(value: auth),
            ChangeNotifierProvider<VaultProvider>.value(value: vault),
            ChangeNotifierProvider<SettingsProvider>.value(value: settings),
          ],
          child: MaterialApp(
            navigatorKey: rootNavigatorKey,
            home: const VaultLifecycleShell(
              child: Scaffold(body: Text('Home')),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      final shellState = tester.state<VaultLifecycleShellState>(
        find.byType(VaultLifecycleShell),
      );
      await shellState.restoreDesktopWindowStateIfNeeded(settings);

      expect(maximizeCalled, isTrue);
      expect(updateChecks, 1);
    });

    testWidgets('M4 screens render cleanly at 320x568 in TR & EN without overflow', (tester) async {
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final auth = AuthProvider();
      await tester.runAsync(() async {
        await auth.register(
          email: 'narrow@example.com',
          masterPassword: 'MasterPassword#2026',
          useArgon2id: false,
        );
      });
      final vault = VaultProvider();
      vault.setItemsForTesting([
        VaultItem(
          id: 'totp-1',
          type: VaultItemType.credential,
          title: 'Very Long Issuer Name That Must Ellipsize Cleanly',
          username: 'very.long.email.address@company.example.com',
          password: 'Password!123',
          totpSecret: 'otpauth://totp/Test?secret=JBSWY3DPEHPK3PXP&algorithm=SHA256&digits=8&period=60',
        ),
      ]);
      final settings = SettingsProvider();
      await tester.runAsync(() => settings.load());

      final screens = <Widget>[
        const BackupScreen(),
        const AuthenticatorScreen(),
        const SettingsScreen(),
        Scaffold(
          body: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: AttachmentsSection(
              itemId: 'item-1',
              attachments: const [],
              onChanged: (_) {},
            ),
          ),
        ),
      ];

      for (final locale in const [Locale('tr'), Locale('en')]) {
        for (final screen in screens) {
          await tester.pumpWidget(
            _wrapApp(
              auth: auth,
              vault: vault,
              settings: settings,
              locale: locale,
              child: screen,
            ),
          );
          await tester.pump();
          expect(tester.takeException(), isNull);
        }
      }
      await tester.pumpWidget(const SizedBox());
      TotpTickerService.instance.resetForTesting();
    });

    test('0-byte attachment survives Backup v4 export/import and reEncryptAllWithNewKey', () async {
      final crypto = CryptoService();
      final backup = BackupService(crypto);
      final oldKey = List<int>.generate(32, (i) => i + 11);
      final newKey = List<int>.generate(32, (i) => i + 77);

      final vault = VaultProvider(isUnlocked: true, masterKey: oldKey);
      await vault.loadVault();

      final emptyBytes = Uint8List(0);
      final meta = await vault.encryptAndStoreAttachment(
        itemId: 'empty-att-item',
        fileName: 'empty.txt',
        mimeType: 'text/plain',
        bytes: emptyBytes,
      );
      expect(meta.sizeBytes, 0);
      expect(await vault.loadDecryptedAttachment(meta.id), emptyBytes);

      await vault.saveItem(
        VaultItem(
          id: 'empty-att-item',
          type: VaultItemType.credential,
          title: 'Zero Byte Account',
          username: 'empty',
          password: 'Password#0',
          attachments: [meta],
        ),
      );

      final exported = await backup.exportEncryptedBackup(
        items: vault.items,
        backupPassword: 'ZeroByteBackup#2026',
        useArgon2id: false,
      );

      await OfflineStorageService.clearLocal();
      final restored = await backup.importEncryptedBackup(
        backupString: exported,
        backupPassword: 'ZeroByteBackup#2026',
      );
      expect(restored.length, 1);
      expect(restored.first.attachments.length, 1);

      final restoredBytes = await vault.loadDecryptedAttachment(meta.id);
      expect(restoredBytes, isNotNull);
      expect(restoredBytes, emptyBytes);

      await vault.reEncryptAllWithNewKey(newKey);
      final reEncryptedBytes = await vault.loadDecryptedAttachment(meta.id);
      expect(reEncryptedBytes, isNotNull);
      expect(reEncryptedBytes, emptyBytes);

      final rawRow = await OfflineStorageService.loadAttachmentById(meta.id);
      expect(rawRow, isNotNull);
      expect(rawRow!['ciphertext'], '');
      await expectLater(
        () => crypto.decryptBytes(
          ciphertextBase64: rawRow['ciphertext'] as String,
          ivBase64: rawRow['iv'] as String,
          macBase64: rawRow['mac'] as String,
          masterKey: oldKey,
        ),
        throwsException,
      );
    });

    test('Offline item deletion tombstone (is_deleted = 1) survives reEncryptAllWithNewKey', () async {
      final oldKey = List<int>.generate(32, (i) => i + 3);
      final newKey = List<int>.generate(32, (i) => i + 91);

      final vault = VaultProvider(isUnlocked: true, masterKey: oldKey);
      await vault.loadVault();

      await vault.saveItem(
        VaultItem(
          id: 'keep-item',
          type: VaultItemType.note,
          title: 'Active Note',
          content: 'Keep me',
        ),
      );
      await vault.saveItem(
        VaultItem(
          id: 'delete-item',
          type: VaultItemType.note,
          title: 'Deleted Note',
          content: 'Delete me offline',
        ),
      );
      await vault.deleteItem('delete-item');

      final beforeRows = await OfflineStorageService.loadLocalItems();
      final beforeTombstone =
          beforeRows.firstWhere((r) => r['id'] == 'delete-item');
      expect(beforeTombstone['is_deleted'], isTrue);
      expect(beforeTombstone['dirty'], isTrue);

      await vault.reEncryptAllWithNewKey(newKey);

      final afterRows = await OfflineStorageService.loadLocalItems();
      final afterTombstone =
          afterRows.firstWhere((r) => r['id'] == 'delete-item');
      expect(afterTombstone['is_deleted'], isTrue);
      expect(afterTombstone['dirty'], isTrue);

      final keptRow = afterRows.firstWhere((r) => r['id'] == 'keep-item');
      expect(keptRow['is_deleted'], isFalse);
      final decryptedKept = await CryptoService().decryptData(
        ciphertextBase64: keptRow['encrypted_payload'] as String,
        ivBase64: keptRow['iv'] as String,
        macBase64: keptRow['mac'] as String,
        masterKey: newKey,
        aad: CryptoService.vaultItemAad('keep-item', 'note'),
      );
      expect(decryptedKept, contains('Active Note'));
      // Empty AAD must fail MAC verification (row/type swap protection)
      await expectLater(
        () => CryptoService().decryptData(
          ciphertextBase64: keptRow['encrypted_payload'] as String,
          ivBase64: keptRow['iv'] as String,
          macBase64: keptRow['mac'] as String,
          masterKey: newKey,
        ),
        throwsA(anything),
      );
    });

    testWidgets('Cold-start MultiPadApp(showSplash: true) + Quick Tile survives past 1.8s SplashScreen transition', (tester) async {
      String? pendingAction = 'quick_search';
      Map<String, dynamic>? pendingContext = {
        'packageName': 'com.garanti.cepsubesi',
        'domain': 'garanti.com.tr',
        'quickFillPending': true,
        'hasPasswordField': true,
        'hasOtpField': true,
      };
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(nativeChannel, (call) async {
        if (call.method == 'consumePendingLaunchAction') {
          final val = pendingAction;
          pendingAction = null;
          return val;
        }
        if (call.method == 'consumePendingQuickSearchContext') {
          final val = pendingContext;
          pendingContext = null;
          return val;
        }
        if (call.method == 'getPendingAutofillCredentials') return <dynamic>[];
        return true;
      });

      final auth = AuthProvider();
      await tester.runAsync(() async {
        await auth.register(
          email: 'splashquick@example.com',
          masterPassword: 'MasterPassword#2026',
          useArgon2id: false,
        );
        auth.lockVault();
      });
      final vault = VaultProvider();
      final settings = SettingsProvider();
      await tester.runAsync(() => settings.load());

      await tester.pumpWidget(
        MultiPadApp(
          authProvider: auth,
          vaultProvider: vault,
          settingsProvider: settings,
          showSplash: true,
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.byType(SplashScreen), findsOneWidget);

      // Advance past the 1800ms SplashScreen timer + 400ms transition
      await tester.pump(const Duration(milliseconds: 1850));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump();

      expect(find.byType(SplashScreen), findsNothing);
      expect(find.byType(AuthScreen), findsOneWidget);
      expect(find.byType(QuickSearchDialog), findsOneWidget);
      expect(find.textContaining('garanti.com.tr'), findsWidgets);

      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('CredentialEditorScreen with FolderSelector renders without overflow at 320x568 and 280x500 in TR & EN', (tester) async {
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final auth = AuthProvider();
      await tester.runAsync(() async {
        await auth.register(
          email: 'editor@example.com',
          masterPassword: 'MasterPassword#2026',
          useArgon2id: false,
        );
      });
      final nowUtc = DateTime.now().toUtc();
      final rootFolder = VaultFolder(
        id: 'folder-root',
        name: 'Very Long Corporate Root Folder Name',
        updatedAt: nowUtc,
      );
      final subFolder = VaultFolder(
        id: 'folder-sub',
        parentId: 'folder-root',
        name: 'Subfolder With Very Long Path Name That Must Ellipsize',
        updatedAt: nowUtc,
      );
      final vault = VaultProvider()
        ..setItemsForTesting([
          rootFolder.toVaultItem(),
          subFolder.toVaultItem(),
        ]);
      final settings = SettingsProvider();
      await tester.runAsync(() => settings.load());

      for (final viewport in const [Size(320, 568), Size(280, 500)]) {
        tester.view.physicalSize = viewport;
        tester.view.devicePixelRatio = 1.0;

        for (final locale in const [Locale('tr'), Locale('en')]) {
          await tester.pumpWidget(
            _wrapApp(
              auth: auth,
              vault: vault,
              settings: settings,
              locale: locale,
              child: CredentialEditorScreen(
                key: ValueKey('${viewport.width}_${locale.languageCode}'),
                initialFolderId: 'folder-sub',
              ),
            ),
          );
          await tester.pump();
          expect(tester.takeException(), isNull);

          await tester.drag(find.byType(ListView), const Offset(0, -500));
          await tester.pump();
          expect(tester.takeException(), isNull);

          await tester.drag(find.byType(ListView), const Offset(0, -500));
          await tester.pump();
          expect(tester.takeException(), isNull);
        }
      }

      await tester.pumpWidget(const SizedBox());
    });
  });
}
