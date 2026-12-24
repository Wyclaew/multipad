import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'package:crypto/crypto.dart' as crypto_pkg;
import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';
import 'package:uuid/uuid.dart';
import 'crypto_service.dart';

class PairingPayload {
  final String supabaseUrl;
  final String supabaseAnonKey;
  final String email;
  final String masterSalt;
  final String? masterKeyBase64;
  final List<Map<String, dynamic>> offlineItems;
  final List<Map<String, dynamic>> offlineAttachments;

  PairingPayload({
    required this.supabaseUrl,
    required this.supabaseAnonKey,
    required this.email,
    required this.masterSalt,
    this.masterKeyBase64,
    this.offlineItems = const [],
    this.offlineAttachments = const [],
  });

  String toJsonString() => jsonEncode({
        'supabaseUrl': supabaseUrl,
        'supabaseAnonKey': supabaseAnonKey,
        'email': email,
        'masterSalt': masterSalt,
        'masterKeyBase64': masterKeyBase64,
        'offlineItems': offlineItems,
        'offlineAttachments': offlineAttachments,
      });

  factory PairingPayload.fromJsonString(String jsonStr) {
    final map = Map<String, dynamic>.from(jsonDecode(jsonStr) as Map);
    final rawItems = map['offlineItems'] as List<dynamic>? ?? [];
    final rawAttachments = map['offlineAttachments'] as List<dynamic>? ?? [];
    return PairingPayload(
      supabaseUrl: map['supabaseUrl'] as String? ?? '',
      supabaseAnonKey: map['supabaseAnonKey'] as String? ?? '',
      email: map['email'] as String? ?? '',
      masterSalt: map['masterSalt'] as String? ?? '',
      masterKeyBase64: map['masterKeyBase64'] as String?,
      offlineItems: rawItems.map((e) => Map<String, dynamic>.from(e as Map)).toList(),
      offlineAttachments:
          rawAttachments.map((e) => Map<String, dynamic>.from(e as Map)).toList(),
    );
  }
}

class ParsedQrPairing {
  final List<String> ips;
  final int port;
  final String pin;
  final int protocolVersion;
  final String? expectedHostPubKeyFingerprint;
  final String? qrSecret;

  ParsedQrPairing({
    required this.ips,
    required this.port,
    required this.pin,
    this.protocolVersion = 1,
    this.expectedHostPubKeyFingerprint,
    this.qrSecret,
  });
}

class DiscoveredPairingDevice {
  final String sessionId;
  final String deviceName;
  final String ip;
  final List<String> allIps;
  final int port;
  final DateTime lastSeen;

  DiscoveredPairingDevice({
    required this.sessionId,
    required this.deviceName,
    required this.ip,
    List<String>? allIps,
    required this.port,
    required this.lastSeen,
  }) : allIps = allIps ?? [ip];
}

enum PairingHostStatus {
  waiting,
  awaitingApproval,
  paired,
  lockedOut,
  expired,
  closed,
}

class PairingHostSession {
  static const int discoveryUdpPort = 48291;
  static const int maxPairRequestBytes = 16 * 1024; // 16 KB

  final String pin;
  final String sessionId;
  final PairingPayload _payload;
  final CryptoService _cryptoService;
  final void Function(PairingHostStatus status, String message) onStatusChanged;
  final Future<bool> Function(String sasCode, String peerIp)? onManualApprovalRequired;

  HttpServer? _server;
  RawDatagramSocket? _udpSocket;
  Timer? _beaconTimer;
  Timer? _expiryTimer;
  DateTime? _expiresAt;

  int get remainingSeconds {
    if (_closed || _completed || _expiresAt == null) return 0;
    final secs = _expiresAt!.difference(DateTime.now()).inSeconds;
    return secs < 0 ? 0 : secs;
  }

  final X25519 _x25519 = X25519();
  final Hkdf _hkdf = Hkdf(hmac: Hmac.sha256(), outputLength: 32);

  SimpleKeyPair? _ephemeralKeyPair;
  String? _senderPubKeyBase64;
  String? _senderPubKeyFingerprint;
  Uint8List? _pairingSaltBytes;
  Uint8List? _qrSecretBytes;
  String? _qrSecretB64Url;

  String? get senderPubKeyFingerprint => _senderPubKeyFingerprint;

  int _failedAttempts = 0;
  bool _completed = false;
  bool _closed = false;
  bool _awaitingApproval = false;
  Future<void> _pairGate = Future<void>.value();

  List<String> localIps = [];
  int? serverPort;

  PairingHostSession({
    required this.pin,
    required PairingPayload payload,
    required CryptoService cryptoService,
    required this.onStatusChanged,
    this.onManualApprovalRequired,
  })  : _payload = payload,
        _cryptoService = cryptoService,
        sessionId = const Uuid().v4();

  String buildQrPairingUri() {
    final ipsParam = Uri.encodeComponent(localIps.join(','));
    return 'MPPAIR:v2:$ipsParam:${serverPort ?? 0}:$pin:${_senderPubKeyFingerprint ?? ""}:${_qrSecretB64Url ?? ""}';
  }

