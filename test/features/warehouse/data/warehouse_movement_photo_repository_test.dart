import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:isar/isar.dart';
import 'package:prohelpers_mobile/core/network/api_exception.dart';
import 'package:prohelpers_mobile/core/sync/queued_sync_operation.dart';
import 'package:prohelpers_mobile/core/sync/sync_queue_draft.dart';
import 'package:prohelpers_mobile/core/sync/sync_queue_service.dart';
import 'package:prohelpers_mobile/core/sync/sync_queue_store.dart';
import 'package:prohelpers_mobile/features/warehouse/data/warehouse_repository.dart';

void main() {
  late _Fixture fixture;

  setUp(() async => fixture = await _Fixture.create());
  tearDown(() async {
    await for (final file in fixture.directory.list()) {
      await file.delete();
    }
    await fixture.directory.delete();
  });

  test('replays the same key, ordered names and bytes after a restart', () async {
    final paths = await fixture.createPhotos(4);
    fixture.adapter.loseNextPost = true;
    await expectLater(
      fixture.repository.uploadMovementPhotos(15, paths),
      throwsA(isA<SyncQueuedException>()),
    );

    final saved = (await fixture.store.all()).single;
    expect(saved.status, SyncOperationStatuses.queued);
    final key = saved.payload['idempotency_key'];
    expect(
      key,
      matches(
        RegExp(
          r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
        ),
      ),
    );
    expect(saved.attachments.map((file) => file.encrypted), everyElement(true));
    for (final path in paths) {
      await File(path).delete();
    }

    expect((await fixture.newQueue().retryQueuedOperations()).successCount, 1);
    final [first, replay] = fixture.adapter.sent;
    expect(first.key, key);
    expect(replay.key, key);
    expect(first.path, '/warehouse/movements/15/photos/idempotent');
    expect(replay.path, first.path);
    expect(first.names, paths.map((path) => File(path).uri.pathSegments.last));
    expect(replay.names, first.names);
    for (var index = 1; index <= paths.length; index++) {
      expect(first.bodyBytes, contains('photo-$index'));
    }
    expect(replay.bodyBytes, first.bodyBytes);
    expect(fixture.adapter.applied, 1);
    expect(await fixture.store.all(), isEmpty);
    expect(
      saved.attachments.map((file) => File(file.path).existsSync()),
      everyElement(false),
    );
  });

  test(
    'recovers sending state after restart in original organization only',
    () async {
      final paths = await fixture.createPhotos(1);
      fixture.adapter.loseNextPost = true;
      await expectLater(
        fixture.repository.uploadMovementPhotos(15, paths),
        throwsA(isA<SyncQueuedException>()),
      );
      final saved = (await fixture.store.all()).single;
      saved
        ..status = SyncOperationStatuses.sending
        ..nextAttemptAt = null;
      await fixture.store.put(saved);
      fixture.scope = '1:8:session';
      await fixture.newQueue().retryQueuedOperations();
      expect(fixture.adapter.methods, ['GET', 'POST']);
      fixture.scope = _originalScope;
      expect(
        (await fixture.newQueue().retryQueuedOperations()).successCount,
        1,
      );
      expect(fixture.adapter.methods, ['GET', 'POST', 'GET', 'POST']);
    },
  );

  test('holds the saved photo for review after an upload 401', () async {
    final paths = await fixture.createPhotos(1);
    fixture.adapter.unauthorizedPost = true;
    await expectLater(
      fixture.repository.uploadMovementPhotos(15, paths),
      throwsA(_requiresReview),
    );

    final saved = (await fixture.store.all()).single;
    expect(saved.status, SyncOperationStatuses.conflict);
    expect(saved.lastBusinessError, SyncQueueMessages.unknownOutcome);
    expect(saved.nextAttemptAt, isNull);
    expect(saved.payload['queue_scope'], _originalScope);
    expect(await File(saved.attachments.single.path).exists(), isTrue);

    await fixture.newQueue().retryQueuedOperations();
    fixture.scope = '1:8:session';
    await fixture.newQueue().retryQueuedOperations();
    expect(fixture.adapter.methods, ['GET', 'POST']);
    expect((await fixture.store.all()).single.id, saved.id);
  });

  test(
    'accepts a legacy first success and holds a lost legacy outcome',
    () async {
      fixture.adapter.supportsReplay = false;
      final paths = await fixture.createPhotos(1);
      expect(
        (await fixture.repository.uploadMovementPhotos(15, paths)).single.id,
        100,
      );
      fixture.adapter.loseNextPost = true;
      await expectLater(
        fixture.repository.uploadMovementPhotos(15, paths),
        throwsA(_requiresReview),
      );
      fixture.adapter.supportsReplay = true;
      expect(
        (await fixture.newQueue().retryQueuedOperations()).blockedCount,
        1,
      );
      expect(fixture.adapter.methods, ['GET', 'POST', 'GET', 'POST']);
      expect(
        fixture.adapter.sent.map((request) => request.path),
        everyElement('/warehouse/movements/15/photos'),
      );
      expect(
        (await fixture.store.all()).single.status,
        SyncOperationStatuses.conflict,
      );
    },
  );

  test('holds uncertain upload when replay support disappears', () async {
    final paths = await fixture.createPhotos(1);
    fixture.adapter.loseNextPost = true;
    await expectLater(
      fixture.repository.uploadMovementPhotos(15, paths),
      throwsA(isA<SyncQueuedException>()),
    );
    fixture.adapter.supportsReplay = false;
    expect((await fixture.newQueue().retryQueuedOperations()).blockedCount, 1);
    expect(fixture.adapter.methods, ['GET', 'POST', 'GET']);
    expect(
      (await fixture.store.all()).single.status,
      SyncOperationStatuses.conflict,
    );
  });

  test(
    'retry after a failed capability probe sends its first POST safely',
    () async {
      final paths = await fixture.createPhotos(1);
      fixture.adapter.loseNextGet = true;
      await expectLater(
        fixture.repository.uploadMovementPhotos(15, paths),
        throwsA(isA<SyncQueuedException>()),
      );
      expect(fixture.adapter.methods, ['GET']);
      expect((await fixture.store.all()).single.attemptCount, 0);
      expect(
        (await fixture.newQueue().retryQueuedOperations()).successCount,
        1,
      );
      expect(fixture.adapter.methods, ['GET', 'GET', 'POST']);
    },
  );

  test(
    'an unavailable idempotent route cannot fall back to legacy POST',
    () async {
      final paths = await fixture.createPhotos(1);
      fixture.adapter.replayRouteMissing = true;
      await expectLater(
        fixture.repository.uploadMovementPhotos(15, paths),
        throwsA(_requiresReview),
      );
      expect(
        (await fixture.newQueue().retryQueuedOperations()).blockedCount,
        1,
      );
      expect(
        fixture.adapter.sent.single.path,
        '/warehouse/movements/15/photos/idempotent',
      );
      expect(fixture.adapter.applied, 0);
      expect(
        (await fixture.store.all()).single.status,
        SyncOperationStatuses.conflict,
      );
    },
  );

  test('queued uploads wait for their own movement across a restart', () async {
    final [first, second] = await fixture.createPhotos(2);
    fixture.adapter.loseNextPost = true;
    await expectLater(
      fixture.repository.uploadMovementPhotos(15, [first]),
      throwsA(isA<SyncQueuedException>()),
    );
    await expectLater(
      fixture.repository.uploadMovementPhotos(15, [second]),
      throwsA(isA<SyncQueuedException>()),
    );
    expect(fixture.adapter.methods, ['GET', 'POST']);
    await fixture.repository.uploadMovementPhotos(16, [second]);
    final queued = await fixture.store.all();
    expect(
      queued.map((row) => row.endpoint),
      everyElement('/warehouse/movements/15/photos'),
    );
    expect(queued.map((row) => row.attemptCount), [1, 0]);

    expect((await fixture.newQueue().retryQueuedOperations()).successCount, 2);
    expect(fixture.adapter.sent.map((request) => request.path), [
      '/warehouse/movements/15/photos/idempotent',
      '/warehouse/movements/16/photos/idempotent',
      '/warehouse/movements/15/photos/idempotent',
      '/warehouse/movements/15/photos/idempotent',
    ]);
    expect(fixture.adapter.sent.map((request) => request.names.single), [
      '2photo.jpg',
      '1photo.jpg',
      '2photo.jpg',
      '1photo.jpg',
    ]);
  });

  test(
    'permission context changes after the probe prevent sending the POST',
    () async {
      final paths = await fixture.createPhotos(1);
      fixture.adapter.afterGet = () => fixture.scope = '1:8:session';
      await expectLater(
        fixture.repository.uploadMovementPhotos(15, paths),
        throwsA(isA<ApiException>()),
      );
      expect(fixture.adapter.methods, ['GET']);
      expect((await fixture.store.all()).single.attemptCount, 0);
    },
  );

  test('conflict reply retains staged bytes for review', () async {
    final paths = await fixture.createPhotos(1);
    fixture.adapter.loseNextPost = true;
    await expectLater(
      fixture.repository.uploadMovementPhotos(15, paths),
      throwsA(isA<SyncQueuedException>()),
    );
    fixture.adapter.conflict = true;
    expect((await fixture.newQueue().retryQueuedOperations()).blockedCount, 1);
    final saved = (await fixture.store.all()).single;
    expect(saved.status, SyncOperationStatuses.conflict);
    expect(File(saved.attachments.single.path).existsSync(), isTrue);
    await fixture.newQueue().retryQueuedOperations();
    expect(fixture.adapter.sent, hasLength(2));
  });

  test('changes to staged bytes cannot be sent with an existing key', () async {
    final paths = await fixture.createPhotos(1);
    fixture.adapter.loseNextPost = true;
    await expectLater(
      fixture.repository.uploadMovementPhotos(15, paths),
      throwsA(isA<SyncQueuedException>()),
    );
    final saved = (await fixture.store.all()).single;
    await File(saved.attachments.single.path).writeAsString('changed');
    expect((await fixture.newQueue().retryQueuedOperations()).blockedCount, 1);
    expect(fixture.adapter.sent, hasLength(1));
    expect(
      (await fixture.store.all()).single.status,
      SyncOperationStatuses.conflict,
    );
  });

  for (final (field, replacement) in [
    ('movement_id', 16),
    ('sha256', 'incorrect'),
  ]) {
    test('rejects a response with incorrect $field', () async {
      fixture.adapter.changedField = (field, replacement);
      await expectLater(
        fixture.repository.uploadMovementPhotos(
          15,
          await fixture.createPhotos(1),
        ),
        throwsA(_requiresReview),
      );
      expect(
        (await fixture.store.all()).single.status,
        SyncOperationStatuses.conflict,
      );
    });
  }

  test(
    'legacy queued operation sends no key and does not retry unknown outcome',
    () async {
      final path = (await fixture.createPhotos(1)).single;
      final queue = fixture.newQueue();
      await queue.enqueue(
        SyncQueueDraft(
          moduleSlug: 'warehouse',
          operationType: 'upload_photos',
          method: 'POST',
          endpoint: '/warehouse/movements/15/photos',
          payload: const {},
          attachments: [
            SyncAttachmentRef(
              field: 'photos[]',
              path: path,
              filename: 'one.jpg',
            ),
          ],
        ),
      );
      fixture.adapter.supportsReplay = false;
      fixture.adapter.loseNextPost = true;
      expect((await queue.retryQueuedOperations()).blockedCount, 1);
      expect(fixture.adapter.methods, ['POST']);
      expect(fixture.adapter.sent.single.key, isNull);
      expect(
        (await fixture.newQueue().retryQueuedOperations()).blockedCount,
        1,
      );
      expect(fixture.adapter.sent, hasLength(1));
    },
  );
}

