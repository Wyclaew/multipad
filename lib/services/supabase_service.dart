import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../constants.dart';

class SupabaseService {
  static SupabaseClient? _client;
  static bool _isInitialized = false;
  static bool _hasSdkInitialized = false;
  static String? _initializedUrl;
  static String? _initializedAnonKey;
  static Future<bool>? _inFlightInit;
  static String? _inFlightConfigKey;

  @visibleForTesting
  static Future<void> Function(String url, String anonKey)? debugSdkInitializer;

  @visibleForTesting
  static void resetForTesting() {
    _client = null;
    _isInitialized = false;
    _hasSdkInitialized = false;
    _initializedUrl = null;
    _initializedAnonKey = null;
    _inFlightInit = null;
    _inFlightConfigKey = null;
    debugSdkInitializer = null;
  }

  static SupabaseClient? get client => _client;
  static bool get isInitialized => _isInitialized;
  static User? get currentUser => _client?.auth.currentUser;

  /// Instance-level session check (overridable in tests with fake services).
  bool get hasActiveSession => isInitialized && currentUser != null;

  /// Instance-level active user ID accessor (overridable in tests with fake services).
  String? get activeUserId => currentUser?.id;

  /// Validates that [url] is a strictly HTTPS Supabase endpoint (rejects plaintext HTTP and malformed URLs).
  static bool isValidSupabaseUrl(String url) {
    final trimmed = url.trim();
    if (trimmed.isEmpty) return false;
    final uri = Uri.tryParse(trimmed);
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) return false;
    if (uri.scheme.toLowerCase() != 'https') return false;
    if (uri.userInfo.isNotEmpty) return false;
    return true;
  }

  /// Initializes Supabase with either saved configuration, constants, or user-supplied config.
  /// Supports clean dynamic re-initialization (e.g. during cross-device pairing) and serializes
  /// concurrent initialization attempts so startup + background biometric reconnect never race.
  static Future<bool> initialize({String? customUrl, String? customAnonKey}) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final url = (customUrl ??
              prefs.getString(AppConstants.keySupabaseUrl) ??
              AppConstants.defaultSupabaseUrl)
          .trim();
      final anonKey = (customAnonKey ??
              prefs.getString(AppConstants.keySupabaseAnonKey) ??
              AppConstants.defaultSupabaseAnonKey)
          .trim();

      if (url.isEmpty || anonKey.isEmpty) {
        _isInitialized = false;
        return false;
      }

      if (!isValidSupabaseUrl(url)) {
        debugPrint('Supabase initialize rejected non-HTTPS or invalid URL.');
        _isInitialized = false;
        return false;
      }

      // If custom credentials were provided, save them
      if (customUrl != null && customAnonKey != null) {
        await prefs.setString(AppConstants.keySupabaseUrl, url);
        await prefs.setString(AppConstants.keySupabaseAnonKey, anonKey);
      }

      final configKey = '$url|$anonKey';

      // Coalesce identical concurrent initialization calls
      if (_inFlightInit != null) {
        if (_inFlightConfigKey == configKey) {
          return await _inFlightInit!;
        }
        // Wait for any in-flight initialization with different credentials before switching
        try {
          await _inFlightInit!;
        } catch (_) {}
      }

      // Idempotent fast path if already initialized with same credentials
      if (_hasSdkInitialized &&
          _initializedUrl == url &&
          _initializedAnonKey == anonKey &&
          (_client != null || debugSdkInitializer != null)) {
        _isInitialized = true;
        return true;
      }

      final initFuture = _performInitialize(url: url, anonKey: anonKey);
      _inFlightInit = initFuture;
      _inFlightConfigKey = configKey;
      try {
        return await initFuture;
      } finally {
        if (identical(_inFlightInit, initFuture)) {
          _inFlightInit = null;
          _inFlightConfigKey = null;
        }
      }
    } catch (e) {
      debugPrint('Supabase initialize error: $e');
      if (!_hasSdkInitialized || _client == null) {
        _isInitialized = false;
      }
      return false;
    }
  }

  static Future<bool> _performInitialize({
    required String url,
    required String anonKey,
  }) async {
    try {
      // Dispose previous instance if switching projects dynamically
      if (_hasSdkInitialized && debugSdkInitializer == null) {
        try {
          await Supabase.instance.dispose();
        } catch (e) {
          debugPrint('Supabase dispose note: $e');
        }
        _hasSdkInitialized = false;
        _client = null;
      }

      if (debugSdkInitializer != null) {
        await debugSdkInitializer!(url, anonKey);
        _hasSdkInitialized = true;
        _initializedUrl = url;
        _initializedAnonKey = anonKey;
        _isInitialized = true;
        return true;
      }

      await Supabase.initialize(
        url: url,
        publishableKey: anonKey,
        debug: kDebugMode,
      );

      _hasSdkInitialized = true;
      _initializedUrl = url;
      _initializedAnonKey = anonKey;
      _client = Supabase.instance.client;
      _isInitialized = true;
      return true;
    } catch (e) {
      debugPrint('Supabase initialize error: $e');
      if (!_hasSdkInitialized || _client == null) {
        _isInitialized = false;
      }
      return false;
    }
  }

  /// Check if user profile has a master_salt stored in Supabase
  Future<String?> fetchUserMasterSalt(String email) async {
    if (_client == null) return null;
    final cleanEmail = email.trim().toLowerCase();

    // 1. Primary method: call the Security Definer RPC function (works before authentication)
    try {
      final res = await _client!.rpc('get_user_salt', params: {'lookup_email': cleanEmail});
      if (res != null && res.toString().trim().isNotEmpty) {
        return res.toString().trim();
      }
    } catch (e) {
      debugPrint('RPC get_user_salt error (falling back to direct query): $e');
    }

    // 2. Direct query fallback
    try {
      final response = await _client!
          .from('user_profiles')
          .select('master_salt')
          .eq('email', cleanEmail)
          .maybeSingle();

      if (response != null && response['master_salt'] != null) {
        return response['master_salt'] as String;
      }
      return null;
    } catch (e) {
      debugPrint('fetchUserMasterSalt direct query error: $e');
      return null;
    }
  }

  /// Sign up user with derived auth password and store master salt
  Future<AuthResponse> signUp({
    required String email,
    required String authPassword,
    required String masterSalt,
  }) async {
    if (_client == null) throw Exception('Supabase bağlantısı henüz yapılandırılmadı.');

    final cleanEmail = email.trim().toLowerCase();
    final response = await _client!.auth.signUp(
      email: cleanEmail,
      password: authPassword,
    );

    final user = response.user;
    if (user != null) {
      await _client!.from('user_profiles').upsert({
        'id': user.id,
        'email': cleanEmail,
        'master_salt': masterSalt,
      });
    }

    return response;
  }

  /// Sign in user with email and derived auth password
  Future<AuthResponse> signIn({
    required String email,
    required String authPassword,
  }) async {
    if (_client == null) throw Exception('Supabase bağlantısı henüz yapılandırılmadı.');
    return await _client!.auth.signInWithPassword(
      email: email.trim().toLowerCase(),
      password: authPassword,
    );
  }

  /// Updates user auth password FIRST, then master salt in Supabase during password change.
  /// If updating `user_profiles.master_salt` fails after auth password changed, rolls back
  /// the auth password to [previousAuthPassword] (when provided) to prevent split-brain lockout.
  Future<void> updateMasterSaltAndAuthPassword({
    required String newMasterSalt,
    required String newAuthPassword,
    String? previousAuthPassword,
  }) async {
    if (_client == null || currentUser == null) return;
    if (requiresMfaVerification()) {
      throw Exception('MFA (aal2) doğrulaması gereklidir.');
    }

    await _client!.auth.updateUser(
      UserAttributes(password: newAuthPassword),
    );

    try {
      await _client!.from('user_profiles').update({
        'master_salt': newMasterSalt,
      }).eq('id', currentUser!.id);
    } catch (e) {
      if (previousAuthPassword != null && previousAuthPassword.isNotEmpty) {
        try {
          await _client!.auth.updateUser(
            UserAttributes(password: previousAuthPassword),
          );
        } catch (rollbackErr) {
          debugPrint('Auth password rollback failed after salt update error: $rollbackErr');
        }
      }
      rethrow;
    }
  }

  /// Sign out local session (preserving other paired devices)
  Future<void> signOut({SignOutScope scope = SignOutScope.local}) async {
    if (_client != null) {
      await _client!.auth.signOut(scope: scope);
    }
  }

  /// Revokes refresh tokens on all OTHER active devices while keeping the current session alive.
  Future<void> signOutOtherDevices() async {
    if (_client == null || currentUser == null) {
      throw Exception('Bulut oturumu aktif değil.');
    }
    await _client!.auth.signOut(scope: SignOutScope.others);
  }

  // --- Supabase Account-Level TOTP MFA ---

  /// Returns true when the current user has a verified TOTP factor and session is still aal1.
  bool requiresMfaVerification() {
    if (_client == null || currentUser == null) return false;
    final aal = _client!.auth.mfa.getAuthenticatorAssuranceLevel();
    return aal.nextLevel == AuthenticatorAssuranceLevels.aal2 &&
        aal.currentLevel != AuthenticatorAssuranceLevels.aal2;
  }

  Future<List<Factor>> listTotpFactors() async {
    if (_client == null || currentUser == null) return [];
    final res = await _client!.auth.mfa.listFactors();
    return res.totp.where((f) => f.status == FactorStatus.verified).toList();
  }

  Future<List<Factor>> listAllMfaFactors() async {
    if (_client == null || currentUser == null) return [];
    final res = await _client!.auth.mfa.listFactors();
    return res.all;
  }

  Future<AuthMFAEnrollResponse> enrollTotpMfa({
    String friendlyName = 'MultiPad',
  }) async {
    if (_client == null || currentUser == null) {
      throw Exception('2FA etkinleştirmek için bulut oturumu açık olmalıdır.');
    }
    return await _client!.auth.mfa.enroll(
      factorType: FactorType.totp,
      issuer: 'MultiPad',
      friendlyName: friendlyName,
    );
  }

  Future<AuthMFAVerifyResponse> verifyTotpMfa({
    required String factorId,
    required String code,
  }) async {
    if (_client == null || currentUser == null) {
      throw Exception('Bulut oturumu aktif değil.');
    }
    return await _client!.auth.mfa.challengeAndVerify(
      factorId: factorId,
      code: code.trim(),
    );
  }

  Future<void> unenrollMfa(String factorId) async {
    if (_client == null || currentUser == null) {
      throw Exception('Bulut oturumu aktif değil.');
    }
    await _client!.auth.mfa.unenroll(factorId);
  }

  /// Fetch all vault items (including deletion tombstones for accurate offline sync)
  Future<List<Map<String, dynamic>>> fetchVaultItems() async {
    if (_client == null || currentUser == null) return [];
    if (requiresMfaVerification()) {
      throw Exception('MFA (aal2) doğrulaması gereklidir.');
    }

    final response = await _client!
        .from('vault_items')
        .select()
        .eq('user_id', currentUser!.id)
        .order('client_updated_at', ascending: false);

    return List<Map<String, dynamic>>.from(response);
  }

  /// Upsert an encrypted item
  Future<void> upsertVaultItem(Map<String, dynamic> itemMap) async {
    if (_client == null || currentUser == null) return;
    if (requiresMfaVerification()) {
      throw Exception('MFA (aal2) doğrulaması gereklidir.');
    }

    final dataToSave = Map<String, dynamic>.from(itemMap);
    dataToSave.remove('dirty');
    dataToSave.remove('base_hash');
    dataToSave['user_id'] = currentUser!.id;
    dataToSave['updated_at'] = DateTime.now().toUtc().toIso8601String();

    await _client!.from('vault_items').upsert(dataToSave);
  }

  /// Soft delete an item (tombstone) so that other devices sync the deletion
  Future<void> deleteVaultItem(String itemId) async {
    if (_client == null || currentUser == null) return;
    if (requiresMfaVerification()) {
      throw Exception('MFA (aal2) doğrulaması gereklidir.');
    }

    final nowIso = DateTime.now().toUtc().toIso8601String();
    await _client!.from('vault_items').update({
      'is_deleted': true,
      'client_updated_at': nowIso,
      'updated_at': nowIso,
    }).eq('id', itemId).eq('user_id', currentUser!.id);
  }

  /// Listen to real-time changes on vault_items table
  RealtimeChannel? subscribeToVaultChanges(
    void Function(PostgresChangePayload payload) onData,
  ) {
    if (_client == null || currentUser == null || requiresMfaVerification()) {
      return null;
    }

    final channel = _client!.channel('public:vault_items:${currentUser!.id}');
    channel
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'vault_items',
          callback: onData,
        )
        .subscribe();

    return channel;
  }

  /// Column projection for lightweight attachment sync diffing (omits ciphertext/iv/mac blobs).
  static const String attachmentMetadataColumns =
      'id, item_id, file_name, mime_type, size_bytes, sha256, is_deleted, created_at, updated_at';

  /// Fetch attachment metadata only (including deletion tombstones) for lightweight sync diffing.
  /// Full ciphertext blobs are fetched on-demand via [fetchVaultAttachmentById].
  Future<List<Map<String, dynamic>>> fetchVaultAttachments() async {
    if (_client == null || currentUser == null) return [];
    if (requiresMfaVerification()) {
      throw Exception('MFA (aal2) doğrulaması gereklidir.');
    }

    final response = await _client!
        .from('vault_attachments')
        .select(attachmentMetadataColumns)
        .eq('user_id', currentUser!.id)
        .order('created_at', ascending: true);

    return List<Map<String, dynamic>>.from(response);
  }

  /// Fetch a single encrypted vault attachment by ID.
  Future<Map<String, dynamic>?> fetchVaultAttachmentById(
    String attachmentId,
  ) async {
    if (_client == null || currentUser == null) return null;
    if (requiresMfaVerification()) {
      throw Exception('MFA (aal2) doğrulaması gereklidir.');
    }

    final response = await _client!
        .from('vault_attachments')
        .select()
        .eq('id', attachmentId)
        .eq('user_id', currentUser!.id)
        .maybeSingle();

    if (response == null) return null;
    return Map<String, dynamic>.from(response);
  }

  /// Upsert an encrypted vault attachment blob.
  Future<void> upsertVaultAttachment(Map<String, dynamic> attachmentMap) async {
    if (_client == null || currentUser == null) return;
    if (requiresMfaVerification()) {
      throw Exception('MFA (aal2) doğrulaması gereklidir.');
    }

    final dataToSave = Map<String, dynamic>.from(attachmentMap);
    dataToSave.remove('dirty');
    dataToSave['user_id'] = currentUser!.id;
    dataToSave['is_deleted'] =
        dataToSave['is_deleted'] == true || dataToSave['is_deleted'] == 1;
    dataToSave['updated_at'] = DateTime.now().toUtc().toIso8601String();

    await _client!.from('vault_attachments').upsert(dataToSave);
  }

  /// Soft delete an attachment tombstone in Supabase.
  Future<void> deleteVaultAttachment(String attachmentId) async {
    if (_client == null || currentUser == null) return;
    if (requiresMfaVerification()) {
      throw Exception('MFA (aal2) doğrulaması gereklidir.');
    }

    final nowIso = DateTime.now().toUtc().toIso8601String();
    await _client!
        .from('vault_attachments')
        .update({
          'is_deleted': true,
          'updated_at': nowIso,
        })
        .eq('id', attachmentId)
        .eq('user_id', currentUser!.id);
  }

  /// Soft delete all attachment tombstones belonging to an item in Supabase.
  Future<void> deleteVaultAttachmentsForItem(String itemId) async {
    if (_client == null || currentUser == null) return;
    if (requiresMfaVerification()) {
      throw Exception('MFA (aal2) doğrulaması gereklidir.');
    }

    final nowIso = DateTime.now().toUtc().toIso8601String();
    await _client!
        .from('vault_attachments')
        .update({
          'is_deleted': true,
          'updated_at': nowIso,
        })
        .eq('item_id', itemId)
        .eq('user_id', currentUser!.id);
  }

  /// Listen to real-time changes on vault_attachments table.
  RealtimeChannel? subscribeToVaultAttachmentChanges(
    void Function(PostgresChangePayload payload) onData,
  ) {
    if (_client == null || currentUser == null || requiresMfaVerification()) {
      return null;
    }

    final channel =
        _client!.channel('public:vault_attachments:${currentUser!.id}');
    channel
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'vault_attachments',
          callback: onData,
        )
        .subscribe();

    return channel;
  }

  // --- Connected Devices & Per-Device Session Management ---

  /// Registers or refreshes the current device row via hardened SECURITY DEFINER RPC.
  /// Silently no-ops if the `user_devices` migration is not yet deployed on the server.
  Future<bool> registerCurrentDevice({
    required String deviceId,
    required String deviceName,
    required String platform,
    required String appVersion,
  }) async {
    if (_client == null || currentUser == null || requiresMfaVerification()) {
      return false;
    }
    try {
      await _client!.rpc(
        'register_user_device',
        params: {
          'p_device_id': deviceId,
          'p_device_name': deviceName,
          'p_platform': platform,
          'p_app_version': appVersion,
        },
      );
      return true;
    } catch (e) {
      debugPrint('registerCurrentDevice notice: $e');
      return false;
    }
  }

  /// Lists active (non-revoked) devices for the authenticated user.
  /// Returns `null` when the `user_devices` table/migration is unavailable on the server.
  Future<List<Map<String, dynamic>>?> fetchConnectedDevices() async {
    if (_client == null || currentUser == null) return [];
    if (requiresMfaVerification()) {
      throw Exception('MFA (aal2) doğrulaması gereklidir.');
    }
    try {
      final response = await _client!
          .from('user_devices')
          .select(
            'id, device_id, device_name, platform, app_version, is_revoked, revoked_at, last_seen_at, created_at',
          )
          .eq('user_id', currentUser!.id)
          .eq('is_revoked', false)
          .order('last_seen_at', ascending: false);
      return List<Map<String, dynamic>>.from(response);
    } on PostgrestException catch (e) {
      if (_isMissingSchemaObjectError(e)) {
        return null;
      }
      rethrow;
    } catch (e) {
      final lower = e.toString().toLowerCase();
      if (lower.contains('user_devices') &&
          (lower.contains('does not exist') ||
              lower.contains('could not find') ||
              lower.contains('42p01') ||
              lower.contains('pgrst205'))) {
        return null;
      }
      rethrow;
    }
  }

  /// Revokes a specific device session owned by the current user via hardened RPC.
  Future<bool> revokeDeviceSession(String targetDeviceId) async {
    if (_client == null || currentUser == null) {
      throw Exception('Bulut oturumu aktif değil.');
    }
    if (requiresMfaVerification()) {
      throw Exception('MFA (aal2) doğrulaması gereklidir.');
    }
    final res = await _client!.rpc(
      'revoke_user_session',
      params: {'target_device_id': targetDeviceId},
    );
    return res == true;
  }

  /// Marks all OTHER device records as revoked via hardened SECURITY DEFINER RPC
  /// (paired with `SignOutScope.others`).
  Future<void> markOtherDevicesRevoked(String currentDeviceId) async {
    if (_client == null || currentUser == null || requiresMfaVerification()) {
      return;
    }
    try {
      await _client!.rpc(
        'revoke_other_user_sessions',
        params: {'p_current_device_id': currentDeviceId},
      );
    } catch (e) {
      debugPrint('markOtherDevicesRevoked RPC notice: $e');
    }
  }

  /// Checks whether [deviceId] has been marked revoked on the server.
  /// Returns `false` if offline or if the `user_devices` migration is not yet installed.
  Future<bool> isDeviceRevoked(String deviceId) async {
    if (_client == null ||
        currentUser == null ||
        deviceId.isEmpty ||
        requiresMfaVerification()) {
      return false;
    }
    try {
      final row = await _client!
          .from('user_devices')
          .select('is_revoked')
          .eq('user_id', currentUser!.id)
          .eq('device_id', deviceId)
          .maybeSingle();
      if (row == null) return false;
      return row['is_revoked'] == true;
    } catch (e) {
      debugPrint('isDeviceRevoked check notice: $e');
      return false;
    }
  }

  /// Listen to real-time revocation updates on `user_devices` table.
  RealtimeChannel? subscribeToDeviceChanges(
    void Function(PostgresChangePayload payload) onData,
  ) {
    if (_client == null || currentUser == null || requiresMfaVerification()) {
      return null;
    }

    final channel = _client!.channel('public:user_devices:${currentUser!.id}');
    channel
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'user_devices',
          callback: onData,
        )
        .subscribe();

    return channel;
  }

  static bool _isMissingSchemaObjectError(PostgrestException e) {
    final code = (e.code ?? '').toUpperCase();
    final msg = e.message.toLowerCase();
    return code == '42P01' ||
        code == 'PGRST205' ||
        code == 'PGRST202' ||
        msg.contains('does not exist') ||
        msg.contains('could not find the table');
  }
}
