import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart' as crypto_pkg;
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../constants.dart';
import '../models/vault_item.dart';
import 'crypto_service.dart';
import 'totp_service.dart';

/// Bitwarden-style website/brand icon resolver with privacy-hashed on-disk cache.
///
/// - Extracts canonical public domains from `website`, TOTP `issuer`, or `title`.
/// - Stores cached PNG/icon bytes under `<ApplicationSupport>/icon_cache/<sha256(domain)>.png`
///   with a 30-day TTL so plaintext domain names are never leaked into filenames.
/// - Skips network fetches under `FLUTTER_TEST` (unless [debugHttpClient] is injected)
///   and when disabled or disallowed in Power Saving Mode.
class BrandIconService {
  static final BrandIconService instance = BrandIconService._internal();
  factory BrandIconService() => instance;
  BrandIconService._internal();

  static const Duration cacheTtl = Duration(days: 30);
  static const Duration _failureBackoff = Duration(minutes: 15);
  static const Duration _networkTimeout = Duration(seconds: 6);
  static const int _minIconBytes = 64;
  static const int _maxIconBytes = 512 * 1024;

  bool _powerSavingMode = false;
  Uint8List? _cacheHmacKey;
  final FlutterSecureStorage _secureStorage = const FlutterSecureStorage(
    aOptions: AndroidOptions(encryptedSharedPreferences: true),
    mOptions: MacOsOptions(useDataProtectionKeyChain: false),
    wOptions: WindowsOptions(useBackwardCompatibility: true),
  );
  final Map<String, Uint8List> _memoryCache = <String, Uint8List>{};
  final Map<String, Future<Uint8List?>> _inFlight =
      <String, Future<Uint8List?>>{};
  final Map<String, DateTime> _failedAt = <String, DateTime>{};

  @visibleForTesting
  Directory? debugCacheDirOverride;

  @visibleForTesting
  Uint8List? debugHmacKeyOverride;

  @visibleForTesting
  http.Client? debugHttpClient;

  @visibleForTesting
  DateTime Function() debugClock = _defaultUtcClock;

  static DateTime _defaultUtcClock() => DateTime.now().toUtc();

  int get _maxMemoryEntries => _powerSavingMode ? 30 : 120;

  void setPowerSavingMode(bool enabled) {
    _powerSavingMode = enabled;
    _trimMemoryCache();
  }

  /// Clears in-memory decoded icon bytes (e.g. on vault lock).
  void clearMemoryCache() {
    _memoryCache.clear();
    _failedAt.clear();
  }

  /// Clears both memory and on-disk icon cache and rotates/removes the cache HMAC key.
  Future<void> clearAllCaches() async {
    clearMemoryCache();
    CryptoService.wipe(_cacheHmacKey);
    _cacheHmacKey = null;
    try {
      await _secureStorage.delete(key: AppConstants.keyIconCacheHmacKey);
    } catch (_) {}
    try {
      final dir = await _getCacheDir(createIfMissing: false);
      if (dir != null && dir.existsSync()) {
        await dir.delete(recursive: true);
      }
    } catch (e) {
      debugPrint('BrandIconService clearAllCaches notice: $e');
    }
  }

  @visibleForTesting
  void resetForTesting() {
    _powerSavingMode = false;
    _cacheHmacKey = null;
    _memoryCache.clear();
    _inFlight.clear();
    _failedAt.clear();
    debugCacheDirOverride = null;
    debugHmacKeyOverride = null;
    debugHttpClient = null;
    debugClock = _defaultUtcClock;
  }

  /// Synchronous memory cache lookup for zero-flicker widget rendering.
  Uint8List? getMemoryCached(String domain) {
    final key = domain.trim().toLowerCase();
    final bytes = _memoryCache.remove(key);
    if (bytes != null) {
      // Refresh LRU recency
      _memoryCache[key] = bytes;
    }
    return bytes;
  }

  /// Legacy unsalted cache filename (`<sha256(domain)>.png`), retained for seamless migration.
  static String hashedCacheFileName(String domain) {
    final normalized = domain.trim().toLowerCase();
    final digest = crypto_pkg.sha256.convert(utf8.encode(normalized)).toString();
    return '$digest.png';
  }

  /// Device-keyed HMAC-SHA256 cache filename (`<hmac(key, multipad:icon:v1:<domain>)>.png`)
  /// preventing offline dictionary/rainbow-table enumeration of cached vault domains.
  static String keyedCacheFileName(String domain, List<int> hmacKey) {
    final normalized = domain.trim().toLowerCase();
    final digest = CryptoService.hmacSha256Hex(
      hmacKey,
      'multipad:icon:v1:$normalized',
    );
    return '$digest.png';
  }