  Future<void> start() async {
    final rand = Random.secure();
    _pairingSaltBytes =
        Uint8List.fromList(List<int>.generate(16, (_) => rand.nextInt(256)));
    _qrSecretBytes = _cryptoService.generateRandomBytes(16);
    _qrSecretB64Url = base64UrlEncode(_qrSecretBytes!).replaceAll('=', '');

    // CPace-X25519 PAKE: compute ephemeral public element Ya = X25519(ya, G_pw(pin, salt))
    // so neither passive eavesdroppers nor active MitM attackers can brute-force the 6-digit PIN offline.
    final generatorPoint = SimplePublicKey(
      PairingService.derivePakeGenerator(pin, _pairingSaltBytes!),
      type: KeyPairType.x25519,
    );
    Uint8List? yaBytes;
    for (var attempt = 0; attempt < 4; attempt++) {
      _ephemeralKeyPair = await _x25519.newKeyPair();
      final yaSecret = await _x25519.sharedSecretKey(
        keyPair: _ephemeralKeyPair!,
        remotePublicKey: generatorPoint,
      );
      final candidate = Uint8List.fromList(await yaSecret.extractBytes());
      if (!PairingService.isAllZeroBytes(candidate)) {
        yaBytes = candidate;
        break;
      }
    }
    if (yaBytes == null) {
      throw StateError('Failed to derive non-degenerate CPace-X25519 host key.');
    }
    _senderPubKeyBase64 = base64Encode(yaBytes);
    _senderPubKeyFingerprint = PairingService.computePubKeyFingerprint(yaBytes);
    CryptoService.wipe(yaBytes);

    localIps = await _getLocalIPv4Addresses();
    _server = await HttpServer.bind(InternetAddress.anyIPv4, 0);
    serverPort = _server!.port;

    _server!.listen(_handleRequest);

    // Expire automatically after 5 minutes for security
    _expiresAt = DateTime.now().add(const Duration(minutes: 5));
    _expiryTimer = Timer(const Duration(minutes: 5), () {
      if (!_completed && !_closed) {
        onStatusChanged(
          PairingHostStatus.expired,
          'Eşleştirme kodunun süresi doldu (5 dk).',
        );
        stop();
      }
    });

    // Broadcast UDP discovery beacon every 1.5 seconds on LAN
    try {
      _udpSocket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
      _udpSocket!.broadcastEnabled = true;
      _sendBeacon();
      _beaconTimer = Timer.periodic(
        const Duration(milliseconds: 1500),
        (_) => _sendBeacon(),
      );
    } catch (e) {
      debugPrint('UDP discovery broadcast unavailable: $e');
    }
  }

  void _sendBeacon() {
    if (_closed || _completed || _udpSocket == null || serverPort == null) return;
    try {
      final msg = jsonEncode({
        'app': 'MultiPad',
        'v': 1,
        'id': sessionId,
        'device': _getFriendlyDeviceName(),
        'ips': localIps,
        'port': serverPort,
      });
      final data = utf8.encode(msg);

      try {
        _udpSocket!.send(
          data,
          InternetAddress('255.255.255.255'),
          discoveryUdpPort,
        );
      } catch (_) {
        // macOS often rejects 255.255.255.255 on certain interfaces; subnet .255 below handles it.
      }

      // Also broadcast to subnet .255 for macOS/Linux/Android Wi-Fi compatibility
      for (final ip in localIps) {
        final parts = ip.split('.');
        if (parts.length == 4) {
          final subnetBroadcast = '${parts[0]}.${parts[1]}.${parts[2]}.255';
          try {
            _udpSocket!.send(
              data,
              InternetAddress(subnetBroadcast),
              discoveryUdpPort,
            );
          } catch (_) {}
        }
      }
    } catch (e) {
      debugPrint('Beacon send error: $e');
    }
  }

  Future<void> _handleRequest(HttpRequest request) async {
    var responseClosed = false;
    try {
      if (_closed || _completed || _failedAttempts >= 3) {
        request.response.statusCode = HttpStatus.gone;
        await request.response.close();
        responseClosed = true;
        return;
      }

      if (request.method == 'GET' && request.uri.path == '/info') {
        request.response.statusCode = HttpStatus.ok;
        request.response.headers.contentType = ContentType.json;
        request.response.write(jsonEncode({
          'v': 2,
          'pake': 'cpace-x25519',
          'device': _getFriendlyDeviceName(),
          'senderPubKey': _senderPubKeyBase64,
          'pubKeyFingerprint': _senderPubKeyFingerprint,
          'salt': base64Encode(_pairingSaltBytes!),
        }));
        await request.response.close();
        responseClosed = true;
        return;
      }

      if (request.method == 'POST' && request.uri.path == '/pair') {
        // Reject concurrent pairing attempts while an interactive SAS approval prompt is active
        // to prevent SAS UI TOCTOU overwrite attacks.
        if (_awaitingApproval) {
          request.response.statusCode = HttpStatus.conflict;
          request.response.headers.contentType = ContentType.json;
          request.response.write(jsonEncode({
            'error': 'Another pairing approval is already in progress.',
          }));
          await request.response.close();
          responseClosed = true;
          return;
        }

        // Serialize /pair authentication attempts strictly so concurrent requests cannot bypass 3-attempt lockout.
        final prevGate = _pairGate;
        final gateCompleter = Completer<void>();
        _pairGate = prevGate.whenComplete(() => gateCompleter.future);
        await prevGate;

        try {
          await _handlePairRequestSerialized(request);
          responseClosed = true;
        } finally {
          if (!gateCompleter.isCompleted) {
            gateCompleter.complete();
          }
        }
        return;
      }

      request.response.statusCode = HttpStatus.notFound;
      await request.response.close();
      responseClosed = true;
    } catch (e) {
      debugPrint('Pairing host request error: $e');
      if (!responseClosed) {
        try {
          request.response.statusCode = HttpStatus.internalServerError;
          await request.response.close();
        } catch (_) {}
      }
    }
  }

