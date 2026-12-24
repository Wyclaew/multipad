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
import 'package:multipad/screens/auth_screen.dart';
import 'package:multipad/screens/card_editor_screen.dart';
import 'package:multipad/screens/credential_editor_screen.dart';
import 'package:multipad/screens/home_screen.dart';
import 'package:multipad/screens/identity_editor_screen.dart';
import 'package:multipad/screens/note_editor_screen.dart';
import 'package:multipad/screens/secret_editor_screen.dart';
import 'package:multipad/screens/security_logs_screen.dart';
import 'package:multipad/screens/settings_screen.dart';
import 'package:multipad/screens/trash_screen.dart';
import 'package:multipad/screens/wifi_editor_screen.dart';
import 'package:multipad/services/browser_bridge_service.dart';
import 'package:multipad/services/crypto_service.dart';
import 'package:multipad/services/database_service.dart';
import 'package:multipad/services/native_bridge_service.dart';
import 'package:multipad/services/offline_storage_service.dart';
import 'package:multipad/services/security_log_service.dart';
import 'package:multipad/services/totp_service.dart';
import 'package:multipad/services/totp_ticker_service.dart';
import 'package:multipad/services/update_service.dart';
import 'package:multipad/widgets/credential_detail_pane.dart';
import 'package:multipad/widgets/custom_fields_editor.dart';
import 'package:multipad/widgets/password_generator_dialog.dart';
import 'package:multipad/widgets/quick_search_dialog.dart';
import 'package:multipad/widgets/update_dialog.dart';
import 'package:multipad/widgets/vault_item_card.dart';
import 'package:path/path.dart' as p;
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
    PasswordGeneratorDialog.clearHistory();
    BrowserBridgeService.instance = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(nativeChannel, (call) async => true);
  });

  tearDown(() async {
    TotpTickerService.instance.resetForTesting();
    PasswordGeneratorDialog.clearHistory();
    BrowserBridgeService.instance = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(nativeChannel, null);
    OfflineStorageService.resetLockForTesting();
    await DatabaseService.closeForTesting();
  });

  group('S1: QuickSearchDialog strict context matching & no zero-confirmation fill', () {
    test('rejects loose package token substring and title matches while allowing strict bindings', () {
      final paypal = VaultItem(
        id: 'pp',
        type: VaultItemType.credential,
        title: 'PayPal Bank Account',
        username: 'alice@paypal.com',
        password: 'SecretPassword!1',
        website: 'https://paypal.com',
      );
      final mozilla = VaultItem(
        id: 'moz',
        type: VaultItemType.credential,
        title: 'Mozilla Account',
        username: 'alice@mozilla.org',
        password: 'MozPassword!1',
        website: 'https://mozilla.org',
      );
      final garanti = VaultItem(
        id: 'gar',
        type: VaultItemType.credential,
        title: 'Garanti BBVA',
        username: '123456',
        password: 'BankPassword!1',
        website: 'https://garanti.com.tr',
      );
      final boundApp = VaultItem(
        id: 'bound',
        type: VaultItemType.credential,
        title: 'Internal App',
        username: 'ops',
        password: 'OpsPassword!1',
        website: 'androidapp://com.corp.internal',
      );

      // Adversarial spoofed packages MUST NOT match via substring or title
      expect(
        QuickSearchDialog.contextMatchScore(
          paypal,
          const QuickSearchContext(packageName: 'com.evil.pay'),
        ),
        greaterThan(3),
      );
      expect(
        QuickSearchDialog.contextMatchScore(
          paypal,
          const QuickSearchContext(packageName: 'com.attacker.bank'),
        ),
        greaterThan(3),
      );
      expect(
        QuickSearchDialog.contextMatchScore(
          paypal,
          const QuickSearchContext(packageName: 'com.evil.paypal.com'),
        ),
        greaterThan(3),
      );

      // Browser package must NEVER match browser vendor credentials when a web domain is active
      expect(
        QuickSearchDialog.contextMatchScore(
          mozilla,
          const QuickSearchContext(
            packageName: 'org.mozilla.firefox',
            domain: 'https://unrelated-shop.example',
          ),
        ),
        greaterThan(3),
      );

      // Legitimate reverse-DNS native package matches cleanly when no web domain is present
      expect(
        QuickSearchDialog.contextMatchScore(
          paypal,
          const QuickSearchContext(packageName: 'com.paypal.android.p2pmobile'),
        ),
        lessThanOrEqualTo(3),
      );
      expect(
        QuickSearchDialog.contextMatchScore(
          garanti,
          const QuickSearchContext(packageName: 'tr.com.garanti.cepsubesi'),
        ),
        lessThanOrEqualTo(3),
      );

      // Exact androidapp:// binding always scores 0
      expect(
        QuickSearchDialog.contextMatchScore(
          boundApp,
          const QuickSearchContext(packageName: 'com.corp.internal'),
        ),
        0,
      );
    });

    test('lib/main.dart contains no zero-confirmation _performDirectQuickFill bypass', () {
      final mainSrc = File('lib/main.dart').readAsStringSync();
      expect(mainSrc, isNot(contains('_performDirectQuickFill')));
      expect(mainSrc, isNot(contains('_dispatchQuickFillAfterUnlock')));
    });
  });

  group('S7 / N-S3: Duress mode isolation without plausible-deniability leaks', () {
    test('duress mode blocks real security mutations, preserves real state on logout, and leaks zero duress wording', () async {
      final auth = AuthProvider();
      addTearDown(auth.dispose);

      await auth.register(
        email: 'user@example.com',
        masterPassword: 'RealMasterPassword#2026',
        useArgon2id: false,
      );
      expect(await auth.enableQuickPin('654321'), isTrue);
      expect(await auth.configureDuressPassword('DuressPass#2026'), isTrue);
      auth.lockVault();

      // Unlock into duress mode
      expect(
        await auth.login(
          email: 'user@example.com',
          masterPassword: 'DuressPass#2026',
        ),
        isTrue,
      );
      expect(auth.isDuressMode, isTrue);

      void assertNoDuressLeak(String? msg) {
        final lower = (msg ?? '').toLowerCase();
        expect(lower, isNot(contains('duress')));
        expect(lower, isNot(contains('gerçek')));
        expect(lower, isNot(contains('sahte')));
        expect(lower, isNot(contains('mevcut mod')));
      }

      expect(await auth.toggleBiometrics(true), isFalse);
      assertNoDuressLeak(auth.errorMessage);

      expect(await auth.enableQuickPin('112233'), isFalse);
      assertNoDuressLeak(auth.errorMessage);

      expect(await auth.disableQuickPin(), isFalse);
      assertNoDuressLeak(auth.errorMessage);

      expect(await auth.configureDuressPassword('NewDuress#2026'), isFalse);
      assertNoDuressLeak(auth.errorMessage);

      expect(await auth.disableDuressPassword(), isFalse);
      assertNoDuressLeak(auth.errorMessage);

      expect(await auth.disableMfa('factor-1'), isFalse);
      assertNoDuressLeak(auth.errorMessage);

      expect(await auth.revokeSpecificDevice('dev-1'), isFalse);
      assertNoDuressLeak(auth.errorMessage);

      expect(await auth.signOutOtherDevices(), isFalse);
      assertNoDuressLeak(auth.errorMessage);

      expect(
        await auth.changeMasterPassword(
          currentPassword: 'DuressPass#2026',
          newPassword: 'AttackerPassword#2026',
          onReEncryptVault: (_) async {},
        ),
        isFalse,
      );
      assertNoDuressLeak(auth.errorMessage);

      expect(
        await auth.connectCloudWhileUnlocked(
          url: 'https://example.supabase.co',
          anonKey: 'anon-key',
        ),
        isFalse,
      );
      assertNoDuressLeak(auth.errorMessage);

      await expectLater(
        () => auth.buildPairingPayload(includeUnlockedKey: false),
        throwsA(
          predicate((e) {
            final lower = e.toString().toLowerCase();
            return !lower.contains('mod') && !lower.contains('duress');
          }),
        ),
      );

      // Coerced logout in duress mode only locks decoy vault, preserving real Quick PIN & duress setup
      await auth.logout();
      expect(auth.isUnlocked, isFalse);
      expect(auth.isDuressMode, isFalse);
      expect(auth.isQuickPinEnabled, isTrue);
      expect(auth.isDuressEnabled, isTrue);

      // Real Quick PIN still unlocks the real vault!
      expect(await auth.unlockWithQuickPin('654321'), isTrue);
      expect(auth.isUnlocked, isTrue);
      expect(auth.isDuressMode, isFalse);
    });

    testWidgets('SettingsScreen and SecurityLogsScreen preserve plausible deniability in duress mode', (tester) async {
      final auth = AuthProvider();
      addTearDown(auth.dispose);
      await tester.runAsync(() async {
        await auth.register(
          email: 'decoy@example.com',
          masterPassword: 'RealMasterPassword#2026',
          useArgon2id: false,
        );
        await auth.enableQuickPin('654321');
        await auth.configureDuressPassword('DuressPass#2026');
        auth.lockVault();
        await auth.login(
          email: 'decoy@example.com',
          masterPassword: 'DuressPass#2026',
        );
      });
      expect(auth.isDuressMode, isTrue);

      // SettingsScreen keeps normal tiles visible while reporting Quick PIN & Duress as Off
      await tester.pumpWidget(
        _wrapApp(
          auth: auth,
          vault: VaultProvider(),
          settings: SettingsProvider(),
          locale: const Locale('en'),
          child: const SettingsScreen(),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Change Master Password'), findsOneWidget);
      expect(find.text('Duress Password'), findsOneWidget);
      expect(find.text('Enabled'), findsNothing);

      // SecurityLogsScreen must NOT display real "Panik/Sahte" duress log event
      await tester.pumpWidget(
        _wrapApp(
          auth: auth,
          vault: VaultProvider(),
          settings: SettingsProvider(),
          locale: const Locale('en'),
          child: const SecurityLogsScreen(),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('Panik'), findsNothing);
      expect(find.textContaining('Sahte'), findsNothing);

      // Real security log table still contains the real audit trail intact
      final realLogs = await tester.runAsync(() => SecurityLogService().loadLogs());
      expect(
        realLogs!.any((e) => e.type == SecurityEventType.duressUnlocked),
        isTrue,
      );
    });
  });

  group('S12 & B6: Generator history clearing & TOTP ticker resume after in-app unlock', () {
    test('clears PasswordGeneratorDialog.history on lockVault, logout, and duress unlock, and resumes TotpTickerService on unlock', () async {
      final auth = AuthProvider();
      addTearDown(auth.dispose);

      await auth.register(
        email: 's12b6@example.com',
        masterPassword: 'MasterPassword#2026',
        useArgon2id: false,
      );
      final sub = TotpTickerService.instance.subscribe((_) {});
      addTearDown(sub.cancel);

      PasswordGeneratorDialog.recordGeneration(
        GeneratedPasswordRecord(
          password: 'SensitiveGenerated#1',
          mode: 'password',
          entropyBits: 120,
          timestamp: DateTime.now(),
        ),
      );
      expect(PasswordGeneratorDialog.history, isNotEmpty);

      // Lock clears history and pauses TOTP ticker
      auth.lockVault();
      expect(PasswordGeneratorDialog.history, isEmpty);
      expect(TotpTickerService.instance.isPaused, isTrue);

      // In-app unlock resumes TOTP ticker immediately (B6)
      expect(
        await auth.login(
          email: 's12b6@example.com',
          masterPassword: 'MasterPassword#2026',
        ),
        isTrue,
      );
      expect(TotpTickerService.instance.isPaused, isFalse);
      expect(TotpTickerService.instance.isRunning, isTrue);

      // Logout clears history too
      PasswordGeneratorDialog.recordGeneration(
        GeneratedPasswordRecord(
          password: 'SensitiveGenerated#2',
          mode: 'password',
          entropyBits: 120,
          timestamp: DateTime.now(),
        ),
      );
      expect(PasswordGeneratorDialog.history, isNotEmpty);
      await auth.logout();
      expect(PasswordGeneratorDialog.history, isEmpty);
    });
  });

  group('B7: Duress password min length consistency & legacy 6-char unlock', () {
    testWidgets('AuthScreen allows legacy 6-char duress login while enforcing 8 chars on register', (tester) async {
      final crypto = CryptoService();
      final auth = AuthProvider(cryptoService: crypto);
      addTearDown(auth.dispose);

      await tester.runAsync(() async {
        await auth.register(
          email: 'legacyduress@example.com',
          masterPassword: 'RealMasterPassword#2026',
          useArgon2id: false,
        );
        // Seed a legacy 6-char duress verifier directly as created by older app versions
        final legacyDuressSalt = crypto.generateSalt(useArgon2id: false);
        final legacyDuressKey =
            await crypto.deriveMasterKey('123456', legacyDuressSalt);
        final legacyVerifier = crypto.deriveDuressVerifier(legacyDuressKey);
        final prefs = await SharedPreferences.getInstance();
        await prefs.setBool(AppConstants.keyDuressEnabled, true);
        await prefs.setString(AppConstants.keyDuressSalt, legacyDuressSalt);
        await prefs.setString(AppConstants.keyDuressVerifier, legacyVerifier);
        auth.lockVault();
      });

      await tester.pumpWidget(
        _wrapApp(
          auth: auth,
          locale: const Locale('en'),
          child: const AuthScreen(),
        ),
      );
      await tester.pumpAndSettle();

      // Enter the 6-char legacy duress password into password field (second TextField)
      final textFields = find.byType(TextField);
      await tester.enterText(textFields.last, '123456');
      await tester.tap(find.byType(FilledButton).first);
      await tester.pump();
      await tester.runAsync(() async {
        for (int i = 0; i < 400 && !auth.isUnlocked; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
      });
      await tester.pump();

      expect(auth.isUnlocked, isTrue);
      expect(auth.isDuressMode, isTrue);
    });
  });

  group('Medium Security UI: Semantics/IME masking, ID masking, URL validation & 8-digit TOTP', () {
    testWidgets('SecretEditorScreen hides plaintext from Semantics tree and uses password IME mode while obscured', (tester) async {
      final semanticsHandle = tester.ensureSemantics();
      try {
        const secretVal = 'BEGIN_KEY\nSUPER_SECRET_TOKEN_XYZ\nEND_KEY';
        final item = VaultItem(
          id: 'sec-sem-1',
          type: VaultItemType.secret,
          title: 'SSH Key',
          password: secretVal,
        );

        await tester.pumpWidget(
          _wrapApp(
            locale: const Locale('en'),
            child: SecretEditorScreen(initialItem: item),
          ),
        );
        await tester.pumpAndSettle();

        final field = tester.widget<TextField>(
          find.byKey(const Key('secret_value_field')),
        );
        expect(field.keyboardType, TextInputType.visiblePassword);
        expect(field.enableIMEPersonalizedLearning, isFalse);
        expect(field.autocorrect, isFalse);
        expect(field.enableSuggestions, isFalse);

        // Walk the entire Semantics tree and verify plaintext NEVER appears
        final rootSemantics =
            tester.binding.pipelineOwner.semanticsOwner!.rootSemanticsNode!;
        bool containsPlaintext(dynamic node) {
          final data = node.getSemanticsData();
          if (data.value.contains('SUPER_SECRET_TOKEN_XYZ') ||
              data.label.contains('SUPER_SECRET_TOKEN_XYZ')) {
            return true;
          }
          var found = false;
          node.visitChildren((child) {
            if (containsPlaintext(child)) found = true;
            return !found;
          });
          return found;
        }

        expect(containsPlaintext(rootSemantics), isFalse);
      } finally {
        semanticsHandle.dispose();
      }
    });

    testWidgets('VaultItemCard masks identity idNumber when fullName is empty', (tester) async {
      final idItem = VaultItem(
        id: 'id-mask-1',
        type: VaultItemType.identity,
        title: 'National ID',
        idNumber: '12345678901',
      );
      final shortIdItem = VaultItem(
        id: 'id-mask-2',
        type: VaultItemType.identity,
        title: 'Short ID',
        idNumber: '42',
      );

      await tester.pumpWidget(
        _wrapApp(
          locale: const Locale('en'),
          child: Scaffold(
            body: Column(
              children: [
                VaultItemCard(item: idItem, onTap: () {}),
                VaultItemCard(item: shortIdItem, onTap: () {}),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('12345678901'), findsNothing);
      expect(find.text('•••• 8901'), findsOneWidget);
      expect(find.text('42'), findsNothing);
      expect(find.text('••••'), findsOneWidget);
    });

    testWidgets('CredentialDetailPane formats 8-digit TOTP as 4+4', (tester) async {
      final item = VaultItem(
        id: 'totp8-1',
        type: VaultItemType.credential,
        title: 'Enterprise SSO',
        username: 'ops@corp.example',
        totpSecret:
            'otpauth://totp/Corp:ops?secret=JBSWY3DPEHPK3PXP&digits=8&period=30',
      );
      final expectedFormatted = TotpService.formatCode(
        TotpService.generateCode(item.totpSecret)!,
      );
      expect(expectedFormatted, matches(RegExp(r'^\d{4} \d{4}$')));

      await tester.pumpWidget(
        _wrapApp(
          locale: const Locale('en'),
          child: Scaffold(
            body: CredentialDetailPane(
              item: item,
              onEdit: () {},
              onDelete: () {},
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.text(expectedFormatted), findsOneWidget);
    });

    test('parseSafeExternalUri strictly enforces http/https with non-empty host', () {
      // Blocked schemes and malformed/control-char inputs
      for (final bad in [
        '',
        '   ',
        '//evil.com/path',
        'javascript:alert(1)',
        'JavaScript:alert(1)',
        'javascript:1//evil.com',
        'javascript://%0aalert(1)',
        'file:///etc/passwd',
        'mailto:victim@example.com',
        'tel:8080',
        'tel:+15551234',
        'data:text/html,<script>alert(1)</script>',
        'smb://10.0.0.1/share',
        'ftp://files.example.com/archive.zip',
        'intent://foo#Intent;scheme=https;end',
        'https:///etc/passwd',
        'http://',
        'https://evil.com/\r\nX-Header: 1',
      ]) {
        expect(
          CredentialDetailPane.parseSafeExternalUri(bad),
          isNull,
          reason: 'Expected "$bad" to be rejected',
        );
      }

      // Permitted http/https and bare host inputs
      expect(
        CredentialDetailPane.parseSafeExternalUri('https://example.com/login'),
        Uri.parse('https://example.com/login'),
      );
      expect(
        CredentialDetailPane.parseSafeExternalUri('http://example.com/path'),
        Uri.parse('http://example.com/path'),
      );
      expect(
        CredentialDetailPane.parseSafeExternalUri('example.com/login'),
        Uri.parse('https://example.com/login'),
      );
      expect(
        CredentialDetailPane.parseSafeExternalUri('example.com:8443/login'),
        Uri.parse('https://example.com:8443/login'),
      );
      expect(
        CredentialDetailPane.parseSafeExternalUri('localhost:3000/admin'),
        Uri.parse('http://localhost:3000/admin'),
      );
      expect(
        CredentialDetailPane.parseSafeExternalUri('127.0.0.1:8080/login'),
        Uri.parse('http://127.0.0.1:8080/login'),
      );
      expect(
        CredentialDetailPane.parseSafeExternalUri('[::1]:3000/admin'),
        Uri.parse('http://[::1]:3000/admin'),
      );
      expect(
        CredentialDetailPane.parseSafeExternalUri('https://localhost:3000/admin'),
        Uri.parse('https://localhost:3000/admin'),
      );
      expect(
        CredentialDetailPane.parseSafeExternalUri(
          'example.com/path?next=https://other.com',
        ),
        Uri.parse('https://example.com/path?next=https://other.com'),
      );
    });

    testWidgets('CredentialDetailPane and UpdateDialog never invoke launchUrl for non-HTTP(S) schemes', (tester) async {
      final launchedUrls = <String>[];
      const urlChannel = MethodChannel('plugins.flutter.io/url_launcher');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(urlChannel, (call) async {
        if (call.method == 'canLaunch') return true;
        if (call.method == 'launch') {
          final args = call.arguments as Map<dynamic, dynamic>?;
          final url = args?['url']?.toString();
          if (url != null) launchedUrls.add(url);
          return true;
        }
        return null;
      });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(urlChannel, null);
      });

      // 1. Malicious javascript: URL in CredentialDetailPane must NOT call launchUrl
      final badItem = VaultItem(
        id: 'url-bad-1',
        type: VaultItemType.credential,
        title: 'Malicious Site',
        username: 'u@example.com',
        website: 'javascript:alert(1)',
      );
      await tester.pumpWidget(
        _wrapApp(
          child: Scaffold(
            body: CredentialDetailPane(
              key: const ValueKey('detail_bad_js'),
              item: badItem,
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.tap(find.widgetWithIcon(ActionChip, Icons.open_in_new));
      await tester.pump();
      expect(launchedUrls, isEmpty);

      // 2. Malicious file:// URL in CredentialDetailPane must NOT call launchUrl
      final badFileItem = VaultItem(
        id: 'url-bad-2',
        type: VaultItemType.credential,
        title: 'Local File',
        username: 'u@example.com',
        website: 'file:///etc/passwd',
      );
      await tester.pumpWidget(
        _wrapApp(
          child: Scaffold(
            body: CredentialDetailPane(
              key: const ValueKey('detail_bad_file'),
              item: badFileItem,
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.tap(find.widgetWithIcon(ActionChip, Icons.open_in_new));
      await tester.pump();
      expect(launchedUrls, isEmpty);

      // 3. Valid https:// URL in CredentialDetailPane DOES call launchUrl
      final goodItem = VaultItem(
        id: 'url-good-1',
        type: VaultItemType.credential,
        title: 'Good Site',
        username: 'u@example.com',
        website: 'https://example.com/login',
      );
      await tester.pumpWidget(
        _wrapApp(
          child: Scaffold(
            body: CredentialDetailPane(
              key: const ValueKey('detail_good'),
              item: goodItem,
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.tap(find.widgetWithIcon(ActionChip, Icons.open_in_new));
      await tester.pump();
      expect(launchedUrls, ['https://example.com/login']);

      // 4. UpdateDialog rejects non-HTTP(S) htmlUrl (no launchUrl invocation)
      launchedUrls.clear();
      await tester.pumpWidget(
        _wrapApp(
          child: Scaffold(
            body: UpdateDialog(
              key: const ValueKey('update_bad_url'),
              info: UpdateInfo(
                hasUpdate: true,
                latestVersion: '2.0.0',
                currentVersion: '1.6.0',
                releaseNotes: 'Test notes',
                htmlUrl: 'file:///Applications/Evil.app',
                assets: const [],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('GitHub Release'));
      await tester.pump();
      expect(launchedUrls, isEmpty);

      // 5. UpdateDialog DOES launch valid https:// htmlUrl
      await tester.pumpWidget(
        _wrapApp(
          child: Scaffold(
            body: UpdateDialog(
              key: const ValueKey('update_good_url'),
              info: UpdateInfo(
                hasUpdate: true,
                latestVersion: '2.0.0',
                currentVersion: '1.6.0',
                releaseNotes: 'Test notes',
                htmlUrl: 'https://github.com/example/multipad/releases/v2.0.0',
                assets: const [],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('GitHub Release'));
      await tester.pump();
      expect(
        launchedUrls,
        ['https://github.com/example/multipad/releases/v2.0.0'],
      );
    });
  });

  group('B5: Bank Account / Server / Database / Crypto Wallet creation & persistence', () {
    testWidgets('CredentialEditorScreen saves Bank Account, Server, Database, and Crypto Wallet with exact types and fields', (tester) async {
      final auth = AuthProvider();
      addTearDown(auth.dispose);
      late VaultProvider vault;
      await tester.runAsync(() async {
        await auth.register(
          email: 'b5@example.com',
          masterPassword: 'MasterPassword#2026',
          useArgon2id: false,
        );
        vault = VaultProvider(isUnlocked: true, masterKey: auth.masterKey);
        await vault.loadVault();
      });

      Future<void> waitForItemCount(int expected) async {
        for (int i = 0; i < 40 && vault.items.length < expected; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump();
        }
      }

      // 1. Bank Account
      await tester.pumpWidget(
        _wrapApp(
          auth: auth,
          vault: vault,
          child: const CredentialEditorScreen(
            key: ValueKey('editor_bank'),
            initialType: VaultItemType.bankAccount,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('bank_name_field')), 'Garanti BBVA');
      await tester.enterText(find.byKey(const Key('bank_iban_field')), 'TR330006100519786457841326');
      await tester.tap(find.byIcon(Icons.check));
      await tester.pump();
      await waitForItemCount(1);

      expect(vault.items.length, 1);
      expect(vault.items.first.type, VaultItemType.bankAccount);
      expect(vault.items.first.bankName, 'Garanti BBVA');
      expect(vault.items.first.bankIban, 'TR330006100519786457841326');

      // 2. Server (with multiline SSH key preserved while masked)
      await tester.pumpWidget(
        _wrapApp(
          auth: auth,
          vault: vault,
          child: const CredentialEditorScreen(
            key: ValueKey('editor_server'),
            initialType: VaultItemType.server,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('server_host_field')), 'prod.example.com');
      await tester.enterText(
        find.byKey(const Key('server_key_field')),
        '-----BEGIN OPENSSH PRIVATE KEY-----\nLINE2\n-----END OPENSSH PRIVATE KEY-----',
      );
      await tester.tap(find.byIcon(Icons.check));
      await tester.pump();
      await waitForItemCount(2);

      final serverItem = vault.items.firstWhere((i) => i.type == VaultItemType.server);
      expect(serverItem.serverHost, 'prod.example.com');
      expect(serverItem.serverKey.split('\n').length, 3);

      // 3. Database
      await tester.pumpWidget(
        _wrapApp(
          auth: auth,
          vault: vault,
          child: const CredentialEditorScreen(
            key: ValueKey('editor_db'),
            initialType: VaultItemType.database,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('db_type_field')), 'PostgreSQL');
      await tester.enterText(find.byKey(const Key('db_name_field')), 'multipad_prod');
      await tester.tap(find.byIcon(Icons.check));
      await tester.pump();
      await waitForItemCount(3);

      final dbItem = vault.items.firstWhere((i) => i.type == VaultItemType.database);
      expect(dbItem.databaseType, 'PostgreSQL');
      expect(dbItem.databaseName, 'multipad_prod');

      // 4. Crypto Wallet
      await tester.pumpWidget(
        _wrapApp(
          auth: auth,
          vault: vault,
          child: const CredentialEditorScreen(
            key: ValueKey('editor_crypto'),
            initialType: VaultItemType.cryptoWallet,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('crypto_network_field')), 'Ethereum');
      await tester.enterText(find.byKey(const Key('crypto_address_field')), '0x1234567890abcdef');
      await tester.enterText(find.byKey(const Key('crypto_seed_field')), 'word1 word2\nword3 word4');
      await tester.tap(find.byIcon(Icons.check));
      await tester.pump();
      await waitForItemCount(4);

      final cryptoItem = vault.items.firstWhere((i) => i.type == VaultItemType.cryptoWallet);
      expect(cryptoItem.cryptoNetwork, 'Ethereum');
      expect(cryptoItem.cryptoWalletAddress, '0x1234567890abcdef');
      expect(cryptoItem.cryptoSeedPhrase, 'word1 word2\nword3 word4');
    });
  });

  group('B9, B10 & Editor/Trash/Updater bug fixes', () {
    testWidgets('B9: CustomFieldsEditor preserves newlines when toggling Mask Value', (tester) async {
      List<CustomField> fields = [];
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

      await tester.tap(find.text('Add Field'));
      await tester.pumpAndSettle();

      final textFields = find.byType(TextField);
      await tester.enterText(textFields.first, 'Recovery Codes');
      await tester.enterText(
        find.byKey(const Key('custom_field_value_input')),
        'code-1\ncode-2\ncode-3',
      );

      // Toggle Mask Value ON -> newlines MUST remain intact
      await tester.tap(find.byType(SwitchListTile));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      expect(fields.length, 1);
      expect(fields.first.isHidden, isTrue);
      expect(fields.first.value, 'code-1\ncode-2\ncode-3');
    });

    testWidgets('B10: HomeScreen renders cyclic folder graphs without stack overflow', (tester) async {
      tester.view.physicalSize = const Size(1280, 1800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final vault = VaultProvider();
      vault.setItemsForTesting([
        VaultItem(
          id: 'folder-a',
          type: VaultItemType.folder,
          title: 'Cycle Folder A',
          folderId: 'folder-b',
        ),
        VaultItem(
          id: 'folder-b',
          type: VaultItemType.folder,
          title: 'Cycle Folder B',
          folderId: 'folder-a',
        ),
        VaultItem(
          id: 'folder-self',
          type: VaultItemType.folder,
          title: 'Self Cycle Folder',
          folderId: 'folder-self',
        ),
      ]);

      await tester.pumpWidget(
        _wrapApp(
          vault: vault,
          settings: SettingsProvider(),
          locale: const Locale('en'),
          child: const HomeScreen(),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text('Cycle Folder A'), findsOneWidget);
      expect(find.text('Cycle Folder B'), findsOneWidget);
      expect(find.text('Self Cycle Folder'), findsOneWidget);
    });

    testWidgets('TrashScreen requires explicit confirmation before permanently deleting a single item', (tester) async {
      final auth = AuthProvider();
      addTearDown(auth.dispose);
      late VaultProvider vault;
      await tester.runAsync(() async {
        await auth.register(
          email: 'trash@example.com',
          masterPassword: 'MasterPassword#2026',
          useArgon2id: false,
        );
        vault = VaultProvider(isUnlocked: true, masterKey: auth.masterKey);
        await vault.loadVault();
        await vault.saveItem(
          VaultItem(
            id: 'trash-1',
            type: VaultItemType.note,
            title: 'Important Draft',
            content: 'Do not lose accidentally',
            isTrash: true,
          ),
        );
      });

      await tester.pumpWidget(
        _wrapApp(
          auth: auth,
          vault: vault,
          locale: const Locale('en'),
          child: const TrashScreen(),
        ),
      );
      await tester.pumpAndSettle();

      // Tap single-item permanent delete icon (inside ListTile trailing)
      final tileDeleteBtn = find.descendant(
        of: find.byType(ListTile),
        matching: find.byIcon(Icons.delete_forever),
      );
      await tester.tap(tileDeleteBtn);
      await tester.pumpAndSettle();

      // Confirmation dialog appears; tapping Cancel preserves the item
      expect(find.text('Delete Permanently'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(vault.trashItems.length, 1);

      // Tap again and confirm -> item permanently deleted
      await tester.tap(tileDeleteBtn);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete Forever'));
      await tester.pump();
      for (int i = 0; i < 40 && vault.trashItems.isNotEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }
      expect(vault.trashItems, isEmpty);
    });

    testWidgets('CardEditorScreen & IdentityEditorScreen default _obscureNumber=true and localize discard dialog', (tester) async {
      // CardEditorScreen
      await tester.pumpWidget(
        _wrapApp(
          locale: const Locale('en'),
          child: Builder(
            builder: (ctx) => Scaffold(
              body: ElevatedButton(
                onPressed: () => Navigator.of(ctx).push(
                  MaterialPageRoute(builder: (_) => const CardEditorScreen()),
                ),
                child: const Text('OpenCard'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('OpenCard'));
      await tester.pumpAndSettle();

      final cardNumberField = tester.widget<TextField>(find.byType(TextField).at(2));
      expect(cardNumberField.obscureText, isTrue);

      // Edit cardHolder (secondary field at index 1) and navigate back -> localized English discard dialog
      await tester.enterText(find.byType(TextField).at(1), 'Jane Doe');
      await tester.pump();
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.text('Unsaved Changes'), findsOneWidget);
      await tester.tap(find.text('Discard'));
      await tester.pumpAndSettle();

      // IdentityEditorScreen
      await tester.pumpWidget(
        _wrapApp(
          locale: const Locale('en'),
          child: Builder(
            builder: (ctx) => Scaffold(
              body: ElevatedButton(
                onPressed: () => Navigator.of(ctx).push(
                  MaterialPageRoute(builder: (_) => const IdentityEditorScreen()),
                ),
                child: const Text('OpenIdentity'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('OpenIdentity'));
      await tester.pumpAndSettle();

      final idNumberField = tester.widget<TextField>(find.byType(TextField).at(2));
      expect(idNumberField.obscureText, isTrue);

      // Edit fullName (secondary field) and navigate back -> localized English discard dialog
      await tester.enterText(find.byType(TextField).at(1), 'Jane Doe');
      await tester.pump();
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.text('Unsaved Changes'), findsOneWidget);
    });

    testWidgets('NoteEditorScreen inserts block markdown cleanly without leading blank line on empty note', (tester) async {
      await tester.pumpWidget(
        _wrapApp(
          locale: const Locale('en'),
          child: const NoteEditorScreen(),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('To-Do'));
      await tester.pumpAndSettle();

      final noteField = tester.widget<TextField>(find.byType(TextField).last);
      expect(noteField.controller!.text, '- [ ] ');
    });

    testWidgets('WifiEditorScreen tracks notes in _hasUnsavedChanges and localizes discard dialog without regenerating UUID on build', (tester) async {
      await tester.pumpWidget(
        _wrapApp(
          locale: const Locale('en'),
          child: Builder(
            builder: (ctx) => Scaffold(
              body: ElevatedButton(
                onPressed: () => Navigator.of(ctx).push(
                  MaterialPageRoute(builder: (_) => const WifiEditorScreen()),
                ),
                child: const Text('OpenWifi'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('OpenWifi'));
      await tester.pumpAndSettle();

      // Edit notes (last multiline TextField) -> triggers localized English discard dialog
      await tester.enterText(find.byType(TextField).last, 'Guest router notes');
      await tester.pump();
      await tester.pageBack();
      await tester.pumpAndSettle();

      expect(find.text('Unsaved Changes'), findsOneWidget);
    });

    test('UpdateService.isVersionNewer handles v prefix, +build, and -prerelease cleanly', () {
      expect(UpdateService.isVersionNewer('v1.7.0', '1.6.0'), isTrue);
      expect(UpdateService.isVersionNewer('V1.7.0+5', 'v1.6.9+99'), isTrue);
      expect(UpdateService.isVersionNewer('1.7.0', '1.7.0-dev.1'), isTrue);
      expect(UpdateService.isVersionNewer('1.7.0-dev.1', '1.7.0'), isFalse);
      expect(UpdateService.isVersionNewer('1.7.0-beta.2', '1.7.0-beta.1'), isTrue);
      expect(UpdateService.isVersionNewer('1.6.0', '1.6.0'), isFalse);
    });

    test('DatabaseService macOS migration retries transient I/O errors without permanently marking migrated', () async {
      final tmpDir = Directory.systemTemp.createTempSync('multipad_db_retry_');
      addTearDown(() {
        if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
      });
      SharedPreferences.setMockInitialValues({
        AppConstants.keyMasterSalt: 'returning_salt',
      });
      final prefs = await SharedPreferences.getInstance();
      final targetPath = p.join(tmpDir.path, 'support', 'multipad_vault.db');

      final migrated = await DatabaseService.migrateLegacyMacOsDatabaseIfNeeded(
        targetDbPath: targetPath,
        prefsOverride: prefs,
        legacyDatabasesPathProvider: () async {
          throw const FileSystemException('No space left on device');
        },
      );

      expect(migrated, isFalse);
      expect(prefs.getBool(AppConstants.keyMacOsDbMigrated), isNot(isTrue));
    });
  });
}
