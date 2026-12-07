import 'dart:typed_data';
import 'package:crypto/crypto.dart' as crypto_pkg;

/// Supported HMAC algorithms for RFC 6238 TOTP generation.
enum TotpAlgorithm { sha1, sha256, sha512 }

extension TotpAlgorithmX on TotpAlgorithm {
  String get uriName {
    switch (this) {
      case TotpAlgorithm.sha1:
        return 'SHA1';
      case TotpAlgorithm.sha256:
        return 'SHA256';
      case TotpAlgorithm.sha512:
        return 'SHA512';
    }
  }

  static TotpAlgorithm parse(String? raw) {
    final norm = (raw ?? '')
        .trim()
        .toUpperCase()
        .replaceAll('-', '')
        .replaceAll('_', '');
    switch (norm) {
      case 'SHA256':
      case 'HMACSHA256':
        return TotpAlgorithm.sha256;
      case 'SHA512':
      case 'HMACSHA512':
        return TotpAlgorithm.sha512;
      case 'SHA1':
      case 'HMACSHA1':
      default:
        return TotpAlgorithm.sha1;
    }
  }
}

class ParsedOtpAuthUri {
  final String secret;
  final String issuer;
  final String accountName;
  final int period;
  final int digits;
  final TotpAlgorithm algorithm;

  const ParsedOtpAuthUri({
    required this.secret,
    this.issuer = '',
    this.accountName = '',
    this.period = 30,
    this.digits = 6,
    this.algorithm = TotpAlgorithm.sha1,
  });

  bool get hasCustomParameters =>
      algorithm != TotpAlgorithm.sha1 || digits != 6 || period != 30;
}

class TotpDetailedCode {
  final String code;
  final String nextCode;
  final int remainingSeconds;
  final int period;
  final int digits;
  final TotpAlgorithm algorithm;
  final String issuer;
  final String accountName;
  final String normalizedSecret;

  const TotpDetailedCode({
    required this.code,
    required this.nextCode,
    required this.remainingSeconds,
    required this.period,
    required this.digits,
    required this.algorithm,
    required this.issuer,
    required this.accountName,
    required this.normalizedSecret,
  });

  bool get isValid => code.isNotEmpty;

  double get progress =>
      period <= 0 ? 0.0 : (remainingSeconds / period).clamp(0.0, 1.0);

  String get formattedCode => TotpService.formatCode(code);

  String get formattedNextCode => TotpService.formatCode(nextCode);
}

class TotpService {
  static const String _base32Alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567';

  /// Normalizes a Base32 secret (strips whitespace, hyphens, padding, uppercases).
  static String normalizeBase32(String input) {
    return input
        .toUpperCase()
        .replaceAll(RegExp(r'[\s\-=]'), '');
  }

  /// Checks whether [input] decodes to a non-empty Base32 secret.
  static bool isValidBase32(String input) => decodeBase32(input).isNotEmpty;

  /// Encodes raw bytes to unpadded RFC 4648 Base32 uppercase string.
  static String encodeBase32(List<int> bytes) {
    if (bytes.isEmpty) return '';
    final buffer = StringBuffer();
    int bitBuffer = 0;
    int bitsLeft = 0;

    for (final b in bytes) {
      bitBuffer = (bitBuffer << 8) | (b & 0xff);
      bitsLeft += 8;
      while (bitsLeft >= 5) {
        final index = (bitBuffer >> (bitsLeft - 5)) & 0x1f;
        buffer.write(_base32Alphabet[index]);
        bitsLeft -= 5;
      }
    }

    if (bitsLeft > 0) {
      final index = (bitBuffer << (5 - bitsLeft)) & 0x1f;
      buffer.write(_base32Alphabet[index]);
    }

    return buffer.toString();
  }

