import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:multipad/services/native_bridge_service.dart';
import 'package:multipad/widgets/desktop_title_bar.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.multipad.multipad/native');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUp(() {
    NativeBridgeService.resetForTesting();
    DesktopTitleBar.debugIsMacOS = null;
    DesktopTitleBar.debugIsWindows = null;
    NativeBridgeService.debugIsDesktopOverride = true;
  });

  tearDown(() {
    NativeBridgeService.resetForTesting();
    DesktopTitleBar.debugIsMacOS = null;
    DesktopTitleBar.debugIsWindows = null;
    NativeBridgeService.debugIsDesktopOverride = null;
    messenger.setMockMethodCallHandler(channel, null);
  });

  group('Feature 11: Desktop Extension Bundling Contracts', () {
    test('pubspec.yaml declares extension/ assets and v1.6.0 release version', () {
      final pubspec = File('pubspec.yaml').readAsStringSync();
      expect(pubspec, contains('- extension/'));
      expect(pubspec, contains('- extension/icons/'));
      expect(pubspec, contains('version: 1.6.0+7'));
    });

    test('windows/CMakeLists.txt installs extension/ excluding test/', () {
      final cmake = File('windows/CMakeLists.txt').readAsStringSync();
      expect(cmake, contains('MULTIPAD_EXTENSION_SOURCE_DIR'));
      expect(cmake, contains(r'${INSTALL_BUNDLE_LIB_DIR}/extension'));
      expect(cmake, contains('REGEX "/test(/|\$)" EXCLUDE'));
    });

    test('macos project.pbxproj has Bundle Browser Extension phase excluding test/', () {
      final pbxproj =
          File('macos/Runner.xcodeproj/project.pbxproj').readAsStringSync();
      expect(pbxproj, contains('Bundle Browser Extension'));
      expect(
        pbxproj,
        contains(r'${TARGET_BUILD_DIR}/${UNLOCALIZED_RESOURCES_FOLDER_PATH}/extension'),
      );
      expect(pbxproj, contains('multipad-firefox.xpi'));
      expect(pbxproj, contains('multipad-extension.zip'));
    });
  });

  group('Feature 13: Windows Installer Silent Relaunch Contract', () {
    test('multipad_setup.iss [Run] omits skipifsilent and PrepareToInstall waits 500ms', () {
      final iss = File('windows/installer/multipad_setup.iss').readAsStringSync();
      final runMatch = RegExp(
        r'\[Run\]([\s\S]*?)\[UninstallDelete\]',
        caseSensitive: false,
      ).firstMatch(iss);
      expect(runMatch, isNotNull);
      expect(runMatch!.group(1)!.toLowerCase(), isNot(contains('skipifsilent')));
      expect(iss, contains('Sleep(500);'));
      expect(iss, contains('CloseApplications=yes'));
      expect(iss, contains('RestartApplications=yes'));
    });
  });

  group('Feature 12: Native Window Polish & Reactive Maximize Sync', () {
    test('native desktop sources contain DPI resize, WM_SIZE, and NSWindowDelegate sync', () {
      final win32 = File('windows/runner/win32_window.cpp').readAsStringSync();
      expect(win32, contains('FlutterDesktopGetDpiForMonitor(monitor)'));

      final flutterWin =
          File('windows/runner/flutter_window.cpp').readAsStringSync();
      expect(flutterWin, contains('case WM_SIZE:'));
      expect(flutterWin, contains('"onWindowMaximizedChanged"'));

      final appDelegate =
          File('macos/Runner/AppDelegate.swift').readAsStringSync();
      expect(appDelegate, contains('.fullScreen'));
      expect(appDelegate, contains('windowDidResize'));
      expect(appDelegate, contains('windowDidEnterFullScreen'));
      expect(appDelegate, contains('windowDidExitFullScreen'));
      expect(appDelegate, contains('Thread.isMainThread'));
      expect(appDelegate, contains('"onWindowMaximizedChanged"'));
    });

    test('NativeBridgeService dispatches onWindowMaximizedChanged and preserves M1 ??= callbacks', () async {
      final receivedSingle = <bool>[];
      final receivedListener = <bool>[];
      var quickSearchCalls = 0;
      var lockCalls = 0;

      void listener(bool isMax) => receivedListener.add(isMax);
      NativeBridgeService.addWindowMaximizedListener(listener);
      // Duplicate add should not register twice.
      NativeBridgeService.addWindowMaximizedListener(listener);

      await NativeBridgeService.initialize(
        onQuickSearchRequested: () => quickSearchCalls++,
        onLockVaultRequested: () => lockCalls++,
        onWindowMaximizedChanged: receivedSingle.add,
      );

      // Partial re-initialize must preserve existing callbacks via ??=.
      await NativeBridgeService.initialize();

      const codec = StandardMethodCodec();
      await messenger.handlePlatformMessage(
        channel.name,
        codec.encodeMethodCall(
          const MethodCall('onWindowMaximizedChanged', {'isMaximized': true}),
        ),
        (_) {},
      );
      await messenger.handlePlatformMessage(
        channel.name,
        codec.encodeMethodCall(
          const MethodCall('onWindowMaximizedChanged', false),
        ),
        (_) {},
      );
      await messenger.handlePlatformMessage(
        channel.name,
        codec.encodeMethodCall(const MethodCall('onQuickSearchRequested')),
        (_) {},
      );
      await messenger.handlePlatformMessage(
        channel.name,
        codec.encodeMethodCall(const MethodCall('onLockVaultRequested')),
        (_) {},
      );

      expect(receivedSingle, [true, false]);
      expect(receivedListener, [true, false]);
      expect(quickSearchCalls, 1);
      expect(lockCalls, 1);

      NativeBridgeService.removeWindowMaximizedListener(listener);
      await messenger.handlePlatformMessage(
        channel.name,
        codec.encodeMethodCall(
          const MethodCall('onWindowMaximizedChanged', {'isMaximized': true}),
        ),
        (_) {},
      );
      expect(receivedListener, [true, false]);
    });

    testWidgets('DesktopTitleBar updates maximize icon reactively, drags at >=3px, and fits 320px width', (tester) async {
      DesktopTitleBar.debugIsMacOS = false;
      DesktopTitleBar.debugIsWindows = true;
      final calls = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        if (call.method == 'isWindowMaximized') return false;
        return true;
      });

      await tester.binding.setSurfaceSize(const Size(320, 480));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                DesktopTitleBar(),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.byTooltip('Maximize'), findsOneWidget);

      // Native push updates tooltip from Maximize -> Restore -> Maximize.
      const codec = StandardMethodCodec();
      await messenger.handlePlatformMessage(
        channel.name,
        codec.encodeMethodCall(
          const MethodCall('onWindowMaximizedChanged', {'isMaximized': true}),
        ),
        (_) {},
      );
      await tester.pump();
      expect(find.byTooltip('Restore'), findsOneWidget);

      await messenger.handlePlatformMessage(
        channel.name,
        codec.encodeMethodCall(
          const MethodCall('onWindowMaximizedChanged', {'isMaximized': false}),
        ),
        (_) {},
      );
      await tester.pump();
      expect(find.byTooltip('Maximize'), findsOneWidget);

      // 6px pointer move (<18px Flutter pan slop) triggers snappy drag via Listener.
      final gesture = await tester.startGesture(
        tester.getCenter(find.text('MultiPad')),
      );
      await gesture.moveBy(const Offset(6, 0));
      await tester.pump();
      await gesture.up();
      await tester.pumpAndSettle();

      expect(calls, contains('windowStartDragging'));
    });
  });
}
