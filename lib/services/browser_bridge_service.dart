import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:uuid/uuid.dart';
import 'package:multipad/constants.dart';
import 'package:multipad/models/vault_item.dart';
import 'package:multipad/services/crypto_service.dart';
import 'package:multipad/services/extension_installer_service.dart';
import 'package:multipad/services/totp_service.dart';

/// Local authenticated loopback HTTP bridge service connecting desktop browser
/// extensions (Chrome, Firefox, Edge) to the running MultiPad vault.
///
/// Binds strictly to 127.0.0.1 (default port: 48292).
class BrowserBridgeService with ChangeNotifier {
  static const int defaultPort = 48292;
  static const String currentVersion = AppConstants.appVersion;
  static const int maxBodyBytes = 256 * 1024; // 256 KB max payload
  static const String pairingTokenStorageKey =
      'multipad_browser_pairing_token_v1';

  // Singleton reference
  static BrowserBridgeService? instance;

  final bool Function() isUnlocked;
  final bool Function()? isDuressMode;
  final List<VaultItem> Function() getItems;
  final Future<void> Function(VaultItem item)? onSaveItem;
  final Future<bool> Function(VaultItem existing, String newPassword)?
      onConfirmCredentialUpdate;
  final void Function(Map<String, dynamic> data)? onCredentialCaptured;
  final Future<bool> Function(String code)? onPairingApproval;
  final FlutterSecureStorage _secureStorage;
  final String? Function()? _xpiPathProvider;

  HttpServer? _server;
  StreamSubscription<HttpRequest>? _subscription;
  String _pairingToken;
  String _pairingCode;
  String _duressPairingToken;
  String _duressPairingCode;
  bool _hasExplicitInitialToken;
  bool _tokenLoadedFromStorage = false;
  bool _storageAvailable = true;
  String? _pendingPersistToken;
  bool _persistInFlight = false;
  Future<void>? _persistFuture;
  String? _lastError;
  final Set<String> _pairedOrigins = <String>{};
  int _pairedAnonymousCount = 0;
  DateTime? _lastPairedAt;
  DateTime? _autoPairExpiresAt;
  bool _autoPairConsumed = false;
  int _pairFailedAttempts = 0;
  int _pairLockoutStreak = 0;
  DateTime? _pairLockoutUntil;
  Future<void> _pairGate = Future.value();

  static const int maxPairFailedAttempts = 5;

  BrowserBridgeService({
    required this.isUnlocked,
    this.isDuressMode,
    required this.getItems,
    this.onSaveItem,
    this.onConfirmCredentialUpdate,
    this.onCredentialCaptured,
    this.onPairingApproval,
    String? initialToken,
    String? initialPairingCode,
    FlutterSecureStorage? secureStorage,
    String? Function()? xpiPathProvider,
  })  : _secureStorage = secureStorage ??
            const FlutterSecureStorage(
              aOptions: AndroidOptions(encryptedSharedPreferences: true),
              mOptions: MacOsOptions(useDataProtectionKeyChain: false),
              wOptions: WindowsOptions(useBackwardCompatibility: true),
            ),
        _xpiPathProvider = xpiPathProvider,
        _pairingToken = initialToken ?? const Uuid().v4(),
        _pairingCode = initialPairingCode ?? _generatePairingCode(),
        _duressPairingToken = const Uuid().v4(),
        _duressPairingCode = _generatePairingCode(),
        _hasExplicitInitialToken = initialToken != null {
    instance ??= this;
  }

  static String _generatePairingCode() {
    final rng = Random.secure();
    return (100000 + rng.nextInt(900000)).toString();
  }

  bool get _inDuressMode => isDuressMode?.call() ?? false;
  bool get isRunning => _server != null;
  bool get isPortBound => _server != null;
  int get port => _server?.port ?? 0;
  int get boundPort => _server?.port ?? 0;
  String get pairingToken => _inDuressMode ? _duressPairingToken : _pairingToken;
  String get pairingCode => _inDuressMode ? _duressPairingCode : _pairingCode;
  String get baseUrl => 'http://127.0.0.1:$port';
  String? get lastError => _lastError;
  int get pairedExtensionCount => _pairedOrigins.length + _pairedAnonymousCount;
  DateTime? get lastPairedAt => _lastPairedAt;
  bool get isAutoPairArmed =>
      _autoPairExpiresAt != null &&
      !_autoPairConsumed &&
      DateTime.now().toUtc().isBefore(_autoPairExpiresAt!);

  /// Arms a short-lived, single-use desktop-triggered auto-pairing window.
  void armAutoPairing({Duration ttl = const Duration(minutes: 2)}) {
    _autoPairExpiresAt = DateTime.now().toUtc().add(ttl);
    _autoPairConsumed = false;
    notifyListeners();
  }

  /// Disarms any active auto-pairing window.
  void disarmAutoPairing() {
    _autoPairExpiresAt = null;
    _autoPairConsumed = false;
    notifyListeners();
  }

  /// Loads persisted pairing token from secure storage or persists the current
  /// one if none is stored yet. Falls back safely to in-memory token when
  /// secure storage is unavailable (e.g., pure-Dart tests).
  Future<String> getOrCreatePairingToken() async {
    if (_hasExplicitInitialToken || _tokenLoadedFromStorage) {
      return _pairingToken;
    }
    if (_storageAvailable) {
      try {
        final stored = await _secureStorage.read(key: pairingTokenStorageKey);
        if (stored != null && stored.trim().isNotEmpty) {
          _pairingToken = stored.trim();
          _tokenLoadedFromStorage = true;
          notifyListeners();
          return _pairingToken;
        }
        await _secureStorage.write(
          key: pairingTokenStorageKey,
          value: _pairingToken,
        );
        _tokenLoadedFromStorage = true;
        return _pairingToken;
      } catch (_) {
        _storageAvailable = false;
      }
    }
    _tokenLoadedFromStorage = true;
    return _pairingToken;
  }