  /// Parses `otpauth://totp/...` URIs as emitted by 2FA providers and authenticators.
  static ParsedOtpAuthUri? parseOtpAuthUri(String input) {
    final trimmed = input.trim();
    if (!trimmed.toLowerCase().startsWith('otpauth://')) return null;

    final uri = Uri.tryParse(trimmed);
    if (uri == null || uri.host.toLowerCase() != 'totp') return null;

    final secret = normalizeBase32(uri.queryParameters['secret'] ?? '');
    if (secret.isEmpty || decodeBase32(secret).isEmpty) return null;

    // Note: Uri.pathSegments already percent-decodes each segment once.
    // Never decode pathSegments a second time (which corrupts literal '%' characters).
    final decodedLabel = uri.pathSegments.isNotEmpty
        ? uri.pathSegments.join('/').trim()
        : _safeUriDecode(uri.path.replaceFirst(RegExp(r'^/+'), '')).trim();

    final issuerParam = (uri.queryParameters['issuer'] ?? '').trim();
    final normalized = normalizeIssuerAndAccount(
      rawIssuer: issuerParam,
      rawLabelOrAccount: decodedLabel,
    );

    final rawPeriod = int.tryParse(uri.queryParameters['period'] ?? '') ?? 30;
    final period = rawPeriod > 0 && rawPeriod <= 3600 ? rawPeriod : 30;

    final rawDigits = int.tryParse(uri.queryParameters['digits'] ?? '') ?? 6;
    final digits = (rawDigits == 6 || rawDigits == 8 || (rawDigits >= 4 && rawDigits <= 10))
        ? rawDigits
        : 6;

    final algorithm = TotpAlgorithmX.parse(uri.queryParameters['algorithm']);

    return ParsedOtpAuthUri(
      secret: secret,
      issuer: normalized.issuer,
      accountName: normalized.accountName,
      period: period,
      digits: digits,
      algorithm: algorithm,
    );
  }

