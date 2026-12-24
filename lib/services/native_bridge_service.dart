import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

class QuickSearchContext {
  final String? packageName;
  final String? domain;
  final bool quickFillPending;
  final bool hasPasswordField;
  final bool hasOtpField;

  const QuickSearchContext({
    this.packageName,
    this.domain,
    this.quickFillPending = false,
    this.hasPasswordField = false,
    this.hasOtpField = false,
  });

  static QuickSearchContext? fromMap(dynamic raw) {
    if (raw is! Map) return null;
    final rawPkg = raw['packageName']?.toString().trim();
    final rawDom = raw['domain']?.toString().trim();
    return QuickSearchContext(
      packageName: (rawPkg != null && rawPkg.isNotEmpty) ? rawPkg : null,
      domain: (rawDom != null && rawDom.isNotEmpty) ? rawDom : null,
      quickFillPending: raw['quickFillPending'] == true,
      hasPasswordField: raw['hasPasswordField'] == true,
      hasOtpField: raw['hasOtpField'] == true,
    );
  }

  Map<String, dynamic> toMap() => {
        'packageName': packageName,
        'domain': domain,
        'quickFillPending': quickFillPending,
        'hasPasswordField': hasPasswordField,
        'hasOtpField': hasOtpField,
      };
}

class NativeBridgeService {
  static const MethodChannel _channel =
      MethodChannel('com.multipad.multipad/native');

  static bool _initialized = false;
  static bool _handlerRegistered = false;
  static void Function()? _onQuickSearchRequested;
  static void Function(QuickSearchContext? context)?
      _onQuickSearchContextRequested;
  static void Function()? _onLockVaultRequested;
  static void Function(bool isMaximized)? onWindowMaximizedChanged;
  static final List<void Function(bool isMaximized)>
      _windowMaximizedListeners = [];
  static void Function(bool isVisible)? onWindowVisibilityChanged;
  static final List<void Function(bool isVisible)>
      _windowVisibilityListeners = [];
  static bool _isWindowVisible = true;
  static QuickSearchContext? _lastQuickSearchContext;

  static bool get isWindowVisible => _isWindowVisible;

  static void addWindowMaximizedListener(
    void Function(bool isMaximized) listener,
  ) {
    if (!_windowMaximizedListeners.contains(listener)) {
      _windowMaximizedListeners.add(listener);
    }
  }

  static void removeWindowMaximizedListener(
    void Function(bool isMaximized) listener,
  ) {
    _windowMaximizedListeners.remove(listener);
  }

  static void addWindowVisibilityListener(
    void Function(bool isVisible) listener,
  ) {
    if (!_windowVisibilityListeners.contains(listener)) {
      _windowVisibilityListeners.add(listener);
    }
  }

  static void removeWindowVisibilityListener(
    void Function(bool isVisible) listener,
  ) {
    _windowVisibilityListeners.remove(listener);
  }

  static QuickSearchContext? get lastQuickSearchContext =>
      _lastQuickSearchContext;

  static QuickSearchContext? consumeLastQuickSearchContext() {
    final ctx = _lastQuickSearchContext;
    _lastQuickSearchContext = null;
    return ctx;
  }

  static QuickSearchContext? consumePendingQuickSearchContext() =>
      consumeLastQuickSearchContext();

  static Future<void> initialize({
    void Function()? onQuickSearchRequested,
    void Function(QuickSearchContext? context)? onQuickSearchContextRequested,
    void Function()? onLockVaultRequested,
    void Function(bool isMaximized)? onWindowMaximizedChanged,
    void Function(bool isVisible)? onWindowVisibilityChanged,
  }) async {
    _onQuickSearchRequested =
        onQuickSearchRequested ?? _onQuickSearchRequested;
    _onQuickSearchContextRequested =
        onQuickSearchContextRequested ?? _onQuickSearchContextRequested;
    _onLockVaultRequested = onLockVaultRequested ?? _onLockVaultRequested;
    NativeBridgeService.onWindowMaximizedChanged =
        onWindowMaximizedChanged ??
            NativeBridgeService.onWindowMaximizedChanged;
    NativeBridgeService.onWindowVisibilityChanged =
        onWindowVisibilityChanged ??
            NativeBridgeService.onWindowVisibilityChanged;
    if (_initialized || kIsWeb) return;
    _initialized = true;

    ensureHandlerRegistered();

    await _consumePendingLaunchAction();
  }

  /// Registers the incoming native MethodChannel handler idempotently without
  /// triggering startup launch-action consumption.
  static void ensureHandlerRegistered() {
    if (_handlerRegistered || kIsWeb) return;
    _handlerRegistered = true;
    _channel.setMethodCallHandler(_handleMethodCall);
  }