  Future<void> _handlePairRequestSerialized(HttpRequest request) async {
    var responseClosed = false;
    try {
      if (_closed || _completed || _failedAttempts >= 3) {
        request.response.statusCode = HttpStatus.gone;
        await request.response.close();
        responseClosed = true;
        return;
      }

      final String bodyStr;
      try {
        bodyStr = await PairingService.readBoundedUtf8Stream(
          request,
          maxBytes: maxPairRequestBytes,
        );
      } on _PayloadTooLargeException {
        request.response.statusCode = HttpStatus.requestEntityTooLarge;
        request.response.headers.contentType = ContentType.json;
        request.response.write(jsonEncode({'error': 'Payload too large'}));
        await request.response.close();
        responseClosed = true;
        return;
      }

      final decoded = jsonDecode(bodyStr);
      if (decoded is! Map<String, dynamic>) {
        request.response.statusCode = HttpStatus.badRequest;
        await request.response.close();
        responseClosed = true;
        return;
      }
      final body = decoded;
      final clientVersion = (body['v'] as num?)?.toInt() ?? 0;
      // Refuse v2 -> v1 protocol downgrade strictly.
      if (clientVersion < 2) {
        request.response.statusCode = HttpStatus.upgradeRequired;
        request.response.headers.contentType = ContentType.json;
        request.response.write(jsonEncode({
          'error': 'Protocol v2 required; v1 downgrade rejected.',
        }));
        await request.response.close();
        responseClosed = true;
        return;
      }

      final receiverPubKeyBase64 = body['receiverPubKey'] as String?;
      final proofBase64 = body['proof'] as String?;
      final qrProofBase64 = body['qrProof'] as String?;

      if (receiverPubKeyBase64 == null || proofBase64 == null) {
        request.response.statusCode = HttpStatus.badRequest;
        await request.response.close();
        responseClosed = true;
        return;
      }

      final receiverPubBytes = base64Decode(receiverPubKeyBase64);
      if (receiverPubBytes.length != 32 ||
          PairingService.isAllZeroBytes(receiverPubBytes)) {
        request.response.statusCode = HttpStatus.badRequest;
        await request.response.close();
        responseClosed = true;
        return;
      }

      List<int>? sessionKeyBytes;
      List<int>? sharedBytes;
      try {
        final receiverPubKey = SimplePublicKey(
          receiverPubBytes,
          type: KeyPairType.x25519,
        );
        final sharedSecret = await _x25519.sharedSecretKey(
          keyPair: _ephemeralKeyPair!,
          remotePublicKey: receiverPubKey,
        );
        sharedBytes = Uint8List.fromList(await sharedSecret.extractBytes());
        if (PairingService.isAllZeroBytes(sharedBytes)) {
          request.response.statusCode = HttpStatus.badRequest;
          await request.response.close();
          responseClosed = true;
          return;
        }

        final hkdfInfo =
            'multipad_lan_pair_v2:$pin:$_senderPubKeyBase64:$receiverPubKeyBase64';
        final derivedKey = await _hkdf.deriveKey(
          secretKey: sharedSecret,
          nonce: _pairingSaltBytes!,
          info: utf8.encode(hkdfInfo),
        );
        sessionKeyBytes = Uint8List.fromList(await derivedKey.extractBytes());

        final expectedProof = crypto_pkg.Hmac(crypto_pkg.sha256, sessionKeyBytes)
            .convert(utf8.encode('multipad_pair_verify_v2'))
            .bytes;
        final receivedProof = base64Decode(proofBase64);

        if (!CryptoService.constantTimeEquals(expectedProof, receivedProof)) {
          _failedAttempts++;
          final left = 3 - _failedAttempts;
          request.response.statusCode = HttpStatus.forbidden;
          request.response.headers.contentType = ContentType.json;
          request.response.write(
            jsonEncode({'error': 'Invalid PIN', 'attemptsLeft': left}),
          );
          await request.response.close();
          responseClosed = true;

          if (_failedAttempts >= 3) {
            onStatusChanged(
              PairingHostStatus.lockedOut,
              '3 kez hatalı PIN girildiği için güvenlik amacıyla eşleştirme iptal edildi.',
            );
            await stop();
          } else {
            onStatusChanged(
              PairingHostStatus.waiting,
              'Hatalı PIN denemesi tespit edildi! (Kalan hak: $left)',
            );
          }
          return;
        }

        var isQrVerified = false;
        if (qrProofBase64 != null &&
            qrProofBase64.isNotEmpty &&
            _qrSecretB64Url != null) {
          try {
            final expectedQrProof = crypto_pkg.Hmac(crypto_pkg.sha256, sessionKeyBytes)
                .convert(utf8.encode('multipad_qr_pinned_v2:$_qrSecretB64Url'))
                .bytes;
            final receivedQrProof = base64Decode(qrProofBase64);
            isQrVerified = CryptoService.constantTimeEquals(
              expectedQrProof,
              receivedQrProof,
            );
          } catch (_) {
            isQrVerified = false;
          }
        }

        if (!isQrVerified && onManualApprovalRequired != null) {
          final sas = PairingService.derivePairingSas(
            sessionKeyBytes,
            _senderPubKeyBase64!,
            receiverPubKeyBase64,
          );
          onStatusChanged(
            PairingHostStatus.awaitingApproval,
            'Güvenlik Kodu (SAS): ${sas.substring(0, 3)} ${sas.substring(3)} — Diğer cihazdaki kodla eşleştiğini onaylayın.',
          );
          final peerIp = request.connectionInfo?.remoteAddress.address ?? 'unknown';
          _awaitingApproval = true;
          bool approved;
          try {
            approved = await onManualApprovalRequired!(sas, peerIp)
                .timeout(const Duration(seconds: 60), onTimeout: () => false);
          } finally {
            _awaitingApproval = false;
          }
          if (!approved || _closed) {
            request.response.statusCode = HttpStatus.forbidden;
            request.response.headers.contentType = ContentType.json;
            request.response.write(jsonEncode({
              'error': 'Eşleştirme ana cihaz tarafından reddedildi.',
              'rejected': true,
            }));
            await request.response.close();
            responseClosed = true;
            if (!_closed) {
              onStatusChanged(
                PairingHostStatus.waiting,
                'Eşleştirme isteği reddedildi veya zaman aşımına uğradı.',
              );
            }
            return;
          }
        }

        // PIN & CPace-X25519 (plus QR pinning or SAS approval) verified!
        final aad = utf8.encode(
          'multipad:lan_pair:v2:$_senderPubKeyBase64:$receiverPubKeyBase64',
        );
        final encrypted = await _cryptoService.encryptData(
          _payload.toJsonString(),
          sessionKeyBytes,
          aad: aad,
        );

        _completed = true;
        request.response.statusCode = HttpStatus.ok;
        request.response.headers.contentType = ContentType.json;
        request.response.write(jsonEncode({
          'v': 2,
          'ciphertext': encrypted.ciphertext,
          'iv': encrypted.iv,
          'mac': encrypted.mac,
        }));
        await request.response.flush();
        await request.response.close();
        responseClosed = true;

        onStatusChanged(
          PairingHostStatus.paired,
          'Cihaz eşleştirildi! Kurulum ve kasa verileri şifreli tünelden aktarıldı.',
        );
        Timer(const Duration(milliseconds: 4000), () => stop(force: false));
      } finally {
        CryptoService.wipe(sessionKeyBytes);
        CryptoService.wipe(sharedBytes);
      }
    } catch (e) {
      debugPrint('Pairing host serialized pair error: $e');
      if (!responseClosed) {
        try {
          request.response.statusCode = HttpStatus.badRequest;
          await request.response.close();
        } catch (_) {}
      }
    }
  }

