import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:multipad/services/browser_bridge_service.dart';

enum FirefoxEdition {
  release,
  developerEdition,
  nightly,
  esr,
}

class FirefoxInstallation {
  final FirefoxEdition edition;
  final String displayName;
  final String installDir;
  final String executablePath;
  final String policyFilePath;
  final bool supportsUnsignedPolicy;

  const FirefoxInstallation({
    required this.edition,
    required this.displayName,
    required this.installDir,
    required this.executablePath,
    required this.policyFilePath,
    required this.supportsUnsignedPolicy,
  });
}

class ExtensionInstallResult {
  final bool success;
  final bool autoPairArmed;
  final FirefoxEdition? edition;
  final List<FirefoxInstallation> detectedInstallations;
  final String? manifestPath;
  final String? xpiPath;
  final String? installUrl;
  final bool policyInstalled;
  final bool launched;
  final bool clipboardCopied;
  final String? error;

  const ExtensionInstallResult({
    required this.success,
    required this.autoPairArmed,
    this.edition,
    this.detectedInstallations = const [],
    this.manifestPath,
    this.xpiPath,
    this.installUrl,
    this.policyInstalled = false,
    this.launched = false,
    this.clipboardCopied = false,
    this.error,
  });
}

class ExtensionInstallerService {
  static const String extensionId = 'multipad@multipad.com';

  static String? _cachedExtractedDir;

  static const List<String> _extensionAssets = <String>[
    'manifest.json',
    'background.js',
    'content.js',
    'popup.html',
    'popup.css',
    'popup.js',
    'multipad-firefox.xpi',
    'icons/icon-16.png',
    'icons/icon-48.png',
    'icons/icon-128.png',
  ];

  @visibleForTesting
  static void resetCachedExtractedDirForTest() {
    _cachedExtractedDir = null;
  }

  static bool _hasExtensionMarker(String dirPath) {
    return File(p.join(dirPath, 'manifest.json')).existsSync() ||
        File(p.join(dirPath, 'multipad-firefox.xpi')).existsSync();
  }

  /// Resolves the absolute directory path of the extension folder on disk
  /// in priority order:
  /// 1) `$exeDir/extension`
  /// 2) `$exeDir/data/flutter_assets/extension`
  /// 3) `../Resources/extension` (macOS app bundle)
  /// 4) `../Frameworks/App.framework/Resources/flutter_assets/extension` (macOS Flutter assets)
  /// 5) `ApplicationSupportDirectory/extension` (extracted cache)
  /// 6) `$cwd/extension` (dev mode)
  static String? getExtensionDirectoryPath({
    String? executablePathOverride,
    String? currentDirOverride,
    String? appSupportDirOverride,
    bool fallbackToCwd = true,
  }) {
    if (kIsWeb) return null;

    final currentDir = currentDirOverride ?? Directory.current.path;
    final candidates = <String>[];

    try {
      final exePath = executablePathOverride ?? Platform.resolvedExecutable;
      final exeDir = p.dirname(exePath);
      candidates.addAll(<String>[
        p.join(exeDir, 'extension'),
        p.join(exeDir, 'data', 'flutter_assets', 'extension'),
        p.normalize(p.join(exeDir, '..', 'Resources', 'extension')),
        p.normalize(
          p.join(
            exeDir,
            '..',
            'Frameworks',
            'App.framework',
            'Resources',
            'flutter_assets',
            'extension',
          ),
        ),
      ]);
    } catch (_) {}

    final supportCandidate = appSupportDirOverride ?? _cachedExtractedDir;
    if (supportCandidate != null && supportCandidate.isNotEmpty) {
      candidates.add(supportCandidate);
      final nested = p.join(supportCandidate, 'extension');
      if (nested != supportCandidate) {
        candidates.add(nested);
      }
    }

    final cwdCandidate = p.join(currentDir, 'extension');
    candidates.add(cwdCandidate);

    for (final path in candidates) {
      if (Directory(path).existsSync() && _hasExtensionMarker(path)) {
        return path;
      }
    }

    for (final path in candidates) {
      if (Directory(path).existsSync()) {
        return path;
      }
    }

    return fallbackToCwd ? cwdCandidate : null;
  }

