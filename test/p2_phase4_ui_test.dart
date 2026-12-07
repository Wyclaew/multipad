import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:multipad/constants.dart';
import 'package:multipad/l10n/app_localizations.dart';
import 'package:multipad/models/vault_folder.dart';
import 'package:multipad/models/vault_item.dart';
import 'package:multipad/providers/auth_provider.dart';
import 'package:multipad/providers/settings_provider.dart';
import 'package:multipad/providers/vault_provider.dart';
import 'package:multipad/screens/audit_screen.dart';
import 'package:multipad/screens/authenticator_screen.dart';
import 'package:multipad/screens/card_editor_screen.dart';
import 'package:multipad/screens/credential_editor_screen.dart';
import 'package:multipad/screens/help_faq_screen.dart';
import 'package:multipad/screens/home_screen.dart';
import 'package:multipad/screens/identity_editor_screen.dart';
import 'package:multipad/screens/license_editor_screen.dart';
import 'package:multipad/screens/note_editor_screen.dart';
import 'package:multipad/screens/secret_editor_screen.dart';
import 'package:multipad/screens/settings_screen.dart';
import 'package:multipad/screens/wifi_editor_screen.dart';
import 'package:multipad/services/browser_bridge_service.dart';
import 'package:multipad/services/clipboard_service.dart';
import 'package:multipad/services/totp_ticker_service.dart';
import 'package:multipad/widgets/attachments_section.dart';
import 'package:multipad/widgets/credential_detail_pane.dart';
import 'package:multipad/widgets/custom_fields_editor.dart';
import 'package:multipad/widgets/easter_egg_dialog.dart';
import 'package:multipad/widgets/folder_selector.dart';
import 'package:multipad/widgets/password_generator_dialog.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _OnlineStubVaultProvider extends VaultProvider {
  int loadVaultCalls = 0;

  @override
  bool get isOnlineSyncActive => true;

  @override
  Future<void> loadVault() async {
    loadVaultCalls++;
  }
}

class _CapturingVaultProvider extends VaultProvider {
  VaultItem? lastSaved;

  @override
  Future<void> saveItem(VaultItem item) async {
    lastSaved = item;
  }
}