const _originalScope = '1:7:session';

final _requiresReview = isA<SyncQueuedException>().having(
  (error) => error.requiresReview,
  'requiresReview',
  true,
);

class _Fixture {
  _Fixture(this.directory) {
    dio.httpClientAdapter = adapter;
    repository = WarehouseRepository(
      dio,
      syncQueueServiceFuture: Future.value(newQueue()),
    );
  }

  static Future<_Fixture> create() async =>
      _Fixture(await Directory.systemTemp.createTemp('most-movement-photos-'));

  final Directory directory;
  final _MemoryStore store = _MemoryStore();
  final dio = Dio(BaseOptions(baseUrl: 'https://api.example.test'));
  final adapter = _PhotoAdapter();
  late final WarehouseRepository repository;
  String? scope = _originalScope;
  var staged = 0;

  SyncQueueService newQueue() => SyncQueueService(
    store: store,
    dio: dio,
    currentScope: () => scope,
    stageQueuedAttachment: (attachment, owner, _) async {
      expect(owner, _originalScope);
      return (await File(
        attachment.path,
      ).copy('${directory.path}/staged-${staged++}')).path;
    },
    materializeAttachment: (attachment, owner) async {
      expect(owner, _originalScope);
      return attachment.path;
    },
    deleteQueuedAttachment:
        (attachment) async => File(attachment.path).delete(),
  );

