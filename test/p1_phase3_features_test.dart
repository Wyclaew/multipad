import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:multipad/l10n/app_localizations.dart';
import 'package:multipad/main.dart' show VaultLifecycleShell, VaultLifecycleShellState, rootNavigatorKey;
import 'package:multipad/models/connected_device.dart';
import 'package:multipad/models/vault_item.dart';
import 'package:multipad/providers/auth_provider.dart';
import 'package:multipad/providers/settings_provider.dart';
import 'package:multipad/providers/vault_provider.dart';
import 'package:multipad/screens/audit_screen.dart';
import 'package:multipad/screens/authenticator_screen.dart';
import 'package:multipad/screens/connected_devices_screen.dart';
import 'package:multipad/screens/credential_editor_screen.dart';
import 'package:multipad/screens/home_screen.dart';
import 'package:multipad/services/brand_icon_service.dart';
import 'package:multipad/services/database_service.dart';
import 'package:multipad/services/native_bridge_service.dart';
import 'package:multipad/services/offline_storage_service.dart';
import 'package:multipad/services/supabase_service.dart';
import 'package:multipad/services/totp_migration_service.dart';
import 'package:multipad/services/totp_service.dart';
import 'package:multipad/services/totp_ticker_service.dart';
import 'package:multipad/services/update_service.dart';
import 'package:multipad/widgets/quick_search_dialog.dart';
import 'package:multipad/widgets/update_dialog.dart';
import 'package:multipad/widgets/vault_item_card.dart';
import 'package:multipad/widgets/vault_item_icon.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Minimal valid 1x1 PNG (padded to >= 64 bytes with valid PNG chunks).
Uint8List _sampleValidPngBytes() {
  // Valid 1x1 RGBA PNG (67 bytes)
  return Uint8List.fromList(const [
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
}

class _FakeSupabaseService extends SupabaseService {
  List<Map<String, dynamic>> remoteAttachmentMetadata = [];
  final Map<String, Map<String, dynamic>> fullAttachmentsById = {};
  final List<String> fetchedAttachmentIds = [];

  List<Map<String, dynamic>>? connectedDeviceRows = [];
  bool currentDeviceRevoked = false;
  final List<String> revokedDeviceIds = [];
  bool signedOutOthersCalled = false;
  final List<String> markedOtherRevokedWithCurrentId = [];
  int registerCalls = 0;

  @override
  Future<List<Map<String, dynamic>>> fetchVaultAttachments() async {
    return List<Map<String, dynamic>>.from(remoteAttachmentMetadata);
  }

  @override
  Future<Map<String, dynamic>?> fetchVaultAttachmentById(
    String attachmentId,
  ) async {
    fetchedAttachmentIds.add(attachmentId);
    return fullAttachmentsById[attachmentId];
  }

  @override
  Future<void> upsertVaultAttachment(Map<String, dynamic> attachmentMap) async {
    final id = attachmentMap['id'] as String;
    fullAttachmentsById[id] = Map<String, dynamic>.from(attachmentMap);
  }

  @override
  Future<void> deleteVaultAttachment(String attachmentId) async {
    fullAttachmentsById.remove(attachmentId);
  }

  @override
  Future<bool> registerCurrentDevice({
    required String deviceId,
    required String deviceName,
    required String platform,
    required String appVersion,
  }) async {
    registerCalls++;
    return true;
  }

  @override
  Future<List<Map<String, dynamic>>?> fetchConnectedDevices() async {
    return connectedDeviceRows;
  }

  @override
  Future<bool> revokeDeviceSession(String targetDeviceId) async {
    revokedDeviceIds.add(targetDeviceId);
    connectedDeviceRows?.removeWhere((r) => r['device_id'] == targetDeviceId);
    return true;
  }

  @override
  Future<void> markOtherDevicesRevoked(String currentDeviceId) async {
    markedOtherRevokedWithCurrentId.add(currentDeviceId);
    connectedDeviceRows?.removeWhere((r) => r['device_id'] != currentDeviceId);
  }

  @override
  Future<void> signOutOtherDevices() async {
    signedOutOthersCalled = true;
  }

  @override
  Future<void> signOut({SignOutScope scope = SignOutScope.local}) async {}

  @override
  Future<bool> isDeviceRevoked(String deviceId) async => currentDeviceRevoked;
}

Widget _localizedApp(
  Widget child, {
  Locale locale = const Locale('tr'),
  AuthProvider? auth,
  VaultProvider? vault,
  SettingsProvider? settings,
}) {
  final providers = <ChangeNotifierProvider>[
    if (auth != null) ChangeNotifierProvider<AuthProvider>.value(value: auth),
    if (vault != null) ChangeNotifierProvider<VaultProvider>.value(value: vault),
    if (settings != null)
      ChangeNotifierProvider<SettingsProvider>.value(value: settings),
  ];

  final app = MaterialApp(
    locale: locale,
    supportedLocales: const [Locale('tr'), Locale('en')],
    localizationsDelegates: const [
      AppLocalizations.delegate,
      GlobalMaterialLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
      GlobalCupertinoLocalizations.delegate,
    ],
    home: child,
  );

  if (providers.isEmpty) return app;
  return MultiProvider(providers: providers, child: app);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const nativeChannel = MethodChannel('com.multipad.multipad/native');

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(nativeChannel, (call) async {
      if (call.method == 'getPendingAutofillCredentials') return <dynamic>[];
      return true;
    });
    NativeBridgeService.resetForTesting();
    TotpTickerService.instance.resetForTesting();
    BrandIconService.instance.resetForTesting();
    VaultLifecycleShell.debugStartupUpdateChecker = null;
    await DatabaseService.closeForTesting();
    DatabaseService.configureForTesting(dbPath: inMemoryDatabasePath);
    OfflineStorageService.resetLockForTesting();
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(nativeChannel, null);
    VaultLifecycleShell.debugStartupUpdateChecker = null;
    TotpTickerService.instance.resetForTesting();
    BrandIconService.instance.resetForTesting();
    NativeBridgeService.resetForTesting();
    await DatabaseService.closeForTesting();
  });

  group('P1-1: Battery/Performance Optimization & Power Saving Mode', () {
    test('SettingsProvider persists powerSavingMode, showWebsiteIcons, sidebarWidth & sidebarCollapsed', () async {
      final settings = SettingsProvider();
      await settings.load();

      expect(settings.powerSavingMode, isFalse);
      expect(settings.showWebsiteIcons, isFalse);
      expect(settings.sidebarWidth, SettingsProvider.defaultSidebarWidth);
      expect(settings.sidebarCollapsed, isFalse);

      await settings.setPowerSavingMode(true);
      await settings.setShowWebsiteIcons(true);
      await settings.setSidebarWidth(420); // clamps to 360
      expect(settings.sidebarWidth, SettingsProvider.maxSidebarWidth);
      await settings.setSidebarWidth(100); // clamps to 180
      expect(settings.sidebarWidth, SettingsProvider.minSidebarWidth);
      await settings.setSidebarWidth(300);
      await settings.setSidebarCollapsed(true);

      final reloaded = SettingsProvider();
      await reloaded.load();
      expect(reloaded.powerSavingMode, isTrue);
      expect(reloaded.showWebsiteIcons, isTrue);
      expect(reloaded.sidebarWidth, 300.0);
      expect(reloaded.sidebarCollapsed, isTrue);
    });

    test('VaultProvider suspends Realtime immediately in Power Saving Mode and after grace period otherwise', () async {
      final vault = VaultProvider();
      vault.setPowerSavingMode(true);

      expect(vault.isRealtimeSuspended, isFalse);
      vault.handleAppVisibilityChanged(false);
      expect(vault.isRealtimeSuspended, isTrue);

      vault.handleAppVisibilityChanged(true);
      expect(vault.isRealtimeSuspended, isFalse);

      // Normal mode: respects grace period and cancels if visible before grace expires
      vault.setPowerSavingMode(false);
      vault.handleAppVisibilityChanged(
        false,
        gracePeriodOverride: const Duration(milliseconds: 120),
      );
      expect(vault.isRealtimeSuspended, isFalse);
      vault.handleAppVisibilityChanged(true);
      await Future.delayed(const Duration(milliseconds: 160));
      expect(vault.isRealtimeSuspended, isFalse);

      // Normal mode: suspends once grace period elapses
      vault.handleAppVisibilityChanged(
        false,
        gracePeriodOverride: const Duration(milliseconds: 50),
      );
      expect(vault.isRealtimeSuspended, isFalse);
      await Future.delayed(const Duration(milliseconds: 90));
      expect(vault.isRealtimeSuspended, isTrue);

      vault.dispose();
    });

    test('OfflineStorageService loadLocalItemById and applySyncBatch operate accurately', () async {
      await OfflineStorageService.applySyncBatch(
        upserts: [
          (
            itemMap: {
              'id': 'item-1',
              'item_type': 'credential',
              'encrypted_payload': 'cipher-1',
              'iv': 'iv-1',
              'mac': 'mac-1',
              'is_deleted': false,
              'client_updated_at': '2026-12-01T10:00:00.000Z',
            },
            dirty: true,
            baseHash: 'hash-1',
          ),
          (
            itemMap: {
              'id': 'item-2',
              'item_type': 'note',
              'encrypted_payload': 'cipher-2',
              'iv': 'iv-2',
              'mac': 'mac-2',
              'is_deleted': false,
              'client_updated_at': '2026-12-01T11:00:00.000Z',
            },
            dirty: false,
            baseHash: 'hash-2',
          ),
        ],
      );

      final single = await OfflineStorageService.loadLocalItemById('item-1');
      expect(single, isNotNull);
      expect(single!['encrypted_payload'], 'cipher-1');
      expect(single['dirty'], isTrue);
      expect(await OfflineStorageService.loadLocalItemById('missing'), isNull);
      expect(await OfflineStorageService.loadLocalItemById(''), isNull);

      await OfflineStorageService.applySyncBatch(
        markSynced: [(id: 'item-1', baseHash: 'hash-1-synced')],
        removeIds: ['item-2'],
      );

      final updated = await OfflineStorageService.loadLocalItemById('item-1');
      expect(updated!['dirty'], isFalse);
      expect(updated['base_hash'], 'hash-1-synced');
      expect(await OfflineStorageService.loadLocalItemById('item-2'), isNull);
    });

    test('Attachment sync projects metadata only and fetches full ciphertext solely when missing or changed', () async {
      expect(
        SupabaseService.attachmentMetadataColumns.contains('ciphertext'),
        isFalse,
      );
      expect(
        SupabaseService.attachmentMetadataColumns.contains('sha256'),
        isTrue,
      );

      final fakeSupa = _FakeSupabaseService();
      final vault = VaultProvider(supabaseService: fakeSupa);

      // Seed one unchanged local attachment with full ciphertext
      await OfflineStorageService.upsertAttachment(
        {
          'id': 'att-unchanged',
          'item_id': 'item-1',
          'file_name': 'doc.pdf',
          'mime_type': 'application/pdf',
          'size_bytes': 1024,
          'sha256': 'sha-same',
          'ciphertext': 'BASE64_EXISTING_CIPHER',
          'iv': 'iv1',
          'mac': 'mac1',
          'is_deleted': false,
          'dirty': false,
          'created_at': '2026-12-01T10:00:00.000Z',
          'updated_at': '2026-12-01T10:00:00.000Z',
        },
        dirty: false,
      );

      // Remote metadata has: 1 unchanged, 1 missing locally
      fakeSupa.remoteAttachmentMetadata = [
        {
          'id': 'att-unchanged',
          'item_id': 'item-1',
          'file_name': 'doc.pdf',
          'mime_type': 'application/pdf',
          'size_bytes': 1024,
          'sha256': 'sha-same',
          'is_deleted': false,
          'created_at': '2026-12-01T10:00:00.000Z',
          'updated_at': '2026-12-01T10:00:00.000Z',
        },
        {
          'id': 'att-missing',
          'item_id': 'item-1',
          'file_name': 'new.png',
          'mime_type': 'image/png',
          'size_bytes': 2048,
          'sha256': 'sha-new',
          'is_deleted': false,
          'created_at': '2026-12-02T10:00:00.000Z',
          'updated_at': '2026-12-02T10:00:00.000Z',
        },
      ];
      fakeSupa.fullAttachmentsById['att-missing'] = {
        ...fakeSupa.remoteAttachmentMetadata[1],
        'ciphertext': 'BASE64_FETCHED_CIPHER',
        'iv': 'iv2',
        'mac': 'mac2',
      };

      await vault.syncAttachmentsWithCloudForTesting();

      // Only the missing attachment triggered fetchVaultAttachmentById!
      expect(fakeSupa.fetchedAttachmentIds, equals(['att-missing']));

      final savedMissing =
          await OfflineStorageService.loadAttachmentById('att-missing');
      expect(savedMissing, isNotNull);
      expect(savedMissing!['ciphertext'], 'BASE64_FETCHED_CIPHER');

      // Re-running sync with identical metadata fetches ZERO blobs
      fakeSupa.fetchedAttachmentIds.clear();
      await vault.syncAttachmentsWithCloudForTesting();
      expect(fakeSupa.fetchedAttachmentIds, isEmpty);

      vault.dispose();
    });

    testWidgets('AuditScreen uses memoized VaultProvider.getAuditReport without redundant recomputation', (tester) async {
      final auth = AuthProvider();
      final vault = VaultProvider();
      vault.setItemsForTesting([
        VaultItem(
          id: 'c1',
          type: VaultItemType.credential,
          title: 'GitHub',
          username: 'alice',
          password: '123',
        ),
      ]);

      final reportBefore =
          vault.getAuditReport(expiryDays: auth.globalPasswordExpiryDays);
      await tester.pumpWidget(
        _localizedApp(const AuditScreen(), auth: auth, vault: vault),
      );
      await tester.pump();
      final reportAfter =
          vault.getAuditReport(expiryDays: auth.globalPasswordExpiryDays);

      expect(identical(reportBefore, reportAfter), isTrue);
      expect(find.text('${reportBefore.overallScore}'), findsOneWidget);

      await tester.pumpWidget(const SizedBox());
      auth.dispose();
      vault.dispose();
    });

    testWidgets('TotpTickerService only subscribes when TOTP entries are visible in CredentialEditor, QuickSearch & Authenticator', (tester) async {
      final auth = AuthProvider();
      final vault = VaultProvider();
      final settings = SettingsProvider();

      // 1. CredentialEditorScreen without TOTP -> 0 subscribers
      await tester.pumpWidget(
        _localizedApp(
          const CredentialEditorScreen(),
          auth: auth,
          vault: vault,
          settings: settings,
        ),
      );
      await tester.pump();
      expect(TotpTickerService.instance.activeSubscribers, 0);

      // 2. CredentialEditorScreen WITH TOTP -> 1 subscriber, cleaned up on dispose
      await tester.pumpWidget(
        _localizedApp(
          CredentialEditorScreen(
            key: const ValueKey('cred-with-totp'),
            initialItem: VaultItem(
              id: 'c-totp',
              type: VaultItemType.credential,
              title: 'GitHub',
              totpSecret: 'JBSWY3DPEHPK3PXP',
            ),
          ),
          auth: auth,
          vault: vault,
          settings: settings,
        ),
      );
      await tester.pump();
      expect(TotpTickerService.instance.activeSubscribers, 1);

      await tester.pumpWidget(const SizedBox());
      expect(TotpTickerService.instance.activeSubscribers, 0);

      // 3. AuthenticatorScreen empty -> 0 subscribers
      vault.setItemsForTesting([]);
      await tester.pumpWidget(
        _localizedApp(
          const AuthenticatorScreen(),
          auth: auth,
          vault: vault,
          settings: settings,
        ),
      );
      await tester.pump();
      expect(TotpTickerService.instance.activeSubscribers, 0);

      // Add a TOTP item -> subscribes
      vault.setItemsForTesting([
        VaultItem(
          id: 't1',
          type: VaultItemType.credential,
          title: 'Discord',
          totpSecret: 'JBSWY3DPEHPK3PXP',
        ),
      ]);
      await tester.pump();
      expect(TotpTickerService.instance.activeSubscribers, 1);

      await tester.pumpWidget(const SizedBox());
      expect(TotpTickerService.instance.activeSubscribers, 0);

      // 4. QuickSearchDialog when locked -> 0 subscribers
      await tester.pumpWidget(
        _localizedApp(
          const QuickSearchDialog(),
          auth: auth,
          vault: vault,
          settings: settings,
        ),
      );
      await tester.pump();
      expect(TotpTickerService.instance.activeSubscribers, 0);

      await tester.pumpWidget(const SizedBox());
      auth.dispose();
      vault.dispose();
      settings.dispose();
    });
  });

  group('P1-2: Collapsible & Resizable Vault Categories Sidebar', () {
    testWidgets('Desktop HomeScreen collapses to 64px rail, resizes within 180..360px, and persists settings', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final auth = AuthProvider();
      final vault = VaultProvider()..setItemsForTesting([]);
      final settings = SettingsProvider();
      await settings.load();

      await tester.pumpWidget(
        _localizedApp(
          const HomeScreen(),
          auth: auth,
          vault: vault,
          settings: settings,
        ),
      );
      await tester.pump();

      final sidebarFinder = find.byKey(const Key('vault_sidebar_container'));
      expect(sidebarFinder, findsOneWidget);
      expect(tester.getSize(sidebarFinder).width, 256.0);

      // Drag resize handle right by +180px -> clamps to 360px
      final handleFinder = find.byKey(const Key('sidebar_resize_handle'));
      expect(handleFinder, findsOneWidget);
      await tester.drag(handleFinder, const Offset(180, 0));
      await tester.pumpAndSettle();
      expect(tester.getSize(sidebarFinder).width, 360.0);
      expect(settings.sidebarWidth, 360.0);

      // Drag resize handle left by -300px -> clamps to 180px
      await tester.drag(handleFinder, const Offset(-300, 0));
      await tester.pumpAndSettle();
      expect(tester.getSize(sidebarFinder).width, 180.0);
      expect(settings.sidebarWidth, 180.0);

      // Collapse sidebar to 64px icon rail
      await tester.tap(find.byKey(const Key('sidebar_collapse_toggle')));
      await tester.pumpAndSettle();
      expect(settings.sidebarCollapsed, isTrue);
      expect(tester.getSize(sidebarFinder).width, 64.0);
      expect(find.byKey(const Key('sidebar_resize_handle')), findsNothing);

      // Expand back -> restores persisted width (180px)
      await tester.tap(find.byKey(const Key('sidebar_collapse_toggle')));
      await tester.pumpAndSettle();
      expect(settings.sidebarCollapsed, isFalse);
      expect(tester.getSize(sidebarFinder).width, 180.0);

      expect(tester.takeException(), isNull);

      await tester.pumpWidget(const SizedBox());
      auth.dispose();
      vault.dispose();
      settings.dispose();
    });

    testWidgets('Desktop 3-pane layout at 1000px with 360px sidebar and Mobile 360px layout have zero overflow', (tester) async {
      final auth = AuthProvider();
      final vault = VaultProvider()
        ..setItemsForTesting([
          VaultItem(
            id: 'c1',
            type: VaultItemType.credential,
            title: 'Instagram',
            website: 'https://www.instagram.com',
            username: 'alice',
            password: 'StrongPassword#2026',
          ),
        ]);
      final settings = SettingsProvider();
      await settings.load();
      await settings.setSidebarWidth(360);

      await tester.binding.setSurfaceSize(const Size(1000, 700));
      await tester.pumpWidget(
        _localizedApp(
          const HomeScreen(),
          auth: auth,
          vault: vault,
          settings: settings,
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);

      // Mobile responsive Drawer + NavigationBar
      await tester.binding.setSurfaceSize(const Size(360, 640));
      await tester.pump();
      expect(find.byType(NavigationBar), findsOneWidget);
      expect(find.byKey(const Key('vault_sidebar_container')), findsNothing);
      expect(tester.takeException(), isNull);

      await tester.binding.setSurfaceSize(null);
      await tester.pumpWidget(const SizedBox());
      auth.dispose();
      vault.dispose();
      settings.dispose();
    });
  });

  group('P1-3: Bitwarden-Style Custom Site/Brand Icons', () {
    test('extractCanonicalDomain handles subdomains, multi-part TLDs, aliases, and rejects private hosts', () {
      expect(
        BrandIconService.extractCanonicalDomain('https://www.instagram.com/login'),
        'instagram.com',
      );
      expect(
        BrandIconService.extractCanonicalDomain('accounts.google.com'),
        'google.com',
      );
      expect(
        BrandIconService.extractCanonicalDomain('login.microsoftonline.com'),
        'microsoft.com',
      );
      expect(
        BrandIconService.extractCanonicalDomain('sub.garantibbva.com.tr'),
        'garantibbva.com.tr',
      );
      expect(BrandIconService.extractCanonicalDomain('localhost'), isNull);
      expect(BrandIconService.extractCanonicalDomain('192.168.1.1'), isNull);
      expect(BrandIconService.extractCanonicalDomain('nas.local'), isNull);
      expect(BrandIconService.extractCanonicalDomain('intranet.internal'), isNull);
      expect(BrandIconService.extractCanonicalDomain('not a domain'), isNull);
    });

    test('extractCanonicalDomainForItem resolves from website, TOTP issuer, or title brand', () {
      final fromWebsite = VaultItem(
        id: '1',
        type: VaultItemType.credential,
        title: 'My Account',
        website: 'https://www.instagram.com',
      );
      expect(
        BrandIconService.extractCanonicalDomainForItem(fromWebsite),
        'instagram.com',
      );

      final fromTitle = VaultItem(
        id: '2',
        type: VaultItemType.credential,
        title: 'Instagram Kişisel',
      );
      expect(
        BrandIconService.extractCanonicalDomainForItem(fromTitle),
        'instagram.com',
      );

      final fromTotp = VaultItem(
        id: '3',
        type: VaultItemType.credential,
        title: 'Work 2FA',
        totpSecret: 'otpauth://totp/GitHub:alice@corp.io?secret=JBSWY3DPEHPK3PXP&issuer=GitHub',
      );
      expect(
        BrandIconService.extractCanonicalDomainForItem(fromTotp),
        'github.com',
      );
    });

    test('BrandIconService caches with privacy-hashed filenames, respects TTL, fallback endpoint, and allowNetwork=false', () async {
      final tmpDir = Directory.systemTemp.createTempSync('multipad_icon_test_');
      addTearDown(() {
        if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
      });

      final pngBytes = _sampleValidPngBytes();
      final requestedUrls = <String>[];

      BrandIconService.instance.debugCacheDirOverride = tmpDir;
      BrandIconService.instance.debugHttpClient = MockClient((req) async {
        requestedUrls.add(req.url.toString());
        if (req.url.host == 'icons.bitwarden.net') {
          return http.Response('Not found', 404);
        }
        return http.Response.bytes(pngBytes, 200);
      });

      // Fallback from Bitwarden 404 -> Google s2 favicons 200
      final fetched = await BrandIconService.instance.getIconBytes('instagram.com');
      expect(fetched, isNotNull);
      expect(fetched!.length, pngBytes.length);
      expect(requestedUrls.length, 2);
      expect(requestedUrls[0], contains('icons.bitwarden.net'));
      expect(requestedUrls[1], contains('google.com/s2/favicons'));

      // Privacy check: filename uses device-keyed HMAC-SHA256 (<64hex>.png), never unsalted sha256 or plaintext domain
      final cachedFiles = tmpDir.listSync().whereType<File>().toList();
      expect(cachedFiles.length, 1);
      final fileName = cachedFiles.single.uri.pathSegments.last;
      expect(fileName, matches(RegExp(r'^[a-f0-9]{64}\.png$')));
      expect(fileName, isNot(BrandIconService.hashedCacheFileName('instagram.com')));
      expect(fileName.contains('instagram'), isFalse);

      // Clear memory cache -> allowNetwork=false still hits disk cache without HTTP calls
      BrandIconService.instance.clearMemoryCache();
      requestedUrls.clear();
      final diskHit = await BrandIconService.instance.getIconBytes(
        'instagram.com',
        allowNetwork: false,
      );
      expect(diskHit, isNotNull);
      expect(requestedUrls, isEmpty);

      // 31 days later -> expired TTL evicted when allowNetwork=false
      BrandIconService.instance.clearMemoryCache();
      BrandIconService.instance.debugClock =
          () => DateTime.now().toUtc().add(const Duration(days: 31));
      final expired = await BrandIconService.instance.getIconBytes(
        'instagram.com',
        allowNetwork: false,
      );
      expect(expired, isNull);
    });

    testWidgets('VaultItemIcon renders cached image when showWebsiteIcons=true and falls back when false', (tester) async {
      final tmpDir = Directory.systemTemp.createTempSync('multipad_icon_widget_');
      addTearDown(() {
        if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
      });
      final pngBytes = _sampleValidPngBytes();
      File(
        '${tmpDir.path}/${BrandIconService.hashedCacheFileName("instagram.com")}',
      ).writeAsBytesSync(pngBytes);
      BrandIconService.instance.debugCacheDirOverride = tmpDir;

      final settings = SettingsProvider();
      await settings.load();
      expect(settings.showWebsiteIcons, isFalse);
      await settings.setShowWebsiteIcons(true);

      final item = VaultItem(
        id: 'ig-1',
        type: VaultItemType.credential,
        title: 'Instagram',
        website: 'https://www.instagram.com',
      );

      await tester.pumpWidget(
        _localizedApp(
          Scaffold(body: VaultItemCard(item: item, onTap: () {})),
          settings: settings,
        ),
      );
      for (int i = 0; i < 6 && find.byType(Image).evaluate().isEmpty; i++) {
        await tester.runAsync(
          () => Future.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }
      expect(find.byType(VaultItemIcon), findsOneWidget);
      expect(find.byType(Image), findsOneWidget);

      // Disable website icons -> falls back to category icon (no Image widget)
      await settings.setShowWebsiteIcons(false);
      await tester.pump();
      expect(find.byType(Image), findsNothing);

      await tester.pumpWidget(const SizedBox());
      settings.dispose();
    });
  });

  group('P1-4: Connected Devices Management (Per-Device & Sign-Out-All)', () {
    test('supabase/schema.sql defines hardened user_devices table and SECURITY DEFINER RPCs', () {
      final sql = File('supabase/schema.sql').readAsStringSync();
      expect(sql, contains('create table if not exists public.user_devices'));
      expect(sql, contains('create or replace function public.register_user_device'));
      expect(sql, contains('create or replace function public.revoke_user_session(target_device_id text)'));
      expect(sql, contains('security definer'));
      expect(sql, contains('set search_path = public, auth'));
      expect(sql, contains("auth.jwt()->>'session_id'"));
      expect(sql, contains('delete from auth.sessions'));
      expect(sql, contains('alter publication supabase_realtime add table public.user_devices'));
    });

    test('AuthProvider lists devices pinning current first, revokes specific device, and logs out when revoked remotely', () async {
      final fakeSupa = _FakeSupabaseService();
      final auth = AuthProvider(supabaseService: fakeSupa);
      await auth.register(
        email: 'dev@example.com',
        masterPassword: 'MasterPassword#2026',
        useArgon2id: false,
      );
      final currentId = await auth.getOrCreateLocalDeviceId();
      final nowIso = DateTime.now().toUtc().toIso8601String();

      fakeSupa.connectedDeviceRows = [
        {
          'id': 'row-2',
          'device_id': 'other-phone-id',
          'device_name': 'Android Cihazı',
          'platform': 'android',
          'app_version': '1.5.0',
          'is_revoked': false,
          'last_seen_at': nowIso,
          'created_at': nowIso,
        },
        {
          'id': 'row-1',
          'device_id': currentId,
          'device_name': 'macOS • MacBookPro',
          'platform': 'macos',
          'app_version': '1.5.0',
          'is_revoked': false,
          'last_seen_at': nowIso,
          'created_at': nowIso,
        },
      ];

      final listRes = await auth.fetchConnectedDevices();
      expect(listRes.tableUnavailable, isFalse);
      expect(listRes.devices.length, 2);
      expect(listRes.devices.first.isCurrentDevice, isTrue);
      expect(listRes.devices.first.deviceId, currentId);

      // Revoke specific other device -> current stays unlocked
      final revokedOther = await auth.revokeSpecificDevice('other-phone-id');
      expect(revokedOther, isTrue);
      expect(fakeSupa.revokedDeviceIds, contains('other-phone-id'));
      expect(auth.isUnlocked, isTrue);

      // Sign out all others -> calls markOtherDevicesRevoked + signOutOtherDevices
      final signedOutOthers = await auth.signOutOtherDevices();
      expect(signedOutOthers, isTrue);
      expect(fakeSupa.signedOutOthersCalled, isTrue);
      expect(fakeSupa.markedOtherRevokedWithCurrentId, contains(currentId));

      // Remote revocation triggers immediate local logout
      await auth.handleRemoteDeviceRevocation();
      expect(auth.isUnlocked, isFalse);
      expect(auth.errorMessage, isNotNull);

      auth.dispose();
    });

    testWidgets('ConnectedDevicesScreen renders device list, handles per-device sign out, fallback mode, and 320x568 TR/EN', (tester) async {
      final fakeSupa = _FakeSupabaseService();
      final auth = AuthProvider(supabaseService: fakeSupa);
      await tester.runAsync(() async {
        await auth.register(
          email: 'devices@example.com',
          masterPassword: 'MasterPassword#2026',
          useArgon2id: false,
        );
      });
      final currentId = await auth.getOrCreateLocalDeviceId();
      final nowIso = DateTime.now().toUtc().toIso8601String();

      fakeSupa.connectedDeviceRows = [
        {
          'id': 'd1',
          'device_id': currentId,
          'device_name': 'macOS • DevBook',
          'platform': 'macos',
          'app_version': '1.5.0',
          'is_revoked': false,
          'last_seen_at': nowIso,
          'created_at': nowIso,
        },
        {
          'id': 'd2',
          'device_id': 'pixel-9',
          'device_name': 'Android Cihazı',
          'platform': 'android',
          'app_version': '1.5.0',
          'is_revoked': false,
          'last_seen_at': nowIso,
          'created_at': nowIso,
        },
      ];

      for (final locale in const [Locale('tr'), Locale('en')]) {
        await tester.binding.setSurfaceSize(const Size(320, 568));
        await tester.pumpWidget(
          _localizedApp(
            const ConnectedDevicesScreen(),
            locale: locale,
            auth: auth,
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.text('macOS • DevBook'), findsOneWidget);
        expect(
          find.text(locale.languageCode == 'tr' ? 'Bu Cihaz' : 'This Device'),
          findsOneWidget,
        );
      }

      // Trigger per-device sign out for pixel-9
      await tester.binding.setSurfaceSize(const Size(420, 760));
      await tester.pumpWidget(
        _localizedApp(const ConnectedDevicesScreen(), auth: auth),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Çıkış Yap'));
      await tester.pumpAndSettle();
      // Confirm in dialog
      await tester.tap(find.text('Çıkış Yap').last);
      await tester.pumpAndSettle();
      expect(fakeSupa.revokedDeviceIds, contains('pixel-9'));

      // Graceful fallback when user_devices table is not migrated yet (tap refresh!)
      fakeSupa.connectedDeviceRows = null;
      await tester.tap(find.byIcon(Icons.refresh_rounded));
      await tester.pumpAndSettle();
      expect(find.textContaining('user_devices'), findsOneWidget);
      expect(find.text('Diğer Tüm Cihazlardan Çıkış Yap'), findsOneWidget);

      await tester.binding.setSurfaceSize(null);
      await tester.pumpWidget(const SizedBox());
      auth.dispose();
    });
  });

  group('P1-5: 1x Per-Launch Update Check & Markdown UpdateDialog', () {
    testWidgets('VaultLifecycleShell checks once per launch even if last check was <12h ago and only records timestamp on non-null response', (tester) async {
      final settings = SettingsProvider();
      await settings.load();
      // Record a check just 1 hour ago — per-launch check MUST still run!
      final oneHourAgo = DateTime.now().toUtc().subtract(const Duration(hours: 1));
      await settings.recordUpdateCheck(oneHourAgo);

      int checks = 0;
      VaultLifecycleShell.debugStartupUpdateChecker = () async {
        checks++;
        // Simulate transient network failure returning null on first call
        return null;
      };

      final auth = AuthProvider();
      await tester.runAsync(() async {
        await auth.register(
          email: 'launch@example.com',
          masterPassword: 'MasterPassword#2026',
          useArgon2id: false,
        );
      });
      final vault = VaultProvider()..setItemsForTesting([]);

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<AuthProvider>.value(value: auth),
            ChangeNotifierProvider<VaultProvider>.value(value: vault),
            ChangeNotifierProvider<SettingsProvider>.value(value: settings),
          ],
          child: MaterialApp(
            navigatorKey: rootNavigatorKey,
            home: const VaultLifecycleShell(
              child: Scaffold(body: Text('Home')),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(checks, 1);
      // Timestamp NOT overwritten because check returned null!
      expect(settings.lastUpdateCheckAt, equals(oneHourAgo));

      // Now simulate successful non-null response -> timestamp IS updated
      VaultLifecycleShell.debugStartupUpdateChecker = () async {
        checks++;
        return UpdateInfo(
          hasUpdate: false,
          currentVersion: '1.5.0',
          latestVersion: '1.5.0',
          releaseNotes: '',
          htmlUrl: '',
          assets: const [],
        );
      };
      final shellState = tester.state<VaultLifecycleShellState>(
        find.byType(VaultLifecycleShell),
      );
      await shellState.runStartupUpdateCheckIfDue(settings);
      expect(checks, 2);
      expect(settings.lastUpdateCheckAt!.isAfter(oneHourAgo), isTrue);

      await tester.pumpWidget(const SizedBox());
      auth.dispose();
      vault.dispose();
      settings.dispose();
    });

    testWidgets('UpdateDialog renders formatted GitHub Markdown patch notes cleanly at 320x568 TR & EN without raw syntax clutter', (tester) async {
      final info = UpdateInfo(
        hasUpdate: true,
        currentVersion: 'v1.5.0',
        latestVersion: 'v1.6.0',
        releaseNotes: '''
## Yenilikler
- **Hızlı Başlatma**: Biyometrik kilit açma optimize edildi
- `Power Saving` modu eklendi
1. İlk madde
2. İkinci madde

[Sürüm detayları](https://github.com/Wyclaew/multipad)
''',
        htmlUrl: 'https://github.com/Wyclaew/multipad/releases/tag/v1.6.0',
        assets: [
          ReleaseAsset(
            name: 'MultiPad-macOS.dmg',
            downloadUrl: 'https://example.invalid/MultiPad-macOS.dmg',
            size: 18 * 1024 * 1024,
            expectedSha256:
                '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef',
          ),
        ],
      );

      for (final locale in const [Locale('tr'), Locale('en')]) {
        await tester.binding.setSurfaceSize(const Size(320, 568));
        await tester.pumpWidget(
          MediaQuery(
            data: const MediaQueryData(
              size: Size(320, 568),
              textScaler: TextScaler.linear(1.25),
            ),
            child: _localizedApp(
              Scaffold(body: UpdateDialog(info: info)),
              locale: locale,
            ),
          ),
        );
        await tester.pump();

        expect(tester.takeException(), isNull);
        expect(find.byType(ReleaseNotesMarkdownView), findsOneWidget);
        // Rendered text present without raw markdown tokens
        expect(find.textContaining('Yenilikler'), findsOneWidget);
        expect(find.textContaining('Hızlı Başlatma'), findsOneWidget);
        expect(find.textContaining('Power Saving'), findsOneWidget);
        expect(find.textContaining('## Yenilikler'), findsNothing);
        expect(find.textContaining('**Hızlı Başlatma**'), findsNothing);
      }

      await tester.binding.setSurfaceSize(null);
    });
  });

  group('P1-6: Smarter 2FA Platform Name Extraction', () {
    test('Fixes double URI decoding so literal percent signs are preserved', () {
      final parsed = TotpService.parseOtpAuthUri(
        'otpauth://totp/100%25Bank%3Aalice%40example.com?secret=JBSWY3DPEHPK3PXP',
      );
      expect(parsed, isNotNull);
      expect(parsed!.issuer, '100%Bank');
      expect(parsed.accountName, 'alice@example.com');
    });

    test('Normalizes Issuer:account, Issuer (account), Issuer - account, and redundant prefixes', () {
      final colon = TotpService.parseOtpAuthUri(
        'otpauth://totp/GitHub%3Aalice%40example.com?secret=JBSWY3DPEHPK3PXP&issuer=github.com',
      );
      expect(colon!.issuer, 'GitHub');
      expect(colon.accountName, 'alice@example.com');

      final paren = TotpService.parseOtpAuthUri(
        'otpauth://totp/Instagram%20(my_handle)?secret=JBSWY3DPEHPK3PXP',
      );
      expect(paren!.issuer, 'Instagram');
      expect(paren.accountName, 'my_handle');

      final dash = TotpService.parseOtpAuthUri(
        'otpauth://totp/Discord%20-%20gamer%40gmail.com?secret=JBSWY3DPEHPK3PXP',
      );
      expect(dash!.issuer, 'Discord');
      expect(dash.accountName, 'gamer@gmail.com');
    });

    test('Normalizes technical hostnames and URLs into clean canonical platform names', () {
      final google = TotpService.parseOtpAuthUri(
        'otpauth://totp/accounts.google.com:alice@gmail.com?secret=JBSWY3DPEHPK3PXP&issuer=accounts.google.com',
      );
      expect(google!.issuer, 'Google');
      expect(google.accountName, 'alice@gmail.com');

      final ms = TotpService.parseOtpAuthUri(
        'otpauth://totp/login.microsoftonline.com:ceo@acme.io?secret=JBSWY3DPEHPK3PXP',
      );
      expect(ms!.issuer, 'Microsoft');
      expect(ms.accountName, 'ceo@acme.io');

      final igUrl = TotpService.parseOtpAuthUri(
        'otpauth://totp/https%3A%2F%2Fwww.instagram.com:user123?secret=JBSWY3DPEHPK3PXP',
      );
      expect(igUrl!.issuer, 'Instagram');
      expect(igUrl.accountName, 'user123');

      final customHost = TotpService.parseOtpAuthUri(
        'otpauth://totp/dash.acme-corp.co.uk:ops@acme.io?secret=JBSWY3DPEHPK3PXP',
      );
      expect(customHost!.issuer, 'Acme Corp');
      expect(customHost.accountName, 'ops@acme.io');
    });

    test('Infers platform from non-generic email domains while keeping generic mail providers empty', () {
      final corp = TotpService.parseOtpAuthUri(
        'otpauth://totp/dev@stripe.com?secret=JBSWY3DPEHPK3PXP',
      );
      expect(corp!.issuer, 'Stripe');
      expect(corp.accountName, 'dev@stripe.com');

      final custom = TotpService.parseOtpAuthUri(
        'otpauth://totp/alice@my-startup.io?secret=JBSWY3DPEHPK3PXP',
      );
      expect(custom!.issuer, 'My Startup');
      expect(custom.accountName, 'alice@my-startup.io');

      final genericGmail = TotpService.parseOtpAuthUri(
        'otpauth://totp/alice@gmail.com?secret=JBSWY3DPEHPK3PXP',
      );
      expect(genericGmail!.issuer, '');
      expect(genericGmail.accountName, 'alice@gmail.com');

      final genericOutlook = TotpService.parseOtpAuthUri(
        'otpauth://totp/bob@outlook.com?secret=JBSWY3DPEHPK3PXP',
      );
      expect(genericOutlook!.issuer, '');
      expect(genericOutlook.accountName, 'bob@outlook.com');
    });

    test('TotpMigrationService normalizes messy platform names across Aegis, 2FAS, and Bitwarden imports', () {
      final aegis = jsonEncode({
        'version': 1,
        'db': {
          'entries': [
            {
              'type': 'totp',
              'issuer': 'www.instagram.com',
              'name': 'www.instagram.com:my_ig',
              'info': {'secret': 'JBSWY3DPEHPK3PXP'},
            },
          ],
        },
      });
      final aegisRes = TotpMigrationService.parseInput(aegis);
      expect(aegisRes.accounts.single.issuer, 'Instagram');
      expect(aegisRes.accounts.single.accountName, 'my_ig');

      final bitwarden = jsonEncode({
        'items': [
          {
            'name': 'login.microsoftonline.com',
            'login': {
              'username': 'alice@corp.com',
              'totp': 'JBSWY3DPEHPK3PXP',
            },
          },
        ],
      });
      final bwRes = TotpMigrationService.parseInput(bitwarden);
      expect(bwRes.accounts.single.issuer, 'Microsoft');
      expect(bwRes.accounts.single.accountName, 'alice@corp.com');
    });

    test('ConnectedDevice.fromMap flags current device accurately', () {
      final dev = ConnectedDevice.fromMap(
        {
          'id': '1',
          'device_id': 'dev-abc',
          'device_name': 'Work Laptop',
          'platform': 'macOS',
          'app_version': '1.5.0',
          'last_seen_at': '2026-12-07T10:00:00Z',
          'created_at': '2026-12-01T10:00:00Z',
        },
        currentDeviceId: 'dev-abc',
      );
      expect(dev.isCurrentDevice, isTrue);
      expect(dev.platform, 'macos');
    });
  });
}
