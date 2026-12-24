import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import '../constants.dart';
import 'crypto_service.dart';
import 'native_bridge_service.dart';

class ReleaseAsset {
  final String name;
  final String downloadUrl;
  final int size;
  final String? expectedSha256;
  final bool isSignatureVerified;

  ReleaseAsset({
    required this.name,
    required this.downloadUrl,
    required this.size,
    this.expectedSha256,
    this.isSignatureVerified = false,
  });
}

class UpdateInfo {
  final bool hasUpdate;
  final String currentVersion;
  final String latestVersion;
  final String releaseNotes;
  final String htmlUrl;
  final List<ReleaseAsset> assets;

  UpdateInfo({
    required this.hasUpdate,
    required this.currentVersion,
    required this.latestVersion,
    required this.releaseNotes,
    required this.htmlUrl,
    required this.assets,
  });

  static bool _isExtensionAsset(ReleaseAsset a) {
    final lower = a.name.toLowerCase();
    return lower.contains('extension') || lower.endsWith('.xpi');
  }

  ReleaseAsset? _firstMatch(bool Function(ReleaseAsset a) predicate) {
    for (final a in assets) {
      if (predicate(a)) return a;
    }
    return null;
  }

  /// Resolves the best release asset for [targetPlatform] (`android`, `macos`, `windows`, `linux`).
  @visibleForTesting
  ReleaseAsset? selectPlatformAsset({required String targetPlatform}) {
    if (assets.isEmpty) return null;
    final platform = targetPlatform.toLowerCase();
    if (platform == 'android') {
      return _firstMatch((a) => a.name.toLowerCase().endsWith('.apk')) ??
          _firstMatch((a) => !_isExtensionAsset(a)) ??
          assets.first;
    } else if (platform == 'macos') {
      return _firstMatch((a) => a.name.toLowerCase().endsWith('.dmg')) ??
          _firstMatch((a) {
            final lower = a.name.toLowerCase();
            return !_isExtensionAsset(a) &&
                lower.contains('mac') &&
                lower.endsWith('.zip');
          }) ??
          _firstMatch((a) {
            final lower = a.name.toLowerCase();
            return !_isExtensionAsset(a) &&
                lower.endsWith('.zip') &&
                !lower.contains('win') &&
                !lower.contains('linux');
          }) ??
          _firstMatch((a) => !_isExtensionAsset(a)) ??
          assets.first;
    } else if (platform == 'windows') {
      return _firstMatch((a) => a.name.toLowerCase().endsWith('-setup.exe')) ??
          _firstMatch((a) => a.name.toLowerCase().endsWith('.exe')) ??
          _firstMatch((a) {
            final lower = a.name.toLowerCase();
            return !_isExtensionAsset(a) &&
                lower.contains('win') &&
                lower.endsWith('.zip');
          }) ??
          _firstMatch((a) {
            final lower = a.name.toLowerCase();
            return !_isExtensionAsset(a) &&
                lower.endsWith('.zip') &&
                !lower.contains('mac') &&
                !lower.contains('linux');
          }) ??
          _firstMatch((a) => !_isExtensionAsset(a)) ??
          assets.first;
    }
    return _firstMatch((a) => !_isExtensionAsset(a)) ?? assets.first;
  }

  /// Helper to get the platform-specific download asset
  ReleaseAsset? get platformAsset {
    if (kIsWeb || assets.isEmpty) return null;
    return selectPlatformAsset(targetPlatform: Platform.operatingSystem);
  }
}

class UpdateService {
  static const String repoOwner = 'Wyclaew';
  static const String repoName = 'multipad';
  static const String currentAppVersion = AppConstants.appVersion;
  /// Base64-encoded 32-byte Ed25519 release signing public key injected at build time via
  /// `--dart-define=MULTIPAD_UPDATE_PUBKEY=<base64>`.
  static const String releaseSigningPublicKeyBase64 = String.fromEnvironment(
    'MULTIPAD_UPDATE_PUBKEY',
    defaultValue: '',
  );
  static String? lastErrorMessage;

  static const Set<String> _allowedUpdateHosts = <String>{
    'api.github.com',
    'github.com',
    'objects.githubusercontent.com',
    'release-assets.githubusercontent.com',
    'github-releases.githubusercontent.com',
  };

  /// Validates that an update metadata or download URL uses HTTPS on an allowlisted
  /// GitHub release host without embedded userinfo credentials.
  static bool isAllowedUpdateUrl(String rawUrl, {bool allowTestHost = false}) {
    final trimmed = rawUrl.trim();
    if (trimmed.isEmpty) return false;
    final uri = Uri.tryParse(trimmed);
    if (uri == null || !uri.hasScheme || uri.scheme.toLowerCase() != 'https') {
      return false;
    }
    if (uri.userInfo.isNotEmpty || uri.host.isEmpty) return false;
    final host = uri.host.toLowerCase();
    if (_allowedUpdateHosts.contains(host)) return true;
    if (allowTestHost && host == 'example.invalid') return true;
    return false;
  }

