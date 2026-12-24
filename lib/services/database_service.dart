import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import '../constants.dart';

class DatabaseService {
  static Database? _db;
  static Future<Database>? _initFuture;
  static String? _testDbPathOverride;
  static bool _ffiInitialized = false;

  static void configureForTesting({String? dbPath}) {
    _testDbPathOverride = dbPath;
  }

  static Future<void> closeForTesting() async {
    _initFuture = null;
    if (_db != null && _db!.isOpen) {
      await _db!.close();
    }
    _db = null;
  }

  static void _ensureFfiFactory() {
    if (_ffiInitialized) return;
    if (!kIsWeb && (Platform.isWindows || Platform.isLinux) ||
        _testDbPathOverride != null) {
      sqfliteFfiInit();
      databaseFactory = _testDbPathOverride != null
          ? databaseFactoryFfiNoIsolate
          : databaseFactoryFfi;
      _ffiInitialized = true;
    }
  }

  static Future<Database> get database async {
    if (_db != null && _db!.isOpen) return _db!;
    final future = _initFuture ??= _openAndMigrate().catchError((
      Object error,
      StackTrace stackTrace,
    ) {
      _initFuture = null;
      Error.throwWithStackTrace(error, stackTrace);
    });
    return future;
  }

  static Future<Database> _openAndMigrate() async {
    _ensureFfiFactory();

    final String dbPath;
    if (_testDbPathOverride != null) {
      dbPath = _testDbPathOverride!;
    } else if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
      final supportDir = await getApplicationSupportDirectory();
      if (!supportDir.existsSync()) {
        supportDir.createSync(recursive: true);
      }
      dbPath = p.join(supportDir.path, 'multipad_vault.db');
      if (Platform.isMacOS) {
        await migrateLegacyMacOsDatabaseIfNeeded(targetDbPath: dbPath);
      }
    } else {
      final databasesPath = await getDatabasesPath();
      dbPath = p.join(databasesPath, 'multipad_vault.db');
    }

    final db = await openDatabase(
      dbPath,
      version: 2,
      singleInstance: _testDbPathOverride == null,
      onCreate: (db, version) async {
        await db.execute('''
          CREATE TABLE vault_items (
            id TEXT PRIMARY KEY,
            user_id TEXT,
            item_type TEXT NOT NULL,
            encrypted_payload TEXT NOT NULL,
            iv TEXT NOT NULL,
            mac TEXT NOT NULL,
            is_deleted INTEGER NOT NULL DEFAULT 0,
            client_updated_at TEXT NOT NULL,
            dirty INTEGER NOT NULL DEFAULT 0,
            base_hash TEXT
          )
        ''');
        await db.execute('''
          CREATE INDEX idx_vault_items_type_updated
          ON vault_items(item_type, is_deleted, client_updated_at DESC)
        ''');

        await db.execute('''
          CREATE TABLE vault_attachments (
            id TEXT PRIMARY KEY,
            user_id TEXT,
            item_id TEXT NOT NULL,
            file_name TEXT NOT NULL,
            mime_type TEXT NOT NULL,
            size_bytes INTEGER NOT NULL,
            sha256 TEXT NOT NULL,
            ciphertext TEXT NOT NULL,
            iv TEXT NOT NULL,
            mac TEXT NOT NULL,
            is_deleted INTEGER NOT NULL DEFAULT 0,
            dirty INTEGER NOT NULL DEFAULT 0,
            created_at TEXT NOT NULL,
            updated_at TEXT
          )
        ''');
        await db.execute('''
          CREATE INDEX idx_vault_attachments_item
          ON vault_attachments(item_id, is_deleted)
        ''');

        await db.execute('''
          CREATE TABLE security_logs (
            id TEXT PRIMARY KEY,
            created_at TEXT NOT NULL,
            ciphertext TEXT NOT NULL,
            iv TEXT NOT NULL,
            mac TEXT NOT NULL
          )
        ''');
        await db.execute('''
          CREATE INDEX idx_security_logs_created
          ON security_logs(created_at DESC)
        ''');
      },
      onUpgrade: (db, oldVersion, newVersion) async {
        if (oldVersion < 2) {
          final cols = await db.rawQuery('PRAGMA table_info(vault_attachments)');
          final colNames = cols.map((c) => c['name']?.toString()).toSet();
          if (!colNames.contains('user_id')) {
            await db.execute(
              'ALTER TABLE vault_attachments ADD COLUMN user_id TEXT',
            );
          }
          if (!colNames.contains('is_deleted')) {
            await db.execute(
              'ALTER TABLE vault_attachments ADD COLUMN is_deleted INTEGER NOT NULL DEFAULT 0',
            );
          }
          if (!colNames.contains('dirty')) {
            await db.execute(
              'ALTER TABLE vault_attachments ADD COLUMN dirty INTEGER NOT NULL DEFAULT 0',
            );
          }
          if (!colNames.contains('updated_at')) {
            await db.execute(
              'ALTER TABLE vault_attachments ADD COLUMN updated_at TEXT',
            );
          }
        }
      },
    );