Widget _wrapApp({
  required Widget child,
  AuthProvider? auth,
  VaultProvider? vault,
  SettingsProvider? settings,
  Locale locale = const Locale('tr'),
  ThemeMode themeMode = ThemeMode.light,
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
      theme: ThemeData(brightness: Brightness.light, useMaterial3: true),
      darkTheme: ThemeData(brightness: Brightness.dark, useMaterial3: true),
      themeMode: themeMode,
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
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    BrowserBridgeService.instance = null;
    PasswordGeneratorDialog.clearHistory();
    TotpTickerService.instance.resetForTesting();
  });

  tearDown(() {
    TotpTickerService.instance.resetForTesting();
  });

  // ===========================================================================
  // P2-1: Home Screen Simplification (Desktop & Mobile)
  // ===========================================================================
  group('P2-1: HomeScreen Sync moved into 3-dot menu & clean Add Sheet', () {
    testWidgets('Sync action is inside 3-dot PopupMenuButton, NOT standalone in AppBar', (tester) async {
      final vault = _OnlineStubVaultProvider()
        ..setItemsForTesting([
          VaultItem(
            id: 'cred-1',
            type: VaultItemType.credential,
            title: 'GitHub',
            username: 'octocat',
            password: 'Strong#Password123',
          ),
        ]);
      final settings = SettingsProvider();

      await tester.pumpWidget(
        _wrapApp(
          vault: vault,
          settings: settings,
          locale: const Locale('tr'),
          child: const HomeScreen(),
        ),
      );
      await tester.pumpAndSettle();

      // Must NOT have a standalone Sync IconButton in AppBar
      expect(
        find.descendant(
          of: find.byType(AppBar),
          matching: find.byIcon(Icons.sync_rounded),
        ),
        findsNothing,
      );

      // Must NOT expose Credential editor actions (Passkey / Reminder) on HomeScreen
      expect(find.byKey(const Key('cred_action_passkey')), findsNothing);
      expect(find.byKey(const Key('cred_action_2fa')), findsNothing);
      expect(find.byKey(const Key('cred_action_reminder')), findsNothing);

      // Open 3-dot menu -> Sync is present and invokes loadVault
      final callsBefore = vault.loadVaultCalls;
      await tester.tap(find.byKey(const Key('home_more_menu')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('home_menu_sync')), findsOneWidget);
      expect(find.text('Senkronize Et'), findsOneWidget);

      await tester.tap(find.byKey(const Key('home_menu_sync')));
      await tester.pumpAndSettle();
      expect(vault.loadVaultCalls, callsBefore + 1);
    });

    testWidgets('Add Item bottom sheet displays concise titles without verbose subtitles', (tester) async {
      final vault = VaultProvider()..setItemsForTesting([]);
      await tester.pumpWidget(
        _wrapApp(
          vault: vault,
          locale: const Locale('tr'),
          child: const HomeScreen(),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byType(FloatingActionButton));
      await tester.pumpAndSettle();

      expect(find.text('Güvenli Not'), findsOneWidget);
      expect(find.text('Hesap & Şifre'), findsOneWidget);
      expect(find.text('Ödeme Kartı'), findsOneWidget);
      // Old verbose subtitles must be gone
      expect(
        find.textContaining('Markdown, yapılacak listesi'),
        findsNothing,
      );
      expect(
        find.textContaining('Luhn doğrulama ve son kullanma'),
        findsNothing,
      );
    });
  });

  // ===========================================================================
  // P2-2: Credential Editor Simplification & Top-Right AppBar Actions
  // ===========================================================================
  group('P2-2: CredentialEditorScreen AppBar Actions & Clean Body', () {
    testWidgets('New credential hides 2FA, Passkey, and Reminder cards from body; AppBar icons activate them', (tester) async {
      final vault = VaultProvider()..setItemsForTesting([]);

      await tester.pumpWidget(
        _wrapApp(
          vault: vault,
          locale: const Locale('tr'),
          child: const CredentialEditorScreen(),
        ),
      );
      await tester.pumpAndSettle();

      // AppBar has 2FA, Passkey, Reminder buttons
      expect(find.byKey(const Key('cred_action_2fa')), findsOneWidget);
      expect(find.byKey(const Key('cred_action_passkey')), findsOneWidget);
      expect(find.byKey(const Key('cred_action_reminder')), findsOneWidget);

      // Form body must be clean: no empty 2FA input, no Passkey card, no Reminder card, no parenthetical examples
      expect(find.byKey(const Key('cred_totp_field')), findsNothing);
      expect(find.textContaining('Passkey (FIDO2'), findsNothing);
      expect(find.textContaining('örn. Google'), findsNothing);
      expect(find.text('Şifre Yenileme Hatırlatıcısı'), findsNothing);
      expect(find.text('Başlık'), findsOneWidget);

      // 1. Tap 2FA AppBar button -> reveals 2FA input field cleanly
      await tester.tap(find.byKey(const Key('cred_action_2fa')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('cred_totp_field')), findsOneWidget);

      // Entering valid Base32 shows live TOTP card
      await tester.enterText(
        find.byKey(const Key('cred_totp_field')),
        'JBSWY3DPEHPK3PXP',
      );
      await tester.pump();
      expect(find.byIcon(Icons.timer_outlined), findsOneWidget);

      // 2. Tap Passkey AppBar button -> opens dialog -> adds passkey card to body
      await tester.tap(find.byKey(const Key('cred_action_passkey')));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);

      final dialogFields = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      );
      await tester.enterText(dialogFields.at(0), 'github.com');
      await tester.tap(find.widgetWithText(FilledButton, 'Ekle'));
      await tester.pumpAndSettle();

      expect(find.text('github.com'), findsOneWidget);
      expect(find.text('Passkey'), findsOneWidget);

      // 3. Tap Reminder AppBar button -> opens dialog -> pick custom days -> highlights active bell icon
      expect(find.byIcon(Icons.notifications_none_outlined), findsOneWidget);
      await tester.tap(find.byKey(const Key('cred_action_reminder')));
      await tester.pumpAndSettle();

      await tester.tap(find.byType(DropdownButtonFormField<int>));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Özel Periyot').last);
      await tester.pumpAndSettle();

      await tester.enterText(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(TextField),
        ),
        '45',
      );
      await tester.tap(find.widgetWithText(FilledButton, 'Tamam'));
      await tester.pumpAndSettle();

      expect(find.byIcon(Icons.notifications_active), findsOneWidget);

      // Clear reminder via dialog -> reverts to inactive icon
      await tester.tap(find.byKey(const Key('cred_action_reminder')));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(TextButton, 'Temizle'));
      await tester.pumpAndSettle();

      expect(find.byIcon(Icons.notifications_none_outlined), findsOneWidget);
    });

    testWidgets('Editing existing credential with TOTP & History renders without overflow at 280x500', (tester) async {
      tester.view.physicalSize = const Size(280, 500);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final existing = VaultItem(
        id: 'existing-cred',
        type: VaultItemType.credential,
        title: 'GitHub',
        username: 'octocat',
        password: 'Strong#Password2026',
        totpSecret: 'JBSWY3DPEHPK3PXP',
      );

      await tester.pumpWidget(
        _wrapApp(
          vault: VaultProvider(),
          locale: const Locale('tr'),
          child: CredentialEditorScreen(initialItem: existing),
        ),
      );
      await tester.pump();

      expect(tester.takeException(), isNull);
      // Existing TOTP field is automatically revealed
      expect(find.byKey(const Key('cred_totp_field')), findsOneWidget);
      // All 7 AppBar actions (history, 2fa, passkey, reminder, pin, fav, save) exist without overflow
      expect(find.byIcon(Icons.history), findsOneWidget);
      expect(find.byKey(const Key('cred_action_2fa')), findsOneWidget);
      expect(find.byKey(const Key('cred_action_passkey')), findsOneWidget);
      expect(find.byKey(const Key('cred_action_reminder')), findsOneWidget);
    });
  });

  // ===========================================================================
  // P2-3: Newline-Safe Masked Secret Editor + Persisted Eye + 1-Time Auto-Detect
  // ===========================================================================
  group('P2-3: SecretEditorScreen Newline-Safe Masking, Persisted Eye & 1-Time Auto-Detect', () {
    test('MaskedSecretEditingController preserves newlines and exact UTF-16 length', () {
      const pem = '-----BEGIN OPENSSH PRIVATE KEY-----\n'
          'b3BlbnNzaC1rZXktdjEAAAAABG5vbmU=\n'
          '-----END OPENSSH PRIVATE KEY-----';
      final masked = MaskedSecretEditingController.maskPreservingNewlines(pem);
      expect(masked.length, pem.length);
      expect(masked.split('\n').length, 3);
      expect(masked.contains('BEGIN'), isFalse);
      expect(masked.contains('•'), isTrue);

      // Surrogate pair / emoji + CRLF length safety
      const tricky = 'ab🔑\r\ncd';
      final maskedTricky = MaskedSecretEditingController.maskPreservingNewlines(tricky);
      expect(maskedTricky.length, tricky.length);
      expect(maskedTricky.contains('\r\n'), isTrue);
    });

    test('SecretTypeDetector classifies SSH, Seed Phrase, DB URL, API Key, JWT, License Key cleanly', () {
      expect(
        SecretTypeDetector.detect(
          '-----BEGIN OPENSSH PRIVATE KEY-----\nabc\n-----END OPENSSH PRIVATE KEY-----',
        ),
        SecretTypeDetector.sshKey,
      );
      expect(
        SecretTypeDetector.detect(
          'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl user@host',
        ),
        SecretTypeDetector.sshKey,
      );
      expect(
        SecretTypeDetector.detect(
          'abandon ability able about above absent absorb abstract absurd abuse access accident',
        ),
        SecretTypeDetector.seedPhrase,
      );
      expect(
        SecretTypeDetector.detect(
          'postgresql://admin:secret@db.example.com:5432/prod',
        ),
        SecretTypeDetector.databaseUrl,
      );
      expect(
        SecretTypeDetector.detect('sk-proj-abc123XYZ9876543210'),
        SecretTypeDetector.apiKey,
      );
      expect(
        SecretTypeDetector.detect('ghp_1234567890abcdefABCDEF1234567890ab'),
        SecretTypeDetector.apiKey,
      );
      expect(
        SecretTypeDetector.detect(
          'eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.dozjgNryP4J3jVmNHl0w5N_XgL0n3I9PlFUP0THsR8U',
        ),
        SecretTypeDetector.apiKey,
      );
      expect(
        SecretTypeDetector.detect('ABCD-EFGH-IJKL-MNOP'),
        SecretTypeDetector.licenseKey,
      );
      expect(SecretTypeDetector.detect('short'), isNull);
    });

    testWidgets('Pasting multi-line SSH key while masked preserves every \\n byte-for-byte, silently auto-detects ONCE, and respects manual override', (tester) async {
      final vault = _CapturingVaultProvider();
      final settings = SettingsProvider();
      await tester.runAsync(() => settings.load());
      expect(settings.secretValueObscured, isTrue);

      await tester.pumpWidget(
        _wrapApp(
          vault: vault,
          settings: settings,
          locale: const Locale('tr'),
          child: const SecretEditorScreen(),
        ),
      );
      await tester.pumpAndSettle();

      // Default must be masked (visibility icon shows "show" eye)
      final secretField = tester.widget<TextField>(
        find.byKey(const Key('secret_value_field')),
      );
      expect(secretField.obscureText, isFalse);
      expect(secretField.maxLines, 5);
      expect((secretField.controller! as MaskedSecretEditingController).obscured, isTrue);

      // Paste multi-line SSH private key while masked!
      const sshKey = '-----BEGIN OPENSSH PRIVATE KEY-----\n'
          'LINE_ONE_DATA_12345\n'
          'LINE_TWO_DATA_67890\n'
          '-----END OPENSSH PRIVATE KEY-----';

      await tester.enterText(find.byKey(const Key('secret_value_field')), sshKey);
      await tester.pumpAndSettle();

      // Every newline MUST be preserved byte-for-byte!
      expect(secretField.controller!.text, sshKey);
      expect(secretField.controller!.text.split('\n').length, 4);

      // Silently auto-detected as SSH Private Key with NO SnackBar
      expect(find.text('SSH Özel Anahtarı'), findsOneWidget);
      expect(find.byType(SnackBar), findsNothing);

      // Changing text afterward to an API key MUST NOT re-trigger auto-detect (1-time only!)
      await tester.enterText(
        find.byKey(const Key('secret_value_field')),
        'sk-proj-999999999999999999999',
      );
      await tester.pumpAndSettle();
      expect(find.text('SSH Özel Anahtarı'), findsOneWidget);

      // User manually switches subtype -> stays locked even on further value edits
      await tester.tap(find.byType(DropdownButtonFormField<String>));
      await tester.pumpAndSettle();
      await tester.tap(find.text('API Anahtarı / Token').last);
      await tester.pumpAndSettle();
      expect(find.text('API Anahtarı / Token'), findsOneWidget);

      await tester.enterText(
        find.byKey(const Key('secret_value_field')),
        sshKey,
      );
      await tester.pumpAndSettle();
      // Still stays user's manual selection!
      expect(find.text('API Anahtarı / Token'), findsOneWidget);

      // Save and verify saved item preserves multi-line SSH key byte-for-byte
      await tester.tap(find.byIcon(Icons.check));
      await tester.pumpAndSettle();
      expect(vault.lastSaved, isNotNull);
      expect(vault.lastSaved!.password, sshKey);
      expect(vault.lastSaved!.secretType, SecretTypeDetector.apiKey);
    });

    testWidgets('Secret visibility eye toggle persists across reopen & fresh SettingsProvider.load()', (tester) async {
      final settings = SettingsProvider();
      await tester.runAsync(() => settings.load());
      expect(settings.secretValueObscured, isTrue);

      await tester.pumpWidget(
        _wrapApp(
          settings: settings,
          child: const SecretEditorScreen(),
        ),
      );
      await tester.pumpAndSettle();

      // Toggle eye -> unmasked
      await tester.tap(find.byKey(const Key('secret_visibility_toggle')));
      await tester.pumpAndSettle();
      expect(settings.secretValueObscured, isFalse);

      // Reload from SharedPreferences into a brand-new SettingsProvider
      final reloaded = SettingsProvider();
      await tester.runAsync(() => reloaded.load());
      expect(reloaded.secretValueObscured, isFalse);

      await tester.pumpWidget(
        _wrapApp(
          settings: reloaded,
          child: const SecretEditorScreen(),
        ),
      );
      await tester.pumpAndSettle();

      final field = tester.widget<TextField>(
        find.byKey(const Key('secret_value_field')),
      );
      expect((field.controller! as MaskedSecretEditingController).obscured, isFalse);
    });

    testWidgets('Manual dropdown selection BEFORE entering secret locks out auto-detect', (tester) async {
      await tester.pumpWidget(
        _wrapApp(
          child: const SecretEditorScreen(),
        ),
      );
      await tester.pumpAndSettle();

      // Manually pick License Key first
      await tester.tap(find.byType(DropdownButtonFormField<String>));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Lisans Kodu').last);
      await tester.pumpAndSettle();

      // Paste SSH key -> must NOT override user's manual pick
      await tester.enterText(
        find.byKey(const Key('secret_value_field')),
        '-----BEGIN RSA PRIVATE KEY-----\nabc\n-----END RSA PRIVATE KEY-----',
      );
      await tester.pumpAndSettle();
      expect(find.text('Lisans Kodu'), findsOneWidget);
    });

    testWidgets('Editing an existing secret never auto-detects or overrides its saved subtype', (tester) async {
      final existing = VaultItem(
        id: 'sec-existing',
        type: VaultItemType.secret,
        title: 'Existing Token',
        secretType: SecretTypeDetector.general,
        password: 'old-value',
      );

      await tester.pumpWidget(
        _wrapApp(
          child: SecretEditorScreen(initialItem: existing),
        ),
      );
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const Key('secret_value_field')),
        'postgresql://user:pass@localhost:5432/app',
      );
      await tester.pumpAndSettle();

      // Must keep its existing General Secret subtype
      expect(find.text(SecretTypeDetector.general), findsOneWidget);
      expect(find.text(SecretTypeDetector.databaseUrl), findsNothing);
    });
  });

  // ===========================================================================
  // P2-4: Shared Widgets & All Item Editors Simplification
  // ===========================================================================
  group('P2-4: FolderSelector, AttachmentsSection, CustomFieldsEditor & Editors', () {
    testWidgets('FolderSelector hides when folders.isEmpty and appears when >= 1 folder exists', (tester) async {
      final emptyVault = VaultProvider()..setItemsForTesting([]);

      await tester.pumpWidget(
        _wrapApp(
          vault: emptyVault,
          child: Scaffold(
            body: FolderSelector(
              selectedFolderId: null,
              onChanged: (_) {},
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.byType(DropdownButtonFormField<String?>), findsNothing);

      final folder = VaultFolder(
        id: 'f-1',
        name: 'Work',
        updatedAt: DateTime.now().toUtc(),
      );
      final populatedVault = VaultProvider()
        ..setItemsForTesting([folder.toVaultItem()]);

      await tester.pumpWidget(
        _wrapApp(
          vault: populatedVault,
          child: Scaffold(
            body: FolderSelector(
              selectedFolderId: null,
              onChanged: (_) {},
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.byType(DropdownButtonFormField<String?>), findsOneWidget);
    });

    testWidgets('AttachmentsSection & CustomFieldsEditor hide (0) and verbose empty helper text', (tester) async {
      await tester.pumpWidget(
        _wrapApp(
          locale: const Locale('tr'),
          child: Scaffold(
            body: SingleChildScrollView(
              child: Column(
                children: [
                  AttachmentsSection(
                    itemId: 'i-1',
                    attachments: const [],
                    onChanged: (_) {},
                  ),
                  CustomFieldsEditor(
                    fields: const [],
                    onChanged: (_) {},
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Şifreli Dosya Ekleri'), findsOneWidget);
      expect(find.textContaining('(0)'), findsNothing);
      expect(find.textContaining('Kurtarma belgeleri'), findsNothing);

      expect(find.text('Özel Alanlar'), findsOneWidget);
      expect(find.textContaining('IBAN, kurtarma kodu'), findsNothing);

      // Open Custom Field dialog -> simplified labels without parenthetical examples
      await tester.tap(find.text('Alan Ekle'));
      await tester.pumpAndSettle();

      expect(find.text('Alan Adı'), findsOneWidget);
      expect(find.text('Değeri Maskele'), findsOneWidget);
      expect(find.textContaining('örn.'), findsNothing);
      expect(find.textContaining('(Gizli Alan)'), findsNothing);
    });

    testWidgets('All remaining editors render cleanly without parenthetical examples', (tester) async {
      final editors = <Widget>[
        const CardEditorScreen(),
        const WifiEditorScreen(),
        const LicenseEditorScreen(),
        const IdentityEditorScreen(),
        const NoteEditorScreen(),
      ];

      for (final editor in editors) {
        await tester.pumpWidget(
          _wrapApp(
            vault: VaultProvider()..setItemsForTesting([]),
            locale: const Locale('tr'),
            child: editor,
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(find.textContaining('örn.'), findsNothing);
      }
    });
  });

  // ===========================================================================
  // P2-5: 2FA Screen Simplification + Settings -> Help & FAQ Screen
  // ===========================================================================
  group('P2-5: AuthenticatorScreen Simplification & HelpFaqScreen', () {
    testWidgets('AuthenticatorScreen removes persistent guides and uses concise Migration buttons', (tester) async {
      await tester.pumpWidget(
        _wrapApp(
          vault: VaultProvider()..setItemsForTesting([]),
          locale: const Locale('tr'),
          child: const AuthenticatorScreen(),
        ),
      );
      await tester.pumpAndSettle();

      // Guides must be removed from AuthenticatorScreen
      expect(find.byIcon(Icons.help_outline_rounded), findsNothing);
      expect(find.textContaining('MS Auth'), findsNothing);
      expect(find.textContaining('Duo'), findsNothing);

      // Open Multi-App 2FA Migration sheet
      await tester.tap(find.widgetWithText(FilledButton, '2FA Aktar'));
      await tester.pumpAndSettle();

      expect(find.text('Çoklu 2FA Kod Aktarımı'), findsOneWidget);
      // Explanatory subtitle removed
      expect(find.textContaining('Google Authenticator QR (çoklu'), findsNothing);
      // Concise button labels
      expect(find.text('QR Tara'), findsOneWidget);
      expect(find.text('Dosya'), findsOneWidget);
      expect(find.text('Yapıştır'), findsOneWidget);
    });

    testWidgets('HelpFaqScreen contains moved migration guides, FAQs, and live search filter', (tester) async {
      await tester.pumpWidget(
        _wrapApp(
          locale: const Locale('tr'),
          child: const HelpFaqScreen(),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Yardım & SSS'), findsOneWidget);
      expect(find.text('Google Authenticator Aktarımı'), findsOneWidget);
      expect(find.text('Microsoft Authenticator Aktarımı'), findsOneWidget);
      expect(find.text('Duo Mobile Aktarımı'), findsOneWidget);

      // Search filters cleanly
      await tester.enterText(find.byKey(const Key('help_faq_search')), 'Duo');
      await tester.pumpAndSettle();
      expect(find.text('Duo Mobile Aktarımı'), findsOneWidget);
      expect(find.text('Google Authenticator Aktarımı'), findsNothing);
    });
  });

  // ===========================================================================
  // P2-6: Modern Password Generator + Persisted Settings
  // ===========================================================================
  group('P2-6: PasswordGeneratorDialog Modernization & Settings Persistence', () {
    testWidgets('Decluttered UI removes (EFF Diceware) and persists settings across reload', (tester) async {
      final settings = SettingsProvider();
      await tester.runAsync(() => settings.load());

      await tester.pumpWidget(
        _wrapApp(
          settings: settings,
          locale: const Locale('tr'),
          child: const Scaffold(
            body: PasswordGeneratorDialog(isBottomSheet: false),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Parola Üretici'), findsOneWidget);
      expect(find.textContaining('EFF Diceware'), findsNothing);

      // Toggle symbols off & switch to Passphrase mode + change separator to '_'
      await tester.tap(find.byKey(const Key('pwgen_chip_symbols')));
      await tester.pumpAndSettle();
      expect(settings.pwGenSymbols, isFalse);

      await tester.tap(find.text('Sözcük'));
      await tester.pumpAndSettle();
      expect(settings.pwGenMode, 'passphrase');

      await tester.tap(find.byKey(const Key('pwgen_sep__')));
      await tester.pumpAndSettle();
      expect(settings.pwGenSeparator, '_');

      await tester.tap(find.byKey(const Key('pwgen_switch_capitalize')));
      await tester.pumpAndSettle();
      expect(settings.pwGenCapitalizeWords, isFalse);

      // Fresh SettingsProvider loaded from SharedPreferences remembers every option
      final reloaded = SettingsProvider();
      await tester.runAsync(() => reloaded.load());
      expect(reloaded.pwGenSymbols, isFalse);
      expect(reloaded.pwGenMode, 'passphrase');
      expect(reloaded.pwGenSeparator, '_');
      expect(reloaded.pwGenCapitalizeWords, isFalse);

      // Reopen dialog with reloaded settings -> starts directly in Passphrase mode with '_'
      await tester.pumpWidget(
        _wrapApp(
          settings: reloaded,
          locale: const Locale('tr'),
          child: const Scaffold(
            body: PasswordGeneratorDialog(isBottomSheet: false),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('pwgen_wordcount_slider')), findsOneWidget);
    });
  });

  // ===========================================================================
  // P2-7: Security Audit Screen Modernization
  // ===========================================================================
  group('P2-7: AuditScreen Modernization & Memoization', () {
    testWidgets('Renders clean score header and uncluttered breach card at 320px & 1280px', (tester) async {
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final vault = VaultProvider()
        ..setItemsForTesting([
          VaultItem(
            id: 'a-1',
            type: VaultItemType.credential,
            title: 'Weak Account',
            username: 'u',
            password: '123',
          ),
        ]);

      for (final size in const [Size(320, 640), Size(1280, 800)]) {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1.0;

        await tester.pumpWidget(
          _wrapApp(
            vault: vault,
            locale: const Locale('tr'),
            child: const AuditScreen(),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.text('Güvenlik Skoru'), findsOneWidget);
        expect(find.text('Sızıntı Kontrolü'), findsOneWidget);
        // Old verbose SHA-1 explanation removed from AuditScreen card
        expect(find.textContaining('SHA-1 özetinin ilk 5'), findsNothing);
      }
    });
  });

  // ===========================================================================
  // P2-8: Settings Simplification, Yapımcı: WycDev & Zero-Text Cat Easter Egg
  // ===========================================================================
  group('P2-8: SettingsScreen Yapımcı WycDev, Help Link & Vector Cat EasterEggDialog', () {
    testWidgets('SettingsScreen shows Yapımcı: WycDev (no Sürüm Bilgisi), opens Help & FAQ, and 7 taps launches EasterEggDialog', (tester) async {
      tester.view.physicalSize = const Size(800, 1400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(
        _wrapApp(
          locale: const Locale('tr'),
          child: const SettingsScreen(),
        ),
      );
      await tester.pumpAndSettle();

      // Scroll down to Data & Updates card
      final devTile = find.byKey(const Key('settings_developer_tile'));
      await tester.scrollUntilVisible(
        devTile,
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();

      expect(find.text('Sürüm Bilgisi'), findsNothing);
      expect(find.text('Yapımcı'), findsOneWidget);
      expect(find.text('WycDev'), findsOneWidget);
      // Version number remains cleanly visible in Check for Updates tile
      expect(find.text('MultiPad v${AppConstants.appVersion}'), findsOneWidget);
      expect(find.byKey(const Key('settings_help_faq_tile')), findsOneWidget);

      // 6 taps does NOT open EasterEggDialog
      for (int i = 0; i < 6; i++) {
        await tester.tap(devTile);
        await tester.pump();
      }
      expect(find.byType(EasterEggDialog), findsNothing);

      // 7th tap opens EasterEggDialog
      await tester.tap(devTile);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byType(EasterEggDialog), findsOneWidget);

      // Tap anywhere on EasterEggDialog dismisses it
      await tester.tap(find.byKey(const Key('easter_egg_dismiss_area')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byType(EasterEggDialog), findsNothing);

      // Tapping Help & FAQ opens HelpFaqScreen
      await tester.tap(find.byKey(const Key('settings_help_faq_tile')));
      await tester.pumpAndSettle();
      expect(find.byType(HelpFaqScreen), findsOneWidget);
    });

    testWidgets('SettingsScreen & AuthenticatorScreen English locale labels are concise and localized', (tester) async {
      tester.view.physicalSize = const Size(800, 1400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(
        _wrapApp(
          locale: const Locale('en'),
          child: const SettingsScreen(),
        ),
      );
      await tester.pumpAndSettle();

      final devTile = find.byKey(const Key('settings_developer_tile'));
      await tester.scrollUntilVisible(
        devTile,
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();

      expect(find.text('Developer'), findsOneWidget);
      expect(find.text('WycDev'), findsOneWidget);
      expect(find.text('Help & FAQ'), findsOneWidget);

      await tester.pumpWidget(
        _wrapApp(
          vault: VaultProvider()..setItemsForTesting([]),
          locale: const Locale('en'),
          child: const AuthenticatorScreen(),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.widgetWithText(FilledButton, 'Import 2FA'));
      await tester.pumpAndSettle();
      expect(find.text('Scan QR'), findsOneWidget);
      expect(find.text('File'), findsOneWidget);
      expect(find.text('Paste'), findsOneWidget);
    });

    testWidgets('EasterEggDialog has ZERO Text widgets and draws white cat in Dark mode & black cat in Light mode with flanking hearts', (tester) async {
      // Dark mode -> WHITE cat
      await tester.pumpWidget(
        _wrapApp(
          themeMode: ThemeMode.dark,
          child: const Scaffold(body: EasterEggDialog()),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));

      expect(
        find.descendant(
          of: find.byType(EasterEggDialog),
          matching: find.byType(Text),
        ),
        findsNothing,
      );
      expect(find.byKey(const Key('easter_egg_left_heart')), findsOneWidget);
      expect(find.byKey(const Key('easter_egg_right_heart')), findsOneWidget);
      expect(find.byKey(const Key('easter_egg_particles_paint')), findsOneWidget);

      final darkCatPaint = tester.widget<CustomPaint>(
        find.byKey(const Key('easter_egg_cat_paint')),
      );
      final darkPainter = darkCatPaint.painter! as CatVectorPainter;
      expect(darkPainter.catColor, Colors.white);

      // Light mode -> BLACK cat
      await tester.pumpWidget(
        _wrapApp(
          themeMode: ThemeMode.light,
          child: const Scaffold(body: EasterEggDialog()),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));

      expect(
        find.descendant(
          of: find.byType(EasterEggDialog),
          matching: find.byType(Text),
        ),
        findsNothing,
      );
      final lightCatPaint = tester.widget<CustomPaint>(
        find.byKey(const Key('easter_egg_cat_paint')),
      );
      final lightPainter = lightCatPaint.painter! as CatVectorPainter;
      expect(lightPainter.catColor, Colors.black);
      expect(lightPainter.isDarkMode, isFalse);
      expect(darkPainter.isDarkMode, isTrue);
    });
  });

  // ===========================================================================
  // Adversarial Regression Suite (Review Round — Edge Cases & Fixes)
  // ===========================================================================
  group('Phase 4 Adversarial Edge-Case Regressions', () {
    testWidgets('PasswordGeneratorDialog blocks disabling the last character pool & SettingsProvider recovers corrupted all-false prefs', (tester) async {
      // Simulate corrupted prefs where all 4 character sets are false
      SharedPreferences.setMockInitialValues({
        AppConstants.keyPwGenUppercase: false,
        AppConstants.keyPwGenLowercase: false,
        AppConstants.keyPwGenDigits: false,
        AppConstants.keyPwGenSymbols: false,
      });
      final corrupted = SettingsProvider();
      await tester.runAsync(() => corrupted.load());
      expect(
        corrupted.pwGenUppercase ||
            corrupted.pwGenLowercase ||
            corrupted.pwGenDigits ||
            corrupted.pwGenSymbols,
        isTrue,
      );

      // Now interactively try to turn OFF all 4 chips in the dialog
      SharedPreferences.setMockInitialValues({});
      final settings = SettingsProvider();
      await tester.runAsync(() => settings.load());

      await tester.pumpWidget(
        _wrapApp(
          settings: settings,
          locale: const Locale('tr'),
          child: const Scaffold(
            body: PasswordGeneratorDialog(isBottomSheet: false),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('pwgen_chip_upper')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('pwgen_chip_digits')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('pwgen_chip_symbols')));
      await tester.pumpAndSettle();
      // Attempting to disable the last remaining chip (a-z) must be ignored
      await tester.tap(find.byKey(const Key('pwgen_chip_lower')));
      await tester.pumpAndSettle();

      expect(settings.pwGenLowercase, isTrue);
      expect(
        settings.pwGenUppercase ||
            settings.pwGenLowercase ||
            settings.pwGenDigits ||
            settings.pwGenSymbols,
        isTrue,
      );
      // Use Password button remains enabled with non-empty generated password
      final useBtn = tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, 'Kullan'),
      );
      expect(useBtn.onPressed, isNotNull);
    });

    testWidgets('PasswordGeneratorDialog slider drag persists final length on onChangeEnd without flooding history', (tester) async {
      final settings = SettingsProvider();
      await tester.runAsync(() => settings.load());
      PasswordGeneratorDialog.clearHistory();

      await tester.pumpWidget(
        _wrapApp(
          settings: settings,
          locale: const Locale('tr'),
          child: const Scaffold(
            body: PasswordGeneratorDialog(isBottomSheet: false),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final historyAfterOpen = PasswordGeneratorDialog.history.length;
      expect(historyAfterOpen, 1);

      // Drag length slider smoothly right
      await tester.drag(
        find.byKey(const Key('pwgen_length_slider')),
        const Offset(120, 0),
      );
      await tester.pumpAndSettle();

      // Must record only the finalized length (not 15+ intermediate drag frames)
      expect(PasswordGeneratorDialog.history.length, historyAfterOpen + 1);
      expect(settings.pwGenLength, greaterThan(24));

      final reloaded = SettingsProvider();
      await tester.runAsync(() => reloaded.load());
      expect(reloaded.pwGenLength, settings.pwGenLength);
    });

    testWidgets('CredentialEditorScreen validates reminder days (rejects -1/0) and saves passkey-only logins', (tester) async {
      final vault = _CapturingVaultProvider();

      await tester.pumpWidget(
        _wrapApp(
          vault: vault,
          locale: const Locale('tr'),
          child: const CredentialEditorScreen(),
        ),
      );
      await tester.pumpAndSettle();

      // 1. Open Reminder dialog, switch to Custom Period, enter -1 -> rejected, bell NOT active
      await tester.tap(find.byKey(const Key('cred_action_reminder')));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(DropdownButtonFormField<int>));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Özel Periyot').last);
      await tester.pumpAndSettle();

      final daysField = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      );
      await tester.enterText(daysField, '-1');
      await tester.pumpAndSettle();

      await tester.tap(find.widgetWithText(FilledButton, 'Tamam'));
      await tester.pumpAndSettle();

      // Dialog must stay open with validation error instead of saving -1
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(find.textContaining("0'dan büyük"), findsOneWidget);

      // Fix to valid 30 days -> closes cleanly & activates bell
      await tester.enterText(daysField, '30');
      await tester.tap(find.widgetWithText(FilledButton, 'Tamam'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.byIcon(Icons.notifications_active), findsOneWidget);

      // 2. Add a Passkey with empty title/username/password -> must save cleanly
      await tester.tap(find.byKey(const Key('cred_action_passkey')));
      await tester.pumpAndSettle();
      final pkFields = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      );
      await tester.enterText(pkFields.at(0), 'passkey-only.example.com');
      await tester.tap(find.widgetWithText(FilledButton, 'Ekle'));
      await tester.pumpAndSettle();

      await tester.tap(find.byIcon(Icons.check));
      await tester.pumpAndSettle();

      expect(vault.lastSaved, isNotNull);
      expect(vault.lastSaved!.passkeys.length, 1);
      expect(vault.lastSaved!.passkeys.first.rpId, 'passkey-only.example.com');
      expect(vault.lastSaved!.customExpiryDays, 30);
    });

    testWidgets('SecretEditorScreen real clipboard paste preserves newlines while masked, strips Copy/Cut from masked context menu, and detects comma/numbered seeds + PuTTY keys', (tester) async {
      // Detector edge cases
      expect(
        SecretTypeDetector.detect(
          'abandon, ability, able, about, above, absent, absorb, abstract, absurd, abuse, access, accident',
        ),
        SecretTypeDetector.seedPhrase,
      );
      expect(
        SecretTypeDetector.detect(
          '1.abandon 2.ability 3.able 4.about 5.above 6.absent 7.absorb 8.abstract 9.absurd 10.abuse 11.access 12.accident',
        ),
        SecretTypeDetector.seedPhrase,
      );
      expect(
        SecretTypeDetector.detect(
          'PuTTY-User-Key-File-3: ssh-ed25519\nEncryption: none\nPublic-Lines: 2',
        ),
        SecretTypeDetector.sshKey,
      );
      expect(
        SecretTypeDetector.detect('whsec_abcdefghijklmnopqrstuvwxyz123456'),
        SecretTypeDetector.apiKey,
      );
      expect(
        SecretTypeDetector.detect('sb_secret_abcdefghijklmnop1234567890'),
        SecretTypeDetector.apiKey,
      );

      // Mock native clipboard containing a multi-line PEM key
      const pastedPem = '-----BEGIN EC PRIVATE KEY-----\n'
          'MHcCAQEEIPASTE1234567890\n'
          '-----END EC PRIVATE KEY-----';
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.getData') {
            return <String, dynamic>{'text': pastedPem};
          }
          return null;
        },
      );
      addTearDown(() {
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        );
      });

      final settings = SettingsProvider();
      await tester.runAsync(() => settings.load());
      expect(settings.secretValueObscured, isTrue);

      await tester.pumpWidget(
        _wrapApp(
          settings: settings,
          locale: const Locale('tr'),
          child: const SecretEditorScreen(),
        ),
      );
      await tester.pumpAndSettle();

      // Focus masked field & trigger real Flutter PasteTextIntent
      await tester.tap(find.byKey(const Key('secret_value_field')));
      await tester.pumpAndSettle();

      final editableState = tester.state<EditableTextState>(
        find.descendant(
          of: find.byKey(const Key('secret_value_field')),
          matching: find.byType(EditableText),
        ),
      );
      await editableState.pasteText(SelectionChangedCause.keyboard);
      await tester.pumpAndSettle();

      expect(editableState.widget.controller.text, pastedPem);
      expect(editableState.widget.controller.text.split('\n').length, 3);
      // Silently detected as SSH Private Key
      expect(find.text('SSH Özel Anahtarı'), findsOneWidget);

      // Context menu while masked must NOT expose Copy or Cut buttons
      final textField = tester.widget<TextField>(
        find.byKey(const Key('secret_value_field')),
      );
      expect(textField.contextMenuBuilder, isNotNull);
      final menuWidget = textField.contextMenuBuilder!(
        tester.element(find.byKey(const Key('secret_value_field'))),
        editableState,
      ) as AdaptiveTextSelectionToolbar;
      final buttonTypes =
          menuWidget.buttonItems?.map((b) => b.type).toSet() ?? <ContextMenuButtonType>{};
      expect(buttonTypes.contains(ContextMenuButtonType.copy), isFalse);
      expect(buttonTypes.contains(ContextMenuButtonType.cut), isFalse);
    });

    testWidgets('CredentialDetailPane persists Secret visibility via SettingsProvider and resets password mask when switching items', (tester) async {
      final settings = SettingsProvider();
      await tester.runAsync(() => settings.load());
      expect(settings.secretValueObscured, isTrue);

      final secretItem = VaultItem(
        id: 'sec-1',
        type: VaultItemType.secret,
        title: 'Prod OpenAI Key',
        secretType: SecretTypeDetector.seedPhrase,
        password: 'sk-proj-secret-value-12345',
      );
      final loginA = VaultItem(
        id: 'cred-a',
        type: VaultItemType.credential,
        title: 'Account A',
        username: 'a@example.com',
        password: 'PasswordAlpha123!',
      );
      final loginB = VaultItem(
        id: 'cred-b',
        type: VaultItemType.credential,
        title: 'Account B',
        username: 'b@example.com',
        password: 'PasswordBeta456!',
      );

      // 1. Secret starts masked in CredentialDetailPane & displays clean label without '(Seed Phrase)'
      await tester.pumpWidget(
        _wrapApp(
          settings: settings,
          locale: const Locale('tr'),
          child: Scaffold(body: CredentialDetailPane(item: secretItem)),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Kurtarma İfadesi'), findsOneWidget);
      expect(find.textContaining('(Seed Phrase)'), findsNothing);
      expect(find.text('sk-proj-secret-value-12345'), findsNothing);
      expect(find.text('••••••••••••'), findsOneWidget);

      // Toggle eye in detail pane -> reveals secret AND persists to SettingsProvider!
      await tester.tap(find.byIcon(Icons.visibility_outlined));
      await tester.pumpAndSettle();
      expect(find.text('sk-proj-secret-value-12345'), findsOneWidget);
      expect(settings.secretValueObscured, isFalse);

      // 2. Switch to Login A, reveal password, then switch to Login B -> Login B MUST re-mask!
      await tester.pumpWidget(
        _wrapApp(
          settings: settings,
          locale: const Locale('tr'),
          child: Scaffold(body: CredentialDetailPane(item: loginA)),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('PasswordAlpha123!'), findsNothing);

      await tester.tap(find.byIcon(Icons.visibility_outlined));
      await tester.pumpAndSettle();
      expect(find.text('PasswordAlpha123!'), findsOneWidget);

      await tester.pumpWidget(
        _wrapApp(
          settings: settings,
          locale: const Locale('tr'),
          child: Scaffold(body: CredentialDetailPane(item: loginB)),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('PasswordBeta456!'), findsNothing);
      expect(find.text('••••••••••••'), findsOneWidget);
    });

    testWidgets('SecretEditorScreen blocks hardware Cmd/Ctrl+C and Cut while masked, preserves Paste/SelectAll/secure copy, and restores Copy when revealed', (tester) async {
      final copiedValues = <String>[];
      const pastePayload = 'sk-proj-pasted-while-masked-9876543210';
      const nativeChannel = MethodChannel('com.multipad.multipad/native');

      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        nativeChannel,
        (call) async {
          if (call.method == 'copyConfidential') {
            return false; // force fallback to Clipboard.setData for verification
          }
          return null;
        },
      );
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            final args = call.arguments as Map<dynamic, dynamic>;
            copiedValues.add(args['text'] as String);
          } else if (call.method == 'Clipboard.getData') {
            return <String, dynamic>{'text': pastePayload};
          }
          return null;
        },
      );
      addTearDown(() {
        ClipboardService.cancelScheduledClear();
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          nativeChannel,
          null,
        );
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        );
      });

      final settings = SettingsProvider();
      await tester.runAsync(() => settings.load());
      expect(settings.secretValueObscured, isTrue);

      final existing = VaultItem(
        id: 'sec-copy-guard',
        type: VaultItemType.secret,
        title: 'Copy Guard Test',
        secretType: SecretTypeDetector.apiKey,
        password: 'super-secret-value-do-not-leak',
      );

      await tester.pumpWidget(
        _wrapApp(
          settings: settings,
          locale: const Locale('tr'),
          child: SecretEditorScreen(initialItem: existing),
        ),
      );
      await tester.pumpAndSettle();

      // Focus masked secret field
      await tester.tap(find.byKey(const Key('secret_value_field')));
      await tester.pumpAndSettle();

      final editableFinder = find.descendant(
        of: find.byKey(const Key('secret_value_field')),
        matching: find.byType(EditableText),
      );
      final editableState = tester.state<EditableTextState>(editableFinder);
      final focusContext = FocusManager.instance.primaryFocus!.context!;

      // Select All still works while masked
      Actions.invoke(
        focusContext,
        const SelectAllTextIntent(SelectionChangedCause.keyboard),
      );
      await tester.pump();
      expect(
        editableState.textEditingValue.selection,
        const TextSelection(
          baseOffset: 0,
          extentOffset: 'super-secret-value-do-not-leak'.length,
        ),
      );

      // CopySelectionTextIntent.copy & .cut AND hardware Cmd/Ctrl+C/X MUST be blocked while masked
      Actions.invoke(focusContext, CopySelectionTextIntent.copy);
      Actions.invoke(
        focusContext,
        CopySelectionTextIntent.cut(SelectionChangedCause.keyboard),
      );
      for (final modifier in [
        LogicalKeyboardKey.metaLeft,
        LogicalKeyboardKey.controlLeft,
      ]) {
        for (final key in [LogicalKeyboardKey.keyC, LogicalKeyboardKey.keyX]) {
          await tester.sendKeyDownEvent(modifier);
          await tester.sendKeyDownEvent(key);
          await tester.sendKeyUpEvent(key);
          await tester.sendKeyUpEvent(modifier);
        }
      }
      await tester.pump();

      expect(copiedValues, isEmpty);
      expect(editableState.widget.controller.text, 'super-secret-value-do-not-leak');

      // Auto-clearing secure copy button MUST still work while masked
      await tester.tap(find.byKey(const Key('secret_secure_copy_btn')));
      await tester.pumpAndSettle();
      expect(copiedValues, ['super-secret-value-do-not-leak']);
      copiedValues.clear();

      // PasteTextIntent MUST still work while masked
      Actions.invoke(
        focusContext,
        const PasteTextIntent(SelectionChangedCause.keyboard),
      );
      await tester.pumpAndSettle();
      expect(editableState.widget.controller.text, pastePayload);

      // Reveal via eye button -> CopySelectionTextIntent.copy MUST now work normally
      await tester.tap(find.byKey(const Key('secret_visibility_toggle')));
      await tester.pumpAndSettle();

      // Re-focus text field after tapping suffix icon
      await tester.tap(find.byKey(const Key('secret_value_field')));
      await tester.pumpAndSettle();
      Actions.invoke(
        FocusManager.instance.primaryFocus!.context!,
        const SelectAllTextIntent(SelectionChangedCause.keyboard),
      );
      await tester.pump();
      Actions.invoke(
        FocusManager.instance.primaryFocus!.context!,
        CopySelectionTextIntent.copy,
      );
      await tester.pumpAndSettle();
      expect(copiedValues, [pastePayload]);

      // Drain any pending clipboard auto-clear timer
      await tester.pump(const Duration(seconds: 35));
    });
  });
}
