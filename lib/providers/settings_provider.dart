import 'dart:io' show Platform;
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../constants.dart';
import '../services/clipboard_service.dart';
import '../services/native_bridge_service.dart';

enum AppThemePreference {
  system,
  light,
  dark,
  amoled,
}

class SettingsProvider extends ChangeNotifier {
  static bool get defaultLockOnBackground {
    if (kIsWeb) return false;
    return Platform.isAndroid || Platform.isIOS;
  }

  AppThemePreference _themePreference = AppThemePreference.system;
  double _fontScale = 1.0;
  String _localeCode = 'system'; // 'system', 'tr', 'en'

  int _autoLockMinutes = 5; // 0 = off, 1, 5, 15
  bool _lockOnBackground = defaultLockOnBackground;
  bool _flagSecureEnabled = true;
  int _clipboardTimeoutSeconds = 30; // 0 = off, 10, 30, 60
  int _twoFactorRepromptDays = 30; // 30, 60, 90 (default: 30)

  bool _trayEnabled = true;
  bool _globalHotkeyEnabled = true;
  bool _autofillEnabled = false;
  int _globalExpiryDays = 0;
  bool _autoCheckUpdates = true;
  DateTime? _lastUpdateCheckAt;
  static const double minSidebarWidth = 180.0;
  static const double maxSidebarWidth = 360.0;
  static const double defaultSidebarWidth = 256.0;
  static const double collapsedSidebarWidth = 64.0;

  bool _desktopWindowMaximized = false;
  double? _desktopWindowWidth;
  double? _desktopWindowHeight;
  bool _powerSavingMode = false;
  double _sidebarWidth = defaultSidebarWidth;
  bool _sidebarCollapsed = false;
  bool _showWebsiteIcons = false;
  bool _secretValueObscured = true;

  // Persisted Password Generator settings
  String _pwGenMode = 'password'; // 'password' or 'passphrase'
  int _pwGenLength = 24;
  bool _pwGenUppercase = true;
  bool _pwGenLowercase = true;
  bool _pwGenDigits = true;
  bool _pwGenSymbols = true;
  bool _pwGenExcludeAmbiguous = true;
  int _pwGenWordCount = 5;
  String _pwGenSeparator = '-';
  bool _pwGenCapitalizeWords = true;
  bool _pwGenIncludeNumber = true;

  static const List<String> allowedPwGenSeparators = ['-', '_', '.', ' ', '#', '/'];

  bool _loaded = false;

  AppThemePreference get themePreference => _themePreference;
  double get fontScale => _fontScale;
  String get localeCode => _localeCode;
  int get autoLockMinutes => _autoLockMinutes;
  bool get lockOnBackground => _lockOnBackground;
  bool get flagSecureEnabled => _flagSecureEnabled;
  int get clipboardTimeoutSeconds => _clipboardTimeoutSeconds;
  int get twoFactorRepromptDays => _twoFactorRepromptDays;
  bool get trayEnabled => _trayEnabled;
  bool get globalHotkeyEnabled => _globalHotkeyEnabled;
  bool get autofillEnabled => _autofillEnabled;
  int get globalExpiryDays => _globalExpiryDays;
  bool get autoCheckUpdates => _autoCheckUpdates;
  DateTime? get lastUpdateCheckAt => _lastUpdateCheckAt;
  bool get desktopWindowMaximized => _desktopWindowMaximized;
  double? get desktopWindowWidth => _desktopWindowWidth;
  double? get desktopWindowHeight => _desktopWindowHeight;
  bool get powerSavingMode => _powerSavingMode;
  double get sidebarWidth => _sidebarWidth;
  bool get sidebarCollapsed => _sidebarCollapsed;
  bool get showWebsiteIcons => _showWebsiteIcons;
  bool get secretValueObscured => _secretValueObscured;
  String get pwGenMode => _pwGenMode;
  int get pwGenLength => _pwGenLength;
  bool get pwGenUppercase => _pwGenUppercase;
  bool get pwGenLowercase => _pwGenLowercase;
  bool get pwGenDigits => _pwGenDigits;
  bool get pwGenSymbols => _pwGenSymbols;
  bool get pwGenExcludeAmbiguous => _pwGenExcludeAmbiguous;
  int get pwGenWordCount => _pwGenWordCount;
  String get pwGenSeparator => _pwGenSeparator;
  bool get pwGenCapitalizeWords => _pwGenCapitalizeWords;
  bool get pwGenIncludeNumber => _pwGenIncludeNumber;
  bool get isLoaded => _loaded;

  ThemeMode get themeMode {
    switch (_themePreference) {
      case AppThemePreference.light:
        return ThemeMode.light;
      case AppThemePreference.dark:
      case AppThemePreference.amoled:
        return ThemeMode.dark;
      case AppThemePreference.system:
        return ThemeMode.system;
    }
  }