  void _persistTokenAsync(String token) {
    if (!_storageAvailable) return;
    _pendingPersistToken = token;
    if (_persistInFlight) return;
    _persistInFlight = true;
    _persistFuture = Future<void>.microtask(() async {
      try {
        while (_storageAvailable && _pendingPersistToken != null) {
          final toWrite = _pendingPersistToken!;
          _pendingPersistToken = null;
          await _secureStorage.write(
            key: pairingTokenStorageKey,
            value: toWrite,
          );
        }
      } catch (_) {
        _storageAvailable = false;
        _pendingPersistToken = null;
      } finally {
        _persistInFlight = false;
        _persistFuture = null;
      }
    });
  }

  /// Waits for any in-flight async pairing-token persistence write to finish.
  @visibleForTesting
  Future<void> flushTokenPersistenceForTest() async {
    while (_persistFuture != null) {
      await _persistFuture;
    }
  }

  void _recordPairing(String origin) {
    final clean = origin.trim();
    if (clean.isNotEmpty) {
      _pairedOrigins.add(clean);
    } else {
      _pairedAnonymousCount++;
    }
    _lastPairedAt = DateTime.now().toUtc();
    notifyListeners();
  }

  /// Invalidates any ephemeral duress-session pairing token and PIN.
  void resetDuressSession() {
    _duressPairingToken = const Uuid().v4();
    _duressPairingCode = _generatePairingCode();
    notifyListeners();
  }

  /// Generates a fresh pairing token and code and returns the token.
  /// While in duress mode, only rotates the ephemeral in-memory duress token/PIN
  /// so the real vault's persisted extension pairing token is never mutated or leaked.
  String rotatePairingToken() {
    if (_inDuressMode) {
      _duressPairingToken = const Uuid().v4();
      _duressPairingCode = _generatePairingCode();
      notifyListeners();
      return _duressPairingToken;
    }
    _pairingToken = const Uuid().v4();
    _pairingCode = _generatePairingCode();
    _hasExplicitInitialToken = false;
    _tokenLoadedFromStorage = true;
    _autoPairExpiresAt = null;
    _autoPairConsumed = false;
    _pairFailedAttempts = 0;
    _pairLockoutStreak = 0;
    _pairLockoutUntil = null;
    _pairedOrigins.clear();
    _pairedAnonymousCount = 0;
    _persistTokenAsync(_pairingToken);
    notifyListeners();
    return _pairingToken;
  }

  /// Generates a fresh pairing verification code and returns it.
  String rotatePairingCode() {
    if (_inDuressMode) {
      _duressPairingCode = _generatePairingCode();
      notifyListeners();
      return _duressPairingCode;
    }
    _pairingCode = _generatePairingCode();
    notifyListeners();
    return _pairingCode;
  }

  /// Explicitly sets the pairing code (e.g. user-defined or for testing).
  void setPairingCode(String code) {
    _pairingCode = code;
    notifyListeners();
  }

  /// Extracts canonical hostname from a raw URL or hostname string,
  /// lowercased and stripped of port, query, path, and IPv6 brackets.
  static String _extractDomain(String rawUrl) {
    final trimmed = rawUrl.trim();
    if (trimmed.isEmpty) return '';

    // Generic schemes with no host
    if (trimmed == 'http://' ||
        trimmed == 'https://' ||
        trimmed == 'http:' ||
        trimmed == 'https:') {
      return '';
    }

    var urlToParse = trimmed;
    if (!urlToParse.contains('://')) {
      var candidateIp = trimmed;
      if (candidateIp.startsWith('[') && candidateIp.endsWith(']')) {
        candidateIp = candidateIp.substring(1, candidateIp.length - 1);
      }
      if (InternetAddress.tryParse(candidateIp) != null) {
        return candidateIp.toLowerCase();
      }
      urlToParse = 'http://$urlToParse';
    }

    final parsed = Uri.tryParse(urlToParse);
    if (parsed == null || parsed.host.isEmpty) {
      return '';
    }

    var host = parsed.host.toLowerCase().trim();
    if (host.startsWith('[') && host.endsWith(']')) {
      host = host.substring(1, host.length - 1);
    }
    while (host.endsWith('.')) {
      host = host.substring(0, host.length - 1);
    }
    return host;
  }

  /// Exposes canonical domain extraction for URL strings.
  static String extractDomain(String rawUrl) => _extractDomain(rawUrl);

