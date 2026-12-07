import 'dart:async';
import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'constants.dart';
import 'l10n/app_localizations.dart';
import 'providers/auth_provider.dart';
import 'providers/settings_provider.dart';
import 'providers/vault_provider.dart';
import 'screens/auth_screen.dart';
import 'screens/home_screen.dart';
import 'screens/splash_screen.dart';
import 'services/browser_bridge_service.dart';
import 'services/native_bridge_service.dart';
import 'services/pending_capture_coordinator.dart';
import 'services/totp_service.dart';
import 'services/totp_ticker_service.dart';
import 'services/update_service.dart';
import 'models/vault_item.dart';
import 'widgets/desktop_title_bar.dart';
import 'widgets/quick_search_dialog.dart';
import 'widgets/update_dialog.dart';

final GlobalKey<NavigatorState> rootNavigatorKey = GlobalKey<NavigatorState>();

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (!kIsWeb && Platform.isMacOS) {
    try {
      await FilePicker.skipEntitlementsChecks();
    } catch (e) {
      debugPrint('FilePicker.skipEntitlementsChecks notice: $e');
    }
  }

  bool isReturningUser = false;
  try {
    final prefs = await SharedPreferences.getInstance();
    final salt = prefs.getString(AppConstants.keyMasterSalt);
    isReturningUser = salt != null && salt.isNotEmpty;
  } catch (e) {
    debugPrint('Startup returning-user check notice: $e');
  }

  runApp(MultiPadApp(showSplash: !isReturningUser));
}

class _VaultRootGate extends StatelessWidget {
  const _VaultRootGate();

  @override
  Widget build(BuildContext context) {
    return Consumer<AuthProvider>(
      builder: (context, auth, _) {
        return auth.isUnlocked ? const HomeScreen() : const AuthScreen();
      },
    );
  }
}

@visibleForTesting
class AppNavigatorObserver extends NavigatorObserver {
  void Function(Route<dynamic>? oldRoute)? onRouteReplaced;

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    super.didReplace(newRoute: newRoute, oldRoute: oldRoute);
    onRouteReplaced?.call(oldRoute);
  }
}

class MultiPadApp extends StatefulWidget {
  final AuthProvider? authProvider;
  final SettingsProvider? settingsProvider;
  final VaultProvider? vaultProvider;
  final Widget? home;
  final bool showSplash;

  const MultiPadApp({
    super.key,
    this.authProvider,
    this.settingsProvider,
    this.vaultProvider,
    this.home,
    this.showSplash = false,
  });

  @override
  State<MultiPadApp> createState() => _MultiPadAppState();
}

class _MultiPadAppState extends State<MultiPadApp> {
  final AppNavigatorObserver _navigatorObserver = AppNavigatorObserver();