  static Future<dynamic> _handleMethodCall(MethodCall call) async {
    switch (call.method) {
      case 'onQuickSearchRequested':
        final ctx = QuickSearchContext.fromMap(call.arguments);
        _lastQuickSearchContext = ctx;
        _onQuickSearchContextRequested?.call(ctx);
        _onQuickSearchRequested?.call();
        break;
      case 'onLockVaultRequested':
        _onLockVaultRequested?.call();
        break;
      case 'onWindowMaximizedChanged':
        bool? isMaximized;
        final args = call.arguments;
        if (args is Map) {
          final raw = args['isMaximized'];
          if (raw is bool) {
            isMaximized = raw;
          }
        } else if (args is bool) {
          isMaximized = args;
        }
        if (isMaximized != null) {
          NativeBridgeService.onWindowMaximizedChanged?.call(isMaximized);
          for (final listener
              in List<void Function(bool)>.from(_windowMaximizedListeners)) {
            listener(isMaximized);
          }
        }
        break;
      case 'onWindowVisibilityChanged':
        bool? isVisible;
        final args = call.arguments;
        if (args is Map) {
          final raw = args['isVisible'];
          if (raw is bool) {
            isVisible = raw;
          }
        } else if (args is bool) {
          isVisible = args;
        }
        if (isVisible != null) {
          _isWindowVisible = isVisible;
          NativeBridgeService.onWindowVisibilityChanged?.call(isVisible);
          for (final listener
              in List<void Function(bool)>.from(_windowVisibilityListeners)) {
            listener(isVisible);
          }
        }
        break;
    }
    return null;
  }

  static Future<void> _consumePendingLaunchAction() async {
    try {
      final rawAction = await _channel
          .invokeMethod<dynamic>('consumePendingLaunchAction')
          .timeout(const Duration(milliseconds: 300));

      String? actionName;
      QuickSearchContext? inlineCtx;
      if (rawAction is String) {
        actionName = rawAction;
      } else if (rawAction is Map) {
        actionName = rawAction['action']?.toString();
        inlineCtx = QuickSearchContext.fromMap(rawAction);
      }

      if (actionName == 'quick_search') {
        QuickSearchContext? ctx;
        try {
          final rawCtx = await _channel
              .invokeMethod<dynamic>('consumePendingQuickSearchContext')
              .timeout(const Duration(milliseconds: 300));
          ctx = QuickSearchContext.fromMap(rawCtx) ?? inlineCtx;
        } on TimeoutException {
          ctx = inlineCtx;
        } on MissingPluginException {
          ctx = inlineCtx;
        } catch (_) {
          ctx = inlineCtx;
        }
        _lastQuickSearchContext = ctx;
        _onQuickSearchContextRequested?.call(ctx);
        _onQuickSearchRequested?.call();
      }
    } on TimeoutException {
      // Ignored if platform does not respond promptly.
    } on MissingPluginException {
      // Ignored on platforms without launch action support or in unit tests.
    } catch (e) {
      debugPrint('consumePendingLaunchAction error: $e');
    }
  }

  @visibleForTesting
  static void resetForTesting() {
    _initialized = false;
    _handlerRegistered = false;
    _onQuickSearchRequested = null;
    _onQuickSearchContextRequested = null;
    _onLockVaultRequested = null;
    onWindowMaximizedChanged = null;
    _windowMaximizedListeners.clear();
    onWindowVisibilityChanged = null;
    _windowVisibilityListeners.clear();
    _isWindowVisible = true;
    _lastQuickSearchContext = null;
    _channel.setMethodCallHandler(null);
  }

  /// Toggles screen capture protection (Android FLAG_SECURE / macOS NSWindow.sharingType / Windows WDA_EXCLUDEFROMCAPTURE).
  static Future<void> setFlagSecure(bool enabled) async {
    if (kIsWeb || !(Platform.isAndroid || Platform.isMacOS || Platform.isWindows)) {
      return;
    }
    try {
      await _channel.invokeMethod('setFlagSecure', {'enabled': enabled});
    } on MissingPluginException {
      // Ignored in tests or unsupported runners
    } catch (e) {
      debugPrint('setFlagSecure error: $e');
    }
  }