  /// Sends a GET request while enforcing [isAllowedUpdateUrl] on the initial URL
  /// and on every HTTP redirect hop (up to 5 hops).
  static Future<http.StreamedResponse> _sendValidatedGet(
    http.Client client,
    String rawUrl, {
    required Map<String, String> headers,
    required Duration timeout,
    required bool allowTestHost,
  }) async {
    var currentUrl = rawUrl.trim();
    for (var hop = 0; hop <= 5; hop++) {
      if (!isAllowedUpdateUrl(currentUrl, allowTestHost: allowTestHost)) {
        throw Exception(
          'Güvenlik hatası: İzin verilmeyen güncelleme adresi engellendi ($currentUrl).',
        );
      }
      final uri = Uri.parse(currentUrl);
      final req = http.Request('GET', uri)
        ..followRedirects = false
        ..headers.addAll(headers);
      final res = await client.send(req).timeout(timeout);
      if (res.statusCode == 301 ||
          res.statusCode == 302 ||
          res.statusCode == 303 ||
          res.statusCode == 307 ||
          res.statusCode == 308) {
        final loc = res.headers['location'];
        await res.stream.drain<void>();
        if (loc == null || loc.trim().isEmpty) {
          throw Exception('Geçersiz güncelleme yönlendirmesi.');
        }
        currentUrl = uri.resolve(loc.trim()).toString();
        continue;
      }
      return res;
    }
    throw Exception('Çok fazla güncelleme yönlendirmesi.');
  }

  /// Verifies an Ed25519 signature over [messageBytes]. Fails closed (`false`) on any malformed input.
  static Future<bool> verifyEd25519Signature({
    required List<int> messageBytes,
    required String signatureBase64,
    required String publicKeyBase64,
  }) async {
    try {
      final pubBytes = base64Decode(publicKeyBase64.trim());
      final sigBytes = base64Decode(signatureBase64.trim());
      if (pubBytes.length != 32 || sigBytes.length != 64) {
        return false;
      }
      final ed25519 = Ed25519();
      final pubKey = SimplePublicKey(pubBytes, type: KeyPairType.ed25519);
      return await ed25519.verify(
        messageBytes,
        signature: Signature(sigBytes, publicKey: pubKey),
      );
    } catch (_) {
      return false;
    }
  }

  /// Queries GitHub Releases API to check if a newer release exists and resolves SHA-256 digests.
  static Future<UpdateInfo?> checkForUpdate({
    String? customToken,
    @visibleForTesting String? signingPublicKeyBase64Override,
    @visibleForTesting http.Client? httpClient,
  }) async {
    lastErrorMessage = null;
    final ownsClient = httpClient == null;
    final client = httpClient ?? http.Client();
    try {
      final url = Uri.parse(
        'https://api.github.com/repos/$repoOwner/$repoName/releases/latest',
      );
      final headers = <String, String>{
        'Accept': 'application/vnd.github.v3+json',
        'User-Agent': 'MultiPad-App',
      };
      if (customToken != null && customToken.trim().isNotEmpty) {
        headers['Authorization'] = 'Bearer ${customToken.trim()}';
      }

      final response = await client.get(url, headers: headers).timeout(const Duration(seconds: 8));

      if (response.statusCode != 200) {
        if (response.statusCode == 404) {
          lastErrorMessage =
              'Sunucuda sürüm bulunamadı (404 Not Found). GitHub deposu gizli (Private) moddaysa genel güncelleme denetimi yapılamaz.';
        } else if (response.statusCode == 403) {
          lastErrorMessage =
              'GitHub API istek sınırı aşıldı (403 Forbidden). Lütfen birkaç dakika sonra tekrar deneyin.';
        } else {
          lastErrorMessage =
              'Güncelleme sunucusu hata verdi (HTTP ${response.statusCode}).';
        }
        return null;
      }

      final data = jsonDecode(response.body) as Map<String, dynamic>;
      final rawTag = data['tag_name'] as String? ?? '';
      final releaseNotes =
          data['body'] as String? ?? 'Yeni sürüm yayınlandı.';
      final rawHtmlUrl = data['html_url'] as String? ?? '';
      final htmlUrl = isAllowedUpdateUrl(rawHtmlUrl, allowTestHost: httpClient != null)
          ? rawHtmlUrl
          : 'https://github.com/$repoOwner/$repoName/releases';

      final cleanLatest =
          rawTag.trim().replaceFirst(RegExp(r'^[vV]'), '').split('+').first.trim();
      final cleanCurrent = currentAppVersion
          .trim()
          .replaceFirst(RegExp(r'^[vV]'), '')
          .split('+')
          .first
          .trim();
      final bool isNewer = isVersionNewer(cleanLatest, cleanCurrent);

      // Parse SHA256SUMS.txt (and Ed25519 signature SHA256SUMS.TXT.SIG) if present
      final Map<String, String> shaSums = {};
      var sumsSignatureVerified = false;
      final allowTestHost = httpClient != null;
      final effectivePubKey =
          (signingPublicKeyBase64Override ?? releaseSigningPublicKeyBase64).trim();
      final rawAssets = (data['assets'] as List<dynamic>?) ?? const [];
      String? shaSumsUrl;
      String? shaSumsSigUrl;
      for (final raw in rawAssets) {
        final name = (raw['name'] as String? ?? '').trim();
        final upper = name.toUpperCase();
        if (upper == 'SHA256SUMS.TXT') {
          shaSumsUrl = raw['browser_download_url'] as String?;
        } else if (upper == 'SHA256SUMS.TXT.SIG') {
          shaSumsSigUrl = raw['browser_download_url'] as String?;
        }
      }
      if (shaSumsUrl != null &&
          shaSumsUrl.isNotEmpty &&
          isAllowedUpdateUrl(shaSumsUrl, allowTestHost: allowTestHost)) {
        try {
          final sumsRes = await client
              .get(Uri.parse(shaSumsUrl))
              .timeout(const Duration(seconds: 6));
          if (sumsRes.statusCode == 200) {
            if (effectivePubKey.isNotEmpty) {
              if (shaSumsSigUrl != null &&
                  shaSumsSigUrl.isNotEmpty &&
                  isAllowedUpdateUrl(shaSumsSigUrl, allowTestHost: allowTestHost)) {
                final sigRes = await client
                    .get(Uri.parse(shaSumsSigUrl))
                    .timeout(const Duration(seconds: 6));
                if (sigRes.statusCode == 200) {
                  sumsSignatureVerified = await verifyEd25519Signature(
                    messageBytes: sumsRes.bodyBytes,
                    signatureBase64: sigRes.body.trim(),
                    publicKeyBase64: effectivePubKey,
                  );
                }
              }
              if (sumsSignatureVerified) {
                shaSums.addAll(parseSha256Sums(sumsRes.body));
              }
            } else {
              shaSums.addAll(parseSha256Sums(sumsRes.body));
            }
          }
        } catch (_) {}
      }

      final List<ReleaseAsset> assets = [];
      for (final asset in rawAssets) {
        final name = asset['name'] as String? ?? '';
        final upper = name.toUpperCase();
        if (upper == 'SHA256SUMS.TXT' || upper == 'SHA256SUMS.TXT.SIG') continue;
        final downloadUrl = asset['browser_download_url'] as String? ?? '';
        if (!isAllowedUpdateUrl(downloadUrl, allowTestHost: allowTestHost)) {
          continue;
        }
        String? digest;
        if (effectivePubKey.isNotEmpty) {
          // When a release signing public key is configured, NEVER trust unsigned API digests.
          digest = sumsSignatureVerified ? shaSums[name] : null;
        } else {
          final rawDigest = asset['digest'] as String?;
          if (rawDigest != null && rawDigest.startsWith('sha256:')) {
            digest = rawDigest.substring('sha256:'.length).toLowerCase();
          } else {
            digest = shaSums[name];
          }
        }
        assets.add(ReleaseAsset(
          name: name,
          downloadUrl: downloadUrl,
          size: asset['size'] as int? ?? 0,
          expectedSha256: digest,
          isSignatureVerified: sumsSignatureVerified && shaSums.containsKey(name),
        ));
      }

      return UpdateInfo(
        hasUpdate: isNewer,
        currentVersion: 'v$cleanCurrent',
        latestVersion: rawTag.isNotEmpty ? rawTag : 'v$cleanLatest',
        releaseNotes: releaseNotes,
        htmlUrl: htmlUrl,
        assets: assets,
      );
    } on TimeoutException {
      lastErrorMessage =
          'Güncelleme sunucusuna bağlanırken zaman aşımı oluştu. Lütfen internet bağlantınızı kontrol edin.';
      return null;
    } on SocketException {
      lastErrorMessage =
          'İnternet bağlantısı kurulamadı. Lütfen ağ bağlantınızı kontrol edin.';
      return null;
    } catch (e) {
      debugPrint('Update check error: $e');
      lastErrorMessage = 'Güncelleme denetlenirken hata oluştu: $e';
      return null;
    } finally {
      if (ownsClient) {
        client.close();
      }
    }
  }