  ThemeData _buildTheme(Brightness brightness, {bool amoled = false}) {
    final isDark = brightness == Brightness.dark;

    final primaryColor = isDark
        ? AppThemeConstants.indigoDark
        : AppThemeConstants.indigoLight;
    final secondaryColor = isDark
        ? AppThemeConstants.slateDark
        : AppThemeConstants.slateLight;

    final Color surfaceColor;
    final Color surfaceLowest;
    final Color surfaceLow;
    final Color surfaceContainer;
    final Color surfaceHigh;
    final Color surfaceHighest;
    final Color outlineVariantColor;
    final Color scaffoldBg;

    if (amoled) {
      surfaceColor = AppThemeConstants.amoledSurface;
      surfaceLowest = AppThemeConstants.amoledSurfaceContainerLowest;
      surfaceLow = AppThemeConstants.amoledSurfaceContainerLow;
      surfaceContainer = AppThemeConstants.amoledSurfaceContainer;
      surfaceHigh = AppThemeConstants.amoledSurfaceContainerHigh;
      surfaceHighest = AppThemeConstants.amoledSurfaceContainerHighest;
      outlineVariantColor = AppThemeConstants.amoledOutlineVariant;
      scaffoldBg = AppThemeConstants.amoledBg;
    } else if (isDark) {
      surfaceColor = AppThemeConstants.darkSurface;
      surfaceLowest = AppThemeConstants.darkSurfaceContainerLowest;
      surfaceLow = AppThemeConstants.darkSurfaceContainerLow;
      surfaceContainer = AppThemeConstants.darkSurfaceContainer;
      surfaceHigh = AppThemeConstants.darkSurfaceContainerHigh;
      surfaceHighest = AppThemeConstants.darkSurfaceContainerHighest;
      outlineVariantColor = AppThemeConstants.darkOutlineVariant;
      scaffoldBg = AppThemeConstants.darkBg;
    } else {
      surfaceColor = AppThemeConstants.lightSurface;
      surfaceLowest = AppThemeConstants.lightSurfaceContainerLowest;
      surfaceLow = AppThemeConstants.lightSurfaceContainerLow;
      surfaceContainer = AppThemeConstants.lightSurfaceContainer;
      surfaceHigh = AppThemeConstants.lightSurfaceContainerHigh;
      surfaceHighest = AppThemeConstants.lightSurfaceContainerHighest;
      outlineVariantColor = AppThemeConstants.lightOutlineVariant;
      scaffoldBg = AppThemeConstants.lightBg;
    }

    final colorScheme = ColorScheme.fromSeed(
      seedColor: primaryColor,
      brightness: brightness,
      primary: primaryColor,
      secondary: secondaryColor,
      surface: surfaceColor,
      surfaceContainerLowest: surfaceLowest,
      surfaceContainerLow: surfaceLow,
      surfaceContainer: surfaceContainer,
      surfaceContainerHigh: surfaceHigh,
      surfaceContainerHighest: surfaceHighest,
      outlineVariant: outlineVariantColor,
    );

    return ThemeData(
      colorScheme: colorScheme,
      useMaterial3: true,
      scaffoldBackgroundColor: scaffoldBg,
      appBarTheme: AppBarTheme(
        backgroundColor: scaffoldBg,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        centerTitle: false,
        titleTextStyle: TextStyle(
          color: colorScheme.onSurface,
          fontSize: 20,
          fontWeight: FontWeight.w700,
          letterSpacing: -0.4,
        ),
      ),
      cardTheme: CardThemeData(
        elevation: 0,
        color: surfaceColor,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(
            color: outlineVariantColor.withValues(alpha: 0.55),
            width: 0.5,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        margin: const EdgeInsets.only(bottom: 10),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: surfaceLow,
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(
            color: outlineVariantColor.withValues(alpha: 0.6),
            width: 0.8,
          ),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(
            color: outlineVariantColor.withValues(alpha: 0.6),
            width: 0.8,
          ),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: primaryColor, width: 1.5),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: colorScheme.error, width: 1.0),
        ),
        hintStyle: TextStyle(
          color: colorScheme.onSurfaceVariant.withValues(alpha: 0.7),
          fontSize: 14,
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: amoled ? AppThemeConstants.amoledSurfaceContainerLow : surfaceColor,
        elevation: 2,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: BorderSide(
            color: outlineVariantColor.withValues(alpha: 0.4),
            width: 0.5,
          ),
        ),
        titleTextStyle: TextStyle(
          color: colorScheme.onSurface,
          fontSize: 18,
          fontWeight: FontWeight.w700,
        ),
        contentTextStyle: TextStyle(
          color: colorScheme.onSurfaceVariant,
          fontSize: 14,
        ),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: amoled ? AppThemeConstants.amoledSurfaceContainerLow : surfaceColor,
        surfaceTintColor: Colors.transparent,
        modalBackgroundColor: amoled ? AppThemeConstants.amoledSurfaceContainerLow : surfaceColor,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        ),
        clipBehavior: Clip.antiAlias,
        showDragHandle: true,
        dragHandleColor: outlineVariantColor,
      ),
      chipTheme: ChipThemeData(
        backgroundColor: surfaceLow,
        selectedColor: colorScheme.primaryContainer,
        side: BorderSide(
          color: outlineVariantColor.withValues(alpha: 0.5),
          width: 0.5,
        ),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
        ),
        labelStyle: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w500,
          color: colorScheme.onSurface,
        ),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
          textStyle: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          side: BorderSide(color: outlineVariantColor),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
          textStyle: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
          textStyle: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
        ),
      ),
      dividerTheme: DividerThemeData(
        color: outlineVariantColor.withValues(alpha: 0.4),
        thickness: 0.5,
        space: 1,
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: amoled ? Colors.black : surfaceLow,
        indicatorColor: colorScheme.primaryContainer,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        labelTextStyle: WidgetStateProperty.resolveWith((states) {
          final isSelected = states.contains(WidgetState.selected);
          return TextStyle(
            fontSize: 12,
            fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500,
            color: isSelected ? colorScheme.primary : colorScheme.onSurfaceVariant,
          );
        }),
      ),
      textTheme: TextTheme(
        headlineMedium: TextStyle(
          color: colorScheme.onSurface,
          fontWeight: FontWeight.w700,
          letterSpacing: -0.5,
        ),
        titleLarge: TextStyle(
          color: colorScheme.onSurface,
          fontWeight: FontWeight.w700,
          letterSpacing: -0.3,
        ),
        titleMedium: TextStyle(
          color: colorScheme.onSurface,
          fontWeight: FontWeight.w600,
        ),
        titleSmall: TextStyle(
          color: colorScheme.onSurfaceVariant,
          fontWeight: FontWeight.w600,
        ),
        bodyLarge: TextStyle(
          color: colorScheme.onSurface,
          fontSize: 15,
        ),
        bodyMedium: TextStyle(
          color: colorScheme.onSurface,
          fontSize: 14,
        ),
        bodySmall: TextStyle(
          color: colorScheme.onSurfaceVariant,
          fontSize: 12,
        ),
        labelLarge: TextStyle(
          color: colorScheme.onSurface,
          fontWeight: FontWeight.w600,
          fontSize: 14,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    AuthProvider? inheritedAuth = widget.authProvider;
    if (inheritedAuth == null) {
      try {
        inheritedAuth = Provider.of<AuthProvider>(context, listen: false);
      } catch (_) {}
    }

    SettingsProvider? inheritedSettings = widget.settingsProvider;
    if (inheritedSettings == null) {
      try {
        inheritedSettings =
            Provider.of<SettingsProvider>(context, listen: false);
      } catch (_) {}
    }

    VaultProvider? inheritedVault = widget.vaultProvider;
    if (inheritedVault == null) {
      try {
        inheritedVault = Provider.of<VaultProvider>(context, listen: false);
      } catch (_) {}
    }

    final bool hasSplash = widget.showSplash && widget.home == null;

    return MultiProvider(
      providers: [
        if (inheritedSettings != null)
          ChangeNotifierProvider<SettingsProvider>.value(
            value: inheritedSettings,
          )
        else
          ChangeNotifierProvider<SettingsProvider>(
            create: (_) => SettingsProvider()..load(),
          ),
        if (inheritedAuth != null)
          ChangeNotifierProvider<AuthProvider>.value(
            value: inheritedAuth,
          )
        else
          ChangeNotifierProvider<AuthProvider>(
            create: (_) => AuthProvider()..checkInitialState(),
          ),
        if (inheritedVault != null)
          ChangeNotifierProvider<VaultProvider>.value(
            value: inheritedVault,
          )
        else
          ChangeNotifierProxyProvider2<AuthProvider, SettingsProvider,
              VaultProvider>(
            create: (context) {
              final auth = context.read<AuthProvider>();
              final settings = context.read<SettingsProvider>();
              return VaultProvider(
                isUnlocked: auth.isUnlocked,
                masterKey: auth.masterKey,
                isDuressMode: auth.isDuressMode,
              )
                ..setAutofillEnabledSetting(settings.autofillEnabled)
                ..setPowerSavingMode(settings.powerSavingMode)
                ..setShowWebsiteIconsSetting(settings.showWebsiteIcons)
                ..configureDeviceRevocationHooks(
                  getLocalDeviceId: auth.getOrCreateLocalDeviceId,
                  onCheckDeviceRevocation: auth.checkCurrentDeviceRevocation,
                  onCurrentDeviceRevoked: auth.handleRemoteDeviceRevocation,
                );
            },
            update: (_, auth, settings, previous) {
              final vault = previous ?? VaultProvider();
              vault
                ..setAutofillEnabledSetting(settings.autofillEnabled)
                ..setPowerSavingMode(settings.powerSavingMode)
                ..setShowWebsiteIconsSetting(settings.showWebsiteIcons)
                ..configureDeviceRevocationHooks(
                  getLocalDeviceId: auth.getOrCreateLocalDeviceId,
                  onCheckDeviceRevocation: auth.checkCurrentDeviceRevocation,
                  onCurrentDeviceRevoked: auth.handleRemoteDeviceRevocation,
                );
              vault.syncAuthState(
                isUnlocked: auth.isUnlocked,
                masterKey: auth.masterKey,
                isDuressMode: auth.isDuressMode,
                deferNotify: true,
              );
              return vault;
            },
          ),
      ],
      child: Consumer<SettingsProvider>(
        builder: (context, settings, _) {
          return MaterialApp(
            navigatorKey: rootNavigatorKey,
            navigatorObservers: [_navigatorObserver],
            title: 'MultiPad',
            debugShowCheckedModeBanner: false,
            themeMode: settings.themeMode,
            theme: _buildTheme(Brightness.light),
            darkTheme: _buildTheme(
              Brightness.dark,
              amoled: settings.isAmoledBlack,
            ),
            locale: settings.locale,
            supportedLocales: const [Locale('tr'), Locale('en')],
            localizationsDelegates: const [
              AppLocalizations.delegate,
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
            ],
            builder: (context, child) {
              final media = MediaQuery.of(context);
              final isDesktop = NativeBridgeService.isDesktopPlatform;

              return MediaQuery(
                data: media.copyWith(
                  textScaler: TextScaler.linear(settings.fontScale),
                  disableAnimations:
                      settings.powerSavingMode ? true : media.disableAnimations,
                ),
                child: VaultLifecycleShell(
                  splashObserver: _navigatorObserver,
                  hasSplash: hasSplash,
                  child: isDesktop
                      ? Scaffold(
                          body: Column(
                            children: [
                              const DesktopTitleBar(),
                              Expanded(
                                child: child ?? const SizedBox.shrink(),
                              ),
                            ],
                          ),
                        )
                      : (child ?? const SizedBox.shrink()),
                ),
              );
            },
            home: widget.home ??
                (widget.showSplash
                    ? const SplashScreen(
                        nextScreen: _VaultRootGate(),
                      )
                    : const _VaultRootGate()),
          );
        },
      ),
    );
  }
}