  Future<void> stop({bool force = true}) async {
    if (_closed) return;
    _closed = true;
    _beaconTimer?.cancel();
    _expiryTimer?.cancel();
    _udpSocket?.close();
    _udpSocket = null;
    try {
      await _server?.close(force: force);
    } catch (_) {}
    _server = null;
    CryptoService.wipe(_pairingSaltBytes);
    CryptoService.wipe(_qrSecretBytes);
  }

  static String _getFriendlyDeviceName() {
    if (kIsWeb) return 'Web Tarayıcı';
    if (Platform.isMacOS) return 'Mac Bilgisayar';
    if (Platform.isWindows) return 'Windows Bilgisayar';
    if (Platform.isAndroid) return 'Android Cihaz';
    if (Platform.isIOS) return 'iPhone / iPad';
    return Platform.localHostname;
  }

  static Future<List<String>> _getLocalIPv4Addresses() async {
    final List<String> ips = [];
    try {
      final interfaces = await NetworkInterface.list(type: InternetAddressType.IPv4);
      for (final iface in interfaces) {
        final nameLower = iface.name.toLowerCase();
        // Skip common virtual bridge / tunnel interfaces when listing primary LAN IPs
        final isVirtual = nameLower.startsWith('utun') ||
            nameLower.startsWith('tun') ||
            nameLower.startsWith('tap') ||
            nameLower.startsWith('docker') ||
            nameLower.startsWith('veth') ||
            nameLower.startsWith('vmnet') ||
            nameLower.startsWith('bridge');
        for (final addr in iface.addresses) {
          if (!addr.isLoopback && !addr.address.startsWith('169.254.')) {
            if (!isVirtual) {
              ips.insert(0, addr.address);
            } else {
              ips.add(addr.address);
            }
          }
        }
      }
      // Prefer standard home/office Wi-Fi subnets (192.168.x.x) first
      ips.sort((a, b) {
        final aHome = a.startsWith('192.168.') ? 0 : (a.startsWith('10.') ? 1 : 2);
        final bHome = b.startsWith('192.168.') ? 0 : (b.startsWith('10.') ? 1 : 2);
        return aHome.compareTo(bHome);
      });
    } catch (e) {
      debugPrint('NetworkInterface list error: $e');
    }
    return ips;
  }
}

class _PayloadTooLargeException implements Exception {
  final int maxBytes;
  const _PayloadTooLargeException(this.maxBytes);
  @override
  String toString() => 'Payload exceeded limit of $maxBytes bytes';
}

class PairingService {
  static const int maxInfoResponseBytes = 16 * 1024; // 16 KB
  static const int maxPairResponseBytes = 32 * 1024 * 1024; // 32 MB
  static const int maxUdpBeaconBytes = 4096;

  final CryptoService _cryptoService;

  PairingService(this._cryptoService);

  /// Derives a CPace-X25519 password-bound generator u-coordinate from [pin] and [saltBytes].
  static List<int> derivePakeGenerator(String pin, List<int> saltBytes) {
    final digest = crypto_pkg.sha256.convert([
      ...utf8.encode('multipad:cpace_x25519:v2:'),
      ...saltBytes,
      ...utf8.encode(':$pin'),
    ]).bytes;
    final u = Uint8List.fromList(digest);
    u[31] &= 0x7f;
    return u;
  }

  /// Constant-time check for degenerate all-zero Curve25519 points.
  static bool isAllZeroBytes(List<int> bytes) {
    var acc = 0;
    for (final b in bytes) {
      acc |= b;
    }
    return acc == 0;
  }

  /// Reads a UTF-8 HTTP request/response stream with a hard byte ceiling to prevent OOM DoS.
  static Future<String> readBoundedUtf8Stream(
    Stream<List<int>> stream, {
    required int maxBytes,
  }) async {
    final builder = BytesBuilder(copy: false);
    var total = 0;
    await for (final chunk in stream) {
      total += chunk.length;
      if (total > maxBytes) {
        throw _PayloadTooLargeException(maxBytes);
      }
      builder.add(chunk);
    }
    return utf8.decode(builder.takeBytes());
  }

