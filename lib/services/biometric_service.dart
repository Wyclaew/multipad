import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:local_auth/local_auth.dart';
import '../constants.dart';

enum BiometricRetrieveStatus {
  success,
  disabled,
  authFailedOrCancelled,
  keyMissingOrUnreadable,
}

class BiometricRetrieveResult {
  final BiometricRetrieveStatus status;
  final List<int>? masterKey;
  final Object? error;

  const BiometricRetrieveResult({
    required this.status,
    this.masterKey,
    this.error,
  });

  bool get isSuccess =>
      status == BiometricRetrieveStatus.success && masterKey != null;
}

class BiometricService {
  final LocalAuthentication _localAuth;
  BiometricRetrieveStatus? _lastRetrieveStatus;

  /// Outcome of the most recent [retrieveBiometricMasterKey] call on this instance.
  BiometricRetrieveStatus? get lastRetrieveStatus => _lastRetrieveStatus;

  final FlutterSecureStorage _secureStorage;

  BiometricService({
    LocalAuthentication? localAuth,
    FlutterSecureStorage? secureStorage,
  })  : _localAuth = localAuth ?? LocalAuthentication(),
        _secureStorage = secureStorage ??
            const FlutterSecureStorage(
              mOptions: MacOsOptions(
                accessibility: KeychainAccessibility.unlocked_this_device,
                useDataProtectionKeyChain:
                    false, // Prevents -34018 errSecMissingEntitlement on ad-hoc/DMG macOS builds
              ),
              aOptions: AndroidOptions(
                encryptedSharedPreferences: true,
              ),
              wOptions: WindowsOptions(
                useBackwardCompatibility: true,
              ),
            );

  /// Check whether device hardware supports biometrics (Fingerprint / Touch ID / Face ID)
  Future<bool> canCheckBiometrics() async {
    try {
      final bool canCheck = await _localAuth.canCheckBiometrics;
      final bool isDeviceSupported = await _localAuth.isDeviceSupported();
      return canCheck && isDeviceSupported;
    } catch (_) {
      return false;
    }
  }

  /// Get list of available biometric types
  Future<List<BiometricType>> getAvailableBiometrics() async {
    try {
      return await _localAuth.getAvailableBiometrics();
    } catch (_) {
      return [];
    }
  }

  /// Authenticate user using biometric prompt (Touch ID / Fingerprint)
  Future<bool> authenticate({String reason = 'MultiPad kasanızı açmak için onaylayın'}) async {
    try {
      return await _localAuth.authenticate(
        localizedReason: reason,
        options: const AuthenticationOptions(
          biometricOnly: false,
          stickyAuth: true,
          useErrorDialogs: true,
        ),
      );
    } catch (e) {
      debugPrint('Biometric authenticate error: $e');
      return false;
    }
  }

  /// Check if user has enabled biometric unlock in the app
  Future<bool> isBiometricUnlockEnabled() async {
    try {
      final String? enabled = await _secureStorage.read(key: AppConstants.keyBiometricEnabled);
      return enabled == 'true';
    } catch (e) {
      debugPrint('SecureStorage read enabled flag error: $e');
      return false;
    }
  }

  /// Save Master Key into Hardware Enclave / Keychain / Keystore.
  /// Deletes any prior entries first so macOS Legacy Keychain creates fresh
  /// items under the current binary's ACL (via `SecItemAdd`) instead of
  /// calling `SecItemUpdate` against a stale ad-hoc ACL.
  Future<void> enableBiometrics(List<int> masterKey) async {
    final String keyBase64 = base64Encode(masterKey);
    try {
      await _secureStorage.delete(key: AppConstants.keyBiometricMasterKey);
    } catch (_) {}
    try {
      await _secureStorage.delete(key: AppConstants.keyBiometricEnabled);
    } catch (_) {}
    await _secureStorage.write(
      key: AppConstants.keyBiometricMasterKey,
      value: keyBase64,
    );
    await _secureStorage.write(
      key: AppConstants.keyBiometricEnabled,
      value: 'true',
    );
  }

  /// Disable biometric unlock and purge key from secure storage
  Future<void> disableBiometrics() async {
    try {
      await _secureStorage.delete(key: AppConstants.keyBiometricMasterKey);
    } catch (e) {
      debugPrint('SecureStorage delete master key error: $e');
    }
    try {
      await _secureStorage.delete(key: AppConstants.keyBiometricEnabled);
      await _secureStorage.write(
        key: AppConstants.keyBiometricEnabled,
        value: 'false',
      );
    } catch (e) {
      debugPrint('SecureStorage disableBiometrics error: $e');
    }
  }

  /// Retrieve stored Master Key after successful biometric prompt.
  /// Updates [lastRetrieveStatus] to distinguish auth cancellation/failure from Keychain key-read failure.
  Future<List<int>?> retrieveBiometricMasterKey() async {
    final result = await _retrieveBiometricMasterKeyInternal();
    return result.masterKey;
  }

  /// Detailed variant of [retrieveBiometricMasterKey] returning explicit status.
  Future<BiometricRetrieveResult> retrieveBiometricMasterKeyDetailed() async {
    _lastRetrieveStatus = null;
    final key = await retrieveBiometricMasterKey();
    if (key != null) {
      return BiometricRetrieveResult(
        status: BiometricRetrieveStatus.success,
        masterKey: key,
      );
    }
    return BiometricRetrieveResult(
      status: _lastRetrieveStatus ?? BiometricRetrieveStatus.authFailedOrCancelled,
    );
  }

  Future<BiometricRetrieveResult> _retrieveBiometricMasterKeyInternal() async {
    _lastRetrieveStatus = null;
    final bool isEnabled = await isBiometricUnlockEnabled();
    if (!isEnabled) {
      _lastRetrieveStatus = BiometricRetrieveStatus.disabled;
      return const BiometricRetrieveResult(
        status: BiometricRetrieveStatus.disabled,
      );
    }

    final bool authenticated = await authenticate(
      reason: 'MultiPad kasanızın şifresini çözmek için Touch ID / Parmak izinizi okutun',
    );

    if (!authenticated) {
      _lastRetrieveStatus = BiometricRetrieveStatus.authFailedOrCancelled;
      return const BiometricRetrieveResult(
        status: BiometricRetrieveStatus.authFailedOrCancelled,
      );
    }

    try {
      final String? keyBase64 =
          await _secureStorage.read(key: AppConstants.keyBiometricMasterKey);
      if (keyBase64 != null) {
        final decoded = base64Decode(keyBase64);
        _lastRetrieveStatus = BiometricRetrieveStatus.success;
        return BiometricRetrieveResult(
          status: BiometricRetrieveStatus.success,
          masterKey: decoded,
        );
      }
      _lastRetrieveStatus = BiometricRetrieveStatus.keyMissingOrUnreadable;
      return const BiometricRetrieveResult(
        status: BiometricRetrieveStatus.keyMissingOrUnreadable,
      );
    } catch (e) {
      debugPrint('SecureStorage retrieve key error: $e');
      _lastRetrieveStatus = BiometricRetrieveStatus.keyMissingOrUnreadable;
      return BiometricRetrieveResult(
        status: BiometricRetrieveStatus.keyMissingOrUnreadable,
        error: e,
      );
    }
  }
}
