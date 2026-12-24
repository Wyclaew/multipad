import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../l10n/app_localizations.dart';
import '../models/vault_folder.dart';
import '../models/vault_item.dart';
import '../providers/auth_provider.dart';
import '../providers/settings_provider.dart';
import '../providers/vault_provider.dart';
import '../widgets/credential_detail_pane.dart';
import '../widgets/password_generator_dialog.dart';
import '../widgets/quick_search_dialog.dart';
import '../widgets/vault_item_card.dart';
import 'audit_screen.dart';
import 'authenticator_screen.dart';
import 'card_editor_screen.dart';
import 'conflicts_screen.dart';
import 'credential_editor_screen.dart';
import 'identity_editor_screen.dart';
import 'import_screen.dart';
import 'license_editor_screen.dart';
import 'note_editor_screen.dart';
import 'secret_editor_screen.dart';
import 'settings_screen.dart';
import 'trash_screen.dart';
import 'wifi_editor_screen.dart';
import '../services/pending_capture_coordinator.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  final _searchCtrl = TextEditingController();
  final _scaffoldKey = GlobalKey<ScaffoldState>();
  String? _selectedItemId;
  int _mobileNavIndex = 0;
  double? _draggingSidebarWidth;
  bool _isResizingSidebar = false;
  bool _isHoveringResizeHandle = false;
  double _fallbackSidebarWidth = SettingsProvider.defaultSidebarWidth;
  bool _fallbackSidebarCollapsed = false;

  SettingsProvider? _tryWatchSettings(BuildContext context) {
    try {
      return context.watch<SettingsProvider>();
    } catch (_) {
      return null;
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final vault = context.read<VaultProvider>();
      _searchCtrl.text = vault.searchQuery;
      if (vault.allItems.isEmpty && !vault.isLoading) {
        vault.loadVault();
      }
      PendingCaptureCoordinator.checkAndShow(context);
    });
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  void _openEditor(VaultItem item) {
    Widget screen;
    switch (item.type) {
      case VaultItemType.note:
        screen = NoteEditorScreen(initialItem: item);
        break;
      case VaultItemType.credential:
      case VaultItemType.bankAccount:
      case VaultItemType.server:
      case VaultItemType.database:
      case VaultItemType.cryptoWallet:
        screen = CredentialEditorScreen(initialItem: item);
        break;
      case VaultItemType.card:
        screen = CardEditorScreen(initialItem: item);
        break;
      case VaultItemType.secret:
        screen = SecretEditorScreen(initialItem: item);
        break;
      case VaultItemType.wifi:
        screen = WifiEditorScreen(initialItem: item);
        break;
      case VaultItemType.identity:
        screen = IdentityEditorScreen(initialItem: item);
        break;
      case VaultItemType.license:
        screen = LicenseEditorScreen(initialItem: item);
        break;
      case VaultItemType.folder:
        return;
    }

    Navigator.of(context).push(MaterialPageRoute(builder: (_) => screen));
  }

  void _createNewItem(VaultItemType type, {String? folderId}) {
    Widget screen;
    switch (type) {
      case VaultItemType.note:
        screen = NoteEditorScreen(initialFolderId: folderId);
        break;
      case VaultItemType.credential:
      case VaultItemType.bankAccount:
      case VaultItemType.server:
      case VaultItemType.database:
      case VaultItemType.cryptoWallet:
        screen = CredentialEditorScreen(
          initialFolderId: folderId,
          initialType: type,
        );
        break;
      case VaultItemType.card:
        screen = CardEditorScreen(initialFolderId: folderId);
        break;
      case VaultItemType.secret:
        screen = SecretEditorScreen(initialFolderId: folderId);
        break;
      case VaultItemType.wifi:
        screen = WifiEditorScreen(initialFolderId: folderId);
        break;
      case VaultItemType.identity:
        screen = IdentityEditorScreen(initialFolderId: folderId);
        break;
      case VaultItemType.license:
        screen = LicenseEditorScreen(initialFolderId: folderId);
        break;
      case VaultItemType.folder:
        return;
    }
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => screen));
  }

  void _showAddSheet(String? selectedFolderId) {
    final l10n = context.l10n;
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                  l10n.tr('Yeni Öğe Oluştur', 'Create New Item'),
                  style: Theme.of(ctx).textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              _AddTile(
                icon: Icons.description_outlined,
                color: Colors.blueAccent,
                title: l10n.tr('Güvenli Not', 'Secure Note'),
                onTap: () {
                  Navigator.pop(ctx);
                  _createNewItem(
                    VaultItemType.note,
                    folderId: selectedFolderId,
                  );
                },
              ),
              _AddTile(
                icon: Icons.vpn_key_outlined,
                color: Colors.teal,
                title: l10n.tr('Hesap & Şifre', 'Login'),
                onTap: () {
                  Navigator.pop(ctx);
                  _createNewItem(
                    VaultItemType.credential,
                    folderId: selectedFolderId,
                  );
                },
              ),
              _AddTile(
                icon: Icons.credit_card_outlined,
                color: Colors.indigoAccent,
                title: l10n.tr('Ödeme Kartı', 'Payment Card'),
                onTap: () {
                  Navigator.pop(ctx);
                  _createNewItem(
                    VaultItemType.card,
                    folderId: selectedFolderId,
                  );
                },
              ),
              _AddTile(
                icon: Icons.wifi_rounded,
                color: Colors.cyan,
                title: l10n.tr('Wi-Fi Ağı', 'Wi-Fi Network'),
                onTap: () {
                  Navigator.pop(ctx);
                  _createNewItem(
                    VaultItemType.wifi,
                    folderId: selectedFolderId,
                  );
                },
              ),
              _AddTile(
                icon: Icons.badge_outlined,
                color: Colors.deepPurpleAccent,
                title: l10n.tr('Kimlik / Pasaport', 'ID / Passport'),
                onTap: () {
                  Navigator.pop(ctx);
                  _createNewItem(
                    VaultItemType.identity,
                    folderId: selectedFolderId,
                  );
                },
              ),
              _AddTile(
                icon: Icons.workspace_premium_outlined,
                color: Colors.amber.shade700,
                title: l10n.tr('Yazılım Lisansı', 'Software License'),
                onTap: () {
                  Navigator.pop(ctx);
                  _createNewItem(
                    VaultItemType.license,
                    folderId: selectedFolderId,
                  );
                },
              ),
              _AddTile(
                icon: Icons.key_outlined,
                color: Colors.orangeAccent,
                title: l10n.tr('Gizli Anahtar', 'Secret Key'),
                onTap: () {
                  Navigator.pop(ctx);
                  _createNewItem(
                    VaultItemType.secret,
                    folderId: selectedFolderId,
                  );
                },
              ),
              _AddTile(
                icon: Icons.account_balance_outlined,
                color: Colors.blueGrey,
                title: l10n.tr('Banka Hesabı', 'Bank Account'),
                onTap: () {
                  Navigator.pop(ctx);
                  _createNewItem(
                    VaultItemType.bankAccount,
                    folderId: selectedFolderId,
                  );
                },
              ),
              _AddTile(
                icon: Icons.dns_outlined,
                color: Colors.purple,
                title: l10n.tr('Sunucu / SSH', 'Server / SSH'),
                onTap: () {
                  Navigator.pop(ctx);
                  _createNewItem(
                    VaultItemType.server,
                    folderId: selectedFolderId,
                  );
                },
              ),
              _AddTile(
                icon: Icons.storage_outlined,
                color: Colors.brown,
                title: l10n.tr('Veritabanı', 'Database'),
                onTap: () {
                  Navigator.pop(ctx);
                  _createNewItem(
                    VaultItemType.database,
                    folderId: selectedFolderId,
                  );
                },
              ),
              _AddTile(
                icon: Icons.currency_bitcoin_rounded,
                color: Colors.amber.shade800,
                title: l10n.tr('Kripto Cüzdan', 'Crypto Wallet'),
                onTap: () {
                  Navigator.pop(ctx);
                  _createNewItem(
                    VaultItemType.cryptoWallet,
                    folderId: selectedFolderId,
                  );
                },
              ),
              _AddTile(
                icon: Icons.phonelink_lock_rounded,
                color: Colors.indigoAccent,
                title: l10n.tr('2FA Kodu / Aktarım', '2FA Code / Import'),
                onTap: () {
                  Navigator.pop(ctx);
                  Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => const AuthenticatorScreen(
                        openImportOnStart: true,
                      ),
                    ),
                  );
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _showCreateFolderDialog(
    VaultProvider vault, {
    String? parentId,
  }) async {
    final l10n = context.l10n;
    final ctrl = TextEditingController();
    final createdName = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
          parentId == null
              ? l10n.newFolder
              : l10n.tr('Alt Klasör Oluştur', 'Create Subfolder'),
        ),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: InputDecoration(
            labelText: l10n.tr('Klasör Adı', 'Folder Name'),
            border: const OutlineInputBorder(),
          ),
          onSubmitted: (v) => Navigator.of(ctx).pop(v.trim()),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(ctrl.text.trim()),
            child: Text(l10n.add),
          ),
        ],
      ),
    );
    ctrl.dispose();

    if (createdName != null && createdName.isNotEmpty) {
      await vault.createFolder(name: createdName, parentId: parentId);
    }
  }

  Future<void> _showRenameFolderDialog(
    VaultProvider vault,
    VaultFolder folder,
  ) async {
    final l10n = context.l10n;
    final ctrl = TextEditingController(text: folder.name);
    final updatedName = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l10n.tr('Klasörü Yeniden Adlandır', 'Rename Folder')),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: InputDecoration(
            labelText: l10n.tr('Yeni Ad', 'New Name'),
            border: const OutlineInputBorder(),
          ),
          onSubmitted: (v) => Navigator.of(ctx).pop(v.trim()),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(ctrl.text.trim()),
            child: Text(l10n.save),
          ),
        ],
      ),
    );
    ctrl.dispose();

    if (updatedName != null && updatedName.isNotEmpty) {
      await vault.renameFolder(folder.id, updatedName);
    }
  }

  Future<void> _showMoveSelectedDialog(VaultProvider vault) async {
    final l10n = context.l10n;
    String? chosenId = vault.selectedFolderId;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: Text(
            l10n.tr('Seçili Öğeleri Taşı', 'Move Selected Items'),
          ),
          content: SizedBox(
            width: 360,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ListTile(
                    leading: Icon(
                      chosenId == null
                          ? Icons.radio_button_checked
                          : Icons.radio_button_off,
                      color: chosenId == null
                          ? Theme.of(ctx).colorScheme.primary
                          : null,
                    ),
                    title: Text(l10n.tr('Klasör Yok', 'No Folder')),
                    onTap: () => setDlg(() => chosenId = null),
                  ),
                  ...vault.folders.map((f) {
                    final selected = chosenId == f.id;
                    return ListTile(
                      leading: Icon(
                        selected
                            ? Icons.radio_button_checked
                            : Icons.radio_button_off,
                        color: selected
                            ? Theme.of(ctx).colorScheme.primary
                            : null,
                      ),
                      title: Text(f.name),
                      onTap: () => setDlg(() => chosenId = f.id),
                    );
                  }),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: Text(l10n.cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: Text(l10n.tr('Taşı', 'Move')),
            ),
          ],
        ),
      ),
    );

    if (confirmed == true) {
      final count = vault.selectedItemIds.length;
      await vault.moveItemsToFolder(vault.selectedItemIds.toList(), chosenId);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            l10n.tr(
              '$count öğe taşındı.',
              'Moved $count item(s).',
            ),
          ),
        ),
      );
    }
  }

  Future<void> _confirmBulkDelete(VaultProvider vault) async {
    final l10n = context.l10n;
    final inTrash = vault.currentCategory == VaultCategoryFilter.trash;
    final count = vault.selectedItemIds.length;

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
          inTrash
              ? l10n.tr('Kalıcı Olarak Sil', 'Delete Permanently')
              : l10n.tr('Çöp Kutusuna Taşı', 'Move to Trash'),
        ),
        content: Text(
          inTrash
              ? l10n.tr(
                  'Seçili $count öğe kalıcı olarak silinsin mi? Bu işlem geri alınamaz.',
                  'Permanently delete $count selected item(s)? This cannot be undone.',
                )
              : l10n.tr(
                  'Seçili $count öğe çöp kutusuna taşınsın mı?',
                  'Move $count selected item(s) to trash?',
                ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            style: inTrash
                ? FilledButton.styleFrom(backgroundColor: Colors.redAccent)
                : null,
            child: Text(l10n.delete),
          ),
        ],
      ),
    );

    if (ok == true) {
      final ids = vault.selectedItemIds.toList();
      if (inTrash) {
        await vault.deleteItemsPermanently(ids);
      } else {
        await vault.moveItemsToTrash(ids);
      }
    }
  }

  Widget _buildSidebarContent(
    VaultProvider vault, {
    required bool closeDrawerOnSelect,
    VoidCallback? onToggleCollapse,
  }) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final items = vault.items;

    int countFor(VaultCategoryFilter f) {
      switch (f) {
        case VaultCategoryFilter.all:
          return items.length;
        case VaultCategoryFilter.notes:
          return items.where((i) => i.type == VaultItemType.note).length;
        case VaultCategoryFilter.credentials:
          return items.where((i) => i.type == VaultItemType.credential).length;
        case VaultCategoryFilter.cards:
          return items.where((i) => i.type == VaultItemType.card).length;
        case VaultCategoryFilter.secrets:
          return items.where((i) => i.type == VaultItemType.secret).length;
        case VaultCategoryFilter.wifi:
          return items.where((i) => i.type == VaultItemType.wifi).length;
        case VaultCategoryFilter.identity:
          return items.where((i) => i.type == VaultItemType.identity).length;
        case VaultCategoryFilter.license:
          return items.where((i) => i.type == VaultItemType.license).length;
        case VaultCategoryFilter.bankAccounts:
          return items.where((i) => i.type == VaultItemType.bankAccount).length;
        case VaultCategoryFilter.servers:
          return items.where((i) => i.type == VaultItemType.server).length;
        case VaultCategoryFilter.databases:
          return items.where((i) => i.type == VaultItemType.database).length;
        case VaultCategoryFilter.cryptoWallets:
          return items.where((i) => i.type == VaultItemType.cryptoWallet).length;
        case VaultCategoryFilter.favorites:
          return items.where((i) => i.isFavorite).length;
        case VaultCategoryFilter.trash:
          return vault.trashItems.length;
      }
    }

    void selectCategory(VaultCategoryFilter f) {
      vault.setCategory(f);
      if (closeDrawerOnSelect && Navigator.of(context).canPop()) {
        Navigator.of(context).pop();
      }
    }

    void selectFolder(String? folderId) {
      vault.setSelectedFolder(folderId);
      if (closeDrawerOnSelect && Navigator.of(context).canPop()) {
        Navigator.of(context).pop();
      }
    }

    List<Widget> buildFolderNodes(
      String? parentId,
      int depth, {
      Set<String>? visited,
    }) {
      const int maxFolderDepth = 32;
      if (depth >= maxFolderDepth) return const [];
      final seen = visited ?? <String>{};

      final children = vault.folders
          .where((f) => f.parentId == parentId && !seen.contains(f.id))
          .toList()
        ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));

      final widgets = <Widget>[];
      void appendFolder(VaultFolder folder, int nodeDepth) {
        if (!seen.add(folder.id)) return;
        final selected = vault.selectedFolderId == folder.id;
        final descendants = vault.getDescendantFolderIds(folder.id);
        final count = items
            .where((i) => i.folderId != null && descendants.contains(i.folderId))
            .length;

        widgets.add(
          ListTile(
            dense: true,
            selected: selected,
            selectedTileColor: theme.colorScheme.primaryContainer.withValues(
              alpha: 0.45,
            ),
            contentPadding: EdgeInsets.only(
              left: 16.0 + nodeDepth * 16.0,
              right: 8,
            ),
            leading: Icon(
              selected ? Icons.folder_open : Icons.folder_outlined,
              size: 19,
            ),
            title: Text(
              folder.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (count > 0)
                  Text(
                    '$count',
                    style: theme.textTheme.labelSmall,
                  ),
                PopupMenuButton<String>(
                  iconSize: 18,
                  padding: EdgeInsets.zero,
                  onSelected: (action) {
                    if (action == 'sub') {
                      _showCreateFolderDialog(vault, parentId: folder.id);
                    } else if (action == 'rename') {
                      _showRenameFolderDialog(vault, folder);
                    } else if (action == 'delete') {
                      vault.deleteFolder(folder.id);
                    }
                  },
                  itemBuilder: (_) => [
                    PopupMenuItem(
                      value: 'sub',
                      child: Text(
                        l10n.tr('Alt Klasör Ekle', 'Add Subfolder'),
                      ),
                    ),
                    PopupMenuItem(
                      value: 'rename',
                      child: Text(l10n.tr('Yeniden Adlandır', 'Rename')),
                    ),
                    PopupMenuItem(
                      value: 'delete',
                      child: Text(l10n.delete),
                    ),
                  ],
                ),
              ],
            ),
            onTap: () => selectFolder(folder.id),
          ),
        );
        widgets.addAll(
          buildFolderNodes(folder.id, nodeDepth + 1, visited: seen),
        );
      }

      for (final folder in children) {
        appendFolder(folder, depth);
      }

      // Guard against orphaned or cyclic folder graphs: render any unvisited
      // folders at root level so they remain accessible and never cause recursion.
      if (parentId == null) {
        final remaining = vault.folders
            .where((f) => !seen.contains(f.id))
            .toList()
          ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
        for (final orphan in remaining) {
          appendFolder(orphan, 0);
        }
      }
      return widgets;
    }

    return ListView(
      padding: const EdgeInsets.symmetric(vertical: 8),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 8, 4),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  l10n.tr('KASA KATEGORİLERİ', 'VAULT CATEGORIES'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelSmall?.copyWith(
                    letterSpacing: 0.8,
                    color: theme.colorScheme.outline,
                  ),
                ),
              ),
              if (onToggleCollapse != null)
                IconButton(
                  key: const Key('sidebar_collapse_toggle'),
                  visualDensity: VisualDensity.compact,
                  iconSize: 18,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                  tooltip: l10n.tr('Kenar çubuğunu daralt', 'Collapse sidebar'),
                  icon: const Icon(Icons.chevron_left_rounded),
                  onPressed: onToggleCollapse,
                ),
            ],
          ),
        ),
        _SidebarCategoryTile(
          icon: Icons.all_inbox_outlined,
          label: l10n.catAll,
          count: countFor(VaultCategoryFilter.all),
          selected: vault.currentCategory == VaultCategoryFilter.all,
          onTap: () => selectCategory(VaultCategoryFilter.all),
        ),
        _SidebarCategoryTile(
          icon: Icons.star_outline_rounded,
          label: l10n.catFavorites,
          count: countFor(VaultCategoryFilter.favorites),
          selected: vault.currentCategory == VaultCategoryFilter.favorites,
          onTap: () => selectCategory(VaultCategoryFilter.favorites),
        ),
        _SidebarCategoryTile(
          icon: Icons.description_outlined,
          label: l10n.catNotes,
          count: countFor(VaultCategoryFilter.notes),
          selected: vault.currentCategory == VaultCategoryFilter.notes,
          onTap: () => selectCategory(VaultCategoryFilter.notes),
        ),
        _SidebarCategoryTile(
          icon: Icons.vpn_key_outlined,
          label: l10n.catCredentials,
          count: countFor(VaultCategoryFilter.credentials),
          selected: vault.currentCategory == VaultCategoryFilter.credentials,
          onTap: () => selectCategory(VaultCategoryFilter.credentials),
        ),
        _SidebarCategoryTile(
          icon: Icons.credit_card_outlined,
          label: l10n.catCards,
          count: countFor(VaultCategoryFilter.cards),
          selected: vault.currentCategory == VaultCategoryFilter.cards,
          onTap: () => selectCategory(VaultCategoryFilter.cards),
        ),
        _SidebarCategoryTile(
          icon: Icons.wifi_rounded,
          label: l10n.catWifi,
          count: countFor(VaultCategoryFilter.wifi),
          selected: vault.currentCategory == VaultCategoryFilter.wifi,
          onTap: () => selectCategory(VaultCategoryFilter.wifi),
        ),
        _SidebarCategoryTile(
          icon: Icons.badge_outlined,
          label: l10n.catIdentity,
          count: countFor(VaultCategoryFilter.identity),
          selected: vault.currentCategory == VaultCategoryFilter.identity,
          onTap: () => selectCategory(VaultCategoryFilter.identity),
        ),
        _SidebarCategoryTile(
          icon: Icons.workspace_premium_outlined,
          label: l10n.catLicense,
          count: countFor(VaultCategoryFilter.license),
          selected: vault.currentCategory == VaultCategoryFilter.license,
          onTap: () => selectCategory(VaultCategoryFilter.license),
        ),
        _SidebarCategoryTile(
          icon: Icons.key_outlined,
          label: l10n.catSecrets,
          count: countFor(VaultCategoryFilter.secrets),
          selected: vault.currentCategory == VaultCategoryFilter.secrets,
          onTap: () => selectCategory(VaultCategoryFilter.secrets),
        ),
        _SidebarCategoryTile(
          icon: Icons.account_balance_outlined,
          label: l10n.tr('Banka Hesapları', 'Bank Accounts'),
          count: countFor(VaultCategoryFilter.bankAccounts),
          selected: vault.currentCategory == VaultCategoryFilter.bankAccounts,
          onTap: () => selectCategory(VaultCategoryFilter.bankAccounts),
        ),
        _SidebarCategoryTile(
          icon: Icons.dns_outlined,
          label: l10n.tr('Sunucular & SSH', 'Servers & SSH'),
          count: countFor(VaultCategoryFilter.servers),
          selected: vault.currentCategory == VaultCategoryFilter.servers,
          onTap: () => selectCategory(VaultCategoryFilter.servers),
        ),
        _SidebarCategoryTile(
          icon: Icons.storage_outlined,
          label: l10n.tr('Veritabanları', 'Databases'),
          count: countFor(VaultCategoryFilter.databases),
          selected: vault.currentCategory == VaultCategoryFilter.databases,
          onTap: () => selectCategory(VaultCategoryFilter.databases),
        ),
        _SidebarCategoryTile(
          icon: Icons.currency_bitcoin_rounded,
          label: l10n.tr('Kripto Cüzdanlar', 'Crypto Wallets'),
          count: countFor(VaultCategoryFilter.cryptoWallets),
          selected: vault.currentCategory == VaultCategoryFilter.cryptoWallets,
          onTap: () => selectCategory(VaultCategoryFilter.cryptoWallets),
        ),
        _SidebarCategoryTile(
          icon: Icons.delete_outline,
          label: l10n.trash,
          count: countFor(VaultCategoryFilter.trash),
          selected: vault.currentCategory == VaultCategoryFilter.trash,
          onTap: () => selectCategory(VaultCategoryFilter.trash),
        ),
        const Divider(height: 16),
        ListTile(
          dense: true,
          leading: const Icon(
            Icons.phonelink_lock_rounded,
            size: 19,
            color: Colors.indigoAccent,
          ),
          title: Text(l10n.authenticator),
          trailing: Builder(
            builder: (_) {
              final totpCount = items
                  .where(
                    (i) =>
                        i.type == VaultItemType.credential &&
                        i.totpSecret.trim().isNotEmpty,
                  )
                  .length;
              return totpCount > 0
                  ? Text('$totpCount', style: theme.textTheme.labelSmall)
                  : const SizedBox.shrink();
            },
          ),
          onTap: () {
            final nav = Navigator.of(context);
            if (closeDrawerOnSelect && nav.canPop()) {
              nav.pop();
            }
            nav.push(
              MaterialPageRoute(builder: (_) => const AuthenticatorScreen()),
            );
          },
        ),
        ListTile(
          dense: true,
          leading: const Icon(
            Icons.password_rounded,
            size: 19,
            color: Colors.teal,
          ),
          title: Text(l10n.tr('Parola Üretici', 'Password Generator')),
          onTap: () {
            final nav = Navigator.of(context);
            if (closeDrawerOnSelect && nav.canPop()) {
              nav.pop();
            }
            PasswordGeneratorDialog.show(context);
          },
        ),
        const Divider(height: 16),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 8, 4),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  l10n.folders.toUpperCase(),
                  style: theme.textTheme.labelSmall?.copyWith(
                    letterSpacing: 0.8,
                    color: theme.colorScheme.outline,
                  ),
                ),
              ),
              IconButton(
                icon: const Icon(Icons.create_new_folder_outlined, size: 18),
                tooltip: l10n.newFolder,
                onPressed: () => _showCreateFolderDialog(vault),
              ),
            ],
          ),
        ),
        ListTile(
          dense: true,
          selected: vault.selectedFolderId == null,
          leading: const Icon(Icons.folder_special_outlined, size: 19),
          title: Text(l10n.allFolders),
          onTap: () => selectFolder(null),
        ),
        ...buildFolderNodes(null, 0),
      ],
    );
  }

  Widget _buildCollapsedSidebarRail(
    VaultProvider vault, {
    required VoidCallback onToggleCollapse,
  }) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final items = vault.items;

    int countFor(VaultCategoryFilter f) {
      switch (f) {
        case VaultCategoryFilter.all:
          return items.length;
        case VaultCategoryFilter.notes:
          return items.where((i) => i.type == VaultItemType.note).length;
        case VaultCategoryFilter.credentials:
          return items.where((i) => i.type == VaultItemType.credential).length;
        case VaultCategoryFilter.cards:
          return items.where((i) => i.type == VaultItemType.card).length;
        case VaultCategoryFilter.secrets:
          return items.where((i) => i.type == VaultItemType.secret).length;
        case VaultCategoryFilter.wifi:
          return items.where((i) => i.type == VaultItemType.wifi).length;
        case VaultCategoryFilter.identity:
          return items.where((i) => i.type == VaultItemType.identity).length;
        case VaultCategoryFilter.license:
          return items.where((i) => i.type == VaultItemType.license).length;
        case VaultCategoryFilter.bankAccounts:
          return items.where((i) => i.type == VaultItemType.bankAccount).length;
        case VaultCategoryFilter.servers:
          return items.where((i) => i.type == VaultItemType.server).length;
        case VaultCategoryFilter.databases:
          return items.where((i) => i.type == VaultItemType.database).length;
        case VaultCategoryFilter.cryptoWallets:
          return items.where((i) => i.type == VaultItemType.cryptoWallet).length;
        case VaultCategoryFilter.favorites:
          return items.where((i) => i.isFavorite).length;
        case VaultCategoryFilter.trash:
          return vault.trashItems.length;
      }
    }

    Widget railBtn({
      required IconData icon,
      required String label,
      int count = 0,
      bool selected = false,
      Color? iconColor,
      required VoidCallback onTap,
    }) {
      final tooltipMsg = count > 0 ? '$label ($count)' : label;
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 2, horizontal: 8),
        child: Tooltip(
          message: tooltipMsg,
          waitDuration: const Duration(milliseconds: 250),
          child: Material(
            color: selected
                ? theme.colorScheme.primaryContainer.withValues(alpha: 0.7)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(12),
            child: InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: onTap,
              child: SizedBox(
                width: 46,
                height: 40,
                child: Icon(
                  icon,
                  size: 20,
                  color: selected
                      ? theme.colorScheme.primary
                      : (iconColor ?? theme.colorScheme.onSurfaceVariant),
                ),
              ),
            ),
          ),
        ),
      );
    }

    final categories = <(VaultCategoryFilter, IconData, String)>[
      (VaultCategoryFilter.all, Icons.all_inbox_outlined, l10n.catAll),
      (VaultCategoryFilter.favorites, Icons.star_outline_rounded, l10n.catFavorites),
      (VaultCategoryFilter.notes, Icons.description_outlined, l10n.catNotes),
      (VaultCategoryFilter.credentials, Icons.vpn_key_outlined, l10n.catCredentials),
      (VaultCategoryFilter.cards, Icons.credit_card_outlined, l10n.catCards),
      (VaultCategoryFilter.wifi, Icons.wifi_rounded, l10n.catWifi),
      (VaultCategoryFilter.identity, Icons.badge_outlined, l10n.catIdentity),
      (VaultCategoryFilter.license, Icons.workspace_premium_outlined, l10n.catLicense),
      (VaultCategoryFilter.secrets, Icons.key_outlined, l10n.catSecrets),
      (VaultCategoryFilter.bankAccounts, Icons.account_balance_outlined, l10n.tr('Banka Hesapları', 'Bank Accounts')),
      (VaultCategoryFilter.servers, Icons.dns_outlined, l10n.tr('Sunucular & SSH', 'Servers & SSH')),
      (VaultCategoryFilter.databases, Icons.storage_outlined, l10n.tr('Veritabanları', 'Databases')),
      (VaultCategoryFilter.cryptoWallets, Icons.currency_bitcoin_rounded, l10n.tr('Kripto Cüzdanlar', 'Crypto Wallets')),
      (VaultCategoryFilter.trash, Icons.delete_outline, l10n.trash),
    ];

    return ListView(
      padding: const EdgeInsets.symmetric(vertical: 8),
      children: [
        Center(
          child: IconButton(
            key: const Key('sidebar_collapse_toggle'),
            tooltip: l10n.tr('Kenar çubuğunu genişlet', 'Expand sidebar'),
            icon: const Icon(Icons.chevron_right_rounded),
            onPressed: onToggleCollapse,
          ),
        ),
        const Divider(height: 12),
        for (final cat in categories)
          railBtn(
            icon: cat.$2,
            label: cat.$3,
            count: countFor(cat.$1),
            selected: vault.currentCategory == cat.$1,
            onTap: () => vault.setCategory(cat.$1),
          ),
        const Divider(height: 14),
        railBtn(
          icon: Icons.phonelink_lock_rounded,
          label: l10n.authenticator,
          iconColor: Colors.indigoAccent,
          onTap: () => Navigator.of(context).push(
            MaterialPageRoute(builder: (_) => const AuthenticatorScreen()),
          ),
        ),
        railBtn(
          icon: Icons.password_rounded,
          label: l10n.tr('Parola Üretici', 'Password Generator'),
          iconColor: Colors.teal,
          onTap: () => PasswordGeneratorDialog.show(context),
        ),
        if (vault.folders.isNotEmpty) ...[
          const Divider(height: 14),
          railBtn(
            icon: Icons.folder_special_outlined,
            label: l10n.allFolders,
            selected: vault.selectedFolderId == null,
            onTap: () => vault.setSelectedFolder(null),
          ),
          for (final folder in vault.folders)
            railBtn(
              icon: vault.selectedFolderId == folder.id
                  ? Icons.folder_open
                  : Icons.folder_outlined,
              label: folder.name,
              selected: vault.selectedFolderId == folder.id,
              onTap: () => vault.setSelectedFolder(folder.id),
            ),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final auth = context.watch<AuthProvider>();
    final vault = context.watch<VaultProvider>();
    final settings = _tryWatchSettings(context);
    final theme = Theme.of(context);
    final bool isSidebarCollapsed =
        settings?.sidebarCollapsed ?? _fallbackSidebarCollapsed;
    final double savedSidebarWidth =
        settings?.sidebarWidth ?? _fallbackSidebarWidth;
    final double expandedSidebarWidth =
        (_draggingSidebarWidth ?? savedSidebarWidth)
            .clamp(
              SettingsProvider.minSidebarWidth,
              SettingsProvider.maxSidebarWidth,
            )
            .toDouble();
    final double effectiveSidebarWidth = isSidebarCollapsed
        ? SettingsProvider.collapsedSidebarWidth
        : expandedSidebarWidth;

    void handleToggleSidebarCollapsed() {
      if (settings != null) {
        settings.toggleSidebarCollapsed();
      } else {
        setState(() => _fallbackSidebarCollapsed = !_fallbackSidebarCollapsed);
      }
    }

    void handleCommitSidebarWidth(double width) {
      final clamped = width
          .clamp(
            SettingsProvider.minSidebarWidth,
            SettingsProvider.maxSidebarWidth,
          )
          .toDouble();
      if (settings != null) {
        settings.setSidebarWidth(clamped);
      } else {
        _fallbackSidebarWidth = clamped;
      }
    }

    final auditReport = vault.getAuditReport(
      expiryDays: auth.globalPasswordExpiryDays,
    );

    final folderName = vault.selectedFolderId == null
        ? null
        : vault.folders
            .where((f) => f.id == vault.selectedFolderId)
            .map((f) => f.name)
            .firstOrNull;

    final filtered = vault.filteredItems;
    final VaultItem? selectedItem;
    if (filtered.isEmpty) {
      selectedItem = null;
    } else if (_selectedItemId != null &&
        filtered.any((item) => item.id == _selectedItemId)) {
      selectedItem = filtered.firstWhere((item) => item.id == _selectedItemId);
    } else {
      selectedItem = filtered.first;
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final isWide = constraints.maxWidth >= 780;
        final is3Pane = constraints.maxWidth >= 1000;

        return Scaffold(
          key: _scaffoldKey,
          drawer: isWide
              ? null
              : Drawer(
                  child: SafeArea(
                    child: _buildSidebarContent(
                      vault,
                      closeDrawerOnSelect: true,
                    ),
                  ),
                ),
          bottomNavigationBar: isWide
              ? null
              : NavigationBar(
                  selectedIndex: _mobileNavIndex,
                  onDestinationSelected: (idx) {
                    setState(() => _mobileNavIndex = idx);
                    switch (idx) {
                      case 0:
                        break;
                      case 1:
                        Navigator.of(context).push(
                          MaterialPageRoute(
                            builder: (_) => const AuthenticatorScreen(),
                          ),
                        ).then((_) {
                          if (mounted) setState(() => _mobileNavIndex = 0);
                        });
                        break;
                      case 2:
                        PasswordGeneratorDialog.show(context).then((_) {
                          if (mounted) setState(() => _mobileNavIndex = 0);
                        });
                        break;
                      case 3:
                        Navigator.of(context).push(
                          MaterialPageRoute(builder: (_) => const AuditScreen()),
                        ).then((_) {
                          if (mounted) setState(() => _mobileNavIndex = 0);
                        });
                        break;
                      case 4:
                        Navigator.of(context).push(
                          MaterialPageRoute(builder: (_) => const SettingsScreen()),
                        ).then((_) {
                          if (mounted) setState(() => _mobileNavIndex = 0);
                        });
                        break;
                    }
                  },
                  destinations: [
                    NavigationDestination(
                      icon: const Icon(Icons.lock_outline),
                      selectedIcon: const Icon(Icons.lock),
                      label: l10n.tr('Kasa', 'Vault'),
                    ),
                    NavigationDestination(
                      icon: const Icon(Icons.phonelink_lock_outlined),
                      selectedIcon: const Icon(Icons.phonelink_lock_rounded),
                      label: l10n.tr('2FA', '2FA'),
                    ),
                    NavigationDestination(
                      icon: const Icon(Icons.password_outlined),
                      selectedIcon: const Icon(Icons.password_rounded),
                      label: l10n.tr('Üretici', 'Generator'),
                    ),
                    NavigationDestination(
                      icon: Badge(
                        isLabelVisible: auditReport.issues.isNotEmpty,
                        label: Text('${auditReport.issues.length}'),
                        child: const Icon(Icons.shield_outlined),
                      ),
                      selectedIcon: Badge(
                        isLabelVisible: auditReport.issues.isNotEmpty,
                        label: Text('${auditReport.issues.length}'),
                        child: const Icon(Icons.shield_rounded),
                      ),
                      label: l10n.tr('Denetim', 'Audit'),
                    ),
                    NavigationDestination(
                      icon: const Icon(Icons.settings_outlined),
                      selectedIcon: const Icon(Icons.settings),
                      label: l10n.settings,
                    ),
                  ],
                ),
          appBar: vault.isSelectionMode
              ? AppBar(
                  leading: IconButton(
                    icon: const Icon(Icons.close),
                    onPressed: vault.clearSelection,
                  ),
                  title: Text(
                    l10n.tr(
                      '${vault.selectedItemIds.length} seçili',
                      '${vault.selectedItemIds.length} selected',
                    ),
                  ),
                  actions: [
                    IconButton(
                      tooltip: l10n.tr('Tümünü Seç', 'Select All'),
                      icon: const Icon(Icons.select_all),
                      onPressed: vault.selectAllFiltered,
                    ),
                    IconButton(
                      tooltip: l10n.tr('Klasöre Taşı', 'Move to Folder'),
                      icon: const Icon(Icons.drive_file_move_outlined),
                      onPressed: () => _showMoveSelectedDialog(vault),
                    ),
                    IconButton(
                      tooltip: l10n.delete,
                      icon: const Icon(Icons.delete_outline),
                      onPressed: () => _confirmBulkDelete(vault),
                    ),
                  ],
                )
              : AppBar(
                  title: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Flexible(
                        child: Text(
                          'MultiPad',
                          style: TextStyle(fontWeight: FontWeight.bold),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      if (folderName != null) ...[
                        const SizedBox(width: 8),
                        Flexible(
                          child: Chip(
                            avatar: const Icon(Icons.folder_outlined, size: 16),
                            label: Text(
                              folderName,
                              overflow: TextOverflow.ellipsis,
                            ),
                            onDeleted: () => vault.setSelectedFolder(null),
                          ),
                        ),
                      ],
                    ],
                  ),
                  actions: [
                    if (isWide)
                      IconButton(
                        tooltip: l10n.authenticator,
                        icon: const Icon(Icons.phonelink_lock_rounded),
                        onPressed: () => Navigator.of(context).push(
                          MaterialPageRoute(
                            builder: (_) => const AuthenticatorScreen(),
                          ),
                        ),
                      ),
                    IconButton(
                      tooltip: l10n.tr('Hızlı Arama', 'Quick Search'),
                      icon: const Icon(Icons.bolt_rounded),
                      onPressed: () => showDialog<void>(
                        context: context,
                        builder: (_) => const QuickSearchDialog(),
                      ),
                    ),
                    if (isWide)
                      IconButton(
                        tooltip: l10n.audit,
                        icon: Badge(
                          isLabelVisible: auditReport.issues.isNotEmpty,
                          label: Text('${auditReport.issues.length}'),
                          child: const Icon(Icons.shield_outlined),
                        ),
                        onPressed: () => Navigator.of(context).push(
                          MaterialPageRoute(builder: (_) => const AuditScreen()),
                        ),
                      ),
                    PopupMenuButton<String>(
                      key: const Key('home_more_menu'),
                      onSelected: (value) {
                        switch (value) {
                          case 'sync':
                            if (!vault.isLoading) {
                              vault.loadVault();
                            }
                            break;
                          case 'import':
                            Navigator.of(context).push(
                              MaterialPageRoute(
                                builder: (_) => const ImportScreen(),
                              ),
                            );
                            break;
                          case 'trash':
                            Navigator.of(context).push(
                              MaterialPageRoute(
                                builder: (_) => const TrashScreen(),
                              ),
                            );
                            break;
                          case 'settings':
                            Navigator.of(context).push(
                              MaterialPageRoute(
                                builder: (_) => const SettingsScreen(),
                              ),
                            );
                            break;
                          case 'lock':
                            auth.lockVault(reason: 'manual_lock');
                            break;
                        }
                      },
                      itemBuilder: (_) => [
                        if (vault.isOnlineSyncActive)
                          PopupMenuItem(
                            key: const Key('home_menu_sync'),
                            value: 'sync',
                            enabled: !vault.isLoading,
                            child: ListTile(
                              dense: true,
                              contentPadding: EdgeInsets.zero,
                              leading: vault.isLoading
                                  ? const SizedBox(
                                      width: 18,
                                      height: 18,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    )
                                  : const Icon(Icons.sync_rounded),
                              title: Text(
                                l10n.tr('Senkronize Et', 'Sync Now'),
                              ),
                            ),
                          ),
                        PopupMenuItem(
                          value: 'import',
                          child: ListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            leading: const Icon(Icons.file_upload_outlined),
                            title: Text(l10n.importPasswords),
                          ),
                        ),
                        PopupMenuItem(
                          value: 'trash',
                          child: ListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            leading: const Icon(Icons.delete_outline),
                            title: Text(
                              vault.trashItems.isEmpty
                                  ? l10n.trash
                                  : '${l10n.trash} (${vault.trashItems.length})',
                            ),
                          ),
                        ),
                        PopupMenuItem(
                          value: 'settings',
                          child: ListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            leading: const Icon(Icons.settings_outlined),
                            title: Text(l10n.settings),
                          ),
                        ),
                        const PopupMenuDivider(),
                        PopupMenuItem(
                          value: 'lock',
                          child: ListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            leading: const Icon(Icons.lock_outline),
                            title: Text(l10n.lockVault),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
          body: Builder(
            builder: (context) {
              final listPaneContent = Column(
                children: [
                  if (vault.hasConflicts)
                    MaterialBanner(
                      backgroundColor: Colors.orange.withValues(alpha: 0.14),
                      leading: const Icon(
                        Icons.merge_type,
                        color: Colors.orangeAccent,
                      ),
                      content: Text(
                        l10n.tr(
                          '${vault.conflicts.length} senkronizasyon çakışması.',
                          '${vault.conflicts.length} sync conflict(s).',
                        ),
                      ),
                      actions: [
                        TextButton(
                          onPressed: () => Navigator.of(context).push(
                            MaterialPageRoute(
                              builder: (_) => const ConflictsScreen(),
                            ),
                          ),
                          child: Text(l10n.tr('Çöz', 'Resolve')),
                        ),
                      ],
                    ),

                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 6),
                    child: Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: _searchCtrl,
                            onChanged: vault.setSearchQuery,
                            decoration: InputDecoration(
                              hintText: l10n.search,
                              prefixIcon: const Icon(Icons.search),
                              suffixIcon: _searchCtrl.text.isNotEmpty
                                  ? IconButton(
                                      icon: const Icon(Icons.clear),
                                      onPressed: () {
                                        _searchCtrl.clear();
                                        vault.setSearchQuery('');
                                      },
                                    )
                                  : null,
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(14),
                              ),
                              isDense: true,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        PopupMenuButton<VaultSortOrder>(
                          tooltip: l10n.tr('Sırala', 'Sort'),
                          icon: const Icon(Icons.sort_rounded),
                          initialValue: vault.sortOrder,
                          onSelected: (order) => vault.setSortOrder(order),
                          itemBuilder: (ctx) => [
                            PopupMenuItem(
                              value: VaultSortOrder.az,
                              child: Row(
                                children: [
                                  const Icon(Icons.sort_by_alpha, size: 18),
                                  const SizedBox(width: 8),
                                  Text(l10n.tr('İsim (A-Z)', 'Title (A-Z)')),
                                ],
                              ),
                            ),
                            PopupMenuItem(
                              value: VaultSortOrder.za,
                              child: Row(
                                children: [
                                  const Icon(Icons.sort_by_alpha, size: 18),
                                  const SizedBox(width: 8),
                                  Text(l10n.tr('İsim (Z-A)', 'Title (Z-A)')),
                                ],
                              ),
                            ),
                            PopupMenuItem(
                              value: VaultSortOrder.recentlyUpdated,
                              child: Row(
                                children: [
                                  const Icon(Icons.update, size: 18),
                                  const SizedBox(width: 8),
                                  Text(
                                    l10n.tr(
                                      'Son Güncellenen',
                                      'Recently Updated',
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),

                  if (!isWide)
                    SizedBox(
                      height: 44,
                      child: ListView(
                        scrollDirection: Axis.horizontal,
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        children: [
                          _CategoryChip(
                            label: l10n.catAll,
                            selected:
                                vault.currentCategory == VaultCategoryFilter.all,
                            onTap: () =>
                                vault.setCategory(VaultCategoryFilter.all),
                          ),
                          _CategoryChip(
                            label: l10n.catCredentials,
                            selected: vault.currentCategory ==
                                VaultCategoryFilter.credentials,
                            onTap: () => vault.setCategory(
                              VaultCategoryFilter.credentials,
                            ),
                          ),
                          _CategoryChip(
                            label: l10n.catNotes,
                            selected:
                                vault.currentCategory == VaultCategoryFilter.notes,
                            onTap: () =>
                                vault.setCategory(VaultCategoryFilter.notes),
                          ),
                          _CategoryChip(
                            label: l10n.catCards,
                            selected:
                                vault.currentCategory == VaultCategoryFilter.cards,
                            onTap: () =>
                                vault.setCategory(VaultCategoryFilter.cards),
                          ),
                          _CategoryChip(
                            label: l10n.catFavorites,
                            selected: vault.currentCategory ==
                                VaultCategoryFilter.favorites,
                            onTap: () => vault.setCategory(
                              VaultCategoryFilter.favorites,
                            ),
                          ),
                          // If an extra secondary category is selected, render it here as active
                          if (vault.currentCategory != VaultCategoryFilter.all &&
                              vault.currentCategory != VaultCategoryFilter.credentials &&
                              vault.currentCategory != VaultCategoryFilter.notes &&
                              vault.currentCategory != VaultCategoryFilter.cards &&
                              vault.currentCategory != VaultCategoryFilter.favorites)
                            _CategoryChip(
                              label: _labelForCategory(vault.currentCategory, l10n),
                              selected: true,
                              onTap: () {},
                            ),
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 4),
                            child: PopupMenuButton<VaultCategoryFilter>(
                              tooltip: l10n.tr('Diğer Kategoriler', 'More Categories'),
                              initialValue: vault.currentCategory,
                              onSelected: (cat) => vault.setCategory(cat),
                              child: Chip(
                                avatar: const Icon(Icons.more_horiz, size: 16),
                                label: Text(l10n.tr('Diğer', 'More')),
                              ),
                              itemBuilder: (ctx) => [
                                PopupMenuItem(
                                  value: VaultCategoryFilter.bankAccounts,
                                  child: Text(l10n.tr('Banka Hesapları', 'Bank Accounts')),
                                ),
                                PopupMenuItem(
                                  value: VaultCategoryFilter.servers,
                                  child: Text(l10n.tr('Sunucular & SSH', 'Servers & SSH')),
                                ),
                                PopupMenuItem(
                                  value: VaultCategoryFilter.databases,
                                  child: Text(l10n.tr('Veritabanları', 'Databases')),
                                ),
                                PopupMenuItem(
                                  value: VaultCategoryFilter.cryptoWallets,
                                  child: Text(l10n.tr('Kripto Cüzdanlar', 'Crypto Wallets')),
                                ),
                                PopupMenuItem(
                                  value: VaultCategoryFilter.wifi,
                                  child: Text(l10n.catWifi),
                                ),
                                PopupMenuItem(
                                  value: VaultCategoryFilter.identity,
                                  child: Text(l10n.catIdentity),
                                ),
                                PopupMenuItem(
                                  value: VaultCategoryFilter.license,
                                  child: Text(l10n.catLicense),
                                ),
                                PopupMenuItem(
                                  value: VaultCategoryFilter.secrets,
                                  child: Text(l10n.catSecrets),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),

                  if (vault.isLoading && filtered.isNotEmpty)
                    const LinearProgressIndicator(minHeight: 2),
                  Expanded(
                    child: vault.isLoading && filtered.isEmpty
                        ? const Center(child: CircularProgressIndicator())
                        : filtered.isEmpty
                            ? Center(
                                child: Padding(
                                  padding: const EdgeInsets.all(32),
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        Icons.lock_open_rounded,
                                        size: 56,
                                        color: theme.colorScheme.outline,
                                      ),
                                      const SizedBox(height: 12),
                                      Text(
                                        l10n.tr(
                                          'Henüz öğe yok',
                                          'No items yet',
                                        ),
                                        style: theme.textTheme.titleMedium,
                                      ),
                                      const SizedBox(height: 6),
                                      Text(
                                        l10n.tr(
                                          'Yeni öğe eklemek için + butonuna dokunun.',
                                          'Tap + to add an item.',
                                        ),
                                        textAlign: TextAlign.center,
                                        style: theme.textTheme.bodySmall,
                                      ),
                                    ],
                                  ),
                                ),
                              )
                            : ListView.builder(
                                padding: const EdgeInsets.fromLTRB(
                                  12,
                                  6,
                                  12,
                                  88,
                                ),
                                itemCount: filtered.length,
                                itemBuilder: (ctx, idx) {
                                  final item = filtered[idx];
                                  final isSelected = vault.isSelectionMode
                                      ? vault.selectedItemIds.contains(item.id)
                                      : (is3Pane && selectedItem?.id == item.id);
                                  return VaultItemCard(
                                    item: item,
                                    isSelectionMode: vault.isSelectionMode,
                                    isSelected: isSelected,
                                    onLongPress: () =>
                                        vault.enterSelectionMode(item.id),
                                    onTap: () {
                                      if (vault.isSelectionMode) {
                                        vault.toggleSelection(item.id);
                                      } else if (is3Pane) {
                                        setState(() {
                                          _selectedItemId = item.id;
                                        });
                                      } else {
                                        _openEditor(item);
                                      }
                                    },
                                  );
                                },
                              ),
                  ),
                ],
              );

              final double listPaneWidth =
                  (constraints.maxWidth - effectiveSidebarWidth < 680)
                      ? 280.0
                      : 340.0;

              return Row(
                children: [
                  if (isWide)
                    SizedBox(
                      key: const Key('vault_sidebar_container'),
                      width: effectiveSidebarWidth,
                      child: Row(
                        children: [
                          Expanded(
                            child: isSidebarCollapsed
                                ? _buildCollapsedSidebarRail(
                                    vault,
                                    onToggleCollapse:
                                        handleToggleSidebarCollapsed,
                                  )
                                : _buildSidebarContent(
                                    vault,
                                    closeDrawerOnSelect: false,
                                    onToggleCollapse:
                                        handleToggleSidebarCollapsed,
                                  ),
                          ),
                          if (isSidebarCollapsed)
                            VerticalDivider(
                              width: 1,
                              thickness: 1,
                              color: theme.colorScheme.outlineVariant,
                            )
                          else
                            MouseRegion(
                              cursor: SystemMouseCursors.resizeColumn,
                              onEnter: (_) => setState(
                                () => _isHoveringResizeHandle = true,
                              ),
                              onExit: (_) => setState(
                                () => _isHoveringResizeHandle = false,
                              ),
                              child: GestureDetector(
                                key: const Key('sidebar_resize_handle'),
                                behavior: HitTestBehavior.translucent,
                                onHorizontalDragStart: (_) {
                                  setState(() {
                                    _isResizingSidebar = true;
                                    _draggingSidebarWidth = savedSidebarWidth;
                                  });
                                },
                                onHorizontalDragUpdate: (details) {
                                  setState(() {
                                    final next = (_draggingSidebarWidth ??
                                            savedSidebarWidth) +
                                        details.delta.dx;
                                    _draggingSidebarWidth = next
                                        .clamp(
                                          SettingsProvider.minSidebarWidth,
                                          SettingsProvider.maxSidebarWidth,
                                        )
                                        .toDouble();
                                  });
                                },
                                onHorizontalDragEnd: (_) {
                                  final committed = _draggingSidebarWidth ??
                                      savedSidebarWidth;
                                  setState(() {
                                    _isResizingSidebar = false;
                                    _draggingSidebarWidth = null;
                                  });
                                  handleCommitSidebarWidth(committed);
                                },
                                onDoubleTap: () {
                                  setState(() {
                                    _isResizingSidebar = false;
                                    _draggingSidebarWidth = null;
                                  });
                                  handleCommitSidebarWidth(
                                    SettingsProvider.defaultSidebarWidth,
                                  );
                                },
                                child: SizedBox(
                                  width: 8,
                                  child: Center(
                                    child: AnimatedContainer(
                                      duration:
                                          const Duration(milliseconds: 120),
                                      width: (_isResizingSidebar ||
                                              _isHoveringResizeHandle)
                                          ? 3
                                          : 1,
                                      color: (_isResizingSidebar ||
                                              _isHoveringResizeHandle)
                                          ? theme.colorScheme.primary
                                              .withValues(alpha: 0.7)
                                          : theme.colorScheme.outlineVariant,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  is3Pane
                      ? Container(
                          width: listPaneWidth,
                          decoration: BoxDecoration(
                            border: Border(
                              right: BorderSide(
                                color: theme.colorScheme.outlineVariant,
                              ),
                            ),
                          ),
                          child: listPaneContent,
                        )
                      : Expanded(
                          child: listPaneContent,
                        ),
                  if (is3Pane)
                    Expanded(
                      child: () {
                        final active = selectedItem;
                        if (active == null) {
                          return Center(
                            child: Text(
                              l10n.tr(
                                'Ayrıntıları görüntülemek için bir öğe seçin',
                                'Select an item to view details',
                              ),
                              style: theme.textTheme.titleMedium?.copyWith(
                                color: theme.colorScheme.outline,
                              ),
                            ),
                          );
                        }
                        return CredentialDetailPane(
                          item: active,
                          onEdit: () => _openEditor(active),
                          onToggleFavorite: () => vault.toggleFavorite(active),
                        );
                      }(),
                    ),
                ],
              );
            },
          ),
          floatingActionButton: vault.isSelectionMode
              ? null
              : FloatingActionButton.extended(
                  onPressed: () => _showAddSheet(vault.selectedFolderId),
                  icon: const Icon(Icons.add),
                  label: Text(l10n.tr('Yeni Öğe', 'New Item')),
                ),
        );
      },
    );
  }

  String _labelForCategory(VaultCategoryFilter cat, AppLocalizations l10n) {
    switch (cat) {
      case VaultCategoryFilter.bankAccounts:
        return l10n.tr('Banka', 'Bank');
      case VaultCategoryFilter.servers:
        return l10n.tr('Sunucu', 'Server');
      case VaultCategoryFilter.databases:
        return l10n.tr('Veritabanı', 'Database');
      case VaultCategoryFilter.cryptoWallets:
        return l10n.tr('Kripto', 'Crypto');
      case VaultCategoryFilter.wifi:
        return l10n.catWifi;
      case VaultCategoryFilter.identity:
        return l10n.catIdentity;
      case VaultCategoryFilter.license:
        return l10n.catLicense;
      case VaultCategoryFilter.secrets:
        return l10n.catSecrets;
      case VaultCategoryFilter.trash:
        return l10n.trash;
      default:
        return l10n.catAll;
    }
  }
}

class _SidebarCategoryTile extends StatelessWidget {
  final IconData icon;
  final String label;
  final int count;
  final bool selected;
  final VoidCallback onTap;

  const _SidebarCategoryTile({
    required this.icon,
    required this.label,
    required this.count,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListTile(
      dense: true,
      selected: selected,
      selectedTileColor: theme.colorScheme.primaryContainer.withValues(
        alpha: 0.45,
      ),
      leading: Icon(icon, size: 19),
      title: Text(label),
      trailing: count > 0
          ? Text(
              '$count',
              style: theme.textTheme.labelSmall,
            )
          : null,
      onTap: onTap,
    );
  }
}

class _CategoryChip extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const _CategoryChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: ChoiceChip(
        label: Text(label),
        selected: selected,
        onSelected: (_) => onTap(),
      ),
    );
  }
}

class _AddTile extends StatelessWidget {
  final IconData icon;
  final Color color;
  final String title;
  final VoidCallback onTap;

  const _AddTile({
    required this.icon,
    required this.color,
    required this.title,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return ListTile(
      dense: true,
      visualDensity: VisualDensity.compact,
      leading: CircleAvatar(
        radius: 18,
        backgroundColor: color.withValues(alpha: 0.14),
        child: Icon(icon, color: color, size: 19),
      ),
      title: Text(title, style: const TextStyle(fontWeight: FontWeight.w500)),
      onTap: onTap,
    );
  }
}
