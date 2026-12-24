import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:multipad/constants.dart';
import 'package:multipad/models/vault_item.dart';
import 'package:multipad/services/browser_bridge_service.dart';
import 'package:multipad/services/extension_installer_service.dart';
import 'package:path/path.dart' as p;

class _FakeSecureStorage extends FlutterSecureStorage {
  final Map<String, String> store;
  bool shouldThrow;

  _FakeSecureStorage({
    Map<String, String>? initial,
    this.shouldThrow = false,
  }) : store = initial ?? <String, String>{};

  @override
  Future<String?> read({
    required String key,
    IOSOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    MacOsOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    if (shouldThrow) throw const FileSystemException('SecureStorage unavailable');
    return store[key];
  }

  @override
  Future<void> write({
    required String key,
    required String? value,
    IOSOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    MacOsOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    if (shouldThrow) throw const FileSystemException('SecureStorage unavailable');
    if (value == null) {
      store.remove(key);
    } else {
      store[key] = value;
    }
  }
}

Map<String, Uint8List> _readZipArchive(File archiveFile) {
  final bytes = archiveFile.readAsBytesSync();
  final data = ByteData.sublistView(bytes);

  int eocdOffset = -1;
  final minOffset = bytes.length - 65558 < 0 ? 0 : bytes.length - 65558;
  for (int i = bytes.length - 22; i >= minOffset; i--) {
    if (data.getUint32(i, Endian.little) == 0x06054b50) {
      eocdOffset = i;
      break;
    }
  }
  expect(eocdOffset, isNot(-1), reason: 'Valid ZIP EOCD required in ${archiveFile.path}');

  final totalEntries = data.getUint16(eocdOffset + 10, Endian.little);
  int cdOffset = data.getUint32(eocdOffset + 16, Endian.little);
  final out = <String, Uint8List>{};

  for (int i = 0; i < totalEntries; i++) {
    expect(data.getUint32(cdOffset, Endian.little), 0x02014b50);
    final method = data.getUint16(cdOffset + 10, Endian.little);
    final compSize = data.getUint32(cdOffset + 20, Endian.little);
    final uncompSize = data.getUint32(cdOffset + 24, Endian.little);
    final nameLen = data.getUint16(cdOffset + 28, Endian.little);
    final extraLen = data.getUint16(cdOffset + 30, Endian.little);
    final commentLen = data.getUint16(cdOffset + 32, Endian.little);
    final localOffset = data.getUint32(cdOffset + 42, Endian.little);

    final name = utf8.decode(bytes.sublist(cdOffset + 46, cdOffset + 46 + nameLen));
    expect(data.getUint32(localOffset, Endian.little), 0x04034b50);
    final lNameLen = data.getUint16(localOffset + 26, Endian.little);
    final lExtraLen = data.getUint16(localOffset + 28, Endian.little);
    final dataStart = localOffset + 30 + lNameLen + lExtraLen;
    final compSlice = bytes.sublist(dataStart, dataStart + compSize);

    late final Uint8List entryBytes;
    if (method == 0) {
      entryBytes = Uint8List.fromList(compSlice);
    } else if (method == 8) {
      entryBytes = Uint8List.fromList(ZLibDecoder(raw: true).convert(compSlice));
    } else {
      fail('Unsupported ZIP method $method for $name');
    }
    expect(entryBytes.length, uncompSize);
    out[name] = entryBytes;

    cdOffset += 46 + nameLen + extraLen + commentLen;
  }

  return out;
}

String _decodePowerShellEncodedCommand(String base64Cmd) {
  final raw = base64Decode(base64Cmd);
  final units = <int>[];
  for (int i = 0; i + 1 < raw.length; i += 2) {
    units.add(raw[i] | (raw[i + 1] << 8));
  }
  return String.fromCharCodes(units);
}

void main() {
  late Directory scratchRoot;

  setUp(() {
    ExtensionInstallerService.resetCachedExtractedDirForTest();
    scratchRoot = Directory(
      p.join(
        Directory.current.path,
        '.dart_tool',
        'm2_test_tmp_${DateTime.now().microsecondsSinceEpoch}',
      ),
    );
    scratchRoot.createSync(recursive: true);
  });

  tearDown(() {
    ExtensionInstallerService.resetCachedExtractedDirForTest();
    if (scratchRoot.existsSync()) {
      scratchRoot.deleteSync(recursive: true);
    }
  });

  group('M2 BrowserBridgeService Persistence & Loopback Install Endpoints', () {
    test('currentVersion syncs with AppConstants.appVersion', () {
      expect(BrowserBridgeService.currentVersion, AppConstants.appVersion);
    });

    test('persists pairing token across restarts and rotation updates storage + disarms auto-pair', () async {
      final storage = _FakeSecureStorage();
      final bridge1 = BrowserBridgeService(
        isUnlocked: () => true,
        getItems: () => const <VaultItem>[],
        secureStorage: storage,
      );

      await bridge1.start(port: 0);
      final firstToken = bridge1.pairingToken;
      expect(
        storage.store[BrowserBridgeService.pairingTokenStorageKey],
        firstToken,
      );
      await bridge1.stop();

      final bridge2 = BrowserBridgeService(
        isUnlocked: () => true,
        getItems: () => const <VaultItem>[],
        secureStorage: storage,
      );
      await bridge2.start(port: 0);
      expect(bridge2.pairingToken, firstToken);

      bridge2.armAutoPairing();
      expect(bridge2.isAutoPairArmed, isTrue);

      final rotatedToken = bridge2.rotatePairingToken();
      expect(rotatedToken, isNot(firstToken));
      expect(bridge2.isAutoPairArmed, isFalse);

      await bridge2.flushTokenPersistenceForTest();
      expect(
        storage.store[BrowserBridgeService.pairingTokenStorageKey],
        rotatedToken,
      );

      await bridge2.stop();
    });

    test('falls back safely to in-memory token when FlutterSecureStorage throws', () async {
      final storage = _FakeSecureStorage(shouldThrow: true);
      final bridge = BrowserBridgeService(
        isUnlocked: () => true,
        getItems: () => const <VaultItem>[],
        secureStorage: storage,
      );

      await bridge.start(port: 0);
      expect(bridge.isRunning, isTrue);
      expect(bridge.pairingToken, isNotEmpty);

      final res = await http.post(
        Uri.parse('${bridge.baseUrl}/api/v1/query'),
        headers: {
          'Authorization': 'Bearer ${bridge.pairingToken}',
          'Content-Type': 'application/json',
        },
        body: jsonEncode({'url': 'https://example.com'}),
      );
      expect(res.statusCode, HttpStatus.ok);
      await bridge.stop();
    });

    test('serves /extension/install and /extension/multipad-firefox.xpi with strict security headers and no secrets', () async {
      final bridge = BrowserBridgeService(
        isUnlocked: () => true,
        getItems: () => const <VaultItem>[],
        initialToken: 'super-secret-pairing-token',
        initialPairingCode: '998877',
      );
      await bridge.start(port: 0);

      final installRes = await http.get(
        Uri.parse('${bridge.baseUrl}/api/v1/extension/install'),
      );
      expect(installRes.statusCode, HttpStatus.ok);
      expect(installRes.headers['cache-control'], 'no-store');
      expect(installRes.headers['x-content-type-options'], 'nosniff');
      expect(
        installRes.headers['content-security-policy'],
        "default-src 'none'; style-src 'unsafe-inline'",
      );
      expect(installRes.body, contains('multipad-firefox.xpi'));
      expect(installRes.body, isNot(contains('super-secret-pairing-token')));
      expect(installRes.body, isNot(contains('998877')));

      final xpiRes = await http.get(
        Uri.parse('${bridge.baseUrl}/api/v1/extension/multipad-firefox.xpi'),
      );
      expect(xpiRes.statusCode, HttpStatus.ok);
      expect(xpiRes.headers['content-type'], contains('application/x-xpinstall'));
      expect(xpiRes.headers['x-content-type-options'], 'nosniff');
      expect(xpiRes.headers['cache-control'], 'no-store');

      final diskXpi = File(p.join(Directory.current.path, 'extension', 'multipad-firefox.xpi'));
      expect(xpiRes.bodyBytes, diskXpi.readAsBytesSync());

      await bridge.stop();
    });

    test('returns 404 when _xpiPathProvider returns missing path', () async {
      final bridge = BrowserBridgeService(
        isUnlocked: () => true,
        getItems: () => const <VaultItem>[],
        initialToken: 'tok',
        xpiPathProvider: () => p.join(scratchRoot.path, 'missing.xpi'),
      );
      await bridge.start(port: 0);

      final res = await http.get(
        Uri.parse('${bridge.baseUrl}/api/v1/extension/multipad-firefox.xpi'),
      );
      expect(res.statusCode, HttpStatus.notFound);
      await bridge.stop();
    });

    test('POST /api/v1/pair/auto enforces extension Origin and single-use armed window', () async {
      final bridge = BrowserBridgeService(
        isUnlocked: () => false,
        getItems: () => const <VaultItem>[],
        initialToken: 'pair-auto-token',
      );
      await bridge.start(port: 0);

      // Unarmed -> 401 with valid extension Origin
      final unarmedRes = await http.post(
        Uri.parse('${bridge.baseUrl}/api/v1/pair/auto'),
        headers: {'Origin': 'moz-extension://abcdef'},
      );
      expect(unarmedRes.statusCode, HttpStatus.unauthorized);

      bridge.armAutoPairing();

      // Web origin -> 403 without consuming window
      final webOriginRes = await http.post(
        Uri.parse('${bridge.baseUrl}/api/v1/pair/auto'),
        headers: {'Origin': 'https://evil.example'},
      );
      expect(webOriginRes.statusCode, HttpStatus.forbidden);
      expect(bridge.isAutoPairArmed, isTrue);

      // Empty origin -> 403
      final noOriginRes = await http.post(
        Uri.parse('${bridge.baseUrl}/api/v1/pair/auto'),
      );
      expect(noOriginRes.statusCode, HttpStatus.forbidden);

      // Valid moz-extension origin -> 200 and consumes single-use window
      final okRes = await http.post(
        Uri.parse('${bridge.baseUrl}/api/v1/pair/auto'),
        headers: {'Origin': 'moz-extension://abcdef'},
      );
      expect(okRes.statusCode, HttpStatus.ok);
      expect(jsonDecode(okRes.body)['token'], 'pair-auto-token');
      expect(bridge.isAutoPairArmed, isFalse);
      expect(bridge.pairedExtensionCount, 1);

      // Replay fails with 401
      final replayRes = await http.post(
        Uri.parse('${bridge.baseUrl}/api/v1/pair/auto'),
        headers: {'Origin': 'moz-extension://abcdef'},
      );
      expect(replayRes.statusCode, HttpStatus.unauthorized);

      // Host header DNS-rebinding rejection still enforced
      final client = HttpClient();
      try {
        final req = await client.get('127.0.0.1', bridge.port, '/api/v1/status');
        req.headers.set('Host', 'evil.example:${bridge.port}');
        final badHostRes = await req.close();
        expect(badHostRes.statusCode, HttpStatus.forbidden);
      } finally {
        client.close();
      }

      await bridge.stop();
    });
  });

  group('M2 ExtensionInstallerService Paths, Detection, Policy & Elevation', () {
    test('getExtensionDirectoryPath resolves packaged tiers in priority order', () {
      // 1) $exeDir/extension
      final exeDir = Directory(p.join(scratchRoot.path, 'app', 'bin'))
        ..createSync(recursive: true);
      final exeExt = Directory(p.join(exeDir.path, 'extension'))
        ..createSync(recursive: true);
      File(p.join(exeExt.path, 'manifest.json')).writeAsStringSync('{}');

      final fakeExe = p.join(exeDir.path, 'multipad');
      expect(
        ExtensionInstallerService.getExtensionDirectoryPath(
          executablePathOverride: fakeExe,
          currentDirOverride: scratchRoot.path,
          fallbackToCwd: false,
        ),
        exeExt.path,
      );

      // 2) macOS ../Resources/extension when $exeDir/extension removed
      exeExt.deleteSync(recursive: true);
      final macExeDir = Directory(p.join(scratchRoot.path, 'MultiPad.app', 'Contents', 'MacOS'))
        ..createSync(recursive: true);
      final macResExt = Directory(p.join(scratchRoot.path, 'MultiPad.app', 'Contents', 'Resources', 'extension'))
        ..createSync(recursive: true);
      File(p.join(macResExt.path, 'multipad-firefox.xpi')).writeAsStringSync('xpi');

      expect(
        ExtensionInstallerService.getExtensionDirectoryPath(
          executablePathOverride: p.join(macExeDir.path, 'MultiPad'),
          currentDirOverride: scratchRoot.path,
          fallbackToCwd: false,
        ),
        macResExt.path,
      );

      // 3) Tier 2: $exeDir/data/flutter_assets/extension (Windows/Linux bundle)
      macResExt.deleteSync(recursive: true);
      final flutterAssetsExt = Directory(
        p.join(exeDir.path, 'data', 'flutter_assets', 'extension'),
      )..createSync(recursive: true);
      File(p.join(flutterAssetsExt.path, 'manifest.json')).writeAsStringSync('{}');

      expect(
        ExtensionInstallerService.getExtensionDirectoryPath(
          executablePathOverride: fakeExe,
          currentDirOverride: scratchRoot.path,
          fallbackToCwd: false,
        ),
        flutterAssetsExt.path,
      );

      // 4) Tier 4: macOS ../Frameworks/App.framework/Resources/flutter_assets/extension
      flutterAssetsExt.deleteSync(recursive: true);
      final macFrameworkExt = Directory(
        p.join(
          scratchRoot.path,
          'MultiPad.app',
          'Contents',
          'Frameworks',
          'App.framework',
          'Resources',
          'flutter_assets',
          'extension',
        ),
      )..createSync(recursive: true);
      File(p.join(macFrameworkExt.path, 'manifest.json')).writeAsStringSync('{}');

      expect(
        ExtensionInstallerService.getExtensionDirectoryPath(
          executablePathOverride: p.join(macExeDir.path, 'MultiPad'),
          currentDirOverride: scratchRoot.path,
          fallbackToCwd: false,
        ),
        macFrameworkExt.path,
      );

      // 5) Tier 5: ApplicationSupportDirectory/extension fallback
      final appSupportDir = Directory(p.join(scratchRoot.path, 'app_support_cache'))
        ..createSync(recursive: true);
      final appSupportExt = Directory(p.join(appSupportDir.path, 'extension'))
        ..createSync(recursive: true);
      File(p.join(appSupportExt.path, 'multipad-firefox.xpi')).writeAsStringSync('xpi');

      expect(
        ExtensionInstallerService.getExtensionDirectoryPath(
          executablePathOverride: p.join(scratchRoot.path, 'missing_bin', 'multipad'),
          currentDirOverride: scratchRoot.path,
          appSupportDirOverride: appSupportDir.path,
          fallbackToCwd: false,
        ),
        appSupportExt.path,
      );
    });

    test('ensureExtensionExtracted writes bundled extension assets to disk', () async {
      final extractDir = p.join(scratchRoot.path, 'extracted_ext');
      final fakeExe = p.join(scratchRoot.path, 'none', 'multipad');
      final resultDir = await ExtensionInstallerService.ensureExtensionExtracted(
        targetDirectoryOverride: extractDir,
        executablePathOverride: fakeExe,
        currentDirOverride: scratchRoot.path,
        assetLoader: (assetKey) async {
          final bytes = utf8.encode('asset:$assetKey');
          return ByteData.sublistView(Uint8List.fromList(bytes));
        },
      );

      expect(resultDir, extractDir);
      expect(File(p.join(extractDir, 'manifest.json')).existsSync(), isTrue);
      expect(File(p.join(extractDir, 'multipad-firefox.xpi')).existsSync(), isTrue);
      expect(File(p.join(extractDir, 'icons', 'icon-128.png')).existsSync(), isTrue);
    });

    test('detectFirefoxInstallations detects macOS, Windows, and Linux editions accurately', () async {
      final macExisting = <String>{
        '/Applications/Firefox.app',
        '/Applications/Firefox Developer Edition.app',
        '/Users/tester/Applications/Firefox Nightly.app',
      };
      final macFound = await ExtensionInstallerService.detectFirefoxInstallations(
        homeOverride: '/Users/tester',
        isMacOSOverride: true,
        isWindowsOverride: false,
        isLinuxOverride: false,
        existsSyncOverride: macExisting.contains,
        readStringSyncOverride: (path) {
          if (path == '/Applications/Firefox.app/Contents/Resources/application.ini') {
            return '[App]\nVersion=128.5.0esr\n';
          }
          return null;
        },
      );
      expect(macFound.length, 3);
      expect(macFound.any((i) => i.edition == FirefoxEdition.esr && i.supportsUnsignedPolicy), isTrue);
      expect(
        macFound.any(
          (i) =>
              i.edition == FirefoxEdition.developerEdition &&
              i.policyFilePath ==
                  '/Applications/Firefox Developer Edition.app/Contents/Resources/distribution/policies.json',
        ),
        isTrue,
      );
      expect(macFound.any((i) => i.edition == FirefoxEdition.nightly), isTrue);

      final winExisting = <String>{
        r'C:\Program Files\Mozilla Firefox\firefox.exe',
        r'C:\Users\tester\AppData\Local\Firefox Developer Edition\firefox.exe',
      };
      final winFound = await ExtensionInstallerService.detectFirefoxInstallations(
        isMacOSOverride: false,
        isWindowsOverride: true,
        isLinuxOverride: false,
        envOverride: {
          'ProgramFiles': r'C:\Program Files',
          'LocalAppData': r'C:\Users\tester\AppData\Local',
        },
        existsSyncOverride: winExisting.contains,
        readStringSyncOverride: (_) => '[App]\nVersion=132.0\n',
      );
      expect(winFound.length, 2);
      expect(
        winFound.firstWhere((i) => i.edition == FirefoxEdition.release).supportsUnsignedPolicy,
        isFalse,
      );
      expect(
        winFound.firstWhere((i) => i.edition == FirefoxEdition.developerEdition).supportsUnsignedPolicy,
        isTrue,
      );
    });

    test('buildMergedPolicyJson merges existing keys and formats POSIX & Windows forward/backslash Uri.file', () {
      const existing = '''
      {
        "policies": {
          "DisableTelemetry": true,
          "ExtensionSettings": {
            "other@ext": { "installation_mode": "blocked" }
          },
          "Preferences": {
            "browser.search.suggest.enabled": { "Value": false, "Status": "locked" }
          }
        }
      }
      ''';

      final posixMerged = jsonDecode(
        ExtensionInstallerService.buildMergedPolicyJson(
          xpiPath: '/Users/my user/MultiPad/extension/multipad-firefox.xpi',
          existingJson: existing,
          disableSignatureCheckForUnlisted: true,
        ),
      ) as Map<String, dynamic>;

      final policies = posixMerged['policies'] as Map<String, dynamic>;
      expect(policies['DisableTelemetry'], isTrue);
      expect(policies['ExtensionSettings']['other@ext']['installation_mode'], 'blocked');
      expect(
        policies['ExtensionSettings'][ExtensionInstallerService.extensionId]['install_url'],
        'file:///Users/my%20user/MultiPad/extension/multipad-firefox.xpi',
      );
      // S9 hardening: never globally disable Firefox extension signature checks
      expect(
        (policies['Preferences'] as Map?)?.containsKey('xpinstall.signatures.required') ?? false,
        isFalse,
      );

      final winFwdMerged = jsonDecode(
        ExtensionInstallerService.buildMergedPolicyJson(
          xpiPath: 'C:/Program Files/MultiPad/extension/multipad-firefox.xpi',
          disableSignatureCheckForUnlisted: false,
        ),
      ) as Map<String, dynamic>;
      expect(
        winFwdMerged['policies']['ExtensionSettings'][ExtensionInstallerService.extensionId]['install_url'],
        'file:///C:/Program%20Files/MultiPad/extension/multipad-firefox.xpi',
      );
      expect(winFwdMerged['policies'].containsKey('Preferences'), isFalse);
    });

    test('installFirefoxPolicy handles direct write and Windows UTF-16LE EncodedCommand UAC fallback', () async {
      final xpiFile = File(p.join(scratchRoot.path, 'multipad-firefox.xpi'))
        ..writeAsStringSync('xpi-bytes');
      final policyTarget = p.join(scratchRoot.path, 'fx', 'distribution', 'policies.json');

      final directOk = await ExtensionInstallerService.installFirefoxPolicy(
        xpiPathOverride: xpiFile.path,
        installationsOverride: [
          FirefoxInstallation(
            edition: FirefoxEdition.developerEdition,
            displayName: 'Firefox Developer Edition',
            installDir: p.join(scratchRoot.path, 'fx'),
            executablePath: 'firefox',
            policyFilePath: policyTarget,
            supportsUnsignedPolicy: true,
          ),
        ],
        isMacOSOverride: true,
        isWindowsOverride: false,
        isLinuxOverride: false,
      );
      expect(directOk, isTrue);
      expect(File(policyTarget).existsSync(), isTrue);

      // Simulate permission denied -> Windows UAC fallback with EncodedCommand + PassThru
      String? capturedExe;
      List<String>? capturedArgs;
      final winTarget = r'C:\Program Files\Firefox Developer Edition\distribution\policies.json';

      final uacOk = await ExtensionInstallerService.installFirefoxPolicy(
        xpiPathOverride: xpiFile.path,
        installationsOverride: [
          FirefoxInstallation(
            edition: FirefoxEdition.developerEdition,
            displayName: 'Firefox Developer Edition',
            installDir: r'C:\Program Files\Firefox Developer Edition',
            executablePath: r'C:\Program Files\Firefox Developer Edition\firefox.exe',
            policyFilePath: winTarget,
            supportsUnsignedPolicy: true,
          ),
        ],
        isMacOSOverride: false,
        isWindowsOverride: true,
        isLinuxOverride: false,
        writeStringSyncOverride: (_, __) {
          throw const FileSystemException('Access denied');
        },
        processRunner: (exe, args) async {
          capturedExe = exe;
          capturedArgs = args;
          return ProcessResult(0, 0, '', '');
        },
      );

      expect(uacOk, isTrue);
      expect(capturedExe, 'powershell');
      expect(capturedArgs, isNotNull);
      final cmdArg = capturedArgs!.last;
      expect(cmdArg, contains('-EncodedCommand'));
      expect(cmdArg, contains('-PassThru'));
      expect(cmdArg, contains(r'$p.ExitCode'));

      final match = RegExp(r"'-EncodedCommand','([^']+)'").firstMatch(cmdArg);
      expect(match, isNotNull);
      final decodedScript = _decodePowerShellEncodedCommand(match!.group(1)!);
      expect(decodedScript, contains('New-Item -ItemType Directory'));
      expect(decodedScript, contains('Firefox Developer Edition'));

      // macOS osascript elevation fallback
      String? macExe;
      List<String>? macArgs;
      final macOk = await ExtensionInstallerService.installFirefoxPolicy(
        xpiPathOverride: xpiFile.path,
        installationsOverride: const [
          FirefoxInstallation(
            edition: FirefoxEdition.developerEdition,
            displayName: 'Firefox Developer Edition',
            installDir: '/Applications/Firefox Developer Edition.app',
            executablePath: '/Applications/Firefox Developer Edition.app/Contents/MacOS/firefox',
            policyFilePath:
                '/Applications/Firefox Developer Edition.app/Contents/Resources/distribution/policies.json',
            supportsUnsignedPolicy: true,
          ),
        ],
        isMacOSOverride: true,
        isWindowsOverride: false,
        isLinuxOverride: false,
        writeStringSyncOverride: (_, __) {
          throw const FileSystemException('Operation not permitted');
        },
        processRunner: (exe, args) async {
          macExe = exe;
          macArgs = args;
          return ProcessResult(0, 0, '', '');
        },
      );
      expect(macOk, isTrue);
      expect(macExe, 'osascript');
      expect(macArgs, isNotNull);
      expect(macArgs!.last, contains('with administrator privileges'));
      expect(macArgs!.last, contains('policies.json'));

      // Linux pkexec elevation fallback
      String? linuxExe;
      List<String>? linuxArgs;
      final linuxOk = await ExtensionInstallerService.installFirefoxPolicy(
        xpiPathOverride: xpiFile.path,
        installationsOverride: const [
          FirefoxInstallation(
            edition: FirefoxEdition.esr,
            displayName: 'Firefox ESR',
            installDir: '/usr/lib/firefox-esr',
            executablePath: '/usr/lib/firefox-esr/firefox-esr',
            policyFilePath: '/usr/lib/firefox-esr/distribution/policies.json',
            supportsUnsignedPolicy: true,
          ),
        ],
        isMacOSOverride: false,
        isWindowsOverride: false,
        isLinuxOverride: true,
        writeStringSyncOverride: (_, __) {
          throw const FileSystemException('Permission denied');
        },
        processRunner: (exe, args) async {
          linuxExe = exe;
          linuxArgs = args;
          return ProcessResult(0, 0, '', '');
        },
      );
      expect(linuxOk, isTrue);
      expect(linuxExe, 'pkexec');
      expect(linuxArgs, isNotNull);
      expect(linuxArgs!.take(2).toList(), ['sh', '-c']);
      expect(linuxArgs!.last, contains('policies.json'));
    });

    test('installForFirefox orchestrates policy-capable Dev edition vs Release about:debugging fallback', () async {
      final bridge = BrowserBridgeService(
        isUnlocked: () => true,
        getItems: () => const <VaultItem>[],
        initialToken: 'tok-install',
      );
      await bridge.start(port: 0);

      String? launchedUrl;
      FirefoxInstallation? launchedTarget;

      const devInst = FirefoxInstallation(
        edition: FirefoxEdition.developerEdition,
        displayName: 'Firefox Developer Edition',
        installDir: '/Applications/Firefox Developer Edition.app',
        executablePath: '/Applications/Firefox Developer Edition.app/Contents/MacOS/firefox',
        policyFilePath: '/Applications/Firefox Developer Edition.app/Contents/Resources/distribution/policies.json',
        supportsUnsignedPolicy: true,
      );

      final devRes = await ExtensionInstallerService.installForFirefox(
        bridge: bridge,
        extractorOverride: () async => p.join(Directory.current.path, 'extension'),
        detectOverride: () async => const [devInst],
        policyInstallerOverride: (targets, _) async => targets.length == 1,
        launcherOverride: (url, target) async {
          launchedUrl = url;
          launchedTarget = target;
          return true;
        },
      );

      expect(devRes.success, isTrue);
      expect(devRes.autoPairArmed, isTrue);
      expect(devRes.policyInstalled, isTrue);
      expect(devRes.launched, isTrue);
      expect(devRes.edition, FirefoxEdition.developerEdition);
      expect(launchedUrl, '${bridge.baseUrl}/api/v1/extension/install');
      expect(launchedTarget?.edition, FirefoxEdition.developerEdition);

      // Now test Standard Release fallback
      const relInst = FirefoxInstallation(
        edition: FirefoxEdition.release,
        displayName: 'Firefox',
        installDir: '/Applications/Firefox.app',
        executablePath: '/Applications/Firefox.app/Contents/MacOS/firefox',
        policyFilePath: '/Applications/Firefox.app/Contents/Resources/distribution/policies.json',
        supportsUnsignedPolicy: false,
      );

      final relRes = await ExtensionInstallerService.installForFirefox(
        bridge: bridge,
        extractorOverride: () async => p.join(Directory.current.path, 'extension'),
        detectOverride: () async => const [relInst],
        clipboardCopierOverride: () async => true,
        launcherOverride: (url, target) async {
          launchedUrl = url;
          launchedTarget = target;
          return true;
        },
      );

      expect(relRes.success, isTrue);
      expect(relRes.policyInstalled, isFalse);
      expect(relRes.clipboardCopied, isTrue);
      expect(relRes.launched, isTrue);
      expect(relRes.edition, FirefoxEdition.release);
      expect(launchedUrl, 'about:debugging#/runtime/this-firefox');
      expect(launchedTarget?.edition, FirefoxEdition.release);

      await bridge.stop();
    });
  });

  group('M2 Packaged .xpi and .zip Archive Verification', () {
    const expectedFiles = <String>[
      'manifest.json',
      'background.js',
      'content.js',
      'popup.html',
      'popup.css',
      'popup.js',
      'icons/icon-16.png',
      'icons/icon-48.png',
      'icons/icon-128.png',
    ];

    for (final archiveName in const ['multipad-firefox.xpi', 'multipad-extension.zip']) {
      test('$archiveName contains exact runtime allowlist matching disk bytes with zero test/ files', () {
        final extDir = p.join(Directory.current.path, 'extension');
        final archiveFile = File(p.join(extDir, archiveName));
        expect(archiveFile.existsSync(), isTrue);

        final entries = _readZipArchive(archiveFile);
        final names = entries.keys.toList()..sort();
        final expectedSorted = List<String>.from(expectedFiles)..sort();

        expect(names, expectedSorted);
        expect(names.any((n) => n.startsWith('test/') || n.endsWith('.DS_Store')), isFalse);

        for (final rel in expectedFiles) {
          final diskBytes = File(p.join(extDir, rel)).readAsBytesSync();
          expect(
            entries[rel],
            diskBytes,
            reason: '$archiveName:$rel must match disk file bytes',
          );
        }
      });
    }
  });
}
