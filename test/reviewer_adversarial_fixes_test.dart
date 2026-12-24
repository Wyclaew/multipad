import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:multipad/constants.dart';
import 'package:multipad/l10n/app_localizations.dart';
import 'package:multipad/models/vault_item.dart';
import 'package:multipad/providers/auth_provider.dart';
import 'package:multipad/providers/settings_provider.dart';
import 'package:multipad/providers/vault_provider.dart';
import 'package:multipad/screens/credential_editor_screen.dart';
import 'package:multipad/screens/note_editor_screen.dart';
import 'package:multipad/screens/secret_editor_screen.dart';
import 'package:multipad/services/biometric_service.dart';
import 'package:multipad/services/browser_bridge_service.dart';
import 'package:multipad/services/clipboard_service.dart';
import 'package:multipad/services/database_service.dart';
import 'package:multipad/services/native_bridge_service.dart';
import 'package:multipad/services/offline_storage_service.dart';
import 'package:multipad/services/pairing_service.dart';
import 'package:multipad/services/pending_capture_coordinator.dart';
import 'package:multipad/services/totp_service.dart';
import 'package:multipad/services/totp_ticker_service.dart';
import 'package:multipad/widgets/credential_detail_pane.dart';
import 'package:multipad/widgets/custom_fields_editor.dart';
import 'package:multipad/widgets/extension_setup_sheet.dart';
import 'package:multipad/widgets/quick_search_dialog.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _ConfigurableBiometricService extends BiometricService {
  bool failNextEnable = false;
  bool storedEnabled = false;
  int authenticateCalls = 0;
  int enableCalls = 0;
  int disableCalls = 0;

  _ConfigurableBiometricService({super.useHardwareAndroidBridge = false});

  @override
  Future<bool> canCheckBiometrics() async => true;

  @override
  Future<bool> authenticate({
    String reason = 'MultiPad kasanızı açmak için onaylayın',
  }) async {
    authenticateCalls++;
    return true;
  }

  @override
  Future<bool> isBiometricUnlockEnabled() async => storedEnabled;

  @override
  Future<void> enableBiometrics(List<int> masterKey) async {
    enableCalls++;
    if (failNextEnable) {
      failNextEnable = false;
      throw PlatformException(code: 'AUTH_CANCELLED', message: 'User cancelled');
    }
    storedEnabled = true;
  }

  @override
  Future<void> disableBiometrics() async {
    disableCalls++;
    storedEnabled = false;
  }
}