@visibleForTesting
class VaultLifecycleShell extends StatefulWidget {
  final Widget child;
  final AppNavigatorObserver? splashObserver;
  final bool hasSplash;

  const VaultLifecycleShell({
    super.key,
    required this.child,
    this.splashObserver,
    this.hasSplash = false,
  });

  @visibleForTesting
  static Future<UpdateInfo?> Function()? debugStartupUpdateChecker;

  @override
  State<VaultLifecycleShell> createState() => VaultLifecycleShellState();
}

class VaultLifecycleShellState extends State<VaultLifecycleShell>
    with WidgetsBindingObserver {
  Timer? _inactivityTimer;
  Timer? _metricsDebounceTimer;
  int _lastTimeoutMinutes = -1;
  bool _wasUnlocked = false;
  bool _quickSearchDialogOpen = false;
  bool _awaitingSplashCompletion = false;
  bool _deferredQuickSearch = false;
  bool _hasTriggeredStartupUpdateCheck = false;
  bool _isCheckingStartupUpdate = false;
  bool _hasRestoredWindowGeometry = false;
  QuickSearchContext? _pendingQuickSearchContext;
  BrowserBridgeService? _browserBridge;
  VaultProvider? _attachedVault;

  BrowserBridgeService? get browserBridge => _browserBridge;

  void _initBrowserBridge() {
    if (_browserBridge != null) return;
    _browserBridge = BrowserBridgeService(
      isUnlocked: () {
        if (!mounted) return false;
        return context.read<AuthProvider>().isUnlocked;
      },
      getItems: () {
        if (!mounted) return [];
        return context.read<VaultProvider>().items;
      },
      onSaveItem: (item) async {
        if (!mounted) return;
        await context.read<VaultProvider>().saveItem(item);
      },
    );
    BrowserBridgeService.instance = _browserBridge;
    _browserBridge!.start().catchError((e) {
      debugPrint('BrowserBridgeService startup notice: $e');
    });
  }

  @override
  void initState() {
    super.initState();
    _awaitingSplashCompletion = widget.hasSplash;
    widget.splashObserver?.onRouteReplaced = _handleRouteReplaced;
    WidgetsBinding.instance.addObserver(this);
    NativeBridgeService.addWindowMaximizedListener(_onWindowMaximizedChanged);
    NativeBridgeService.addWindowVisibilityListener(_onWindowVisibilityChanged);
    NativeBridgeService.initialize(
      onQuickSearchRequested: () => _handleQuickSearchRequested(),
      onQuickSearchContextRequested: _handleQuickSearchContextRequested,
      onLockVaultRequested: _handleNativeLockRequested,
    );
    if ((Platform.isMacOS || Platform.isWindows) &&
        !Platform.environment.containsKey('FLUTTER_TEST')) {
      _initBrowserBridge();
    }
  }

  @override
  void didUpdateWidget(covariant VaultLifecycleShell oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.splashObserver != widget.splashObserver) {
      if (oldWidget.splashObserver?.onRouteReplaced == _handleRouteReplaced) {
        oldWidget.splashObserver?.onRouteReplaced = null;
      }
      widget.splashObserver?.onRouteReplaced = _handleRouteReplaced;
    }
    if (widget.hasSplash && !oldWidget.hasSplash) {
      _awaitingSplashCompletion = true;
    }
  }

  void _handleRouteReplaced(Route<dynamic>? oldRoute) {
    if (!mounted) return;
    if (_awaitingSplashCompletion) {
      _awaitingSplashCompletion = false;
      if (_deferredQuickSearch) {
        _deferredQuickSearch = false;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) {
            _handleQuickSearchRequested();
          }
        });
      }
      return;
    }
    if (_quickSearchDialogOpen && oldRoute is PopupRoute) {
      _quickSearchDialogOpen = false;
      _deferredQuickSearch = false;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _handleQuickSearchRequested();
        }
      });
    }
  }

  void _onWindowMaximizedChanged(bool isMaximized) {
    if (!mounted) return;
    context.read<SettingsProvider>().setDesktopWindowMaximized(isMaximized);
  }

  VaultProvider? _tryReadVault() {
    try {
      return context.read<VaultProvider>();
    } catch (_) {
      return null;
    }
  }

  void _onWindowVisibilityChanged(bool isVisible) {
    if (!mounted) return;
    final auth = context.read<AuthProvider>();
    final settings = context.read<SettingsProvider>();
    final vault = _tryReadVault();
    vault?.handleAppVisibilityChanged(isVisible);
    if (isVisible) {
      TotpTickerService.instance.resume();
      _resetInactivityTimer();
      if (auth.isUnlocked) {
        unawaited(auth.checkCurrentDeviceRevocation());
      }
    } else {
      TotpTickerService.instance.pause();
      if (settings.lockOnBackground &&
          auth.isUnlocked &&
          !auth.isAutoLockSuppressed) {
        auth.lockVault(reason: 'Pencere gizlendiği için kilitlendi.');
      }
    }
  }

  void _handleQuickSearchContextRequested(QuickSearchContext? ctx) {
    _pendingQuickSearchContext = ctx;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final auth = context.watch<AuthProvider>();
    final settings = context.watch<SettingsProvider>();
    _attachedVault = _tryReadVault();

    if (settings.isLoaded && !_hasRestoredWindowGeometry) {
      _hasRestoredWindowGeometry = true;
      if (NativeBridgeService.isDesktopPlatform &&
          !Platform.environment.containsKey('FLUTTER_TEST')) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) {
            restoreDesktopWindowStateIfNeeded(settings);
          }
        });
      }
    }

    if (_lastTimeoutMinutes != settings.autoLockMinutes ||
        _wasUnlocked != auth.isUnlocked) {
      final bool lockStateChanged = _wasUnlocked != auth.isUnlocked;
      if (_wasUnlocked && !auth.isUnlocked) {
        rootNavigatorKey.currentState?.popUntil((route) => route.isFirst);
      }
      final bool justUnlocked = !_wasUnlocked && auth.isUnlocked;
      _lastTimeoutMinutes = settings.autoLockMinutes;
      _wasUnlocked = auth.isUnlocked;
      _resetInactivityTimer();

      if (lockStateChanged) {
        NativeBridgeService.setVaultLockState(auth.isUnlocked);
      }

      if (justUnlocked) {
        final ctx = rootNavigatorKey.currentContext;
        if (ctx != null) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (ctx.mounted) {
              PendingCaptureCoordinator.checkAndShow(ctx);
            }
          });
        }

        final pendingQuick =
            _pendingQuickSearchContext ?? NativeBridgeService.lastQuickSearchContext;
        if (pendingQuick != null &&
            pendingQuick.quickFillPending &&
            !_quickSearchDialogOpen) {
          if (_awaitingSplashCompletion) {
            _deferredQuickSearch = true;
          } else {
            _pendingQuickSearchContext = null;
            NativeBridgeService.consumeLastQuickSearchContext();
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted) {
                _dispatchQuickFillAfterUnlock(pendingQuick);
              }
            });
          }
        }
      }
    }

    if (settings.isLoaded &&
        auth.isUnlocked &&
        !_hasTriggeredStartupUpdateCheck) {
      _hasTriggeredStartupUpdateCheck = true;
      final isFlutterTest = Platform.environment.containsKey('FLUTTER_TEST');
      if ((!isFlutterTest ||
              VaultLifecycleShell.debugStartupUpdateChecker != null) &&
          settings.shouldCheckUpdateOnLaunch) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) {
            unawaited(runStartupUpdateCheckIfDue(settings));
          }
        });
      }
    }
  }

  @visibleForTesting
  Future<void> restoreDesktopWindowStateIfNeeded(
    SettingsProvider settings,
  ) async {
    if (!NativeBridgeService.isDesktopPlatform) return;
    if (!settings.desktopWindowMaximized) return;
    final alreadyMax = await NativeBridgeService.isWindowMaximized();
    if (!alreadyMax) {
      await NativeBridgeService.windowMaximize();
    }
  }

  @visibleForTesting
  Future<void> runStartupUpdateCheckIfDue(SettingsProvider settings) async {
    if (_isCheckingStartupUpdate) return;
    if (!settings.shouldCheckUpdateOnLaunch) {
      return;
    }
    _isCheckingStartupUpdate = true;
    try {
      final checker = VaultLifecycleShell.debugStartupUpdateChecker;
      final info = checker != null
          ? await checker()
          : await UpdateService.checkForUpdate();
      if (info == null) return;
      await settings.recordUpdateCheck();
      if (!mounted || !info.hasUpdate) return;
      final navCtx = rootNavigatorKey.currentContext;
      if (navCtx != null && navCtx.mounted) {
        await UpdateDialog.show(navCtx, info);
      }
    } catch (e) {
      debugPrint('Startup update check notice: $e');
    } finally {
      _isCheckingStartupUpdate = false;
    }
  }

  Future<void> _dispatchQuickFillAfterUnlock(
    QuickSearchContext pendingCtx,
  ) async {
    if (!mounted) return;
    final auth = context.read<AuthProvider>();
    final vault = context.read<VaultProvider>();
    if (!auth.isUnlocked) return;

    if (vault.isLoading) {
      final completer = Completer<void>();
      late VoidCallback listener;
      listener = () {
        if (!vault.isLoading && !completer.isCompleted) {
          vault.removeListener(listener);
          completer.complete();
        }
      };
      vault.addListener(listener);
      try {
        await completer.future.timeout(const Duration(seconds: 5));
      } catch (_) {
        vault.removeListener(listener);
      }
    }

    if (!mounted || !auth.isUnlocked) return;
    final strongMatches =
        QuickSearchDialog.findStrongContextMatches(vault.items, pendingCtx);
    if (strongMatches.length == 1) {
      await _performDirectQuickFill(strongMatches.first, pendingCtx);
      return;
    }

    if (_quickSearchDialogOpen) return;
    final navCtx = rootNavigatorKey.currentContext;
    if (navCtx == null || !navCtx.mounted) return;
    _quickSearchDialogOpen = true;
    try {
      await showDialog<void>(
        context: navCtx,
        builder: (_) => QuickSearchDialog(
          quickSearchContext: pendingCtx,
          autoFillSingleMatch: false,
        ),
      );
    } finally {
      _quickSearchDialogOpen = false;
    }
  }

  Future<void> _performDirectQuickFill(
    VaultItem item,
    QuickSearchContext ctx,
  ) async {
    final otp = item.totpSecret.trim().isNotEmpty
        ? (TotpService.generateCode(item.totpSecret) ?? '')
        : '';
    await NativeBridgeService.returnToPreviousApp(
      quickFillPayload: {
        if (item.username.isNotEmpty) 'username': item.username,
        if (item.password.isNotEmpty) 'password': item.password,
        if (item.totpSecret.trim().isNotEmpty)
          'totpSecret': item.totpSecret.trim(),
        if (otp.isNotEmpty) 'otpCode': otp,
        if (ctx.packageName != null && ctx.packageName!.isNotEmpty)
          'targetPackage': ctx.packageName!,
        if (ctx.domain != null && ctx.domain!.isNotEmpty)
          'targetDomain': ctx.domain!,
      },
    );
  }

  @override
  void dispose() {
    if (widget.splashObserver?.onRouteReplaced == _handleRouteReplaced) {
      widget.splashObserver?.onRouteReplaced = null;
    }
    _inactivityTimer?.cancel();
    _metricsDebounceTimer?.cancel();
    _attachedVault?.cancelPendingRealtimeSuspendTimer();
    _attachedVault = null;
    NativeBridgeService.removeWindowMaximizedListener(_onWindowMaximizedChanged);
    NativeBridgeService.removeWindowVisibilityListener(_onWindowVisibilityChanged);
    WidgetsBinding.instance.removeObserver(this);
    _browserBridge?.stop();
    super.dispose();
  }

  @override
  void didChangeMetrics() {
    super.didChangeMetrics();
    if (!mounted) return;
    if (!NativeBridgeService.isDesktopPlatform ||
        Platform.environment.containsKey('FLUTTER_TEST')) {
      return;
    }
    _metricsDebounceTimer?.cancel();
    _metricsDebounceTimer = Timer(const Duration(milliseconds: 400), () {
      if (!mounted) return;
      final settings = context.read<SettingsProvider>();
      if (!settings.isLoaded || settings.desktopWindowMaximized) return;
      final view = WidgetsBinding.instance.platformDispatcher.views.firstOrNull;
      if (view == null || view.devicePixelRatio <= 0) return;
      final logicalSize = view.physicalSize / view.devicePixelRatio;
      if (logicalSize.width >= 320 && logicalSize.height >= 480) {
        unawaited(
          settings.setDesktopWindowSize(
            logicalSize.width,
            logicalSize.height,
          ),
        );
      }
    });
  }

  void _handleNativeLockRequested() {
    if (!mounted) return;
    context.read<AuthProvider>().lockVault(
          reason: 'Sistem tepsisi / menü çubuğundan kilitlendi.',
        );
  }

  Future<void> _handleQuickSearchRequested({
    bool allowPostFrameRetry = true,
  }) async {
    if (!mounted || _quickSearchDialogOpen) return;
    if (_awaitingSplashCompletion) {
      _deferredQuickSearch = true;
      return;
    }
    final ctx = rootNavigatorKey.currentContext;
    if (ctx == null || !ctx.mounted) {
      if (allowPostFrameRetry && mounted && !Platform.environment.containsKey('FLUTTER_TEST')) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) {
            _handleQuickSearchRequested(allowPostFrameRetry: false);
          }
        });
      }
      return;
    }

    final auth = context.read<AuthProvider>();
    final vault = context.read<VaultProvider>();
    final quickCtx =
        _pendingQuickSearchContext ?? NativeBridgeService.lastQuickSearchContext;

    if (auth.isUnlocked &&
        quickCtx != null &&
        quickCtx.quickFillPending &&
        !vault.isLoading) {
      final strongMatches =
          QuickSearchDialog.findStrongContextMatches(vault.items, quickCtx);
      if (strongMatches.length == 1) {
        _pendingQuickSearchContext = null;
        NativeBridgeService.consumeLastQuickSearchContext();
        await _performDirectQuickFill(strongMatches.first, quickCtx);
        return;
      }
    }

    _quickSearchDialogOpen = true;
    try {
      await showDialog<void>(
        context: ctx,
        builder: (_) => QuickSearchDialog(
          quickSearchContext: quickCtx,
          autoFillSingleMatch:
              (quickCtx?.quickFillPending ?? false) && !auth.isUnlocked,
        ),
      );
    } finally {
      _quickSearchDialogOpen = false;
      if (mounted && context.read<AuthProvider>().isUnlocked) {
        _pendingQuickSearchContext = null;
        NativeBridgeService.consumeLastQuickSearchContext();
      }
    }
  }

  void _resetInactivityTimer() {
    _inactivityTimer?.cancel();
    if (!mounted) return;
    final auth = context.read<AuthProvider>();
    final minutes = context.read<SettingsProvider>().autoLockMinutes;
    if (!auth.isUnlocked || minutes <= 0) return;

    _inactivityTimer = Timer(Duration(minutes: minutes), () {
      if (!mounted) return;
      final curAuth = context.read<AuthProvider>();
      if (curAuth.isUnlocked && !curAuth.isAutoLockSuppressed) {
        curAuth.lockVault(
          reason: '$minutes dakikalık işlem yapılmama süresi doldu.',
        );
      } else if (curAuth.isUnlocked) {
        _resetInactivityTimer();
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!mounted) return;
    final auth = context.read<AuthProvider>();
    final settings = context.read<SettingsProvider>();

    if (state == AppLifecycleState.resumed) {
      TotpTickerService.instance.resume();
      _tryReadVault()?.handleAppVisibilityChanged(true);
      auth.notifyAppResumed();
      _resetInactivityTimer();
      if (auth.isUnlocked) {
        unawaited(auth.checkCurrentDeviceRevocation());
      }
      final ctx = rootNavigatorKey.currentContext;
      if (ctx != null) {
        PendingCaptureCoordinator.checkAndShow(ctx);
      }
    } else if (state == AppLifecycleState.paused ||
               state == AppLifecycleState.hidden) {
      TotpTickerService.instance.pause();
      _tryReadVault()?.handleAppVisibilityChanged(false);
    }

    // Only lock on true backgrounding (paused / hidden), NOT inactive (OS prompts/sheets).
    if ((state == AppLifecycleState.paused ||
            state == AppLifecycleState.hidden) &&
        settings.lockOnBackground &&
        auth.isUnlocked &&
        !auth.isAutoLockSuppressed) {
      auth.lockVault(reason: 'Uygulama arka plana alındığı için kilitlendi.');
    }
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (_) => _resetInactivityTimer(),
      onPointerMove: (_) => _resetInactivityTimer(),
      child: Focus(
        onKeyEvent: (_, __) {
          _resetInactivityTimer();
          return KeyEventResult.ignored;
        },
        child: widget.child,
      ),
    );
  }
}