  /// Downloads the platform release asset, verifies its SHA-256 checksum if available,
  /// and triggers the native installer (Android FileProvider APK / macOS DMG / Windows ZIP updater).
  static Future<String> downloadAndInstall(
    ReleaseAsset asset, {
    void Function(double progress)? onProgress,
    void Function(String status)? onStatus,
    bool inPlace = false,
    bool installImmediately = true,
    bool requireChecksum = true,
    @visibleForTesting http.Client? httpClient,
    @visibleForTesting Future<Directory> Function()? tempDirProvider,
    @visibleForTesting
    Future<void> Function(String executable, List<String> arguments)?
        detachedProcessStarter,
    @visibleForTesting bool? isMacOsOverride,
  }) async {
    if (kIsWeb) {
      throw Exception('Web platformunda otomatik güncelleme desteklenmez.');
    }

    final allowTestHost = httpClient != null;
    if (!isAllowedUpdateUrl(asset.downloadUrl, allowTestHost: allowTestHost)) {
      throw Exception(
        'Güvenlik hatası: İzin verilmeyen güncelleme indirme adresi engellendi.',
      );
    }

    final hasExpectedSha =
        asset.expectedSha256 != null && asset.expectedSha256!.trim().isNotEmpty;

    onStatus?.call('${asset.name} indiriliyor...');
    final tmpDir = await (tempDirProvider != null
        ? tempDirProvider()
        : getTemporaryDirectory());
    final safeFileName = p.basename(asset.name);
    // Stage Android APKs inside dedicated cacheDir/apk_updates/ matching restricted FileProvider file_paths.xml.
    final bool isAndroidApk = !kIsWeb &&
        isMacOsOverride != true &&
        Platform.isAndroid &&
        safeFileName.toLowerCase().endsWith('.apk');
    final stagingDir = isAndroidApk
        ? await Directory(p.join(tmpDir.path, 'apk_updates')).create(recursive: true)
        : tmpDir;
    final destFile = File(p.join(stagingDir.path, 'multipad_update_$safeFileName'));
    bool usedCachedFile = false;

    // Cache verification: if file exists and SHA-256 matches, reuse it directly
    if (destFile.existsSync()) {
      if (hasExpectedSha) {
        try {
          final existingBytes = await destFile.readAsBytes();
          final existingSha = CryptoService.sha256HexBytes(existingBytes).toLowerCase();
          if (CryptoService.constantTimeStringEquals(
            existingSha,
            asset.expectedSha256!.toLowerCase(),
          )) {
            usedCachedFile = true;
            onStatus?.call('Doğrulanmış dosya önbellekten yükleniyor...');
            onProgress?.call(1.0);
          }
        } catch (_) {}
      }
      if (!usedCachedFile) {
        await destFile.delete();
      }
    }

    if (!usedCachedFile) {
      final ownsClient = httpClient == null;
      final client = httpClient ?? http.Client();
      try {
        final response = await _sendValidatedGet(
          client,
          asset.downloadUrl,
          headers: const {'User-Agent': 'MultiPad-Updater'},
          timeout: const Duration(seconds: 30),
          allowTestHost: allowTestHost,
        );
        if (response.statusCode != 200) {
          throw Exception('İndirme başarısız (HTTP ${response.statusCode}).');
        }

        final totalBytes = response.contentLength ?? asset.size;
        var receivedBytes = 0;
        final sink = destFile.openWrite();
        try {
          await for (final chunk in response.stream) {
            sink.add(chunk);
            receivedBytes += chunk.length;
            if (totalBytes > 0) {
              onProgress?.call((receivedBytes / totalBytes).clamp(0.0, 1.0));
            }
          }
        } finally {
          await sink.flush();
          await sink.close();
        }
      } finally {
        if (ownsClient) {
          client.close();
        }
      }

      // Verify SHA-256 integrity
      onStatus?.call('SHA-256 bütünlük doğrulaması yapılıyor...');
      final fileBytes = await destFile.readAsBytes();
      final actualSha = CryptoService.sha256HexBytes(fileBytes).toLowerCase();
      if (hasExpectedSha) {
        if (!CryptoService.constantTimeStringEquals(
          actualSha,
          asset.expectedSha256!.toLowerCase(),
        )) {
          await destFile.delete();
          throw Exception(
            'SHA-256 doğrulama hatası! İndirilen dosya bozuk veya değiştirilmiş olabilir.',
          );
        }
      } else if (requireChecksum) {
        await destFile.delete();
        throw Exception(
          'Güvenlik hatası: İndirilen güncelleme için SHA-256 bütünlük özeti sağlanmadı.',
        );
      }
    }

    if (!installImmediately) {
      return destFile.path;
    }

    final shaNote = hasExpectedSha
        ? ' (SHA-256 doğrulandı)'
        : ' (SHA-256 özeti sağlanmadı)';

    onStatus?.call('Kurulum başlatılıyor...');
    final isMacOs = isMacOsOverride ?? Platform.isMacOS;
    if (isMacOsOverride != true && Platform.isAndroid) {
      await NativeBridgeService.installAndroidApk(destFile.path);
      return 'APK yükleyicisi başlatıldı$shaNote.';
    } else if (isMacOs) {
      if (inPlace) {
        return installMacOsInPlace(
          destFile.path,
          shaNote: shaNote,
          detachedStarter: detachedProcessStarter,
          tempDirProvider: tempDirProvider,
        );
      }
      return openMacOsInstaller(
        destFile.path,
        shaNote: shaNote,
        startDetached: detachedProcessStarter,
      );
    } else if (isMacOsOverride != true && Platform.isWindows) {
      if (inPlace) {
        return installWindowsInPlace(
          destFile.path,
          shaNote: shaNote,
          expectedSha256: asset.expectedSha256,
          detachedStarter: detachedProcessStarter,
          tempDirProvider: tempDirProvider,
        );
      }
      if (destFile.path.toLowerCase().endsWith('.exe')) {
        await _launchWindowsInstaller(
          destFile.path,
          expectedSha256: asset.expectedSha256,
          detachedStarter: detachedProcessStarter,
          tempDirProvider: tempDirProvider,
        );
      } else {
        await _launchWindowsUpdater(
          destFile.path,
          expectedSha256: asset.expectedSha256,
          detachedStarter: detachedProcessStarter,
          tempDirProvider: tempDirProvider,
        );
      }
      Timer(const Duration(milliseconds: 350), () => exit(0));
      return 'Güncelleme hazırlandı$shaNote; uygulama yeniden başlatılıyor...';
    }

    return destFile.path;
  }

