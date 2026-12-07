// ignore_for_file: invalid_use_of_visible_for_testing_member
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart' as crypto_pkg;
import 'package:cryptography/cryptography.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:multipad/l10n/app_localizations.dart';
import 'package:multipad/models/vault_folder.dart';
import 'package:multipad/models/vault_item.dart';
import 'package:multipad/providers/auth_provider.dart';
import 'package:multipad/providers/settings_provider.dart';
import 'package:multipad/providers/vault_provider.dart';
import 'package:multipad/screens/splash_screen.dart';
import 'package:multipad/services/browser_bridge_service.dart';
import 'package:multipad/services/clipboard_service.dart';
import 'package:multipad/services/crypto_service.dart';
import 'package:multipad/services/database_service.dart';
import 'package:multipad/services/native_bridge_service.dart';
import 'package:multipad/services/offline_storage_service.dart';
import 'package:multipad/widgets/desktop_title_bar.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// Recorded platform channel call for opaque-box verification.
class RecordedNativeCall {
  final String channel;
  final String method;
  final dynamic arguments;

  const RecordedNativeCall({
    required this.channel,
    required this.method,
    this.arguments,
  });
}

/// Comprehensive test environment helpers, mock harnesses, and cryptographic
/// reference vectors for MultiPad opaque-box E2E tests.
class E2ETestHelpers {
  static const MethodChannel _nativeChannel =
      MethodChannel('com.multipad.multipad/native');
  static const MethodChannel _localAuthChannel =
      MethodChannel('plugins.flutter.io/local_auth');
  static const MethodChannel _pathProviderChannel =
      MethodChannel('plugins.flutter.io/path_provider');

  static bool _biometricsHardwareSupported = true;
  static bool _biometricsEnrollmentStatus = true;
  static bool _biometricsShouldSucceed = true;
  static String? _pendingLaunchAction;
  static Map<String, dynamic>? _pendingQuickSearchContext;
  static bool _mockWindowMaximized = false;
  static bool _mockAccessibilityEnabled = true;
  static String? _capturedClipboardText;
  static int _clipboardSetCount = 0;
  static Directory? _testTempDir;

  static final List<String> _invokedNativeMethods = [];
  static final List<RecordedNativeCall> _invokedNativeCalls = [];
  static final List<Map<String, String>> _lastAutofillEntries = [];
  static final List<Map<String, dynamic>> _pendingAutofillCredentials = [];