  static const Map<String, String> _canonicalPlatformByKey = {
    'google': 'Google',
    'google.com': 'Google',
    'accounts.google.com': 'Google',
    'gmail': 'Google',
    'gmail.com': 'Google',
    'youtube': 'YouTube',
    'youtube.com': 'YouTube',
    'microsoft': 'Microsoft',
    'microsoft.com': 'Microsoft',
    'microsoftonline': 'Microsoft',
    'microsoftonline.com': 'Microsoft',
    'login.microsoftonline.com': 'Microsoft',
    'login.live.com': 'Microsoft',
    'account.microsoft.com': 'Microsoft',
    'live.com': 'Microsoft',
    'office365': 'Microsoft',
    'office.com': 'Microsoft',
    'azure': 'Microsoft Azure',
    'azure.com': 'Microsoft Azure',
    'instagram': 'Instagram',
    'instagram.com': 'Instagram',
    'github': 'GitHub',
    'github.com': 'GitHub',
    'gitlab': 'GitLab',
    'gitlab.com': 'GitLab',
    'bitbucket': 'Bitbucket',
    'bitbucket.org': 'Bitbucket',
    'discord': 'Discord',
    'discord.com': 'Discord',
    'discordapp.com': 'Discord',
    'twitter': 'Twitter',
    'twitter.com': 'Twitter',
    'x.com': 'X',
    'facebook': 'Facebook',
    'facebook.com': 'Facebook',
    'meta.com': 'Meta',
    'whatsapp': 'WhatsApp',
    'whatsapp.com': 'WhatsApp',
    'linkedin': 'LinkedIn',
    'linkedin.com': 'LinkedIn',
    'reddit': 'Reddit',
    'reddit.com': 'Reddit',
    'amazon': 'Amazon',
    'amazon.com': 'Amazon',
    'aws': 'AWS',
    'aws.amazon.com': 'AWS',
    'signin.aws.amazon.com': 'AWS',
    'amazon web services': 'AWS',
    'apple': 'Apple',
    'apple.com': 'Apple',
    'id.apple.com': 'Apple',
    'icloud': 'Apple',
    'icloud.com': 'Apple',
    'paypal': 'PayPal',
    'paypal.com': 'PayPal',
    'stripe': 'Stripe',
    'stripe.com': 'Stripe',
    'cloudflare': 'Cloudflare',
    'cloudflare.com': 'Cloudflare',
    'digitalocean': 'DigitalOcean',
    'digitalocean.com': 'DigitalOcean',
    'proton': 'Proton',
    'proton.me': 'Proton',
    'protonmail': 'Proton',
    'protonmail.com': 'Proton',
    'bitwarden': 'Bitwarden',
    'bitwarden.com': 'Bitwarden',
    'dropbox': 'Dropbox',
    'dropbox.com': 'Dropbox',
    'openai': 'OpenAI',
    'openai.com': 'OpenAI',
    'auth0.openai.com': 'OpenAI',
    'chatgpt.com': 'OpenAI',
    'anthropic': 'Anthropic',
    'anthropic.com': 'Anthropic',
    'claude.ai': 'Claude',
    'steam': 'Steam',
    'steampowered.com': 'Steam',
    'twitch': 'Twitch',
    'twitch.tv': 'Twitch',
    'binance': 'Binance',
    'binance.com': 'Binance',
    'coinbase': 'Coinbase',
    'coinbase.com': 'Coinbase',
    'kraken': 'Kraken',
    'kraken.com': 'Kraken',
    'slack': 'Slack',
    'slack.com': 'Slack',
    'notion': 'Notion',
    'notion.so': 'Notion',
    'figma': 'Figma',
    'figma.com': 'Figma',
    'vercel': 'Vercel',
    'vercel.com': 'Vercel',
    'supabase': 'Supabase',
    'supabase.com': 'Supabase',
    'npmjs.com': 'npm',
    'npm': 'npm',
    'docker': 'Docker',
    'docker.com': 'Docker',
    'wordpress': 'WordPress',
    'wordpress.com': 'WordPress',
    'epicgames': 'Epic Games',
    'epicgames.com': 'Epic Games',
    'epic games': 'Epic Games',
    'ubisoft': 'Ubisoft',
    'ubisoft.com': 'Ubisoft',
    'riotgames': 'Riot Games',
    'riotgames.com': 'Riot Games',
    'playstation': 'PlayStation',
    'playstation.com': 'PlayStation',
    'sonyentertainmentnetwork.com': 'PlayStation',
    'nintendo': 'Nintendo',
    'nintendo.com': 'Nintendo',
    'netflix': 'Netflix',
    'netflix.com': 'Netflix',
    'spotify': 'Spotify',
    'spotify.com': 'Spotify',
    'adobe': 'Adobe',
    'adobe.com': 'Adobe',
    'tiktok': 'TikTok',
    'tiktok.com': 'TikTok',
    'snapchat': 'Snapchat',
    'snapchat.com': 'Snapchat',
    'telegram': 'Telegram',
    'telegram.org': 'Telegram',
    'zoom': 'Zoom',
    'zoom.us': 'Zoom',
    'shopify': 'Shopify',
    'shopify.com': 'Shopify',
    'heroku': 'Heroku',
    'heroku.com': 'Heroku',
    'netlify': 'Netlify',
    'netlify.com': 'Netlify',
    'ebay': 'eBay',
    'ebay.com': 'eBay',
    'turkiye.gov.tr': 'e-Devlet',
    'giris.turkiye.gov.tr': 'e-Devlet',
    'trendyol': 'Trendyol',
    'trendyol.com': 'Trendyol',
    'hepsiburada': 'Hepsiburada',
    'hepsiburada.com': 'Hepsiburada',
    'sahibinden': 'Sahibinden',
    'sahibinden.com': 'Sahibinden',
    'papara': 'Papara',
    'papara.com': 'Papara',
    'garantibbva.com.tr': 'Garanti BBVA',
    'isbank.com.tr': 'İş Bankası',
    'akbank.com': 'Akbank',
    'yapikredi.com.tr': 'Yapı Kredi',
    'enpara.com': 'Enpara',
  };

  static const Set<String> _genericEmailDomains = {
    'gmail.com',
    'googlemail.com',
    'outlook.com',
    'hotmail.com',
    'hotmail.com.tr',
    'live.com',
    'msn.com',
    'yahoo.com',
    'yahoo.co.uk',
    'icloud.com',
    'me.com',
    'mac.com',
    'proton.me',
    'protonmail.com',
    'protonmail.ch',
    'pm.me',
    'yandex.com',
    'yandex.ru',
    'mail.com',
    'aol.com',
    'gmx.com',
    'gmx.net',
    'zoho.com',
    'tutanota.com',
    'tuta.io',
    'fastmail.com',
    'hey.com',
    'example.com',
    'example.org',
    'example.net',
    'test.com',
    'invalid',
    'localhost',
  };