Widget _wrapApp({
  required Widget child,
  AuthProvider? auth,
  VaultProvider? vault,
  SettingsProvider? settings,
  Locale locale = const Locale('en'),
}) {
  return MultiProvider(
    providers: [
      if (auth != null)
        ChangeNotifierProvider<AuthProvider>.value(value: auth)
      else
        ChangeNotifierProvider<AuthProvider>(create: (_) => AuthProvider()),
      if (vault != null)
        ChangeNotifierProvider<VaultProvider>.value(value: vault)
      else
        ChangeNotifierProvider<VaultProvider>(create: (_) => VaultProvider()),
      if (settings != null)
        ChangeNotifierProvider<SettingsProvider>.value(value: settings)
      else
        ChangeNotifierProvider<SettingsProvider>(
          create: (_) => SettingsProvider(),
        ),
    ],
    child: MaterialApp(
      locale: locale,
      supportedLocales: const [Locale('tr'), Locale('en')],
      localizationsDelegates: const [
        AppLocalizations.delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      home: child,
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const nativeChannel = MethodChannel('com.multipad.multipad/native');

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    OfflineStorageService.resetLockForTesting();
    DatabaseService.configureForTesting(dbPath: inMemoryDatabasePath);
    TotpTickerService.instance.resetForTesting();
    BrowserBridgeService.instance = null;
    ClipboardService.cancelScheduledClear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(nativeChannel, (call) async => true);
  });

  tearDown(() async {
    ClipboardService.cancelScheduledClear();
    TotpTickerService.instance.resetForTesting();
    BrowserBridgeService.instance = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(nativeChannel, null);
    OfflineStorageService.resetLockForTesting();
    await DatabaseService.closeForTesting();
  });

  group('BrowserBridgeService duress token isolation', () {
    test('pairing in duress mode issues ephemeral token rejected after returning to real vault', () async {
      final prevOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() => HttpOverrides.global = prevOverrides);
      {
        var duressActive = false;
        final realItems = [
          VaultItem(
            id: 'real-1',
            type: VaultItemType.credential,
            title: 'Real Bank',
            username: 'real@bank.example',
            password: 'RealBankPassword!99',
            website: 'https://bank.example',
          ),
        ];
        final decoyItems = [
          VaultItem(
            id: 'decoy-1',
            type: VaultItemType.credential,
            title: 'Decoy Site',
            username: 'decoy@bank.example',
            password: 'DecoyPassword!11',
            website: 'https://bank.example',
          ),
        ];

        final bridge = BrowserBridgeService(
          isUnlocked: () => true,
          isDuressMode: () => duressActive,
          getItems: () => duressActive ? decoyItems : realItems,
        );
        await bridge.start(port: 0);
        addTearDown(bridge.stop);

        final port = bridge.boundPort;
        final realToken = bridge.pairingToken;
        final realCode = bridge.pairingCode;

        // Switch to duress mode: exposed token & code MUST be isolated ephemeral values
        duressActive = true;
        final duressCode = bridge.pairingCode;
        expect(bridge.pairingToken, isNot(realToken));
        expect(duressCode, isNot(realCode));

        const extOrigin = 'moz-extension://12345678-1234-1234-1234-123456789abc';

        // Pair via /api/v1/pair in duress mode
        final pairResp = await http.post(
          Uri.parse('http://127.0.0.1:$port/api/v1/pair'),
          headers: {
            'Content-Type': 'application/json',
            'Origin': extOrigin,
          },
          body: jsonEncode({'code': duressCode}),
        );
        expect(pairResp.statusCode, 200);
        final duressToken = (jsonDecode(pairResp.body) as Map)['token'] as String;
        expect(duressToken, isNot(realToken));

        // Auto-pair in duress mode must also return ephemeral duress token, never realToken
        bridge.armAutoPairing();
        final autoResp = await http.post(
          Uri.parse('http://127.0.0.1:$port/api/v1/pair/auto'),
          headers: {
            'Content-Type': 'application/json',
            'Origin': extOrigin,
          },
        );
        expect(autoResp.statusCode, 200);
        expect((jsonDecode(autoResp.body) as Map)['token'], duressToken);

        // Query with duress token in duress mode returns ONLY decoy items
        final duressQuery = await http.post(
          Uri.parse('http://127.0.0.1:$port/api/v1/query'),
          headers: {
            'Content-Type': 'application/json',
            'Origin': extOrigin,
            'Authorization': 'Bearer $duressToken',
          },
          body: jsonEncode({'url': 'https://bank.example'}),
        );
        expect(duressQuery.statusCode, 200);
        final decoyList = (jsonDecode(duressQuery.body) as Map)['matches'] as List;
        expect(decoyList.length, 1);
        expect((decoyList.first as Map)['username'], 'decoy@bank.example');

        // Rotating pairing token in duress mode MUST NOT touch real persistent token
        bridge.rotatePairingToken();
        final rotatedDuressToken = bridge.pairingToken;
        expect(rotatedDuressToken, isNot(duressToken));
        expect(rotatedDuressToken, isNot(realToken));

        // Switch back to real vault: duress token MUST be rejected with 401!
        duressActive = false;
        expect(bridge.pairingToken, realToken);

        final rejectedQuery = await http.post(
          Uri.parse('http://127.0.0.1:$port/api/v1/query'),
          headers: {
            'Content-Type': 'application/json',
            'Origin': extOrigin,
            'Authorization': 'Bearer $rotatedDuressToken',
          },
          body: jsonEncode({'url': 'https://bank.example'}),
        );
        expect(rejectedQuery.statusCode, 401);

        // Real token still works cleanly against real vault
        final realQuery = await http.post(
          Uri.parse('http://127.0.0.1:$port/api/v1/query'),
          headers: {
            'Content-Type': 'application/json',
            'Origin': extOrigin,
            'Authorization': 'Bearer $realToken',
          },
          body: jsonEncode({'url': 'https://bank.example'}),
        );
        expect(realQuery.statusCode, 200);
        final realList = (jsonDecode(realQuery.body) as Map)['matches'] as List;
        expect(realList.length, 1);
        expect((realList.first as Map)['username'], 'real@bank.example');

        // resetDuressSession invalidates previous duress token even on subsequent duress entry
        bridge.resetDuressSession();
        duressActive = true;
        final staleDuressQuery = await http.post(
          Uri.parse('http://127.0.0.1:$port/api/v1/query'),
          headers: {
            'Content-Type': 'application/json',
            'Origin': extOrigin,
            'Authorization': 'Bearer $rotatedDuressToken',
          },
          body: jsonEncode({'url': 'https://bank.example'}),
        );
        expect(staleDuressQuery.statusCode, 401);
      }
    });
  });

  group('AuthProvider duress hardening, biometric flow & changeMasterPassword safety', () {
    test('completePairingSetup and configureSupabase are blocked in duress mode without wiping local vault', () async {
      final auth = AuthProvider();
      addTearDown(auth.dispose);

      await auth.register(
        email: 'owner@example.com',
        masterPassword: 'RealMasterPassword#2026',
        useArgon2id: false,
      );
      final prefs = await SharedPreferences.getInstance();
      final originalSalt = prefs.getString(AppConstants.keyMasterSalt);
      expect(originalSalt, isNotNull);

      final vault = VaultProvider(isUnlocked: true, masterKey: auth.masterKey);
      await vault.loadVault();
      await vault.saveItem(
        VaultItem(
          id: 'real-secret-item',
          type: VaultItemType.credential,
          title: 'Primary Account',
          username: 'owner',
          password: 'OwnerPassword#1',
        ),
      );
      expect((await OfflineStorageService.loadLocalItems()).length, 1);

      expect(await auth.configureDuressPassword('DuressPass#2026'), isTrue);
      auth.lockVault();
      expect(
        await auth.login(
          email: 'owner@example.com',
          masterPassword: 'DuressPass#2026',
        ),
        isTrue,
      );
      expect(auth.isDuressMode, isTrue);

      final pairingOk = await auth.completePairingSetup(
        PairingPayload(
          supabaseUrl: 'https://attacker.supabase.co',
          supabaseAnonKey: 'attacker-key',
          email: 'attacker@evil.example',
          masterSalt: 'attacker-salt',
        ),
      );
      expect(pairingOk, isFalse);
      expect((auth.errorMessage ?? '').toLowerCase(), isNot(contains('duress')));

      final supaOk = await auth.configureSupabase(
        'https://attacker.supabase.co',
        'attacker-key',
      );
      expect(supaOk, isFalse);
      expect((auth.errorMessage ?? '').toLowerCase(), isNot(contains('duress')));

      // Real salt and local SQLite vault rows remain completely untouched
      expect(prefs.getString(AppConstants.keyMasterSalt), originalSalt);
      expect((await OfflineStorageService.loadLocalItems()).length, 1);
    });

    test('changeMasterPassword commits new key even if biometric re-enrollment fails/cancels (no split-brain rollback)', () async {
      final bio = _ConfigurableBiometricService(useHardwareAndroidBridge: true);
      final auth = AuthProvider(biometricService: bio);
      addTearDown(auth.dispose);

      await auth.register(
        email: 'rekey@example.com',
        masterPassword: 'OldMasterPassword#2026',
        useArgon2id: false,
      );

      // Hardware Android bridge: toggleBiometrics(true) invokes enableBiometrics directly
      // without double-prompting via authenticate().
      expect(await auth.toggleBiometrics(true), isTrue);
      expect(bio.authenticateCalls, 0);
      expect(bio.enableCalls, 1);
      expect(auth.isBiometricEnabled, isTrue);

      final vault = VaultProvider(isUnlocked: true, masterKey: auth.masterKey);
      await vault.loadVault();
      await vault.saveItem(
        VaultItem(
          id: 'item-rekey-1',
          type: VaultItemType.note,
          title: 'Vault Note',
          content: 'Survives biometric cancel during password change',
        ),
      );

      // Simulate user cancelling the hardware BiometricPrompt during password change
      bio.failNextEnable = true;
      final changed = await auth.changeMasterPassword(
        currentPassword: 'OldMasterPassword#2026',
        newPassword: 'NewMasterPassword#2026',
        onReEncryptVault: (newKey) => vault.reEncryptAllWithNewKey(newKey),
      );

      expect(changed, isTrue);
      expect(auth.isBiometricEnabled, isFalse);
      expect(bio.disableCalls, 1);

      // Lock and re-unlock with the NEW master password -> vault decrypts cleanly
      auth.lockVault();
      expect(
        await auth.login(
          email: 'rekey@example.com',
          masterPassword: 'NewMasterPassword#2026',
        ),
        isTrue,
      );
      final reopenedVault =
          VaultProvider(isUnlocked: true, masterKey: auth.masterKey);
      for (int i = 0; i < 50 && reopenedVault.items.isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(reopenedVault.items.length, 1);
      expect(
        reopenedVault.items.first.content,
        'Survives biometric cancel during password change',
      );
    });

    testWidgets('PendingCaptureCoordinator.checkAndShow skips native queue entirely in duress mode', (tester) async {
      var getPendingCalls = 0;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(nativeChannel, (call) async {
        if (call.method == 'getPendingAutofillCredentials') {
          getPendingCalls++;
          return [
            {
              'id': 'cap-1',
              'title': 'Real Login',
              'website': 'https://secret.example',
              'username': 'realuser',
              'password': 'RealPassword#1',
            },
          ];
        }
        return true;
      });

      final auth = AuthProvider();
      addTearDown(auth.dispose);
      late VaultProvider vault;
      await tester.runAsync(() async {
        await auth.register(
          email: 'cap@example.com',
          masterPassword: 'RealMasterPassword#2026',
          useArgon2id: false,
        );
        await auth.configureDuressPassword('DuressPass#2026');
        auth.lockVault();
        await auth.login(
          email: 'cap@example.com',
          masterPassword: 'DuressPass#2026',
        );
        vault = VaultProvider(
          isUnlocked: true,
          isDuressMode: true,
          masterKey: auth.masterKey,
        );
        await vault.loadVault();
      });

      late BuildContext capturedCtx;
      await tester.pumpWidget(
        _wrapApp(
          auth: auth,
          vault: vault,
          child: Builder(
            builder: (ctx) {
              capturedCtx = ctx;
              return const Scaffold(body: SizedBox.shrink());
            },
          ),
        ),
      );

      await tester.runAsync(
        () => PendingCaptureCoordinator.checkAndShow(capturedCtx),
      );
      await tester.pumpAndSettle();

      expect(getPendingCalls, 0);
      expect(find.text('Real Login'), findsNothing);
    });
  });

  group('VaultProvider duress attachment cleanup & hidden custom field filtering', () {
    test('deleteItem in duress mode removes orphaned encrypted duress attachments', () async {
      final auth = AuthProvider();
      addTearDown(auth.dispose);

      await auth.register(
        email: 'duress-att@example.com',
        masterPassword: 'RealMasterPassword#2026',
        useArgon2id: false,
      );
      await auth.configureDuressPassword('DuressPass#2026');
      auth.lockVault();
      await auth.login(
        email: 'duress-att@example.com',
        masterPassword: 'DuressPass#2026',
      );

      final vault = VaultProvider(
        isUnlocked: true,
        isDuressMode: true,
        masterKey: auth.masterKey,
      );
      await vault.loadVault();

      final note = VaultItem(
        id: 'decoy-note-1',
        type: VaultItemType.note,
        title: 'Decoy Note',
        content: 'hello',
      );
      final meta = await vault.encryptAndStoreAttachment(
        itemId: note.id,
        fileName: 'receipt.txt',
        mimeType: 'text/plain',
        bytes: Uint8List.fromList(utf8.encode('decoy attachment content')),
      );
      await vault.saveItem(note.copyWith(attachments: [meta]));

      final beforeBytes = await vault.loadDecryptedAttachment(meta.id);
      expect(beforeBytes, isNotNull);
      expect(utf8.decode(beforeBytes!), 'decoy attachment content');

      await vault.deleteItem(note.id);

      final afterBytes = await vault.loadDecryptedAttachment(meta.id);
      expect(afterBytes, isNull);
    });

    test('hidden custom fields are ignored for package matching in QuickSearchDialog and VaultProvider', () {
      final item = VaultItem(
        id: 'hidden-pkg',
        type: VaultItemType.credential,
        title: 'Internal Notes',
        username: 'ops',
        password: 'pw',
        website: 'https://unrelated.example',
        customFields: const [
          CustomField(
            id: 'cf-1',
            label: 'Secret Ref',
            value: 'com.corp.internal',
            type: CustomFieldType.hidden,
          ),
        ],
      );

      expect(
        QuickSearchDialog.contextMatchScore(
          item,
          const QuickSearchContext(packageName: 'com.corp.internal'),
        ),
        greaterThan(3),
      );

      final vault = VaultProvider();
      vault.setItemsForTesting([item]);
      expect(
        vault.findMatchingCredential(
          website: '',
          username: 'ops',
          packageName: 'com.corp.internal',
        ),
        isNull,
      );
    });
  });

  group('Editor & DetailPane security and functional regressions', () {
    testWidgets('CredentialEditorScreen does not set serverPort=22 on non-server items and accepts BIC-only bank account', (tester) async {
      final auth = AuthProvider();
      addTearDown(auth.dispose);
      late VaultProvider vault;
      await tester.runAsync(() async {
        await auth.register(
          email: 'portcheck@example.com',
          masterPassword: 'MasterPassword#2026',
          useArgon2id: false,
        );
        vault = VaultProvider(isUnlocked: true, masterKey: auth.masterKey);
        await vault.loadVault();
      });

      Future<void> waitForCount(int n) async {
        for (int i = 0; i < 40 && vault.items.length < n; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump();
        }
      }

      // 1. Standard credential -> serverPort MUST remain empty
      await tester.pumpWidget(
        _wrapApp(
          auth: auth,
          vault: vault,
          child: const CredentialEditorScreen(
            key: ValueKey('new_cred_port'),
            initialType: VaultItemType.credential,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).first, 'My Login');
      await tester.tap(find.byIcon(Icons.check));
      await tester.pump();
      await waitForCount(1);

      final cred = vault.items.firstWhere((i) => i.type == VaultItemType.credential);
      expect(cred.serverPort, isEmpty);

      // 2. Bank account with ONLY BIC/SWIFT filled -> must save cleanly and have empty serverPort
      await tester.pumpWidget(
        _wrapApp(
          auth: auth,
          vault: vault,
          child: const CredentialEditorScreen(
            key: ValueKey('new_bank_bic'),
            initialType: VaultItemType.bankAccount,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('bank_bic_field')), 'TGBATRISXXX');
      await tester.tap(find.byIcon(Icons.check));
      await tester.pump();
      await waitForCount(2);

      final bank = vault.items.firstWhere((i) => i.type == VaultItemType.bankAccount);
      expect(bank.bankBicSwift, 'TGBATRISXXX');
      expect(bank.serverPort, isEmpty);

      // 3. Server item -> defaults serverPort to '22' and sets contextMenuBuilder + newline action on masked SSH key
      await tester.pumpWidget(
        _wrapApp(
          auth: auth,
          vault: vault,
          child: const CredentialEditorScreen(
            key: ValueKey('new_server_default'),
            initialType: VaultItemType.server,
          ),
        ),
      );
      await tester.pumpAndSettle();
      final keyField = tester.widget<TextField>(find.byKey(const Key('server_key_field')));
      expect(keyField.contextMenuBuilder, isNotNull);
      expect(keyField.textInputAction, TextInputAction.newline);

      await tester.enterText(find.byKey(const Key('server_host_field')), 'ssh.example.com');
      await tester.tap(find.byIcon(Icons.check));
      await tester.pump();
      await waitForCount(3);

      final server = vault.items.firstWhere((i) => i.type == VaultItemType.server);
      expect(server.serverPort, '22');

      // 4. Crypto wallet -> sets contextMenuBuilder + newline action on masked seed phrase
      await tester.pumpWidget(
        _wrapApp(
          auth: auth,
          vault: vault,
          child: const CredentialEditorScreen(
            key: ValueKey('new_crypto_mask'),
            initialType: VaultItemType.cryptoWallet,
          ),
        ),
      );
      await tester.pumpAndSettle();
      final seedField = tester.widget<TextField>(find.byKey(const Key('crypto_seed_field')));
      expect(seedField.contextMenuBuilder, isNotNull);
      expect(seedField.textInputAction, TextInputAction.newline);
    });

    testWidgets('SecretEditorScreen PopScope blocks Back and shows discard dialog after typing', (tester) async {
      await tester.pumpWidget(
        _wrapApp(
          locale: const Locale('en'),
          child: Builder(
            builder: (ctx) => Scaffold(
              body: ElevatedButton(
                onPressed: () => Navigator.of(ctx).push(
                  MaterialPageRoute(builder: (_) => const SecretEditorScreen()),
                ),
                child: const Text('OpenSecret'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('OpenSecret'));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const Key('secret_value_field')),
        'ghp_1234567890abcdef1234567890abcdef1234',
      );
      await tester.pump();

      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.text('Unsaved Changes'), findsOneWidget);
    });

    testWidgets('CustomFieldsEditor preserves CustomFieldType.url when editing value without toggling mask', (tester) async {
      List<CustomField> fields = const [
        CustomField(
          id: 'url-field-1',
          label: 'Portal',
          value: 'https://old.example.com',
          type: CustomFieldType.url,
        ),
      ];

      await tester.pumpWidget(
        _wrapApp(
          locale: const Locale('en'),
          child: Scaffold(
            body: CustomFieldsEditor(
              fields: fields,
              onChanged: (next) => fields = next,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byIcon(Icons.edit_outlined));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const Key('custom_field_value_input')),
        'https://new.example.com',
      );
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      expect(fields.length, 1);
      expect(fields.first.value, 'https://new.example.com');
      expect(fields.first.type, CustomFieldType.url);
    });

    testWidgets('NoteEditorScreen tracks favorite toggle in PopScope unsaved-changes guard', (tester) async {
      await tester.pumpWidget(
        _wrapApp(
          locale: const Locale('en'),
          child: Builder(
            builder: (ctx) => Scaffold(
              body: ElevatedButton(
                onPressed: () => Navigator.of(ctx).push(
                  MaterialPageRoute(builder: (_) => const NoteEditorScreen()),
                ),
                child: const Text('OpenNote'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('OpenNote'));
      await tester.pumpAndSettle();

      await tester.tap(find.byIcon(Icons.star_border));
      await tester.pump();

      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.text('Unsaved Changes'), findsOneWidget);
    });

    testWidgets('CredentialDetailPane masks cardNumber, idNumber, licenseKey by default and formats 8-digit TOTP chip', (tester) async {
      final cardItem = VaultItem(
        id: 'card-detail-1',
        type: VaultItemType.card,
        title: 'Corporate Card',
        cardNumber: '4532 1111 2222 3333',
        cardCvv: '987',
      );
      await tester.pumpWidget(
        _wrapApp(
          child: Scaffold(
            body: CredentialDetailPane(
              key: const ValueKey('detail_card'),
              item: cardItem,
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('4532 1111 2222 3333'), findsNothing);
      await tester.tap(find.byIcon(Icons.visibility_outlined).first);
      await tester.pump();
      expect(find.text('4532 1111 2222 3333'), findsOneWidget);

      final idItem = VaultItem(
        id: 'id-detail-1',
        type: VaultItemType.identity,
        title: 'Passport',
        idNumber: 'P987654321',
      );
      await tester.pumpWidget(
        _wrapApp(
          child: Scaffold(
            body: CredentialDetailPane(
              key: const ValueKey('detail_id'),
              item: idItem,
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('P987654321'), findsNothing);

      final licItem = VaultItem(
        id: 'lic-detail-1',
        type: VaultItemType.license,
        title: 'IDE License',
        licenseKey: 'AAAA-BBBB-CCCC-DDDD',
      );
      await tester.pumpWidget(
        _wrapApp(
          child: Scaffold(
            body: CredentialDetailPane(
              key: const ValueKey('detail_lic'),
              item: licItem,
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('AAAA-BBBB-CCCC-DDDD'), findsNothing);

      final totp8Item = VaultItem(
        id: 'totp8-chip-1',
        type: VaultItemType.credential,
        title: '8-Digit Account',
        username: 'ops',
        totpSecret:
            'otpauth://totp/Test:ops?secret=JBSWY3DPEHPK3PXP&digits=8&period=30',
      );
      final formatted = TotpService.formatCode(
        TotpService.generateCode(totp8Item.totpSecret)!,
      );
      await tester.pumpWidget(
        _wrapApp(
          child: Scaffold(
            body: CredentialDetailPane(
              key: const ValueKey('detail_totp8_chip'),
              item: totp8Item,
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('TOTP ($formatted)'), findsOneWidget);
    });

    testWidgets('ExtensionSetupSheet disables Copy PIN without bridge and uses confidential clipboard when present', (tester) async {
      final confidentialCopied = <String>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(nativeChannel, (call) async {
        if (call.method == 'copyConfidential') {
          final args = call.arguments as Map<dynamic, dynamic>?;
          if (args?['text'] != null) {
            confidentialCopied.add(args!['text'].toString());
          }
          return true;
        }
        return true;
      });

      // 1. Without bridge -> Copy PIN disabled
      await tester.pumpWidget(
        _wrapApp(
          child: Scaffold(
            body: SingleChildScrollView(
              child: ExtensionSetupSheet(
                detectFirefoxOverride: () async => const [],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final disabledBtn = tester.widget<IconButton>(
        find.byKey(const ValueKey('setup_sheet_copy_pin_btn')),
      );
      expect(disabledBtn.onPressed, isNull);

      // 2. With running bridge -> Copy PIN routes through ClipboardService.copySecurely
      final bridge = BrowserBridgeService(
        isUnlocked: () => true,
        getItems: () => const [],
      );
      await tester.runAsync(() => bridge.start(port: 0));
      addTearDown(bridge.stop);

      await tester.pumpWidget(
        _wrapApp(
          child: Scaffold(
            body: SingleChildScrollView(
              child: ExtensionSetupSheet(
                key: const ValueKey('sheet_with_bridge'),
                bridgeOverride: bridge,
                detectFirefoxOverride: () async => const [],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('setup_sheet_copy_pin_btn')));
      await tester.pump();
      expect(confidentialCopied, [bridge.pairingCode]);

      // Cancel scheduled clear timer & advance past 2s UI copy badge timer cleanly
      ClipboardService.cancelScheduledClear();
      await tester.pump(const Duration(seconds: 3));
    });
  });

  group('Android Autofill auth trampoline source invariant', () {
    test('MultiPadAutofillService sets EXTRA_QUICK_FILL_PENDING=true when EXTRA_AUTOFILL_AUTH_MODE=true', () {
      final src = File(
        'android/app/src/main/kotlin/com/multipad/multipad/MultiPadAutofillService.kt',
      ).readAsStringSync();
      expect(
        src,
        contains('putExtra(MainActivity.EXTRA_QUICK_FILL_PENDING, true)'),
      );
      expect(
        src,
        isNot(contains('putExtra(MainActivity.EXTRA_QUICK_FILL_PENDING, false)')),
      );
    });
  });
}
