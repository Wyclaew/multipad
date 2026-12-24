import 'dart:convert';
import 'dart:typed_data';
import 'package:uuid/uuid.dart';
import '../models/vault_item.dart';
import 'crypto_service.dart';
import 'offline_storage_service.dart';

class BackupService {
  static const Uuid _uuid = Uuid();
  final CryptoService _cryptoService;

  BackupService(this._cryptoService);

  /// Exports vault items (including folders, custom fields, Wi-Fi, identity, license,
  /// revisions, and portable attachment payloads) as a v4 Argon2id + AES-256-GCM (AAD-bound) backup.
  ///
  /// When [vaultMasterKey] is supplied, encrypted attachment rows are decrypted with the current
  /// vault key and embedded inside the backup's own AES-256-GCM-encrypted envelope as portable
  /// payloads so they remain readable after a master password change or import into a new vault.
  Future<String> exportEncryptedBackup({
    required List<VaultItem> items,
    required String backupPassword,
    bool useArgon2id = true,
    List<int>? vaultMasterKey,
    List<Map<String, dynamic>>? attachmentsOverride,
  }) async {
    final salt = _cryptoService.generateSalt(useArgon2id: useArgon2id);
    List<int>? backupKey;

    try {
      backupKey = await _cryptoService.deriveMasterKey(backupPassword, salt);

      final itemsJson = items.map((item) {
        final plainMap = jsonDecode(item.toPlainJson()) as Map<String, dynamic>;
        return {
          'id': item.id,
          'type': item.type.storageKey,
          'isDeleted': item.isDeleted,
          'clientUpdatedAt': item.clientUpdatedAt.toIso8601String(),
          ...plainMap,
        };
      }).toList();

      final List<Map<String, dynamic>> rawAttachmentRows = [];
      if (attachmentsOverride != null) {
        for (final row in attachmentsOverride) {
          rawAttachmentRows.add(Map<String, dynamic>.from(row));
        }
      } else {
        final seenIds = <String>{};
        for (final item in items) {
          if (item.attachments.isEmpty) continue;
          try {
            final rows =
                await OfflineStorageService.loadAttachmentsForItem(item.id);
            for (final row in rows) {
              final attId = row['id']?.toString() ?? '';
              if (attId.isNotEmpty && seenIds.add(attId)) {
                rawAttachmentRows.add(row);
              }
            }
          } catch (_) {
            // Pure unit tests without initialized SQLite degrade cleanly.
          }
        }
      }

      final List<Map<String, dynamic>> attachmentRows = [];
      for (final row in rawAttachmentRows) {
        if (vaultMasterKey != null &&
            row['ciphertext'] != null &&
            (row['iv']?.toString().isNotEmpty ?? false) &&
            (row['mac']?.toString().isNotEmpty ?? false)) {
          final attId = row['id']?.toString() ?? '';
          final itemId = row['item_id']?.toString() ?? '';
          Uint8List? plainBytes;
          try {
            if (attId.isNotEmpty && itemId.isNotEmpty) {
              try {
                plainBytes = await _cryptoService.decryptBytes(
                  ciphertextBase64: row['ciphertext'] as String,
                  ivBase64: row['iv'] as String,
                  macBase64: row['mac'] as String,
                  masterKey: vaultMasterKey,
                  aad: CryptoService.vaultAttachmentAad(attId, itemId),
                );
              } catch (_) {
                // Backward compatibility for legacy no-AAD attachments
              }
            }
            plainBytes ??= await _cryptoService.decryptBytes(
              ciphertextBase64: row['ciphertext'] as String,
              ivBase64: row['iv'] as String,
              macBase64: row['mac'] as String,
              masterKey: vaultMasterKey,
            );
            final digest = CryptoService.sha256HexBytes(plainBytes);
            attachmentRows.add({
              'id': attId,
              'item_id': itemId,
              'encoding': 'portable_v1',
              'plaintext_b64': base64Encode(plainBytes),
              'size_bytes': plainBytes.length,
              'sha256': digest,
              'created_at':
                  row['created_at']?.toString() ??
                  DateTime.now().toUtc().toIso8601String(),
            });
            continue;
          } catch (_) {
            // Fall through to preserving raw row if key did not match
          } finally {
            CryptoService.wipe(plainBytes);
          }
        }
        attachmentRows.add(row);
      }

      final plainText = jsonEncode({
        'version': 4,
        'createdAt': DateTime.now().toUtc().toIso8601String(),
        'itemCount': items.length,
        'attachmentCount': attachmentRows.length,
        'items': itemsJson,
        'attachments': attachmentRows,
      });

      final encrypted = await _cryptoService.encryptData(
        plainText,
        backupKey,
        aad: CryptoService.backupAad(4, salt),
      );

      final backupPackage = {
        'format': 'multipad_backup_e2ee',
        'version': 4,
        'salt': salt,
        'iv': encrypted.iv,
        'mac': encrypted.mac,
        'data': encrypted.ciphertext,
      };

      return jsonEncode(backupPackage);
    } finally {
      CryptoService.wipe(backupKey);
    }
  }