  /// Comprehensive set of multi-part public suffixes (ccTLDs and multi-tenant hosting platforms).
  static const Set<String> _multiPartSuffixes = {
    // United Kingdom (.uk)
    'co.uk', 'org.uk', 'me.uk', 'net.uk', 'ltd.uk', 'plc.uk', 'ac.uk', 'sch.uk', 'gov.uk', 'nhs.uk', 'police.uk',
    // Australia (.au)
    'com.au', 'net.au', 'org.au', 'edu.au', 'gov.au', 'asn.au', 'id.au',
    // New Zealand (.nz)
    'co.nz', 'net.nz', 'org.nz', 'govt.nz', 'ac.nz', 'school.nz', 'geek.nz',
    // Japan (.jp)
    'co.jp', 'ne.jp', 'or.jp', 'ac.jp', 'ed.jp', 'go.jp', 'gr.jp', 'lg.jp',
    // Brazil (.br)
    'com.br', 'net.br', 'org.br', 'gov.br', 'edu.br', 'mil.br', 'art.br',
    // Turkey (.tr)
    'com.tr', 'net.tr', 'org.tr', 'edu.tr', 'gov.tr', 'bel.tr', 'gen.tr', 'biz.tr', 'info.tr', 'av.tr', 'dr.tr', 'pol.tr', 'k12.tr', 'tsk.tr', 'mil.tr', 'kep.tr', 'name.tr', 'web.tr', 'tel.tr', 'tv.tr', 'bbs.tr', 'nom.tr',
    // India (.in)
    'co.in', 'net.in', 'org.in', 'gen.in', 'firm.in', 'ind.in', 'ac.in', 'edu.in', 'res.in', 'gov.in', 'mil.in',
    // South Africa (.za)
    'co.za', 'org.za', 'net.za', 'web.za', 'gov.za', 'ac.za', 'edu.za',
    // Canada (.ca)
    'gc.ca', 'ab.ca', 'bc.ca', 'mb.ca', 'nb.ca', 'nl.ca', 'ns.ca', 'nt.ca', 'nu.ca', 'on.ca', 'pe.ca', 'qc.ca', 'sk.ca', 'yk.ca',
    // United States (.us)
    'fed.us', 'dni.us',
    // Europe & Russia
    'com.es', 'nom.es', 'org.es', 'gob.es', 'edu.es',
    'com.pt', 'org.pt', 'gov.pt', 'edu.pt',
    'com.pl', 'net.pl', 'org.pl', 'gov.pl', 'edu.pl',
    'com.ru', 'net.ru', 'org.ru', 'pp.ru',
    'com.ua', 'net.ua', 'org.ua', 'gov.ua', 'edu.ua', 'in.ua', 'kiev.ua', 'kyiv.ua',
    'com.gr', 'net.gr', 'org.gr', 'edu.gr', 'gov.gr',
    'com.ro', 'org.ro', 'tm.ro', 'nt.ro', 'nom.ro', 'info.ro', 'rec.ro', 'arts.ro', 'firm.ro', 'store.ro', 'www.ro',
    'com.hr', 'from.hr', 'iz.hr', 'name.hr',
    'com.cy', 'net.cy', 'org.cy', 'gov.cy', 'ac.cy',
    'com.mt', 'org.mt', 'net.mt', 'edu.mt',
    'or.at', 'co.at', 'gv.at', 'ac.at',
    'asso.fr', 'nom.fr', 'prd.fr', 'tm.fr', 'gouv.fr',
    'edu.it', 'gov.it',
    'co.je', 'co.gg', 'co.im', 'org.im',
    'eu.org', 'uk.com', 'us.com', 'de.com', 'gb.net', 'uk.net',
    // Israel (.il)
    'co.il', 'org.il', 'net.il', 'ac.il', 'gov.il', 'muni.il', 'idf.il',
    // Middle East & Africa
    'co.ae', 'net.ae', 'org.ae', 'gov.ae', 'ac.ae', 'sch.ae',
    'com.sa', 'net.sa', 'org.sa', 'gov.sa', 'edu.sa', 'med.sa',
    'com.eg', 'edu.eg', 'eun.eg', 'gov.eg', 'mil.eg', 'name.eg', 'net.eg', 'org.eg', 'sci.eg',
    'co.ma', 'net.ma', 'gov.ma', 'org.ma', 'ac.ma',
    'com.tn', 'net.tn', 'org.tn', 'gov.tn', 'ind.tn',
    'com.lb', 'net.lb', 'org.lb', 'gov.lb', 'edu.lb',
    'com.jo', 'net.jo', 'org.jo', 'gov.jo', 'edu.jo',
    'com.kw', 'net.kw', 'org.kw', 'gov.kw', 'edu.kw',
    'com.qa', 'net.qa', 'org.qa', 'gov.qa', 'edu.qa',
    'com.bh', 'net.bh', 'org.bh', 'gov.bh', 'edu.bh',
    'com.om', 'co.om', 'net.om', 'org.om', 'gov.om', 'edu.om',
    'com.ng', 'org.ng', 'gov.ng', 'edu.ng', 'net.ng',
    'co.ke', 'or.ke', 'ne.ke', 'go.ke', 'ac.ke', 'sc.ke',
    'co.tz', 'or.tz', 'go.tz', 'ac.tz',
    'co.ug', 'or.ug', 'go.ug', 'ac.ug',
    'co.zw', 'org.zw', 'gov.zw', 'ac.zw',
    // Asia-Pacific
    'co.kr', 'ne.kr', 'or.kr', 're.kr', 'pe.kr', 'go.kr', 'mil.kr', 'ac.kr',
    'com.sg', 'net.sg', 'org.sg', 'gov.sg', 'edu.sg', 'per.sg',
    'com.hk', 'net.hk', 'org.hk', 'gov.hk', 'edu.hk', 'idv.hk',
    'com.tw', 'org.tw', 'net.tw', 'gov.tw', 'edu.tw', 'idv.tw',
    'com.my', 'net.my', 'org.my', 'gov.my', 'edu.my', 'mil.my',
    'co.id', 'or.id', 'ac.id', 'go.id', 'web.id', 'my.id', 'biz.id', 'sch.id',
    'com.vn', 'net.vn', 'org.vn', 'gov.vn', 'edu.vn', 'biz.vn', 'info.vn',
    'co.th', 'or.th', 'ac.th', 'go.th', 'in.th', 'mi.th', 'net.th',
    'com.ph', 'net.ph', 'org.ph', 'gov.ph', 'edu.ph',
    'com.cn', 'net.cn', 'org.cn', 'gov.cn', 'edu.cn',
    'com.pk', 'net.pk', 'org.pk', 'gov.pk', 'edu.pk',
    'com.bd', 'net.bd', 'org.bd', 'gov.bd', 'edu.bd', 'ac.bd',
    // Latin America
    'com.mx', 'net.mx', 'org.mx', 'edu.mx', 'gob.mx',
    'com.ar', 'net.ar', 'org.ar', 'gob.ar', 'edu.ar',
    'com.co', 'net.co', 'nom.co', 'org.co', 'gov.co', 'edu.co',
    'com.pe', 'net.pe', 'org.pe', 'gob.pe', 'edu.pe',
    'com.ve', 'net.ve', 'org.ve', 'gob.ve', 'edu.ve',
    'com.ec', 'net.ec', 'org.ec', 'gob.ec', 'edu.ec',
    'com.uy', 'net.uy', 'org.uy', 'gub.uy', 'edu.uy',
    'com.py', 'net.py', 'org.py', 'gov.py', 'edu.py',
    'com.bo', 'net.bo', 'org.bo', 'gob.bo', 'edu.bo',
    'com.do', 'net.do', 'org.do', 'gob.do', 'edu.do',
    'com.gt', 'net.gt', 'org.gt', 'gob.gt', 'edu.gt',
    'com.pa', 'net.pa', 'org.pa', 'gob.pa', 'edu.pa',
    'co.cr', 'or.cr', 'go.cr', 'ac.cr', 'ed.cr',
    // Shared Developer & Multi-Tenant Platforms (PSL Private Domains)
    'github.io', 'gitlab.io', 'bitbucket.io', 'pages.dev', 'workers.dev', 'r2.dev',
    'vercel.app', 'now.sh', 'netlify.app', 'netlify.com', 'web.app', 'firebaseapp.com',
    'firebaseio.com', 'herokuapp.com', 'herokudns.com', 'azurewebsites.net',
    'azurestaticapps.net', 'azureedge.net', 'blob.core.windows.net', 'cloudapp.azure.com',
    'cloudfront.net', 's3.amazonaws.com', 'elb.amazonaws.com', 'compute.amazonaws.com',
    'appspot.com', 'run.app', 'cloudfunctions.net', 'storage.googleapis.com',
    'myshopify.com', 'wordpress.com', 'blogspot.com', 'fastly.net', 'fly.dev',
    'onrender.com', 'render.com', 'glitch.me', 'supabase.co', 'railway.app',
    'deno.dev', 'replit.dev', 'replit.app', 'repl.co', 'surge.sh', 'ngrok.io',
    'ngrok-free.app', 'trycloudflare.com', 'digitaloceanspaces.com', 'ondigitalocean.app',
    'sourceforge.io', 'readthedocs.io', 'notion.site', 'webflow.io', 'wixsite.com',
    'squarespace.com', 'tumblr.com', 'substack.com', 'duckdns.org', 'ddns.net',
  };