  static const Set<String> _authSubdomainPrefixes = {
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
    'cloud',
    'vault',
    'store',
    'hub',
    'giris',
    'console',
    'admin',
    'secure',
    'oauth',
    '2fa',
    'mfa',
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

  /// Splits raw 2FA issuer & label/account strings across common provider formats
  /// (`Issuer:account`, `Issuer (account)`, `Issuer - account`, URLs/hostnames, and
  /// non-generic email domains) into clean canonical platform + account names.
  static ({String issuer, String accountName}) normalizeIssuerAndAccount({
    String rawIssuer = '',
    String rawLabelOrAccount = '',
  }) {
    String issuer = rawIssuer.trim();
    String account = rawLabelOrAccount.trim();

    if (account.isNotEmpty) {
      final split = _splitLabelIntoIssuerAndAccount(account);
      if (split != null) {
        final labelIssuer = split.issuer;
        final labelAccount = split.account;
        if (issuer.isEmpty) {
          issuer = labelIssuer;
          account = labelAccount;
        } else {
          final normParam = normalizePlatformName(issuer).toLowerCase();
          final normLabel = normalizePlatformName(labelIssuer).toLowerCase();
          if (normParam == normLabel ||
              labelIssuer.toLowerCase() == issuer.toLowerCase()) {
            account = labelAccount;
          }
        }
      }
    }

    if (issuer.isNotEmpty) {
      issuer = normalizePlatformName(issuer);
    }

    // If issuer is still empty, infer canonical platform from non-generic email domain
    if (issuer.isEmpty && account.isNotEmpty) {
      final inferred = _inferPlatformFromEmail(account);
      if (inferred.isNotEmpty) {
        issuer = inferred;
      }
    }

    // Avoid duplicating account == issuer when label only contained the platform name
    if (issuer.isNotEmpty &&
        account.isNotEmpty &&
        !account.contains('@') &&
        normalizePlatformName(account).toLowerCase() == issuer.toLowerCase()) {
      account = '';
    }

    return (issuer: issuer, accountName: account);
  }

  /// Normalizes a raw issuer, URL, or hostname into a clean human-readable platform name.
  static String normalizePlatformName(String raw) {
    final trimmed = raw.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (trimmed.isEmpty) return '';

    final lowerExact = trimmed.toLowerCase();
    final directHit = _canonicalPlatformByKey[lowerExact];
    if (directHit != null) return directHit;

    // Detect URL or hostname (contains scheme or dot without whitespace)
    final looksLikeUrlOrHost = lowerExact.startsWith('http://') ||
        lowerExact.startsWith('https://') ||
        (!trimmed.contains(' ') &&
            !trimmed.contains('@') &&
            trimmed.contains('.') &&
            RegExp(r'^[a-z0-9.\-:\/?=#_%]+$', caseSensitive: false)
                .hasMatch(trimmed));

    if (looksLikeUrlOrHost) {
      final host = _extractNormalizedHost(trimmed);
      if (host.isNotEmpty) {
        final exactHostHit = _canonicalPlatformByKey[host];
        if (exactHostHit != null) return exactHostHit;

        final strippedHost = _stripAuthSubdomains(host);
        final strippedHit = _canonicalPlatformByKey[strippedHost];
        if (strippedHit != null) return strippedHit;

        final rootDomain = _extractRegistrableDomain(strippedHost);
        final rootHit = _canonicalPlatformByKey[rootDomain];
        if (rootHit != null) return rootHit;

        final sld = _extractPrimaryLabel(rootDomain);
        if (sld.isNotEmpty) {
          final sldHit = _canonicalPlatformByKey[sld];
          if (sldHit != null) return sldHit;
          return _humanizeToken(sld);
        }
      }
    }

    return trimmed;
  }

  static ({String issuer, String account})? _splitLabelIntoIssuerAndAccount(
    String label,
  ) {
    // 1. Issuer:account (skipping URL scheme '://' and port digits after host)
    final colonIdx = _findLabelColonSeparator(label);
    if (colonIdx > 0 && colonIdx < label.length - 1) {
      final left = label.substring(0, colonIdx).trim();
      final right = label.substring(colonIdx + 1).trim();
      if (left.isNotEmpty && right.isNotEmpty) {
        return (issuer: left, account: right);
      }
    }

    // 2. Issuer (account)
    final parenMatch = RegExp(r'^(.+?)\s*\(([^()]+)\)\s*$').firstMatch(label);
    if (parenMatch != null) {
      final left = parenMatch.group(1)!.trim();
      final inner = parenMatch.group(2)!.trim();
      if (left.isNotEmpty && inner.isNotEmpty) {
        return (issuer: left, account: inner);
      }
    }

    // 3. Issuer - account / Issuer – account / Issuer — account / Issuer | account
    final sepMatch =
        RegExp(r'^(.+?)\s+(?:[-–—|])\s+(.+)$').firstMatch(label);
    if (sepMatch != null) {
      final left = sepMatch.group(1)!.trim();
      final right = sepMatch.group(2)!.trim();
      if (left.isNotEmpty && right.isNotEmpty) {
        return (issuer: left, account: right);
      }
    }

    return null;
  }

  static int _findLabelColonSeparator(String label) {
    int start = 0;
    final lower = label.toLowerCase();
    if (lower.startsWith('https://')) {
      start = 8;
    } else if (lower.startsWith('http://')) {
      start = 7;
    }
    for (int i = start; i < label.length; i++) {
      if (label[i] == ':') {
        // Ignore '://'
        if (i + 2 < label.length &&
            label[i + 1] == '/' &&
            label[i + 2] == '/') {
          continue;
        }
        return i;
      }
    }
    return -1;
  }

  static String _inferPlatformFromEmail(String account) {
    final trimmed = account.trim();
    final atIdx = trimmed.lastIndexOf('@');
    if (atIdx <= 0 || atIdx >= trimmed.length - 1) return '';
    final domain = trimmed.substring(atIdx + 1).trim().toLowerCase();
    if (domain.isEmpty || !domain.contains('.') || domain.contains(' ')) {
      return '';
    }
    final rootDomain = _extractRegistrableDomain(_stripAuthSubdomains(domain));
    if (_genericEmailDomains.contains(domain) ||
        _genericEmailDomains.contains(rootDomain)) {
      return '';
    }
    return normalizePlatformName(domain);
  }

  static String _extractNormalizedHost(String raw) {
    final cleaned = raw.trim().toLowerCase();
    final candidate =
        cleaned.contains('://') ? cleaned : 'https://$cleaned';
    final uri = Uri.tryParse(candidate);
    final host = (uri?.host ?? '').trim().toLowerCase();
    if (host.isEmpty || !host.contains('.')) return '';
    return host.endsWith('.') ? host.substring(0, host.length - 1) : host;
  }

  static String _stripAuthSubdomains(String host) {
    final parts = host.split('.').where((p) => p.isNotEmpty).toList();
    while (parts.length > 2 && _authSubdomainPrefixes.contains(parts.first)) {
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

  static String _extractPrimaryLabel(String domain) {
    final parts = domain.split('.').where((p) => p.isNotEmpty).toList();
    if (parts.isEmpty) return '';
    if (parts.length >= 3) {
      final lastTwo = '${parts[parts.length - 2]}.${parts.last}';
      if (_multiPartPublicSuffixes.contains(lastTwo)) {
        return parts[parts.length - 3];
      }
    }
    return parts.first;
  }

  static String _humanizeToken(String token) {
    final words = token
        .split(RegExp(r'[-_]+'))
        .where((w) => w.isNotEmpty)
        .map((w) => w[0].toUpperCase() + w.substring(1).toLowerCase())
        .toList();
    return words.join(' ');
  }

  /// Builds a canonical `otpauth://totp/...` URI from parameters.
  static String buildOtpAuthUri({
    required String secret,
    String issuer = '',
    String accountName = '',
    int period = 30,
    int digits = 6,
    TotpAlgorithm algorithm = TotpAlgorithm.sha1,
  }) {
    final normSecret = normalizeBase32(secret);
    final cleanIssuer = issuer.trim();
    final cleanAccount = accountName.trim();
    final label = cleanIssuer.isNotEmpty && cleanAccount.isNotEmpty
        ? '$cleanIssuer:$cleanAccount'
        : (cleanAccount.isNotEmpty
            ? cleanAccount
            : (cleanIssuer.isNotEmpty ? cleanIssuer : 'MultiPad 2FA'));

    final params = <String, String>{
      'secret': normSecret,
    };
    if (cleanIssuer.isNotEmpty) {
      params['issuer'] = cleanIssuer;
    }
    if (algorithm != TotpAlgorithm.sha1) {
      params['algorithm'] = algorithm.uriName;
    }
    if (digits != 6) {
      params['digits'] = '$digits';
    }
    if (period != 30) {
      params['period'] = '$period';
    }

    return Uri(
      scheme: 'otpauth',
      host: 'totp',
      pathSegments: [label],
      queryParameters: params,
    ).toString();
  }

  /// Chooses compact Base32 storage when defaults (`SHA1`, `6` digits, `30`s) apply,
  /// or full `otpauth://totp/...` URI so custom algorithm/digits/period persist cleanly.
  static String formatForVaultStorage({
    required String secret,
    String issuer = '',
    String accountName = '',
    int period = 30,
    int digits = 6,
    TotpAlgorithm algorithm = TotpAlgorithm.sha1,
  }) {
    final normSecret = normalizeBase32(secret);
    if (normSecret.isEmpty) return '';
    if (algorithm == TotpAlgorithm.sha1 && digits == 6 && period == 30) {
      return normSecret;
    }
    return buildOtpAuthUri(
      secret: normSecret,
      issuer: issuer,
      accountName: accountName,
      period: period,
      digits: digits,
      algorithm: algorithm,
    );
  }

  /// Extracts the normalized Base32 secret from either an `otpauth://` URI or plain Base32.
  static String extractNormalizedSecret(String rawInput) {
    final trimmed = rawInput.trim();
    if (trimmed.isEmpty) return '';
    if (trimmed.toLowerCase().startsWith('otpauth://')) {
      return parseOtpAuthUri(trimmed)?.secret ?? '';
    }
    return normalizeBase32(trimmed);
  }

  /// Generates current + next-window TOTP details from a Base32 secret or `otpauth://` URI.
  static TotpDetailedCode generateDetailed(
    String rawInput, {
    int? timeMs,
  }) {
    final trimmed = rawInput.trim();
    if (trimmed.isEmpty) {
      return const TotpDetailedCode(
        code: '',
        nextCode: '',
        remainingSeconds: 30,
        period: 30,
        digits: 6,
        algorithm: TotpAlgorithm.sha1,
        issuer: '',
        accountName: '',
        normalizedSecret: '',
      );
    }

    final parsed = parseOtpAuthUri(trimmed);
    final secret = parsed?.secret ?? normalizeBase32(trimmed);
    final period = parsed?.period ?? 30;
    final digits = parsed?.digits ?? 6;
    final algorithm = parsed?.algorithm ?? TotpAlgorithm.sha1;
    final issuer = parsed?.issuer ?? '';
    final accountName = parsed?.accountName ?? '';

    final nowMs = timeMs ?? DateTime.now().millisecondsSinceEpoch;
    final code = generateCode(
          secret,
          period: period,
          digits: digits,
          algorithm: algorithm,
          timeMs: nowMs,
        ) ??
        '';
    final nextCode = code.isEmpty
        ? ''
        : (generateCode(
              secret,
              period: period,
              digits: digits,
              algorithm: algorithm,
              timeMs: nowMs + period * 1000,
            ) ??
            '');
    final remaining = getRemainingSeconds(period: period, timeMs: nowMs);

    return TotpDetailedCode(
      code: code,
      nextCode: nextCode,
      remainingSeconds: remaining,
      period: period,
      digits: digits,
      algorithm: algorithm,
      issuer: issuer,
      accountName: accountName,
      normalizedSecret: secret,
    );
  }

  /// Generates a current RFC 6238 TOTP code from a Base32 secret or `otpauth://totp/` URI.
  /// Returns `null` when the input cannot be decoded to a valid key.
  static String? generateCode(
    String rawSecret, {
    int period = 30,
    int digits = 6,
    TotpAlgorithm? algorithm,
    int? timeMs,
  }) {
    final trimmed = rawSecret.trim();
    if (trimmed.isEmpty) return null;

    final parsed = parseOtpAuthUri(trimmed);
    final secretStr = parsed?.secret ?? trimmed;
    final effectivePeriod = parsed?.period ?? period;
    final effectiveDigits = parsed?.digits ?? digits;
    final effectiveAlgorithm = algorithm ?? parsed?.algorithm ?? TotpAlgorithm.sha1;

    if (effectivePeriod <= 0) return null;

    final keyBytes = decodeBase32(secretStr);
    if (keyBytes.isEmpty) return null;

    final nowMs = timeMs ?? DateTime.now().millisecondsSinceEpoch;
    final counter = (nowMs ~/ 1000) ~/ effectivePeriod;

    final counterBytes = Uint8List(8);
    var value = counter;
    for (int i = 7; i >= 0; i--) {
      counterBytes[i] = value & 0xff;
      value >>= 8;
    }

    final hash = switch (effectiveAlgorithm) {
      TotpAlgorithm.sha1 => crypto_pkg.sha1,
      TotpAlgorithm.sha256 => crypto_pkg.sha256,
      TotpAlgorithm.sha512 => crypto_pkg.sha512,
    };

    final hmac = crypto_pkg.Hmac(hash, keyBytes);
    final digest = hmac.convert(counterBytes).bytes;

    final offset = digest[digest.length - 1] & 0x0f;
    final binary = ((digest[offset] & 0x7f) << 24) |
        ((digest[offset + 1] & 0xff) << 16) |
        ((digest[offset + 2] & 0xff) << 8) |
        (digest[offset + 3] & 0xff);

    final mod = _pow10(effectiveDigits);
    final otp = binary % mod;
    return otp.toString().padLeft(effectiveDigits, '0');
  }

  static int getRemainingSeconds({int period = 30, int? timeMs}) {
    if (period <= 0) return 30;
    final nowSeconds = (timeMs ?? DateTime.now().millisecondsSinceEpoch) ~/ 1000;
    final elapsed = nowSeconds % period;
    return period - elapsed;
  }

  static double getProgress({int period = 30, int? timeMs}) {
    if (period <= 0) return 1.0;
    return getRemainingSeconds(period: period, timeMs: timeMs) / period;
  }

  /// Formats a numeric TOTP code for readability (e.g. `123 456` or `1234 5678`).
  static String formatCode(String code) {
    if (code.length == 6) {
      return '${code.substring(0, 3)} ${code.substring(3)}';
    }
    if (code.length == 8) {
      return '${code.substring(0, 4)} ${code.substring(4)}';
    }
    return code;
  }

  static int _pow10(int exponent) {
    var result = 1;
    for (int i = 0; i < exponent; i++) {
      result *= 10;
    }
    return result;
  }

  static String _safeUriDecode(String input) {
    try {
      return Uri.decodeComponent(input);
    } catch (_) {
      return input;
    }
  }

  /// Decodes a Base32 string into raw secret bytes (returns empty on malformed chars).
  static List<int> decodeBase32(String input) {
    final cleaned = normalizeBase32(input);
    if (cleaned.isEmpty) return [];

    final List<int> out = [];
    int buffer = 0;
    int bitsLeft = 0;

    for (int i = 0; i < cleaned.length; i++) {
      final charIndex = _base32Alphabet.indexOf(cleaned[i]);
      if (charIndex < 0) return [];
      buffer = (buffer << 5) | charIndex;
      bitsLeft += 5;
      if (bitsLeft >= 8) {
        out.add((buffer >> (bitsLeft - 8)) & 0xff);
        bitsLeft -= 8;
      }
    }
    return out;
  }
}