  /// Imports and decrypts a backup package (supports v1/v2 PBKDF2, v3 Argon2id, and v4 with AAD + portable attachments).
  ///
  /// Pass [vaultMasterKey] so portable backup attachments are re-encrypted with the destination
  /// vault's Master Key (and AAD) instead of staying bound to the source vault key.
  Future<List<VaultItem>> importEncryptedBackup({
    required String backupString,
    required String backupPassword,
    List<int>? vaultMasterKey,
    bool restoreAttachmentsToLocalStorage = true,
  }) async {
    final Map<String, dynamic> package = jsonDecode(backupString);
    if (package['format'] != 'multipad_backup_e2ee') {
      throw Exception('Geçersiz MultiPad yedek dosyası biçimi.');
    }

    final version = (package['version'] as num?)?.toInt() ?? 1;
    final salt = package['salt'] as String;
    final iv = package['iv'] as String;
    final mac = package['mac'] as String;
    final data = package['data'] as String;

    List<int>? backupKey;
    try {
      backupKey = await _cryptoService.deriveMasterKey(backupPassword, salt);

      String decryptedPlain;
      try {
        decryptedPlain = await _cryptoService.decryptData(
          ciphertextBase64: data,
          ivBase64: iv,
          macBase64: mac,
          masterKey: backupKey,
          aad: CryptoService.backupAad(version, salt),
        );
      } catch (_) {
        // Backward compatibility for legacy pre-AAD v1-v4 backups
        decryptedPlain = await _cryptoService.decryptData(
          ciphertextBase64: data,
          ivBase64: iv,
          macBase64: mac,
          masterKey: backupKey,
        );
      }

      final Map<String, dynamic> content = jsonDecode(decryptedPlain);
      final List<dynamic> itemsList = content['items'] as List<dynamic>;

      // Assign valid UUID v4 for missing or legacy invalid 'imported_N' IDs
      final idRemap = <String, String>{};
      final rawItems = <Map<String, dynamic>>[];
      for (final itemMap in itemsList) {
        final m = Map<String, dynamic>.from(itemMap as Map);
        final rawId = (m['id'] as String? ?? '').trim();
        final isLegacyInvalid =
            rawId.isEmpty || RegExp(r'^imported_\d+$').hasMatch(rawId);
        final resolvedId = isLegacyInvalid ? _uuid.v4() : rawId;
        if (rawId.isNotEmpty && rawId != resolvedId) {
          idRemap[rawId] = resolvedId;
        }
        m['_resolved_id'] = resolvedId;
        rawItems.add(m);
      }

      final List<VaultItem> result = [];
      for (final m in rawItems) {
        final id = m.remove('_resolved_id') as String;
        final rawFolderId = m['folderId'] as String?;
        if (rawFolderId != null && idRemap.containsKey(rawFolderId)) {
          m['folderId'] = idRemap[rawFolderId];
        }
        final type = VaultItem.typeFromString(m['type'] as String? ?? 'note');
        final isDeleted = m['isDeleted'] as bool? ?? false;
        final updatedAt = m['clientUpdatedAt'] != null
            ? (DateTime.tryParse(m['clientUpdatedAt'] as String) ??
                DateTime.now().toUtc())
            : DateTime.now().toUtc();

        result.add(
          VaultItem.fromDecryptedJson(
            id: id,
            type: type,
            decryptedPayload: m,
            isDeleted: isDeleted,
            clientUpdatedAt: updatedAt,
          ),
        );
      }

      if (restoreAttachmentsToLocalStorage && content['attachments'] is List) {
        final attachmentsList = content['attachments'] as List<dynamic>;
        for (final rawAtt in attachmentsList) {
          if (rawAtt is! Map) continue;
          final att = Map<String, dynamic>.from(rawAtt);
          final id = att['id']?.toString() ?? '';
          final rawItemId = att['item_id']?.toString() ?? '';
          final itemId = idRemap[rawItemId] ?? rawItemId;
          if (id.isEmpty || itemId.isEmpty) continue;

          if (att['encoding'] == 'portable_v1' && att['plaintext_b64'] is String) {
            if (vaultMasterKey == null) {
              throw Exception(
                'Taşınabilir dosya eklerini geri yüklemek için aktif kasa anahtarı gereklidir.',
              );
            }
            final plainBytes = base64Decode(att['plaintext_b64'] as String);
            try {
              final reEnc = await _cryptoService.encryptBytes(
                plainBytes,
                vaultMasterKey,
                aad: CryptoService.vaultAttachmentAad(id, itemId),
              );
              final digest = CryptoService.sha256HexBytes(plainBytes);
              final keyedDigest = CryptoService.hmacSha256Hex(
                vaultMasterKey,
                'multipad:att_digest:v1:$id:$digest',
              );
              final nowIso = DateTime.now().toUtc().toIso8601String();
              await OfflineStorageService.upsertAttachment(
                {
                  'id': id,
                  'item_id': itemId,
                  'file_name': 'encrypted',
                  'mime_type': 'application/octet-stream',
                  'size_bytes': 0,
                  'sha256': keyedDigest,
                  'ciphertext': reEnc.ciphertext,
                  'iv': reEnc.iv,
                  'mac': reEnc.mac,
                  'is_deleted': false,
                  'created_at': att['created_at']?.toString() ?? nowIso,
                  'updated_at': nowIso,
                },
                dirty: true,
              );
            } finally {
              CryptoService.wipe(plainBytes);
            }
            continue;
          }

          final rawCiphertext = att['ciphertext'];
          final attIv = att['iv']?.toString() ?? '';
          final attMac = att['mac']?.toString() ?? '';
          if (rawCiphertext == null || attIv.isEmpty || attMac.isEmpty) {
            continue;
          }
          att['item_id'] = itemId;
          await OfflineStorageService.upsertAttachment(att, dirty: true);
        }
      }

      return result;
    } finally {
      CryptoService.wipe(backupKey);
    }
  }
}
