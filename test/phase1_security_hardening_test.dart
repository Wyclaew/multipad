import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:multipad/constants.dart';
import 'package:multipad/providers/auth_provider.dart';
import 'package:multipad/services/brand_icon_service.dart';
import 'package:multipad/services/crypto_service.dart';
import 'package:multipad/services/database_service.dart';
import 'package:multipad/services/pairing_service.dart';
import 'package:multipad/services/security_log_service.dart';
import 'package:multipad/services/update_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _RealLoopbackHttpOverrides extends HttpOverrides {}

Future<T> _withRealLoopbackHttp<T>(Future<T> Function() action) {
  return HttpOverrides.runWithHttpOverrides(
    action,
    _RealLoopbackHttpOverrides(),
  );
}

Uint8List _valid1x1PngBytes() => Uint8List.fromList(<int>[
      0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
      0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
      0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
      0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
      0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41,
      0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
      0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00,
      0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
      0x42, 0x60, 0x82,
    ]);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    BrandIconService.instance.resetForTesting();
    DatabaseService.configureForTesting(dbPath: inMemoryDatabasePath);
  });

  tearDown(() async {
    BrandIconService.instance.resetForTesting();
    await DatabaseService.closeForTesting();
  });

  group('Phase 1 CryptoService AAD & Quick PIN Argon2id+Pepper', () {
    test('AES-GCM AAD binds context and rejects tampered AAD', () async {
      final crypto = CryptoService();
      final key = crypto.generateRandomBytes(32);
      final enc = await crypto.encryptData(
        'secret-payload',
        key,
        aad: utf8.encode('multipad:test:v1:id1'),
      );

      final ok = await crypto.decryptData(
        ciphertextBase64: enc.ciphertext,
        ivBase64: enc.iv,
        macBase64: enc.mac,
        masterKey: key,
        aad: utf8.encode('multipad:test:v1:id1'),
      );
      expect(ok, 'secret-payload');

      await expectLater(
        () => crypto.decryptData(
          ciphertextBase64: enc.ciphertext,
          ivBase64: enc.iv,
          macBase64: enc.mac,
          masterKey: key,
          aad: utf8.encode('multipad:test:v1:id2'),
        ),
        throwsA(anything),
      );
      CryptoService.wipe(key);
    });

    test('derivePinWrappingKeyV2 derives Argon2id+pepper key and rejects wrong pepper', () async {
      final crypto = CryptoService();
      final saltSpec = crypto.generateQuickPinArgon2idSalt();
      expect(CryptoService.isArgon2idPinSalt(saltSpec), isTrue);

      final pepperA = crypto.generateRandomBytes(32);
      final pepperB = crypto.generateRandomBytes(32);

      final k1 = await crypto.derivePinWrappingKeyV2('654321', saltSpec, pepperA);
      final k2 = await crypto.derivePinWrappingKeyV2('654321', saltSpec, pepperA);
      final kWrongPepper = await crypto.derivePinWrappingKeyV2('654321', saltSpec, pepperB);

      expect(k1.length, 32);
      expect(CryptoService.constantTimeEquals(k1, k2), isTrue);
      expect(CryptoService.constantTimeEquals(k1, kWrongPepper), isFalse);
    });
  });

  group('Phase 1 AuthProvider Quick PIN, Signed Fail Counter & 2FA Clock Skew', () {
    test('enforces >= 6 digits for new Quick PIN, uses Argon2id+pepper, and unlocks cleanly', () async {
      final auth = AuthProvider();
      addTearDown(auth.dispose);
      await auth.register(
        email: 'pin6@example.com',
        masterPassword: 'StrongMasterPassword#2026',
        useArgon2id: false,
      );

      expect(await auth.enableQuickPin('1234'), isFalse);
      expect(await auth.enableQuickPin('12345'), isFalse);
      expect(await auth.enableQuickPin('654321'), isTrue);
      expect(auth.isLegacyQuickPin, isFalse);

      final prefs = await SharedPreferences.getInstance();
      final savedSalt = prefs.getString(AppConstants.keyQuickPinSalt);
      expect(savedSalt, isNotNull);
      expect(CryptoService.isArgon2idPinSalt(savedSalt!), isTrue);

      auth.lockVault();
      expect(auth.isUnlocked, isFalse);

      expect(await auth.unlockWithQuickPin('654321'), isTrue);
      expect(auth.isUnlocked, isTrue);
    });

    test('legacy PBKDF2 4-digit Quick PIN still unlocks and flags isLegacyQuickPin', () async {
      final crypto = CryptoService();
      final auth = AuthProvider(cryptoService: crypto);
      addTearDown(auth.dispose);
      await auth.register(
        email: 'legacypin@example.com',
        masterPassword: 'StrongMasterPassword#2026',
        useArgon2id: false,
      );
      final mk = List<int>.from(auth.masterKey!);
      auth.lockVault();

      // Seed a legacy v1 PBKDF2 4-digit PIN wrap
      final legacySalt = base64Encode(crypto.generateRandomBytes(16));
      final legacyWrapKey = await crypto.derivePinWrappingKey('4321', legacySalt);
      final wrapped = await crypto.encryptData(base64Encode(mk), legacyWrapKey);

      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(AppConstants.keyQuickPinEnabled, true);
      await prefs.setString(AppConstants.keyQuickPinSalt, legacySalt);
      await prefs.setInt(AppConstants.keyQuickPinFailedAttempts, 0);
      const storage = FlutterSecureStorage(
        aOptions: AndroidOptions(encryptedSharedPreferences: true),
        mOptions: MacOsOptions(useDataProtectionKeyChain: false),
      );
      await storage.write(
        key: AppConstants.keyQuickPinWrappedMasterKey,
        value: jsonEncode(wrapped),
      );

      await auth.refreshSecurityState();
      expect(auth.isQuickPinEnabled, isTrue);
      expect(auth.isLegacyQuickPin, isTrue);

      expect(await auth.unlockWithQuickPin('4321'), isTrue);
      expect(auth.isUnlocked, isTrue);
    });

    test('tampering SharedPreferences Quick PIN fail counter fails closed and disables Quick PIN', () async {
      final auth = AuthProvider();
      addTearDown(auth.dispose);
      await auth.register(
        email: 'tamperpin@example.com',
        masterPassword: 'StrongMasterPassword#2026',
        useArgon2id: false,
      );
      expect(await auth.enableQuickPin('654321'), isTrue);
      auth.lockVault();

      // 1 wrong PIN attempt -> signed counter = 1
      expect(await auth.unlockWithQuickPin('000000'), isFalse);

      // Attacker resets SharedPreferences fail counter back to 0
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(AppConstants.keyQuickPinFailedAttempts, 0);

      // Even with the right PIN, tamper detection disables Quick PIN cleanly
      expect(await auth.unlockWithQuickPin('654321'), isFalse);
      expect(auth.isQuickPinEnabled, isFalse);
      expect(auth.isUnlocked, isFalse);
    });

    test('isTwoFactorPromptDue tolerates <= 5 min clock skew and rejects > 5 min backward clock skew', () {
      final auth = AuthProvider();
      addTearDown(auth.dispose);
      final now = DateTime.utc(2026, 12, 9, 12, 0, 0);

      // Verified 2 minutes "in the future" (small NTP drift) -> tolerated
      auth.setTwoFactorLastVerifiedForTesting(now.add(const Duration(minutes: 2)));
      expect(auth.isTwoFactorPromptDue(now: now, intervalDays: 30), isFalse);

      // Clock rolled back 1 day -> forces 2FA prompt
      auth.setTwoFactorLastVerifiedForTesting(now.add(const Duration(days: 1)));
      expect(auth.isTwoFactorPromptDue(now: now, intervalDays: 30), isTrue);
    });
  });

  group('Phase 1 SecurityLogService AAD & Signed Lockout State', () {
    test('decrypts both AAD v1 logs and legacy no-AAD logs', () async {
      final logService = SecurityLogService();
      await logService.logEvent(SecurityEventType.unlockSuccess, 'AAD protected event');

      // Also insert a legacy no-AAD log row directly
      final db = await DatabaseService.database;
      final storage = const FlutterSecureStorage(
        aOptions: AndroidOptions(encryptedSharedPreferences: true),
        mOptions: MacOsOptions(useDataProtectionKeyChain: false),
        wOptions: WindowsOptions(useBackwardCompatibility: true),
      );
      final keyB64 = await storage.read(key: AppConstants.keySecurityLogKey);
      final key = base64Decode(keyB64!);
      final legacyEnc = await CryptoService().encryptData(
        jsonEncode({
          'id': 'legacy-1',
          'timestamp': DateTime.utc(2026, 1, 1).toIso8601String(),
          'type': 'unlockSuccess',
          'detail': 'Legacy unauthenticated-AAD log',
          'isWarning': false,
        }),
        key,
      );
      await db.insert('security_logs', {
        'id': 'legacy-1',
        'created_at': DateTime.utc(2026, 1, 1).toIso8601String(),
        'ciphertext': legacyEnc.ciphertext,
        'iv': legacyEnc.iv,
        'mac': legacyEnc.mac,
      });

      final logs = await logService.loadLogs();
      expect(logs.any((e) => e.detail == 'AAD protected event'), isTrue);
      expect(logs.any((e) => e.detail == 'Legacy unauthenticated-AAD log'), isTrue);
    });

    test('detects and defeats SharedPreferences lockout reset via HMAC signed secure state', () async {
      final logService = SecurityLogService();
      for (int i = 0; i < 3; i++) {
        await logService.recordFailedAttempt(sourceLabel: 'Test');
      }
      expect(await logService.getFailedAttempts(), 3);
      expect(await logService.isBiometricTemporarilyDisabled(), isTrue);
      expect((await logService.getRemainingLockout()).inSeconds, greaterThan(0));

      // Attacker clears SharedPreferences lockout keys
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(AppConstants.keyFailedAttempts);
      await prefs.remove(AppConstants.keyLockoutUntilIso);
      await prefs.remove(AppConstants.keyBiometricDisabledDueToFailures);

      // Signed state in SecureStorage automatically restores & enforces lockout
      expect(await logService.getFailedAttempts(), 3);
      expect(await logService.isBiometricTemporarilyDisabled(), isTrue);
      expect((await logService.getRemainingLockout()).inSeconds, greaterThan(0));
    });
  });

  group('Phase 1 PairingService MitM Defense, SAS & MPSETUP v3', () {
    PairingPayload samplePayload() => PairingPayload(
          supabaseUrl: 'https://example.supabase.co',
          supabaseAnonKey: 'anon',
          email: 'pair@example.com',
          masterSalt: 'v2:argon2id:m19456:t2:p1:c2FsdF9ieXRlc18xNmJ5dGVz',
          masterKeyBase64: 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=',
        );

    test('QR fingerprint mismatch aborts BEFORE /pair (MitM protection)', () async {
      await _withRealLoopbackHttp(() async {
        final pairing = PairingService(CryptoService());
        final session = await pairing.startHostSession(
          payload: samplePayload(),
          onStatusChanged: (_, __) {},
        );
        addTearDown(session.stop);

        final qr = session.buildQrPairingUri();
        final parsed = PairingService.parseQrPairingUri(qr)!;
        const forgedFp = '00000000000000000000000000000000';

        await expectLater(
          () => pairing.connectAndPair(
            hostIp: '127.0.0.1',
            port: parsed.port,
            pin: parsed.pin,
            expectedHostPubKeyFingerprint: forgedFp,
            qrSecret: parsed.qrSecret,
          ),
          throwsA(predicate((e) => e.toString().contains('parmak izi'))),
        );
      });
    });

    test('manual PIN pairing requires SAS approval when no QR secret is present', () async {
      await _withRealLoopbackHttp(() async {
        final pairing = PairingService(CryptoService());
        String? hostSas;
        String? clientSas;

        final session = await pairing.startHostSession(
          payload: samplePayload(),
          onStatusChanged: (_, __) {},
          onManualApprovalRequired: (sas, _) async {
            hostSas = sas;
            return true;
          },
        );
        addTearDown(session.stop);

        final received = await pairing.connectAndPair(
          hostIp: '127.0.0.1',
          port: session.serverPort!,
          pin: session.pin,
          onSasGenerated: (sas) => clientSas = sas,
        );

        expect(hostSas, isNotNull);
        expect(clientSas, isNotNull);
        expect(hostSas, equals(clientSas));
        expect(received.email, 'pair@example.com');
      });
    });

    test('manual PIN pairing rejects transfer when host declines SAS approval', () async {
      await _withRealLoopbackHttp(() async {
        final pairing = PairingService(CryptoService());
        final session = await pairing.startHostSession(
          payload: samplePayload(),
          onStatusChanged: (_, __) {},
          onManualApprovalRequired: (_, __) async => false,
        );
        addTearDown(session.stop);

        await expectLater(
          () => pairing.connectAndPair(
            hostIp: '127.0.0.1',
            port: session.serverPort!,
            pin: session.pin,
          ),
          throwsA(predicate((e) => e.toString().contains('reddedildi'))),
        );
      });
    });

    test('MPSETUP v3 enforces >= 10 chars, binds salt via AAD, and reads legacy v2 6-char tokens', () async {
      final crypto = CryptoService();
      final pairing = PairingService(crypto);
      final payload = samplePayload();

      // Create a legacy v2 token directly (6-char passphrase, no AAD)
      final legacySalt = crypto.generateArgon2idSalt();
      final legacyKey = await crypto.deriveMasterKey('123456', legacySalt);
      final legacyEnc = await crypto.encryptData(payload.toJsonString(), legacyKey);
      final legacyWrapper = jsonEncode({
        'v': 2,
        's': legacySalt,
        'iv': legacyEnc.iv,
        'mac': legacyEnc.mac,
        'd': legacyEnc.ciphertext,
      });
      final legacyToken = 'MPSETUP:${base64UrlEncode(utf8.encode(legacyWrapper))}';

      final decodedLegacy = await pairing.parseEncryptedSetupToken(
        token: legacyToken,
        passphrase: '123456',
      );
      expect(decodedLegacy.email, payload.email);

      // v3 rejects < 10 chars and creates v3 token
      await expectLater(
        () => pairing.createEncryptedSetupToken(
          payload: payload,
          passphrase: 'short99',
        ),
        throwsException,
      );
      final v3Token = await pairing.createEncryptedSetupToken(
        payload: payload,
        passphrase: PairingService.generateStrongTransferPassphrase(),
      );
      expect(v3Token.startsWith('MPSETUP:'), isTrue);
    });
  });

  group('Phase 1 BrandIconService Keyed HMAC & Legacy Migration', () {
    test('migrates legacy unsalted sha256(domain).png to device-keyed HMAC filename', () async {
      final tmpDir = Directory.systemTemp.createTempSync('multipad_icon_mig_');
      addTearDown(() {
        if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
      });

      final pngBytes = _valid1x1PngBytes();
      final legacyFile = File(
        '${tmpDir.path}/${BrandIconService.hashedCacheFileName("github.com")}',
      )..writeAsBytesSync(pngBytes);
      expect(legacyFile.existsSync(), isTrue);

      final hmacKey = CryptoService().generateRandomBytes(32);
      BrandIconService.instance.debugCacheDirOverride = tmpDir;
      BrandIconService.instance.debugHmacKeyOverride = hmacKey;

      final bytes = await BrandIconService.instance.getIconBytes(
        'github.com',
        allowNetwork: false,
      );
      expect(bytes, isNotNull);
      expect(bytes, orderedEquals(pngBytes));

      // Legacy file deleted, keyed HMAC file created
      expect(legacyFile.existsSync(), isFalse);
      final keyedFile = File(
        '${tmpDir.path}/${BrandIconService.keyedCacheFileName("github.com", hmacKey)}',
      );
      expect(keyedFile.existsSync(), isTrue);
    });
  });

  group('Phase 1 UpdateService Ed25519 Signature & Required Checksum', () {
    test('verifies SHA256SUMS.TXT via Ed25519 signature and rejects tampered sums', () async {
      final ed25519 = Ed25519();
      final kp = await ed25519.newKeyPair();
      final pubKey = await kp.extractPublicKey();
      final pubB64 = base64Encode(pubKey.bytes);

      const sumsBody =
          'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa  MultiPad-macOS.dmg\n';
      final sig = await ed25519.sign(utf8.encode(sumsBody), keyPair: kp);
      final sigB64 = base64Encode(sig.bytes);

      MockClient makeClient(String sums) => MockClient((req) async {
            if (req.url.path.endsWith('/releases/latest')) {
              return http.Response(
                jsonEncode({
                  'tag_name': 'v9.9.9',
                  'body': 'Release',
                  'html_url': 'https://github.com/Wyclaew/multipad/releases/v9.9.9',
                  'assets': [
                    {
                      'name': 'MultiPad-macOS.dmg',
                      'browser_download_url': 'https://example.invalid/MultiPad-macOS.dmg',
                      'size': 1234,
                    },
                    {
                      'name': 'SHA256SUMS.TXT',
                      'browser_download_url': 'https://example.invalid/SHA256SUMS.TXT',
                      'size': sums.length,
                    },
                    {
                      'name': 'SHA256SUMS.TXT.SIG',
                      'browser_download_url': 'https://example.invalid/SHA256SUMS.TXT.SIG',
                      'size': sigB64.length,
                    },
                  ],
                }),
                200,
              );
            }
            if (req.url.path.endsWith('/SHA256SUMS.TXT')) {
              return http.Response(sums, 200);
            }
            if (req.url.path.endsWith('/SHA256SUMS.TXT.SIG')) {
              return http.Response(sigB64, 200);
            }
            return http.Response('not found', 404);
          });

      final info = await UpdateService.checkForUpdate(
        signingPublicKeyBase64Override: pubB64,
        httpClient: makeClient(sumsBody),
      );
      expect(info, isNotNull);
      expect(info!.assets.single.expectedSha256, 'a' * 64);
      expect(info.assets.single.isSignatureVerified, isTrue);

      // Tampered SHA256SUMS.TXT -> fails Ed25519 signature verification
      final tamperedInfo = await UpdateService.checkForUpdate(
        signingPublicKeyBase64Override: pubB64,
        httpClient: makeClient(
          'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb  MultiPad-macOS.dmg\n',
        ),
      );
      expect(tamperedInfo, isNotNull);
      expect(tamperedInfo!.assets.single.expectedSha256, isNull);
      expect(tamperedInfo.assets.single.isSignatureVerified, isFalse);
    });

    test('downloadAndInstall throws and deletes file when requireChecksum is true and hash is missing', () async {
      final tmpDir = Directory.systemTemp.createTempSync('multipad_upd_req_');
      addTearDown(() {
        if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
      });

      final client = MockClient((_) async => http.Response('binary', 200));
      final asset = ReleaseAsset(
        name: 'MultiPad-macOS.dmg',
        downloadUrl: 'https://example.invalid/MultiPad-macOS.dmg',
        size: 6,
        expectedSha256: null,
      );

      await expectLater(
        () => UpdateService.downloadAndInstall(
          asset,
          httpClient: client,
          tempDirProvider: () async => tmpDir,
          installImmediately: false,
          requireChecksum: true,
        ),
        throwsException,
      );
      expect(tmpDir.listSync(), isEmpty);
    });
  });
}