  static void setupMockPlatformChannels() {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

    messenger.setMockMethodCallHandler(_localAuthChannel, (MethodCall call) async {
      _invokedNativeMethods.add('local_auth:${call.method}');
      _invokedNativeCalls.add(RecordedNativeCall(
        channel: _localAuthChannel.name,
        method: call.method,
        arguments: call.arguments,
      ));
      switch (call.method) {
        case 'isDeviceSupported':
          return _biometricsHardwareSupported;
        case 'canCheckBiometrics':
          return _biometricsEnrollmentStatus;
        case 'getAvailableBiometrics':
          return ['fingerprint', 'face'];
        case 'authenticate':
          return _biometricsShouldSucceed;
        case 'stopAuthentication':
          return true;
        default:
          return null;
      }
    });

    messenger.setMockMethodCallHandler(_nativeChannel, (MethodCall call) async {
      _invokedNativeMethods.add('native:${call.method}');
      _invokedNativeCalls.add(RecordedNativeCall(
        channel: _nativeChannel.name,
        method: call.method,
        arguments: call.arguments,
      ));
      final args = call.arguments as Map<dynamic, dynamic>?;
      switch (call.method) {
        case 'consumePendingLaunchAction':
          final action = _pendingLaunchAction;
          _pendingLaunchAction = null;
          return action;
        case 'consumePendingQuickSearchContext':
          final ctx = _pendingQuickSearchContext == null
              ? null
              : Map<String, dynamic>.from(_pendingQuickSearchContext!);
          _pendingQuickSearchContext = null;
          return ctx;
        case 'setVaultLockState':
        case 'setFlagSecure':
        case 'setMulticastLock':
        case 'configureDesktopShell':
        case 'bringWindowToFront':
        case 'openAutofillSettings':
        case 'openUnknownAppSourcesSettings':
        case 'openAccessibilitySettings':
        case 'returnToPreviousApp':
        case 'windowMinimize':
        case 'windowClose':
        case 'windowStartDragging':
        case 'installApk':
          return true;
        case 'windowMaximize':
          _mockWindowMaximized = !_mockWindowMaximized;
          return true;
        case 'isWindowMaximized':
          return _mockWindowMaximized;
        case 'isAccessibilityServiceEnabled':
          return _mockAccessibilityEnabled;
        case 'copyConfidential':
          if (args != null && args['text'] is String) {
            _capturedClipboardText = args['text'] as String;
            _clipboardSetCount++;
          }
          return true;
        case 'updateAutofillIndex':
          _lastAutofillEntries.clear();
          if (args != null && args['entries'] is List) {
            for (final item in (args['entries'] as List)) {
              if (item is Map) {
                _lastAutofillEntries.add(Map<String, String>.from(item));
              }
            }
          }
          return true;
        case 'clearAutofillIndex':
          _lastAutofillEntries.clear();
          return true;
        case 'getPendingAutofillCredentials':
          return _pendingAutofillCredentials
              .map((e) => Map<String, dynamic>.from(e))
              .toList();
        case 'clearPendingAutofillCredentials':
          _pendingAutofillCredentials.clear();
          return true;
        default:
          return null;
      }
    });

    messenger.setMockMethodCallHandler(SystemChannels.platform, (MethodCall call) async {
      _invokedNativeCalls.add(RecordedNativeCall(
        channel: SystemChannels.platform.name,
        method: call.method,
        arguments: call.arguments,
      ));
      switch (call.method) {
        case 'Clipboard.setData':
          final args = call.arguments as Map<dynamic, dynamic>?;
          _capturedClipboardText = args?['text'] as String?;
          _clipboardSetCount++;
          return null;
        case 'Clipboard.getData':
          return <String, dynamic>{'text': _capturedClipboardText ?? ''};
        default:
          return null;
      }
    });

    messenger.setMockMethodCallHandler(_pathProviderChannel, (MethodCall call) async {
      final dir = ensureTestTempDir();
      switch (call.method) {
        case 'getTemporaryDirectory':
          final tmp = Directory('${dir.path}/tmp')..createSync(recursive: true);
          return tmp.path;
        case 'getApplicationSupportDirectory':
          final sup = Directory('${dir.path}/support')..createSync(recursive: true);
          return sup.path;
        case 'getApplicationDocumentsDirectory':
          final docs = Directory('${dir.path}/docs')..createSync(recursive: true);
          return docs.path;
        default:
          return dir.path;
      }
    });
  }

