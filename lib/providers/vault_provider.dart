import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';
import '../constants.dart';
import '../models/sync_conflict.dart';
import '../models/vault_folder.dart';
import '../models/vault_item.dart';
import '../services/audit_service.dart';
import '../services/brand_icon_service.dart';
import '../services/browser_bridge_service.dart';
import '../services/crypto_service.dart';
import '../services/native_bridge_service.dart';
import '../services/offline_storage_service.dart';
import '../services/supabase_service.dart';

enum VaultCategoryFilter {
  all,
  notes,
  credentials,
  cards,
  secrets,
  wifi,
  identity,
  license,
  favorites,
  trash,
  bankAccounts,
  servers,
  databases,
  cryptoWallets,
}

enum VaultSortOrder {
  az,
  za,
  recentlyUpdated,
}

enum SyncMergeDecision {
  useRemote,
  pushLocal,
  markCleanMatching,
  conflict,
}

class VaultProvider with ChangeNotifier {
  final CryptoService _cryptoService = CryptoService();
  final SupabaseService _supabaseService;
  final Uuid _uuid = const Uuid();

  List<int>? _masterKey;
  bool _isActive = false;
  bool _isDuressMode = false;

  List<VaultItem> _items = [];
  List<SyncConflict> _conflicts = [];
  bool _isLoading = false;
  bool _isSyncingVault = false;
  bool _reloadRequested = false;
  String _searchQuery = '';
  VaultCategoryFilter _currentCategory = VaultCategoryFilter.all;
  VaultSortOrder _sortOrder = VaultSortOrder.az;
  String? _selectedFolderId;
  bool _autofillEnabled = true;
  bool _powerSavingMode = false;
  bool _showWebsiteIcons = false;
  int _vaultEpoch = 0;

  bool _isSelectionMode = false;
  final Set<String> _selectedItemIds = <String>{};

  RealtimeChannel? _subscription;
  RealtimeChannel? _attachmentSubscription;
  RealtimeChannel? _deviceSubscription;
  bool _isRealtimeSuspended = false;
  Timer? _realtimeSuspendGraceTimer;
  Duration realtimeSuspendGraceDuration = const Duration(seconds: 60);
  Future<void> Function()? _onCheckDeviceRevocation;
  Future<String?> Function()? _getLocalDeviceId;
  Future<void> Function()? _onCurrentDeviceRevoked;
  bool _isOnlineSyncActive = false;
  String? _lastCloudSyncedUserId;
  bool _isDisposed = false;

  VaultProvider({
    bool isUnlocked = false,
    List<int>? masterKey,
    bool isDuressMode = false,
    SupabaseService? supabaseService,
  }) : _supabaseService = supabaseService ?? SupabaseService() {
    if (isUnlocked && masterKey != null) {
      syncAuthState(
        isUnlocked: true,
        masterKey: masterKey,
        isDuressMode: isDuressMode,
      );
    }
  }

  bool get isLoading => _isLoading;
  bool get isDuressMode => _isDuressMode;
  String get searchQuery => _searchQuery;
  VaultCategoryFilter get currentCategory => _currentCategory;
  VaultSortOrder get sortOrder => _sortOrder;
  String? get selectedFolderId => _selectedFolderId;
  bool get isOnlineSyncActive => _isOnlineSyncActive;
  bool get powerSavingMode => _powerSavingMode;
  bool get showWebsiteIcons => _showWebsiteIcons;
  bool get isRealtimeSuspended => _isRealtimeSuspended;
  bool get isSelectionMode => _isSelectionMode;
  Set<String> get selectedItemIds => Set.unmodifiable(_selectedItemIds);
  List<SyncConflict> get conflicts => List.unmodifiable(_conflicts);
  bool get hasConflicts => _conflicts.isNotEmpty;

  /// True only when not in duress mode, a live cloud session exists, and MFA
  /// AAL2 requirements are satisfied (prevents aal1 RLS-filtered empty syncs).
  bool get _canUseCloudSync =>
      !_isDuressMode &&
      _supabaseService.hasActiveSession &&
      !_supabaseService.requiresMfaVerification();

  /// Raw decrypted items (excluding permanent tombstones). Includes folders & trash.
  List<VaultItem> get allItems => List.unmodifiable(_items);

  /// Active non-deleted, non-trash content items (excludes folder items).
  List<VaultItem> get items => _items
      .where(
        (i) => !i.isDeleted && !i.isTrash && i.type != VaultItemType.folder,
      )
      .toList();

  /// Items currently in Trash.
  List<VaultItem> get trashItems => _items
      .where((i) => !i.isDeleted && i.isTrash && i.type != VaultItemType.folder)
      .toList();

  /// Active folders hierarchy.
  List<VaultFolder> get folders {
    final list = _items
        .where(
          (i) => !i.isDeleted && !i.isTrash && i.type == VaultItemType.folder,
        )
        .map(VaultFolder.fromVaultItem)
        .toList();
    list.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return list;
  }

  void setAutofillEnabledSetting(bool enabled) {
    if (_autofillEnabled == enabled) return;
    _autofillEnabled = enabled;
    syncAutofillIndex(enabled);
  }

  void setPowerSavingMode(bool enabled) {
    if (_powerSavingMode == enabled) return;
    _powerSavingMode = enabled;
    BrandIconService.instance.setPowerSavingMode(enabled);
  }

  void setShowWebsiteIconsSetting(bool enabled) {
    _showWebsiteIcons = enabled;
  }

  /// Registers callbacks bridging VaultProvider's Realtime/sync hooks with AuthProvider's
  /// per-device revocation lifecycle.
  void configureDeviceRevocationHooks({
    Future<String?> Function()? getLocalDeviceId,
    Future<void> Function()? onCheckDeviceRevocation,
    Future<void> Function()? onCurrentDeviceRevoked,
  }) {
    _getLocalDeviceId = getLocalDeviceId;
    _onCheckDeviceRevocation = onCheckDeviceRevocation;
    _onCurrentDeviceRevoked = onCurrentDeviceRevoked;
  }

  /// Pauses Supabase Realtime channels when the app is hidden/backgrounded
  /// (immediately in Power Saving Mode, or after [realtimeSuspendGraceDuration] otherwise),
  /// and resumes channels + runs a light delta sync upon returning to foreground.
  void handleAppVisibilityChanged(
    bool isVisible, {
    Duration? gracePeriodOverride,
  }) {
    if (_isDisposed) return;
    if (isVisible) {
      _realtimeSuspendGraceTimer?.cancel();
      _realtimeSuspendGraceTimer = null;
      if (_isRealtimeSuspended) {
        _isRealtimeSuspended = false;
        if (_isActive && !_isDuressMode) {
          _subscribeToRealtime();
          unawaited(loadVault());
        }
      }
      return;
    }

    // Hidden / backgrounded
    if (_isRealtimeSuspended) return;
    final hasLiveRealtime = _subscription != null ||
        _attachmentSubscription != null ||
        _deviceSubscription != null;
    if (!hasLiveRealtime && gracePeriodOverride == null) {
      _suspendRealtimeChannels();
      return;
    }
    final grace =
        gracePeriodOverride ?? (_powerSavingMode ? Duration.zero : realtimeSuspendGraceDuration);
    _realtimeSuspendGraceTimer?.cancel();
    if (grace <= Duration.zero) {
      _suspendRealtimeChannels();
    } else {
      _realtimeSuspendGraceTimer = Timer(grace, () {
        _realtimeSuspendGraceTimer = null;
        if (!_isDisposed) {
          _suspendRealtimeChannels();
        }
      });
    }
  }

  /// Cancels any pending background Realtime grace timer (e.g. when shell disposes).
  void cancelPendingRealtimeSuspendTimer() {
    _realtimeSuspendGraceTimer?.cancel();
    _realtimeSuspendGraceTimer = null;
  }

  void _suspendRealtimeChannels() {
    if (_isRealtimeSuspended) return;
    _isRealtimeSuspended = true;
    _unsubscribeRealtimeChannels();
  }

  void _unsubscribeRealtimeChannels() {
    _subscription?.unsubscribe();
    _subscription = null;
    _attachmentSubscription?.unsubscribe();
    _attachmentSubscription = null;
    _deviceSubscription?.unsubscribe();
    _deviceSubscription = null;
  }

  /// Pure 3-way sync reconciliation decision helper (used by SQLite/cloud sync & unit tests).
  static SyncMergeDecision reconcileThreeWay({
    required bool localDirty,
    required String? baseHash,
    required String? localHash,
    required String? remoteHash,
    required bool localDeleted,
    required bool remoteDeleted,
  }) {
    if (!localDirty) {
      return SyncMergeDecision.useRemote;
    }
    if (localDeleted && remoteDeleted) {
      return SyncMergeDecision.markCleanMatching;
    }
    if (!localDeleted &&
        !remoteDeleted &&
        localHash != null &&
        remoteHash != null &&
        localHash == remoteHash) {
      return SyncMergeDecision.markCleanMatching;
    }
    if (remoteDeleted && !localDeleted) {
      return SyncMergeDecision.conflict;
    }
    if (baseHash == null || (remoteHash != null && baseHash == remoteHash)) {
      return SyncMergeDecision.pushLocal;
    }
    return SyncMergeDecision.conflict;
  }

  /// Appends a snapshot of [previous] into [updated.revisions] when content materially changed.
  static VaultItem withRevisionSnapshot(
    VaultItem? previous,
    VaultItem updated, {
    String summary = '',
  }) {
    if (previous == null) return updated;
    if (previous.computeContentHash() == updated.computeContentHash()) {
      return updated;
    }
    final rev = VaultItemRevision(
      id: const Uuid().v4(),
      savedAt: DateTime.now().toUtc(),
      title: previous.title,
      content: previous.content,
      password: previous.password,
      summary: summary.isNotEmpty
          ? summary
          : (previous.type == VaultItemType.credential
                ? 'Hesap / parola güncellendi'
                : 'Önceki sürüm'),
    );
    final nextRevs = [rev, ...previous.revisions];
    if (nextRevs.length > VaultItem.maxRevisions) {
      nextRevs.removeRange(VaultItem.maxRevisions, nextRevs.length);
    }
    return updated.copyWith(revisions: nextRevs);
  }

