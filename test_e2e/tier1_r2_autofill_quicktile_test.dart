// ignore_for_file: invalid_use_of_visible_for_testing_member
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:multipad/providers/auth_provider.dart';
import 'package:multipad/providers/settings_provider.dart';
import 'package:multipad/providers/vault_provider.dart';
import 'package:multipad/services/biometric_service.dart';
import 'package:multipad/services/clipboard_service.dart';
import 'package:multipad/services/native_bridge_service.dart';
import 'package:multipad/services/totp_service.dart';
import 'package:multipad/widgets/quick_search_dialog.dart';

import 'test_helpers.dart';

void main() {
  setUp(() async {
    await E2ETestHelpers.setupE2ETestEnvironment();
  });

  tearDown(() async {
    await E2ETestHelpers.teardownE2ETestEnvironment();
  });

  // ===========================================================================
  // R2.1: NativeBridge & QuickSearchContext Contracts (Features 4, 7)
  // ===========================================================================
  group('Tier 1 R2: NativeBridge & QuickSearchContext Contracts', () {
    test('R2.1.1 NativeBridgeService consumes string quick_search launch action on cold start', () async {
      E2ETestHelpers.setPendingLaunchAction('quick_search');
      var triggered = false;

      await NativeBridgeService.initialize(
        onQuickSearchRequested: () => triggered = true,
      );

      expect(triggered, isTrue);
      expect(
        E2ETestHelpers.invokedNativeMethods,
        contains('native:consumePendingLaunchAction'),
      );
    });

    test('R2.1.2 NativeBridgeService dispatches live native quick search and lock pushes', () async {
      var quickSearchCount = 0;
      var lockCount = 0;

      await NativeBridgeService.initialize(
        onQuickSearchRequested: () => quickSearchCount++,
        onLockVaultRequested: () => lockCount++,
      );

      await E2ETestHelpers.simulateNativePush('onQuickSearchRequested');
      await E2ETestHelpers.simulateNativePush('onLockVaultRequested');

      expect(quickSearchCount, 1);
      expect(lockCount, 1);
    });

    test('R2.1.3 NativeBridgeService handles two-step Quick Tile launch action + QuickSearchContext', () async {
      // Target R2 contract: consumePendingLaunchAction -> 'quick_search', followed by
      // consumePendingQuickSearchContext -> {packageName, domain, quickFillPending, hasPasswordField, hasOtpField}.
      E2ETestHelpers.setPendingLaunchAction('quick_search');
      E2ETestHelpers.setPendingQuickSearchContext(<String, dynamic>{
        'packageName': 'com.example.bank',
        'domain': 'bank.example.com',
        'quickFillPending': true,
        'hasPasswordField': true,
        'hasOtpField': true,
      });

      var quickSearchTriggered = false;
      QuickSearchContext? receivedContext;
      await NativeBridgeService.initialize(
        onQuickSearchRequested: () => quickSearchTriggered = true,
        onQuickSearchContextRequested: (ctx) => receivedContext = ctx,
      );

      expect(
        quickSearchTriggered,
        isTrue,
        reason: 'Quick Tile launch must trigger Quick Search / Fill flow.',
      );
      expect(
        E2ETestHelpers.invokedNativeMethods,
        containsAllInOrder([
          'native:consumePendingLaunchAction',
          'native:consumePendingQuickSearchContext',
        ]),
      );
      expect(receivedContext, isNotNull);
      expect(receivedContext!.packageName, 'com.example.bank');
      expect(receivedContext!.domain, 'bank.example.com');
      expect(receivedContext!.quickFillPending, isTrue);
      expect(receivedContext!.hasPasswordField, isTrue);
      expect(receivedContext!.hasOtpField, isTrue);
      expect(NativeBridgeService.lastQuickSearchContext?.domain, 'bank.example.com');
    });

    test('R2.1.4 NativeBridgeService contract includes returnToPreviousApp & openUnknownAppSourcesSettings', () {
      final src = File('lib/services/native_bridge_service.dart').readAsStringSync();
      expect(
        src,
        contains('returnToPreviousApp'),
        reason: 'Target R2 requires NativeBridgeService.returnToPreviousApp to return & inject into target app.',
      );
      expect(
        src,
        contains('openUnknownAppSourcesSettings'),
        reason: 'Target R3 requires NativeBridgeService.openUnknownAppSourcesSettings for APK updates.',
      );
    });

    test('R2.1.5 consumeLastQuickSearchContext, setVaultLockState, returnToPreviousApp & openUnknownAppSourcesSettings runtime calls', () async {
      await NativeBridgeService.initialize();
      await E2ETestHelpers.simulateNativePush('onQuickSearchRequested', {
        'packageName': 'com.vendor.wallet',
        'domain': 'wallet.vendor.io',
        'quickFillPending': true,
        'hasPasswordField': true,
        'hasOtpField': true,
      });

      expect(NativeBridgeService.lastQuickSearchContext?.packageName, 'com.vendor.wallet');
      final consumed = NativeBridgeService.consumeLastQuickSearchContext();
      expect(consumed?.domain, 'wallet.vendor.io');
      expect(NativeBridgeService.lastQuickSearchContext, isNull);
      expect(NativeBridgeService.consumeLastQuickSearchContext(), isNull);

      await NativeBridgeService.setVaultLockState(true);
      await NativeBridgeService.setVaultLockState(false);
      final returned = await NativeBridgeService.returnToPreviousApp(
        quickFillPayload: {
          'username': 'alice',
          'password': 'SecretPassword!1',
          'totpSecret': 'JBSWY3DPEHPK3PXP',
          'otpCode': '123456',
          'targetPackage': 'com.vendor.wallet',
          'targetDomain': 'wallet.vendor.io',
        },
      );
      final openedUnknown = await NativeBridgeService.openUnknownAppSourcesSettings();

      expect(returned, isTrue);
      expect(openedUnknown, isTrue);

      final lockCalls = E2ETestHelpers.invokedNativeCalls
          .where((c) => c.method == 'setVaultLockState')
          .toList();
      expect(lockCalls.length, 2);
      expect((lockCalls[0].arguments as Map)['isUnlocked'], isTrue);
      expect((lockCalls[1].arguments as Map)['isUnlocked'], isFalse);

      final returnCall = E2ETestHelpers.invokedNativeCalls
          .lastWhere((c) => c.method == 'returnToPreviousApp');
      final payload = (returnCall.arguments as Map)['quickFillPayload'] as Map;
      expect(payload['username'], 'alice');
      expect(payload['otpCode'], '123456');
      expect(payload['targetPackage'], 'com.vendor.wallet');
      expect(E2ETestHelpers.invokedNativeMethods, contains('native:openUnknownAppSourcesSettings'));
    });

    test('R2.1.6 MultiPadQuickTileService.kt dismisses shade and forwards Quick Search context extras', () {
      final kt = File(
        'android/app/src/main/kotlin/com/multipad/multipad/MultiPadQuickTileService.kt',
      ).readAsStringSync();
      expect(kt, contains('GLOBAL_ACTION_DISMISS_NOTIFICATION_SHADE'));
      expect(kt, contains('performQuickFillFromQuickTile'));
      expect(kt, contains('EXTRA_MULTIPAD_ACTION'));
      expect(kt, contains('ACTION_QUICK_SEARCH'));
      expect(kt, contains('EXTRA_QUICK_FILL_PENDING'));
      expect(kt, contains('ic_qs_tile'));
    });
  });

  // ===========================================================================
  // R2.2: Autofill Index Lock Preservation & Pending Capture (Feature 6)
  // ===========================================================================
  group('Tier 1 R2: Autofill Index Lock Preservation & Pending Capture', () {
    test('R2.2.1 VaultProvider.lockVault retains Android Keystore autofill index when enabled', () async {
      final key = List<int>.generate(32, (i) => i + 3);
      final vault = await E2ETestHelpers.createUnlockedVaultForTest(
        masterKey: key,
        items: [
          E2ETestHelpers.sampleCredential(
            id: 'c-1',
            title: 'GitHub',
            website: 'https://github.com',
            totpSecret: 'JBSWY3DPEHPK3PXP',
          ),
        ],
      );

      await vault.syncAutofillIndex(true);
      expect(E2ETestHelpers.lastAutofillEntries.length, 1);
      expect(E2ETestHelpers.lastAutofillEntries.first['totpSecret'], 'JBSWY3DPEHPK3PXP');

      vault.lockVault();
      expect(
        E2ETestHelpers.invokedNativeMethods.where((m) => m == 'native:clearAutofillIndex'),
        isEmpty,
        reason: 'Locking vault must NOT clear Android Keystore autofill cache while autofill is enabled.',
      );
    });

    test('R2.2.2 VaultProvider.syncAutofillIndex(false) clears autofill index', () async {
      final key = List<int>.generate(32, (i) => i + 5);
      final vault = await E2ETestHelpers.createUnlockedVaultForTest(
        masterKey: key,
        items: [E2ETestHelpers.sampleCredential()],
      );

      await vault.syncAutofillIndex(true);
      expect(E2ETestHelpers.lastAutofillEntries, isNotEmpty);

      await vault.syncAutofillIndex(false);
      expect(E2ETestHelpers.lastAutofillEntries, isEmpty);
      expect(E2ETestHelpers.invokedNativeMethods, contains('native:clearAutofillIndex'));
    });

    test('R2.2.3 Duress unlock clears autofill index and isolates real vault', () async {
      final realKey = List<int>.generate(32, (i) => i + 1);
      final duressKey = List<int>.generate(32, (i) => i + 99);
      final vault = await E2ETestHelpers.createUnlockedVaultForTest(
        masterKey: realKey,
        items: [E2ETestHelpers.sampleCredential()],
      );
      await vault.syncAutofillIndex(true);
      expect(E2ETestHelpers.lastAutofillEntries, isNotEmpty);

      vault.syncAuthState(
        isUnlocked: true,
        masterKey: duressKey,
        isDuressMode: true,
      );
      for (int i = 0; i < 50 && vault.isLoading; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(E2ETestHelpers.invokedNativeMethods, contains('native:clearAutofillIndex'));
      expect(E2ETestHelpers.lastAutofillEntries, isEmpty);
    });

    test('R2.2.4 processPendingAutofillCapture saves new login and updates existing password', () async {
      final key = List<int>.generate(32, (i) => i + 7);
      final vault = await E2ETestHelpers.createUnlockedVaultForTest(masterKey: key);

      final created = await vault.processPendingAutofillCapture(
        captured: {
          'website': 'https://portal.example.org/login',
          'packageName': 'org.example.portal',
          'username': 'alice@example.org',
          'password': 'InitialStrongPassword#1',
        },
        updateExisting: false,
        customTitle: 'Example Portal',
      );

      expect(created.title, 'Example Portal');
      expect(created.username, 'alice@example.org');
      expect(created.password, 'InitialStrongPassword#1');
      expect(vault.items.length, 1);

      final updated = await vault.processPendingAutofillCapture(
        captured: {
          'website': 'https://portal.example.org/login',
          'username': 'alice@example.org',
          'password': 'RotatedStrongPassword#2',
        },
        updateExisting: true,
        existingItem: created,
      );

      expect(updated.password, 'RotatedStrongPassword#2');
      expect(updated.passwordHistory, contains('InitialStrongPassword#1'));
      expect(vault.items.length, 1);
      expect(vault.items.first.revisions, isNotEmpty);
    });
  });

  // ===========================================================================
  // R2.3: TOTP Multi-Algorithm & Android 2FA Injection Parity (Features 5, 6)
  // ===========================================================================
  group('Tier 1 R2: TOTP Multi-Algorithm & Android 2FA Parity', () {
    test('R2.3.1 TotpService matches RFC 6238 SHA-1 reference vector at t=59s', () {
      final secret = TotpService.encodeBase32(utf8.encode('12345678901234567890'));
      final code8 = TotpService.generateCode(
        secret,
        digits: 8,
        algorithm: TotpAlgorithm.sha1,
        timeMs: 59000,
      );
      final code6 = TotpService.generateCode(
        secret,
        digits: 6,
        algorithm: TotpAlgorithm.sha1,
        timeMs: 59000,
      );
      expect(code8, '94287082');
      expect(code6, '287082');
    });

    test('R2.3.2 TotpService matches RFC 6238 SHA-256 and SHA-512 reference vectors via otpauth URI', () {
      final secret256 = TotpService.encodeBase32(
        utf8.encode('12345678901234567890123456789012'),
      );
      final uri256 = TotpService.buildOtpAuthUri(
        secret: secret256,
        issuer: 'BankCorp',
        accountName: 'user@bank.com',
        digits: 8,
        algorithm: TotpAlgorithm.sha256,
      );
      expect(
        TotpService.generateCode(uri256, timeMs: 59000),
        '46119246',
      );

      final secret512 = TotpService.encodeBase32(
        utf8.encode(
          '1234567890123456789012345678901234567890123456789012345678901234',
        ),
      );
      final uri512 = TotpService.buildOtpAuthUri(
        secret: secret512,
        issuer: 'BankCorp',
        accountName: 'user@bank.com',
        digits: 8,
        algorithm: TotpAlgorithm.sha512,
      );
      expect(
        TotpService.generateCode(uri512, timeMs: 59000),
        '90693936',
      );
    });

    test('R2.3.3 MultiPadAccessibilityService.kt excludes URL bars, focuses fields, and delegates SHA-256/512 TOTP to AutofillCore.kt', () {
      final kt = File(
        'android/app/src/main/kotlin/com/multipad/multipad/MultiPadAccessibilityService.kt',
      ).readAsStringSync();
      final coreKt = File(
        'android/app/src/main/kotlin/com/multipad/multipad/AutofillCore.kt',
      ).readAsStringSync();

      expect(
        kt.contains('|| !node.isPassword'),
        isFalse,
        reason: 'Buggy "|| !node.isPassword" condition treats browser URL bars as username fields.',
      );
      expect(
        kt.contains('ACTION_FOCUS'),
        isTrue,
        reason: 'Accessibility injection must focus target EditText before ACTION_SET_TEXT.',
      );
      expect(
        kt.contains('TotpGenerator') || kt.contains('HmacSHA256'),
        isTrue,
        reason: 'Accessibility service must generate TOTP codes via TotpGenerator.',
      );
      expect(
        coreKt.contains('object TotpGenerator') &&
            coreKt.contains('HmacSHA256') &&
            coreKt.contains('HmacSHA512'),
        isTrue,
        reason: 'Shared AutofillCore.kt TotpGenerator must support SHA-256 and SHA-512 TOTP secrets.',
      );
    });

    test('R2.3.4 MultiPadAutofillService.kt supports locked-vault auth fallback, split-OTP maxTextLength, and SHA-256/512 via AutofillCore.kt', () {
      final kt = File(
        'android/app/src/main/kotlin/com/multipad/multipad/MultiPadAutofillService.kt',
      ).readAsStringSync();
      final coreKt = File(
        'android/app/src/main/kotlin/com/multipad/multipad/AutofillCore.kt',
      ).readAsStringSync();

      expect(
        kt.contains('setAuthentication'),
        isTrue,
        reason: 'AutofillService must expose a locked-vault authentication dataset when cache is empty.',
      );
      expect(
        kt.contains('maxTextLength'),
        isTrue,
        reason: 'AutofillService must inspect API 28+ maxTextLength == 1 for split-OTP fields.',
      );
      expect(
        kt.contains('TotpGenerator') || kt.contains('HmacSHA256'),
        isTrue,
        reason: 'AutofillService must delegate TOTP generation to TotpGenerator.',
      );
      expect(
        coreKt.contains('object TotpGenerator') &&
            coreKt.contains('HmacSHA256') &&
            coreKt.contains('HmacSHA512'),
        isTrue,
        reason: 'AutofillCore.kt TotpGenerator must match Dart TotpService SHA-256/512 support.',
      );
    });
  });

  // ===========================================================================
  // R2.4: QuickSearchDialog Locked/Unlocked & Responsive UX (Features 16, 17)
  // ===========================================================================
  group('Tier 1 R2: QuickSearchDialog Quick Tile & Responsive Contracts', () {
    testWidgets('R2.4.1 QuickSearchDialog unlocked renders cleanly at 800x600 with live formatted TOTP', (tester) async {
      final auth = AuthProvider();
      final vault = VaultProvider();
      final settings = SettingsProvider();

      await tester.runAsync(() async {
        final bio = BiometricService();
        await bio.enableBiometrics(List<int>.generate(32, (i) => i + 1));
        await auth.unlockWithBiometrics();
      });

      vault.setItemsForTesting([
        E2ETestHelpers.sampleCredential(
          title: 'GitHub Enterprise',
          website: 'https://github.com',
          totpSecret: 'JBSWY3DPEHPK3PXP',
        ),
      ]);

      await E2ETestHelpers.pumpLocalizedApp(
        tester,
        const Scaffold(body: QuickSearchDialog()),
        locale: const Locale('en'),
        surfaceSize: const Size(800, 600),
        auth: auth,
        vault: vault,
        settings: settings,
      );
      await tester.pump();

      expect(tester.takeException(), isNull);
      expect(find.byType(TextField), findsOneWidget);
      expect(find.text('GitHub Enterprise'), findsOneWidget);

      final expectedTotp = TotpService.formatCode(
        TotpService.generateCode('JBSWY3DPEHPK3PXP')!,
      );
      expect(find.text(expectedTotp), findsOneWidget);

      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('R2.4.2 QuickSearchDialog unlocked renders cleanly at 360x640 phone viewport without overflow', (tester) async {
      final auth = AuthProvider();
      final vault = VaultProvider();
      final settings = SettingsProvider();

      await tester.runAsync(() async {
        final bio = BiometricService();
        await bio.enableBiometrics(List<int>.generate(32, (i) => i + 1));
        await auth.unlockWithBiometrics();
      });

      vault.setItemsForTesting([
        E2ETestHelpers.sampleCredential(
          title: 'Mobile Bank',
          website: 'https://bank.example.com',
        ),
      ]);

      await E2ETestHelpers.pumpLocalizedApp(
        tester,
        const Scaffold(body: QuickSearchDialog()),
        locale: const Locale('tr'),
        surfaceSize: const Size(360, 640),
        auth: auth,
        vault: vault,
        settings: settings,
      );
      await tester.pump();

      expect(tester.takeException(), isNull);
      expect(find.text('Mobile Bank'), findsOneWidget);

      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('R2.4.3 QuickSearchDialog when locked offers actionable unlock flow for Quick Tile', (tester) async {
      final auth = AuthProvider();
      final vault = VaultProvider();
      final settings = SettingsProvider();

      await tester.runAsync(() async {
        final bio = BiometricService();
        await bio.enableBiometrics(List<int>.generate(32, (i) => i + 1));
        await auth.checkInitialState();
      });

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

      // Target R2: locked QuickSearchDialog must let user unlock right from the Quick Tile flow
      // (via password/PIN TextField or biometric/unlock trigger), not only show a dead-end Close button.
      final hasUnlockInput = find.byType(TextField).evaluate().isNotEmpty;
      final hasBioIcon = find.byIcon(Icons.fingerprint).evaluate().isNotEmpty;
      final hasUnlockText = find.textContaining('Unlock').evaluate().length > 1 ||
          find.textContaining('Kilidi Aç').evaluate().isNotEmpty;

      expect(
        hasUnlockInput || hasBioIcon || hasUnlockText,
        isTrue,
        reason: 'Locked QuickSearchDialog must provide an actionable unlock trigger (password/PIN/biometric).',
      );

      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('R2.4.4 QuickSearchDialog tapping action copies securely via ClipboardService', (tester) async {
      final auth = AuthProvider();
      final vault = VaultProvider();
      final settings = SettingsProvider();

      await tester.runAsync(() async {
        final bio = BiometricService();
        await bio.enableBiometrics(List<int>.generate(32, (i) => i + 1));
        await auth.unlockWithBiometrics();
      });

      vault.setItemsForTesting([
        E2ETestHelpers.sampleCredential(
          title: 'GitLab',
          password: 'QuickCopyPassword!99',
        ),
      ]);

      await E2ETestHelpers.pumpLocalizedApp(
        tester,
        const Scaffold(body: QuickSearchDialog()),
        locale: const Locale('en'),
        surfaceSize: const Size(800, 600),
        auth: auth,
        vault: vault,
        settings: settings,
      );
      await tester.pump();

      // Ensure no layout overflow before interacting
      expect(tester.takeException(), isNull);

      final copyPasswordBtn = find.byIcon(Icons.password).first;
      await tester.tap(copyPasswordBtn);
      await tester.pump();

      expect(E2ETestHelpers.capturedClipboardText, 'QuickCopyPassword!99');

      ClipboardService.cancelScheduledClear();
      await tester.pumpWidget(const SizedBox());
    });
  });
}