  /// Ensures the WebExtension assets exist on disk, extracting from bundled
  /// Flutter assets into ApplicationSupportDirectory/extension when needed.
  static Future<String?> ensureExtensionExtracted({
    String? targetDirectoryOverride,
    Future<ByteData> Function(String)? assetLoader,
    String? executablePathOverride,
    String? currentDirOverride,
  }) async {
    if (kIsWeb) return null;

    final existing = getExtensionDirectoryPath(
      executablePathOverride: executablePathOverride,
      currentDirOverride: currentDirOverride,
      fallbackToCwd: false,
    );
    if (existing != null && _hasExtensionMarker(existing)) {
      return existing;
    }

    String? targetDir = targetDirectoryOverride;
    if (targetDir == null) {
      try {
        final supportDir = await getApplicationSupportDirectory();
        targetDir = p.join(supportDir.path, 'extension');
      } catch (_) {
        return getExtensionDirectoryPath(
          executablePathOverride: executablePathOverride,
          currentDirOverride: currentDirOverride,
          fallbackToCwd: true,
        );
      }
    }

    final loader = assetLoader ?? rootBundle.load;
    bool wroteMarker = false;

    for (final relPath in _extensionAssets) {
      try {
        final data = await loader('extension/$relPath');
        final outFile = File(p.join(targetDir, relPath));
        await outFile.parent.create(recursive: true);
        await outFile.writeAsBytes(
          data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
          flush: true,
        );
        if (relPath == 'manifest.json' || relPath == 'multipad-firefox.xpi') {
          wroteMarker = true;
        }
      } catch (_) {
        // Ignore individual missing assets (e.g., before M3 bundles extension assets)
      }
    }

    if (wroteMarker) {
      _cachedExtractedDir = targetDir;
      return targetDir;
    }

    return getExtensionDirectoryPath(
      executablePathOverride: executablePathOverride,
      currentDirOverride: currentDirOverride,
      fallbackToCwd: true,
    );
  }

  static String? getManifestPath() {
    final dir = getExtensionDirectoryPath();
    if (dir == null) return null;
    return p.join(dir, 'manifest.json');
  }

  static String? getXpiPath() {
    final dir = getExtensionDirectoryPath();
    if (dir == null) return null;
    return p.join(dir, 'multipad-firefox.xpi');
  }