  /// Called cleanly by ChangeNotifierProxyProvider when AuthProvider state changes.
  /// Pass [deferNotify] = true when invoking from a ProxyProvider `update` callback
  /// so `notifyListeners()` is never fired synchronously during widget build.
  void syncAuthState({
    required bool isUnlocked,
    required List<int>? masterKey,
    bool isDuressMode = false,
    bool deferNotify = false,
  }) {
    if (isUnlocked && masterKey != null) {
      if (_isActive &&
          _isDuressMode == isDuressMode &&
          _masterKey != null &&
          _listEquals(_masterKey!, masterKey)) {
        final currentUserId =
            _canUseCloudSync ? _supabaseService.activeUserId : null;
        if (currentUserId != null && currentUserId != _lastCloudSyncedUserId) {
          _lastCloudSyncedUserId = currentUserId;
          if (_subscription == null && !_isRealtimeSuspended) {
            _subscribeToRealtime();
          }
          Future.microtask(() {
            if (!_isDisposed && _isActive) {
              loadVault();
            }
          });
        }
        return;
      }
      CryptoService.wipe(_masterKey);
      _vaultEpoch++;
      _masterKey = List<int>.from(masterKey);
      _isActive = true;
      _isDuressMode = isDuressMode;
      _lastCloudSyncedUserId =
          _canUseCloudSync ? _supabaseService.activeUserId : null;
      if (_isDuressMode) {
        _realtimeSuspendGraceTimer?.cancel();
        _realtimeSuspendGraceTimer = null;
        _isRealtimeSuspended = false;
        _unsubscribeRealtimeChannels();
        _isOnlineSyncActive = false;
        NativeBridgeService.clearAutofillIndex();
      } else if (!_isRealtimeSuspended) {
        _subscribeToRealtime();
      }
      if (deferNotify) {
        Future.microtask(() {
          if (!_isDisposed && _isActive) {
            loadVault();
          }
        });
      } else {
        loadVault();
      }
    } else {
      if (!_isActive && _masterKey == null && _items.isEmpty) return;
      _isActive = false;
      _isDuressMode = false;
      wipe(deferNotify: deferNotify);
    }
  }

  AuditReport? _cachedAuditReport;
  bool _auditDirty = true;
  int _lastAuditExpiryDays = 90;

  /// Returns memoized vault audit report, recomputed only when items mutate.
  AuditReport get auditReport => getAuditReport();

  /// Returns memoized audit report for the current items, caching Levenshtein computations.
  AuditReport getAuditReport({int expiryDays = 90}) {
    if (_cachedAuditReport == null || _auditDirty || _lastAuditExpiryDays != expiryDays) {
      _cachedAuditReport = AuditService.analyzeVault(
        items,
        globalExpiryDays: expiryDays,
      );
      _lastAuditExpiryDays = expiryDays;
      _auditDirty = false;
    }
    return _cachedAuditReport!;
  }

  /// Invalidates the cached audit report (called whenever items mutate).
  void invalidateAuditReport() {
    _auditDirty = true;
    _cachedAuditReport = null;
  }

  /// Securely locks the vault and purges all sensitive cryptographic and credential data from RAM.
  void lockVault() {
    wipe();
  }

  /// Wipes all in-memory decrypted items, clears caches, and invokes OS memory pressure.
  void wipe({bool deferNotify = false}) {
    _vaultEpoch++;
    for (final item in _items) {
      item.wipeSecrets();
    }
    CryptoService.wipe(_masterKey);
    _masterKey = null;
    _items = [];
    _conflicts = [];
    _selectedFolderId = null;
    _selectedItemIds.clear();
    _isSelectionMode = false;
    _isOnlineSyncActive = false;
    _lastCloudSyncedUserId = null;
    _realtimeSuspendGraceTimer?.cancel();
    _realtimeSuspendGraceTimer = null;
    _isRealtimeSuspended = false;
    _unsubscribeRealtimeChannels();
    invalidateAuditReport();
    BrandIconService.instance.clearMemoryCache();

    // Clear decoded image memory buffers
    try {
      PaintingBinding.instance.imageCache.clear();
      PaintingBinding.instance.imageCache.clearLiveImages();
    } catch (_) {}

    // Advise runtime to clean old-generation garbage immediately
    try {
      WidgetsBinding.instance.handleMemoryPressure();
    } catch (_) {}

    if (deferNotify) {
      Future.microtask(() {
        if (!_isDisposed) {
          notifyListeners();
        }
      });
    } else if (!_isDisposed) {
      notifyListeners();
    }
  }

  @visibleForTesting
  void setItemsForTesting(List<VaultItem> items) {
    _items = List.from(items);
    _isLoading = false;
    _isSyncingVault = false;
    invalidateAuditReport();
    notifyListeners();
  }


