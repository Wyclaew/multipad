import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:multipad/services/native_bridge_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.multipad.multipad/native');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  final List<MethodCall> recordedCalls = [];
  dynamic pendingLaunchAction;
  Map<String, dynamic>? pendingQuickSearchContext;
  bool openUnknownResult = true;
  bool returnToPreviousResult = true;

  setUp(() {
    NativeBridgeService.resetForTesting();
    recordedCalls.clear();
    pendingLaunchAction = null;
    pendingQuickSearchContext = null;
    openUnknownResult = true;
    returnToPreviousResult = true;

    messenger.setMockMethodCallHandler(channel, (call) async {
      recordedCalls.add(call);
      switch (call.method) {
        case 'consumePendingLaunchAction':
          final action = pendingLaunchAction;
          pendingLaunchAction = null;
          return action;
        case 'consumePendingQuickSearchContext':
          final ctx = pendingQuickSearchContext;
          pendingQuickSearchContext = null;
          return ctx;
        case 'openUnknownAppSourcesSettings':
          return openUnknownResult;
        case 'returnToPreviousApp':
          return returnToPreviousResult;
        case 'setVaultLockState':
          return true;
        default:
          return null;
      }
    });
  });

  tearDown(() {
    NativeBridgeService.resetForTesting();
    messenger.setMockMethodCallHandler(channel, null);
  });

  group('QuickSearchContext', () {
    test('fromMap and toMap preserve fields and normalize empty strings', () {
      expect(QuickSearchContext.fromMap(null), isNull);
      expect(QuickSearchContext.fromMap('invalid'), isNull);

      final ctx = QuickSearchContext.fromMap({
        'packageName': '  com.example.bank  ',
        'domain': '  bank.example.com ',
        'quickFillPending': true,
        'hasPasswordField': true,
        'hasOtpField': false,
      });

      expect(ctx, isNotNull);
      expect(ctx!.packageName, 'com.example.bank');
      expect(ctx.domain, 'bank.example.com');
      expect(ctx.quickFillPending, isTrue);
      expect(ctx.hasPasswordField, isTrue);
      expect(ctx.hasOtpField, isFalse);

      expect(ctx.toMap(), {
        'packageName': 'com.example.bank',
        'domain': 'bank.example.com',
        'quickFillPending': true,
        'hasPasswordField': true,
        'hasOtpField': false,
      });

      final blank = QuickSearchContext.fromMap({
        'packageName': '   ',
        'domain': '',
      });
      expect(blank, isNotNull);
      expect(blank!.packageName, isNull);
      expect(blank.domain, isNull);

      final malformed = QuickSearchContext.fromMap({
        'packageName': 12345,
        'domain': false,
        'quickFillPending': 'true',
        'hasPasswordField': 1,
        'hasOtpField': null,
      });
      expect(malformed, isNotNull);
      expect(malformed!.packageName, '12345');
      expect(malformed.domain, 'false');
      expect(malformed.quickFillPending, isFalse);
      expect(malformed.hasPasswordField, isFalse);
      expect(malformed.hasOtpField, isFalse);
    });
  });

  group('NativeBridgeService M1 Quick Tile & Launch Contracts', () {
    test('handles String launch action + separate quick search context', () async {
      pendingLaunchAction = 'quick_search';
      pendingQuickSearchContext = {
        'packageName': 'com.android.chrome',
        'domain': 'github.com',
        'quickFillPending': true,
        'hasPasswordField': true,
        'hasOtpField': true,
      };

      var zeroArgCalls = 0;
      QuickSearchContext? receivedContext;

      await NativeBridgeService.initialize(
        onQuickSearchRequested: () => zeroArgCalls++,
        onQuickSearchContextRequested: (ctx) => receivedContext = ctx,
      );

      expect(zeroArgCalls, 1);
      expect(receivedContext, isNotNull);
      expect(receivedContext!.packageName, 'com.android.chrome');
      expect(receivedContext!.domain, 'github.com');
      expect(receivedContext!.quickFillPending, isTrue);
      expect(receivedContext!.hasPasswordField, isTrue);
      expect(receivedContext!.hasOtpField, isTrue);

      expect(NativeBridgeService.lastQuickSearchContext, isNotNull);
      final consumed = NativeBridgeService.consumePendingQuickSearchContext();
      expect(consumed?.domain, 'github.com');
      expect(NativeBridgeService.lastQuickSearchContext, isNull);
      expect(NativeBridgeService.consumeLastQuickSearchContext(), isNull);
    });

    test('handles Map launch action payload without TypeError and invokes callbacks', () async {
      pendingLaunchAction = {
        'action': 'quick_search',
        'packageName': 'com.example.bank',
        'domain': 'bank.example.com',
        'quickFillPending': true,
        'hasPasswordField': true,
        'hasOtpField': true,
      };

      var zeroArgCalls = 0;
      QuickSearchContext? receivedContext;

      await NativeBridgeService.initialize(
        onQuickSearchRequested: () => zeroArgCalls++,
        onQuickSearchContextRequested: (ctx) => receivedContext = ctx,
      );

      expect(zeroArgCalls, 1);
      expect(receivedContext, isNotNull);
      expect(receivedContext!.packageName, 'com.example.bank');
      expect(receivedContext!.domain, 'bank.example.com');
      expect(receivedContext!.quickFillPending, isTrue);
      expect(receivedContext!.hasPasswordField, isTrue);
      expect(receivedContext!.hasOtpField, isTrue);

      final consumed = NativeBridgeService.consumeLastQuickSearchContext();
      expect(consumed?.packageName, 'com.example.bank');
      expect(NativeBridgeService.consumePendingQuickSearchContext(), isNull);
    });

    test('handles live native onQuickSearchRequested push with and without context', () async {
      var zeroArgCalls = 0;
      final contexts = <QuickSearchContext?>[];

      await NativeBridgeService.initialize(
        onQuickSearchRequested: () => zeroArgCalls++,
        onQuickSearchContextRequested: (ctx) => contexts.add(ctx),
      );

      final codec = const StandardMethodCodec();
      await messenger.handlePlatformMessage(
        channel.name,
        codec.encodeMethodCall(
          const MethodCall('onQuickSearchRequested', {
            'packageName': 'org.mozilla.firefox',
            'domain': 'proton.me',
            'quickFillPending': true,
            'hasPasswordField': false,
            'hasOtpField': true,
          }),
        ),
        (_) {},
      );

      await messenger.handlePlatformMessage(
        channel.name,
        codec.encodeMethodCall(const MethodCall('onQuickSearchRequested')),
        (_) {},
      );

      expect(zeroArgCalls, 2);
      expect(contexts.length, 2);
      expect(contexts[0]?.packageName, 'org.mozilla.firefox');
      expect(contexts[0]?.hasOtpField, isTrue);
      expect(contexts[1], isNull);
    });

    test('partial re-initialization preserves existing callbacks', () async {
      final capturedContexts = <QuickSearchContext?>[];
      var lockCalls = 0;
      var quickSearchCalls = 0;

      await NativeBridgeService.initialize(
        onQuickSearchContextRequested: (ctx) => capturedContexts.add(ctx),
        onLockVaultRequested: () => lockCalls++,
      );

      // Second partial initialize call omitting prior callbacks must preserve them
      await NativeBridgeService.initialize(
        onQuickSearchRequested: () => quickSearchCalls++,
      );

      final codec = const StandardMethodCodec();
      await messenger.handlePlatformMessage(
        channel.name,
        codec.encodeMethodCall(
          const MethodCall('onQuickSearchRequested', {
            'packageName': 'com.android.chrome',
            'domain': 'example.com',
            'quickFillPending': true,
            'hasPasswordField': true,
            'hasOtpField': false,
          }),
        ),
        (_) {},
      );
      await messenger.handlePlatformMessage(
        channel.name,
        codec.encodeMethodCall(const MethodCall('onLockVaultRequested')),
        (_) {},
      );

      expect(quickSearchCalls, 1);
      expect(capturedContexts.length, 1);
      expect(capturedContexts.single?.domain, 'example.com');
      expect(lockCalls, 1);

      NativeBridgeService.resetForTesting();
    });

    test('openUnknownAppSourcesSettings forwards native result', () async {
      openUnknownResult = true;
      expect(await NativeBridgeService.openUnknownAppSourcesSettings(), isTrue);

      openUnknownResult = false;
      expect(await NativeBridgeService.openUnknownAppSourcesSettings(), isFalse);

      expect(
        recordedCalls.where((c) => c.method == 'openUnknownAppSourcesSettings').length,
        2,
      );
    });

    test('returnToPreviousApp sends optional quickFillPayload map', () async {
      final payload = {
        'username': 'alice',
        'password': 'pw',
        'totpSecret': 'JBSWY3DPEHPK3PXP',
        'targetPackage': 'com.android.chrome',
        'targetDomain': 'bank.com',
      };

      expect(
        await NativeBridgeService.returnToPreviousApp(quickFillPayload: payload),
        isTrue,
      );
      expect(await NativeBridgeService.returnToPreviousApp(), isTrue);

      final calls = recordedCalls.where((c) => c.method == 'returnToPreviousApp').toList();
      expect(calls.length, 2);
      expect(calls[0].arguments, {'quickFillPayload': payload});
      expect(calls[1].arguments, isNull);
    });

    test('openUnknownAppSourcesSettings and returnToPreviousApp return false on null or PlatformException', () async {
      messenger.setMockMethodCallHandler(channel, (call) async {
        recordedCalls.add(call);
        if (call.method == 'openUnknownAppSourcesSettings') {
          return null;
        }
        if (call.method == 'returnToPreviousApp') {
          throw PlatformException(code: 'ERR', message: 'failed');
        }
        return null;
      });

      expect(await NativeBridgeService.openUnknownAppSourcesSettings(), isFalse);
      expect(await NativeBridgeService.returnToPreviousApp(), isFalse);
    });

    test('setVaultLockState updates lock flag and NEVER calls clearAutofillIndex', () async {
      await NativeBridgeService.setVaultLockState(true);
      await NativeBridgeService.setVaultLockState(false);

      final lockCalls = recordedCalls.where((c) => c.method == 'setVaultLockState').toList();
      expect(lockCalls.length, 2);
      expect(lockCalls[0].arguments, {'isUnlocked': true});
      expect(lockCalls[1].arguments, {'isUnlocked': false});
      expect(
        recordedCalls.where((c) => c.method == 'clearAutofillIndex'),
        isEmpty,
      );
    });
  });
}
