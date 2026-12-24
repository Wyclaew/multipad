import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:sqflite/sqflite.dart';
import 'database_service.dart';

class OfflineStorageService {
  // Asynchronous queue lock to serialize read-modify-write operations cleanly
  static Future<void> _lock = Future.value();

  @visibleForTesting
  static void resetLockForTesting() {
    _lock = Future.value();
  }

  static Future<T> _sync<T>(Future<T> Function() computation) {
    final completer = Completer<T>();
    _lock = _lock.then((_) async {
      try {
        final result = await computation();
        completer.complete(result);
      } catch (e, st) {
        completer.completeError(e, st);
      }
    });
    return completer.future;
  }

  static Map<String, dynamic> _rowToMap(Map<String, Object?> row) {
    return {
      'id': row['id'] as String,
      if (row['user_id'] != null) 'user_id': row['user_id'] as String,
      'item_type': row['item_type'] as String,
      'encrypted_payload': row['encrypted_payload'] as String,
      'iv': row['iv'] as String,
      'mac': row['mac'] as String,
      'is_deleted': (row['is_deleted'] as int? ?? 0) == 1,
      'client_updated_at': row['client_updated_at'] as String,
      'dirty': (row['dirty'] as int? ?? 0) == 1,
      'base_hash': row['base_hash'] as String?,
    };
  }

  /// Loads all locally cached encrypted items from indexed SQLite storage.
  static Future<List<Map<String, dynamic>>> loadLocalItems() async {
    return _sync(() async {
      final db = await DatabaseService.database;
      final rows = await db.query(
        'vault_items',
        orderBy: 'client_updated_at DESC',
      );
      return rows.map(_rowToMap).toList();
    });
  }

  /// Loads a single locally cached encrypted item by [id] using primary key lookup.
  static Future<Map<String, dynamic>?> loadLocalItemById(String id) async {
    if (id.isEmpty) return null;
    return _sync(() async {
      final db = await DatabaseService.database;
      final rows = await db.query(
        'vault_items',
        where: 'id = ?',
        whereArgs: [id],
        limit: 1,
      );
      if (rows.isEmpty) return null;
      return _rowToMap(rows.first);
    });
  }

