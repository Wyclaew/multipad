// ignore_for_file: invalid_use_of_visible_for_testing_member
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:multipad/constants.dart';
import 'package:multipad/models/vault_item.dart';
import 'package:multipad/providers/auth_provider.dart';
import 'package:multipad/services/browser_bridge_service.dart';
import 'package:multipad/services/crypto_service.dart';
import 'package:multipad/services/extension_installer_service.dart';
import 'package:multipad/services/native_bridge_service.dart';
import 'package:multipad/services/totp_service.dart';
import 'package:multipad/services/update_service.dart';
import 'package:multipad/screens/auth_screen.dart';
import 'package:multipad/screens/splash_screen.dart';
import 'package:multipad/widgets/desktop_title_bar.dart';
import 'package:multipad/widgets/extension_setup_sheet.dart';
import 'package:multipad/widgets/update_dialog.dart';
import 'package:path/path.dart' as p;

import 'test_helpers.dart';

class _MockUpdateHttpClient extends http.BaseClient {
  final Uint8List payload;
  int callCount = 0;

  _MockUpdateHttpClient(this.payload);

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    callCount++;
    return http.StreamedResponse(
      Stream<List<int>>.value(payload),
      200,
      contentLength: payload.length,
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
  // R3.1: Real BrowserBridgeService Loopback HTTP & Persistence (Feature 9)
  // ===========================================================================
  group('Tier 1 R3: Real BrowserBridgeService Contracts', () {
    test('R3.1.1 BrowserBridgeService rejects non-loopback address and binds ephemeral port: 0', () async {
      final bridge = BrowserBridgeService(
        isUnlocked: () => true,
        getItems: () => const [],
      );
      activeBridges.add(bridge);

      await expectLater(
        () => bridge.start(port: 0, address: InternetAddress.anyIPv4),
        throwsArgumentError,
      );

      await bridge.start(port: 0);
      expect(bridge.isRunning, isTrue);
      expect(bridge.port, greaterThan(0));
      expect(bridge.baseUrl, 'http://127.0.0.1:${bridge.port}');
    });

    test('R3.1.2 BrowserBridgeService enforces Host DNS-rebinding, Origin, and 256KB body guards', () async {
      final bridge = BrowserBridgeService(
        isUnlocked: () => true,
        getItems: () => const [],
        initialPairingCode: '654321',
      );
      activeBridges.add(bridge);
      await bridge.start(port: 0);

      // Forged Host header -> 403 Forbidden (use raw Socket to send arbitrary Host header)
      final sock = await Socket.connect('127.0.0.1', bridge.port);
      sock.write('GET /status HTTP/1.1\r\nHost: evil.attacker.com\r\nConnection: close\r\n\r\n');
      await sock.flush();
      final rawResp = await utf8.decoder.bind(sock).join();
      await sock.close();
      expect(rawResp, contains('403'));

      // Disallowed web Origin -> 403 Forbidden
      await E2ETestHelpers.withRealLoopbackHttp(() async {
        final badOrigin = await http.post(
          Uri.parse('${bridge.baseUrl}/query'),
          headers: {
            'Origin': 'https://evil.com',
            'Authorization': 'Bearer ${bridge.pairingToken}',
            'Content-Type': 'application/json',
          },
          body: jsonEncode({'url': 'https://github.com'}),
        );
        expect(badOrigin.statusCode, 403);

        // Oversized >256KB payload -> 413 Request Entity Too Large
        final hugeBody = 'A' * (BrowserBridgeService.maxBodyBytes + 128);
        final tooLarge = await http.post(
          Uri.parse('${bridge.baseUrl}/query'),
          headers: {
            'Origin': 'moz-extension://1111-2222',
            'Authorization': 'Bearer ${bridge.pairingToken}',
            'Content-Type': 'application/json',
          },
          body: hugeBody,
        );
        expect(tooLarge.statusCode, 413);
      });
    });

    test('R3.1.3 BrowserBridgeService pairs with 6-digit PIN, gates lock (423), and returns eTLD+1 + live TOTP', () async {
      var unlocked = false;
      final items = <VaultItem>[
        E2ETestHelpers.sampleCredential(
          id: 'gh-root',
          title: 'GitHub Root',
          website: 'https://github.com',
          totpSecret: 'JBSWY3DPEHPK3PXP',
        ),
        E2ETestHelpers.sampleCredential(
          id: 'gh-auth',
          title: 'GitHub Auth',
          website: 'https://auth.github.com',
          totpSecret: '',
        ),
        E2ETestHelpers.sampleCredential(
          id: 'unrelated',
          title: 'Evil Lookalike',
          website: 'https://evilgithub.com',
        ),
      ];

      final bridge = BrowserBridgeService(
        isUnlocked: () => unlocked,
        getItems: () => items,
        initialPairingCode: '246810',
      );
      activeBridges.add(bridge);
      await bridge.start(port: 0);

      await E2ETestHelpers.withRealLoopbackHttp(() async {
        // Wrong PIN rejected
        final badPair = await http.post(
          Uri.parse('${bridge.baseUrl}/pair'),
          headers: {
            'Origin': 'moz-extension://addon-uuid',
            'Content-Type': 'application/json',
          },
          body: jsonEncode({'pin': '000000'}),
        );
        expect(badPair.statusCode, 401);

        // Valid PIN issues token
        final goodPair = await http.post(
          Uri.parse('${bridge.baseUrl}/pair'),
          headers: {
            'Origin': 'moz-extension://addon-uuid',
            'Content-Type': 'application/json',
          },
          body: jsonEncode({'pin': '246810'}),
        );
        expect(goodPair.statusCode, 200);
        final token = (jsonDecode(goodPair.body) as Map)['token'] as String;

        // Locked vault -> 423 Locked
        final lockedQuery = await http.post(
          Uri.parse('${bridge.baseUrl}/query'),
          headers: {
            'Origin': 'moz-extension://addon-uuid',
            'Authorization': 'Bearer $token',
            'Content-Type': 'application/json',
          },
          body: jsonEncode({'url': 'https://auth.github.com/login'}),
        );
        expect(lockedQuery.statusCode, 423);

        // Unlocked -> eTLD+1 sorted matches with live TOTP, excluding evilgithub.com
        unlocked = true;
        final openQuery = await http.post(
          Uri.parse('${bridge.baseUrl}/query'),
          headers: {
            'Origin': 'moz-extension://addon-uuid',
            'Authorization': 'Bearer $token',
            'Content-Type': 'application/json',
          },
          body: jsonEncode({'url': 'https://auth.github.com/login'}),
        );
        expect(openQuery.statusCode, 200);
        final matches = (jsonDecode(openQuery.body) as Map)['matches'] as List;
        expect(matches.length, 2);
        expect(matches.first['id'], 'gh-auth');
        expect(matches[1]['id'], 'gh-root');
        expect(
          matches[1]['totp'],
          TotpService.generateCode('JBSWY3DPEHPK3PXP'),
        );
      });
    });

    test('R3.1.4 BrowserBridgeService /status version equals AppConstants.appVersion', () async {
      final bridge = BrowserBridgeService(
        isUnlocked: () => true,
        getItems: () => const [],
      );
      activeBridges.add(bridge);
      await bridge.start(port: 0);

      await E2ETestHelpers.withRealLoopbackHttp(() async {
        final resp = await http.get(Uri.parse('${bridge.baseUrl}/status'));
        expect(resp.statusCode, 200);
        final data = jsonDecode(resp.body) as Map<String, dynamic>;

        expect(
          data['version'],
          AppConstants.appVersion,
          reason: 'BrowserBridgeService.currentVersion must match AppConstants.appVersion.',
        );
      });
    });

    test('R3.1.5 BrowserBridgeService persists pairing token in FlutterSecureStorage across restarts', () async {
      final bridge1 = BrowserBridgeService(
        isUnlocked: () => true,
        getItems: () => const [],
      );
      activeBridges.add(bridge1);
      await bridge1.start(port: 0);
      final firstToken = bridge1.pairingToken;
      await bridge1.stop();

      const storage = FlutterSecureStorage();
      final stored = await storage.read(key: 'multipad_browser_pairing_token_v1');

      final bridge2 = BrowserBridgeService(
        isUnlocked: () => true,
        getItems: () => const [],
      );
      activeBridges.add(bridge2);
      await bridge2.start(port: 0);

      expect(
        stored,
        isNotNull,
        reason: 'Pairing token must be persisted in FlutterSecureStorage under multipad_browser_pairing_token_v1.',
      );
      expect(
        bridge2.pairingToken,
        firstToken,
        reason: 'A restarted BrowserBridgeService must retain the persisted pairing token.',
      );
    });

    test('R3.1.6 BrowserBridgeService serves /pair/auto (single-use), /extension/multipad-firefox.xpi & /extension/install (CSP, no secrets)', () async {
      final bridge = BrowserBridgeService(
        isUnlocked: () => true,
        getItems: () => const [],
        initialPairingCode: '998877',
      );
      activeBridges.add(bridge);
      await bridge.start(port: 0);

      await E2ETestHelpers.withRealLoopbackHttp(() async {
        // 1. /extension/multipad-firefox.xpi returns valid XPI zip bytes
        final xpiResp = await http.get(
          Uri.parse('${bridge.baseUrl}/api/v1/extension/multipad-firefox.xpi'),
        );
        expect(xpiResp.statusCode, 200);
        expect(xpiResp.headers['content-type'], contains('application/x-xpinstall'));
        expect(xpiResp.bodyBytes.length, greaterThan(1000));
        expect(xpiResp.bodyBytes[0], 0x50); // 'P'
        expect(xpiResp.bodyBytes[1], 0x4B); // 'K'

        // 2. /extension/install serves CSP-hardened HTML with NO token or pairing PIN leaked
        bridge.armAutoPairing();
        expect(bridge.isAutoPairArmed, isTrue);

        final installHtml = await http.get(
          Uri.parse('${bridge.baseUrl}/api/v1/extension/install'),
        );
        expect(installHtml.statusCode, 200);
        expect(installHtml.headers['content-security-policy'], contains("default-src 'none'"));
        expect(installHtml.body, contains('MultiPad Firefox Extension Setup'));
        expect(installHtml.body, isNot(contains(bridge.pairingToken)));
        expect(installHtml.body, isNot(contains('998877')));

        // 3. /pair/auto succeeds once for extension origin, then disarms single-use window
        final autoPair = await http.post(
          Uri.parse('${bridge.baseUrl}/api/v1/pair/auto'),
          headers: {'Origin': 'moz-extension://firefox-auto-uuid'},
        );
        expect(autoPair.statusCode, 200);
        final token = (jsonDecode(autoPair.body) as Map)['token'] as String;
        expect(token, bridge.pairingToken);
        expect(bridge.isAutoPairArmed, isFalse);
        expect(bridge.pairedExtensionCount, 1);

        // 4. Explicit disarmAutoPairing clears armed state
        bridge.armAutoPairing();
        expect(bridge.isAutoPairArmed, isTrue);
        bridge.disarmAutoPairing();
        expect(bridge.isAutoPairArmed, isFalse);
      });
    });
  });

  // ===========================================================================
  // R3.2: ExtensionInstallerService & Storeless Firefox Package (Feature 10)
  // ===========================================================================
  group('Tier 1 R3: ExtensionInstallerService Contracts', () {
    test('R3.2.1 ExtensionInstallerService resolves extension dir, manifest.json (gecko id), and valid XPI zip', () {
      final dir = ExtensionInstallerService.getExtensionDirectoryPath();
      final manifestPath = ExtensionInstallerService.getManifestPath();
      final xpiPath = ExtensionInstallerService.getXpiPath();

      expect(dir, isNotNull);
      expect(Directory(dir!).existsSync(), isTrue);
      expect(manifestPath, isNotNull);
      expect(File(manifestPath!).existsSync(), isTrue);
      expect(xpiPath, isNotNull);
      expect(File(xpiPath!).existsSync(), isTrue);

      final manifest = jsonDecode(File(manifestPath).readAsStringSync()) as Map<String, dynamic>;
      expect(
        manifest['browser_specific_settings']?['gecko']?['id'],
        ExtensionInstallerService.extensionId,
      );

      final xpiBytes = File(xpiPath).readAsBytesSync();
      expect(xpiBytes.length, greaterThan(1000));
      expect(xpiBytes[0], 0x50); // 'P'
      expect(xpiBytes[1], 0x4B); // 'K'
    });

    test('R3.2.2 ExtensionInstallerService copyPathToClipboard writes valid path to clipboard', () async {
      final ok = await ExtensionInstallerService.copyPathToClipboard(isFirefox: true);
      expect(ok, isTrue);
      expect(E2ETestHelpers.capturedClipboardText, isNotNull);
      expect(E2ETestHelpers.capturedClipboardText, contains('extension'));
    });

    test('R3.2.3 ExtensionInstallerService supports macOS Resources path & Uri.file policy URLs', () {
      final src = File('lib/services/extension_installer_service.dart').readAsStringSync();
      expect(
        src,
        contains('Resources/extension'),
        reason: 'macOS .app bundle must resolve Contents/Resources/extension.',
      );
      expect(
        src,
        contains('Uri.file'),
        reason: 'Firefox policies.json install_url must use Uri.file() for cross-platform file:/// URLs.',
      );
    });

    test('R3.2.4 ExtensionInstallerService detects Firefox editions and installs merged policies.json', () async {
      final existingPaths = <String>{
        '/Applications/Firefox.app',
        '/Applications/Firefox.app/Contents/MacOS/firefox',
        '/Applications/Firefox Developer Edition.app',
        '/Applications/Firefox Developer Edition.app/Contents/MacOS/firefox',
        '/Applications/Firefox Nightly.app',
        '/Applications/Firefox Nightly.app/Contents/MacOS/firefox',
        '/tmp/fake/multipad-firefox.xpi',
      };
      final detected = await ExtensionInstallerService.detectFirefoxInstallations(
        isMacOSOverride: true,
        isWindowsOverride: false,
        isLinuxOverride: false,
        homeOverride: '/Users/tester',
        existsSyncOverride: existingPaths.contains,
      );
      expect(detected.length, 3);
      expect(
        detected.firstWhere((e) => e.edition == FirefoxEdition.release).supportsUnsignedPolicy,
        isFalse,
      );
      expect(
        detected.firstWhere((e) => e.edition == FirefoxEdition.developerEdition).supportsUnsignedPolicy,
        isTrue,
      );

      final written = <String, String>{};
      final devInstall = detected.where((e) => e.edition == FirefoxEdition.developerEdition).toList();
      final policyOk = await ExtensionInstallerService.installFirefoxPolicy(
        xpiPathOverride: '/tmp/fake/multipad-firefox.xpi',
        installationsOverride: devInstall,
        existsSyncOverride: (p) => p == '/tmp/fake/multipad-firefox.xpi' || p == devInstall.first.policyFilePath,
        readStringSyncOverride: (_) => jsonEncode({
          'policies': {'DisableTelemetry': true}
        }),
        writeStringSyncOverride: (path, content) => written[path] = content,
        isMacOSOverride: true,
        isWindowsOverride: false,
        isLinuxOverride: false,
      );
      expect(policyOk, isTrue);
      final parsed = jsonDecode(written.values.single) as Map<String, dynamic>;
      expect(parsed['policies']['DisableTelemetry'], isTrue);
      expect(
        parsed['policies']['ExtensionSettings'][ExtensionInstallerService.extensionId]['install_url'],
        'file:///tmp/fake/multipad-firefox.xpi',
      );
      // S9 hardening: never globally disable Firefox extension signature checks
      expect(
        (parsed['policies']['Preferences'] as Map?)
                ?.containsKey('xpinstall.signatures.required') ??
            false,
        isFalse,
      );
    });

    test('R3.2.5 ExtensionInstallerService.installForFirefox (1-step policy & Release fallback) & ensureExtensionExtracted', () async {
      ExtensionInstallerService.resetCachedExtractedDirForTest();
      final isolatedRoot = Directory(
        p.join(E2ETestHelpers.ensureTestTempDir().path, 'isolated_app'),
      )..createSync(recursive: true);
      final extractDir = Directory(p.join(isolatedRoot.path, 'extracted_ext'));
      final extractedPath = await ExtensionInstallerService.ensureExtensionExtracted(
        targetDirectoryOverride: extractDir.path,
        currentDirOverride: isolatedRoot.path,
        executablePathOverride: p.join(isolatedRoot.path, 'bin', 'multipad'),
        assetLoader: (assetKey) async {
          final bytes = utf8.encode('{"asset":"$assetKey"}');
          return ByteData.sublistView(Uint8List.fromList(bytes));
        },
      );
      expect(extractedPath, extractDir.path);
      expect(File(p.join(extractDir.path, 'manifest.json')).existsSync(), isTrue);
      expect(File(p.join(extractDir.path, 'background.js')).existsSync(), isTrue);

      final bridge = BrowserBridgeService(
        isUnlocked: () => true,
        getItems: () => const [],
      );
      activeBridges.add(bridge);
      await bridge.start(port: 0);

      // Policy-capable Dev Edition -> writes policy, arms auto-pair, opens loopback install URL
      String? launchedUrl;
      final devResult = await ExtensionInstallerService.installForFirefox(
        bridge: bridge,
        extractorOverride: () async => extractDir.path,
        detectOverride: () async => const [
          FirefoxInstallation(
            edition: FirefoxEdition.developerEdition,
            displayName: 'Firefox Developer Edition',
            installDir: '/Applications/Firefox Developer Edition.app',
            executablePath: '/Applications/Firefox Developer Edition.app/Contents/MacOS/firefox',
            policyFilePath: '/Applications/Firefox Developer Edition.app/Contents/Resources/distribution/policies.json',
            supportsUnsignedPolicy: true,
          ),
        ],
        policyInstallerOverride: (_, __) async => true,
        launcherOverride: (url, _) async {
          launchedUrl = url;
          return true;
        },
      );
      expect(devResult.success, isTrue);
      expect(devResult.policyInstalled, isTrue);
      expect(devResult.autoPairArmed, isTrue);
      expect(launchedUrl, contains('/api/v1/extension/install'));

      // Standard Firefox Release -> copies manifest path & opens about:debugging
      bridge.disarmAutoPairing();
      String? fallbackUrl;
      final releaseResult = await ExtensionInstallerService.installForFirefox(
        bridge: bridge,
        extractorOverride: () async => extractDir.path,
        detectOverride: () async => const [
          FirefoxInstallation(
            edition: FirefoxEdition.release,
            displayName: 'Firefox',
            installDir: '/Applications/Firefox.app',
            executablePath: '/Applications/Firefox.app/Contents/MacOS/firefox',
            policyFilePath: '/Applications/Firefox.app/Contents/Resources/distribution/policies.json',
            supportsUnsignedPolicy: false,
          ),
        ],
        clipboardCopierOverride: () async => true,
        launcherOverride: (url, _) async {
          fallbackUrl = url;
          return true;
        },
      );
      expect(releaseResult.success, isTrue);
      expect(releaseResult.policyInstalled, isFalse);
      expect(releaseResult.clipboardCopied, isTrue);
      expect(releaseResult.autoPairArmed, isTrue);
      expect(fallbackUrl, 'about:debugging#/runtime/this-firefox');
      ExtensionInstallerService.resetCachedExtractedDirForTest();
    });

    testWidgets('R3.2.6 ExtensionSetupSheet renders diagnostics, editions, 1-step button & PIN in EN/TR', (tester) async {
      final bridge = BrowserBridgeService(
        isUnlocked: () => true,
        getItems: () => const [],
        initialPairingCode: '135790',
      );
      activeBridges.add(bridge);
      await tester.runAsync(() => bridge.start(port: 0));

      var oneStepCalled = false;
      await E2ETestHelpers.pumpLocalizedApp(
        tester,
        Scaffold(
          body: SingleChildScrollView(
            child: ExtensionSetupSheet(
              bridgeOverride: bridge,
              detectFirefoxOverride: () async => const [
                FirefoxInstallation(
                  edition: FirefoxEdition.developerEdition,
                  displayName: 'Firefox Developer Edition',
                  installDir: '/Applications/Firefox Developer Edition.app',
                  executablePath: '/Applications/Firefox Developer Edition.app/Contents/MacOS/firefox',
                  policyFilePath: '/Applications/Firefox Developer Edition.app/Contents/Resources/distribution/policies.json',
                  supportsUnsignedPolicy: true,
                ),
              ],
              installForFirefoxOverride: () async {
                oneStepCalled = true;
                bridge.armAutoPairing();
                return const ExtensionInstallResult(
                  success: true,
                  autoPairArmed: true,
                  policyInstalled: true,
                  launched: true,
                );
              },
            ),
          ),
        ),
        locale: const Locale('en'),
        surfaceSize: const Size(800, 600),
      );
      await tester.pumpAndSettle();

      expect(find.text('Firefox Extension Setup'), findsOneWidget);
      expect(find.text('Firefox Developer Edition (Policy)'), findsOneWidget);
      expect(find.byKey(const ValueKey('setup_sheet_manual_pin')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('btn_one_step_firefox_install')));
      await tester.pumpAndSettle();

      expect(oneStepCalled, isTrue);
      expect(find.byKey(const ValueKey('setup_sheet_autopair_chip')), findsOneWidget);
      expect(find.byKey(const ValueKey('setup_sheet_status_message')), findsOneWidget);

      await tester.pumpWidget(const SizedBox());
    });
  });

  // ===========================================================================
  // R3.3: DesktopTitleBar Frameless Window & Brand Contracts (Feature 12)
  // ===========================================================================
  group('Tier 1 R3: DesktopTitleBar Frameless Chrome Contracts', () {
    testWidgets('R3.3.1 DesktopTitleBar renders zero-height SizedBox on mobile/non-desktop', (tester) async {
      DesktopTitleBar.debugIsMacOS = false;
      DesktopTitleBar.debugIsWindows = false;

      await E2ETestHelpers.pumpLocalizedApp(
        tester,
        const Scaffold(appBar: DesktopTitleBar(), body: SizedBox()),
      );
      await tester.pump();

      expect(find.text('MultiPad'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('R3.3.2 DesktopTitleBar Windows controls invoke windowMinimize, windowMaximize, windowClose', (tester) async {
      DesktopTitleBar.debugIsMacOS = false;
      DesktopTitleBar.debugIsWindows = true;
      NativeBridgeService.debugIsDesktopOverride = true;

      await E2ETestHelpers.pumpLocalizedApp(
        tester,
        const Scaffold(appBar: DesktopTitleBar(), body: SizedBox()),
      );
      await tester.pump();

      await tester.tap(find.byTooltip('Minimize'));
      await tester.tap(find.byTooltip('Maximize'));
      await tester.tap(find.byTooltip('Close'));
      await tester.pump();

      expect(E2ETestHelpers.invokedNativeMethods, contains('native:windowMinimize'));
      expect(E2ETestHelpers.invokedNativeMethods, contains('native:windowMaximize'));
      expect(E2ETestHelpers.invokedNativeMethods, contains('native:windowClose'));

      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('R3.3.3 DesktopTitleBar macOS reserves 78px leading space and hides Windows controls', (tester) async {
      DesktopTitleBar.debugIsMacOS = true;
      DesktopTitleBar.debugIsWindows = false;
      NativeBridgeService.debugIsDesktopOverride = true;

      await E2ETestHelpers.pumpLocalizedApp(
        tester,
        const Scaffold(appBar: DesktopTitleBar(), body: SizedBox()),
      );
      await tester.pump();

      expect(find.byTooltip('Minimize'), findsNothing);
      expect(find.byTooltip('Close'), findsNothing);
      expect(
        find.byWidgetPredicate((w) => w is SizedBox && w.width == 78.0),
        findsOneWidget,
      );

      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('R3.3.4 DesktopTitleBar renders brand logo and reacts to onWindowMaximizedChanged push', (tester) async {
      DesktopTitleBar.debugIsMacOS = false;
      DesktopTitleBar.debugIsWindows = true;
      NativeBridgeService.debugIsDesktopOverride = true;
      E2ETestHelpers.setMockWindowMaximized(false);

      await NativeBridgeService.initialize();
      await E2ETestHelpers.pumpLocalizedApp(
        tester,
        const Scaffold(appBar: DesktopTitleBar(), body: SizedBox()),
      );
      await tester.pump();

      // Target R3: Brand logo instead of generic shield icon
      expect(
        find.byWidgetPredicate(
          (w) => w is Image && w.image is AssetImage && (w.image as AssetImage).assetName == 'assets/images/multipad_logo.png',
        ),
        findsOneWidget,
        reason: 'DesktopTitleBar should render multipad_logo.png brand asset.',
      );

      // Target R3: Reactive maximize state push from WM_SIZE / NSWindowDelegate
      expect(find.byTooltip('Maximize'), findsOneWidget);
      await E2ETestHelpers.simulateNativePush('onWindowMaximizedChanged', {'isMaximized': true});
      await tester.pump();
      expect(
        find.byTooltip('Restore'),
        findsOneWidget,
        reason: 'DesktopTitleBar must reactively update maximize/restore button on native onWindowMaximizedChanged push.',
      );

      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('R3.3.5 DesktopTitleBar drag invokes windowStartDragging and double-tap toggles maximize', (tester) async {
      DesktopTitleBar.debugIsMacOS = false;
      DesktopTitleBar.debugIsWindows = true;
      NativeBridgeService.debugIsDesktopOverride = true;
      E2ETestHelpers.setMockWindowMaximized(false);

      await E2ETestHelpers.pumpLocalizedApp(
        tester,
        const Scaffold(appBar: DesktopTitleBar(), body: SizedBox()),
      );
      await tester.pump();

      final titleFinder = find.text('MultiPad');
      expect(titleFinder, findsOneWidget);

      // Drag gesture triggers windowStartDragging
      await tester.drag(titleFinder, const Offset(40, 0));
      await tester.pump();
      expect(E2ETestHelpers.invokedNativeMethods, contains('native:windowStartDragging'));

      // Double-tap toggles maximize and refreshes state
      await tester.tap(titleFinder);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tap(titleFinder);
      await tester.pumpAndSettle();

      expect(E2ETestHelpers.invokedNativeMethods, contains('native:windowMaximize'));
      expect(E2ETestHelpers.invokedNativeMethods, contains('native:isWindowMaximized'));
      expect(find.byTooltip('Restore'), findsOneWidget);

      await tester.pumpWidget(const SizedBox());
    });
  });

  // ===========================================================================
  // R3.4: UpdateService & UpdateDialog In-Place Contracts (Features 13, 14)
  // ===========================================================================
  group('Tier 1 R3: UpdateService & UpdateDialog Contracts', () {
    test('R3.4.1 UpdateService SHA-256 verification rejects tampered asset and caches valid download', () async {
      final goodBytes = Uint8List.fromList(utf8.encode('VALID_MULTIPAD_BINARY_150'));
      final goodSha = CryptoService.sha256HexBytes(goodBytes);
      final tamperedBytes = Uint8List.fromList(utf8.encode('TAMPERED_BINARY'));

      final tmpDir = E2ETestHelpers.ensureTestTempDir();

      // Tampered download must throw & delete corrupt file
      final badAsset = ReleaseAsset(
        name: 'MultiPad-macOS.dmg',
        downloadUrl: 'https://example.invalid/bad.dmg',
        size: tamperedBytes.length,
        expectedSha256: goodSha,
      );
      await expectLater(
        () => UpdateService.downloadAndInstall(
          badAsset,
          httpClient: _MockUpdateHttpClient(tamperedBytes),
          tempDirProvider: () async => tmpDir,
          installImmediately: false,
        ),
        throwsException,
      );
      expect(
        File(p.join(tmpDir.path, 'multipad_update_MultiPad-macOS.dmg')).existsSync(),
        isFalse,
      );

      // Valid download succeeds, then second call reuses cache with 0 HTTP calls
      final goodAsset = ReleaseAsset(
        name: 'MultiPad-macOS.dmg',
        downloadUrl: 'https://example.invalid/good.dmg',
        size: goodBytes.length,
        expectedSha256: goodSha,
      );
      final client1 = _MockUpdateHttpClient(goodBytes);
      final path1 = await UpdateService.downloadAndInstall(
        goodAsset,
        httpClient: client1,
        tempDirProvider: () async => tmpDir,
        installImmediately: false,
      );
      expect(client1.callCount, 1);
      expect(File(path1).existsSync(), isTrue);

      final client2 = _MockUpdateHttpClient(goodBytes);
      final path2 = await UpdateService.downloadAndInstall(
        goodAsset,
        httpClient: client2,
        tempDirProvider: () async => tmpDir,
        installImmediately: false,
      );
      expect(client2.callCount, 0);
      expect(path2, path1);
    });

    test('R3.4.2 UpdateService macOS and Windows in-place helpers generate safe scripts without exiting test VM', () async {
      final tmpDir = E2ETestHelpers.ensureTestTempDir();
      final launched = <(String, List<String>)>[];

      await UpdateService.installWindowsInPlace(
        r'C:\Temp\MultiPad-Windows-Setup.exe',
        processPid: 99999,
        exitOnComplete: false,
        tempDirProvider: () async => tmpDir,
        detachedStarter: (exe, args) async => launched.add((exe, args)),
      );
      expect(launched.length, 1);
      expect(launched.first.$1, 'powershell');

      await UpdateService.installMacOsInPlace(
        '/tmp/MultiPad-macOS.dmg',
        processPid: 99999,
        exitOnComplete: false,
        tempDirProvider: () async => tmpDir,
        detachedStarter: (exe, args) async => launched.add((exe, args)),
      );
      expect(launched.length, 2);
      final shContent = File(launched[1].$2.first).readAsStringSync();
      expect(
        shContent,
        contains('mktemp -d'),
        reason: 'macOS DMG mount directory must use randomized mktemp -d rather than predictable /tmp PID path.',
      );
    });

    testWidgets('R3.4.3 UpdateDialog renders safely at 360x640 and 800x600 and routes Unknown Sources settings', (tester) async {
      final info = UpdateInfo(
        hasUpdate: true,
        currentVersion: 'v1.4.1',
        latestVersion: 'v1.5.0',
        releaseNotes: '• R2 Quick Tile\n• R3 Storeless Firefox\n• R4 Attachments Sync',
        htmlUrl: 'https://github.com/Wyclaew/multipad/releases/tag/v1.5.0',
        assets: [
          ReleaseAsset(
            name: 'MultiPad-Android.apk',
            downloadUrl: 'https://example.invalid/MultiPad-Android.apk',
            size: 18 * 1024 * 1024,
            expectedSha256: '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef',
          ),
        ],
      );

      await E2ETestHelpers.pumpLocalizedApp(
        tester,
        Scaffold(body: UpdateDialog(info: info)),
        locale: const Locale('en'),
        surfaceSize: const Size(360, 640),
      );
      await tester.pump();

      expect(tester.takeException(), isNull);
      expect(find.text('Update Available'), findsOneWidget);
      expect(find.text('SHA-256 Check Ready'), findsOneWidget);
      expect(find.text('SHA-256 Verified'), findsNothing);

      await tester.pumpWidget(const SizedBox());

      // Target R3 contract: PERMISSION_REQUIRED banner Open Settings must invoke openUnknownAppSourcesSettings
      final updateDialogSrc = File('lib/widgets/update_dialog.dart').readAsStringSync();
      expect(
        updateDialogSrc.contains('openUnknownAppSourcesSettings'),
        isTrue,
        reason: 'UpdateDialog PERMISSION_REQUIRED banner must open Unknown App Sources settings, not Autofill settings.',
      );
    });
  });

  // ===========================================================================
  // R3.5: Localized Animated SplashScreen & AuthScreen Brand (Features 15, 17)
  // ===========================================================================
  group('Tier 1 R3: SplashScreen Localization & Brand Consistency', () {
    testWidgets('R3.5.1 SplashScreen displays Turkish copy under Locale(tr) and skips on tap', (tester) async {
      await E2ETestHelpers.pumpLocalizedApp(
        tester,
        const SplashScreen(
          nextScreen: Scaffold(body: Text('HomeReached')),
          minDuration: Duration(milliseconds: 3000),
        ),
        locale: const Locale('tr'),
      );
      await tester.pump();

      expect(find.text('Sıfır-Bilgi Dijital Kasa & Kimlik Yöneticisi'), findsOneWidget);
      expect(find.text('Kriptografik Bellek Başlatılıyor...'), findsOneWidget);

      await tester.tap(find.byType(GestureDetector).first);
      await tester.pumpAndSettle();
      expect(find.text('HomeReached'), findsOneWidget);

      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('R3.5.2 SplashScreen displays English localized tagline & status under Locale(en)', (tester) async {
      await E2ETestHelpers.pumpLocalizedApp(
        tester,
        const SplashScreen(
          nextScreen: Scaffold(body: Text('HomeReached')),
          minDuration: Duration(milliseconds: 3000),
        ),
        locale: const Locale('en'),
      );
      await tester.pump();

      expect(
        find.text('Sıfır-Bilgi Dijital Kasa & Kimlik Yöneticisi'),
        findsNothing,
        reason: 'SplashScreen under Locale(en) must display localized English tagline, not hardcoded Turkish.',
      );
      expect(
        find.text('Kriptografik Bellek Başlatılıyor...'),
        findsNothing,
        reason: 'SplashScreen under Locale(en) must display localized English status text.',
      );

      await tester.tap(find.byType(GestureDetector).first);
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('R3.5.3 AuthScreen renders multipad_logo.png brand asset instead of generic shield icon', (tester) async {
      final auth = AuthProvider();
      await auth.checkInitialState();

      await E2ETestHelpers.pumpLocalizedApp(
        tester,
        const AuthScreen(),
        locale: const Locale('en'),
        auth: auth,
      );
      await tester.pump();

      expect(
        find.byWidgetPredicate(
          (w) => w is Image && w.image is AssetImage && (w.image as AssetImage).assetName == 'assets/images/multipad_logo.png',
        ),
        findsOneWidget,
        reason: 'AuthScreen must render assets/images/multipad_logo.png brand logo.',
      );

      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('R3.5.4 SplashScreen reduced-motion renders cleanly at 360x640 in TR and EN without overflow', (tester) async {
      SplashScreen.debugDisableAnimations = true;
      await E2ETestHelpers.pumpLocalizedApp(
        tester,
        const SplashScreen(
          nextScreen: Scaffold(body: Text('Next')),
          minDuration: Duration(milliseconds: 100),
        ),
        locale: const Locale('en'),
        surfaceSize: const Size(360, 640),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.text('Next'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());

      SplashScreen.debugDisableAnimations = false;
      for (final locale in [const Locale('tr'), const Locale('en')]) {
        await E2ETestHelpers.pumpLocalizedApp(
          tester,
          const SplashScreen(
            nextScreen: Scaffold(body: Text('Next')),
            minDuration: Duration(milliseconds: 3000),
          ),
          locale: locale,
          surfaceSize: const Size(360, 640),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(find.text('MultiPad'), findsOneWidget);
        await tester.pumpWidget(const SizedBox());
      }
    });
  });
}