  /// Detects the running .app bundle path by traversing parent directories of [Platform.resolvedExecutable],
  /// or falls back to '/Applications/MultiPad.app'.
  static String getMacOsAppBundlePath({String? executablePath}) {
    final exePath = executablePath ?? Platform.resolvedExecutable;
    if (exePath.contains('/AppTranslocation/')) {
      return '/Applications/MultiPad.app';
    }
    var dir = Directory(exePath);
    while (dir.path != '/' && dir.path != '.') {
      if (dir.path.endsWith('.app')) {
        return dir.path;
      }
      final parent = dir.parent;
      if (parent.path == dir.path) break;
      dir = parent;
    }
    return '/Applications/MultiPad.app';
  }

  /// Installs an update in-place on macOS via a detached bash helper script:
  /// mounts DMG quietly, strips only com.apple.quarantine, attempts unprivileged swap
  /// with clean EPERM rollback/fallthrough to elevated osascript, $HOME/Applications fallback,
  /// or manual package open, logs diagnostics to ~/Library/Logs/MultiPad/updater.log,
  /// and relaunches the exact bundle with open -n.
  static Future<String> installMacOsInPlace(
    String dmgOrZipPath, {
    String shaNote = '',
    Future<void> Function(String executable, List<String> arguments)?
        detachedStarter,
    String? targetAppPath,
    int? processPid,
    bool exitOnComplete = true,
    @visibleForTesting Future<Directory> Function()? tempDirProvider,
  }) async {
    final currentPid = processPid ?? pid;
    final targetApp = targetAppPath ?? getMacOsAppBundlePath();
    final tmpDir = (await (tempDirProvider != null
            ? tempDirProvider()
            : getTemporaryDirectory()))
        .path;
    final scriptFile = File(p.join(tmpDir, 'multipad_mac_update.sh'));
    final pkgQuoted = _shDoubleQuote(dmgOrZipPath);
    final targetQuoted = _shDoubleQuote(targetApp);

    final scriptContent = '''
#!/bin/bash
set -u
PID="$currentPid"
PKG=$pkgQuoted
TARGET=$targetQuoted

LOG_DIR="\$HOME/Library/Logs/MultiPad"
LOG_FILE="\$LOG_DIR/updater.log"
if ! mkdir -p "\$LOG_DIR" 2>/dev/null || ! ( : >> "\$LOG_FILE" ) 2>/dev/null; then
  LOG_FILE="/dev/null"
fi
log() {
  printf '[%s] %s\\n' "\$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null || echo 'now')" "\$1" >> "\$LOG_FILE" 2>/dev/null || true
}
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
refresh_ls() {
  if [ -x "\$LSREGISTER" ]; then
    "\$LSREGISTER" -f "\$1" >> "\$LOG_FILE" 2>&1 || true
  fi
}

log "=== MultiPad updater started (PID=\$PID, PKG=\$PKG, TARGET=\$TARGET) ==="

if [ -n "\$PID" ] && [ "\$PID" -gt 0 ] 2>/dev/null; then
  WAIT_TICKS=0
  while kill -0 "\$PID" 2>/dev/null; do
    WAIT_TICKS=\$((WAIT_TICKS + 1))
    if [ "\$WAIT_TICKS" -ge 75 ]; then
      log "Timed out waiting for PID \$PID to exit; continuing."
      break
    fi
    sleep 0.2
  done
fi

MOUNT_DIR=\$(mktemp -d "\${TMPDIR:-/tmp}/multipad_dmg_mount.XXXXXX")
STAGE_TMP=""
STAGE_DIR=""

cleanup() {
  if [ -n "\$MOUNT_DIR" ] && [ -d "\$MOUNT_DIR" ]; then
    hdiutil detach "\$MOUNT_DIR" -force 2>/dev/null || true
    rm -rf "\$MOUNT_DIR" 2>/dev/null || true
  fi
  if [ -n "\$STAGE_TMP" ] && [ -d "\$STAGE_TMP" ]; then
    rm -rf "\$STAGE_TMP" 2>/dev/null || true
  fi
  if [ -n "\$STAGE_DIR" ] && [ -d "\$STAGE_DIR" ]; then
    rm -rf "\$STAGE_DIR" 2>/dev/null || true
  fi
}
trap cleanup EXIT

SRC_APP=""
if [[ "\$PKG" == *.dmg ]]; then
  if ! hdiutil attach "\$PKG" -mountpoint "\$MOUNT_DIR" -nobrowse -readonly -quiet >> "\$LOG_FILE" 2>&1; then
    log "hdiutil attach failed for \$PKG; opening package manually."
    open "\$PKG"
    exit 1
  fi
  SRC_APP="\$MOUNT_DIR/MultiPad.app"
  if [ ! -d "\$SRC_APP" ]; then
    SRC_APP=\$(find "\$MOUNT_DIR" -maxdepth 2 -name "*.app" | head -n 1)
  fi
elif [[ "\$PKG" == *.zip ]]; then
  if ! unzip -q -o "\$PKG" -d "\$MOUNT_DIR" >> "\$LOG_FILE" 2>&1; then
    log "unzip failed for \$PKG; opening package manually."
    open "\$PKG"
    exit 1
  fi
  SRC_APP=\$(find "\$MOUNT_DIR" -maxdepth 2 -name "*.app" | head -n 1)
fi

if [ -z "\$SRC_APP" ] || [ ! -d "\$SRC_APP" ]; then
  log "No .app bundle found inside \$PKG; opening package manually."
  open "\$PKG"
  exit 1
fi

xattr -dr com.apple.quarantine "\$SRC_APP" 2>/dev/null || true

TARGET_DIR=\$(dirname "\$TARGET")

try_unprivileged_install() {
  if [ ! -w "\$TARGET_DIR" ] || { [ -e "\$TARGET" ] && [ ! -w "\$TARGET" ]; }; then
    log "Target \$TARGET is not directly writable; falling back to elevated update."
    return 1
  fi

  STAGE_DIR="\$TARGET_DIR/.MultiPad_updating_\$\$.app"
  BACKUP_DIR="\$TARGET_DIR/.MultiPad_old_\$\$.app"
  rm -rf "\$STAGE_DIR" "\$BACKUP_DIR" 2>/dev/null || true

  if ! ditto "\$SRC_APP" "\$STAGE_DIR"; then
    log "Unprivileged ditto to \$STAGE_DIR failed (possibly macOS App Management TCC EPERM)."
    rm -rf "\$STAGE_DIR" 2>/dev/null || true
    return 1
  fi
  xattr -dr com.apple.quarantine "\$STAGE_DIR" 2>/dev/null || true

  if [ -d "\$TARGET" ]; then
    if ! mv "\$TARGET" "\$BACKUP_DIR"; then
      log "Unprivileged backup mv \$TARGET -> \$BACKUP_DIR failed (possibly macOS App Management TCC EPERM)."
      rm -rf "\$STAGE_DIR" 2>/dev/null || true
      return 1
    fi
  fi

  if mv "\$STAGE_DIR" "\$TARGET"; then
    rm -rf "\$BACKUP_DIR" 2>/dev/null || true
    xattr -dr com.apple.quarantine "\$TARGET" 2>/dev/null || true
    log "Unprivileged in-place update succeeded at \$TARGET."
    return 0
  fi

  log "Unprivileged swap mv \$STAGE_DIR -> \$TARGET failed; rolling back."
  rm -rf "\$STAGE_DIR" 2>/dev/null || true
  if [ -d "\$BACKUP_DIR" ]; then
    mv "\$BACKUP_DIR" "\$TARGET" 2>/dev/null || true
  fi
  return 1
}

if try_unprivileged_install >> "\$LOG_FILE" 2>&1; then
  cleanup
  refresh_ls "\$TARGET"
  open -n "\$TARGET" || open -a "\$TARGET"
  exit 0
fi

log "Staging app in private temp directory for elevated update..."
umask 077
STAGE_TMP=\$(mktemp -d "\${TMPDIR:-/tmp}/multipad_stage.XXXXXX")
chmod 700 "\$STAGE_TMP" 2>/dev/null || true
STAGE_APP="\$STAGE_TMP/\$(basename "\$TARGET")"
if ditto "\$SRC_APP" "\$STAGE_APP" >> "\$LOG_FILE" 2>&1; then
  xattr -dr com.apple.quarantine "\$STAGE_APP" 2>/dev/null || true
  # Compute a cryptographic SHA-256 tree digest of the staged bundle BEFORE prompting for admin
  # credentials, and re-verify it inside root-owned 0700 storage to close same-user->root TOCTOU.
  STAGE_HASH=\$(cd "\$STAGE_APP" && find . -type f -print0 | LC_ALL=C sort -z | xargs -0 shasum -a 256 | shasum -a 256 | awk '{print \$1}')
  if [ -n "\$STAGE_HASH" ] && osascript - "\$STAGE_APP" "\$TARGET" "\$STAGE_HASH" <<'APPLESCRIPT' >> "\$LOG_FILE" 2>&1
on run argv
  set srcApp to item 1 of argv
  set dstApp to item 2 of argv
  set expectedHash to item 3 of argv
  do shell script "umask 077; src=" & quoted form of srcApp & "; dst=" & quoted form of dstApp & "; exp=" & quoted form of expectedHash & "; if [ -L \\"\$src\\" ] || [ -L \\"\$dst\\" ]; then exit 1; fi; elev_tmp=\$(mktemp -d \\"\${TMPDIR:-/tmp}/multipad_elev.XXXXXX\\") || exit 1; chmod 700 \\"\$elev_tmp\\" 2>/dev/null || true; cleanup_elev() { rm -rf \\"\$elev_tmp\\" 2>/dev/null || true; }; trap cleanup_elev EXIT; elev_app=\\"\$elev_tmp/MultiPad.app\\"; ditto \\"\$src\\" \\"\$elev_app\\" || exit 1; actual=\$(cd \\"\$elev_app\\" && find . -type f -print0 | LC_ALL=C sort -z | xargs -0 shasum -a 256 | shasum -a 256 | awk '{print \$1}'); if [ -z \\"\$actual\\" ] || [ \\"\$actual\\" != \\"\$exp\\" ]; then exit 1; fi; bak=\\"\$(dirname \\"\$dst\\")/.MultiPad_old_\$\$.app\\"; rm -rf \\"\$bak\\"; had_dst=0; if [ -e \\"\$dst\\" ]; then mv \\"\$dst\\" \\"\$bak\\" && had_dst=1 || exit 1; fi; if ditto \\"\$elev_app\\" \\"\$dst\\"; then rm -rf \\"\$bak\\" 2>/dev/null || true; { xattr -dr com.apple.quarantine \\"\$dst\\" 2>/dev/null || true; }; else if [ \\"\$had_dst\\" -eq 1 ] && [ -e \\"\$bak\\" ]; then rm -rf \\"\$dst\\" 2>/dev/null || true; mv \\"\$bak\\" \\"\$dst\\" 2>/dev/null || true; else rm -rf \\"\$dst\\" 2>/dev/null || true; fi; exit 1; fi" with administrator privileges
end run
APPLESCRIPT
  then
    log "Elevated in-place update succeeded at \$TARGET."
    cleanup
    refresh_ls "\$TARGET"
    open -n "\$TARGET" || open -a "\$TARGET"
    exit 0
  else
    log "Elevated osascript update failed or was cancelled; trying \$HOME/Applications fallback."
  fi

  USER_APPS="\$HOME/Applications"
  mkdir -p "\$USER_APPS" 2>/dev/null || true
  FALLBACK_TARGET="\$USER_APPS/\$(basename "\$TARGET")"
  if [ "\$FALLBACK_TARGET" != "\$TARGET" ]; then
    rm -rf "\$FALLBACK_TARGET" 2>/dev/null || true
    if ditto "\$STAGE_APP" "\$FALLBACK_TARGET" >> "\$LOG_FILE" 2>&1; then
      xattr -dr com.apple.quarantine "\$FALLBACK_TARGET" 2>/dev/null || true
      log "Fallback install succeeded at \$FALLBACK_TARGET."
      cleanup
      refresh_ls "\$FALLBACK_TARGET"
      open -n "\$FALLBACK_TARGET" || open -a "\$FALLBACK_TARGET"
      exit 0
    fi
  else
    log "Skipping \$HOME/Applications fallback because TARGET is already \$FALLBACK_TARGET."
  fi
else
  log "Staging ditto to \$STAGE_APP failed."
fi

log "All automated install strategies failed; opening package \$PKG for manual install."
open "\$PKG"
exit 1
''';

    await scriptFile.writeAsString(scriptContent);
    try {
      await Process.run('chmod', ['+x', scriptFile.path]);
    } catch (_) {}

    if (detachedStarter != null) {
      await detachedStarter('/bin/bash', [scriptFile.path]);
    } else {
      await Process.start('/bin/bash', [scriptFile.path],
          mode: ProcessStartMode.detached);
      if (exitOnComplete) {
        Timer(const Duration(milliseconds: 350), () => exit(0));
      }
    }
    return 'MultiPad güncelleniyor ve yeniden başlatılıyor$shaNote...';
  }

