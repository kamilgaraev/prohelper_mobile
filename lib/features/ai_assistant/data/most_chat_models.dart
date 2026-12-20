import 'dart:math';

final _uuid = RegExp(
  r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
);

bool isMostId(String value) => _uuid.hasMatch(value);

String mostInputId() {
  final random = Random.secure();
  final bytes = List<int>.generate(16, (_) => random.nextInt(256));
  var milliseconds = DateTime.now().millisecondsSinceEpoch;
  for (var index = 5; index >= 0; index--) {
    bytes[index] = milliseconds & 255;
    milliseconds >>= 8;
  }
  bytes[6] = (bytes[6] & 15) | 112;
  bytes[8] = (bytes[8] & 63) | 128;
  final hex =
      bytes.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();
  return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
}

String _id(Map<String, dynamic> json, String key) {
  final value = json[key];
  if (value is! String || !isMostId(value)) throw const FormatException('id');
  return value;
}

class MostConversation {
  const MostConversation(this.id, this.updatedAt);
  final String id;
  final DateTime updatedAt;
  factory MostConversation.fromJson(Map<String, dynamic> json) =>
      MostConversation(
        _id(json, 'id'),
        DateTime.parse(json['updated_at'] as String),
      );
}

class MostTurn {
  const MostTurn({
    required this.id,
    required this.conversationId,
    required this.inputId,
    required this.state,
  });
  final String id;
  final String conversationId;
  final String inputId;
  final String state;
  bool get active => const {
    'accepted',
    'queued',
    'ready',
    'running',
    'paused',
  }.contains(state);
  factory MostTurn.fromJson(Map<String, dynamic> json) => MostTurn(
    id: _id(json, 'id'),
    conversationId: _id(json, 'conversation_id'),
    inputId: _id(json, 'input_id'),
    state: json['state'] as String,
  );
}

class MostMessage {
  const MostMessage({
    required this.id,
    required this.conversationId,
    required this.turnId,
    required this.sequence,
    required this.role,
    required this.text,
    required this.available,
    required this.ackRequired,
    this.fragment = false,
  });
  final String id;
  final String conversationId;
  final String turnId;
  final int sequence;
  final String role;
  final String? text;
  final bool available;
  final bool ackRequired;
  final bool fragment;
  factory MostMessage.fromJson(Map<String, dynamic> json) => MostMessage(
    id: _id(json, 'id'),
    conversationId: _id(json, 'conversation_id'),
    turnId: _id(json, 'turn_id'),
    sequence: json['sequence'] as int,
    role: json['role'] as String,
    text: json['text'] as String?,
    available: json['visibility'] == 'available',
    ackRequired: json['delivery_ack_required'] == true,
    fragment: json['text_state'] == 'fragment',
  );
}

class MostPendingInput {
  const MostPendingInput(this.id, this.text, {this.rejectionStatus});
  final String id;
  final String text;
  final int? rejectionStatus;
}
