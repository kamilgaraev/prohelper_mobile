import 'dart:convert';
import 'dart:typed_data';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prohelpers_mobile/features/ai_assistant/data/most_chat_models.dart';
import 'package:prohelpers_mobile/features/ai_assistant/data/most_chat_repository.dart';
import 'package:prohelpers_mobile/features/ai_assistant/data/ai_assistant_repository.dart';

const conversation = '01930000-0000-7000-8000-000000000001';
const turn = '01930000-0000-7000-8000-000000000002';
const input = '01930000-0000-7000-8000-000000000003';
const message = '01930000-0000-7000-8000-000000000004';

Map<String, dynamic> turnData(String state) => {
  'id': turn,
  'conversation_id': conversation,
  'input_id': input,
  'state': state,
};

void main() {
  test('UUIDv7 preserves version, variant and timestamp', () {
    final ids = List.generate(20, (_) => mostInputId());
    expect(ids.toSet().length, 20);
    expect(ids.every((id) => isMostId(id) && id[14] == '7'), isTrue);
    expect(
      int.parse(ids.first.replaceAll('-', '').substring(0, 12), radix: 16),
      closeTo(DateTime.now().millisecondsSinceEpoch, 5000),
    );
  });

  test(
    'uses mobile transport with text-only capabilities and same input ID',
    () async {
      final requests = <RequestOptions>[];
      final dio = Dio(
        BaseOptions(
          baseUrl: 'https://test.invalid/api/v1/mobile',
          headers: {'Authorization': 'Bearer mobile-token'},
        ),
      );
      dio.httpClientAdapter = _Adapter((request) {
        requests.add(request);
        if (request.path.endsWith('/inputs/$input')) {
          return _json(turnData('running'));
        }
        if (request.path.endsWith('/stop')) return _json(turnData('stopped'));
        if (request.path.endsWith('/ack')) return _json({'acknowledged': true});
        if (request.path.endsWith('/messages')) {
          return _json([
            {
              'id': message,
              'conversation_id': conversation,
              'turn_id': turn,
              'sequence': 1,
              'role': 'assistant',
              'text': '  Ответ\n**текст**  ',
              'visibility': 'available',
              'delivery_ack_required': true,
            },
          ]);
        }
        return _json(turnData('accepted'));
      });
      final repository = MostChatRepository(dio);
      final token = CancelToken();
      const text = '  Вопрос\nπ ';
      await repository.accept(
        conversation,
        const MostPendingInput(input, text),
        token,
      );
      expect(requests.single.data, {
        'assistant_input': {'input_id': input, 'text': text},
      });
      expect(
        (await repository.inputStatus(conversation, input, token))?.active,
        isTrue,
      );
      final messages = await repository.messages(conversation, token);
      expect(messages.single.text, '  Ответ\n**текст**  ');
      expect(messages.single.ackRequired, isTrue);
      expect(
        (await repository.stop(conversation, turn, token)).active,
        isFalse,
      );
      await repository.acknowledge(conversation, message, token);
      for (final request in requests) {
        expect(
          request.uri.path,
          startsWith(
            '/api/v1/mobile/most-assistant/conversations/$conversation',
          ),
        );
        expect(request.headers['Authorization'], 'Bearer mobile-token');
      }
    },
  );

  test('old numeric IDs and foreign response IDs are rejected', () async {
    final dio = Dio(BaseOptions(baseUrl: 'https://test.invalid/api/v1/mobile'));
    dio.httpClientAdapter = _Adapter(
      (request) => _json({...turnData('accepted'), 'conversation_id': message}),
    );
    final repository = MostChatRepository(dio);
    await expectLater(
      repository.turns('17', CancelToken()),
      throwsFormatException,
    );
    await expectLater(
      repository.accept(
        conversation,
        const MostPendingInput(input, 'question'),
        CancelToken(),
      ),
      throwsFormatException,
    );
  });

  test('financial purchase retains its commercial pack', () async {
    final dio = Dio();
    dio.httpClientAdapter = _Adapter((request) {
      expect(request.path, '/ai-assistant/credits/purchase');
      expect(request.data, {'pack_id': 'ai-credits-5000'});
      return _json({'confirmation_url': 'https://pay.example.test/order'});
    });
    expect(
      await AiAssistantRepository(dio).purchaseCredits(pack: 5000),
      'https://pay.example.test/order',
    );
  });
}

ResponseBody _json(Object data) => ResponseBody.fromString(
  jsonEncode({'success': true, 'data': data}),
  200,
  headers: {
    Headers.contentTypeHeader: [Headers.jsonContentType],
  },
);

class _Adapter implements HttpClientAdapter {
  _Adapter(this.reply);
  final ResponseBody Function(RequestOptions) reply;
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async => reply(options);
  @override
  void close({bool force = false}) {}
}