  /// Installs an update in-place on Windows.
  /// If the file is an .exe installer, launches Inno Setup installer silently and relaunches.
  /// If .zip, falls back to archive extraction into executable directory.
  static Future<String> installWindowsInPlace(
    String installerOrZipPath, {
    String shaNote = '',
    String? expectedSha256,
    Future<void> Function(String executable, List<String> arguments)?
        detachedStarter,
    int? processPid,
    bool exitOnComplete = true,
    @visibleForTesting Future<Directory> Function()? tempDirProvider,
  }) async {
    if (installerOrZipPath.toLowerCase().endsWith('.exe')) {
      await _launchWindowsInstaller(
        installerOrZipPath,
        expectedSha256: expectedSha256,
        detachedStarter: detachedStarter,
        processPid: processPid,
        tempDirProvider: tempDirProvider,
      );
    } else {
      await _launchWindowsUpdater(
        installerOrZipPath,
        expectedSha256: expectedSha256,
        detachedStarter: detachedStarter,
        processPid: processPid,
        tempDirProvider: tempDirProvider,
      );
    }
    if (detachedStarter == null && exitOnComplete) {
      Timer(const Duration(milliseconds: 350), () => exit(0));
    }
    return 'MultiPad güncelleniyor ve yeniden başlatılıyor$shaNote...';
  }