  /// Validates that [port] is a safe non-privileged TCP port (1024..65535).
  static bool isValidPairingPort(int? port) {
    return port != null && port >= 1024 && port <= 65535;
  }

  /// Validates that [rawIp] is a literal LAN (RFC1918 / IPv6 ULA/link-local) or loopback IP.
  /// Rejects hostnames, URL injection strings, public internet IPs, 0.0.0.0, broadcast, and multicast.
  static bool isValidLanHostIp(String rawIp, {bool allowLoopback = true}) {
    final clean = rawIp.trim();
    if (clean.isEmpty ||
        clean.contains('/') ||
        clean.contains('@') ||
        clean.contains(' ') ||
        clean.contains('?')) {
      return false;
    }
    final addr = InternetAddress.tryParse(clean);
    if (addr == null) return false;

    if (addr.type == InternetAddressType.IPv4) {
      final b = addr.rawAddress;
      if (b.length != 4) return false;
      final b0 = b[0];
      final b1 = b[1];
      final b3 = b[3];
      // Reject unspecified (0.x.x.x), multicast/reserved (>=224), broadcast (255.255.255.255)
      if (b0 == 0 || b0 >= 224) return false;
      if (b3 == 255) return false;
      if (b0 == 127) {
        return allowLoopback && clean == '127.0.0.1';
      }
      // RFC1918 private LAN ranges only: 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16
      if (b0 == 10) return true;
      if (b0 == 172 && b1 >= 16 && b1 <= 31) return true;
      if (b0 == 192 && b1 == 168) return true;
      return false;
    }

    if (addr.type == InternetAddressType.IPv6) {
      if (addr.isLoopback) return allowLoopback;
      if (addr.isMulticast) return false;
      final b = addr.rawAddress;
      if (b.length != 16) return false;
      // Reject :: (all zero)
      if (isAllZeroBytes(b)) return false;
      // ULA fc00::/7 or link-local fe80::/10
      final isUla = (b[0] & 0xfe) == 0xfc;
      final isLinkLocal = b[0] == 0xfe && (b[1] & 0xc0) == 0x80;
      return isUla || isLinkLocal;
    }

    return false;
  }

  /// Generates a cryptographically secure 6-digit pairing PIN
  static String generateSixDigitPin() {
    final rand = Random.secure();
    final code = rand.nextInt(1000000);
    return code.toString().padLeft(6, '0');
  }

  /// Computes a 128-bit (32-hex-char) SHA-256 fingerprint of a public key.
  static String computePubKeyFingerprint(List<int> pubKeyBytes) {
    return CryptoService.sha256HexBytes(pubKeyBytes).substring(0, 32).toLowerCase();
  }

  /// Derives a 6-digit Short Authentication String (SAS) bound to the session key & transcript.
  static String derivePairingSas(
    List<int> sessionKeyBytes,
    String senderPubKeyB64,
    String receiverPubKeyB64,
  ) {
    final digest = crypto_pkg.Hmac(crypto_pkg.sha256, sessionKeyBytes)
        .convert(utf8.encode('multipad_pair_sas_v2:$senderPubKeyB64:$receiverPubKeyB64'))
        .bytes;
    final val = ((digest[0] & 0x7f) << 24) |
        ((digest[1] & 0xff) << 16) |
        ((digest[2] & 0xff) << 8) |
        (digest[3] & 0xff);
    return (val % 1000000).toString().padLeft(6, '0');
  }

  /// Generates a strong 16-char transfer passphrase grouped as XXXX-XXXX-XXXX-XXXX.
  static String generateStrongTransferPassphrase() {
    const alphabet = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
    final rand = Random.secure();
    final groups = List<String>.generate(4, (_) {
      return List<String>.generate(
        4,
        (_) => alphabet[rand.nextInt(alphabet.length)],
      ).join();
    });
    return groups.join('-');
  }

  /// Creates an active LAN host session to pair a second device
  Future<PairingHostSession> startHostSession({
    required PairingPayload payload,
    required void Function(PairingHostStatus status, String message) onStatusChanged,
    Future<bool> Function(String sasCode, String peerIp)? onManualApprovalRequired,
  }) async {
    final pin = generateSixDigitPin();
    final session = PairingHostSession(
      pin: pin,
      payload: payload,
      cryptoService: _cryptoService,
      onStatusChanged: onStatusChanged,
      onManualApprovalRequired: onManualApprovalRequired,
    );
    await session.start();
    return session;
  }

  static ParsedQrPairing? parseQrPairingUri(String raw) {
    final trimmed = raw.trim();
    // Strictly require protocol v2 (refuse v1 downgrade lacking pubkey pinning and QR secret).
    if (!trimmed.startsWith('MPPAIR:v2:')) return null;
    final parts = trimmed.split(':');
    if (parts.length != 7) return null;
    final ipsRaw = Uri.decodeComponent(parts[2]);
    final ips = ipsRaw
        .split(',')
        .map((e) => e.trim())
        .where((e) => isValidLanHostIp(e, allowLoopback: true))
        .toList();
    final port = int.tryParse(parts[3]);
    final pin = parts[4].trim();
    final pkFp = parts[5].trim().toLowerCase();
    final qrSecret = parts[6].trim();
    if (ips.isEmpty ||
        !isValidPairingPort(port) ||
        pin.length != 6 ||
        !RegExp(r'^\d{6}$').hasMatch(pin) ||
        pkFp.length != 32 ||
        !RegExp(r'^[0-9a-f]{32}$').hasMatch(pkFp) ||
        qrSecret.isEmpty) {
      return null;
    }
    return ParsedQrPairing(
      ips: ips,
      port: port!,
      pin: pin,
      protocolVersion: 2,
      expectedHostPubKeyFingerprint: pkFp,
      qrSecret: qrSecret,
    );
  }