  Future<List<String>> createPhotos(int count) async {
    return [
      for (var index = count; index > 0; index--)
        (await File(
          '${directory.path}/${index}photo.jpg',
        ).writeAsString('photo-$index')).path,
    ];
  }
}

class _PhotoAdapter implements HttpClientAdapter {
  final sent =
      <({String path, String? key, List<String?> names, String bodyBytes})>[];
  final methods = <String>[];
  final _responses = <String, List<Map<String, Object?>>>{};
  var applied = 0;
  var loseNextPost = false;
  var unauthorizedPost = false;
  var loseNextGet = false;
  var supportsReplay = true;
  var replayRouteMissing = false;
  var conflict = false;
  void Function()? afterGet;
  (String, Object?)? changedField;

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    methods.add(options.method);
    final path = options.path;
    expect(
      path,
      matches(RegExp(r'^/warehouse/movements/(15|16)/photos(?:/idempotent)?$')),
    );
    final movementId = int.parse(path.split('/')[3]);
    expect(options.extra['queued_attachment_scope'], _originalScope);
    expect(options.followRedirects, isFalse);
    if (options.method == 'GET') {
      expect(path, '/warehouse/movements/$movementId/photos');
      if (loseNextGet) {
        loseNextGet = false;
        throw DioException(
          requestOptions: options,
          type: DioExceptionType.receiveTimeout,
        );
      }
      afterGet?.call();
      return _response([], capability: supportsReplay);
    }