  static Future<void> _launchWindowsInstaller(
    String installerPath, {
    String? expectedSha256,
    Future<void> Function(String executable, List<String> arguments)?
        detachedStarter,
    int? processPid,
    @visibleForTesting Future<Directory> Function()? tempDirProvider,
  }) async {
    final currentPid = processPid ?? pid;
    final tmpDir = (await (tempDirProvider != null
            ? tempDirProvider()
            : getTemporaryDirectory()))
        .path;
    final scriptFile = File(p.join(tmpDir, 'multipad_run_installer.ps1'));
    final psInstaller = _psQuote(installerPath);
    final psExpectedSha =
        expectedSha256 != null && expectedSha256.trim().isNotEmpty
            ? _psQuote(expectedSha256.trim().toLowerCase())
            : "''";

    final psScript = '''
\$ErrorActionPreference = 'Stop'
if ($currentPid -gt 0) {
  Wait-Process -Id $currentPid -Timeout 15 -ErrorAction SilentlyContinue
}
Start-Sleep -Milliseconds 500
\$installer = $psInstaller
\$expectedSha = $psExpectedSha
if (\$expectedSha -ne '') {
  \$actualSha = (Get-FileHash -LiteralPath \$installer -Algorithm SHA256).Hash.ToLowerInvariant()
  if (\$actualSha -ne \$expectedSha) {
    throw 'SHA-256 verification failed prior to installer launch.'
  }
}
Start-Process -FilePath \$installer -ArgumentList '/SILENT', '/CLOSEAPPLICATIONS', '/RESTARTAPPLICATIONS'
''';
    await scriptFile.writeAsString(psScript);
    if (detachedStarter != null) {
      await detachedStarter('powershell', [
        '-NoProfile',
        '-ExecutionPolicy',
        'Bypass',
        '-File',
        scriptFile.path,
      ]);
    } else {
      await Process.start(
        'powershell',
        ['-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', scriptFile.path],
        mode: ProcessStartMode.detached,
      );
    }
  }