  /// Copies text using OS confidential/concealed pasteboard flags so clipboard history
  /// managers (Windows Clipboard History, macOS clipboard recorders, Android 13+) hide it.
  /// Returns true if native platform copy succeeded.
  static Future<bool> copyConfidential(String text) async {
    if (kIsWeb) return false;
    if (!(Platform.isAndroid ||
        Platform.isMacOS ||
        Platform.isWindows ||
        Platform.environment.containsKey('FLUTTER_TEST'))) {
      return false;
    }
    try {
      final result = await _channel.invokeMethod<bool>(
        'copyConfidential',
        {'text': text},
      );
      return result == true;
    } on MissingPluginException {
      return false;
    } catch (e) {
      debugPrint('copyConfidential error: $e');
      return false;
    }
  }

  /// Clears the native OS clipboard safely (using Android 9+ `clearPrimaryClip()` so
  /// Android 10+ background clipboard clearing works even when clipboard reads are blocked,
  /// and macOS/Windows sequence checks so newer user clipboard items aren't clobbered).
  static Future<bool> clearClipboard({String? expectedText}) async {
    if (kIsWeb) return false;
    if (!(Platform.isAndroid ||
        Platform.isMacOS ||
        Platform.isWindows ||
        Platform.environment.containsKey('FLUTTER_TEST'))) {
      return false;
    }
    try {
      final result = await _channel.invokeMethod<bool>(
        'clearClipboard',
        expectedText != null ? {'expectedText': expectedText} : null,
      );
      return result == true;
    } on MissingPluginException {
      return false;
    } catch (e) {
      debugPrint('clearClipboard error: $e');
      return false;
    }
  }

  /// Acquires/releases Android WifiManager.MulticastLock so UDP LAN discovery works reliably.
  static Future<void> setMulticastLock(bool enabled) async {
    if (kIsWeb || !Platform.isAndroid) return;
    try {
      await _channel.invokeMethod('setMulticastLock', {'enabled': enabled});
    } on MissingPluginException {
      // Ignored when plugin channel is unavailable (e.g., tests).
    } catch (e) {
      debugPrint('setMulticastLock error: $e');
    }
  }

  /// Test override to simulate desktop platforms on Linux CI runners or headless tests.
  @visibleForTesting
  static bool? debugIsDesktopOverride;

  /// Returns true if running on desktop (macOS, Windows, or Linux).
  static bool get isDesktopPlatform =>
      debugIsDesktopOverride ??
      (!kIsWeb &&
          (Platform.isMacOS || Platform.isWindows || Platform.isLinux));

  /// Configures macOS Menu Bar StatusItem / Windows System Tray + Global Hotkey (Cmd/Ctrl+Shift+Space).
  static Future<void> configureDesktopShell({
    required bool trayEnabled,
    required bool globalHotkeyEnabled,
  }) async {
    if (!isDesktopPlatform) return;
    try {
      await _channel.invokeMethod('configureDesktopShell', {
        'trayEnabled': trayEnabled,
        'globalHotkeyEnabled': globalHotkeyEnabled,
      });
    } on MissingPluginException {
      // Ignored when plugin channel is unavailable (e.g., tests).
    } catch (e) {
      debugPrint('configureDesktopShell error: $e');
    }
  }

  /// Brings app window forward cleanly when triggered via tray/hotkey.
  static Future<void> bringWindowToFront() async {
    if (!isDesktopPlatform) return;
    try {
      await _channel.invokeMethod('bringWindowToFront');
    } on MissingPluginException {
      // Ignored when plugin channel is unavailable (e.g., tests).
    } catch (_) {
      // Non-critical window focus helper.
    }
  }

  /// Minimizes the desktop window.
  static Future<void> windowMinimize() async {
    if (!isDesktopPlatform) return;
    try {
      await _channel.invokeMethod('windowMinimize');
    } on MissingPluginException {
      // Ignored in tests
    } catch (e) {
      debugPrint('windowMinimize error: $e');
    }
  }

  /// Toggles maximize / restore on the desktop window.
  static Future<void> windowMaximize() async {
    if (!isDesktopPlatform) return;
    try {
      await _channel.invokeMethod('windowMaximize');
    } on MissingPluginException {
      // Ignored in tests
    } catch (e) {
      debugPrint('windowMaximize error: $e');
    }
  }

  /// Closes the desktop window (honors tray preferences).
  static Future<void> windowClose() async {
    if (!isDesktopPlatform) return;
    try {
      await _channel.invokeMethod('windowClose');
    } on MissingPluginException {
      // Ignored in tests
    } catch (e) {
      debugPrint('windowClose error: $e');
    }
  }