  /// Detects installed Firefox editions across macOS, Windows, and Linux.
  static Future<List<FirefoxInstallation>> detectFirefoxInstallations({
    String? homeOverride,
    Map<String, String>? envOverride,
    bool Function(String path)? existsSyncOverride,
    String? Function(String path)? readStringSyncOverride,
    bool? isMacOSOverride,
    bool? isWindowsOverride,
    bool? isLinuxOverride,
  }) async {
    if (kIsWeb) return const [];

    final env = envOverride ?? Platform.environment;
    final home = homeOverride ?? env['HOME'] ?? '';
    final existsSync =
        existsSyncOverride ?? (path) => Directory(path).existsSync() || File(path).existsSync();
    final readStringSync = readStringSyncOverride ??
        (path) {
          try {
            final f = File(path);
            return f.existsSync() ? f.readAsStringSync() : null;
          } catch (_) {
            return null;
          }
        };

    final useMacOS = isMacOSOverride ?? Platform.isMacOS;
    final useWindows = isWindowsOverride ?? Platform.isWindows;
    final useLinux = isLinuxOverride ?? Platform.isLinux;

    final results = <FirefoxInstallation>[];

    bool isEsrIni(String? iniContent) {
      if (iniContent == null) return false;
      for (final line in LineSplitter.split(iniContent)) {
        final trimmed = line.trim();
        if (trimmed.toLowerCase().startsWith('version=')) {
          return trimmed.toLowerCase().contains('esr');
        }
      }
      return false;
    }

    if (useMacOS) {
      final appRoots = <String>['/Applications'];
      if (home.isNotEmpty) {
        appRoots.add(p.posix.join(home, 'Applications'));
      }

      for (final root in appRoots) {
        final releaseApp = p.posix.join(root, 'Firefox.app');
        if (existsSync(releaseApp)) {
          final ini = readStringSync(
            p.posix.join(releaseApp, 'Contents', 'Resources', 'application.ini'),
          );
          final esr = isEsrIni(ini);
          results.add(
            FirefoxInstallation(
              edition: esr ? FirefoxEdition.esr : FirefoxEdition.release,
              displayName: esr ? 'Firefox ESR' : 'Firefox',
              installDir: releaseApp,
              executablePath:
                  p.posix.join(releaseApp, 'Contents', 'MacOS', 'firefox'),
              policyFilePath: p.posix.join(
                releaseApp,
                'Contents',
                'Resources',
                'distribution',
                'policies.json',
              ),
              supportsUnsignedPolicy: esr,
            ),
          );
        }

        final devApp = p.posix.join(root, 'Firefox Developer Edition.app');
        if (existsSync(devApp)) {
          results.add(
            FirefoxInstallation(
              edition: FirefoxEdition.developerEdition,
              displayName: 'Firefox Developer Edition',
              installDir: devApp,
              executablePath:
                  p.posix.join(devApp, 'Contents', 'MacOS', 'firefox'),
              policyFilePath: p.posix.join(
                devApp,
                'Contents',
                'Resources',
                'distribution',
                'policies.json',
              ),
              supportsUnsignedPolicy: true,
            ),
          );
        }

        final nightlyApp = p.posix.join(root, 'Firefox Nightly.app');
        if (existsSync(nightlyApp)) {
          results.add(
            FirefoxInstallation(
              edition: FirefoxEdition.nightly,
              displayName: 'Firefox Nightly',
              installDir: nightlyApp,
              executablePath:
                  p.posix.join(nightlyApp, 'Contents', 'MacOS', 'firefox'),
              policyFilePath: p.posix.join(
                nightlyApp,
                'Contents',
                'Resources',
                'distribution',
                'policies.json',
              ),
              supportsUnsignedPolicy: true,
            ),
          );
        }
      }
    } else if (useWindows) {
      final roots = <String>{};
      final pf = env['ProgramFiles'];
      final pf86 = env['ProgramFiles(x86)'];
      final localAppData = env['LocalAppData'] ?? env['LOCALAPPDATA'];
      if (pf != null && pf.isNotEmpty) roots.add(pf);
      if (pf86 != null && pf86.isNotEmpty) roots.add(pf86);
      if (localAppData != null && localAppData.isNotEmpty) roots.add(localAppData);
      if (roots.isEmpty) roots.add(r'C:\Program Files');

      for (final root in roots) {
        final releaseDir = p.windows.join(root, 'Mozilla Firefox');
        final releaseExe = p.windows.join(releaseDir, 'firefox.exe');
        if (existsSync(releaseExe) || existsSync(releaseDir)) {
          final ini = readStringSync(p.windows.join(releaseDir, 'application.ini'));
          final esr = isEsrIni(ini);
          results.add(
            FirefoxInstallation(
              edition: esr ? FirefoxEdition.esr : FirefoxEdition.release,
              displayName: esr ? 'Firefox ESR' : 'Firefox',
              installDir: releaseDir,
              executablePath: releaseExe,
              policyFilePath:
                  p.windows.join(releaseDir, 'distribution', 'policies.json'),
              supportsUnsignedPolicy: esr,
            ),
          );
        }

        final devDir = p.windows.join(root, 'Firefox Developer Edition');
        final devExe = p.windows.join(devDir, 'firefox.exe');
        if (existsSync(devExe) || existsSync(devDir)) {
          results.add(
            FirefoxInstallation(
              edition: FirefoxEdition.developerEdition,
              displayName: 'Firefox Developer Edition',
              installDir: devDir,
              executablePath: devExe,
              policyFilePath:
                  p.windows.join(devDir, 'distribution', 'policies.json'),
              supportsUnsignedPolicy: true,
            ),
          );
        }

        final nightlyDir = p.windows.join(root, 'Firefox Nightly');
        final nightlyExe = p.windows.join(nightlyDir, 'firefox.exe');
        if (existsSync(nightlyExe) || existsSync(nightlyDir)) {
          results.add(
            FirefoxInstallation(
              edition: FirefoxEdition.nightly,
              displayName: 'Firefox Nightly',
              installDir: nightlyDir,
              executablePath: nightlyExe,
              policyFilePath:
                  p.windows.join(nightlyDir, 'distribution', 'policies.json'),
              supportsUnsignedPolicy: true,
            ),
          );
        }
      }
    } else if (useLinux) {
      const linuxDirs = <String>[
        '/usr/lib/firefox',
        '/opt/firefox',
        '/usr/lib/firefox-esr',
      ];
      for (final dir in linuxDirs) {
        if (existsSync(dir)) {
          final ini = readStringSync(p.posix.join(dir, 'application.ini'));
          final esr = dir.endsWith('-esr') || isEsrIni(ini);
          results.add(
            FirefoxInstallation(
              edition: esr ? FirefoxEdition.esr : FirefoxEdition.release,
              displayName: esr ? 'Firefox ESR' : 'Firefox',
              installDir: dir,
              executablePath: esr ? 'firefox-esr' : 'firefox',
              policyFilePath: '/etc/firefox/policies/policies.json',
              supportsUnsignedPolicy: esr,
            ),
          );
        }
      }
    }

    return results;
  }