  @visibleForTesting
  static Future<String> openMacOsInstaller(
    String filePath, {
    String shaNote = '',
    Future<void> Function(String executable, List<String> arguments)?
        startDetached,
  }) async {
    if (startDetached != null) {
      await startDetached('open', [filePath]);
    } else {
      await Process.start('open', [filePath], mode: ProcessStartMode.detached);
    }
    return 'DMG disk kalıbı açıldı$shaNote. MultiPad.app dosyasını Applications klasörüne sürükleyin ve ilk açılışta "Sağ tık -> Aç" veya "Sistem Ayarları -> Gizlilik ve Güvenlik -> Yine de Aç" adımlarını izleyin.';
  }

  static Map<String, String> parseSha256Sums(String body) {
    final Map<String, String> shaSums = {};
    for (final line in body.split('\n')) {
      final m = RegExp(r'^([a-fA-F0-9]{64})\s+\*?(.+)$').firstMatch(line.trim());
      if (m != null) {
        shaSums[p.basename(m.group(2)!.trim())] = m.group(1)!.toLowerCase();
      }
    }
    return shaSums;
  }

  static String _psQuote(String value) =>
      "'${value.replaceAll("'", "''")}'";

  static String _shDoubleQuote(String value) {
    final escaped = value
        .replaceAll(r'\', r'\\')
        .replaceAll('"', r'\"')
        .replaceAll(r'$', r'\$')
        .replaceAll('`', r'\`');
    return '"$escaped"';
  }

  static Future<void> _launchWindowsUpdater(
    String zipPath, {
    String? expectedSha256,
    Future<void> Function(String executable, List<String> arguments)?
        detachedStarter,
    int? processPid,
    @visibleForTesting Future<Directory> Function()? tempDirProvider,
  }) async {
    final exeDir = File(Platform.resolvedExecutable).parent.path;
    final tmpDir = (await (tempDirProvider != null
            ? tempDirProvider()
            : getTemporaryDirectory()))
        .path;
    final extractDir = p.join(tmpDir, 'multipad_win_stage');
    final scriptFile = File(p.join(tmpDir, 'multipad_self_update.ps1'));
    final currentPid = processPid ?? pid;
    final exePath = Platform.resolvedExecutable;

    final psExtract = _psQuote(extractDir);
    final psZip = _psQuote(zipPath);
    final psExeDir = _psQuote(exeDir);
    final psExePath = _psQuote(exePath);
    final psExpectedSha =
        expectedSha256 != null && expectedSha256.trim().isNotEmpty
            ? _psQuote(expectedSha256.trim().toLowerCase())
            : "''";

    final psScript = '''
\$ErrorActionPreference = 'Stop'
if ($currentPid -gt 0) {
  Wait-Process -Id $currentPid -Timeout 15 -ErrorAction SilentlyContinue
}
Start-Sleep -Milliseconds 600
\$extractDir = $psExtract
\$zipPath = $psZip
\$exeDir = $psExeDir
\$exePath = $psExePath
\$expectedSha = $psExpectedSha
if (\$expectedSha -ne '') {
  \$actualSha = (Get-FileHash -LiteralPath \$zipPath -Algorithm SHA256).Hash.ToLowerInvariant()
  if (\$actualSha -ne \$expectedSha) {
    throw 'SHA-256 verification failed prior to ZIP extraction.'
  }
}
if (Test-Path -LiteralPath \$extractDir) { Remove-Item -LiteralPath \$extractDir -Recurse -Force }
New-Item -ItemType Directory -Force -Path \$extractDir | Out-Null
Add-Type -AssemblyName System.IO.Compression.FileSystem
\$extractRoot = [System.IO.Path]::GetFullPath(\$extractDir)
\$extractRootWithSep = if (\$extractRoot.EndsWith([System.IO.Path]::DirectorySeparatorChar)) { \$extractRoot } else { \$extractRoot + [System.IO.Path]::DirectorySeparatorChar }
\$archive = [System.IO.Compression.ZipFile]::OpenRead(\$zipPath)
try {
  foreach (\$entry in \$archive.Entries) {
    \$entryName = \$entry.FullName
    if ([string]::IsNullOrWhiteSpace(\$entryName)) { continue }
    if ([System.IO.Path]::IsPathRooted(\$entryName) -or \$entryName.Contains(':')) {
      throw "Zip Slip blocked (rooted entry): \$entryName"
    }
    \$unixMode = (\$entry.ExternalAttributes -shr 16) -band 0xF000
    if (\$unixMode -eq 0xA000) {
      throw "Zip Slip blocked (symlink entry): \$entryName"
    }
    \$destPath = [System.IO.Path]::GetFullPath((Join-Path \$extractRoot \$entryName))
    if (-not \$destPath.StartsWith(\$extractRootWithSep, [System.StringComparison]::OrdinalIgnoreCase)) {
      throw "Zip Slip blocked (path traversal): \$entryName"
    }
    if (\$entryName.EndsWith('/') -or \$entryName.EndsWith('\\')) {
      New-Item -ItemType Directory -Force -Path \$destPath | Out-Null
    } else {
      \$parentDir = [System.IO.Path]::GetDirectoryName(\$destPath)
      if (\$parentDir) { New-Item -ItemType Directory -Force -Path \$parentDir | Out-Null }
      [System.IO.Compression.ZipFileExtensions]::ExtractToFile(\$entry, \$destPath, \$true)
    }
  }
} finally {
  \$archive.Dispose()
}
\$srcRoot = \$extractRoot
\$nestedExe = Get-ChildItem -LiteralPath \$extractRoot -Filter 'multipad.exe' -Recurse | Select-Object -First 1
if (\$nestedExe) { \$srcRoot = \$nestedExe.Directory.FullName }
Copy-Item -Path (Join-Path \$srcRoot '*') -Destination \$exeDir -Recurse -Force
Start-Process -FilePath \$exePath
''';
    await scriptFile.writeAsString(psScript);
    if (detachedStarter != null) {
      await detachedStarter('powershell', [
        '-NoProfile',
        '-ExecutionPolicy',
        'Bypass',
        '-File',
        scriptFile.path,
      ]);
    } else {
      await Process.start(
        'powershell',
        ['-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', scriptFile.path],
        mode: ProcessStartMode.detached,
      );
    }
  }

  /// Compares semantic version strings e.g. "1.1.0" vs "1.0.4", safely handling
  /// optional leading `v`/`V`, `+build` metadata, and `-prerelease` suffixes.
  static bool isVersionNewer(String latest, String current) {
    try {
      String stripMeta(String v) =>
          v.trim().replaceFirst(RegExp(r'^[vV]'), '').split('+').first.trim();

      final cleanLatest = stripMeta(latest);
      final cleanCurrent = stripMeta(current);

      final latestSplit = cleanLatest.split('-');
      final currentSplit = cleanCurrent.split('-');
      final lCore = latestSplit.first;
      final cCore = currentSplit.first;
      final lPre = latestSplit.length > 1 ? latestSplit.sublist(1).join('-') : '';
      final cPre = currentSplit.length > 1 ? currentSplit.sublist(1).join('-') : '';

      final lParts = lCore.split('.').map((e) => int.tryParse(e) ?? 0).toList();
      final cParts = cCore.split('.').map((e) => int.tryParse(e) ?? 0).toList();
      final maxLen = lParts.length > cParts.length ? lParts.length : cParts.length;

      for (int i = 0; i < (maxLen < 3 ? 3 : maxLen); i++) {
        final l = i < lParts.length ? lParts[i] : 0;
        final c = i < cParts.length ? cParts[i] : 0;
        if (l > c) return true;
        if (l < c) return false;
      }

      // Same core version: stable release > prerelease (e.g. 1.7.0 > 1.7.0-dev.1)
      if (lPre.isEmpty && cPre.isNotEmpty) return true;
      if (lPre.isNotEmpty && cPre.isEmpty) return false;
      if (lPre.isNotEmpty && cPre.isNotEmpty) {
        return lPre.compareTo(cPre) > 0;
      }
      return false;
    } catch (_) {
      return latest != current;
    }
  }
}