  static void resetMockPlatformChannels() {
    _biometricsHardwareSupported = true;
    _biometricsEnrollmentStatus = true;
    _biometricsShouldSucceed = true;
    _pendingLaunchAction = null;
    _pendingQuickSearchContext = null;
    _mockWindowMaximized = false;
    _mockAccessibilityEnabled = true;
    _capturedClipboardText = null;
    _clipboardSetCount = 0;
    _invokedNativeMethods.clear();
    _invokedNativeCalls.clear();
    _lastAutofillEntries.clear();
    _pendingAutofillCredentials.clear();

    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_localAuthChannel, null);
    messenger.setMockMethodCallHandler(_nativeChannel, null);
    messenger.setMockMethodCallHandler(SystemChannels.platform, null);
    messenger.setMockMethodCallHandler(_pathProviderChannel, null);
  }

  /// Simulates a native-initiated MethodChannel push to Flutter on `com.multipad.multipad/native`.
  static Future<void> simulateNativePush(String method, [dynamic arguments]) async {
    final codec = const StandardMethodCodec();
    final ByteData message = codec.encodeMethodCall(MethodCall(method, arguments));
    await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage(_nativeChannel.name, message, (_) {});
  }

  static Directory ensureTestTempDir() {
    if (_testTempDir != null && _testTempDir!.existsSync()) {
      return _testTempDir!;
    }
    _testTempDir = Directory.systemTemp.createTempSync('multipad_e2e_');
    return _testTempDir!;
  }

  static String createTempDbPath([String name = 'vault_test.db']) {
    final dir = ensureTestTempDir();
    return '${dir.path}/$name';
  }

  static void setBiometricsBehavior({
    bool hardwareSupported = true,
    bool enrolled = true,
    bool shouldSucceed = true,
  }) {
    _biometricsHardwareSupported = hardwareSupported;
    _biometricsEnrollmentStatus = enrolled;
    _biometricsShouldSucceed = shouldSucceed;
  }

  static void setPendingLaunchAction(String? action) {
    _pendingLaunchAction = action;
  }

  static void setPendingQuickSearchContext(Map<String, dynamic>? context) {
    _pendingQuickSearchContext =
        context == null ? null : Map<String, dynamic>.from(context);
  }

  /// Temporarily bypasses [TestWidgetsFlutterBinding]'s global mock [HttpOverrides]
  /// (which otherwise returns HTTP 400 for all requests) so loopback `127.0.0.1`
  /// calls to [BrowserBridgeService] execute over real sockets.
  static Future<T> withRealLoopbackHttp<T>(Future<T> Function() fn) async {
    final previous = HttpOverrides.current;
    HttpOverrides.global = null;
    try {
      return await fn();
    } finally {
      HttpOverrides.global = previous;
    }
  }

  /// Safely creates an unlocked [VaultProvider] and awaits completion of the
  /// initial SQLite [VaultProvider.loadVault] triggered by `syncAuthState`,
  /// preventing `FakeAsync` deadlocks in `testWidgets` and FFI races in `test()`.
  static Future<VaultProvider> createUnlockedVaultForTest({
    required List<int> masterKey,
    List<VaultItem> items = const [],
    bool isDuressMode = false,
  }) async {
    final vault = VaultProvider();
    vault.syncAuthState(
      isUnlocked: true,
      masterKey: masterKey,
      isDuressMode: isDuressMode,
    );
    for (int i = 0; i < 100; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
      if (!vault.isLoading) break;
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
    if (items.isNotEmpty) {
      vault.setItemsForTesting(items);
    }
    return vault;
  }

  static void setMockWindowMaximized(bool maximized) {
    _mockWindowMaximized = maximized;
  }

  static void setMockAccessibilityEnabled(bool enabled) {
    _mockAccessibilityEnabled = enabled;
  }

  static void setPendingAutofillCredentials(List<Map<String, dynamic>> entries) {
    _pendingAutofillCredentials
      ..clear()
      ..addAll(entries);
  }

  static List<String> get invokedNativeMethods =>
      List.unmodifiable(_invokedNativeMethods);
  static List<RecordedNativeCall> get invokedNativeCalls =>
      List.unmodifiable(_invokedNativeCalls);
  static List<Map<String, String>> get lastAutofillEntries =>
      List.unmodifiable(_lastAutofillEntries);
  static String? get capturedClipboardText => _capturedClipboardText;
  static int get clipboardSetCount => _clipboardSetCount;

  /// Standard environment setup executed before each E2E test.
  static Future<void> setupE2ETestEnvironment({
    Map<String, Object> initialPrefs = const {},
  }) async {
    TestWidgetsFlutterBinding.ensureInitialized();
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    OfflineStorageService.resetLockForTesting();
    await DatabaseService.closeForTesting();
    DatabaseService.configureForTesting(dbPath: inMemoryDatabasePath);
    SharedPreferences.setMockInitialValues(Map.from(initialPrefs));
    FlutterSecureStorage.setMockInitialValues({});
    ClipboardService.setDefaultTimeoutSeconds(30);
    NativeBridgeService.debugIsDesktopOverride = null;
    NativeBridgeService.resetForTesting();
    DesktopTitleBar.debugIsMacOS = null;
    DesktopTitleBar.debugIsWindows = null;
    SplashScreen.debugDisableAnimations = false;
    BrowserBridgeService.instance = null;
    setupMockPlatformChannels();
  }

  /// Standard teardown executed after each E2E test.
  static Future<void> teardownE2ETestEnvironment() async {
    ClipboardService.cancelScheduledClear();
    NativeBridgeService.debugIsDesktopOverride = null;
    NativeBridgeService.resetForTesting();
    DesktopTitleBar.debugIsMacOS = null;
    DesktopTitleBar.debugIsWindows = null;
    SplashScreen.debugDisableAnimations = false;
    BrowserBridgeService.instance = null;
    OfflineStorageService.resetLockForTesting();
    await DatabaseService.closeForTesting();
    DatabaseService.configureForTesting(dbPath: inMemoryDatabasePath);
    resetMockPlatformChannels();
    if (_testTempDir != null && _testTempDir!.existsSync()) {
      try {
        _testTempDir!.deleteSync(recursive: true);
      } catch (_) {}
      _testTempDir = null;
    }
  }

  /// Pumps a localized MaterialApp wrapped with providers at an explicit viewport size.
  static Future<void> pumpLocalizedApp(
    WidgetTester tester,
    Widget home, {
    Locale locale = const Locale('en'),
    Size surfaceSize = const Size(800, 600),
    AuthProvider? auth,
    VaultProvider? vault,
    SettingsProvider? settings,
    ThemeMode themeMode = ThemeMode.dark,
  }) async {
    tester.view.physicalSize = surfaceSize;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<AuthProvider>.value(
            value: auth ?? AuthProvider(),
          ),
          ChangeNotifierProvider<VaultProvider>.value(
            value: vault ?? VaultProvider(),
          ),
          ChangeNotifierProvider<SettingsProvider>.value(
            value: settings ?? SettingsProvider(),
          ),
        ],
        child: MaterialApp(
          key: UniqueKey(),
          locale: locale,
          themeMode: themeMode,
          theme: ThemeData.light(useMaterial3: true),
          darkTheme: ThemeData.dark(useMaterial3: true),
          localizationsDelegates: const [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          supportedLocales: const [Locale('tr'), Locale('en')],
          home: home,
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // 2FA Re-Prompt Interval Logic
  // ---------------------------------------------------------------------------

  /// Authoritative evaluator for 2FA re-prompt interval contract.
  static bool evaluateTwoFactorPromptDue({
    required DateTime? lastVerified,
    required int intervalDays,
    required DateTime now,
  }) {
    if (intervalDays <= 0) return true;
    if (lastVerified == null) return true;
    final diff = now.difference(lastVerified);
    return diff >= Duration(days: intervalDays);
  }

  // ---------------------------------------------------------------------------
  // Bitwarden Encrypted JSON Cryptographic Reference Pipeline
  // ---------------------------------------------------------------------------

  /// RFC 5869 HKDF-Expand with HMAC-SHA256 for 32-byte subkey.
  static Uint8List hkdfExpandSha256(List<int> prk, String info) {
    final hmac = crypto_pkg.Hmac(crypto_pkg.sha256, prk);
    final digest = hmac.convert([...utf8.encode(info), 1]);
    return Uint8List.fromList(digest.bytes);
  }

  /// Generates a Bitwarden-compatible HKDF expanded key pair (32-byte encKey, 32-byte macKey).
  static Future<({Uint8List encKey, Uint8List macKey})> deriveBitwardenSubKeys({
    required String password,
    required String salt,
    int kdfIterations = 100000,
  }) async {
    final pbkdf2 = Pbkdf2(
      macAlgorithm: Hmac.sha256(),
      iterations: kdfIterations,
      bits: 256,
    );
    final masterKey = await pbkdf2.deriveKey(
      secretKey: SecretKey(utf8.encode(password)),
      nonce: utf8.encode(salt.toLowerCase().trim()),
    );
    final masterKeyBytes = await masterKey.extractBytes();

    final encKeyBytes = hkdfExpandSha256(masterKeyBytes, 'enc');
    final macKeyBytes = hkdfExpandSha256(masterKeyBytes, 'mac');

    return (
      encKey: encKeyBytes,
      macKey: macKeyBytes,
    );
  }

  /// Encrypts plaintext string into Bitwarden CipherString format: `2.<iv>|<ciphertext>|<mac>`.
  static Future<String> encryptBitwardenCipherString({
    required String plaintext,
    required Uint8List encKey,
    required Uint8List macKey,
  }) async {
    final iv = Uint8List(16);
    for (int i = 0; i < 16; i++) {
      iv[i] = (i * 17 + 5) & 0xFF;
    }

    final aesCbc = AesCbc.with256bits(macAlgorithm: MacAlgorithm.empty);
    final secretBox = await aesCbc.encrypt(
      utf8.encode(plaintext),
      secretKey: SecretKey(encKey),
      nonce: iv,
    );

    final ivB64 = base64Encode(iv);
    final cipherB64 = base64Encode(secretBox.cipherText);

    final macPayload = Uint8List.fromList([...iv, ...secretBox.cipherText]);
    final hmac = crypto_pkg.Hmac(crypto_pkg.sha256, macKey);
    final macDigest = hmac.convert(macPayload);
    final macB64 = base64Encode(macDigest.bytes);

    return '2.$ivB64|$cipherB64|$macB64';
  }

  /// Decrypts Bitwarden CipherString (`2.<iv>|<ciphertext>|<mac>`) verifying HMAC-SHA256.
  static Future<String> decryptBitwardenCipherString({
    required String cipherString,
    required Uint8List encKey,
    required Uint8List macKey,
  }) async {
    if (!cipherString.startsWith('2.')) {
      throw const FormatException('Unsupported or invalid Bitwarden encType');
    }
    final raw = cipherString.substring(2);
    final parts = raw.split('|');
    if (parts.length != 3) {
      throw const FormatException('Invalid Bitwarden CipherString structure');
    }

    final iv = base64Decode(parts[0]);
    final cipherText = base64Decode(parts[1]);
    final expectedMac = base64Decode(parts[2]);

    final macPayload = Uint8List.fromList([...iv, ...cipherText]);
    final hmac = crypto_pkg.Hmac(crypto_pkg.sha256, macKey);
    final calculatedMac = hmac.convert(macPayload).bytes;

    if (!CryptoService.constantTimeEquals(calculatedMac, expectedMac)) {
      throw const FormatException(
        'Bitwarden MAC verification failed (wrong password or tampered data)',
      );
    }

    final aesCbc = AesCbc.with256bits(macAlgorithm: MacAlgorithm.empty);
    final decryptedBytes = await aesCbc.decrypt(
      SecretBox(cipherText, nonce: iv, mac: Mac.empty),
      secretKey: SecretKey(encKey),
    );

    return utf8.decode(decryptedBytes);
  }

  /// Generates a valid Bitwarden encrypted JSON export string for testing.
  static Future<String> createBitwardenEncryptedJsonFixture({
    required String password,
    required String userEmail,
    required String innerJsonPlaintext,
  }) async {
    final subKeys = await deriveBitwardenSubKeys(
      password: password,
      salt: userEmail,
    );
    final encryptedData = await encryptBitwardenCipherString(
      plaintext: innerJsonPlaintext,
      encKey: subKeys.encKey,
      macKey: subKeys.macKey,
    );

    final envelope = {
      'encrypted': true,
      'passwordProtected': true,
      'kdfType': 0,
      'kdfIterations': 100000,
      'salt': userEmail,
      'data': encryptedData,
    };
    return jsonEncode(envelope);
  }

  // ---------------------------------------------------------------------------
  // Desktop Browser Extension Loopback Bridge Harness (Legacy Compatibility)
  // ---------------------------------------------------------------------------

  /// Creates a local HTTP loopback bridge server simulating `BrowserBridgeService`.
  static Future<TestBrowserBridgeHarness> startTestBridge({
    required String pairingToken,
    required List<VaultItem> Function() getItems,
    required bool Function() isUnlocked,
    void Function(Map<String, dynamic> captured)? onCredentialCaptured,
  }) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final harness = TestBrowserBridgeHarness(
      server: server,
      pairingToken: pairingToken,
      getItems: getItems,
      isUnlocked: isUnlocked,
      onCredentialCaptured: onCredentialCaptured,
    );
    harness.listen();
    return harness;
  }

  // ---------------------------------------------------------------------------
  // Centralized TOTP Ticker Simulator
  // ---------------------------------------------------------------------------

  static CentralizedTotpTicker createCentralTicker() {
    return CentralizedTotpTicker();
  }

  /// Generates a secure random password with requested complexity options.
  static String generateSecureRandomPassword({
    int length = 20,
    bool includeUppercase = true,
    bool includeLowercase = true,
    bool includeNumbers = true,
    bool includeSymbols = true,
    bool avoidAmbiguous = false,
  }) {
    String upper = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ';
    String lower = 'abcdefghijklmnopqrstuvwxyz';
    String numbers = '0123456789';
    String symbols = '!@#\$%^&*()-_=+[]{}|;:,.<>?';

    if (avoidAmbiguous) {
      upper = upper.replaceAll(RegExp(r'[OI]'), '');
      lower = lower.replaceAll(RegExp(r'[l]'), '');
      numbers = numbers.replaceAll(RegExp(r'[01]'), '');
    }

    String pool = '';
    if (includeUppercase) pool += upper;
    if (includeLowercase) pool += lower;
    if (includeNumbers) pool += numbers;
    if (includeSymbols) pool += symbols;

    if (pool.isEmpty) return '';

    final random = Random.secure();
    final chars = <String>[];
    if (includeUppercase && upper.isNotEmpty) {
      chars.add(upper[random.nextInt(upper.length)]);
    }
    if (includeLowercase && lower.isNotEmpty) {
      chars.add(lower[random.nextInt(lower.length)]);
    }
    if (includeNumbers && numbers.isNotEmpty) {
      chars.add(numbers[random.nextInt(numbers.length)]);
    }
    if (includeSymbols && symbols.isNotEmpty) {
      chars.add(symbols[random.nextInt(symbols.length)]);
    }

    while (chars.length < length) {
      chars.add(pool[random.nextInt(pool.length)]);
    }

    chars.shuffle(random);
    return chars.join();
  }

  // ---------------------------------------------------------------------------
  // Sample Data Fixtures
  // ---------------------------------------------------------------------------

  static VaultItem sampleCredential({
    String id = 'cred-1',
    String title = 'GitHub Dev',
    String username = 'octocat',
    String password = 'SuperSecretPassword!2026',
    String website = 'https://github.com/login',
    String totpSecret = 'JBSWY3DPEHPK3PXP',
    String? folderId,
    List<VaultAttachmentMeta> attachments = const [],
  }) {
    return VaultItem(
      id: id,
      type: VaultItemType.credential,
      title: title,
      username: username,
      password: password,
      website: website,
      totpSecret: totpSecret,
      folderId: folderId,
      attachments: attachments,
      passwordLastModified: DateTime.now().toUtc(),
      clientUpdatedAt: DateTime.now().toUtc(),
    );
  }

  static VaultItem sampleCard({
    String id = 'card-1',
    String title = 'Work Corporate Card',
    String cardNumber = '4111 1111 1111 1111',
    String cardExpiry = '12/28',
    String cardCvv = '123',
    String cardHolder = 'Alice Cooper',
  }) {
    return VaultItem(
      id: id,
      type: VaultItemType.card,
      title: title,
      cardNumber: cardNumber,
      cardExpiry: cardExpiry,
      cardCvv: cardCvv,
      cardHolder: cardHolder,
      clientUpdatedAt: DateTime.now().toUtc(),
    );
  }

  static VaultFolder sampleFolder({
    String id = 'folder-1',
    String name = 'Development',
  }) {
    return VaultFolder(
      id: id,
      name: name,
      updatedAt: DateTime.now().toUtc(),
    );
  }
}

/// Harness managing an ephemeral loopback bridge for testing extension integration.
class TestBrowserBridgeHarness {
  final HttpServer server;
  final String pairingToken;
  final List<VaultItem> Function() getItems;
  final bool Function() isUnlocked;
  final void Function(Map<String, dynamic> captured)? onCredentialCaptured;
  StreamSubscription<HttpRequest>? _subscription;

  TestBrowserBridgeHarness({
    required this.server,
    required this.pairingToken,
    required this.getItems,
    required this.isUnlocked,
    this.onCredentialCaptured,
  });

  int get port => server.port;
  String get baseUrl => 'http://127.0.0.1:$port';

  http.Client get client => _TestBridgeHttpClient(this);

  Future<http.Response> handleRequest({
    required String path,
    required String method,
    Map<String, String>? headers,
    String? bodyStr,
  }) async {
    final origin = headers?['origin'] ?? headers?['Origin'] ?? '';
    if (origin.isNotEmpty &&
        !origin.startsWith('chrome-extension://') &&
        !origin.startsWith('moz-extension://')) {
      return http.Response(
        jsonEncode({'error': 'Forbidden origin'}),
        HttpStatus.forbidden,
      );
    }

    final authHeader =
        headers?['authorization'] ?? headers?['Authorization'] ?? '';
    final isPaired = authHeader == 'Bearer $pairingToken';

    if (path == '/status' && method == 'GET') {
      return http.Response(
        jsonEncode({
          'status': isUnlocked() ? 'unlocked' : 'locked',
          'version': '1.3.1',
        }),
        HttpStatus.ok,
        headers: {'content-type': 'application/json'},
      );
    }

    if (path == '/pair' && method == 'POST') {
      return http.Response(
        jsonEncode({'token': pairingToken}),
        HttpStatus.ok,
        headers: {'content-type': 'application/json'},
      );
    }

    if (!isPaired) {
      return http.Response(
        jsonEncode({'error': 'Unauthorized'}),
        HttpStatus.unauthorized,
        headers: {'content-type': 'application/json'},
      );
    }

    if (!isUnlocked()) {
      return http.Response(
        jsonEncode({'error': 'Vault is locked'}),
        HttpStatus.locked,
        headers: {'content-type': 'application/json'},
      );
    }

    if (path == '/query' && method == 'POST') {
      final Map<String, dynamic> body;
      try {
        body = (bodyStr != null && bodyStr.isNotEmpty)
            ? jsonDecode(bodyStr) as Map<String, dynamic>
            : <String, dynamic>{};
      } catch (_) {
        return http.Response(
          jsonEncode({'error': 'Malformed JSON payload'}),
          HttpStatus.badRequest,
          headers: {'content-type': 'application/json'},
        );
      }
      final queryUrl = (body['url']?.toString() ?? '').toLowerCase();
      final matches = getItems().where((item) {
        if (item.type != VaultItemType.credential) return false;
        final site = item.website.toLowerCase();
        return queryUrl.isNotEmpty && site.contains(queryUrl);
      }).map((item) => {
            'id': item.id,
            'title': item.title,
            'username': item.username,
            'password': item.password,
            'totp': item.totpSecret,
          }).toList();

      return http.Response(
        jsonEncode({'matches': matches}),
        HttpStatus.ok,
        headers: {'content-type': 'application/json'},
      );
    }

    if (path == '/capture' && method == 'POST') {
      final Map<String, dynamic> body;
      try {
        body = (bodyStr != null && bodyStr.isNotEmpty)
            ? jsonDecode(bodyStr) as Map<String, dynamic>
            : <String, dynamic>{};
      } catch (_) {
        return http.Response(
          jsonEncode({'error': 'Malformed JSON payload'}),
          HttpStatus.badRequest,
          headers: {'content-type': 'application/json'},
        );
      }
      onCredentialCaptured?.call(body);
      return http.Response(
        jsonEncode({'success': true}),
        HttpStatus.created,
        headers: {'content-type': 'application/json'},
      );
    }

    return http.Response('Not Found', HttpStatus.notFound);
  }

  void listen() {
    _subscription = server.listen((request) async {
      final bodyBytes =
          await request.fold<List<int>>([], (acc, chunk) => acc..addAll(chunk));
      final bodyStr = utf8.decode(bodyBytes);
      final headersMap = <String, String>{};
      request.headers.forEach((name, values) {
        if (values.isNotEmpty) headersMap[name] = values.first;
      });

      final response = await handleRequest(
        path: request.uri.path,
        method: request.method,
        headers: headersMap,
        bodyStr: bodyStr,
      );

      request.response.statusCode = response.statusCode;
      response.headers.forEach((name, value) {
        request.response.headers.set(name, value);
      });
      request.response.write(response.body);
      await request.response.close();
    });
  }

  Future<void> close() async {
    await _subscription?.cancel();
    await server.close(force: true);
  }
}

class _TestBridgeHttpClient extends http.BaseClient {
  final TestBrowserBridgeHarness harness;
  _TestBridgeHttpClient(this.harness);

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final bodyBytes = await request.finalize().toBytes();
    final bodyStr = utf8.decode(bodyBytes);
    final response = await harness.handleRequest(
      path: request.url.path,
      method: request.method,
      headers: request.headers,
      bodyStr: bodyStr,
    );
    return http.StreamedResponse(
      Stream.value(utf8.encode(response.body)),
      response.statusCode,
      headers: response.headers,
    );
  }
}