    final form = options.data as FormData;
    final key = options.headers['Idempotency-Key'] as String?;
    expect(
      Map.fromEntries(form.fields),
      key == null ? isEmpty : {'idempotency_key': key},
    );
    final raw = utf8.decode(
      await requestStream!.expand((chunk) => chunk).toList(),
    );
    final names = form.files.map((file) => file.value.filename).toList();
    expect(form.files.map((file) => file.key), everyElement('photos[]'));
    sent.add((
      path: path,
      key: key,
      names: names,
      bodyBytes: raw.replaceAll(form.boundary, '{boundary}'),
    ));
    if (replayRouteMissing && path.endsWith('/idempotent')) {
      return _response([], status: 404);
    }
    if (unauthorizedPost) return _response([], status: 401);
    if (conflict) return _response([], status: 409);

    final photoParts =
        raw
            .split('--${form.boundary}')
            .where((part) => part.contains('filename='))
            .map((part) => part.split('\r\n\r\n').last)
            .map((body) => body.substring(0, body.length - 2))
            .toList();
    final entries = [
      for (var index = 0; index < names.length; index++)
        {
          'id': 100 + index,
          'url': 'https://api.example.test/photo/$index',
          if (supportsReplay) ...{
            'movement_id': movementId,
            'sha256': sha256.convert(utf8.encode(photoParts[index])).toString(),
          },
          if (changedField case (final field, final replacement))
            field: replacement,
        },
    ];
    var photos = key == null || !supportsReplay ? null : _responses[key];
    if (photos == null) {
      applied++;
      photos = entries;
      if (key != null && supportsReplay) _responses[key] = photos;
    }
    if (loseNextPost) {
      loseNextPost = false;
      throw DioException(
        requestOptions: options,
        type: DioExceptionType.receiveTimeout,
      );
    }
    return _response(photos);
  }

  ResponseBody _response(
    List<Map<String, Object?>> data, {
    bool capability = false,
    int status = 200,
  }) => ResponseBody.fromString(
    jsonEncode({'success': status == 200, 'data': data}),
    status,
    headers: {
      Headers.contentTypeHeader: [Headers.jsonContentType],
      if (capability) 'x-warehouse-movement-photo-idempotency': ['v1'],
    },
  );
}

class _MemoryStore implements SyncQueueStore {
  final _operations = <int, QueuedSyncOperation>{};
  var _nextId = 1;

  @override
  Future<QueuedSyncOperation> put(QueuedSyncOperation operation) async {
    if (operation.id == Isar.autoIncrement) operation.id = _nextId++;
    return _operations[operation.id] = operation;
  }

  @override
  Future<List<QueuedSyncOperation>> all() async => _operations.values.toList();

  @override
  Future<List<QueuedSyncOperation>> due(DateTime now) => all();

  @override
  Future<QueuedSyncOperation?> get(int id) async => _operations[id];

  @override
  Future<void> delete(int id) async => _operations.remove(id);
}