  /// Matches dynamic regional multi-tenant suffixes in the Public Suffix List
  /// (e.g., `s3.us-east-1.amazonaws.com`, `execute-api.eu-west-1.amazonaws.com`, `blogspot.co.uk`).
  static int _dynamicPublicSuffixLength(List<String> labels) {
    final len = labels.length;
    if (len >= 4 &&
        labels[len - 2] == 'amazonaws' &&
        labels[len - 1] == 'com') {
      final service = labels[len - 4];
      if (service == 's3' ||
          service == 'execute-api' ||
          service == 's3-website' ||
          service == 's3-accelerate' ||
          service == 'elasticbeanstalk') {
        return 4;
      }
    }
    if (len >= 3 &&
        labels[len - 2] == 'amazonaws' &&
        labels[len - 1] == 'com' &&
        (labels[len - 3].startsWith('s3-') ||
            labels[len - 3].startsWith('s3.'))) {
      return 3;
    }
    if (len >= 3 && labels[len - 3] == 'blogspot' && labels[len - 1].length == 2) {
      return 3;
    }
    if (len >= 2 && labels[len - 2] == 'blogspot' && labels[len - 1].length == 2) {
      return 2;
    }
    return 0;
  }

  /// Extracts the effective Top-Level Domain plus one label (eTLD+1 / root domain).
  ///
  /// Examples:
  /// - `login.uber.com` -> `uber.com`
  /// - `auth.github.com` -> `github.com`
  /// - `login.amazon.co.uk` -> `amazon.co.uk`
  /// - `myuser.github.io` -> `myuser.github.io`
  /// - `127.0.0.1` -> `127.0.0.1`
  /// - `localhost` -> `localhost`
  /// - `co.uk` -> `""` (public suffix itself cannot be an eTLD+1)
  static String extractETldPlusOne(String rawUrlOrHost) {
    final host = _extractDomain(rawUrlOrHost);
    if (host.isEmpty) return '';

    // 1. IP address check: IP addresses do not have TLDs
    if (InternetAddress.tryParse(host) != null) {
      return host;
    }

    // 2. Single label host (e.g. localhost)
    if (!host.contains('.')) {
      if (host == 'localhost') return host;
      return '';
    }

    final labels = host.split('.');
    if (labels.length <= 1) return host;

    int suffixLength = _dynamicPublicSuffixLength(labels);
    if (suffixLength == 0) {
      suffixLength = 1;

      // Check 3-part suffix candidate (if host has >= 3 labels)
      if (labels.length >= 3) {
        final candidate3 = labels.sublist(labels.length - 3).join('.');
        if (_multiPartSuffixes.contains(candidate3)) {
          suffixLength = 3;
        }
      }

      // Check 2-part suffix candidate (if host has >= 2 labels and not already matched)
      if (suffixLength == 1 && labels.length >= 2) {
        final candidate2 = labels.sublist(labels.length - 2).join('.');
        if (_multiPartSuffixes.contains(candidate2)) {
          suffixLength = 2;
        }
      }
    }

    // If host is equal to or shorter than the public suffix itself, it is not an eTLD+1
    if (labels.length < suffixLength + 1) {
      return '';
    }

    return labels.sublist(labels.length - (suffixLength + 1)).join('.');
  }

  /// Extracts explicit URI scheme (lowercased), or `null` for schemeless host strings.
  static String? _extractScheme(String rawUrl) {
    final trimmed = rawUrl.trim().toLowerCase();
    final idx = trimmed.indexOf('://');
    if (idx <= 0) return null;
    return trimmed.substring(0, idx);
  }

  static bool _isLoopbackHost(String host) {
    final h = host.toLowerCase();
    return h == 'localhost' || h == '127.0.0.1' || h == '::1';
  }

