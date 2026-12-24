import 'dart:convert';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart';
import 'package:uuid/uuid.dart';
import '../constants.dart';
import 'crypto_service.dart';
import 'database_service.dart';

enum SecurityEventType {
  unlockSuccess,
  unlockFailed,
  pinUnlockSuccess,
  pinUnlockFailed,
  biometricSuccess,
  biometricDisabledByFailures,
  duressUnlocked,
  lockoutTriggered,
  vaultLocked,
  masterPasswordChanged,
  kdfUpgradedToArgon2id,
  mfaChanged,
  otherSessionsSignedOut,
}

class SecurityLogEntry {
  final String id;
  final DateTime timestamp;
  final SecurityEventType type;
  final String detail;
  final bool isWarning;

  SecurityLogEntry({
    required this.id,
    required this.timestamp,
    required this.type,
    required this.detail,
    this.isWarning = false,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'timestamp': timestamp.toIso8601String(),
        'type': type.name,
        'detail': detail,
        'isWarning': isWarning,
      };

  factory SecurityLogEntry.fromJson(Map<String, dynamic> json) {
    final typeName = json['type'] as String? ?? 'unlockSuccess';
    return SecurityLogEntry(
      id: json['id'] as String? ?? '',
      timestamp: DateTime.tryParse(json['timestamp'] as String? ?? '') ??
          DateTime.now(),
      type: SecurityEventType.values.firstWhere(
        (e) => e.name == typeName,
        orElse: () => SecurityEventType.unlockSuccess,
      ),
      detail: json['detail'] as String? ?? '',
      isWarning: json['isWarning'] as bool? ?? false,
    );
  }
}

class SecurityLogService {
  static const _uuid = Uuid();
  static final Stopwatch _monotonicClock = Stopwatch()..start();
  static Duration? _monotonicLockoutDeadline;

  final CryptoService _crypto = CryptoService();
  final FlutterSecureStorage _secureStorage;
  Uint8List? _cachedLockoutHmacKey;

  @visibleForTesting
  DateTime Function() debugClock = _defaultUtcClock;

  static DateTime _defaultUtcClock() => DateTime.now().toUtc();

  @visibleForTesting
  static void resetMonotonicForTesting() {
    _monotonicLockoutDeadline = null;
  }

  SecurityLogService({FlutterSecureStorage? secureStorage})
      : _secureStorage = secureStorage ??
            const FlutterSecureStorage(
              aOptions: AndroidOptions(encryptedSharedPreferences: true),
              mOptions: MacOsOptions(useDataProtectionKeyChain: false),
              wOptions: WindowsOptions(useBackwardCompatibility: true),
            );

  Future<Uint8List> _getOrCreateDeviceLogKey() async {
    String? existing;
    try {
      existing = await _secureStorage.read(key: AppConstants.keySecurityLogKey);
    } catch (_) {
      // On macOS ad-hoc updates, a stale Keychain ACL can make read() throw
      // errSecAuthFailed (-25293). Fall through to delete + recreate cleanly.
      existing = null;
    }
    if (existing != null && existing.isNotEmpty) {
      try {
        final decoded = base64Decode(existing);
        if (decoded.length >= 32) {
          return Uint8List.fromList(decoded);
        }
      } catch (_) {}
    }
    final rawKey = _crypto.generateRandomBytes(32);
    final encoded = base64Encode(rawKey);
    try {
      await _secureStorage.delete(key: AppConstants.keySecurityLogKey);
    } catch (_) {}
    try {
      await _secureStorage.write(
        key: AppConstants.keySecurityLogKey,
        value: encoded,
      );
    } catch (_) {}
    return rawKey;
  }

