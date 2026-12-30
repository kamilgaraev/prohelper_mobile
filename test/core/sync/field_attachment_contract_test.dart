import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prohelpers_mobile/core/sync/field_attachment_contract.dart';
import 'package:prohelpers_mobile/core/sync/queued_sync_operation.dart';
import 'package:prohelpers_mobile/core/sync/sync_queue_draft.dart';

void main() {
  group('Нулевой приход с фото и паспортом', () {
    final operation = QueuedSyncOperation.fromDraft(
      const SyncQueueDraft(
        moduleSlug: 'warehouse',
        operationType: 'create_receipt',
        method: 'POST',
        endpoint: '/warehouse/operations/receipt',
        payload: {'quantity': '0.000'},
        attachments: [
          SyncAttachmentRef(field: 'photos[]', path: 'first.jpg'),
          SyncAttachmentRef(field: 'photos[]', path: 'second.jpg'),
          SyncAttachmentRef(
            field: 'incoming_control[files][0][file]',
            path: 'passport.pdf',
          ),
        ],
      ),
      createdAt: DateTime.utc(2026, 12, 29),
    );
    String hash(String content) =>
        sha256.convert(utf8.encode(content)).toString();
    final firstHash = hash('first photo');
    final secondHash = hash('second photo');
    final passportHash = hash('passport');
    const firstId = 'c0e129b9-c556-46db-af33-e1b184fb831e';
    const secondId = 'f7935277-2e4c-40b5-a5d1-07624466ee52';
    const passportId = '41ac0ab5-b3b9-459e-aba9-22c88127c4c6';

    Map<String, String> attachment(String id, String hash, String kind) => {
      'id': id,
      'content_hash': hash,
      'kind': kind,
    };
    final passport = attachment(passportId, passportHash, 'quality_document');
    final first = attachment(firstId, firstHash, 'inspection_photo');
    final second = attachment(secondId, secondHash, 'inspection_photo');
    bool confirms(
      List<Map<String, String>>? attachments, {
      List<String>? sentHashes,
    }) => confirmsWarehouseReceipt(operation, 200, {
      'success': true,
      'data': {
        'movement': null,
        'movement_id': null,
        'incoming_control_id': 11,
        'incoming_control': {
          'id': 11,
          if (attachments != null) 'attachments': attachments,
        },
      },
    }, sentHashes ?? [firstHash, secondHash, passportHash]);

    test('подтверждает файлы внутри ВК в серверном порядке', () {
      expect(confirms([passport, first, second]), isTrue);
    });

    test('требует SHA-256 каждого из трёх файлов', () {
      expect(confirms([passport, first]), isFalse);
      expect(confirms([first, second]), isFalse);
      expect(
        confirms([
          passport,
          first,
          attachment(secondId, hash('different photo'), 'inspection_photo'),
        ]),
        isFalse,
      );
    });

    test('для одинаковых фото требует разные ID', () {
      final hashes = [firstHash, firstHash, passportHash];
      final sameBytes = attachment(secondId, firstHash, 'inspection_photo');
      expect(
        confirms([passport, first, sameBytes], sentHashes: hashes),
        isTrue,
      );
      expect(confirms([passport, first, first], sentHashes: hashes), isFalse);
    });

    test('отвергает старый ответ без списка вложений', () {
      expect(confirms(null), isFalse);
    });
  });
}