  /// Pure helper that builds or merges Firefox `policies.json` using valid
  /// `Uri.file(xpiPath)` formatting and preserving existing policy keys.
  static String buildMergedPolicyJson({
    required String xpiPath,
    String? existingJson,
    bool disableSignatureCheckForUnlisted = false,
  }) {
    Map<String, dynamic> root = <String, dynamic>{};
    if (existingJson != null && existingJson.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(existingJson);
        if (decoded is Map<String, dynamic>) {
          root = Map<String, dynamic>.from(decoded);
        } else if (decoded is Map) {
          root = decoded.map((k, v) => MapEntry(k.toString(), v));
        }
      } catch (_) {
        root = <String, dynamic>{};
      }
    }

    final rawPolicies = root['policies'];
    final policies = rawPolicies is Map
        ? rawPolicies.map((k, v) => MapEntry(k.toString(), v))
        : <String, dynamic>{};

    final rawExtSettings = policies['ExtensionSettings'];
    final extSettings = rawExtSettings is Map
        ? rawExtSettings.map((k, v) => MapEntry(k.toString(), v))
        : <String, dynamic>{};

    final isWinPath =
        RegExp(r'^[a-zA-Z]:[/\\]').hasMatch(xpiPath) || xpiPath.contains('\\');
    final fileUri = Uri.file(xpiPath, windows: isWinPath).toString();

    extSettings[extensionId] = <String, dynamic>{
      'installation_mode': 'normal_installed',
      'install_url': fileUri,
    };
    policies['ExtensionSettings'] = extSettings;

    // Security hardening (S9): Never globally disable Firefox's extension signature
    // enforcement (`xpinstall.signatures.required = false`), even if requested via
    // legacy parameter `disableSignatureCheckForUnlisted`.
    if (disableSignatureCheckForUnlisted) {
      debugPrint(
        'ExtensionInstallerService: ignoring deprecated disableSignatureCheckForUnlisted to preserve browser extension signature security.',
      );
    }