  Future<Uint8List> _getOrCreateCacheHmacKey() async {
    if (debugHmacKeyOverride != null && debugHmacKeyOverride!.length >= 16) {
      return debugHmacKeyOverride!;
    }
    if (_cacheHmacKey != null && _cacheHmacKey!.length >= 32) {
      return _cacheHmacKey!;
    }
    try {
      final stored = await _secureStorage.read(key: AppConstants.keyIconCacheHmacKey);
      if (stored != null && stored.isNotEmpty) {
        final decoded = base64Decode(stored);
        if (decoded.length >= 32) {
          _cacheHmacKey = Uint8List.fromList(decoded);
          return _cacheHmacKey!;
        }
      }
    } catch (_) {}

    final rng = Random.secure();
    final newKey = Uint8List.fromList(List<int>.generate(32, (_) => rng.nextInt(256)));
    _cacheHmacKey = newKey;
    final encoded = base64Encode(newKey);
    unawaited(_persistCacheHmacKey(encoded));
    return newKey;
  }

  Future<void> _persistCacheHmacKey(String encoded) async {
    try {
      await _secureStorage.delete(key: AppConstants.keyIconCacheHmacKey);
    } catch (_) {}
    try {
      await _secureStorage.write(
        key: AppConstants.keyIconCacheHmacKey,
        value: encoded,
      );
    } catch (_) {}
  }

  /// Extracts a canonical public domain suitable for fetching a brand icon from [item].
  static String? extractCanonicalDomainForItem(
    VaultItem item, {
    String? totpIssuerOverride,
  }) {
    // 1. Explicit website always wins (for any item type)
    if (item.website.trim().isNotEmpty) {
      final fromWebsite = extractCanonicalDomain(item.website);
      if (fromWebsite != null) return fromWebsite;
    }

    // 2. Credential / 2FA items: check TOTP issuer, then title
    if (item.type == VaultItemType.credential) {
      if (totpIssuerOverride != null && totpIssuerOverride.trim().isNotEmpty) {
        final fromOverride = _extractDomainOrKnownBrand(totpIssuerOverride);
        if (fromOverride != null) return fromOverride;
      }
      if (item.totpSecret.trim().toLowerCase().startsWith('otpauth://')) {
        final parsed = TotpService.parseOtpAuthUri(item.totpSecret);
        if (parsed != null && parsed.issuer.isNotEmpty) {
          final fromIssuer = _extractDomainOrKnownBrand(parsed.issuer);
          if (fromIssuer != null) return fromIssuer;
        }
      }
      if (item.title.trim().isNotEmpty) {
        final fromTitle = _extractDomainOrKnownBrand(item.title);
        if (fromTitle != null) return fromTitle;
      }
      return null;
    }

    // 3. Bank accounts, licenses, secrets, servers: safe brand/host extraction
    if (item.type == VaultItemType.bankAccount) {
      return _extractDomainOrKnownBrand(
        item.bankName.trim().isNotEmpty ? item.bankName : item.title,
      );
    }
    if (item.type == VaultItemType.license) {
      return _extractDomainOrKnownBrand(
        item.productName.trim().isNotEmpty ? item.productName : item.title,
      );
    }
    if (item.type == VaultItemType.secret) {
      return _extractDomainOrKnownBrand(item.title);
    }
    if (item.type == VaultItemType.server && item.serverHost.trim().isNotEmpty) {
      return extractCanonicalDomain(item.serverHost);
    }

    return null;
  }

  /// Extracts a canonical registrable public domain from a URL or hostname string.
  /// Returns `null` for private IPs, localhost, internal suffixes, or invalid strings.
  static String? extractCanonicalDomain(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty || trimmed.contains(' ') || trimmed.contains('@')) {
      return null;
    }

    final lower = trimmed.toLowerCase();
    final withScheme = lower.contains('://') ? lower : 'https://$lower';
    final uri = Uri.tryParse(withScheme);
    var host = (uri?.host ?? '').trim().toLowerCase();
    if (host.endsWith('.')) {
      host = host.substring(0, host.length - 1);
    }
    if (!isSafePublicDomain(host)) return null;

    // Exact host alias normalization (e.g. login.microsoftonline.com -> microsoft.com)
    final alias = _hostAliasMap[host];
    if (alias != null) return alias;