  /// Checks if the desktop window is currently maximized.
  static Future<bool> isWindowMaximized() async {
    if (!isDesktopPlatform) return false;
    try {
      final res = await _channel.invokeMethod<bool>('isWindowMaximized');
      return res ?? false;
    } on MissingPluginException {
      return false;
    } catch (e) {
      return false;
    }
  }

  /// Initiates native window dragging on mouse down.
  static Future<void> windowStartDragging() async {
    if (!isDesktopPlatform) return;
    try {
      await _channel.invokeMethod('windowStartDragging');
    } on MissingPluginException {
      // Ignored in tests
    } catch (e) {
      debugPrint('windowStartDragging error: $e');
    }
  }

  /// Pushes hardware-encrypted Android Autofill credential index (or empties it on lock).
  static Future<void> updateAutofillIndex(
    List<Map<String, String>> entries,
  ) async {
    if (kIsWeb) return;
    if (!Platform.isAndroid &&
        !Platform.environment.containsKey('FLUTTER_TEST')) {
      return;
    }
    try {
      await _channel.invokeMethod('updateAutofillIndex', {
        'entries': entries,
      });
    } on MissingPluginException {
      // Ignored when plugin channel is unavailable (e.g., tests).
    } catch (e) {
      debugPrint('updateAutofillIndex error: $e');
    }
  }

  static Future<void> clearAutofillIndex() async {
    if (kIsWeb) return;
    if (!Platform.isAndroid &&
        !Platform.environment.containsKey('FLUTTER_TEST')) {
      return;
    }
    try {
      await _channel.invokeMethod('clearAutofillIndex');
    } on MissingPluginException {
      // Ignored when plugin channel is unavailable (e.g., tests).
    } catch (e) {
      debugPrint('clearAutofillIndex error: $e');
    }
  }

  /// Retrieves credentials captured by Android Autofill while app was in background.
  static Future<List<Map<String, dynamic>>> getPendingAutofillCredentials() async {
    if (kIsWeb) return [];
    if (!Platform.isAndroid && !Platform.environment.containsKey('FLUTTER_TEST')) {
      return [];
    }
    try {
      final result = await _channel.invokeMethod<List<dynamic>>('getPendingAutofillCredentials');
      if (result == null) return [];
      return result
          .whereType<Map>()
          .map((m) => Map<String, dynamic>.from(m))
          .toList();
    } on MissingPluginException {
      return [];
    } catch (e) {
      debugPrint('getPendingAutofillCredentials error: $e');
      return [];
    }
  }

  /// Clears pending autofill credentials after they have been processed or saved.
  static Future<void> clearPendingAutofillCredentials() async {
    if (kIsWeb) return;
    if (!Platform.isAndroid && !Platform.environment.containsKey('FLUTTER_TEST')) {
      return;
    }
    try {
      await _channel.invokeMethod('clearPendingAutofillCredentials');
    } on MissingPluginException {
      // Ignored when plugin channel is unavailable (e.g., tests).
    } catch (e) {
      debugPrint('clearPendingAutofillCredentials error: $e');
    }
  }

  static Future<void> openAndroidAutofillSettings() async {
    if (kIsWeb || !Platform.isAndroid) return;
    try {
      await _channel.invokeMethod('openAutofillSettings');
    } on MissingPluginException {
      // Ignored when plugin channel is unavailable (e.g., tests).
    } catch (e) {
      debugPrint('openAutofillSettings error: $e');
    }
  }

  static Future<bool> isAccessibilityServiceEnabled() async {
    if (kIsWeb || !Platform.isAndroid) return false;
    try {
      final res = await _channel.invokeMethod<bool>('isAccessibilityServiceEnabled');
      return res ?? false;
    } on MissingPluginException {
      return false;
    } catch (e) {
      return false;
    }
  }

  static Future<void> openAccessibilitySettings() async {
    if (kIsWeb || !Platform.isAndroid) return;
    try {
      await _channel.invokeMethod('openAccessibilitySettings');
    } on MissingPluginException {
      // Ignored when plugin channel is unavailable (e.g., tests).
    } catch (e) {
      debugPrint('openAccessibilitySettings error: $e');
    }
  }

  /// Launches Android FileProvider package installer for downloaded APK.
  static Future<void> installAndroidApk(String apkPath) async {
    if (kIsWeb || !Platform.isAndroid) return;
    await _channel.invokeMethod('installApk', {'path': apkPath});
  }