  bool get isAmoledBlack => _themePreference == AppThemePreference.amoled;

  Locale? get locale {
    if (_localeCode == 'tr') return const Locale('tr');
    if (_localeCode == 'en') return const Locale('en');
    return null;
  }

  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();

    final themeRaw = prefs.getString(AppConstants.keyThemePreference) ?? 'system';
    _themePreference = AppThemePreference.values.firstWhere(
      (e) => e.name == themeRaw,
      orElse: () => AppThemePreference.system,
    );
    _fontScale =
        (prefs.getDouble(AppConstants.keyFontScale) ?? 1.0).clamp(0.85, 1.35);
    _localeCode = prefs.getString(AppConstants.keyLocaleCode) ?? 'system';

    _autoLockMinutes = prefs.getInt(AppConstants.keyAutoLockMinutes) ?? 5;
    _lockOnBackground =
        prefs.getBool(AppConstants.keyLockOnBackground) ?? defaultLockOnBackground;
    _flagSecureEnabled =
        prefs.getBool(AppConstants.keyFlagSecureEnabled) ?? true;
    _clipboardTimeoutSeconds =
        prefs.getInt(AppConstants.keyClipboardTimeoutSeconds) ?? 30;
    _twoFactorRepromptDays =
        prefs.getInt(AppConstants.keyTwoFactorRepromptDays) ?? 30;

    _trayEnabled = prefs.getBool(AppConstants.keyTrayEnabled) ?? true;
    _globalHotkeyEnabled =
        prefs.getBool(AppConstants.keyGlobalHotkeyEnabled) ?? true;
    _autofillEnabled = prefs.getBool(AppConstants.keyAutofillEnabled) ?? false;
    _globalExpiryDays =
        prefs.getInt(AppConstants.keyGlobalPasswordExpiryDays) ?? 0;
    _autoCheckUpdates =
        prefs.getBool(AppConstants.keyAutoCheckUpdates) ?? true;
    final lastCheckIso = prefs.getString(AppConstants.keyLastUpdateCheckIso);
    _lastUpdateCheckAt =
        lastCheckIso != null ? DateTime.tryParse(lastCheckIso) : null;
    _desktopWindowMaximized =
        prefs.getBool(AppConstants.keyDesktopWindowMaximized) ?? false;
    _desktopWindowWidth = prefs.getDouble(AppConstants.keyDesktopWindowWidth);
    _desktopWindowHeight = prefs.getDouble(AppConstants.keyDesktopWindowHeight);
    _powerSavingMode =
        prefs.getBool(AppConstants.keyPowerSavingMode) ?? false;
    _sidebarWidth = (prefs.getDouble(AppConstants.keySidebarWidth) ??
            defaultSidebarWidth)
        .clamp(minSidebarWidth, maxSidebarWidth)
        .toDouble();
    _sidebarCollapsed =
        prefs.getBool(AppConstants.keySidebarCollapsed) ?? false;
    _showWebsiteIcons =
        prefs.getBool(AppConstants.keyShowWebsiteIcons) ?? false;
    _secretValueObscured =
        prefs.getBool(AppConstants.keySecretValueObscured) ?? true;

    final rawMode = prefs.getString(AppConstants.keyPwGenMode);
    _pwGenMode = rawMode == 'passphrase' ? 'passphrase' : 'password';
    _pwGenLength =
        (prefs.getInt(AppConstants.keyPwGenLength) ?? 24).clamp(8, 256);
    _pwGenUppercase = prefs.getBool(AppConstants.keyPwGenUppercase) ?? true;
    _pwGenLowercase = prefs.getBool(AppConstants.keyPwGenLowercase) ?? true;
    _pwGenDigits = prefs.getBool(AppConstants.keyPwGenDigits) ?? true;
    _pwGenSymbols = prefs.getBool(AppConstants.keyPwGenSymbols) ?? true;
    if (!_pwGenUppercase && !_pwGenLowercase && !_pwGenDigits && !_pwGenSymbols) {
      _pwGenLowercase = true;
    }
    _pwGenExcludeAmbiguous =
        prefs.getBool(AppConstants.keyPwGenExcludeAmbiguous) ?? true;
    _pwGenWordCount =
        (prefs.getInt(AppConstants.keyPwGenWordCount) ?? 5).clamp(3, 12);
    final rawSep = prefs.getString(AppConstants.keyPwGenSeparator) ?? '-';
    _pwGenSeparator =
        allowedPwGenSeparators.contains(rawSep) ? rawSep : '-';
    _pwGenCapitalizeWords =
        prefs.getBool(AppConstants.keyPwGenCapitalizeWords) ?? true;
    _pwGenIncludeNumber =
        prefs.getBool(AppConstants.keyPwGenIncludeNumber) ?? true;