    final stripped = _stripCommonSubdomains(host);
    final strippedAlias = _hostAliasMap[stripped];
    if (strippedAlias != null) return strippedAlias;

    final root = _extractRegistrableDomain(stripped);
    final rootAlias = _hostAliasMap[root];
    if (rootAlias != null) return rootAlias;

    return isSafePublicDomain(root) ? root : null;
  }

  /// Validates that [host] is a safe, non-private, public DNS hostname.
  static bool isSafePublicDomain(String host) {
    final h = host.trim().toLowerCase();
    if (h.isEmpty || h.length > 253) return false;
    if (h == 'localhost' || !h.contains('.') || h.contains('..')) return false;
    if (h.contains(':') || h.startsWith('[') || h.endsWith(']')) return false;

    // Reject IPv4 literals
    if (RegExp(r'^\d{1,3}(\.\d{1,3}){3}$').hasMatch(h)) return false;

    // Reject disallowed local/private/reserved TLDs
    final parts = h.split('.');
    if (parts.length < 2) return false;
    final tld = parts.last;
    if (tld.length < 2 || !RegExp(r'^[a-z]{2,24}$').hasMatch(tld)) {
      return false;
    }
    if (_disallowedTlds.contains(tld)) return false;

    // Validate each DNS label
    final labelRegex = RegExp(r'^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$');
    for (final part in parts) {
      if (!labelRegex.hasMatch(part)) return false;
    }
    return true;
  }

  /// Validates that [bytes] is a real raster icon/image within safe size limits.
  static bool isValidIconImageBytes(Uint8List bytes) {
    if (bytes.length < _minIconBytes || bytes.length > _maxIconBytes) {
      return false;
    }
    // PNG: 89 50 4E 47 0D 0A 1A 0A
    if (bytes.length >= 8 &&
        bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4E &&
        bytes[3] == 0x47 &&
        bytes[4] == 0x0D &&
        bytes[5] == 0x0A &&
        bytes[6] == 0x1A &&
        bytes[7] == 0x0A) {
      return true;
    }
    // ICO: 00 00 01 00
    if (bytes.length >= 4 &&
        bytes[0] == 0x00 &&
        bytes[1] == 0x00 &&
        bytes[2] == 0x01 &&
        bytes[3] == 0x00) {
      return true;
    }
    // JPEG: FF D8 FF
    if (bytes.length >= 3 &&
        bytes[0] == 0xFF &&
        bytes[1] == 0xD8 &&
        bytes[2] == 0xFF) {
      return true;
    }
    // GIF: GIF8
    if (bytes.length >= 4 &&
        bytes[0] == 0x47 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x38) {
      return true;
    }
    // WebP: RIFF....WEBP
    if (bytes.length >= 12 &&
        bytes[0] == 0x52 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x46 &&
        bytes[8] == 0x57 &&
        bytes[9] == 0x45 &&
        bytes[10] == 0x42 &&
        bytes[11] == 0x50) {
      return true;
    }
    return false;
  }

  /// Fetches or loads cached icon bytes for [domain].
  /// Returns `null` if unavailable, invalid, or network fetch is disallowed.
  Future<Uint8List?> getIconBytes(
    String domain, {
    bool allowNetwork = true,
  }) async {
    final normalized = extractCanonicalDomain(domain);
    if (normalized == null) return null;

    final memHit = getMemoryCached(normalized);
    if (memHit != null) return memHit;

    // 1. Check on-disk hashed cache first (works offline and under Power Saving Mode)
    final diskHit = await _readFromDiskCache(normalized);
    if (diskHit != null) {
      _putMemoryCache(normalized, diskHit);
      return diskHit;
    }

    if (!allowNetwork) return null;
    if (kIsWeb) return null;

    // Skip real network traffic during Flutter test runs unless a mock client is injected.
    if (Platform.environment.containsKey('FLUTTER_TEST') &&
        debugHttpClient == null) {
      return null;
    }

    final failedTime = _failedAt[normalized];
    if (failedTime != null &&
        debugClock().difference(failedTime) < _failureBackoff) {
      return null;
    }

    final existingFuture = _inFlight[normalized];
    if (existingFuture != null) {
      return existingFuture;
    }

    final fetchFuture = _fetchAndCache(normalized);
    _inFlight[normalized] = fetchFuture;
    try {
      return await fetchFuture;
    } finally {
      if (identical(_inFlight[normalized], fetchFuture)) {
        _inFlight.remove(normalized);
      }
    }
  }

  /// Automatically prefetches the icon for [item] (invoked on vault item save).
  Future<void> prefetchForItem(
    VaultItem item, {
    bool allowNetwork = true,
  }) async {
    final domain = extractCanonicalDomainForItem(item);
    if (domain == null) return;
    try {
      await getIconBytes(domain, allowNetwork: allowNetwork);
    } catch (e) {
      debugPrint('BrandIconService prefetch notice ($domain): $e');
    }
  }

  Future<Uint8List?> _fetchAndCache(String domain) async {
    final client = debugHttpClient ?? http.Client();
    final shouldCloseClient = debugHttpClient == null;
    final encodedDomain = Uri.encodeComponent(domain);
    final endpoints = <Uri>[
      Uri.parse('https://icons.bitwarden.net/$encodedDomain/icon.png'),
      Uri.parse('https://www.google.com/s2/favicons?domain=$encodedDomain&sz=64'),
    ];

    try {
      for (final uri in endpoints) {
        try {
          final response = await client
              .get(uri, headers: const {'Accept': 'image/png,image/*;q=0.8'})
              .timeout(_networkTimeout);
          if (response.statusCode == 200) {
            final bytes = response.bodyBytes;
            if (isValidIconImageBytes(bytes)) {
              _failedAt.remove(domain);
              _putMemoryCache(domain, bytes);
              await _writeToDiskCache(domain, bytes);
              return bytes;
            }
          }
        } catch (_) {
          // Try next endpoint in fallback chain
        }
      }
      _failedAt[domain] = debugClock();
      return null;
    } finally {
      if (shouldCloseClient) {
        client.close();
      }
    }
  }

  Future<Directory?> _getCacheDir({bool createIfMissing = true}) async {
    if (kIsWeb) return null;
    try {
      final base = debugCacheDirOverride ?? await getApplicationSupportDirectory();
      final cacheDir = debugCacheDirOverride != null
          ? base
          : Directory(p.join(base.path, 'icon_cache'));
      if (createIfMissing && !cacheDir.existsSync()) {
        await cacheDir.create(recursive: true);
      }
      return cacheDir;
    } catch (_) {
      return null;
    }
  }

  Future<Uint8List?> _readFromDiskCache(String domain) async {
    try {
      final dir = await _getCacheDir(createIfMissing: false);
      if (dir == null || !dir.existsSync()) return null;

      final hmacKey = await _getOrCreateCacheHmacKey();
      final keyedFile = File(p.join(dir.path, keyedCacheFileName(domain, hmacKey)));
      File? fileToRead = keyedFile.existsSync() ? keyedFile : null;
      var migratedFromLegacy = false;

      if (fileToRead == null) {
        final legacyFile = File(p.join(dir.path, hashedCacheFileName(domain)));
        if (legacyFile.existsSync()) {
          fileToRead = legacyFile;
          migratedFromLegacy = true;
        }
      }
      if (fileToRead == null) return null;

      final modified = fileToRead.lastModifiedSync().toUtc();
      final age = debugClock().difference(modified);
      if (age > cacheTtl) {
        try {
          await fileToRead.delete();
        } catch (_) {}
        return null;
      }

      final bytes = await fileToRead.readAsBytes();
      if (!isValidIconImageBytes(bytes)) {
        try {
          await fileToRead.delete();
        } catch (_) {}
        return null;
      }

      if (migratedFromLegacy) {
        try {
          final targetPath = p.join(dir.path, keyedCacheFileName(domain, hmacKey));
          final tmpFile = File('$targetPath.tmp');
          tmpFile.writeAsBytesSync(bytes, flush: true);
          tmpFile.renameSync(targetPath);
          fileToRead.deleteSync();
        } catch (_) {}
      }
      return bytes;
    } catch (_) {
      return null;
    }
  }

  Future<void> _writeToDiskCache(String domain, Uint8List bytes) async {
    try {
      final dir = await _getCacheDir(createIfMissing: true);
      if (dir == null) return;
      final hmacKey = await _getOrCreateCacheHmacKey();
      final targetPath = p.join(dir.path, keyedCacheFileName(domain, hmacKey));
      final tmpFile = File('$targetPath.tmp');
      await tmpFile.writeAsBytes(bytes, flush: true);
      await tmpFile.rename(targetPath);
    } catch (e) {
      debugPrint('BrandIconService disk write notice: $e');
    }
  }

  void _putMemoryCache(String domain, Uint8List bytes) {
    _memoryCache.remove(domain);
    _memoryCache[domain] = bytes;
    _trimMemoryCache();
  }

  void _trimMemoryCache() {
    final limit = _maxMemoryEntries;
    while (_memoryCache.length > limit) {
      _memoryCache.remove(_memoryCache.keys.first);
    }
  }

  static String? _extractDomainOrKnownBrand(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;

    // 1. Direct URL or domain
    final directDomain = extractCanonicalDomain(trimmed);
    if (directDomain != null) return directDomain;

    // 2. Exact brand dictionary lookup
    final lower = trimmed.toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
    final exactBrand = _brandToDomain[lower];
    if (exactBrand != null) return exactBrand;

    // 3. Multi-word prefix/token match (e.g. "Instagram Kişisel", "GitHub Work", "OpenAI API Key")
    for (final entry in _multiWordBrands) {
      if (lower == entry.$1 ||
          lower.startsWith('${entry.$1} ') ||
          lower.contains(' ${entry.$1} ') ||
          lower.endsWith(' ${entry.$1}')) {
        return entry.$2;
      }
    }

    final tokens = lower
        .split(RegExp(r'[\s\-_/:()\[\]|]+'))
        .where((t) => t.isNotEmpty)
        .toList();
    for (final tok in tokens) {
      final tokDomain = _brandToDomain[tok];
      if (tokDomain != null) return tokDomain;
      if (tok.contains('.')) {
        final embeddedDomain = extractCanonicalDomain(tok);
        if (embeddedDomain != null) return embeddedDomain;
      }
    }

    return null;
  }

  static String _stripCommonSubdomains(String host) {
    final parts = host.split('.').where((p) => p.isNotEmpty).toList();
    while (parts.length > 2 && _commonSubdomains.contains(parts.first)) {
      parts.removeAt(0);
    }
    return parts.join('.');
  }

  static String _extractRegistrableDomain(String host) {
    final parts = host.split('.').where((p) => p.isNotEmpty).toList();
    if (parts.length <= 2) return host;
    final lastTwo = '${parts[parts.length - 2]}.${parts.last}';
    if (_multiPartPublicSuffixes.contains(lastTwo) && parts.length >= 3) {
      return '${parts[parts.length - 3]}.$lastTwo';
    }
    return lastTwo;
  }

  static const Set<String> _disallowedTlds = {
    'local',
    'internal',
    'lan',
    'corp',
    'home',
    'arpa',
    'test',
    'invalid',
    'example',
    'localhost',
    'localdomain',
  };

  static const Set<String> _commonSubdomains = {
    'www',
    'm',
    'mobile',
    'login',
    'signin',
    'sign-in',
    'auth',
    'auth0',
    'accounts',
    'account',
    'sso',
    'id',
    'identity',
    'my',
    'app',
    'web',
    'portal',
    'dash',
    'dashboard',
    'mail',
    'cloud',
    'vault',
    'store',
    'hub',
    'giris',
    'console',
    'admin',
    'secure',
    'oauth',
  };

  static const Set<String> _multiPartPublicSuffixes = {
    'com.tr',
    'org.tr',
    'net.tr',
    'gov.tr',
    'edu.tr',
    'bel.tr',
    'k12.tr',
    'co.uk',
    'org.uk',
    'ac.uk',
    'gov.uk',
    'com.au',
    'net.au',
    'org.au',
    'co.jp',
    'ne.jp',
    'or.jp',
    'com.br',
    'com.mx',
    'com.cn',
    'co.in',
    'co.kr',
    'co.za',
    'co.nz',
    'com.sg',
    'com.hk',
    'com.tw',
  };

  static const Map<String, String> _hostAliasMap = {
    'login.microsoftonline.com': 'microsoft.com',
    'microsoftonline.com': 'microsoft.com',
    'login.live.com': 'microsoft.com',
    'live.com': 'microsoft.com',
    'outlook.live.com': 'microsoft.com',
    'accounts.google.com': 'google.com',
    'gmail.com': 'google.com',
    'discordapp.com': 'discord.com',
    'twitter.com': 'x.com',
    'icloud.com': 'apple.com',
    'id.apple.com': 'apple.com',
    'protonmail.com': 'proton.me',
    'chatgpt.com': 'openai.com',
    'auth0.openai.com': 'openai.com',
    'sonyentertainmentnetwork.com': 'playstation.com',
    'giris.turkiye.gov.tr': 'turkiye.gov.tr',
  };

  static const List<(String, String)> _multiWordBrands = [
    ('epic games', 'epicgames.com'),
    ('riot games', 'riotgames.com'),
    ('electronic arts', 'ea.com'),
    ('amazon web services', 'aws.amazon.com'),
    ('microsoft azure', 'azure.microsoft.com'),
    ('google cloud', 'cloud.google.com'),
    ('garanti bbva', 'garantibbva.com.tr'),
    ('iş bankası', 'isbank.com.tr'),
    ('is bankasi', 'isbank.com.tr'),
    ('yapı kredi', 'yapikredi.com.tr'),
    ('yapi kredi', 'yapikredi.com.tr'),
    ('ziraat bankası', 'ziraatbank.com.tr'),
    ('ziraat bankasi', 'ziraatbank.com.tr'),
    ('türk telekom', 'turktelekom.com.tr'),
    ('turk telekom', 'turktelekom.com.tr'),
    ('e-devlet', 'turkiye.gov.tr'),
    ('e devlet', 'turkiye.gov.tr'),
  ];

  static const Map<String, String> _brandToDomain = {
    'instagram': 'instagram.com',
    'github': 'github.com',
    'gitlab': 'gitlab.com',
    'bitbucket': 'bitbucket.org',
    'google': 'google.com',
    'gmail': 'google.com',
    'youtube': 'youtube.com',
    'microsoft': 'microsoft.com',
    'outlook': 'microsoft.com',
    'office365': 'microsoft.com',
    'azure': 'azure.microsoft.com',
    'xbox': 'xbox.com',
    'apple': 'apple.com',
    'icloud': 'apple.com',
    'discord': 'discord.com',
    'twitter': 'x.com',
    'facebook': 'facebook.com',
    'meta': 'meta.com',
    'whatsapp': 'whatsapp.com',
    'linkedin': 'linkedin.com',
    'reddit': 'reddit.com',
    'amazon': 'amazon.com',
    'aws': 'aws.amazon.com',
    'netflix': 'netflix.com',
    'spotify': 'spotify.com',
    'steam': 'steampowered.com',
    'twitch': 'twitch.tv',
    'paypal': 'paypal.com',
    'stripe': 'stripe.com',
    'binance': 'binance.com',
    'coinbase': 'coinbase.com',
    'kraken': 'kraken.com',
    'cloudflare': 'cloudflare.com',
    'digitalocean': 'digitalocean.com',
    'vercel': 'vercel.com',
    'supabase': 'supabase.com',
    'slack': 'slack.com',
    'notion': 'notion.so',
    'figma': 'figma.com',
    'dropbox': 'dropbox.com',
    'adobe': 'adobe.com',
    'openai': 'openai.com',
    'chatgpt': 'openai.com',
    'anthropic': 'anthropic.com',
    'claude': 'claude.ai',
    'tiktok': 'tiktok.com',
    'snapchat': 'snapchat.com',
    'pinterest': 'pinterest.com',
    'telegram': 'telegram.org',
    'ebay': 'ebay.com',
    'bitwarden': 'bitwarden.com',
    'proton': 'proton.me',
    'protonmail': 'proton.me',
    'yahoo': 'yahoo.com',
    'zoom': 'zoom.us',
    'shopify': 'shopify.com',
    'wordpress': 'wordpress.com',
    'docker': 'docker.com',
    'npm': 'npmjs.com',
    'heroku': 'heroku.com',
    'netlify': 'netlify.com',
    'oracle': 'oracle.com',
    'playstation': 'playstation.com',
    'sony': 'sony.com',
    'nintendo': 'nintendo.com',
    'ubisoft': 'ubisoft.com',
    'blizzard': 'blizzard.com',
    'battlenet': 'blizzard.com',
    'airbnb': 'airbnb.com',
    'uber': 'uber.com',
    'booking': 'booking.com',
    'udemy': 'udemy.com',
    'trendyol': 'trendyol.com',
    'hepsiburada': 'hepsiburada.com',
    'sahibinden': 'sahibinden.com',
    'getir': 'getir.com',
    'yemeksepeti': 'yemeksepeti.com',
    'edevlet': 'turkiye.gov.tr',
    'garanti': 'garantibbva.com.tr',
    'isbank': 'isbank.com.tr',
    'akbank': 'akbank.com',
    'yapikredi': 'yapikredi.com.tr',
    'ziraat': 'ziraatbank.com.tr',
    'enpara': 'qnbfinansbank.enpara.com',
    'papara': 'papara.com',
    'turkcell': 'turkcell.com.tr',
    'vodafone': 'vodafone.com.tr',
  };
}