    await _migrateFromSharedPreferencesIfNeeded(db);
    _db = db;
    return db;
  }

  /// Guarded one-time macOS migration from legacy `sqflite_darwin` default (`~/Documents/multipad_vault.db`)
  /// to Application Support (`~/Library/Application Support/com.multipad.multipad/multipad_vault.db`).
  ///
  /// Never touches `~/Documents` if:
  /// - Migration flag `multipad_macos_db_migrated_v1` is already set, OR
  /// - User has no existing vault (`keyMasterSalt` is unset/empty), OR
  /// - Target database already exists in Application Support.
  @visibleForTesting
  static Future<bool> migrateLegacyMacOsDatabaseIfNeeded({
    required String targetDbPath,
    SharedPreferences? prefsOverride,
    Future<String> Function()? legacyDatabasesPathProvider,
  }) async {
    try {
      final prefs = prefsOverride ?? await SharedPreferences.getInstance();
      if (prefs.getBool(AppConstants.keyMacOsDbMigrated) == true) {
        return false;
      }

      final salt = prefs.getString(AppConstants.keyMasterSalt);
      final hasExistingVault = salt != null && salt.isNotEmpty;
      final targetFile = File(targetDbPath);

      if (!hasExistingVault || targetFile.existsSync()) {
        await prefs.setBool(AppConstants.keyMacOsDbMigrated, true);
        return false;
      }

      final legacyDirPath = legacyDatabasesPathProvider != null
          ? await legacyDatabasesPathProvider()
          : await getDatabasesPath();
      final legacyDbPath = p.join(legacyDirPath, 'multipad_vault.db');

      if (p.equals(legacyDbPath, targetDbPath)) {
        await prefs.setBool(AppConstants.keyMacOsDbMigrated, true);
        return false;
      }

      final legacyFile = File(legacyDbPath);
      if (!legacyFile.existsSync()) {
        await prefs.setBool(AppConstants.keyMacOsDbMigrated, true);
        return false;
      }

      final targetParent = targetFile.parent;
      if (!targetParent.existsSync()) {
        targetParent.createSync(recursive: true);
      }

      final tempPath = '$targetDbPath.migrating';
      final tempFile = File(tempPath);
      if (tempFile.existsSync()) {
        tempFile.deleteSync();
      }
      for (final suffix in const ['-wal', '-shm']) {
        final tempSidecar = File('$targetDbPath$suffix.migrating');
        if (tempSidecar.existsSync()) {
          tempSidecar.deleteSync();
        }
      }

      await legacyFile.copy(tempPath);

      final stagedSidecars = <String>[];
      for (final suffix in const ['-wal', '-shm']) {
        final legacySidecar = File('$legacyDbPath$suffix');
        if (legacySidecar.existsSync()) {
          final tempSidecarPath = '$targetDbPath$suffix.migrating';
          await legacySidecar.copy(tempSidecarPath);
          stagedSidecars.add(suffix);
        }
      }

      await tempFile.rename(targetDbPath);
      for (final suffix in stagedSidecars) {
        final tempSidecar = File('$targetDbPath$suffix.migrating');
        final targetSidecar = File('$targetDbPath$suffix');
        if (tempSidecar.existsSync() && !targetSidecar.existsSync()) {
          await tempSidecar.rename(targetSidecar.path);
        } else if (tempSidecar.existsSync()) {
          tempSidecar.deleteSync();
        }
      }
      await prefs.setBool(AppConstants.keyMacOsDbMigrated, true);
      return true;
    } catch (e) {
      debugPrint('macOS legacy DB migration warning: $e');
      try {
        for (final candidate in [
          '$targetDbPath.migrating',
          '$targetDbPath-wal.migrating',
          '$targetDbPath-shm.migrating',
        ]) {
          final f = File(candidate);
          if (f.existsSync()) {
            f.deleteSync();
          }
        }
        if (!File(targetDbPath).existsSync()) {
          for (final suffix in const ['-wal', '-shm']) {
            final orphan = File('$targetDbPath$suffix');
            if (orphan.existsSync()) {
              orphan.deleteSync();
            }
          }
        }
      } catch (_) {}
      // Only mark migrated on permanent macOS TCC denial (EPERM / Operation not permitted)
      // so we don't trigger repeated TCC prompts on every launch. Transient I/O or mid-copy
      // errors intentionally stay unmarked so migration cleanly retries on the next launch.
      final isTccPermissionDenied = e is FileSystemException &&
          (e.osError?.errorCode == 1 ||
              e.message.toLowerCase().contains('operation not permitted'));
      if (isTccPermissionDenied) {
        try {
          final prefs = prefsOverride ?? await SharedPreferences.getInstance();
          await prefs.setBool(AppConstants.keyMacOsDbMigrated, true);
        } catch (_) {}
      }
      return false;
    }
  }

  static Future<void> _migrateFromSharedPreferencesIfNeeded(Database db) async {
    if (_testDbPathOverride != null) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final alreadyMigrated =
          prefs.getBool(AppConstants.keySqliteMigrated) ?? false;
      if (alreadyMigrated) return;

      final jsonStr = prefs.getString(AppConstants.keyOfflineItems);
      if (jsonStr != null && jsonStr.isNotEmpty) {
        final decoded = jsonDecode(jsonStr) as List<dynamic>;
        await db.transaction((txn) async {
          for (final raw in decoded) {
            if (raw is! Map) continue;
            final map = Map<String, dynamic>.from(raw);
            final id = map['id']?.toString() ?? '';
            if (id.isEmpty) continue;
            await txn.insert(
              'vault_items',
              {
                'id': id,
                'user_id': map['user_id']?.toString(),
                'item_type': map['item_type']?.toString() ?? 'note',
                'encrypted_payload': map['encrypted_payload']?.toString() ?? '',
                'iv': map['iv']?.toString() ?? '',
                'mac': map['mac']?.toString() ?? '',
                'is_deleted': (map['is_deleted'] == true || map['is_deleted'] == 1)
                    ? 1
                    : 0,
                'client_updated_at':
                    map['client_updated_at']?.toString() ??
                        DateTime.now().toUtc().toIso8601String(),
                'dirty': 0,
                'base_hash': null,
              },
              conflictAlgorithm: ConflictAlgorithm.ignore,
            );
          }
        });
        await prefs.remove(AppConstants.keyOfflineItems);
      }
      await prefs.setBool(AppConstants.keySqliteMigrated, true);
    } catch (e) {
      debugPrint('Legacy offline migration warning: $e');
    }
  }
}