  /// Determines whether [queryUrlOrHost] matches [siteUrlOrHost] using strict canonical
  /// host matching, scheme downgrade protection (blocks HTTPS -> HTTP downgrade on non-loopback hosts),
  /// subdomain inheritance, and eTLD+1 root domain equivalence.
  static bool isDomainMatch(String queryUrlOrHost, String siteUrlOrHost) {
    final queryScheme = _extractScheme(queryUrlOrHost);
    final siteScheme = _extractScheme(siteUrlOrHost);

    // Reject non-HTTP(S) schemes when explicitly present
    if (queryScheme != null && queryScheme != 'http' && queryScheme != 'https') {
      return false;
    }
    if (siteScheme != null && siteScheme != 'http' && siteScheme != 'https') {
      return false;
    }

    final queryHost = _extractDomain(queryUrlOrHost);
    final siteHost = _extractDomain(siteUrlOrHost);

    if (queryHost.isEmpty || siteHost.isEmpty) return false;

    // Prevent HTTPS -> HTTP credential & TOTP downgrade on non-loopback hosts:
    // If the active page is plaintext HTTP, ONLY match credentials explicitly saved as http://.
    if (queryScheme == 'http' &&
        !_isLoopbackHost(queryHost) &&
        siteScheme != 'http') {
      return false;
    }

    // 1. Exact canonical host match
    if (queryHost == siteHost) return true;

    // 2. Query is direct or nested subdomain of site (e.g. auth.github.com on github.com)
    if (siteHost.contains('.') && queryHost.endsWith('.$siteHost')) {
      return true;
    }

    // 3. Site is direct or nested subdomain of query (e.g. user visits github.com, vault has auth.github.com)
    if (queryHost.contains('.') && siteHost.endsWith('.$queryHost')) {
      final queryRoot = extractETldPlusOne(queryHost);
      if (queryRoot.isNotEmpty && queryHost == queryRoot) {
        return true;
      }
    }

    // 4. eTLD+1 Root Domain Equivalence (e.g. login.uber.com and riders.uber.com)
    final queryRoot = extractETldPlusOne(queryHost);
    final siteRoot = extractETldPlusOne(siteHost);

    if (queryRoot.isNotEmpty && siteRoot.isNotEmpty && queryRoot == siteRoot) {
      return true;
    }

    return false;
  }

  /// Calculates match priority score for sorting:
  /// 0: Exact host match
  /// 1: Query is subdomain of siteHost
  /// 2: SiteHost is subdomain of queryHost
  /// 3: Same eTLD+1 root domain (sister subdomains)
  static int matchPriority(String queryHost, String siteHost) {
    final qHost = _extractDomain(queryHost);
    final sHost = _extractDomain(siteHost);
    if (qHost == sHost) return 0;
    if (sHost.contains('.') && qHost.endsWith('.$sHost')) return 1;
    if (qHost.contains('.') && sHost.endsWith('.$qHost')) return 2;
    return 3;
  }

  /// Starts the loopback bridge server on the specified port.
  /// Rejects non-loopback bindings for security.
  Future<void> start({
    int port = defaultPort,
    InternetAddress? address,
  }) async {
    if (_server != null) return;

    final targetAddress = address ?? InternetAddress.loopbackIPv4;
    if (!targetAddress.isLoopback) {
      throw ArgumentError(
        'BrowserBridgeService must strictly bind to loopback address (127.0.0.1).',
      );
    }

    await getOrCreatePairingToken();

    instance = this;
    try {
      _server = await HttpServer.bind(targetAddress, port);
      _lastError = null;
      _subscription = _server!.listen(_handleHttpRequest);
      notifyListeners();
    } on SocketException catch (e) {
      _server = null;
      _lastError = 'Failed to bind ${targetAddress.address}:$port (${e.message})';
      notifyListeners();
      rethrow;
    } catch (e) {
      _server = null;
      _lastError = e.toString();
      notifyListeners();
      rethrow;
    }
  }

  /// Stops the bridge server and cleans up resources.
  Future<void> stop() async {
    await _subscription?.cancel();
    _subscription = null;
    await _server?.close(force: true);
    _server = null;
    notifyListeners();
  }