  /// Tries multiple candidate host IPs (e.g. from QR or multi-NIC host) in order.
  /// Immediately aborts on Wrong PIN or closed/expired/rejected/MitM session rather than retrying other IPs.
  Future<PairingPayload> connectAndPairAny({
    required List<String> hostIps,
    required int port,
    required String pin,
    String? expectedHostPubKeyFingerprint,
    String? qrSecret,
    void Function(String sasCode)? onSasGenerated,
  }) async {
    if (!isValidPairingPort(port)) {
      throw Exception('Geçersiz eşleştirme portu ($port). Port 1024-65535 aralığında olmalıdır.');
    }
    final uniqueIps = <String>[];
    for (final ip in hostIps) {
      final clean = ip.trim();
      if (isValidLanHostIp(clean, allowLoopback: true) && !uniqueIps.contains(clean)) {
        uniqueIps.add(clean);
      }
    }
    if (uniqueIps.isEmpty) {
      throw Exception('Geçerli bir yerel ağ (LAN) IP adresi bulunamadı.');
    }

    if (uniqueIps.length > 1) {
      final results = await Future.wait(
        uniqueIps.map((ip) async {
          try {
            final socket = await Socket.connect(
              ip,
              port,
              timeout: const Duration(milliseconds: 1500),
            );
            socket.destroy();
            return true;
          } catch (_) {
            return false;
          }
        }),
      );
      final reachable = <String>[];
      final unreachable = <String>[];
      for (var i = 0; i < uniqueIps.length; i++) {
        if (results[i]) {
          reachable.add(uniqueIps[i]);
        } else {
          unreachable.add(uniqueIps[i]);
        }
      }
      uniqueIps
        ..clear()
        ..addAll(reachable)
        ..addAll(unreachable);
    }

    Object? lastError;
    for (final ip in uniqueIps) {
      try {
        return await connectAndPair(
          hostIp: ip,
          port: port,
          pin: pin,
          expectedHostPubKeyFingerprint: expectedHostPubKeyFingerprint,
          qrSecret: qrSecret,
          onSasGenerated: onSasGenerated,
        );
      } catch (e) {
        final msg = e.toString();
        // Do not retry different NICs on authentication/lockout/MitM/rejection errors
        if (msg.contains('PIN kodu hatalı') ||
            msg.contains('Oturum güvenlik nedeniyle kapatıldı') ||
            msg.contains('süresi doldu') ||
            msg.contains('6 haneli') ||
            msg.contains('parmak izi') ||
            msg.contains('reddedildi') ||
            msg.contains('protokol') ||
            msg.contains('Geçersiz')) {
          rethrow;
        }
        lastError = e;
      }
    }
    throw lastError ?? Exception('Hiçbir IP adresi üzerinden bağlantı kurulamadı.');
  }

  /// Connects to a discovered or manually typed LAN host and completes X25519 + PIN key exchange
  Future<PairingPayload> connectAndPair({
    required String hostIp,
    required int port,
    required String pin,
    String? expectedHostPubKeyFingerprint,
    String? qrSecret,
    void Function(String sasCode)? onSasGenerated,
  }) async {
    final cleanHost = hostIp.trim();
    if (!isValidLanHostIp(cleanHost, allowLoopback: true)) {
      throw Exception('Geçersiz yerel ağ (LAN) IP adresi: $hostIp');
    }
    if (!isValidPairingPort(port)) {
      throw Exception('Geçersiz eşleştirme portu ($port). Port 1024-65535 aralığında olmalıdır.');
    }
    final cleanPin = pin.replaceAll(RegExp(r'\s+'), '');
    if (cleanPin.length != 6 || !RegExp(r'^\d{6}$').hasMatch(cleanPin)) {
      throw Exception('Lütfen 6 haneli eşleştirme PIN kodunu girin.');
    }

    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 6)
      ..findProxy = (_) => 'DIRECT';
    List<int>? sessionKeyBytes;
    List<int>? sharedBytes;