/// Consolidated TOTP ticker broadcasting stream for low background footprint.
class CentralizedTotpTicker {
  final StreamController<DateTime> _controller =
      StreamController<DateTime>.broadcast();
  Timer? _timer;
  int _activeSubscribers = 0;
  bool _isPaused = false;

  CentralizedTotpTicker() {
    _startTimer();
  }

  void _startTimer() {
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!_isPaused && !_controller.isClosed) {
        _controller.add(DateTime.now());
      }
    });
  }

  StreamSubscription<DateTime> subscribe(void Function(DateTime) onTick) {
    _activeSubscribers++;
    final sub = _controller.stream.listen(onTick);
    return _TickerSubscription(sub, () {
      _activeSubscribers = (_activeSubscribers - 1).clamp(0, 999999);
    });
  }

  void pause() {
    _isPaused = true;
  }

  void resume() {
    _isPaused = false;
  }

  int get activeSubscribers => _activeSubscribers;
  bool get isPaused => _isPaused;

  void dispose() {
    _timer?.cancel();
    _controller.close();
  }
}

class _TickerSubscription implements StreamSubscription<DateTime> {
  final StreamSubscription<DateTime> _inner;
  final void Function() _onCancel;
  _TickerSubscription(this._inner, this._onCancel);

  @override
  Future<void> cancel() {
    _onCancel();
    return _inner.cancel();
  }

  @override
  void onData(void Function(DateTime data)? handleData) =>
      _inner.onData(handleData);

  @override
  void onError(Function? handleError) => _inner.onError(handleError);

  @override
  void onDone(void Function()? handleDone) => _inner.onDone(handleDone);

  @override
  void pause([Future<void>? resumeSignal]) => _inner.pause(resumeSignal);

  @override
  void resume() => _inner.resume();

  @override
  bool get isPaused => _inner.isPaused;

  @override
  Future<E> asFuture<E>([E? futureValue]) => _inner.asFuture(futureValue);
}