  /// Internal HTTP request handler.
  Future<void> _handleHttpRequest(HttpRequest request) async {
    final response = request.response;

    try {
      // Apply CORS headers for extension compatibility
      response.headers.set('Access-Control-Allow-Origin', '*');
      response.headers.set('Access-Control-Allow-Methods', 'GET, POST, OPTIONS');
      response.headers.set(
        'Access-Control-Allow-Headers',
        'Origin, Content-Type, Authorization, Accept',
      );

      // 1. Host header validation (DNS Rebinding protection)
      // Only accept 127.0.0.1:port or localhost:port matching the bound port
      final hostHeader = (request.headers.value('host') ?? '').toLowerCase().trim();
      final boundPort = _server?.port ?? defaultPort;
      final allowedHosts = <String>{
        '127.0.0.1:$boundPort',
        'localhost:$boundPort',
      };
      if (hostHeader.isEmpty || !allowedHosts.contains(hostHeader)) {
        response.statusCode = HttpStatus.forbidden;
        response.headers.contentType = ContentType.json;
        response.write(jsonEncode({'error': 'Forbidden host'}));
        await response.close();
        return;
      }

      if (request.method == 'OPTIONS') {
        response.statusCode = HttpStatus.ok;
        await response.close();
        return;
      }

      // 2. Origin header security enforcement
      final origin = request.headers.value('origin') ?? request.headers.value('Origin') ?? '';
      final hasValidExtensionOrigin = origin.startsWith('chrome-extension://') ||
          origin.startsWith('moz-extension://') ||
          origin.startsWith('extension://');

      if (origin.isNotEmpty && !hasValidExtensionOrigin) {
        response.statusCode = HttpStatus.forbidden;
        response.headers.contentType = ContentType.json;
        response.write(jsonEncode({'error': 'Forbidden origin'}));
        await response.close();
        return;
      }

      // 3. Read request body with size limit enforcement (DoS protection)
      final bodyBytes = <int>[];
      int totalBytes = 0;
      bool payloadTooLarge = false;

      await for (final chunk in request) {
        totalBytes += chunk.length;
        if (totalBytes > maxBodyBytes) {
          payloadTooLarge = true;
          break;
        }
        bodyBytes.addAll(chunk);
      }

      if (payloadTooLarge) {
        response.statusCode = HttpStatus.requestEntityTooLarge; // 413
        response.headers.contentType = ContentType.json;
        response.write(jsonEncode({'error': 'Payload too large (max 256KB)'}));
        await response.close();
        return;
      }

      final bodyStr = utf8.decode(bodyBytes, allowMalformed: true);

      // Normalize route path: support both /api/v1/path and /path
      var path = request.uri.path;
      if (path.startsWith('/api/v1/')) {
        path = path.substring(7); // strip '/api/v1'
      }

      // Status endpoint (public — intentionally omits autoPairArmed to prevent /pair/auto racing)
      if (path == '/status' && request.method == 'GET') {
        response.statusCode = HttpStatus.ok;
        response.headers.contentType = ContentType.json;
        response.write(
          jsonEncode({
            'status': isUnlocked() ? 'unlocked' : 'locked',
            'version': currentVersion,
          }),
        );
        await response.close();
        return;
      }

      // Loopback Firefox XPI download endpoint (Host + Origin guarded above)
      if (path == '/extension/multipad-firefox.xpi' && request.method == 'GET') {
        String? xpiPath =
            _xpiPathProvider?.call() ?? ExtensionInstallerService.getXpiPath();
        if (_xpiPathProvider == null &&
            (xpiPath == null || !File(xpiPath).existsSync())) {
          await ExtensionInstallerService.ensureExtensionExtracted();
          xpiPath = ExtensionInstallerService.getXpiPath();
        }
        if (xpiPath == null || !File(xpiPath).existsSync()) {
          response.statusCode = HttpStatus.notFound;
          response.headers.contentType = ContentType.json;
          response.write(
            jsonEncode({'error': 'Firefox XPI package not found'}),
          );
          await response.close();
          return;
        }
        response.statusCode = HttpStatus.ok;
        response.headers.contentType =
            ContentType('application', 'x-xpinstall');
        response.headers.set(
          'Content-Disposition',
          'inline; filename="multipad-firefox.xpi"',
        );
        response.headers.set('X-Content-Type-Options', 'nosniff');
        response.headers.set('Cache-Control', 'no-store');
        await response.addStream(File(xpiPath).openRead());
        await response.close();
        return;
      }

      // Loopback Firefox local install helper page (no secrets embedded)
      if (path == '/extension/install' && request.method == 'GET') {
        String? xpiPath =
            _xpiPathProvider?.call() ?? ExtensionInstallerService.getXpiPath();
        if (_xpiPathProvider == null &&
            (xpiPath == null || !File(xpiPath).existsSync())) {
          await ExtensionInstallerService.ensureExtensionExtracted();
          xpiPath = ExtensionInstallerService.getXpiPath();
        }
        final manifestPath =
            ExtensionInstallerService.getManifestPath() ?? 'extension/manifest.json';
        final escapedManifestPath = const HtmlEscape().convert(manifestPath);
        final autoPairStatus = isAutoPairArmed
            ? 'Auto-pairing armed (extension will pair automatically once loaded)'
            : 'Manual 6-digit PIN required';
        final xpiAvailable = xpiPath != null && File(xpiPath).existsSync();

        response.statusCode = HttpStatus.ok;
        response.headers.contentType = ContentType.html;
        response.headers.set('Cache-Control', 'no-store');
        response.headers.set('X-Content-Type-Options', 'nosniff');
        response.headers.set(
          'Content-Security-Policy',
          "default-src 'none'; style-src 'unsafe-inline'",
        );
        response.write('''<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="UTF-8">
  <title>MultiPad Browser Extension Setup</title>
  <style>
    body { font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif; background: #0F172A; color: #F8FAFC; margin: 0; padding: 32px; }
    .card { max-width: 640px; margin: 0 auto; background: #1E293B; border: 1px solid #334155; border-radius: 12px; padding: 24px; }
    h1 { margin-top: 0; color: #818CF8; font-size: 20px; }
    .status { display: inline-block; padding: 4px 10px; border-radius: 999px; font-size: 12px; font-weight: 600; background: rgba(129, 140, 248, 0.15); color: #A5B4FC; margin-bottom: 16px; }
    .btn { display: inline-block; padding: 10px 16px; background: #818CF8; color: #0F172A; text-decoration: none; border-radius: 8px; font-weight: 700; margin: 8px 0; }
    code { display: block; background: #0B1120; padding: 10px 12px; border-radius: 6px; border: 1px solid #334155; word-break: break-all; font-size: 12px; color: #E2E8F0; }
    p, li { color: #CBD5E1; font-size: 14px; line-height: 1.5; }
  </style>
</head>
<body>
  <div class="card">
    <h1>MultiPad Firefox Extension Setup</h1>
    <div class="status">$autoPairStatus</div>
    ${xpiAvailable ? '<p><a class="btn" href="/api/v1/extension/multipad-firefox.xpi">Install MultiPad (.xpi)</a></p>' : '<p>XPI package not found on disk; use Temporary Add-on below.</p>'}
    <p>For standard Firefox Release (unsigned add-on), open <strong>about:debugging#/runtime/this-firefox</strong>, click <em>Load Temporary Add-on...</em>, and select:</p>
    <code>$escapedManifestPath</code>
    <p>Strictly loopback-only (<code>127.0.0.1:$boundPort</code>). Version $currentVersion.</p>
  </div>
</body>
</html>''');
        await response.close();
        return;
      }

      // Zero-copy auto-pairing endpoint (single-use, desktop-armed, extension origin only)
      if (path == '/pair/auto' && request.method == 'POST') {
        if (!hasValidExtensionOrigin) {
          response.statusCode = HttpStatus.forbidden;
          response.headers.contentType = ContentType.json;
          response.write(
            jsonEncode({'error': 'Extension origin required for auto-pairing'}),
          );
          await response.close();
          return;
        }

        if (!isAutoPairArmed) {
          response.statusCode = HttpStatus.unauthorized;
          response.headers.contentType = ContentType.json;
          response.write(
            jsonEncode({'error': 'Auto-pairing window is not active'}),
          );
          await response.close();
          return;
        }

        _autoPairConsumed = true;
        _autoPairExpiresAt = null;
        final activeToken = _inDuressMode ? _duressPairingToken : _pairingToken;
        if (!_inDuressMode) {
          _recordPairing(origin);
        }

        response.statusCode = HttpStatus.ok;
        response.headers.contentType = ContentType.json;
        response.write(jsonEncode({'token': activeToken}));
        await response.close();
        return;
      }

      // Pairing endpoint (serialized rate-limit + lockout + PIN rotation against 6-digit brute force)
      if (path == '/pair' && request.method == 'POST') {
        final inDuress = _inDuressMode;
        final activeToken = inDuress ? _duressPairingToken : _pairingToken;
        final activeCode = inDuress ? _duressPairingCode : _pairingCode;
        final authHeader = request.headers.value('authorization') ?? request.headers.value('Authorization') ?? '';
        final hasValidBearer = CryptoService.constantTimeStringEquals(authHeader, 'Bearer $activeToken') ||
            (inDuress && CryptoService.constantTimeStringEquals(authHeader, 'Bearer $_pairingToken'));

        // Require valid extension origin or valid Bearer token for pairing context
        if (!hasValidExtensionOrigin && !hasValidBearer) {
          response.statusCode = HttpStatus.forbidden;
          response.headers.contentType = ContentType.json;
          response.write(jsonEncode({'error': 'Extension origin required for pairing'}));
          await response.close();
          return;
        }

        final Map<String, dynamic> body;
        try {
          body = (bodyStr.isNotEmpty)
              ? jsonDecode(bodyStr) as Map<String, dynamic>
              : <String, dynamic>{};
        } catch (_) {
          response.statusCode = HttpStatus.badRequest;
          response.headers.contentType = ContentType.json;
          response.write(jsonEncode({'error': 'Malformed JSON payload'}));
          await response.close();
          return;
        }

        final code = body['code']?.toString() ?? body['pin']?.toString() ?? '';

        // Serialize pairing checks so concurrent requests cannot bypass failed-attempt lockout
        final prevGate = _pairGate;
        final gateCompleter = Completer<void>();
        _pairGate = gateCompleter.future;
        await prevGate;

        try {
          final now = DateTime.now().toUtc();
          if (!hasValidBearer &&
              _pairLockoutUntil != null &&
              now.isBefore(_pairLockoutUntil!)) {
            final retrySecs = _pairLockoutUntil!.difference(now).inSeconds + 1;
            response.statusCode = HttpStatus.tooManyRequests;
            response.headers.set('Retry-After', '$retrySecs');
            response.headers.contentType = ContentType.json;
            response.write(jsonEncode({
              'error': 'Too many failed pairing attempts. Try again in ${retrySecs}s.',
              'retryAfterSeconds': retrySecs,
            }));
            await response.close();
            return;
          }

          bool isAuthorized = false;
          if (onPairingApproval != null) {
            isAuthorized = await onPairingApproval!(code);
          } else {
            isAuthorized = code.isNotEmpty &&
                CryptoService.constantTimeStringEquals(code, activeCode);
          }

          if (!isAuthorized && hasValidBearer) {
            isAuthorized = true;
          }

          if (!isAuthorized) {
            _pairFailedAttempts++;
            if (_pairFailedAttempts >= maxPairFailedAttempts) {
              _pairFailedAttempts = 0;
              _pairLockoutStreak++;
              final lockoutSeconds = _pairLockoutStreak >= 2 ? 300 : 60;
              _pairLockoutUntil = now.add(Duration(seconds: lockoutSeconds));
              if (inDuress) {
                _duressPairingCode = _generatePairingCode();
              } else {
                _pairingCode = _generatePairingCode();
              }
              notifyListeners();
              response.statusCode = HttpStatus.tooManyRequests;
              response.headers.set('Retry-After', '$lockoutSeconds');
              response.headers.contentType = ContentType.json;
              response.write(jsonEncode({
                'error':
                    'Too many failed pairing attempts. Pairing PIN rotated; wait ${lockoutSeconds}s.',
                'retryAfterSeconds': lockoutSeconds,
              }));
              await response.close();
              return;
            }
            response.statusCode = HttpStatus.unauthorized;
            response.headers.contentType = ContentType.json;
            response.write(jsonEncode({
              'error': 'Pairing authorization required. Invalid or missing pairing code.',
            }));
            await response.close();
            return;
          }

          _pairFailedAttempts = 0;
          _pairLockoutStreak = 0;
          _pairLockoutUntil = null;
          if (!inDuress) {
            _recordPairing(origin);
          }
          response.statusCode = HttpStatus.ok;
          response.headers.contentType = ContentType.json;
          response.write(jsonEncode({'token': activeToken}));
          await response.close();
          return;
        } finally {
          gateCompleter.complete();
        }
      }

      // Route validation: non-matching routes return 404 Not Found
      if (path != '/query' && path != '/capture') {
        response.statusCode = HttpStatus.notFound;
        response.write('Not Found');
        await response.close();
        return;
      }

      // Authentication check for protected routes (/query, /capture) using constant-time comparison.
      // Duress-issued ephemeral tokens are ONLY valid while in duress mode and are rejected on the real vault.
      final authHeader = request.headers.value('authorization') ?? request.headers.value('Authorization') ?? '';
      final matchesRealToken =
          CryptoService.constantTimeStringEquals(authHeader, 'Bearer $_pairingToken');
      final matchesDuressToken = _inDuressMode &&
          CryptoService.constantTimeStringEquals(authHeader, 'Bearer $_duressPairingToken');
      if (!matchesRealToken && !matchesDuressToken) {
        response.statusCode = HttpStatus.unauthorized;
        response.headers.contentType = ContentType.json;
        response.write(jsonEncode({'error': 'Unauthorized'}));
        await response.close();
        return;
      }

      // Vault lock enforcement (returns HTTP 423 Locked)
      if (!isUnlocked()) {
        response.statusCode = HttpStatus.locked; // 423
        response.headers.contentType = ContentType.json;
        response.write(jsonEncode({'error': 'Vault is locked'}));
        await response.close();
        return;
      }

      // Query credentials endpoint
      if (path == '/query' && request.method == 'POST') {
        final Map<String, dynamic> body;
        try {
          body = (bodyStr.isNotEmpty)
              ? jsonDecode(bodyStr) as Map<String, dynamic>
              : <String, dynamic>{};
        } catch (_) {
          response.statusCode = HttpStatus.badRequest;
          response.headers.contentType = ContentType.json;
          response.write(jsonEncode({'error': 'Malformed JSON payload'}));
          await response.close();
          return;
        }

        final queryUrl = (body['url']?.toString() ?? '').toLowerCase().trim();
        final queryHost = _extractDomain(queryUrl);

        // Require non-empty queryHost; generic queries like 'https://' or empty strings match nothing
        if (queryHost.isEmpty) {
          response.statusCode = HttpStatus.ok;
          response.headers.contentType = ContentType.json;
          response.write(jsonEncode({'matches': []}));
          await response.close();
          return;
        }

        final activeItems = getItems();
        final matchedItems = activeItems.where((item) {
          if (item.type != VaultItemType.credential || item.isTrash || item.isDeleted) {
            return false;
          }
          final siteHost = _extractDomain(item.website);
          if (siteHost.isEmpty) return false;

          // Pass full URLs so scheme downgrade protection (HTTPS -> HTTP) is strictly enforced
          return isDomainMatch(queryUrl, item.website);
        }).toList();

        // Sort matches: exact host first, subdomain second, sister eTLD+1 third
        matchedItems.sort((a, b) {
          final hostA = _extractDomain(a.website);
          final hostB = _extractDomain(b.website);
          final scoreA = matchPriority(queryHost, hostA);
          final scoreB = matchPriority(queryHost, hostB);
          return scoreA.compareTo(scoreB);
        });

        final matches = matchedItems.map((item) {
          String liveTotp = '';
          int totpPeriod = 30;
          if (item.totpSecret.isNotEmpty) {
            final parsedOtp = TotpService.parseOtpAuthUri(item.totpSecret);
            if (parsedOtp != null) {
              totpPeriod = parsedOtp.period;
            }
            liveTotp = TotpService.generateCode(item.totpSecret) ?? '';
          }
          return {
            'id': item.id,
            'title': item.title,
            'username': item.username,
            'password': item.password,
            'totp': liveTotp,
            'totpPeriod': totpPeriod,
          };
        }).toList();

        response.statusCode = HttpStatus.ok;
        response.headers.contentType = ContentType.json;
        response.write(jsonEncode({'matches': matches}));
        await response.close();
        return;
      }

      // Capture credential endpoint
      if (path == '/capture' && request.method == 'POST') {
        final Map<String, dynamic> body;
        try {
          body = (bodyStr.isNotEmpty)
              ? jsonDecode(bodyStr) as Map<String, dynamic>
              : <String, dynamic>{};
        } catch (_) {
          response.statusCode = HttpStatus.badRequest;
          response.headers.contentType = ContentType.json;
          response.write(jsonEncode({'error': 'Malformed JSON payload'}));
          await response.close();
          return;
        }

        final url = body['url']?.toString() ?? '';
        final username = body['username']?.toString() ?? '';
        final password = body['password']?.toString() ?? '';

        onCredentialCaptured?.call(body);

        final activeItems = getItems();
        final captureHost = _extractDomain(url);

        VaultItem? existingItem;
        if (captureHost.isNotEmpty && username.isNotEmpty) {
          for (final item in activeItems) {
            if (item.type != VaultItemType.credential || item.isTrash || item.isDeleted) {
              continue;
            }
            final itemHost = _extractDomain(item.website);
            if (itemHost == captureHost &&
                item.username.trim().toLowerCase() == username.trim().toLowerCase()) {
              existingItem = item;
              break;
            }
          }
        }

        if (onSaveItem != null && (username.isNotEmpty || password.isNotEmpty)) {
          if (existingItem != null) {
            if (existingItem.password != password) {
              // Never silently overwrite an existing credential without explicit user confirmation
              final approved = onConfirmCredentialUpdate != null
                  ? await onConfirmCredentialUpdate!(existingItem, password)
                  : false;
              if (!approved) {
                response.statusCode = HttpStatus.conflict;
                response.headers.contentType = ContentType.json;
                response.write(jsonEncode({
                  'success': false,
                  'conflict': true,
                  'requiresConfirmation': true,
                  'error': 'Updating an existing credential requires explicit user confirmation.',
                }));
                await response.close();
                return;
              }
              final updatedHistory = List<String>.from(existingItem.passwordHistory);
              if (existingItem.password.isNotEmpty) {
                updatedHistory.insert(0, existingItem.password);
                if (updatedHistory.length > 10) {
                  updatedHistory.removeLast();
                }
              }
              final updatedItem = existingItem.copyWith(
                password: password,
                passwordHistory: updatedHistory,
                passwordLastModified: DateTime.now().toUtc(),
                updatedAt: DateTime.now().toUtc(),
              );
              await onSaveItem!(updatedItem);
            }
          } else {
            final parsedUri = Uri.tryParse(url);
            final defaultTitle = (parsedUri != null && parsedUri.host.isNotEmpty) ? parsedUri.host : 'Captured Login';
            final newItem = VaultItem(
              id: const Uuid().v4(),
              type: VaultItemType.credential,
              title: defaultTitle,
              website: url,
              username: username,
              password: password,
            );
            await onSaveItem!(newItem);
          }
        }

        response.statusCode = HttpStatus.created;
        response.headers.contentType = ContentType.json;
        response.write(jsonEncode({'success': true}));
        await response.close();
        return;
      }

      // Route not found
      response.statusCode = HttpStatus.notFound;
      response.write('Not Found');
      await response.close();
    } catch (_) {
      try {
        response.statusCode = HttpStatus.internalServerError;
        response.headers.contentType = ContentType.json;
        response.write(jsonEncode({'error': 'Internal server error'}));
        await response.close();
      } catch (_) {}
    }
  }
}