  bool _listEquals(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    for (int i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  Set<String> getDescendantFolderIds(String rootFolderId) {
    final allFolders = folders;
    final Set<String> result = {rootFolderId};
    final List<String> queue = [rootFolderId];
    while (queue.isNotEmpty) {
      final current = queue.removeAt(0);
      for (final f in allFolders) {
        if (f.parentId == current && !result.contains(f.id)) {
          result.add(f.id);
          queue.add(f.id);
        }
      }
    }
    return result;
  }

  List<VaultItem> get filteredItems {
    Iterable<VaultItem> result = _items.where(
      (i) => !i.isDeleted && i.type != VaultItemType.folder,
    );

    if (_currentCategory == VaultCategoryFilter.trash) {
      result = result.where((i) => i.isTrash);
    } else {
      result = result.where((i) => !i.isTrash);

      if (_selectedFolderId != null) {
        final allowedFolders = getDescendantFolderIds(_selectedFolderId!);
        result = result.where(
          (i) => i.folderId != null && allowedFolders.contains(i.folderId),
        );
      }

      switch (_currentCategory) {
        case VaultCategoryFilter.notes:
          result = result.where((i) => i.type == VaultItemType.note);
          break;
        case VaultCategoryFilter.credentials:
          result = result.where((i) => i.type == VaultItemType.credential);
          break;
        case VaultCategoryFilter.cards:
          result = result.where((i) => i.type == VaultItemType.card);
          break;
        case VaultCategoryFilter.secrets:
          result = result.where((i) => i.type == VaultItemType.secret);
          break;
        case VaultCategoryFilter.wifi:
          result = result.where((i) => i.type == VaultItemType.wifi);
          break;
        case VaultCategoryFilter.identity:
          result = result.where((i) => i.type == VaultItemType.identity);
          break;
        case VaultCategoryFilter.license:
          result = result.where((i) => i.type == VaultItemType.license);
          break;
        case VaultCategoryFilter.favorites:
          result = result.where((i) => i.isFavorite);
          break;
        case VaultCategoryFilter.bankAccounts:
          result = result.where((i) => i.type == VaultItemType.bankAccount);
          break;
        case VaultCategoryFilter.servers:
          result = result.where((i) => i.type == VaultItemType.server);
          break;
        case VaultCategoryFilter.databases:
          result = result.where((i) => i.type == VaultItemType.database);
          break;
        case VaultCategoryFilter.cryptoWallets:
          result = result.where((i) => i.type == VaultItemType.cryptoWallet);
          break;
        case VaultCategoryFilter.all:
        case VaultCategoryFilter.trash:
          break;
      }
    }

    if (_searchQuery.trim().isNotEmpty) {
      final tokens = _searchQuery.trim().split(RegExp(r'\s+'));
      final textTokens = <String>[];
      VaultItemType? tokenTypeFilter;
      bool? tokenFavoriteFilter;
      bool? tokenTrashFilter;
      bool? tokenTotpFilter;
      String? tokenTagFilter;

      for (final rawToken in tokens) {
        final lower = rawToken.toLowerCase();
        if (lower.startsWith('type:')) {
          tokenTypeFilter = VaultItem.typeFromString(lower.substring(5));
        } else if (lower == 'is:favorite' || lower == 'is:fav') {
          tokenFavoriteFilter = true;
        } else if (lower == 'is:trash') {
          tokenTrashFilter = true;
        } else if (lower == 'has:totp' || lower == 'has:2fa') {
          tokenTotpFilter = true;
        } else if (lower.startsWith('tag:')) {
          tokenTagFilter = lower.substring(4);
        } else {
          textTokens.add(rawToken.toLowerCase());
        }
      }

      if (tokenTrashFilter == true) {
        result = _items.where((i) => !i.isDeleted && i.isTrash && i.type != VaultItemType.folder);
      }
      if (tokenTypeFilter != null) {
        result = result.where((i) => i.type == tokenTypeFilter);
      }
      if (tokenFavoriteFilter == true) {
        result = result.where((i) => i.isFavorite);
      }
      if (tokenTotpFilter == true) {
        result = result.where((i) => i.totpSecret.trim().isNotEmpty || i.customFields.any((f) => f.type == CustomFieldType.otp));
      }
      if (tokenTagFilter != null && tokenTagFilter.isNotEmpty) {
        result = result.where((i) => i.tags.any((t) => t.toLowerCase() == tokenTagFilter));
      }

      if (textTokens.isNotEmpty) {
        final q = textTokens.join(' ');
        result = result.where((i) {
          final inFields = i.customFields.any(
            (f) =>
                f.label.toLowerCase().contains(q) ||
                (!f.isHidden && f.value.toLowerCase().contains(q)),
          );
          return i.title.toLowerCase().contains(q) ||
              i.content.toLowerCase().contains(q) ||
              i.username.toLowerCase().contains(q) ||
              i.website.toLowerCase().contains(q) ||
              i.cardHolder.toLowerCase().contains(q) ||
              i.wifiSsid.toLowerCase().contains(q) ||
              i.fullName.toLowerCase().contains(q) ||
              i.idNumber.toLowerCase().contains(q) ||
              i.productName.toLowerCase().contains(q) ||
              i.bankName.toLowerCase().contains(q) ||
              i.bankAccountHolder.toLowerCase().contains(q) ||
              i.bankIban.toLowerCase().contains(q) ||
              i.serverHost.toLowerCase().contains(q) ||
              i.databaseName.toLowerCase().contains(q) ||
              i.cryptoWalletAddress.toLowerCase().contains(q) ||
              i.tags.any((t) => t.toLowerCase().contains(q)) ||
              inFields;
        });
      }
    }

    final list = result.toList();
    _sortItems(list);
    return list;
  }

  void setSortOrder(VaultSortOrder order) {
    if (_sortOrder == order) return;
    _sortOrder = order;
    notifyListeners();
  }

  void setSearchQuery(String query) {
    _searchQuery = query;
    notifyListeners();
  }

  void setCategory(VaultCategoryFilter category) {
    _currentCategory = category;
    notifyListeners();
  }

  void setSelectedFolder(String? folderId) {
    _selectedFolderId = folderId;
    if (folderId != null && _currentCategory == VaultCategoryFilter.trash) {
      _currentCategory = VaultCategoryFilter.all;
    }
    notifyListeners();
  }

  // --- Multi-Selection Mode ---

  void enterSelectionMode(String initialId) {
    _isSelectionMode = true;
    _selectedItemIds.add(initialId);
    notifyListeners();
  }

  void toggleSelection(String id) {
    if (_selectedItemIds.contains(id)) {
      _selectedItemIds.remove(id);
      if (_selectedItemIds.isEmpty) {
        _isSelectionMode = false;
      }
    } else {
      _isSelectionMode = true;
      _selectedItemIds.add(id);
    }
    notifyListeners();
  }

  void selectAllFiltered() {
    _isSelectionMode = true;
    for (final item in filteredItems) {
      _selectedItemIds.add(item.id);
    }
    notifyListeners();
  }

  void clearSelection() {
    _selectedItemIds.clear();
    _isSelectionMode = false;
    notifyListeners();
  }

  Future<void> moveItemsToFolder(
    Iterable<String> ids,
    String? targetFolderId,
  ) async {
    final targetIds = ids.toSet();
    for (final item in _items.where((i) => targetIds.contains(i.id)).toList()) {
      await saveItem(
        item.copyWith(
          folderId: targetFolderId,
          clearFolderId: targetFolderId == null,
        ),
      );
    }
    clearSelection();
  }

  Future<void> moveItemsToTrash(Iterable<String> ids) async {
    final targetIds = ids.toSet();
    for (final item in _items.where((i) => targetIds.contains(i.id)).toList()) {
      await moveToTrash(item);
    }
    clearSelection();
  }

  Future<void> deleteItemsPermanently(Iterable<String> ids) async {
    final targetIds = ids.toSet();
    for (final id in targetIds) {
      await deleteItem(id);
    }
    clearSelection();
  }

  // --- Load & 3-Way Sync ---

  Future<void> loadVault() async {
    if (_isDisposed || _masterKey == null) return;
    if (_isSyncingVault) {
      _reloadRequested = true;
      return;
    }

    final loadEpoch = _vaultEpoch;
    final keySnapshot = Uint8List.fromList(_masterKey!);
    bool isStale() =>
        _isDisposed || !_isActive || _masterKey == null || _vaultEpoch != loadEpoch;

    _isSyncingVault = true;
    _isLoading = true;
    if (!_isDisposed) notifyListeners();

    try {
      if (_isDuressMode) {
        await _loadDuressVault();
        return;
      }

      // ==========================================
      // PHASE 1: Immediate Local SQLite Render (<50ms)
      // ==========================================
      final localRows = await OfflineStorageService.loadLocalItems();
      if (isStale()) return;
      final localItems = await decryptRowsParallel(
        rows: localRows,
        masterKey: keySnapshot,
      );
      if (isStale()) return;

      final Map<String, Map<String, dynamic>> localById = {};
      final Map<String, VaultItem?> localDecryptedById = {};
      for (final r in localRows) {
        final id = r['id'] as String?;
        if (id != null && id.isNotEmpty) {
          localById[id] = r;
        }
      }
      for (final item in localItems) {
        localDecryptedById[item.id] = item;
      }

      final Map<String, VaultItem> finalVisibleItems = {};
      for (final item in localItems) {
        if (!item.isDeleted) {
          finalVisibleItems[item.id] = item;
        }
      }

      // Instantly render local items to UI in Phase 1
      if (isStale()) return;
      final initialLoaded = finalVisibleItems.values.toList();
      _sortItems(initialLoaded);
      _items = initialLoaded;
      _isLoading = false;
      notifyListeners();
      await syncAutofillIndex(_autofillEnabled);
      if (isStale()) return;

      // ==========================================
      // PHASE 2: Asynchronous Cloud Delta-Sync
      // ==========================================
      final List<SyncConflict> detectedConflicts = [];

      if (_canUseCloudSync) {
        try {
          if (_onCheckDeviceRevocation != null) {
            await _onCheckDeviceRevocation!();
            if (isStale() || !_canUseCloudSync) return;
          }
          final remoteRows = await _supabaseService.fetchVaultItems();
          if (isStale() || !_canUseCloudSync) return;
          _isOnlineSyncActive = true;

          final Map<String, Map<String, dynamic>> remoteById = {};
          final Map<String, VaultItem?> remoteDecryptedById = {};
          final List<Map<String, dynamic>> remoteToDecrypt = [];

          for (final r in remoteRows) {
            final id = r['id'] as String?;
            if (id == null || id.isEmpty) continue;
            remoteById[id] = r;

            final localRow = localById[id];
            final localDeleted =
                localRow != null &&
                (localRow['is_deleted'] == true || localRow['is_deleted'] == 1);
            final remoteDeleted = r['is_deleted'] == true || r['is_deleted'] == 1;
            // Reuse already decrypted local item ONLY if ciphertext, item_type, and deletion state match
            if (localRow != null &&
                localRow['encrypted_payload'] == r['encrypted_payload'] &&
                localRow['item_type'] == r['item_type'] &&
                localDeleted == remoteDeleted &&
                localDecryptedById.containsKey(id) &&
                localDecryptedById[id] != null) {
              remoteDecryptedById[id] = localDecryptedById[id];
            } else {
              remoteToDecrypt.add(r);
            }
          }

          if (remoteToDecrypt.isNotEmpty) {
            final decryptedRemotes = await decryptRowsParallel(
              rows: remoteToDecrypt,
              masterKey: keySnapshot,
            );
            if (isStale()) return;
            for (final item in decryptedRemotes) {
              remoteDecryptedById[item.id] = item;
            }
          }

          final allIds = {...localById.keys, ...remoteById.keys};
          final pendingUpserts =
              <({Map<String, dynamic> itemMap, bool dirty, String? baseHash})>[];
          final pendingMarkSynced = <({String id, String baseHash})>[];
          final pendingRemoveIds = <String>[];

          try {
            for (final id in allIds) {
              if (isStale()) return;
              final local = localById[id];
              final remote = remoteById[id];
              final localItem = localDecryptedById[id];
              final remoteItem = remoteDecryptedById[id];

              if (local != null && remote == null) {
                final localDirty = local['dirty'] == true;
                final baseHash = local['base_hash'] as String?;
                if (localDirty || baseHash == null) {
                  if (local['is_deleted'] == true) {
                    await _supabaseService.deleteVaultItem(id);
                    pendingRemoveIds.add(id);
                    finalVisibleItems.remove(id);
                  } else {
                    await _supabaseService.upsertVaultItem(local);
                    final hash = localItem?.computeContentHash() ?? '';
                    pendingMarkSynced.add((id: id, baseHash: hash));
                    if (localItem != null && !localItem.isDeleted) {
                      finalVisibleItems[id] = localItem;
                    }
                  }
                } else {
                  // Previously synced cleanly and hard-removed remotely
                  pendingRemoveIds.add(id);
                  finalVisibleItems.remove(id);
                }
              } else if (local == null && remote != null) {
                final remoteDeleted =
                    remote['is_deleted'] == true || remote['is_deleted'] == 1;
                final rHash = remoteItem?.computeContentHash() ?? '';
                pendingUpserts.add((
                  itemMap: remote,
                  dirty: false,
                  baseHash: rHash,
                ));
                if (!remoteDeleted && remoteItem != null && !remoteItem.isDeleted) {
                  finalVisibleItems[id] = remoteItem;
                } else {
                  finalVisibleItems.remove(id);
                }
              } else if (local != null && remote != null) {
                final localDirty = local['dirty'] == true;
                final baseHash = local['base_hash'] as String?;
                final localDeleted = local['is_deleted'] == true;
                final remoteDeleted =
                    remote['is_deleted'] == true || remote['is_deleted'] == 1;
                final localHash = localItem?.computeContentHash();
                final remoteHash = remoteItem?.computeContentHash();

                final decision = reconcileThreeWay(
                  localDirty: localDirty,
                  baseHash: baseHash,
                  localHash: localHash,
                  remoteHash: remoteHash,
                  localDeleted: localDeleted,
                  remoteDeleted: remoteDeleted,
                );

                switch (decision) {
                  case SyncMergeDecision.useRemote:
                  case SyncMergeDecision.markCleanMatching:
                    // Skip redundant SQLite write when ciphertext & clean state already match
                    final alreadyCleanAndSame = !localDirty &&
                        local['encrypted_payload'] ==
                            remote['encrypted_payload'] &&
                        localDeleted == remoteDeleted &&
                        local['base_hash'] == (remoteHash ?? '');
                    if (!alreadyCleanAndSame) {
                      pendingUpserts.add((
                        itemMap: remote,
                        dirty: false,
                        baseHash: remoteHash ?? '',
                      ));
                    }
                    if (remoteDeleted ||
                        (remoteItem != null && remoteItem.isDeleted)) {
                      finalVisibleItems.remove(id);
                    } else if (remoteItem != null) {
                      finalVisibleItems[id] = remoteItem;
                    }
                    break;
                  case SyncMergeDecision.pushLocal:
                    if (localDeleted) {
                      await _supabaseService.deleteVaultItem(id);
                      pendingMarkSynced.add((
                        id: id,
                        baseHash: localHash ?? '',
                      ));
                      finalVisibleItems.remove(id);
                    } else {
                      await _supabaseService.upsertVaultItem(local);
                      pendingMarkSynced.add((
                        id: id,
                        baseHash: localHash ?? '',
                      ));
                      if (localItem != null && !localItem.isDeleted) {
                        finalVisibleItems[id] = localItem;
                      }
                    }
                    break;
                  case SyncMergeDecision.conflict:
                    if (localItem != null && remoteItem != null) {
                      detectedConflicts.add(
                        SyncConflict(
                          itemId: id,
                          localItem: localItem,
                          remoteItem: remoteItem,
                        ),
                      );
                      // Preserve local draft visibly while awaiting resolution
                      if (!localItem.isDeleted) {
                        finalVisibleItems[id] = localItem;
                      }
                    } else if (localItem != null && remoteDeleted) {
                      detectedConflicts.add(
                        SyncConflict(
                          itemId: id,
                          localItem: localItem,
                          remoteItem: localItem.copyWith(isDeleted: true),
                        ),
                      );
                      if (!localItem.isDeleted) {
                        finalVisibleItems[id] = localItem;
                      }
                    } else if (!remoteDeleted &&
                        remoteItem != null &&
                        !remoteItem.isDeleted) {
                      finalVisibleItems[id] = remoteItem;
                    } else {
                      finalVisibleItems.remove(id);
                    }
                    break;
                }
              }
            }
          } finally {
            await OfflineStorageService.applySyncBatch(
              upserts: pendingUpserts,
              markSynced: pendingMarkSynced,
              removeIds: pendingRemoveIds,
            );
          }

          // Guard against vault lock/wipe that occurred while Phase 2 was in flight
          if (isStale()) return;

          final updatedLoaded = finalVisibleItems.values.toList();
          _sortItems(updatedLoaded);
          _items = updatedLoaded;
          _conflicts = detectedConflicts;
          await _syncAttachmentsWithCloud();
          if (isStale()) return;
          await syncAutofillIndex(_autofillEnabled);
          if (isStale()) return;
          notifyListeners();
        } catch (syncErr) {
          debugPrint(
            'Cloud sync skipped (offline or timeout), loading local SQLite cache: $syncErr',
          );
          _isOnlineSyncActive = false;
        }
      } else {
        _isOnlineSyncActive = false;
      }
    } finally {
      CryptoService.wipe(keySnapshot);
      _isLoading = false;
      _isSyncingVault = false;
      if (!_isDisposed) {
        notifyListeners();
      }
      if (_reloadRequested && !_isDisposed && _isActive && _masterKey != null) {
        _reloadRequested = false;
        Future.microtask(loadVault);
      }
    }
  }

  @visibleForTesting
  Future<void> syncAttachmentsWithCloudForTesting() =>
      _syncAttachmentsWithCloud(skipCloudGate: true);

  Future<void> _syncAttachmentsWithCloud({bool skipCloudGate = false}) async {
    if (_isDuressMode || _supabaseService.requiresMfaVerification()) {
      return;
    }
    if (!skipCloudGate && !_supabaseService.hasActiveSession) {
      return;
    }
    try {
      final localRows = await OfflineStorageService.loadAllAttachmentMetadata(
        includeDeleted: true,
      );
      final remoteRows = await _supabaseService.fetchVaultAttachments();

      final localById = <String, Map<String, dynamic>>{};
      for (final row in localRows) {
        final id = row['id']?.toString() ?? '';
        if (id.isNotEmpty) localById[id] = row;
      }
      final remoteById = <String, Map<String, dynamic>>{};
      for (final row in remoteRows) {
        final id = row['id']?.toString() ?? '';
        if (id.isNotEmpty) remoteById[id] = row;
      }

      final allIds = {...localById.keys, ...remoteById.keys};
      for (final id in allIds) {
        final local = localById[id];
        final remote = remoteById[id];

        if (local != null && remote == null) {
          final isDirty = local['dirty'] == true || local['dirty'] == 1;
          final isDeleted =
              local['is_deleted'] == true || local['is_deleted'] == 1;
          if (isDeleted) {
            await OfflineStorageService.deleteAttachment(id);
          } else if (isDirty) {
            final fullLocal = await OfflineStorageService.loadAttachmentById(id);
            if (fullLocal != null) {
              await _supabaseService.upsertVaultAttachment(fullLocal);
              await OfflineStorageService.markAttachmentSynced(id);
            }
          } else {
            await OfflineStorageService.deleteAttachment(id);
          }
        } else if (local == null && remote != null) {
          final remoteDeleted =
              remote['is_deleted'] == true || remote['is_deleted'] == 1;
          if (!remoteDeleted) {
            final fullRemote = await _ensureFullRemoteAttachment(remote);
            if (fullRemote != null) {
              await OfflineStorageService.upsertAttachment(
                fullRemote,
                dirty: false,
              );
            }
          }
        } else if (local != null && remote != null) {
          final localDirty = local['dirty'] == true || local['dirty'] == 1;
          final localDeleted =
              local['is_deleted'] == true || local['is_deleted'] == 1;
          final remoteDeleted =
              remote['is_deleted'] == true || remote['is_deleted'] == 1;

          if (localDirty) {
            if (localDeleted) {
              await _supabaseService.deleteVaultAttachment(id);
              await OfflineStorageService.deleteAttachment(id);
            } else {
              final fullLocal =
                  await OfflineStorageService.loadAttachmentById(id);
              if (fullLocal != null) {
                await _supabaseService.upsertVaultAttachment(fullLocal);
                await OfflineStorageService.markAttachmentSynced(id);
              }
            }
          } else if (remoteDeleted) {
            await OfflineStorageService.deleteAttachment(id);
          } else {
            final localUpdated = DateTime.tryParse(
                  local['updated_at']?.toString() ?? '',
                ) ??
                DateTime.fromMillisecondsSinceEpoch(0);
            final remoteUpdated = DateTime.tryParse(
                  remote['updated_at']?.toString() ?? '',
                ) ??
                DateTime.fromMillisecondsSinceEpoch(0);
            final localHasCipher = local['has_ciphertext'] == true;
            final shaChanged =
                (local['sha256']?.toString() ?? '') !=
                    (remote['sha256']?.toString() ?? '');
            final sizeChanged =
                ((local['size_bytes'] as num?)?.toInt() ?? 0) !=
                    ((remote['size_bytes'] as num?)?.toInt() ?? 0);
            final needsFullFetch = !localHasCipher ||
                shaChanged ||
                sizeChanged ||
                remoteUpdated.isAfter(localUpdated);

            if (needsFullFetch) {
              final fullRemote = await _ensureFullRemoteAttachment(remote);
              if (fullRemote != null) {
                await OfflineStorageService.upsertAttachment(
                  fullRemote,
                  dirty: false,
                );
              }
            }
          }
        }
      }
    } catch (e) {
      debugPrint('Attachment cloud sync warning: $e');
    }
  }

  /// Ensures full attachment payload (`ciphertext`, `iv`, `mac`) is present, fetching by ID
  /// from Supabase when [remoteRow] only carries lightweight sync metadata.
  Future<Map<String, dynamic>?> _ensureFullRemoteAttachment(
    Map<String, dynamic> remoteRow,
  ) async {
    final cipher = remoteRow['ciphertext']?.toString() ?? '';
    final iv = remoteRow['iv']?.toString() ?? '';
    final mac = remoteRow['mac']?.toString() ?? '';
    if (cipher.isNotEmpty && iv.isNotEmpty && mac.isNotEmpty) {
      return remoteRow;
    }
    final id = remoteRow['id']?.toString() ?? '';
    if (id.isEmpty) return null;
    final full = await _supabaseService.fetchVaultAttachmentById(id);
    if (full == null) return null;
    if (full['is_deleted'] == true || full['is_deleted'] == 1) return null;
    return full;
  }

  Future<void> resolveConflict(
    SyncConflict conflict,
    ConflictResolutionChoice choice,
  ) async {
    if (_masterKey == null || _isDuressMode) return;

    if (choice == ConflictResolutionChoice.keepLocal) {
      final refreshed = conflict.localItem.copyWith(
        clientUpdatedAt: DateTime.now().toUtc(),
      );
      await _persistItemEncrypted(refreshed, isDirtyBeforeSync: true);
    } else if (choice == ConflictResolutionChoice.keepRemote) {
      final remote = conflict.remoteItem;
      if (remote.isDeleted) {
        await OfflineStorageService.removeLocalItem(remote.id);
        _items.removeWhere((i) => i.id == remote.id);
      } else {
        final plainJson = remote.toPlainJson();
        final encrypted = await _cryptoService.encryptData(
          plainJson,
          _masterKey!,
          aad: CryptoService.vaultItemAad(remote.id, remote.type.storageKey),
        );
        final storageMap = remote.toStorageMap(
          encryptedPayload: encrypted.ciphertext,
          iv: encrypted.iv,
          mac: encrypted.mac,
        );
        final remoteHash = remote.computeContentHash();
        await OfflineStorageService.upsertLocalItem(
          storageMap,
          dirty: false,
          baseHash: remoteHash,
        );
        _replaceOrRemoveInMemory(remote);
      }
    } else if (choice == ConflictResolutionChoice.keepBothAsCopy) {
      // Keep remote on original ID cleanly
      final remote = conflict.remoteItem;
      if (remote.isDeleted) {
        await OfflineStorageService.removeLocalItem(remote.id);
        _items.removeWhere((i) => i.id == remote.id);
      } else {
        final remoteEnc = await _cryptoService.encryptData(
          remote.toPlainJson(),
          _masterKey!,
          aad: CryptoService.vaultItemAad(remote.id, remote.type.storageKey),
        );
        final remoteStorage = remote.toStorageMap(
          encryptedPayload: remoteEnc.ciphertext,
          iv: remoteEnc.iv,
          mac: remoteEnc.mac,
        );
        await OfflineStorageService.upsertLocalItem(
          remoteStorage,
          dirty: false,
          baseHash: remote.computeContentHash(),
        );
        _replaceOrRemoveInMemory(remote);
      }

      // Save local copy under a brand-new ID
      final copyItem = conflict.localItem.copyWith(
        id: _uuid.v4(),
        title: '${conflict.localItem.title} (Çakışma Kopyası)',
        clientUpdatedAt: DateTime.now().toUtc(),
      );
      await saveItem(copyItem);
    }

    _conflicts.removeWhere((c) => c.itemId == conflict.itemId);
    await syncAutofillIndex(_autofillEnabled);
    notifyListeners();
  }

  void _replaceOrRemoveInMemory(VaultItem item) {
    _items.removeWhere((i) => i.id == item.id);
    if (!item.isDeleted) {
      _items.add(item);
      _sortItems(_items);
    }
  }

  // --- Duress / Decoy Storage ---

  Future<void> _loadDuressVault() async {
    if (_masterKey == null) return;
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(AppConstants.keyDuressEncryptedItems);
    if (raw != null && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw) as Map<String, dynamic>;
        String plainStr;
        try {
          plainStr = await _cryptoService.decryptData(
            ciphertextBase64: decoded['ciphertext'] as String,
            ivBase64: decoded['iv'] as String,
            macBase64: decoded['mac'] as String,
            masterKey: _masterKey!,
            aad: CryptoService.duressVaultAad(),
          );
        } catch (_) {
          // Backward compatibility for pre-AAD duress vaults
          plainStr = await _cryptoService.decryptData(
            ciphertextBase64: decoded['ciphertext'] as String,
            ivBase64: decoded['iv'] as String,
            macBase64: decoded['mac'] as String,
            masterKey: _masterKey!,
          );
        }
        final list = jsonDecode(plainStr) as List<dynamic>;
        _items = list
            .map(
              (entry) {
                final map = entry as Map<String, dynamic>;
                final rawType = map['item_type'] as String? ?? 'note';
                return VaultItem.fromDecryptedJson(
                  id: map['id'] as String? ?? _uuid.v4(),
                  type: VaultItem.typeFromString(rawType),
                  decryptedPayload: map,
                  isDeleted: false,
                  clientUpdatedAt:
                      DateTime.tryParse(map['clientUpdatedAt'] as String? ?? '') ??
                      DateTime.now().toUtc(),
                );
              },
            )
            .toList();
        _sortItems(_items);
        return;
      } catch (e) {
        debugPrint('Duress vault decode warning: $e');
      }
    }

    // Seed innocent default decoy items on first duress unlock
    _items = [
      VaultItem(
        id: _uuid.v4(),
        type: VaultItemType.note,
        title: 'Haftalık Alışveriş Listesi',
        content: '- [ ] Süt, yumurta, tam buğday ekmek\n- [ ] Kahve çekirdeği\n- [ ] Meyve ve sebze\n- [ ] Bulaşık tableti',
        tags: const ['günlük'],
        isPinned: true,
      ),
      VaultItem(
        id: _uuid.v4(),
        type: VaultItemType.note,
        title: 'Okunacak Kitaplar',
        content: '- Atomik Alışkanlıklar\n- Derin Çalışma\n- Temiz Kod',
        tags: const ['kişisel'],
      ),
      VaultItem(
        id: _uuid.v4(),
        type: VaultItemType.wifi,
        title: 'Misafir Wi-Fi',
        wifiSsid: 'GuestNetwork_2.4G',
        wifiPassword: 'WelcomeGuest2026',
        wifiSecurity: 'WPA',
      ),
    ];
    await _saveDuressVault();
  }