    try {
      // 1. Fetch ephemeral CPace-X25519 public element & salt from host
      final infoUri = Uri(scheme: 'http', host: cleanHost, port: port, path: '/info');
      final infoReq = await client.getUrl(infoUri);
      final infoRes = await infoReq.close().timeout(const Duration(seconds: 6));

      if (infoRes.statusCode == HttpStatus.gone) {
        throw Exception('Eşleştirme oturumu kapandı veya süresi doldu.');
      }
      if (infoRes.statusCode != HttpStatus.ok) {
        throw Exception('Cihaza bağlanılamadı (HTTP ${infoRes.statusCode}).');
      }

      final infoStr = await readBoundedUtf8Stream(
        infoRes,
        maxBytes: maxInfoResponseBytes,
      );
      final infoMap = jsonDecode(infoStr) as Map<String, dynamic>;
      final protocolVersion = (infoMap['v'] as num?)?.toInt() ?? 0;
      // Refuse v2 -> v1 protocol downgrade strictly.
      if (protocolVersion < 2) {
        throw Exception(
          'Güvenlik uyarısı: Eski veya desteklenmeyen eşleştirme protokolü (v1) reddedildi.',
        );
      }

      final senderPubKeyBase64 = infoMap['senderPubKey'] as String;
      final senderPubKeyBytes = base64Decode(senderPubKeyBase64);
      if (senderPubKeyBytes.length != 32 || isAllZeroBytes(senderPubKeyBytes)) {
        throw Exception('Geçersiz cihaz açık anahtarı.');
      }
      final actualFp = computePubKeyFingerprint(senderPubKeyBytes);
      if (expectedHostPubKeyFingerprint != null &&
          expectedHostPubKeyFingerprint.isNotEmpty &&
          !CryptoService.constantTimeStringEquals(
            actualFp,
            expectedHostPubKeyFingerprint.toLowerCase(),
          )) {
        throw Exception(
          'Güvenlik uyarısı: Cihaz açık anahtar parmak izi QR koduyla eşleşmiyor (olası ağ müdahalesi / MitM).',
        );
      }
      final saltBytes = base64Decode(infoMap['salt'] as String);
      if (saltBytes.length < 16) {
        throw Exception('Geçersiz eşleştirme tuzu (salt).');
      }

      // 2. Compute CPace-X25519 PAKE keypair + HKDF session key bound to PIN & transcript
      final x25519 = X25519();
      final hkdf = Hkdf(hmac: Hmac.sha256(), outputLength: 32);

      final generatorPoint = SimplePublicKey(
        derivePakeGenerator(cleanPin, saltBytes),
        type: KeyPairType.x25519,
      );
      SimpleKeyPair? receiverKeyPair;
      Uint8List? ybBytes;
      for (var attempt = 0; attempt < 4; attempt++) {
        final kp = await x25519.newKeyPair();
        final ybSecret = await x25519.sharedSecretKey(
          keyPair: kp,
          remotePublicKey: generatorPoint,
        );
        final candidate = Uint8List.fromList(await ybSecret.extractBytes());
        if (!isAllZeroBytes(candidate)) {
          receiverKeyPair = kp;
          ybBytes = candidate;
          break;
        }
      }
      if (receiverKeyPair == null || ybBytes == null) {
        throw Exception('Eşleştirme anahtarı üretilemedi.');
      }
      final receiverPubKeyBase64 = base64Encode(ybBytes);
      CryptoService.wipe(ybBytes);

      final senderPubKey = SimplePublicKey(
        senderPubKeyBytes,
        type: KeyPairType.x25519,
      );

      final sharedSecret = await x25519.sharedSecretKey(
        keyPair: receiverKeyPair,
        remotePublicKey: senderPubKey,
      );
      sharedBytes = Uint8List.fromList(await sharedSecret.extractBytes());
      if (isAllZeroBytes(sharedBytes)) {
        throw Exception('Güvenlik uyarısı: Zayıf veya geçersiz anahtar değişimi reddedildi.');
      }

      final hkdfInfo =
          'multipad_lan_pair_v2:$cleanPin:$senderPubKeyBase64:$receiverPubKeyBase64';
      final derivedKey = await hkdf.deriveKey(
        secretKey: sharedSecret,
        nonce: saltBytes,
        info: utf8.encode(hkdfInfo),
      );
      sessionKeyBytes = Uint8List.fromList(await derivedKey.extractBytes());

      final proof = crypto_pkg.Hmac(crypto_pkg.sha256, sessionKeyBytes)
          .convert(utf8.encode('multipad_pair_verify_v2'))
          .bytes;

      final sas = derivePairingSas(
        sessionKeyBytes,
        senderPubKeyBase64,
        receiverPubKeyBase64,
      );
      onSasGenerated?.call(sas);

      String? qrProofB64;
      if (qrSecret != null && qrSecret.isNotEmpty) {
        final qrProof = crypto_pkg.Hmac(crypto_pkg.sha256, sessionKeyBytes)
            .convert(utf8.encode('multipad_qr_pinned_v2:$qrSecret'))
            .bytes;
        qrProofB64 = base64Encode(qrProof);
      }

      // 3. Send PAKE public element & HMAC proof
      final pairUri = Uri(scheme: 'http', host: cleanHost, port: port, path: '/pair');
      final pairReq = await client.postUrl(pairUri);
      pairReq.headers.contentType = ContentType.json;
      pairReq.write(jsonEncode({
        'v': 2,
        'receiverPubKey': receiverPubKeyBase64,
        'proof': base64Encode(proof),
        if (qrProofB64 != null) 'qrProof': qrProofB64,
      }));

      final pairTimeout = Duration(
        seconds: (qrSecret == null || qrSecret.isEmpty) ? 65 : 8,
      );
      final pairRes = await pairReq.close().timeout(pairTimeout);
      final pairBodyStr = await readBoundedUtf8Stream(
        pairRes,
        maxBytes: maxPairResponseBytes,
      );

      if (pairRes.statusCode == HttpStatus.forbidden) {
        final err = jsonDecode(pairBodyStr) as Map<String, dynamic>;
        if (err['rejected'] == true) {
          throw Exception('Eşleştirme ana cihaz tarafından reddedildi.');
        }
        final left = err['attemptsLeft'] ?? 0;
        throw Exception('PIN kodu hatalı! Kalan hak: $left');
      }
      if (pairRes.statusCode == HttpStatus.gone) {
        throw Exception('Oturum güvenlik nedeniyle kapatıldı. Karşı cihazda yeni kod üretin.');
      }
      if (pairRes.statusCode == HttpStatus.conflict) {
        throw Exception('Ana cihazda başka bir eşleştirme onayı bekleniyor. Lütfen biraz sonra tekrar deneyin.');
      }
      if (pairRes.statusCode == HttpStatus.upgradeRequired) {
        throw Exception('Güvenlik uyarısı: Protokol v2 gereklidir.');
      }
      if (pairRes.statusCode != HttpStatus.ok) {
        throw Exception('Eşleştirme başarısız oldu (${pairRes.statusCode}).');
      }

      // 4. Decrypt AES-256-GCM pairing package (strictly v2 with AAD)
      final encryptedMap = jsonDecode(pairBodyStr) as Map<String, dynamic>;
      final respVersion = (encryptedMap['v'] as num?)?.toInt() ?? 0;
      if (respVersion < 2) {
        throw Exception('Güvenlik uyarısı: Sunucu yanıtı v1 protokolüne düşürüldü (reddedildi).');
      }
      final respAad = utf8.encode(
        'multipad:lan_pair:v2:$senderPubKeyBase64:$receiverPubKeyBase64',
      );
      final decryptedJson = await _cryptoService.decryptData(
        ciphertextBase64: encryptedMap['ciphertext'] as String,
        ivBase64: encryptedMap['iv'] as String,
        macBase64: encryptedMap['mac'] as String,
        masterKey: sessionKeyBytes,
        aad: respAad,
      );

      return PairingPayload.fromJsonString(decryptedJson);
    } finally {
      CryptoService.wipe(sessionKeyBytes);
      CryptoService.wipe(sharedBytes);
      client.close();
    }
  }

  /// Listens for LAN UDP broadcasts from host devices
  static Future<RawDatagramSocket?> startDiscoveryListener(
    void Function(DiscoveredPairingDevice device) onDeviceFound,
  ) async {
    try {
      final socket = await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        PairingHostSession.discoveryUdpPort,
        reuseAddress: true,
      );
      socket.listen((event) {
        if (event == RawSocketEvent.read) {
          final datagram = socket.receive();
          if (datagram == null) return;
          try {
            if (datagram.data.length > maxUdpBeaconBytes) return;
            final msg = utf8.decode(datagram.data);
            final decoded = jsonDecode(msg);
            if (decoded is! Map<String, dynamic>) return;
            final data = decoded;
            final rawPort = data['port'];
            final port = rawPort is int ? rawPort : int.tryParse(rawPort?.toString() ?? '');
            if (data['app'] == 'MultiPad' && isValidPairingPort(port)) {
              final ips = (data['ips'] as List<dynamic>?)
                      ?.map((e) => e.toString().trim())
                      .where((e) => isValidLanHostIp(e, allowLoopback: false))
                      .toList() ??
                  [];
              final senderIp = datagram.address.address;
              final validSenderIp = isValidLanHostIp(senderIp, allowLoopback: true)
                  ? senderIp
                  : '';
              final preferredIp = validSenderIp.isNotEmpty
                  ? validSenderIp
                  : (ips.isNotEmpty ? ips.first : '');
              if (preferredIp.isEmpty) return;

              final combinedIps = <String>[
                preferredIp,
                ...ips.where((ip) => ip != preferredIp),
              ];

              final rawSessionId = (data['id'] as String? ?? preferredIp).trim();
              final rawDeviceName = (data['device'] as String? ?? 'MultiPad Cihazı').trim();
              onDeviceFound(DiscoveredPairingDevice(
                sessionId: rawSessionId.length > 64 ? rawSessionId.substring(0, 64) : rawSessionId,
                deviceName: rawDeviceName.length > 80 ? rawDeviceName.substring(0, 80) : rawDeviceName,
                ip: preferredIp,
                allIps: combinedIps,
                port: port!,
                lastSeen: DateTime.now(),
              ));
            }
          } catch (_) {}
        }
      });
      return socket;
    } catch (e) {
      debugPrint('Could not bind UDP discovery listener: $e');
      return null;
    }
  }

  /// Exports a portable encrypted setup token (`MPSETUP:...`) for remote / different-network transfer
  Future<String> createEncryptedSetupToken({
    required PairingPayload payload,
    required String passphrase,
  }) async {
    final cleanPass = passphrase.trim();
    if (cleanPass.length < 10) {
      throw Exception('Aktarım şifresi en az 10 karakter olmalıdır.');
    }

    final salt = _cryptoService.generateArgon2idSalt();
    List<int>? key;
    try {
      key = await _cryptoService.deriveMasterKey(cleanPass, salt);
      final encrypted = await _cryptoService.encryptData(
        payload.toJsonString(),
        key,
        aad: utf8.encode('multipad:mpsetup:v3:$salt'),
      );
      final wrapper = jsonEncode({
        'v': 3,
        's': salt,
        'iv': encrypted.iv,
        'mac': encrypted.mac,
        'd': encrypted.ciphertext,
      });
      return 'MPSETUP:${base64UrlEncode(utf8.encode(wrapper))}';
    } finally {
      CryptoService.wipe(key);
    }
  }

  /// Decrypts a portable `MPSETUP:...` token using the passphrase
  Future<PairingPayload> parseEncryptedSetupToken({
    required String token,
    required String passphrase,
  }) async {
    String clean = token.trim();
    if (!clean.startsWith('MPSETUP:')) {
      throw Exception('Geçersiz kurulum kodu biçimi. Kod "MPSETUP:" ile başlamalıdır.');
    }
    clean = clean.substring('MPSETUP:'.length).trim();

    List<int>? key;
    try {
      final wrapperJson = utf8.decode(base64Url.decode(clean));
      final wrapper = jsonDecode(wrapperJson) as Map<String, dynamic>;
      final version = (wrapper['v'] as num?)?.toInt() ?? 1;
      final salt = wrapper['s'] as String;
      final iv = wrapper['iv'] as String;
      final mac = wrapper['mac'] as String;
      final data = wrapper['d'] as String;

      key = await _cryptoService.deriveMasterKey(passphrase.trim(), salt);
      final aad = version >= 3
          ? utf8.encode('multipad:mpsetup:v3:$salt')
          : const <int>[];
      final decryptedJson = await _cryptoService.decryptData(
        ciphertextBase64: data,
        ivBase64: iv,
        macBase64: mac,
        masterKey: key,
        aad: aad,
      );

      return PairingPayload.fromJsonString(decryptedJson);
    } catch (e) {
      throw Exception('Aktarım kodu çözülemedi. PIN/şifre hatalı veya kod eksik kopyalanmış olabilir.');
    } finally {
      CryptoService.wipe(key);
    }
  }
}