  /// Appends an encrypted security event to SQLite `security_logs` (retains latest 200 events).
  Future<void> logEvent(
    SecurityEventType type,
    String detail, {
    bool isWarning = false,
  }) async {
    Uint8List? key;
    try {
      key = await _getOrCreateDeviceLogKey();
      final entry = SecurityLogEntry(
        id: _uuid.v4(),
        timestamp: DateTime.now().toUtc(),
        type: type,
        detail: detail,
        isWarning: isWarning,
      );
      final aad = utf8.encode(
        'multipad:seclog:v1:${entry.id}:${entry.timestamp.toIso8601String()}',
      );
      final enc = await _crypto.encryptData(
        jsonEncode(entry.toJson()),
        key,
        aad: aad,
      );
      final db = await DatabaseService.database;
      await db.insert(
        'security_logs',
        {
          'id': entry.id,
          'created_at': entry.timestamp.toIso8601String(),
          'ciphertext': enc.ciphertext,
          'iv': enc.iv,
          'mac': enc.mac,
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );

      // Trim oldest records beyond 200 entries
      await db.execute('''
        DELETE FROM security_logs WHERE id NOT IN (
          SELECT id FROM security_logs ORDER BY created_at DESC LIMIT 200
        )
      ''');
    } catch (_) {
      // Never crash authentication flow if local logging fails
    } finally {
      CryptoService.wipe(key);
    }
  }

  Future<List<SecurityLogEntry>> loadLogs() async {
    Uint8List? key;
    try {
      key = await _getOrCreateDeviceLogKey();
      final db = await DatabaseService.database;
      final rows = await db.query(
        'security_logs',
        orderBy: 'created_at DESC',
        limit: 200,
      );
      final entries = <SecurityLogEntry>[];
      for (final row in rows) {
        try {
          final id = row['id'] as String;
          final createdAt = row['created_at'] as String;
          final ciphertext = row['ciphertext'] as String;
          final iv = row['iv'] as String;
          final mac = row['mac'] as String;
          String plain;
          try {
            plain = await _crypto.decryptData(
              ciphertextBase64: ciphertext,
              ivBase64: iv,
              macBase64: mac,
              masterKey: key,
              aad: utf8.encode('multipad:seclog:v1:$id:$createdAt'),
            );
          } catch (_) {
            // Backward compatibility for pre-AAD legacy security_logs rows
            plain = await _crypto.decryptData(
              ciphertextBase64: ciphertext,
              ivBase64: iv,
              macBase64: mac,
              masterKey: key,
            );
          }
          entries.add(
            SecurityLogEntry.fromJson(
              Map<String, dynamic>.from(jsonDecode(plain) as Map),
            ),
          );
        } catch (_) {
          // Skip unreadable row
        }
      }
      return entries;
    } catch (_) {
      return [];
    } finally {
      CryptoService.wipe(key);
    }
  }

  Future<void> clearLogs() async {
    final db = await DatabaseService.database;
    await db.delete('security_logs');
  }

  /// Purges all local security logs, lockout state, and HMAC/log keys on logout.
  Future<void> clearAllSecurityStateForLogout() async {
    _monotonicLockoutDeadline = null;
    CryptoService.wipe(_cachedLockoutHmacKey);
    _cachedLockoutHmacKey = null;
    try {
      await clearLogs();
    } catch (_) {}
    for (final k in const [
      AppConstants.keySecurityLogKey,
      AppConstants.keyLockoutIntegrityKey,
      AppConstants.keyLockoutSignedState,
    ]) {
      try {
        await _secureStorage.delete(key: k);
      } catch (_) {}
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(AppConstants.keyFailedAttempts);
      await prefs.remove(AppConstants.keyLockoutUntilIso);
      await prefs.remove(AppConstants.keyBiometricDisabledDueToFailures);
    } catch (_) {}
  }

  // --- Brute-Force Attempt Lockout State (HMAC-protected against local tampering) ---

  Future<({Uint8List? key, bool readError})> _readExistingLockoutIntegrityKey() async {
    if (_cachedLockoutHmacKey != null && _cachedLockoutHmacKey!.length >= 32) {
      return (key: _cachedLockoutHmacKey, readError: false);
    }
    try {
      final existing = await _secureStorage.read(key: AppConstants.keyLockoutIntegrityKey);
      if (existing != null && existing.isNotEmpty) {
        final decoded = base64Decode(existing);
        if (decoded.length >= 32) {
          _cachedLockoutHmacKey = Uint8List.fromList(decoded);
          return (key: _cachedLockoutHmacKey, readError: false);
        }
      }
      return (key: null, readError: false);
    } catch (_) {
      return (key: null, readError: true);
    }
  }

  Future<Uint8List> _getOrCreateLockoutIntegrityKey() async {
    final existing = await _readExistingLockoutIntegrityKey();
    if (existing.key != null) {
      return existing.key!;
    }
    if (existing.readError) {
      throw StateError('Unable to read lockout integrity key from secure storage');
    }

    final rawKey = _crypto.generateRandomBytes(32);
    _cachedLockoutHmacKey = rawKey;
    final encoded = base64Encode(rawKey);
    try {
      await _secureStorage.delete(key: AppConstants.keyLockoutIntegrityKey);
    } catch (_) {}
    await _secureStorage.write(
      key: AppConstants.keyLockoutIntegrityKey,
      value: encoded,
    );
    return rawKey;
  }

  Future<void> _writeSignedLockoutState({
    required int failedCount,
    required String? lockoutIso,
    required bool bioDisabled,
  }) async {
    try {
      final key = await _getOrCreateLockoutIntegrityKey();
      final nowIso = debugClock().toUtc().toIso8601String();
      final canonical =
          '$failedCount|${lockoutIso ?? ""}|${bioDisabled ? 1 : 0}|$nowIso';
      final sig = CryptoService.hmacSha256Base64(
        key,
        'multipad:lockout:v2:$canonical',
      );
      final signed = 'v2|$canonical|$sig';
      try {
        await _secureStorage.delete(key: AppConstants.keyLockoutSignedState);
      } catch (_) {}
      await _secureStorage.write(
        key: AppConstants.keyLockoutSignedState,
        value: signed,
      );
    } catch (_) {
      // Best-effort in environments without secure storage backend
    }
  }

  void _recordMonotonicLockout(Duration remaining) {
    if (remaining <= Duration.zero) return;
    final candidate = _monotonicClock.elapsed + remaining;
    if (_monotonicLockoutDeadline == null ||
        candidate > _monotonicLockoutDeadline!) {
      _monotonicLockoutDeadline = candidate;
    }
  }

  Duration _monotonicRemaining() {
    final deadline = _monotonicLockoutDeadline;
    if (deadline == null) return Duration.zero;
    final rem = deadline - _monotonicClock.elapsed;
    if (rem <= Duration.zero) {
      _monotonicLockoutDeadline = null;
      return Duration.zero;
    }
    return rem;
  }

  Future<({int failedCount, DateTime? lockoutUntil, bool bioDisabled})>
      _loadVerifiedLockoutState(SharedPreferences prefs) async {
    final prefsFailed = prefs.getInt(AppConstants.keyFailedAttempts) ?? 0;
    final prefsLockoutIso = prefs.getString(AppConstants.keyLockoutUntilIso);
    final prefsLockoutUntil = (prefsLockoutIso != null && prefsLockoutIso.isNotEmpty)
        ? DateTime.tryParse(prefsLockoutIso)
        : null;
    final prefsBioDisabled =
        prefs.getBool(AppConstants.keyBiometricDisabledDueToFailures) ?? false;

    String? signedRaw;
    try {
      signedRaw = await _secureStorage.read(key: AppConstants.keyLockoutSignedState);
    } catch (_) {
      // Fail closed on secure storage read errors
      return _failClosedLockoutState(prefs, prefsFailed);
    }

    if (signedRaw == null || signedRaw.isEmpty) {
      // If a lockout integrity key already exists (or lockout prefs already indicate failures),
      // absence of the signed lockout record indicates tampering/deletion -> fail closed!
      final keyCheck = await _readExistingLockoutIntegrityKey();
      if (keyCheck.readError || keyCheck.key != null) {
        return _failClosedLockoutState(prefs, prefsFailed);
      }
      return (
        failedCount: prefsFailed,
        lockoutUntil: prefsLockoutUntil,
        bioDisabled: prefsBioDisabled,
      );
    }

    final parts = signedRaw.split('|');
    final bool isV2 = parts.length == 6 && parts[0] == 'v2';
    final bool isV1 = parts.length == 5 && parts[0] == 'v1';
    if (!isV2 && !isV1) {
      return _failClosedLockoutState(prefs, prefsFailed);
    }

    final signedFailed = int.tryParse(parts[1]);
    final signedLockoutIso = parts[2];
    final signedBioDisabled = parts[3] == '1';
    final signedLastSeenIso = isV2 ? parts[4] : null;
    final storedSig = isV2 ? parts[5] : parts[4];
    if (signedFailed == null ||
        signedFailed < 0 ||
        (parts[3] != '0' && parts[3] != '1')) {
      return _failClosedLockoutState(prefs, prefsFailed);
    }

    try {
      final keyCheck = await _readExistingLockoutIntegrityKey();
      if (keyCheck.readError || keyCheck.key == null) {
        return await _failClosedLockoutState(prefs, prefsFailed);
      }
      final canonical = isV2
          ? '$signedFailed|$signedLockoutIso|${signedBioDisabled ? 1 : 0}|$signedLastSeenIso'
          : '$signedFailed|$signedLockoutIso|${signedBioDisabled ? 1 : 0}';
      final domainPrefix = isV2 ? 'multipad:lockout:v2:' : 'multipad:lockout:v1:';
      final expectedSig = CryptoService.hmacSha256Base64(
        keyCheck.key!,
        '$domainPrefix$canonical',
      );
      if (!CryptoService.constantTimeStringEquals(storedSig, expectedSig)) {
        return await _failClosedLockoutState(prefs, prefsFailed);
      }
    } catch (_) {
      return await _failClosedLockoutState(prefs, prefsFailed);
    }

    var signedLockoutUntil = signedLockoutIso.isNotEmpty
        ? DateTime.tryParse(signedLockoutIso)
        : null;
    final nowUtc = debugClock().toUtc();

    // Detect wall-clock rollback (> 5 min backward jump relative to last signed timestamp)
    // while lockout or failures are active.
    if (signedLastSeenIso != null && signedLastSeenIso.isNotEmpty) {
      final lastSeen = DateTime.tryParse(signedLastSeenIso)?.toUtc();
      if (lastSeen != null &&
          nowUtc.isBefore(lastSeen.subtract(const Duration(minutes: 5))) &&
          (signedFailed > 0 || signedLockoutUntil != null)) {
        return await _failClosedLockoutState(prefs, max(signedFailed, prefsFailed));
      }
    }

    if (signedLockoutUntil != null) {
      final wallRem = signedLockoutUntil.difference(nowUtc);
      if (wallRem > Duration.zero) {
        _recordMonotonicLockout(wallRem);
      }
    }

    // Also honor in-process monotonic deadline if wall clock jumped forward
    final monoRem = _monotonicRemaining();
    if (monoRem > Duration.zero) {
      final monoUntil = nowUtc.add(monoRem);
      if (signedLockoutUntil == null || monoUntil.isAfter(signedLockoutUntil)) {
        signedLockoutUntil = monoUntil;
      }
    }

    final effectiveFailed = max(signedFailed, prefsFailed);
    final effectiveBioDisabled = signedBioDisabled || prefsBioDisabled;
    final effectiveLockoutUntil = signedLockoutUntil;

    // Detect if SharedPreferences was weakened/cleared relative to signed secure state
    final prefsWasWeakened = prefsFailed < signedFailed ||
        (signedBioDisabled && !prefsBioDisabled) ||
        (signedLockoutUntil != null &&
            (prefsLockoutUntil == null ||
                prefsLockoutUntil.isBefore(signedLockoutUntil)));

    if (prefsWasWeakened) {
      await prefs.setInt(AppConstants.keyFailedAttempts, effectiveFailed);
      if (effectiveBioDisabled) {
        await prefs.setBool(AppConstants.keyBiometricDisabledDueToFailures, true);
      }
      if (effectiveLockoutUntil != null) {
        await prefs.setString(
          AppConstants.keyLockoutUntilIso,
          effectiveLockoutUntil.toIso8601String(),
        );
      }
    }

    return (
      failedCount: effectiveFailed,
      lockoutUntil: effectiveLockoutUntil,
      bioDisabled: effectiveBioDisabled,
    );
  }

  Future<({int failedCount, DateTime? lockoutUntil, bool bioDisabled})>
      _failClosedLockoutState(SharedPreferences prefs, int prefsFailed) async {
    final forcedFailed = max(6, prefsFailed);
    const forcedDuration = Duration(minutes: 5);
    final forcedUntil = debugClock().toUtc().add(forcedDuration);
    _recordMonotonicLockout(forcedDuration);
    await prefs.setInt(AppConstants.keyFailedAttempts, forcedFailed);
    await prefs.setBool(AppConstants.keyBiometricDisabledDueToFailures, true);
    await prefs.setString(
      AppConstants.keyLockoutUntilIso,
      forcedUntil.toIso8601String(),
    );
    return (
      failedCount: forcedFailed,
      lockoutUntil: forcedUntil,
      bioDisabled: true,
    );
  }

  Future<int> getFailedAttempts() async {
    final prefs = await SharedPreferences.getInstance();
    final state = await _loadVerifiedLockoutState(prefs);
    return state.failedCount;
  }

  Future<bool> isBiometricTemporarilyDisabled() async {
    final prefs = await SharedPreferences.getInstance();
    final state = await _loadVerifiedLockoutState(prefs);
    return state.bioDisabled;
  }

  Future<Duration> getRemainingLockout() async {
    final prefs = await SharedPreferences.getInstance();
    final state = await _loadVerifiedLockoutState(prefs);
    final monoRem = _monotonicRemaining();
    final until = state.lockoutUntil;
    Duration wallRem = Duration.zero;
    if (until != null) {
      final diff = until.difference(debugClock().toUtc());
      if (!diff.isNegative) {
        wallRem = diff;
      }
    }
    return monoRem > wallRem ? monoRem : wallRem;
  }

  /// Records a failed unlock attempt and applies progressive cooldown:
  /// - >= 3 failures: biometric temporarily disabled until Master Password succeeds
  /// - 3 fails: 15s, 4 fails: 30s, 5 fails: 60s, 6+ fails: 300s (5m)
  Future<({int failedCount, Duration lockoutDuration, bool biometricDisabled})>
      recordFailedAttempt({required String sourceLabel}) async {
    final prefs = await SharedPreferences.getInstance();
    final verified = await _loadVerifiedLockoutState(prefs);
    final current = verified.failedCount + 1;
    await prefs.setInt(AppConstants.keyFailedAttempts, current);

    var bioDisabled = verified.bioDisabled;

    Duration lockout = Duration.zero;
    if (current == 3) {
      lockout = const Duration(seconds: 15);
    } else if (current == 4) {
      lockout = const Duration(seconds: 30);
    } else if (current == 5) {
      lockout = const Duration(seconds: 60);
    } else if (current >= 6) {
      lockout = const Duration(minutes: 5);
    }

    if (current >= 3 && !bioDisabled) {
      bioDisabled = true;
      await prefs.setBool(AppConstants.keyBiometricDisabledDueToFailures, true);
      await logEvent(
        SecurityEventType.biometricDisabledByFailures,
        '3+ ardışık hatalı deneme nedeniyle biyometrik kilit geçici olarak devre dışı bırakıldı.',
        isWarning: true,
      );
    }

    String? effectiveLockoutIso = verified.lockoutUntil?.toIso8601String();
    if (lockout > Duration.zero) {
      _recordMonotonicLockout(lockout);
      final until = debugClock().toUtc().add(lockout);
      effectiveLockoutIso = until.toIso8601String();
      await prefs.setString(
        AppConstants.keyLockoutUntilIso,
        effectiveLockoutIso,
      );
      await logEvent(
        SecurityEventType.lockoutTriggered,
        '$sourceLabel: $current hatalı deneme -> ${lockout.inSeconds} sn bekleme kilidi.',
        isWarning: true,
      );
    } else {
      await logEvent(
        SecurityEventType.unlockFailed,
        '$sourceLabel hatalı deneme ($current. kez).',
        isWarning: true,
      );
    }

    await _writeSignedLockoutState(
      failedCount: current,
      lockoutIso: effectiveLockoutIso,
      bioDisabled: bioDisabled,
    );

    return (
      failedCount: current,
      lockoutDuration: lockout,
      biometricDisabled: bioDisabled,
    );
  }

  Future<void> resetFailedAttempts({bool clearBiometricDisable = true}) async {
    final prefs = await SharedPreferences.getInstance();
    final existing = await _loadVerifiedLockoutState(prefs);
    _monotonicLockoutDeadline = null;
    await prefs.remove(AppConstants.keyFailedAttempts);
    await prefs.remove(AppConstants.keyLockoutUntilIso);
    final bioDisabled = clearBiometricDisable ? false : existing.bioDisabled;
    if (clearBiometricDisable) {
      await prefs.remove(AppConstants.keyBiometricDisabledDueToFailures);
    }
    await _writeSignedLockoutState(
      failedCount: 0,
      lockoutIso: null,
      bioDisabled: bioDisabled,
    );
  }
}