  /// Opens Android "Install unknown apps" settings for MultiPad (API 26+ fallback to Security settings).
  static Future<bool> openUnknownAppSourcesSettings() async {
    if (kIsWeb ||
        (!Platform.isAndroid &&
            !Platform.environment.containsKey('FLUTTER_TEST'))) {
      return false;
    }
    try {
      final res = await _channel.invokeMethod<bool>(
        'openUnknownAppSourcesSettings',
      );
      return res ?? false;
    } on MissingPluginException {
      return false;
    } catch (e) {
      debugPrint('openUnknownAppSourcesSettings error: $e');
      return false;
    }
  }

  /// Returns MultiPad to the background and optionally queues a QuickFill payload
  /// for injection by MultiPadAccessibilityService into the previous app.
  static Future<bool> returnToPreviousApp({
    Map<String, String>? quickFillPayload,
  }) async {
    if (kIsWeb ||
        (!Platform.isAndroid &&
            !Platform.environment.containsKey('FLUTTER_TEST'))) {
      return false;
    }
    try {
      final args = quickFillPayload != null
          ? <String, dynamic>{'quickFillPayload': quickFillPayload}
          : null;
      final res = await _channel.invokeMethod<bool>(
        'returnToPreviousApp',
        args,
      );
      return res ?? false;
    } on MissingPluginException {
      return false;
    } catch (e) {
      debugPrint('returnToPreviousApp error: $e');
      return false;
    }
  }

  /// Clears pending autofill credentials and any queued Android QuickFill payload on lock/logout.
  static Future<void> clearPendingAutofillQueue() async {
    _lastQuickSearchContext = null;
    if (kIsWeb) return;
    if (!Platform.isAndroid && !Platform.environment.containsKey('FLUTTER_TEST')) {
      return;
    }
    try {
      await _channel.invokeMethod('clearPendingQuickFillQueue');
    } on MissingPluginException {
      // Ignored when plugin channel is unavailable (e.g., tests).
    } catch (e) {
      debugPrint('clearPendingQuickFillQueue error: $e');
    }
    await clearPendingAutofillCredentials();
  }

  /// Stores the Master Key wrapped under a hardware-keystore biometric-bound key
  /// (Android Keystore `setUserAuthenticationRequired(true)` + BiometricPrompt CryptoObject).
  /// Returns `true` when hardware binding succeeded, or `null` if unavailable on this platform.
  static Future<bool?> storeBiometricMasterKeyHardware({
    required String masterKeyBase64,
    required String reason,
  }) async {
    if (kIsWeb || !Platform.isAndroid) return null;
    try {
      return await _channel.invokeMethod<bool>(
        'storeBiometricMasterKeyHardware',
        {
          'masterKeyBase64': masterKeyBase64,
          'reason': reason,
        },
      );
    } on MissingPluginException {
      return null;
    } catch (e) {
      debugPrint('storeBiometricMasterKeyHardware error: $e');
      return false;
    }
  }

  /// Retrieves the Master Key using a hardware-bound biometric prompt (CryptoObject).
  /// Returns a map `{status: 'success'|'cancelled'|'missing'|'unsupported', masterKeyBase64?: ...}`.
  static Future<Map<String, dynamic>?> retrieveBiometricMasterKeyHardware({
    required String reason,
  }) async {
    if (kIsWeb || !Platform.isAndroid) return null;
    try {
      final res = await _channel.invokeMethod<dynamic>(
        'retrieveBiometricMasterKeyHardware',
        {'reason': reason},
      );
      if (res is Map) {
        return Map<String, dynamic>.from(res);
      }
      return null;
    } on MissingPluginException {
      return null;
    } catch (e) {
      debugPrint('retrieveBiometricMasterKeyHardware error: $e');
      return {'status': 'error', 'error': e.toString()};
    }
  }

  /// Purges any hardware-bound biometric Master Key material.
  static Future<void> clearBiometricMasterKeyHardware() async {
    if (kIsWeb || !Platform.isAndroid) return;
    try {
      await _channel.invokeMethod('clearBiometricMasterKeyHardware');
    } on MissingPluginException {
      // Ignored when plugin channel is unavailable
    } catch (e) {
      debugPrint('clearBiometricMasterKeyHardware error: $e');
    }
  }

  /// Notifies Android native autofill/accessibility services whether the vault is unlocked.
  static Future<void> setVaultLockState(bool isUnlocked) async {
    if (kIsWeb ||
        (!Platform.isAndroid &&
            !Platform.environment.containsKey('FLUTTER_TEST'))) {
      return;
    }
    try {
      await _channel.invokeMethod('setVaultLockState', {
        'isUnlocked': isUnlocked,
      });
    } on MissingPluginException {
      // Ignored when plugin channel is unavailable (e.g., tests).
    } catch (e) {
      debugPrint('setVaultLockState error: $e');
    }
  }
}