    root['policies'] = policies;
    return const JsonEncoder.withIndent('  ').convert(root);
  }

  /// Copies the manifest or XPI path to system clipboard.
  static Future<bool> copyPathToClipboard({bool isFirefox = true}) async {
    final path =
        isFirefox ? (getManifestPath() ?? getXpiPath()) : getExtensionDirectoryPath();
    if (path == null) return false;
    await Clipboard.setData(ClipboardData(text: path));
    return true;
  }

  static String? _resolveWindowsBrowserExecutable(List<String> relativeCandidates) {
    final env = Platform.environment;
    final roots = <String>[
      if ((env['ProgramFiles'] ?? '').isNotEmpty) env['ProgramFiles']!,
      if ((env['ProgramFiles(x86)'] ?? '').isNotEmpty) env['ProgramFiles(x86)']!,
      if ((env['LocalAppData'] ?? env['LOCALAPPDATA'] ?? '').isNotEmpty)
        (env['LocalAppData'] ?? env['LOCALAPPDATA'])!,
    ];
    for (final root in roots) {
      for (final rel in relativeCandidates) {
        final full = p.windows.join(root, rel);
        if (File(full).existsSync()) return full;
      }
    }
    return null;
  }

  /// Launches Firefox directly to about:debugging#/runtime/this-firefox
  static Future<bool> launchFirefoxDebugging() async {
    if (kIsWeb) return false;

    // Copy manifest path to clipboard first for convenience
    await copyPathToClipboard(isFirefox: true);

    const url = 'about:debugging#/runtime/this-firefox';

    if (Platform.isMacOS) {
      try {
        final result = await Process.run('open', ['-a', 'Firefox', url]);
        if (result.exitCode == 0) return true;
      } catch (_) {}
    } else if (Platform.isWindows) {
      try {
        // Launch browser executable directly without cmd.exe shell interpolation.
        final exe = _resolveWindowsBrowserExecutable(const [
          r'Mozilla Firefox\firefox.exe',
          r'Firefox Developer Edition\firefox.exe',
          r'Firefox Nightly\firefox.exe',
        ]);
        if (exe != null) {
          await Process.start(exe, [url], mode: ProcessStartMode.detached);
          return true;
        }
      } catch (_) {}
    } else if (Platform.isLinux) {
      try {
        final result = await Process.run('firefox', [url]);
        if (result.exitCode == 0) return true;
      } catch (_) {}
    }

    try {
      final activePort = BrowserBridgeService.instance?.boundPort;
      final port = (activePort != null && activePort >= 1024 && activePort <= 65535)
          ? activePort
          : BrowserBridgeService.defaultPort;
      final uri = Uri.tryParse('http://127.0.0.1:$port/api/v1/extension/install');
      if (uri == null || uri.scheme != 'http' || uri.host != '127.0.0.1') {
        return false;
      }
      return await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {
      return false;
    }
  }

  /// Launches Chrome / Edge to their extensions page
  static Future<bool> launchChromiumExtensions({bool isEdge = false}) async {
    if (kIsWeb) return false;

    await copyPathToClipboard(isFirefox: false);
    final appName = isEdge
        ? (Platform.isMacOS ? 'Microsoft Edge' : 'msedge')
        : (Platform.isMacOS ? 'Google Chrome' : 'chrome');
    final url = isEdge ? 'edge://extensions' : 'chrome://extensions';

    if (Platform.isMacOS) {
      try {
        final result = await Process.run('open', ['-a', appName, url]);
        if (result.exitCode == 0) return true;
      } catch (_) {}
    } else if (Platform.isWindows) {
      try {
        // Launch browser executable directly without cmd.exe shell interpolation.
        final exe = _resolveWindowsBrowserExecutable(
          isEdge
              ? const [
                  r'Microsoft\Edge\Application\msedge.exe',
                ]
              : const [
                  r'Google\Chrome\Application\chrome.exe',
                  r'BraveSoftware\Brave-Browser\Application\brave.exe',
                ],
        );
        if (exe != null) {
          await Process.start(exe, [url], mode: ProcessStartMode.detached);
          return true;
        }
      } catch (_) {}
    }
    return false;
  }

  static String _escapeShellSingleQuote(String value) {
    return value.replaceAll("'", "'\\''");
  }

  static String _escapeAppleScriptString(String value) {
    return value.replaceAll('\\', '\\\\').replaceAll('"', '\\"');
  }

  static String _escapePowerShellSingleQuote(String value) {
    return value.replaceAll("'", "''");
  }

  static String _encodePowerShellUtf16LeBase64(String script) {
    final codeUnits = script.codeUnits;
    final bytes = Uint8List(codeUnits.length * 2);
    for (var i = 0; i < codeUnits.length; i++) {
      final unit = codeUnits[i];
      bytes[i * 2] = unit & 0xFF;
      bytes[i * 2 + 1] = (unit >> 8) & 0xFF;
    }
    return base64Encode(bytes);
  }

  /// Configures Firefox Enterprise Policy (policies.json) so MultiPad extension
  /// loads permanently on every Firefox restart without requiring store approval.
  static Future<bool> installFirefoxPolicy({
    bool allowElevation = true,
    String? xpiPathOverride,
    List<FirefoxInstallation>? installationsOverride,
    bool Function(String path)? existsSyncOverride,
    String? Function(String path)? readStringSyncOverride,
    void Function(String path, String content)? writeStringSyncOverride,
    Future<ProcessResult> Function(String executable, List<String> arguments)?
        processRunner,
    bool? isMacOSOverride,
    bool? isWindowsOverride,
    bool? isLinuxOverride,
    Map<String, String>? envOverride,
  }) async {
    if (kIsWeb) return false;

    final existsSync =
        existsSyncOverride ?? (path) => File(path).existsSync() || Directory(path).existsSync();
    final readStringSync = readStringSyncOverride ??
        (path) {
          try {
            final f = File(path);
            return f.existsSync() ? f.readAsStringSync() : null;
          } catch (_) {
            return null;
          }
        };
    final useMacOS = isMacOSOverride ?? Platform.isMacOS;
    final useWindows = isWindowsOverride ?? Platform.isWindows;
    final useLinux = isLinuxOverride ?? Platform.isLinux;
    final env = envOverride ?? Platform.environment;

    final xpiPath = xpiPathOverride ?? getXpiPath();
    if (xpiPath == null || !existsSync(xpiPath)) {
      return false;
    }

    final installations = installationsOverride ??
        await detectFirefoxInstallations(
          envOverride: env,
          existsSyncOverride: existsSyncOverride,
          readStringSyncOverride: readStringSyncOverride,
          isMacOSOverride: useMacOS,
          isWindowsOverride: useWindows,
          isLinuxOverride: useLinux,
        );

    final targets = <String, bool>{};
    for (final inst in installations) {
      targets[inst.policyFilePath] =
          (targets[inst.policyFilePath] ?? false) || inst.supportsUnsignedPolicy;
    }

    if (targets.isEmpty) {
      if (useWindows) {
        final programFiles = env['ProgramFiles'] ?? r'C:\Program Files';
        targets[p.windows.join(
          programFiles,
          'Mozilla Firefox',
          'distribution',
          'policies.json',
        )] = false;
      } else if (useLinux) {
        targets['/etc/firefox/policies/policies.json'] = false;
      } else if (useMacOS &&
          existsSync('/Applications/Firefox.app/Contents/MacOS/firefox')) {
        targets['/Applications/Firefox.app/Contents/Resources/distribution/policies.json'] =
            false;
      }
    }

    if (targets.isEmpty) return false;

    final runner = processRunner ?? Process.run;
    bool wroteAny = false;

    for (final entry in targets.entries) {
      final policyPath = entry.key;
      final disableSig = entry.value;
      final existing = existsSync(policyPath) ? readStringSync(policyPath) : null;
      final mergedJson = buildMergedPolicyJson(
        xpiPath: xpiPath,
        existingJson: existing,
        disableSignatureCheckForUnlisted: disableSig,
      );

      try {
        if (writeStringSyncOverride != null) {
          writeStringSyncOverride(policyPath, mergedJson);
        } else {
          final file = File(policyPath);
          if (!file.parent.existsSync()) {
            file.parent.createSync(recursive: true);
          }
          file.writeAsStringSync(mergedJson);
        }
        wroteAny = true;
        continue;
      } on FileSystemException {
        if (!allowElevation) {
          continue;
        }
      } catch (e) {
        debugPrint('installFirefoxPolicy direct write error: $e');
        if (!allowElevation) {
          continue;
        }
      }

      // Elevated fallback when direct write is denied by OS permissions.
      // Inline base64 payload + atomic non-symlink write eliminates user-writable temp-file TOCTOU.
      try {
        final payloadB64 = base64Encode(utf8.encode(mergedJson));

        if (useMacOS) {
          final parentDir = p.posix.dirname(policyPath);
          final qParent = _escapeShellSingleQuote(parentDir);
          final qPolicy = _escapeShellSingleQuote(policyPath);
          final shellCmd =
              "umask 022 && mkdir -p '$qParent' && [ ! -L '$qPolicy' ] && tmp_out=\$(mktemp '$qParent/.policies.tmp.XXXXXX') && printf '%s' '$payloadB64' | base64 -D > \"\$tmp_out\" && chmod 644 \"\$tmp_out\" && mv -f \"\$tmp_out\" '$qPolicy'";
          final result = await runner('osascript', [
            '-e',
            'do shell script "${_escapeAppleScriptString(shellCmd)}" with administrator privileges',
          ]);
          if (result.exitCode == 0 &&
              (processRunner != null || File(policyPath).existsSync())) {
            wroteAny = true;
          }
        } else if (useWindows) {
          final parentDir = p.windows.dirname(policyPath);
          final psParent = _escapePowerShellSingleQuote(parentDir);
          final psPolicy = _escapePowerShellSingleQuote(policyPath);
          final psCmd =
              "New-Item -ItemType Directory -Force -Path '$psParent' | Out-Null; \$bytes = [Convert]::FromBase64String('$payloadB64'); [System.IO.File]::WriteAllBytes('$psPolicy', \$bytes)";
          final encodedCmd = _encodePowerShellUtf16LeBase64(psCmd);
          final result = await runner('powershell', [
            '-NoProfile',
            '-Command',
            "try { \$p = Start-Process powershell -Verb RunAs -Wait -PassThru -WindowStyle Hidden -ArgumentList '-NoProfile','-EncodedCommand','$encodedCmd'; if (\$null -eq \$p) { exit 1 }; exit \$p.ExitCode } catch { exit 1 }",
          ]);
          if (result.exitCode == 0 &&
              (processRunner != null || File(policyPath).existsSync())) {
            wroteAny = true;
          }
        } else if (useLinux) {
          final parentDir = p.posix.dirname(policyPath);
          final qParent = _escapeShellSingleQuote(parentDir);
          final qPolicy = _escapeShellSingleQuote(policyPath);
          final shellCmd =
              "umask 022 && mkdir -p '$qParent' && [ ! -L '$qPolicy' ] && tmp_out=\$(mktemp '$qParent/.policies.tmp.XXXXXX') && printf '%s' '$payloadB64' | base64 -d > \"\$tmp_out\" && chmod 644 \"\$tmp_out\" && mv -f \"\$tmp_out\" '$qPolicy'";
          final result = await runner('pkexec', ['sh', '-c', shellCmd]);
          if (result.exitCode == 0 &&
              (processRunner != null || File(policyPath).existsSync())) {
            wroteAny = true;
          }
        }
      } catch (e) {
        debugPrint('installFirefoxPolicy elevation error: $e');
      }
    }

    return wroteAny;
  }

  /// 1-step storeless Firefox installation & auto-pairing orchestration:
  /// 1) Ensures extension files are extracted from assets if bundled.
  /// 2) Arms a 2-minute single-use auto-pair window on [BrowserBridgeService].
  /// 3) Detects installed Firefox editions.
  /// 4) Uses policy install + loopback install URL on Dev/Nightly/ESR when
  ///    [preferPolicy] is true; otherwise copies manifest path and opens
  ///    `about:debugging#/runtime/this-firefox` (plus loopback install URL).
  static Future<ExtensionInstallResult> installForFirefox({
    BrowserBridgeService? bridge,
    bool preferPolicy = true,
    Future<String?> Function()? extractorOverride,
    Future<List<FirefoxInstallation>> Function()? detectOverride,
    Future<bool> Function(List<FirefoxInstallation> targets, String? xpiPath)?
        policyInstallerOverride,
    Future<bool> Function(String url, FirefoxInstallation? target)?
        launcherOverride,
    Future<bool> Function()? clipboardCopierOverride,
  }) async {
    if (kIsWeb) {
      return const ExtensionInstallResult(
        success: false,
        autoPairArmed: false,
        error: 'Unsupported on web',
      );
    }

    final dir = await (extractorOverride?.call() ?? ensureExtensionExtracted());
    final activeBridge = bridge ?? BrowserBridgeService.instance;
    activeBridge?.armAutoPairing();
    final autoPairArmed = activeBridge?.isAutoPairArmed ?? false;

    final port = (activeBridge != null && activeBridge.boundPort > 0)
        ? activeBridge.boundPort
        : BrowserBridgeService.defaultPort;
    final installUrl = 'http://127.0.0.1:$port/api/v1/extension/install';
    final manifestPath =
        dir != null ? p.join(dir, 'manifest.json') : getManifestPath();
    final xpiPath =
        dir != null ? p.join(dir, 'multipad-firefox.xpi') : getXpiPath();

    final installations =
        await (detectOverride?.call() ?? detectFirefoxInstallations());
    final primaryEdition =
        installations.isNotEmpty ? installations.first.edition : null;
    final policyCapable =
        installations.where((i) => i.supportsUnsignedPolicy).toList();

    if (preferPolicy && policyCapable.isNotEmpty) {
      final policyInstalled = await (policyInstallerOverride != null
          ? policyInstallerOverride(policyCapable, xpiPath)
          : installFirefoxPolicy(
              installationsOverride: policyCapable,
              xpiPathOverride: xpiPath,
            ));

      bool launched = false;
      final target = policyCapable.first;
      if (launcherOverride != null) {
        launched = await launcherOverride(installUrl, target);
      } else {
        launched = await _launchInFirefoxInstallation(target, installUrl);
      }

      return ExtensionInstallResult(
        success: policyInstalled || launched,
        autoPairArmed: autoPairArmed,
        edition: target.edition,
        detectedInstallations: installations,
        manifestPath: manifestPath,
        xpiPath: xpiPath,
        installUrl: installUrl,
        policyInstalled: policyInstalled,
        launched: launched,
      );
    }

    final clipboardCopied = await (clipboardCopierOverride != null
        ? clipboardCopierOverride()
        : copyPathToClipboard(isFirefox: true));

    bool launched = false;
    final target = installations.isNotEmpty ? installations.first : null;
    if (launcherOverride != null) {
      launched = await launcherOverride(
        'about:debugging#/runtime/this-firefox',
        target,
      );
    } else if (target != null) {
      launched = await _launchInFirefoxInstallation(
        target,
        'about:debugging#/runtime/this-firefox',
      );
    } else {
      launched = await launchFirefoxDebugging();
    }

    return ExtensionInstallResult(
      success: clipboardCopied || launched,
      autoPairArmed: autoPairArmed,
      edition: primaryEdition,
      detectedInstallations: installations,
      manifestPath: manifestPath,
      xpiPath: xpiPath,
      installUrl: installUrl,
      policyInstalled: false,
      launched: launched,
      clipboardCopied: clipboardCopied,
    );
  }

  static Future<bool> _launchInFirefoxInstallation(
    FirefoxInstallation target,
    String url,
  ) async {
    try {
      if (Platform.isMacOS) {
        final result = await Process.run('open', ['-a', target.installDir, url]);
        if (result.exitCode == 0) return true;
      } else if (Platform.isWindows) {
        // Launch target Firefox binary directly without cmd.exe shell interpolation.
        if (File(target.executablePath).existsSync()) {
          await Process.start(
            target.executablePath,
            [url],
            mode: ProcessStartMode.detached,
          );
          return true;
        }
      } else if (Platform.isLinux) {
        final result = await Process.run(target.executablePath, [url]);
        if (result.exitCode == 0) return true;
      }
    } catch (_) {}

    try {
      final uri = Uri.tryParse(url.trim());
      if (uri == null ||
          (uri.scheme != 'http' && uri.scheme != 'https') ||
          uri.host.isEmpty) {
        return false;
      }
      return await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {
      return false;
    }
  }
}