  /// Applies a batch of sync upserts, markSynced updates, and removals in a single SQLite transaction.
  static Future<void> applySyncBatch({
    List<({Map<String, dynamic> itemMap, bool dirty, String? baseHash})>
        upserts = const [],
    List<({String id, String baseHash})> markSynced = const [],
    List<String> removeIds = const [],
  }) async {
    if (upserts.isEmpty && markSynced.isEmpty && removeIds.isEmpty) return;
    return _sync(() async {
      final db = await DatabaseService.database;
      final nowIso = DateTime.now().toUtc().toIso8601String();
      await db.transaction((txn) async {
        final batch = txn.batch();
        for (final entry in upserts) {
          final itemMap = entry.itemMap;
          final id = itemMap['id']?.toString() ?? '';
          if (id.isEmpty) continue;
          batch.insert(
            'vault_items',
            {
              'id': id,
              'user_id': itemMap['user_id']?.toString(),
              'item_type': itemMap['item_type']?.toString() ?? 'note',
              'encrypted_payload':
                  itemMap['encrypted_payload']?.toString() ?? '',
              'iv': itemMap['iv']?.toString() ?? '',
              'mac': itemMap['mac']?.toString() ?? '',
              'is_deleted': (itemMap['is_deleted'] == true ||
                      itemMap['is_deleted'] == 1)
                  ? 1
                  : 0,
              'client_updated_at':
                  itemMap['client_updated_at']?.toString() ?? nowIso,
              'dirty': entry.dirty ? 1 : 0,
              'base_hash': entry.baseHash,
            },
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
        }
        for (final entry in markSynced) {
          if (entry.id.isEmpty) continue;
          batch.update(
            'vault_items',
            {'dirty': 0, 'base_hash': entry.baseHash},
            where: 'id = ?',
            whereArgs: [entry.id],
          );
        }
        for (final id in removeIds) {
          if (id.isEmpty) continue;
          batch.delete('vault_items', where: 'id = ?', whereArgs: [id]);
        }
        await batch.commit(noResult: true);
      });
    });
  }

  /// Saves or updates a single encrypted item in SQLite atomically.
  static Future<void> upsertLocalItem(
    Map<String, dynamic> itemMap, {
    bool dirty = false,
    String? baseHash,
    bool preserveExistingBaseHash = false,
  }) async {
    return _sync(() async {
      final db = await DatabaseService.database;
      final id = itemMap['id']?.toString() ?? '';
      if (id.isEmpty) return;

      String? effectiveBaseHash = baseHash;
      if (preserveExistingBaseHash && effectiveBaseHash == null) {
        final existing = await db.query(
          'vault_items',
          columns: ['base_hash'],
          where: 'id = ?',
          whereArgs: [id],
          limit: 1,
        );
        if (existing.isNotEmpty) {
          effectiveBaseHash = existing.first['base_hash'] as String?;
        }
      }

      await db.insert(
        'vault_items',
        {
          'id': id,
          'user_id': itemMap['user_id']?.toString(),
          'item_type': itemMap['item_type']?.toString() ?? 'note',
          'encrypted_payload': itemMap['encrypted_payload']?.toString() ?? '',
          'iv': itemMap['iv']?.toString() ?? '',
          'mac': itemMap['mac']?.toString() ?? '',
          'is_deleted':
              (itemMap['is_deleted'] == true || itemMap['is_deleted'] == 1)
                  ? 1
                  : 0,
          'client_updated_at': itemMap['client_updated_at']?.toString() ??
              DateTime.now().toUtc().toIso8601String(),
          'dirty': dirty ? 1 : 0,
          'base_hash': effectiveBaseHash,
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    });
  }

  /// Marks an item clean once synced to cloud and updates its known clean [baseHash].
  static Future<void> markItemSynced(String id, String baseHash) async {
    return _sync(() async {
      final db = await DatabaseService.database;
      await db.update(
        'vault_items',
        {'dirty': 0, 'base_hash': baseHash},
        where: 'id = ?',
        whereArgs: [id],
      );
    });
  }

  /// Removes an item from SQLite cache atomically.
  static Future<void> removeLocalItem(String id) async {
    return _sync(() async {
      final db = await DatabaseService.database;
      await db.delete('vault_items', where: 'id = ?', whereArgs: [id]);
    });
  }

  /// Saves the complete list of encrypted items to SQLite atomically.
  static Future<void> saveAllItems(List<Map<String, dynamic>> items) async {
    return _sync(() async {
      final db = await DatabaseService.database;
      await db.transaction((txn) async {
        await txn.delete('vault_items');
        for (final itemMap in items) {
          final id = itemMap['id']?.toString() ?? '';
          if (id.isEmpty) continue;
          await txn.insert(
            'vault_items',
            {
              'id': id,
              'user_id': itemMap['user_id']?.toString(),
              'item_type': itemMap['item_type']?.toString() ?? 'note',
              'encrypted_payload':
                  itemMap['encrypted_payload']?.toString() ?? '',
              'iv': itemMap['iv']?.toString() ?? '',
              'mac': itemMap['mac']?.toString() ?? '',
              'is_deleted':
                  (itemMap['is_deleted'] == true || itemMap['is_deleted'] == 1)
                      ? 1
                      : 0,
              'client_updated_at': itemMap['client_updated_at']?.toString() ??
                  DateTime.now().toUtc().toIso8601String(),
              'dirty':
                  (itemMap['dirty'] == true || itemMap['dirty'] == 1) ? 1 : 0,
              'base_hash': itemMap['base_hash']?.toString(),
            },
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
        }
      });
    });
  }

  // --- Encrypted File Attachments in SQLite ---

  static Map<String, dynamic> _attachmentRowToMap(Map<String, Object?> row) {
    return {
      'id': row['id'] as String,
      if (row['user_id'] != null) 'user_id': row['user_id'] as String,
      'item_id': row['item_id'] as String,
      'file_name': row['file_name'] as String,
      'mime_type': row['mime_type'] as String,
      'size_bytes': (row['size_bytes'] as num?)?.toInt() ?? 0,
      'sha256': row['sha256'] as String,
      'ciphertext': row['ciphertext'] as String,
      'iv': row['iv'] as String,
      'mac': row['mac'] as String,
      'is_deleted': (row['is_deleted'] as int? ?? 0) == 1,
      'dirty': (row['dirty'] as int? ?? 0) == 1,
      'created_at': row['created_at'] as String,
      if (row['updated_at'] != null) 'updated_at': row['updated_at'] as String,
    };
  }

  static Future<void> upsertAttachment(
    Map<String, dynamic> attachment, {
    bool? dirty,
    bool? isDeleted,
  }) async {
    return _sync(() async {
      final db = await DatabaseService.database;
      final effectiveDirty =
          dirty ?? (attachment['dirty'] == true || attachment['dirty'] == 1);
      final effectiveDeleted = isDeleted ??
          (attachment['is_deleted'] == true || attachment['is_deleted'] == 1);
      final nowIso = DateTime.now().toUtc().toIso8601String();
      await db.insert(
        'vault_attachments',
        {
          'id': attachment['id'] as String,
          'user_id': attachment['user_id']?.toString(),
          'item_id': attachment['item_id'] as String,
          'file_name': attachment['file_name'] as String,
          'mime_type': attachment['mime_type'] as String,
          'size_bytes': (attachment['size_bytes'] as num?)?.toInt() ?? 0,
          'sha256': attachment['sha256'] as String,
          'ciphertext': attachment['ciphertext'] as String,
          'iv': attachment['iv'] as String,
          'mac': attachment['mac'] as String,
          'is_deleted': effectiveDeleted ? 1 : 0,
          'dirty': effectiveDirty ? 1 : 0,
          'created_at': attachment['created_at']?.toString() ?? nowIso,
          'updated_at': attachment['updated_at']?.toString() ?? nowIso,
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    });
  }

  static Future<Map<String, dynamic>?> loadAttachmentById(String id) async {
    return _sync(() async {
      final db = await DatabaseService.database;
      final rows = await db.query(
        'vault_attachments',
        where: 'id = ? AND is_deleted = 0',
        whereArgs: [id],
        limit: 1,
      );
      if (rows.isEmpty) return null;
      return _attachmentRowToMap(rows.first);
    });
  }

  /// Loads a single attachment row by [id], including soft-deleted tombstones (for Realtime dirty-check).
  static Future<Map<String, dynamic>?> loadAttachmentRowIncludingDeleted(
    String id,
  ) async {
    return _sync(() async {
      final db = await DatabaseService.database;
      final rows = await db.query(
        'vault_attachments',
        where: 'id = ?',
        whereArgs: [id],
        limit: 1,
      );
      if (rows.isEmpty) return null;
      return _attachmentRowToMap(rows.first);
    });
  }

  static Future<List<Map<String, dynamic>>> loadAttachmentsForItem(
    String itemId,
  ) async {
    return _sync(() async {
      final db = await DatabaseService.database;
      final rows = await db.query(
        'vault_attachments',
        where: 'item_id = ? AND is_deleted = 0',
        whereArgs: [itemId],
        orderBy: 'created_at ASC',
      );
      return rows.map(_attachmentRowToMap).toList();
    });
  }

  static Future<List<Map<String, dynamic>>> loadAllAttachments({
    bool includeDeleted = false,
  }) async {
    return _sync(() async {
      final db = await DatabaseService.database;
      final rows = await db.query(
        'vault_attachments',
        where: includeDeleted ? null : 'is_deleted = 0',
        orderBy: 'created_at ASC',
      );
      return rows.map(_attachmentRowToMap).toList();
    });
  }

  /// Loads attachment metadata only (omitting large ciphertext blobs) for lightweight sync diffing.
  static Future<List<Map<String, dynamic>>> loadAllAttachmentMetadata({
    bool includeDeleted = false,
  }) async {
    return _sync(() async {
      final db = await DatabaseService.database;
      final whereClause = includeDeleted ? '' : 'WHERE is_deleted = 0';
      final rows = await db.rawQuery('''
        SELECT id, user_id, item_id, file_name, mime_type, size_bytes, sha256,
               is_deleted, dirty, created_at, updated_at,
               CASE WHEN length(ciphertext) > 0 THEN 1 ELSE 0 END AS has_ciphertext
        FROM vault_attachments
        $whereClause
        ORDER BY created_at ASC
      ''');
      return rows
          .map(
            (row) => {
              'id': row['id'] as String,
              if (row['user_id'] != null) 'user_id': row['user_id'] as String,
              'item_id': row['item_id'] as String,
              'file_name': row['file_name'] as String,
              'mime_type': row['mime_type'] as String,
              'size_bytes': (row['size_bytes'] as num?)?.toInt() ?? 0,
              'sha256': row['sha256'] as String,
              'is_deleted': (row['is_deleted'] as int? ?? 0) == 1,
              'dirty': (row['dirty'] as int? ?? 0) == 1,
              'created_at': row['created_at'] as String,
              if (row['updated_at'] != null)
                'updated_at': row['updated_at'] as String,
              'has_ciphertext': (row['has_ciphertext'] as int? ?? 0) == 1,
            },
          )
          .toList();
    });
  }

  static Future<void> markAttachmentSynced(String id) async {
    return _sync(() async {
      final db = await DatabaseService.database;
      await db.update(
        'vault_attachments',
        {'dirty': 0},
        where: 'id = ?',
        whereArgs: [id],
      );
    });
  }

  static Future<void> markAttachmentDeletedLocally(String id) async {
    return _sync(() async {
      final db = await DatabaseService.database;
      await db.update(
        'vault_attachments',
        {
          'is_deleted': 1,
          'dirty': 1,
          'updated_at': DateTime.now().toUtc().toIso8601String(),
        },
        where: 'id = ?',
        whereArgs: [id],
      );
    });
  }

  static Future<void> markAttachmentsDeletedForItemLocally(
    String itemId,
  ) async {
    return _sync(() async {
      final db = await DatabaseService.database;
      await db.update(
        'vault_attachments',
        {
          'is_deleted': 1,
          'dirty': 1,
          'updated_at': DateTime.now().toUtc().toIso8601String(),
        },
        where: 'item_id = ?',
        whereArgs: [itemId],
      );
    });
  }

  static Future<void> deleteAttachment(String id) async {
    return _sync(() async {
      final db = await DatabaseService.database;
      await db.delete('vault_attachments', where: 'id = ?', whereArgs: [id]);
    });
  }

  static Future<void> deleteAttachmentsForItem(String itemId) async {
    return _sync(() async {
      final db = await DatabaseService.database;
      await db.delete(
        'vault_attachments',
        where: 'item_id = ?',
        whereArgs: [itemId],
      );
    });
  }

  /// Atomically commits re-encrypted items and attachments inside a single SQLite transaction.
  /// If any insert or constraint fails, SQLite rolls back all mutations completely.
  static Future<void> applyAtomicRekey({
    required List<Map<String, dynamic>> items,
    required List<Map<String, dynamic>> attachments,
  }) async {
    return _sync(() async {
      final db = await DatabaseService.database;
      final nowIso = DateTime.now().toUtc().toIso8601String();
      await db.transaction((txn) async {
        await txn.delete('vault_items');
        for (final itemMap in items) {
          final id = itemMap['id']?.toString() ?? '';
          if (id.isEmpty) {
            throw StateError('Invalid item id during atomic rekey.');
          }
          await txn.insert(
            'vault_items',
            {
              'id': id,
              'user_id': itemMap['user_id']?.toString(),
              'item_type': itemMap['item_type']?.toString() ?? 'note',
              'encrypted_payload':
                  itemMap['encrypted_payload']?.toString() ?? '',
              'iv': itemMap['iv']?.toString() ?? '',
              'mac': itemMap['mac']?.toString() ?? '',
              'is_deleted':
                  (itemMap['is_deleted'] == true || itemMap['is_deleted'] == 1)
                      ? 1
                      : 0,
              'client_updated_at': itemMap['client_updated_at']?.toString() ??
                  nowIso,
              'dirty':
                  (itemMap['dirty'] == true || itemMap['dirty'] == 1) ? 1 : 0,
              'base_hash': itemMap['base_hash']?.toString(),
            },
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
        }

        for (final att in attachments) {
          final attId = att['id']?.toString() ?? '';
          final itemId = att['item_id']?.toString() ?? '';
          final rawCiphertext = att['ciphertext'];
          final ciphertext = rawCiphertext?.toString() ?? '';
          final iv = att['iv']?.toString() ?? '';
          final mac = att['mac']?.toString() ?? '';
          if (attId.isEmpty ||
              itemId.isEmpty ||
              rawCiphertext == null ||
              iv.isEmpty ||
              mac.isEmpty) {
            throw StateError('Invalid attachment payload during atomic rekey.');
          }
          await txn.insert(
            'vault_attachments',
            {
              'id': attId,
              'user_id': att['user_id']?.toString(),
              'item_id': itemId,
              'file_name': att['file_name'] as String,
              'mime_type': att['mime_type'] as String,
              'size_bytes': (att['size_bytes'] as num?)?.toInt() ?? 0,
              'sha256': att['sha256'] as String,
              'ciphertext': ciphertext,
              'iv': iv,
              'mac': mac,
              'is_deleted':
                  (att['is_deleted'] == true || att['is_deleted'] == 1) ? 1 : 0,
              'dirty': (att['dirty'] == false || att['dirty'] == 0) ? 0 : 1,
              'created_at': att['created_at']?.toString() ?? nowIso,
              'updated_at': att['updated_at']?.toString() ?? nowIso,
            },
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
        }
      });
    });
  }

  /// Clears local SQLite vault & attachment caches (used on logout).
  static Future<void> clearLocal() async {
    return _sync(() async {
      final db = await DatabaseService.database;
      await db.transaction((txn) async {
        await txn.delete('vault_items');
        await txn.delete('vault_attachments');
      });
    });
  }
}
