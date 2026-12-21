import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../../core/network/dio_client.dart';
import 'most_chat_models.dart';

final mostChatRepositoryProvider = Provider<MostChatRepository>(
  (ref) => MostChatRepository(ref.watch(dioProvider)),
);
final mostPendingStoreProvider = Provider<MostPendingStore>(
  (ref) => MostPendingStore(),
);

class MostChatRepository {
  MostChatRepository(this._dio);
  final Dio _dio;
  static const _base = '/most-assistant/conversations';

  String _path(String id) {
    if (!isMostId(id)) throw const FormatException('conversation');
    return '$_base/$id';
  }

  dynamic _data(Response<dynamic> response) {
    final envelope = response.data;
    if (envelope is! Map ||
        envelope['success'] != true ||
        !envelope.containsKey('data')) {
      throw const FormatException('response');
    }
    return envelope['data'];
  }

  List<T> _list<T>(
    Response<dynamic> response,
    T Function(Map<String, dynamic>) read,
  ) =>
      (_data(response) as List)
          .map((value) => read(Map<String, dynamic>.from(value as Map)))
          .toList();

  Future<List<MostConversation>> conversations(CancelToken cancel) async =>
      _list(
        await _dio.get(_base, cancelToken: cancel),
        MostConversation.fromJson,
      );

  Future<MostConversation> create(CancelToken cancel) async =>
      MostConversation.fromJson(
        _data(await _dio.post(_base, cancelToken: cancel))
            as Map<String, dynamic>,
      );

  Future<List<MostTurn>> turns(String conversation, CancelToken cancel) async {
    final turns = _list(
      await _dio.get('${_path(conversation)}/turns', cancelToken: cancel),
      MostTurn.fromJson,
    );
    if (turns.any((turn) => turn.conversationId != conversation)) {
      throw const FormatException('turn scope');
    }
    return turns;
  }

  Future<List<MostMessage>> messages(
    String conversation,
    CancelToken cancel,
  ) async {
    final messages = <MostMessage>[];
    var after = 0;
    while (true) {
      final page = _list(
        await _dio.get(
          '${_path(conversation)}/messages',
          queryParameters: {'after_sequence': after, 'limit': 100},
          cancelToken: cancel,
        ),
        MostMessage.fromJson,
      );
      for (final message in page) {
        if (message.conversationId != conversation ||
            message.sequence <= after) {
          throw const FormatException('message scope');
        }
        messages.add(message);
        after = message.sequence;
      }
      if (page.length < 100) return messages;
    }
  }

  MostTurn _turn(
    Response<dynamic> response,
    String conversation, {
    String? inputId,
    String? turnId,
  }) {
    final turn = MostTurn.fromJson(_data(response) as Map<String, dynamic>);
    if (turn.conversationId != conversation ||
        (inputId != null && turn.inputId != inputId) ||
        (turnId != null && turn.id != turnId)) {
      throw const FormatException('turn scope');
    }
    return turn;
  }

  Future<MostTurn> accept(
    String conversation,
    MostPendingInput input,
    CancelToken cancel,
  ) async {
    if (!isMostId(input.id) || input.id[14] != '7') {
      throw const FormatException('input');
    }
    return _turn(
      await _dio.post(
        '${_path(conversation)}/turns',
        data: {
          'assistant_input': {'input_id': input.id, 'text': input.text},
        },
        cancelToken: cancel,
      ),
      conversation,
      inputId: input.id,
    );
  }

  Future<MostTurn?> inputStatus(
    String conversation,
    String inputId,
    CancelToken cancel,
  ) async {
    if (!isMostId(inputId)) throw const FormatException('input');
    try {
      return _turn(
        await _dio.get(
          '${_path(conversation)}/inputs/$inputId',
          cancelToken: cancel,
        ),
        conversation,
        inputId: inputId,
      );
    } on DioException catch (error) {
      if (error.response?.statusCode == 404) return null;
      rethrow;
    }
  }

  Future<MostTurn> stop(
    String conversation,
    String turnId,
    CancelToken cancel,
  ) async {
    if (!isMostId(turnId)) throw const FormatException('turn');
    return _turn(
      await _dio.post(
        '${_path(conversation)}/turns/$turnId/stop',
        cancelToken: cancel,
      ),
      conversation,
      turnId: turnId,
    );
  }

  Future<void> acknowledge(
    String conversation,
    String messageId,
    CancelToken cancel,
  ) async {
    if (!isMostId(messageId)) throw const FormatException('message');
    final result = _data(
      await _dio.post(
        '${_path(conversation)}/messages/$messageId/ack',
        cancelToken: cancel,
      ),
    );
    if (result is! Map || result['acknowledged'] != true) {
      throw const FormatException('ack');
    }
  }
}

class MostPendingStore {
  final _storage = const FlutterSecureStorage();
  String _key(String owner, String conversation) =>
      'most_chat_input_${owner}_$conversation';
  Future<MostPendingInput?> read(String owner, String conversation) async {
    final raw = await _storage.read(key: _key(owner, conversation));
    if (raw == null) return null;
    final data = jsonDecode(raw) as Map<String, dynamic>;
    return MostPendingInput(
      data['id'] as String,
      data['text'] as String,
      rejectionStatus: data['rejection_status'] as int?,
    );
  }

  Future<void> save(
    String owner,
    String conversation,
    MostPendingInput input,
  ) => _storage.write(
    key: _key(owner, conversation),
    value: jsonEncode({
      'id': input.id,
      'text': input.text,
      if (input.rejectionStatus != null)
        'rejection_status': input.rejectionStatus,
    }),
  );
  Future<void> clear(String owner, String conversation) =>
      _storage.delete(key: _key(owner, conversation));
}