    _applyImageCacheLimits(_powerSavingMode);

    ClipboardService.setDefaultTimeoutSeconds(_clipboardTimeoutSeconds);
    await NativeBridgeService.setFlagSecure(_flagSecureEnabled);
    await NativeBridgeService.configureDesktopShell(
      trayEnabled: _trayEnabled,
      globalHotkeyEnabled: _globalHotkeyEnabled,
    );

    _loaded = true;
    notifyListeners();
  }

  Future<void> setThemePreference(AppThemePreference pref) async {
    _themePreference = pref;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(AppConstants.keyThemePreference, pref.name);
    notifyListeners();
  }

  Future<void> setFontScale(double scale) async {
    _fontScale = scale.clamp(0.85, 1.35);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(AppConstants.keyFontScale, _fontScale);
    notifyListeners();
  }

  Future<void> setLocaleCode(String code) async {
    _localeCode = code;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(AppConstants.keyLocaleCode, code);
    notifyListeners();
  }

  Future<void> setAutoLockMinutes(int minutes) async {
    _autoLockMinutes = minutes;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(AppConstants.keyAutoLockMinutes, minutes);
    notifyListeners();
  }

  Future<void> setLockOnBackground(bool enabled) async {
    _lockOnBackground = enabled;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(AppConstants.keyLockOnBackground, enabled);
    notifyListeners();
  }

  Future<void> setFlagSecureEnabled(bool enabled) async {
    _flagSecureEnabled = enabled;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(AppConstants.keyFlagSecureEnabled, enabled);
    await NativeBridgeService.setFlagSecure(enabled);
    notifyListeners();
  }

  Future<void> setClipboardTimeoutSeconds(int seconds) async {
    _clipboardTimeoutSeconds = seconds;
    ClipboardService.setDefaultTimeoutSeconds(seconds);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(AppConstants.keyClipboardTimeoutSeconds, seconds);
    notifyListeners();
  }

  Future<void> setTwoFactorRepromptDays(int days) async {
    _twoFactorRepromptDays = days;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(AppConstants.keyTwoFactorRepromptDays, days);
    notifyListeners();
  }

  Future<void> setTrayEnabled(bool enabled) async {
    _trayEnabled = enabled;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(AppConstants.keyTrayEnabled, enabled);
    await NativeBridgeService.configureDesktopShell(
      trayEnabled: _trayEnabled,
      globalHotkeyEnabled: _globalHotkeyEnabled,
    );
    notifyListeners();
  }

  Future<void> setGlobalHotkeyEnabled(bool enabled) async {
    _globalHotkeyEnabled = enabled;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(AppConstants.keyGlobalHotkeyEnabled, enabled);
    await NativeBridgeService.configureDesktopShell(
      trayEnabled: _trayEnabled,
      globalHotkeyEnabled: _globalHotkeyEnabled,
    );
    notifyListeners();
  }

  Future<void> setAutofillEnabled(bool enabled) async {
    _autofillEnabled = enabled;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(AppConstants.keyAutofillEnabled, enabled);
    if (!enabled) {
      await NativeBridgeService.clearAutofillIndex();
    }
    notifyListeners();
  }

  Future<void> setGlobalExpiryDays(int days) async {
    _globalExpiryDays = days;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(AppConstants.keyGlobalPasswordExpiryDays, days);
    notifyListeners();
  }

  Future<void> setAutoCheckUpdates(bool enabled) async {
    _autoCheckUpdates = enabled;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(AppConstants.keyAutoCheckUpdates, enabled);
    notifyListeners();
  }

  /// True when startup update check should run once per app launch.
  bool get shouldCheckUpdateOnLaunch => _autoCheckUpdates;

  bool shouldRunStartupUpdateCheck({
    DateTime? now,
    Duration minInterval = const Duration(hours: 12),
  }) {
    if (!_autoCheckUpdates) return false;
    final last = _lastUpdateCheckAt;
    if (last == null) return true;
    final current = (now ?? DateTime.now().toUtc()).toUtc();
    return current.difference(last.toUtc()) >= minInterval;
  }

  Future<void> recordUpdateCheck([DateTime? now]) async {
    final ts = (now ?? DateTime.now().toUtc()).toUtc();
    _lastUpdateCheckAt = ts;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      AppConstants.keyLastUpdateCheckIso,
      ts.toIso8601String(),
    );
    notifyListeners();
  }

  Future<void> setDesktopWindowMaximized(bool maximized) async {
    if (_desktopWindowMaximized == maximized) return;
    _desktopWindowMaximized = maximized;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(AppConstants.keyDesktopWindowMaximized, maximized);
    notifyListeners();
  }

  Future<void> setDesktopWindowSize(double width, double height) async {
    if (width <= 0 || height <= 0) return;
    if (_desktopWindowWidth == width && _desktopWindowHeight == height) {
      return;
    }
    _desktopWindowWidth = width;
    _desktopWindowHeight = height;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(AppConstants.keyDesktopWindowWidth, width);
    await prefs.setDouble(AppConstants.keyDesktopWindowHeight, height);
  }

  void _applyImageCacheLimits(bool powerSaving) {
    try {
      final cache = PaintingBinding.instance.imageCache;
      cache.maximumSize = powerSaving ? 30 : 1000;
      cache.maximumSizeBytes = powerSaving ? (15 << 20) : (100 << 20);
      if (powerSaving && cache.currentSize > cache.maximumSize) {
        cache.clear();
      }
    } catch (_) {}
  }

  Future<void> setPowerSavingMode(bool enabled) async {
    if (_powerSavingMode == enabled) return;
    _powerSavingMode = enabled;
    _applyImageCacheLimits(enabled);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(AppConstants.keyPowerSavingMode, enabled);
    notifyListeners();
  }

  Future<void> setSidebarWidth(double width) async {
    final clamped = width.clamp(minSidebarWidth, maxSidebarWidth).toDouble();
    if ((_sidebarWidth - clamped).abs() < 0.5) return;
    _sidebarWidth = clamped;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(AppConstants.keySidebarWidth, clamped);
    notifyListeners();
  }

  Future<void> setSidebarCollapsed(bool collapsed) async {
    if (_sidebarCollapsed == collapsed) return;
    _sidebarCollapsed = collapsed;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(AppConstants.keySidebarCollapsed, collapsed);
    notifyListeners();
  }

  Future<void> toggleSidebarCollapsed() =>
      setSidebarCollapsed(!_sidebarCollapsed);

  Future<void> setShowWebsiteIcons(bool enabled) async {
    if (_showWebsiteIcons == enabled) return;
    _showWebsiteIcons = enabled;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(AppConstants.keyShowWebsiteIcons, enabled);
    notifyListeners();
  }

  Future<void> setSecretValueObscured(bool obscured) async {
    if (_secretValueObscured == obscured) return;
    _secretValueObscured = obscured;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(AppConstants.keySecretValueObscured, obscured);
  }

  Future<void> savePasswordGeneratorSettings({
    String? mode,
    int? length,
    bool? uppercase,
    bool? lowercase,
    bool? digits,
    bool? symbols,
    bool? excludeAmbiguous,
    int? wordCount,
    String? separator,
    bool? capitalizeWords,
    bool? includeNumber,
  }) async {
    if (mode != null) {
      _pwGenMode = mode == 'passphrase' ? 'passphrase' : 'password';
    }
    if (length != null) {
      _pwGenLength = length.clamp(8, 256);
    }
    if (uppercase != null) _pwGenUppercase = uppercase;
    if (lowercase != null) _pwGenLowercase = lowercase;
    if (digits != null) _pwGenDigits = digits;
    if (symbols != null) _pwGenSymbols = symbols;
    if (!_pwGenUppercase && !_pwGenLowercase && !_pwGenDigits && !_pwGenSymbols) {
      _pwGenLowercase = true;
    }
    if (excludeAmbiguous != null) _pwGenExcludeAmbiguous = excludeAmbiguous;
    if (wordCount != null) _pwGenWordCount = wordCount.clamp(3, 12);
    if (separator != null && allowedPwGenSeparators.contains(separator)) {
      _pwGenSeparator = separator;
    }
    if (capitalizeWords != null) _pwGenCapitalizeWords = capitalizeWords;
    if (includeNumber != null) _pwGenIncludeNumber = includeNumber;

    notifyListeners();

    final prefs = await SharedPreferences.getInstance();
    await Future.wait([
      prefs.setString(AppConstants.keyPwGenMode, _pwGenMode),
      prefs.setInt(AppConstants.keyPwGenLength, _pwGenLength),
      prefs.setBool(AppConstants.keyPwGenUppercase, _pwGenUppercase),
      prefs.setBool(AppConstants.keyPwGenLowercase, _pwGenLowercase),
      prefs.setBool(AppConstants.keyPwGenDigits, _pwGenDigits),
      prefs.setBool(AppConstants.keyPwGenSymbols, _pwGenSymbols),
      prefs.setBool(AppConstants.keyPwGenExcludeAmbiguous, _pwGenExcludeAmbiguous),
      prefs.setInt(AppConstants.keyPwGenWordCount, _pwGenWordCount),
      prefs.setString(AppConstants.keyPwGenSeparator, _pwGenSeparator),
      prefs.setBool(AppConstants.keyPwGenCapitalizeWords, _pwGenCapitalizeWords),
      prefs.setBool(AppConstants.keyPwGenIncludeNumber, _pwGenIncludeNumber),
    ]);
  }
}