  Future<void> _saveDuressVault() async {
    if (_masterKey == null) return;
    final List<Map<String, dynamic>> serialized = [];
    for (final item in _items.where((i) => !i.isDeleted)) {
      final map = jsonDecode(item.toPlainJson()) as Map<String, dynamic>;
      map['id'] = item.id;
      map['item_type'] = item.type.storageKey;
      map['clientUpdatedAt'] = item.clientUpdatedAt.toIso8601String();
      serialized.add(map);
    }
    final encrypted = await _cryptoService.encryptData(
      jsonEncode(serialized),
      _masterKey!,
      aad: CryptoService.duressVaultAad(),
    );
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      AppConstants.keyDuressEncryptedItems,
      jsonEncode(encrypted),
    );
  }

  void _sortItems(List<VaultItem> list) {
    invalidateAuditReport();
    list.sort((a, b) {
      if (a.isPinned && !b.isPinned) return -1;
      if (!a.isPinned && b.isPinned) return 1;

      switch (_sortOrder) {
        case VaultSortOrder.az:
          final cmp = a.title.toLowerCase().compareTo(b.title.toLowerCase());
          if (cmp != 0) return cmp;
          return b.clientUpdatedAt.compareTo(a.clientUpdatedAt);
        case VaultSortOrder.za:
          final cmp = b.title.toLowerCase().compareTo(a.title.toLowerCase());
          if (cmp != 0) return cmp;
          return b.clientUpdatedAt.compareTo(a.clientUpdatedAt);
        case VaultSortOrder.recentlyUpdated:
          return b.clientUpdatedAt.compareTo(a.clientUpdatedAt);
      }
    });
  }

  void _subscribeToRealtime() {
    _unsubscribeRealtimeChannels();
    if (_isDisposed || _isRealtimeSuspended || !_canUseCloudSync) {
      return;
    }

    final subEpoch = _vaultEpoch;
    bool isSubStale() =>
        _isDisposed ||
        !_isActive ||
        _masterKey == null ||
        !_canUseCloudSync ||
        _vaultEpoch != subEpoch;

    _subscription = _supabaseService.subscribeToVaultChanges((payload) async {
      if (isSubStale()) return;
      final record = payload.newRecord;
      if (record.isEmpty || record['id'] == null) return;

      final id = record['id'] as String;
      final isDeleted = record['is_deleted'] == true || record['is_deleted'] == 1;

      final localRow = await OfflineStorageService.loadLocalItemById(id);
      if (isSubStale()) return;
      final localDirty = localRow != null && localRow['dirty'] == true;

      if (isDeleted) {
        if (!localDirty) {
          await OfflineStorageService.removeLocalItem(id);
          if (isSubStale()) return;
          _items.removeWhere((i) => i.id == id);
          _conflicts.removeWhere((c) => c.itemId == id);
          await syncAutofillIndex(_autofillEnabled);
          if (!isSubStale()) notifyListeners();
        } else {
          // Record dirty-local vs remote-delete conflict instead of silently dropping it
          final localItem = await _decryptRow(localRow);
          if (isSubStale()) return;
          if (localItem != null && !localItem.isDeleted) {
            _conflicts.removeWhere((c) => c.itemId == id);
            _conflicts.add(
              SyncConflict(
                itemId: id,
                localItem: localItem,
                remoteItem: localItem.copyWith(isDeleted: true),
              ),
            );
            notifyListeners();
          }
        }
      } else {
        final decryptedItem = await _decryptRow(record);
        if (isSubStale()) return;
        if (decryptedItem != null) {
          final remoteHash = decryptedItem.computeContentHash();
          if (localDirty) {
            final localItem = await _decryptRow(localRow);
            if (isSubStale()) return;
            final baseHash = localRow['base_hash'] as String?;
            final localHash = localItem?.computeContentHash();
            if (localItem != null &&
                localHash != remoteHash &&
                baseHash != null &&
                baseHash != remoteHash) {
              _conflicts.removeWhere((c) => c.itemId == id);
              _conflicts.add(
                SyncConflict(
                  itemId: id,
                  localItem: localItem,
                  remoteItem: decryptedItem,
                ),
              );
              notifyListeners();
            }
          } else {
            await OfflineStorageService.upsertLocalItem(
              record,
              dirty: false,
              baseHash: remoteHash,
            );
            if (isSubStale()) return;
            _replaceOrRemoveInMemory(decryptedItem);
            await syncAutofillIndex(_autofillEnabled);
            if (!isSubStale()) notifyListeners();
          }
        }
      }
    });

    _attachmentSubscription =
        _supabaseService.subscribeToVaultAttachmentChanges((payload) async {
      if (isSubStale()) return;
      final record = payload.newRecord;
      if (record.isEmpty || record['id'] == null) return;

      final id = record['id'].toString();
      final localRow =
          await OfflineStorageService.loadAttachmentRowIncludingDeleted(id);
      if (isSubStale()) return;
      final localDirty = localRow != null &&
          (localRow['dirty'] == true || localRow['dirty'] == 1);
      if (localDirty) {
        // Never overwrite or discard unsynced local attachment changes
        return;
      }

      final isDeleted =
          record['is_deleted'] == true || record['is_deleted'] == 1;
      if (isDeleted) {
        await OfflineStorageService.deleteAttachment(id);
      } else {
        final full = await _ensureFullRemoteAttachment(record);
        if (isSubStale()) return;
        if (full != null) {
          await OfflineStorageService.upsertAttachment(full, dirty: false);
        }
      }
      if (!isSubStale()) notifyListeners();
    });

    _deviceSubscription =
        _supabaseService.subscribeToDeviceChanges((payload) async {
      if (isSubStale()) return;
      final record = payload.newRecord;
      if (record.isEmpty) return;
      final isRevoked =
          record['is_revoked'] == true || record['is_revoked'] == 1;
      if (!isRevoked) return;
      final recordDeviceId = record['device_id']?.toString().trim() ?? '';
      if (recordDeviceId.isEmpty) return;
      final myDeviceId = await _getLocalDeviceId?.call();
      if (isSubStale()) return;
      if (myDeviceId != null &&
          myDeviceId.isNotEmpty &&
          myDeviceId == recordDeviceId) {
        await _onCurrentDeviceRevoked?.call();
      }
    });
  }

  /// Static isolate-safe chunk decryptor
  static Future<List<VaultItem>> _decryptRowsInIsolate(
    List<Map<String, dynamic>> chunk,
    Uint8List masterKeyCopy,
  ) async {
    final crypto = CryptoService();
    final results = <VaultItem>[];
    try {
      for (final row in chunk) {
        final ciphertext = row['encrypted_payload'] as String?;
        final iv = row['iv'] as String?;
        final mac = row['mac'] as String?;
        final id = row['id'] as String?;
        final userId = row['user_id'] as String?;
        final isDeleted = row['is_deleted'] == true || row['is_deleted'] == 1;
        final clientUpdatedAtStr = row['client_updated_at'] as String?;

        if (ciphertext == null ||
            ciphertext.isEmpty ||
            iv == null ||
            iv.isEmpty ||
            mac == null ||
            mac.isEmpty ||
            id == null) {
          continue;
        }
        final rawType = row['item_type'] as String? ?? 'note';
        try {
          String plainJsonStr;
          try {
            plainJsonStr = await crypto.decryptData(
              ciphertextBase64: ciphertext,
              ivBase64: iv,
              macBase64: mac,
              masterKey: masterKeyCopy,
              aad: CryptoService.vaultItemAad(id, rawType),
            );
          } catch (_) {
            // Backward compatibility for legacy pre-AAD rows
            plainJsonStr = await crypto.decryptData(
              ciphertextBase64: ciphertext,
              ivBase64: iv,
              macBase64: mac,
              masterKey: masterKeyCopy,
            );
          }
          final Map<String, dynamic> payload = jsonDecode(plainJsonStr);
          final resolvedType =
              row['item_type'] as String? ??
              (payload['item_type'] as String? ?? 'note');
          results.add(
            VaultItem.fromDecryptedJson(
              id: id,
              userId: userId,
              type: VaultItem.typeFromString(resolvedType),
              decryptedPayload: payload,
              isDeleted: isDeleted,
              clientUpdatedAt:
                  DateTime.tryParse(clientUpdatedAtStr ?? '') ??
                  DateTime.now().toUtc(),
            ),
          );
        } catch (e) {
          debugPrint('Parallel decrypt warning for row $id: $e');
        }
      }
      return results;
    } finally {
      CryptoService.wipe(masterKeyCopy);
    }
  }

  /// Parallel chunk decryption splitting rows across isolates
  static Future<List<VaultItem>> decryptRowsParallel({
    required List<Map<String, dynamic>> rows,
    required List<int> masterKey,
    int maxChunks = 4,
  }) async {
    if (rows.isEmpty) return [];
    final keyCopy = Uint8List.fromList(masterKey);
    if (rows.length <= 4) {
      return _decryptRowsInIsolate(rows, keyCopy);
    }

    final chunkSize = (rows.length / maxChunks).ceil();
    final chunks = <List<Map<String, dynamic>>>[];
    for (int i = 0; i < rows.length; i += chunkSize) {
      chunks.add(rows.sublist(i, min(i + chunkSize, rows.length)));
    }

    final chunkFutures = chunks.map(
      (chunk) => Isolate.run(
        () => _decryptRowsInIsolate(chunk, Uint8List.fromList(keyCopy)),
      ),
    );
    try {
      final results = await Future.wait(chunkFutures);
      return results.expand((list) => list).toList();
    } finally {
      CryptoService.wipe(keyCopy);
    }
  }

  Future<VaultItem?> _decryptRow(Map<String, dynamic> row) async {
    if (_masterKey == null) return null;
    final items = await _decryptRowsInIsolate(
      [row],
      Uint8List.fromList(_masterKey!),
    );
    return items.isNotEmpty ? items.first : null;
  }

  Future<void> _persistItemEncrypted(
    VaultItem itemToSave, {
    bool isDirtyBeforeSync = true,
  }) async {
    if (_masterKey == null) return;
    final plainJson = itemToSave.toPlainJson();
    final encrypted = await _cryptoService.encryptData(
      plainJson,
      _masterKey!,
      aad: CryptoService.vaultItemAad(itemToSave.id, itemToSave.type.storageKey),
    );
    final contentHash = itemToSave.computeContentHash();

    final itemWithCipher = itemToSave.copyWith(
      userId: _supabaseService.activeUserId,
    );

    final index = _items.indexWhere((i) => i.id == itemWithCipher.id);
    if (index >= 0) {
      _items[index] = itemWithCipher;
    } else {
      _items.insert(0, itemWithCipher);
    }
    _sortItems(_items);
    notifyListeners();

    final storageMap = itemWithCipher.toStorageMap(
      encryptedPayload: encrypted.ciphertext,
      iv: encrypted.iv,
      mac: encrypted.mac,
    );

    await OfflineStorageService.upsertLocalItem(
      storageMap,
      dirty: isDirtyBeforeSync,
      preserveExistingBaseHash: true,
    );

    if (_canUseCloudSync) {
      try {
        await _supabaseService.upsertVaultItem(storageMap);
        await OfflineStorageService.markItemSynced(itemWithCipher.id, contentHash);
      } catch (e) {
        debugPrint('Cloud save deferred (kept dirty in SQLite): $e');
      }
    }
  }

  /// Ensures a folder's `parentId` never introduces a cycle (self-parent or descendant-parent).
  String? _sanitizeFolderParentId(String folderId, String? candidateParentId) {
    if (candidateParentId == null || candidateParentId.isEmpty) return null;
    if (candidateParentId == folderId) return null;
    final descendants = getDescendantFolderIds(folderId);
    if (descendants.contains(candidateParentId)) return null;
    return candidateParentId;
  }

  Future<void> _reconcileAttachmentsAfterItemSave(VaultItem savedItem) async {
    final activeIds = savedItem.attachments.map((a) => a.id).toSet();
    if (_isDuressMode) {
      final duressMap = await _loadDuressAttachmentsMap();
      final toRemove = <String>[];
      for (final entry in duressMap.entries) {
        if (entry.value['item_id']?.toString() == savedItem.id &&
            !activeIds.contains(entry.key)) {
          toRemove.add(entry.key);
        }
      }
      if (toRemove.isNotEmpty) {
        for (final id in toRemove) {
          duressMap.remove(id);
        }
        await _saveDuressAttachmentsMap(duressMap);
      }
      return;
    }

    final storedForItem =
        await OfflineStorageService.loadAttachmentsForItem(savedItem.id);
    for (final row in storedForItem) {
      final attId = row['id']?.toString() ?? '';
      if (attId.isEmpty) continue;
      if (!activeIds.contains(attId)) {
        await deleteEncryptedAttachment(attId);
      } else if ((row['dirty'] == true || row['dirty'] == 1) &&
          _canUseCloudSync) {
        try {
          await _supabaseService.upsertVaultAttachment(row);
          await OfflineStorageService.markAttachmentSynced(attId);
        } catch (e) {
          debugPrint('Attachment post-save cloud push deferred ($attId): $e');
        }
      }
    }
  }

  Future<void> saveItem(VaultItem item) async {
    if (_masterKey == null) return;

    final existingIdx = _items.indexWhere((i) => i.id == item.id);
    final existing = existingIdx >= 0 ? _items[existingIdx] : null;

    var sanitized = item;
    if (item.type == VaultItemType.folder) {
      final safeParent = _sanitizeFolderParentId(item.id, item.folderId);
      if (safeParent != item.folderId) {
        sanitized = item.copyWith(
          folderId: safeParent,
          clearFolderId: safeParent == null,
        );
      }
    }

    var itemToSave = sanitized.copyWith(
      clientUpdatedAt: DateTime.now().toUtc(),
      userId: _supabaseService.activeUserId,
    );
    itemToSave = withRevisionSnapshot(existing, itemToSave);

    if (_isDuressMode) {
      final index = _items.indexWhere((i) => i.id == itemToSave.id);
      if (index >= 0) {
        _items[index] = itemToSave;
      } else {
        _items.insert(0, itemToSave);
      }
      _sortItems(_items);
      await _saveDuressVault();
      await _reconcileAttachmentsAfterItemSave(itemToSave);
      notifyListeners();
      return;
    }

    await _persistItemEncrypted(itemToSave);
    await _reconcileAttachmentsAfterItemSave(itemToSave);
    await syncAutofillIndex(_autofillEnabled);
    if (_showWebsiteIcons && !itemToSave.isDeleted && !itemToSave.isTrash) {
      unawaited(
        BrandIconService.instance.prefetchForItem(
          itemToSave,
          allowNetwork: !_powerSavingMode,
        ),
      );
    }
  }

  /// Feature 13: Finds an existing credential matching captured domain / package and username.
  VaultItem? findMatchingCredential({
    required String website,
    required String username,
    String? packageName,
  }) {
    final cleanUsername = username.trim().toLowerCase();
    final cleanWebsite = website.trim().toLowerCase();
    final cleanPackage = packageName?.trim().toLowerCase();

    for (final item in items) {
      if (item.type != VaultItemType.credential) continue;
      if (item.username.trim().toLowerCase() != cleanUsername) continue;

      // 1. Direct website / domain matching (exact, subdomain, eTLD+1)
      if (cleanWebsite.isNotEmpty && item.website.isNotEmpty) {
        if (BrowserBridgeService.isDomainMatch(cleanWebsite, item.website)) {
          return item;
        }
      }

      // 2. Package name matching in custom fields or website field
      if (cleanPackage != null && cleanPackage.isNotEmpty) {
        if (item.website.toLowerCase() == cleanPackage) {
          return item;
        }
        final hasMatchingCustomField = item.customFields.any(
          (field) =>
              !field.isHidden &&
              field.value.trim().toLowerCase() == cleanPackage,
        );
        if (hasMatchingCustomField) {
          return item;
        }
      }

      // 3. Fallback: If both website and item.website are identical strings
      if (cleanWebsite.isNotEmpty && item.website.trim().toLowerCase() == cleanWebsite) {
        return item;
      }
    }
    return null;
  }

  /// Feature 13: Processes captured autofill credentials from native layer.
  /// If [updateExisting] is true and [existingItem] is provided, updates its password and records history.
  /// Otherwise, creates and saves a new credential VaultItem.
  Future<VaultItem> processPendingAutofillCapture({
    required Map<String, dynamic> captured,
    bool updateExisting = false,
    VaultItem? existingItem,
    String? customTitle,
  }) async {
    final capturedUsername = (captured['username'] as String? ?? '').trim();
    final capturedPassword = (captured['password'] as String? ?? '').trim();
    final capturedWebsite = (captured['website'] as String? ?? '').trim();
    final capturedPackage = (captured['packageName'] as String? ?? '').trim();
    final capturedTitle = (captured['title'] as String? ?? '').trim();

    if (updateExisting && existingItem != null) {
      final updatedHistory = List<String>.from(existingItem.passwordHistory);
      if (existingItem.password.isNotEmpty && existingItem.password != capturedPassword) {
        updatedHistory.insert(0, existingItem.password);
        if (updatedHistory.length > 10) {
          updatedHistory.removeLast();
        }
      }

      final updatedItem = existingItem.copyWith(
        title: (customTitle != null && customTitle.trim().isNotEmpty)
            ? customTitle.trim()
            : existingItem.title,
        password: capturedPassword.isNotEmpty ? capturedPassword : existingItem.password,
        passwordHistory: updatedHistory,
        passwordLastModified: DateTime.now().toUtc(),
      );

      await saveItem(updatedItem);
      return updatedItem;
    } else {
      final title = (customTitle != null && customTitle.trim().isNotEmpty)
          ? customTitle.trim()
          : (capturedTitle.isNotEmpty
              ? capturedTitle
              : (capturedWebsite.isNotEmpty ? capturedWebsite : 'New Login'));

      final customFields = <CustomField>[];
      if (capturedPackage.isNotEmpty) {
        customFields.add(CustomField(
          id: _uuid.v4(),
          label: 'Package',
          value: capturedPackage,
          type: CustomFieldType.text,
        ));
      }

      final newItem = VaultItem(
        id: _uuid.v4(),
        type: VaultItemType.credential,
        title: title,
        username: capturedUsername,
        password: capturedPassword,
        website: capturedWebsite,
        customFields: customFields,
        passwordLastModified: DateTime.now().toUtc(),
      );

      await saveItem(newItem);
      return newItem;
    }
  }


  /// Folders CRUD (stored as VaultItemType.folder)
  Future<VaultFolder> createFolder({
    required String name,
    String? parentId,
    String colorHex = '#6366F1',
  }) async {
    final folder = VaultFolder(
      id: _uuid.v4(),
      name: name.trim(),
      parentId: parentId,
      colorHex: colorHex,
      updatedAt: DateTime.now().toUtc(),
    );
    await saveItem(folder.toVaultItem(userId: _supabaseService.activeUserId));
    return folder;
  }

  Future<void> renameFolder(String folderId, String newName) async {
    final existing = folders.cast<VaultFolder?>().firstWhere(
          (f) => f?.id == folderId,
          orElse: () => null,
        );
    if (existing == null) return;
    final updated = existing.copyWith(
      name: newName.trim(),
      updatedAt: DateTime.now().toUtc(),
    );
    await saveItem(updated.toVaultItem(userId: _supabaseService.activeUserId));
  }

  Future<void> deleteFolder(String folderId) async {
    final targetFolder = folders.cast<VaultFolder?>().firstWhere(
          (f) => f?.id == folderId,
          orElse: () => null,
        );
    final parentId = targetFolder?.parentId;

    // Reparent child folders so hierarchy stays intact
    for (final child in folders.where((f) => f.parentId == folderId).toList()) {
      final reparented = child.copyWith(
        parentId: parentId,
        clearParentId: parentId == null,
        updatedAt: DateTime.now().toUtc(),
      );
      await saveItem(
        reparented.toVaultItem(userId: _supabaseService.activeUserId),
      );
    }

    // Move items in the deleted folder up to parentId (or root)
    for (final item
        in _items
            .where((i) => i.folderId == folderId && i.type != VaultItemType.folder)
            .toList()) {
      await saveItem(
        item.copyWith(
          folderId: parentId,
          clearFolderId: parentId == null,
        ),
      );
    }

    if (_selectedFolderId == folderId) {
      _selectedFolderId = parentId;
    }

    await deleteItem(folderId);
  }

  // --- Isolated Duress Attachment Storage (never touches real SQLite vault_attachments) ---

  Future<Map<String, Map<String, dynamic>>> _loadDuressAttachmentsMap() async {
    if (_masterKey == null) return <String, Map<String, dynamic>>{};
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(AppConstants.keyDuressEncryptedAttachments);
    if (raw == null || raw.isEmpty) return <String, Map<String, dynamic>>{};
    try {
      final envelope = jsonDecode(raw) as Map<String, dynamic>;
      final plain = await _cryptoService.decryptData(
        ciphertextBase64: envelope['ciphertext'] as String,
        ivBase64: envelope['iv'] as String,
        macBase64: envelope['mac'] as String,
        masterKey: _masterKey!,
        aad: CryptoService.duressAttachmentsAad(),
      );
      final decoded = jsonDecode(plain) as Map<String, dynamic>;
      return decoded.map(
        (k, v) => MapEntry(k, Map<String, dynamic>.from(v as Map)),
      );
    } catch (e) {
      debugPrint('Duress attachments load warning: $e');
      return <String, Map<String, dynamic>>{};
    }
  }

  Future<void> _saveDuressAttachmentsMap(
    Map<String, Map<String, dynamic>> map,
  ) async {
    if (_masterKey == null) return;
    final encrypted = await _cryptoService.encryptData(
      jsonEncode(map),
      _masterKey!,
      aad: CryptoService.duressAttachmentsAad(),
    );
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      AppConstants.keyDuressEncryptedAttachments,
      jsonEncode(encrypted),
    );
  }

  /// Encrypted Attachments CRUD
  Future<VaultAttachmentMeta> encryptAndStoreAttachment({
    required String itemId,
    required String fileName,
    required String mimeType,
    required Uint8List bytes,
  }) async {
    if (_masterKey == null) {
      throw Exception('Kasa kilidi açık değil.');
    }
    final attachmentId = _uuid.v4();
    final encrypted = await _cryptoService.encryptBytes(
      bytes,
      _masterKey!,
      aad: CryptoService.vaultAttachmentAad(attachmentId, itemId),
    );
    final digest = CryptoService.sha256HexBytes(bytes);
    final keyedDigest = CryptoService.hmacSha256Hex(
      _masterKey!,
      'multipad:att_digest:v1:$attachmentId:$digest',
    );
    final now = DateTime.now().toUtc();

    if (_isDuressMode) {
      final duressMap = await _loadDuressAttachmentsMap();
      duressMap[attachmentId] = {
        'id': attachmentId,
        'item_id': itemId,
        'ciphertext': encrypted.ciphertext,
        'iv': encrypted.iv,
        'mac': encrypted.mac,
        'created_at': now.toIso8601String(),
      };
      await _saveDuressAttachmentsMap(duressMap);
      return VaultAttachmentMeta(
        id: attachmentId,
        fileName: fileName,
        mimeType: mimeType,
        sizeBytes: bytes.length,
        sha256: digest,
        createdAt: now,
      );
    }

    // Store opaque/keyed metadata in vault_attachments columns so plaintext fileName,
    // mimeType, exact size, and plaintext SHA-256 never leak to cloud or SQLite metadata.
    // Real metadata is preserved inside the AES-GCM-encrypted VaultItem payload.
    final row = {
      'id': attachmentId,
      if (_supabaseService.activeUserId != null)
        'user_id': _supabaseService.activeUserId!,
      'item_id': itemId,
      'file_name': 'encrypted',
      'mime_type': 'application/octet-stream',
      'size_bytes': 0,
      'sha256': keyedDigest,
      'ciphertext': encrypted.ciphertext,
      'iv': encrypted.iv,
      'mac': encrypted.mac,
      'is_deleted': false,
      'dirty': true,
      'created_at': now.toIso8601String(),
      'updated_at': now.toIso8601String(),
    };

    await OfflineStorageService.upsertAttachment(row, dirty: true);

    // Only push immediately when the parent item already exists in the vault;
    // for brand-new unsaved items, keep dirty until saveItem() creates the parent row
    // so Supabase does not reject with a foreign-key violation.
    final parentItemExists = _items.any((i) => i.id == itemId);
    if (parentItemExists && _canUseCloudSync) {
      try {
        await _supabaseService.upsertVaultAttachment(row);
        await OfflineStorageService.markAttachmentSynced(attachmentId);
      } catch (e) {
        debugPrint('Attachment cloud push deferred cleanly ($attachmentId): $e');
      }
    }

    return VaultAttachmentMeta(
      id: attachmentId,
      fileName: fileName,
      mimeType: mimeType,
      sizeBytes: bytes.length,
      sha256: digest,
      createdAt: now,
    );
  }

  Future<Uint8List> _decryptAttachmentRow(
    Map<String, dynamic> row,
    List<int> key,
  ) async {
    final attId = row['id']?.toString() ?? '';
    final itemId = row['item_id']?.toString() ?? '';
    final ciphertext = row['ciphertext'] as String;
    final iv = row['iv'] as String;
    final mac = row['mac'] as String;
    if (attId.isNotEmpty && itemId.isNotEmpty) {
      try {
        return await _cryptoService.decryptBytes(
          ciphertextBase64: ciphertext,
          ivBase64: iv,
          macBase64: mac,
          masterKey: key,
          aad: CryptoService.vaultAttachmentAad(attId, itemId),
        );
      } catch (_) {
        // Fall back to legacy pre-AAD attachment decryption
      }
    }
    return await _cryptoService.decryptBytes(
      ciphertextBase64: ciphertext,
      ivBase64: iv,
      macBase64: mac,
      masterKey: key,
    );
  }

  Future<Uint8List?> loadDecryptedAttachment(String attachmentId) async {
    if (_masterKey == null) return null;
    if (_isDuressMode) {
      final duressMap = await _loadDuressAttachmentsMap();
      final row = duressMap[attachmentId];
      if (row == null) return null;
      try {
        return await _decryptAttachmentRow(row, _masterKey!);
      } catch (e) {
        debugPrint('Failed to decrypt duress attachment $attachmentId: $e');
        return null;
      }
    }

    var row = await OfflineStorageService.loadAttachmentById(attachmentId);
    final hasLocalCipher =
        row != null &&
        row['ciphertext'] != null &&
        (row['iv']?.toString().isNotEmpty ?? false) &&
        (row['mac']?.toString().isNotEmpty ?? false);
    if (!hasLocalCipher && _canUseCloudSync) {
      try {
        final remoteRow =
            await _supabaseService.fetchVaultAttachmentById(attachmentId);
        if (remoteRow != null &&
            remoteRow['is_deleted'] != true &&
            remoteRow['is_deleted'] != 1) {
          await OfflineStorageService.upsertAttachment(remoteRow, dirty: false);
          row = remoteRow;
        }
      } catch (e) {
        debugPrint('Remote attachment fetch failed ($attachmentId): $e');
      }
    }
    if (row == null) return null;
    try {
      return await _decryptAttachmentRow(row, _masterKey!);
    } catch (e) {
      debugPrint('Failed to decrypt attachment $attachmentId: $e');
      return null;
    }
  }

  Future<void> deleteEncryptedAttachment(String attachmentId) async {
    if (_isDuressMode) {
      final duressMap = await _loadDuressAttachmentsMap();
      if (duressMap.remove(attachmentId) != null) {
        await _saveDuressAttachmentsMap(duressMap);
      }
      return;
    }

    if (_canUseCloudSync) {
      try {
        await _supabaseService.deleteVaultAttachment(attachmentId);
        await OfflineStorageService.deleteAttachment(attachmentId);
        return;
      } catch (e) {
        debugPrint('Attachment cloud delete deferred ($attachmentId): $e');
        await OfflineStorageService.markAttachmentDeletedLocally(attachmentId);
        return;
      }
    }
    await OfflineStorageService.markAttachmentDeletedLocally(attachmentId);
  }

  /// Re-encrypts ALL vault items + encrypted attachments atomically when master password / KDF changes.
  /// Fetches uncached cloud attachments first, decrypts & re-encrypts everything in memory,
  /// pushes atomically (with rollback on cloud failure), and commits local SQLite in a single transaction.
  Future<void> reEncryptAllWithNewKey(List<int> newMasterKey) async {
    if (_isDuressMode) {
      throw Exception('Mevcut modda şifre değiştirilemez.');
    }
    final oldKey = _masterKey;
    if (oldKey == null) {
      throw Exception('Kasa kilidi açık değil.');
    }
    if (newMasterKey.length != AppConstants.keyLength) {
      throw Exception('Geçersiz yeni şifreleme anahtarı.');
    }

    if (_supabaseService.hasActiveSession &&
        _supabaseService.requiresMfaVerification()) {
      throw Exception(
        'Bulut senkronizasyonu için önce 2FA doğrulaması gereklidir.',
      );
    }

    final oldKeyCopy = Uint8List.fromList(oldKey);
    final isCloudActive = _canUseCloudSync;

    try {
      final nowIso = DateTime.now().toUtc().toIso8601String();
      final List<Map<String, dynamic>> stagedItemRows = [];
      final List<Map<String, dynamic>> stagedAttachmentRows = [];

      final existingLocalRows = await OfflineStorageService.loadLocalItems();
      final originalLocalById = <String, Map<String, dynamic>>{
        for (final r in existingLocalRows)
          if ((r['id']?.toString() ?? '').isNotEmpty) r['id'].toString(): r,
      };

      for (final item in _items) {
        final plainJson = item.toPlainJson();
        final encrypted = await _cryptoService.encryptData(
          plainJson,
          newMasterKey,
          aad: CryptoService.vaultItemAad(item.id, item.type.storageKey),
        );
        final updatedItem = item.copyWith(
          clientUpdatedAt: DateTime.now().toUtc(),
        );
        final storageMap = updatedItem.toStorageMap(
          encryptedPayload: encrypted.ciphertext,
          iv: encrypted.iv,
          mac: encrypted.mac,
        );
        storageMap['dirty'] = true;
        storageMap['base_hash'] = updatedItem.computeContentHash();
        stagedItemRows.add(storageMap);
      }

      // Preserve offline deletion tombstones (is_deleted = 1) across key rotation
      final stagedItemIds =
          stagedItemRows.map((m) => m['id']?.toString()).toSet();
      for (final row in existingLocalRows) {
        final isDeleted = row['is_deleted'] == true || row['is_deleted'] == 1;
        final id = row['id']?.toString() ?? '';
        if (isDeleted && id.isNotEmpty && !stagedItemIds.contains(id)) {
          stagedItemRows.add({
            'id': id,
            if (row['user_id'] != null) 'user_id': row['user_id'],
            'item_type': row['item_type']?.toString() ?? 'deleted',
            'encrypted_payload': '',
            'iv': '',
            'mac': '',
            'is_deleted': true,
            'client_updated_at': row['client_updated_at']?.toString() ?? nowIso,
            'dirty': row['dirty'] == true || row['dirty'] == 1,
            'base_hash': row['base_hash'],
          });
        }
      }

      // Gather ALL attachments (local + any uncached cloud attachments!) BEFORE re-encrypting
      final localAttachments = await OfflineStorageService.loadAllAttachments();
      final attachmentsById = <String, Map<String, dynamic>>{
        for (final row in localAttachments)
          if ((row['id']?.toString() ?? '').isNotEmpty)
            row['id'].toString(): Map<String, dynamic>.from(row),
      };

      if (isCloudActive) {
        final remoteMeta = await _supabaseService.fetchVaultAttachments();
        for (final meta in remoteMeta) {
          final attId = meta['id']?.toString() ?? '';
          final isDeleted =
              meta['is_deleted'] == true || meta['is_deleted'] == 1;
          if (attId.isEmpty || isDeleted) continue;
          final existing = attachmentsById[attId];
          final hasBlob = existing != null &&
              existing['ciphertext'] != null &&
              (existing['iv']?.toString().isNotEmpty ?? false) &&
              (existing['mac']?.toString().isNotEmpty ?? false);
          if (!hasBlob) {
            final full = await _supabaseService.fetchVaultAttachmentById(attId);
            if (full == null) {
              throw Exception(
                'Bulut dosya eki indirilemedi ($attId); parola değiştirme iptal edildi.',
              );
            }
            attachmentsById[attId] = Map<String, dynamic>.from(full);
          }
        }
      }

      final originalAttachmentsSnapshot = <String, Map<String, dynamic>>{
        for (final e in attachmentsById.entries)
          e.key: Map<String, dynamic>.from(e.value),
      };

      for (final row in attachmentsById.values) {
        final attId = row['id']?.toString() ?? '';
        final itemId = row['item_id']?.toString() ?? '';
        final Uint8List plainBytes;
        try {
          plainBytes = await _decryptAttachmentRow(row, oldKeyCopy);
        } catch (e) {
          throw Exception(
            'Attachment re-encryption failed ($attId): $e',
          );
        }
        final reEnc = await _cryptoService.encryptBytes(
          plainBytes,
          newMasterKey,
          aad: CryptoService.vaultAttachmentAad(attId, itemId),
        );
        final digest = CryptoService.sha256HexBytes(plainBytes);
        final keyedDigest = CryptoService.hmacSha256Hex(
          newMasterKey,
          'multipad:att_digest:v1:$attId:$digest',
        );
        CryptoService.wipe(plainBytes);
        stagedAttachmentRows.add({
          ...row,
          'file_name': 'encrypted',
          'mime_type': 'application/octet-stream',
          'size_bytes': 0,
          'sha256': keyedDigest,
          'ciphertext': reEnc.ciphertext,
          'iv': reEnc.iv,
          'mac': reEnc.mac,
          'dirty': true,
          'is_deleted': false,
          'updated_at': nowIso,
        });
      }

      // If cloud is active, push ALL re-encrypted items & attachments FIRST without swallowing errors.
      // On any error, best-effort restore already-pushed cloud rows to their old-key snapshot and abort!
      final pushedItemIds = <String>[];
      final pushedAttachmentIds = <String>[];
      if (isCloudActive) {
        try {
          for (final storageMap in stagedItemRows) {
            final itemId = storageMap['id'] as String;
            final isDeleted =
                storageMap['is_deleted'] == true || storageMap['is_deleted'] == 1;
            if (isDeleted) {
              await _supabaseService.deleteVaultAttachmentsForItem(itemId);
              await _supabaseService.deleteVaultItem(itemId);
            } else {
              await _supabaseService.upsertVaultItem(storageMap);
              pushedItemIds.add(itemId);
            }
          }
          for (final attRow in stagedAttachmentRows) {
            final attId = attRow['id'] as String;
            await _supabaseService.upsertVaultAttachment(attRow);
            pushedAttachmentIds.add(attId);
          }
        } catch (cloudErr) {
          // Best-effort compensating rollback of already-pushed cloud blobs to old key
          for (final attId in pushedAttachmentIds) {
            final orig = originalAttachmentsSnapshot[attId];
            if (orig != null) {
              try {
                await _supabaseService.upsertVaultAttachment(orig);
              } catch (_) {}
            }
          }
          for (final itemId in pushedItemIds) {
            final orig = originalLocalById[itemId];
            if (orig != null) {
              try {
                await _supabaseService.upsertVaultItem(orig);
              } catch (_) {}
            }
          }
          throw Exception(
            'Bulut senkronizasyonu sırasında hata oluştu; parola değiştirme güvenli şekilde iptal edildi: $cloudErr',
          );
        }
      }

      // Mark synced rows cleanly for atomic SQLite commit
      final localCommitItems = stagedItemRows
          .where((m) =>
              !(isCloudActive && (m['is_deleted'] == true || m['is_deleted'] == 1)))
          .map((m) => {
                ...m,
                'dirty': !isCloudActive,
              })
          .toList();
      final localCommitAttachments = stagedAttachmentRows
          .map((m) => {
                ...m,
                'dirty': !isCloudActive,
              })
          .toList();

      await OfflineStorageService.applyAtomicRekey(
        items: localCommitItems,
        attachments: localCommitAttachments,
      );

      if (isCloudActive) {
        for (final storageMap in stagedItemRows) {
          final isDeleted =
              storageMap['is_deleted'] == true || storageMap['is_deleted'] == 1;
          if (isDeleted) {
            final itemId = storageMap['id'] as String;
            await OfflineStorageService.deleteAttachmentsForItem(itemId);
          }
        }
      }

      CryptoService.wipe(_masterKey);
      _masterKey = List<int>.from(newMasterKey);
      notifyListeners();
    } finally {
      CryptoService.wipe(oldKeyCopy);
    }
  }

  /// Imports items and folders in bulk (e.g., from CSV/JSON password managers or backup).
  Future<int> importBulk({
    required List<VaultItem> itemsToImport,
    List<VaultFolder> foldersToImport = const [],
  }) async {
    int count = 0;
    for (final folder in foldersToImport) {
      await saveItem(
        folder.toVaultItem(userId: _supabaseService.activeUserId),
      );
    }
    for (final item in itemsToImport) {
      await saveItem(item);
      count++;
    }
    return count;
  }

  /// Updates the hardware-keystore-encrypted Android Autofill credential cache.
  Future<void> syncAutofillIndex(bool enabled) async {
    if (kIsWeb) return;
    if (!Platform.isAndroid &&
        !Platform.environment.containsKey('FLUTTER_TEST')) {
      return;
    }
    if (!enabled || _isDuressMode) {
      await NativeBridgeService.clearAutofillIndex();
      return;
    }
    if (!_isActive || _masterKey == null) {
      // Retain existing hardware-encrypted Keystore index while vault is locked
      return;
    }
    final entries = items
        .where((i) => i.type == VaultItemType.credential && !i.isTrash)
        .map(
          (i) => {
            'id': i.id,
            'title': i.title,
            'website': i.website,
            'username': i.username,
            'password': i.password,
            'totpSecret': i.totpSecret,
          },
        )
        .toList();
    await NativeBridgeService.updateAutofillIndex(entries);
  }

  Future<void> toggleFavorite(VaultItem item) async {
    await saveItem(item.copyWith(isFavorite: !item.isFavorite));
  }

  Future<void> togglePin(VaultItem item) async {
    await saveItem(item.copyWith(isPinned: !item.isPinned));
  }

  Future<void> moveToTrash(VaultItem item) async {
    await saveItem(item.copyWith(isTrash: true, isPinned: false));
  }

  Future<void> restoreFromTrash(VaultItem item) async {
    await saveItem(item.copyWith(isTrash: false));
  }

  Future<void> deleteItem(String id) async {
    _items.removeWhere((i) => i.id == id);
    _conflicts.removeWhere((c) => c.itemId == id);
    notifyListeners();

    if (_isDuressMode) {
      final duressMap = await _loadDuressAttachmentsMap();
      final beforeCount = duressMap.length;
      duressMap.removeWhere((_, v) => v['item_id']?.toString() == id);
      if (duressMap.length != beforeCount) {
        await _saveDuressAttachmentsMap(duressMap);
      }
      await _saveDuressVault();
      return;
    }

    final isCloudActive = _canUseCloudSync;
    await OfflineStorageService.markAttachmentsDeletedForItemLocally(id);

    final tombstone = {
      'id': id,
      'item_type': 'deleted',
      'encrypted_payload': '',
      'iv': '',
      'mac': '',
      'is_deleted': true,
      'client_updated_at': DateTime.now().toUtc().toIso8601String(),
    };
    await OfflineStorageService.upsertLocalItem(
      tombstone,
      dirty: true,
      preserveExistingBaseHash: true,
    );

    if (isCloudActive) {
      try {
        await _supabaseService.deleteVaultAttachmentsForItem(id);
        await OfflineStorageService.deleteAttachmentsForItem(id);
        await _supabaseService.deleteVaultItem(id);
        await OfflineStorageService.removeLocalItem(id);
      } catch (e) {
        debugPrint('Cloud delete deferred cleanly: $e');
      }
    }
    await syncAutofillIndex(_autofillEnabled);
  }

  Future<void> emptyTrash() async {
    final trashList = _items.where((i) => i.isTrash).toList();
    for (final item in trashList) {
      await deleteItem(item.id);
    }
  }

  // Factories for UI
  VaultItem createNewNote({String? folderId}) => VaultItem(
        id: _uuid.v4(),
        type: VaultItemType.note,
        title: '',
        content: '',
        folderId: folderId,
      );

  VaultItem createNewCredential({String? folderId}) => VaultItem(
        id: _uuid.v4(),
        type: VaultItemType.credential,
        title: '',
        folderId: folderId,
      );

  VaultItem createNewCard({String? folderId}) => VaultItem(
        id: _uuid.v4(),
        type: VaultItemType.card,
        title: '',
        folderId: folderId,
      );

  VaultItem createNewSecret({String? folderId}) => VaultItem(
        id: _uuid.v4(),
        type: VaultItemType.secret,
        title: '',
        folderId: folderId,
      );

  VaultItem createNewWifi({String? folderId}) => VaultItem(
        id: _uuid.v4(),
        type: VaultItemType.wifi,
        title: '',
        wifiSecurity: 'WPA',
        folderId: folderId,
      );

  VaultItem createNewIdentity({String? folderId}) => VaultItem(
        id: _uuid.v4(),
        type: VaultItemType.identity,
        title: '',
        folderId: folderId,
      );

  VaultItem createNewLicense({String? folderId}) => VaultItem(
        id: _uuid.v4(),
        type: VaultItemType.license,
        title: '',
        folderId: folderId,
      );

  VaultItem createNewBankAccount({String? folderId}) => VaultItem(
        id: _uuid.v4(),
        type: VaultItemType.bankAccount,
        title: '',
        folderId: folderId,
      );

  VaultItem createNewServer({String? folderId}) => VaultItem(
        id: _uuid.v4(),
        type: VaultItemType.server,
        title: '',
        folderId: folderId,
      );

  VaultItem createNewDatabase({String? folderId}) => VaultItem(
        id: _uuid.v4(),
        type: VaultItemType.database,
        title: '',
        folderId: folderId,
      );

  VaultItem createNewCryptoWallet({String? folderId}) => VaultItem(
        id: _uuid.v4(),
        type: VaultItemType.cryptoWallet,
        title: '',
        folderId: folderId,
      );

  @override
  void dispose() {
    _isDisposed = true;
    _realtimeSuspendGraceTimer?.cancel();
    _realtimeSuspendGraceTimer = null;
    CryptoService.wipe(_masterKey);
    _unsubscribeRealtimeChannels();
    super.dispose();
  }
}
