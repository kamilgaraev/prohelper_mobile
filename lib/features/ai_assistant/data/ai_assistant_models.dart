import 'dart:convert';

import '../../knowledge_hub/data/knowledge_article_model.dart';
import 'ai_assistant_presentation.dart';

class AiUsageModel {
  const AiUsageModel({
    required this.monthlyLimit,
    required this.used,
    required this.remaining,
    required this.percentageUsed,
    this.tokensUsed,
    this.costRub,
    this.billingContractVersion,
    this.limitingResource,
    this.usageKind,
  });

  final int? monthlyLimit;
  final int used;
  final int? remaining;
  final double? percentageUsed;
  final int? tokensUsed;
  final double? costRub;
  final int? billingContractVersion;
  final String? limitingResource;
  final String? usageKind;

  factory AiUsageModel.fromJson(Map<String, dynamic> json) {
    return AiUsageModel(
      monthlyLimit: _nullableInt(json['monthly_limit']),
      used: _intValue(json['used']),
      remaining: _nullableInt(json['remaining']),
      percentageUsed: _nullableDouble(json['percentage_used']),
      tokensUsed: _nullableInt(json['tokens_used']),
      costRub: _nullableDouble(json['cost_rub']),
      billingContractVersion: _nullableInt(json['billing_contract_version']),
      limitingResource: _stringValue(json['limiting_resource']),
      usageKind: _stringValue(json['usage_kind']),
    );
  }
}

class AiConversationModel {
  const AiConversationModel({
    required this.id,
    required this.title,
    required this.createdAt,
    required this.updatedAt,
    this.lastMessagePreview,
    this.lastMessageAt,
    this.messagesCount = 0,
    this.uuid,
    this.canWrite = true,
    this.canManageParticipants = false,
    this.scope = 'personal',
  });

  final int id;
  final String title;
  final DateTime? createdAt;
  final DateTime? updatedAt;
  final String? lastMessagePreview;
  final DateTime? lastMessageAt;
  final int messagesCount;
  final String? uuid;
  final bool canWrite;
  final bool canManageParticipants;
  final String scope;

  String get stableId => uuid ?? id.toString();

  factory AiConversationModel.fromJson(Map<String, dynamic> json) {
    return AiConversationModel(
      id: _intValue(json['id']),
      title: (json['title'] as String? ?? '').trim(),
      createdAt: _dateTimeValue(json['created_at']),
      updatedAt: _dateTimeValue(json['updated_at']),
      lastMessagePreview: json['last_message_preview'] as String?,
      lastMessageAt: _dateTimeValue(json['last_message_at']),
      messagesCount: _intValue(json['messages_count']),
      uuid: _stringValue(json['uuid']),
      canWrite: _boolValue(json['can_write'] ?? json['can_edit']),
      canManageParticipants: _boolValue(json['can_manage_participants']),
      scope: _stringValue(json['scope']) ?? 'personal',
    );
  }
}

class AiMessageModel {
  const AiMessageModel({
    required this.id,
    required this.role,
    required this.content,
    required this.createdAt,
    this.metadata,
    this.structuredPayload,
    this.attachments = const <AiImageAttachmentModel>[],
  });

  final int id;
  final String role;
  final String content;
  final DateTime? createdAt;
  final Map<String, dynamic>? metadata;
  final AiAssistantStructuredPayload? structuredPayload;
  final List<AiImageAttachmentModel> attachments;

  String get validationStatus =>
      _stringValue(metadata?['validation_status']) ?? 'unverified';

  bool get isGeneralInformation => _isGeneralInformation(role, metadata);

  static bool _isGeneralInformation(
    String role,
    Map<String, dynamic>? metadata,
  ) =>
      role == 'assistant' &&
      metadata?['response_kind'] == 'general_information';

  AiAssistantPublication? get publication =>
      AiAssistantPublication.fromJson(metadata);

  AiAssistantPresentation? get presentation =>
      role == 'assistant'
          ? AiAssistantPresentation.fromJson(
            metadata?['presentation'],
            sourceCount: _asList(metadata?['source_refs']).length,
          )
          : null;

  Map<int, AiAssistantPublishedSource> get presentationSources {
    final metadata = this.metadata;
    if (role != 'assistant' || metadata == null) return const {};
    final refs = _asList(metadata['source_refs']);
    final hasStoredLocator =
        metadata['source_refs_version'] == 'ordinary-publication-locator/1';
    final decisionContract = metadata['decision_contract'];
    final hasDecisionContract =
        decisionContract is int && decisionContract == 3;
    final hasCellPreviewContract =
        hasDecisionContract && !metadata.containsKey('source_refs_version');
    return {
      for (final (index, value) in refs.indexed)
        if (AiAssistantPublishedSource.fromJson(
              value,
              hasStoredLocator: hasStoredLocator,
              hasDecisionContract: hasDecisionContract,
              hasCellPreviewContract: hasCellPreviewContract,
              canPreview: index < 32,
            )
            case final source?)
          index: source,
    };
  }

  List<AiAssistantKnowledgeSource> get knowledgeSources {
    final version = metadata?['contract_version'];
    if (role != 'assistant' || version is! int || version != 1) return const [];

    final sources = <String, AiAssistantKnowledgeSource>{};
    for (final value in _asList(metadata?['source_refs'])) {
      final source = AiAssistantKnowledgeSource.fromJson(value);
      if (source != null) sources.putIfAbsent(source.slug, () => source);
    }
    return sources.values.toList(growable: false);
  }

  List<dynamic> get _sourceReferences => [
    ..._asList(metadata?['source_refs']),
    ..._asList(_nullableMap(metadata?['rag_context'])?['sources']),
  ];

  List<AiAssistantEvidenceModel> get evidence => _sourceReferences
      .map(AiAssistantEvidenceModel.fromJson)
      .whereType<AiAssistantEvidenceModel>()
      .toList(growable: false);

  Iterable<AiAssistantEvidenceModel> legacyPresentationLinks(
    Map<int, AiAssistantPublishedSource> presented,
  ) sync* {
    for (final (index, value) in _sourceReferences.indexed) {
      if (presented.containsKey(index) ||
          value is! Map ||
          value.containsKey('preview_kind') ||
          const {
            'assistant_document',
            'knowledge_article',
          }.contains(value['entity_type'])) {
        continue;
      }
      final item = AiAssistantEvidenceModel.fromJson(value);
      if (item != null && item.url != null) yield item;
    }
  }

  List<AiAssistantSelectedEntity> get selectedEntities =>
      _asList(metadata?['entity_references'])
          .map(AiAssistantSelectedEntity.fromJson)
          .whereType<AiAssistantSelectedEntity>()
          .toList(growable: false);

  bool get isUser => role == 'user';
  List<AiAssistantArtifact> get artifacts =>
      structuredPayload?.artifacts ?? const <AiAssistantArtifact>[];
  List<AiAssistantActionModel> get actions =>
      structuredPayload?.actions ?? const <AiAssistantActionModel>[];

  factory AiMessageModel.fromJson(Map<String, dynamic> json) {
    final metadata = {
      for (final key in const ['presentation', 'source_refs'])
        if (json.containsKey(key)) key: json[key],
      ...?_nullableMap(json['metadata']),
    };

    final role = (json['role'] as String? ?? '').trim();
    final content = json['content'] as String? ?? '';
    return AiMessageModel(
      id: _intValue(json['id']),
      role: role,
      content: _isGeneralInformation(role, metadata) ? content : content.trim(),
      createdAt: _dateTimeValue(json['created_at']),
      metadata: metadata.isEmpty ? null : metadata,
      structuredPayload: AiAssistantStructuredPayload.fromMetadata(metadata),
      attachments: _asList(json['attachments'])
          .map(
            (item) =>
                AiImageAttachmentModel.fromJson(_nullableMap(item) ?? const {}),
          )
          .toList(growable: false),
    );
  }
}

class AiAssistantPublishedSource {
  const AiAssistantPublishedSource._({
    required this.label,
    required this.key,
    required this.article,
    required this.documentPreview,
    this.cellLocator,
    this.fetchedAt,
  });

  final String label;
  final Object key;
  final AiAssistantKnowledgeSource? article;
  final bool documentPreview;
  final AiAssistantDocumentCellLocator? cellLocator;
  final DateTime? fetchedAt;

  static AiAssistantPublishedSource? fromJson(
    Object? value, {
    required bool hasStoredLocator,
    required bool hasDecisionContract,
    required bool hasCellPreviewContract,
    required bool canPreview,
  }) {
    final json = _nullableMap(value);
    if (json == null) return null;
    if (json['preview_kind'] == AiAssistantDocumentCellPreview.kind) {
      final locator = hasCellPreviewContract ? _readCellLocator(json) : null;
      if (locator == null) return null;
      return AiAssistantPublishedSource._(
        label: '${locator.sheet}!${locator.cell}',
        key: locator,
        article: null,
        documentPreview: canPreview,
        cellLocator: locator,
      );
    }
    final article = AiAssistantKnowledgeSource.fromJson(json);
    final isDocument = json['entity_type'] == 'assistant_document';
    final hasPreview =
        (hasStoredLocator && isDocument) ||
        (hasDecisionContract && json['preview_kind'] == 'source_chunk_preview');
    final label =
        _stringValue(json['display_label']) ??
        _stringValue(json['title'] ?? json['label']);
    if (article == null &&
        !hasStoredLocator &&
        !hasPreview &&
        json['content_scope'] != 'structured' &&
        json['content_scope'] != 'unstructured') {
      return null;
    }
    if (article == null && label == null && !hasStoredLocator && !hasPreview) {
      return null;
    }
    return AiAssistantPublishedSource._(
      label:
          label ??
          (article != null ? 'Статья базы знаний' : _sourceTitle(json)!),
      key:
          article == null
              ? (
                type: _stringValue(json['entity_type']),
                entity: _stringValue(json['entity_id'] ?? json['document_id']),
                sourceType: _stringValue(json['source_type']),
                source: _stringValue(json['source_id']),
                project: _stringValue(json['project_id']),
                version: _stringValue(
                  json['source_version'] ?? json['version'],
                ),
                fragment: _stringValue(json['chunk_id'] ?? json['chunk_index']),
                label: label,
              )
              : ('knowledge_article', article.slug),
      article: article,
      documentPreview: canPreview && hasPreview,
      fetchedAt: _dateTimeValue(json['fetched_at']),
    );
  }
}

typedef AiAssistantDocumentCellLocator =
    ({
      int projectId,
      int documentId,
      int unitId,
      int chunkId,
      int chunkIndex,
      String sheet,
      String cell,
    });

final _excelCell = RegExp(r'^([A-Z]{1,3})([1-9][0-9]{0,6})$');

AiAssistantDocumentCellLocator? _readCellLocator(Object? value) {
  if (value is! Map<String, dynamic> || value.length != 9) return null;
  if (value
      case {
        'entity_type': 'assistant_document',
        'entity_id': int entityId,
        'project_id': int projectId,
        'document_id': int documentId,
        'unit_id': int unitId,
        'chunk_id': int chunkId,
        'chunk_index': int chunkIndex,
        'preview_kind': AiAssistantDocumentCellPreview.kind,
        'display_label': String displayLabel,
      }
      when entityId == documentId &&
          documentId > 0 &&
          projectId > 0 &&
          unitId > 0 &&
          chunkId > 0 &&
          chunkIndex >= 0) {
    final separator = displayLabel.lastIndexOf('!');
    if (separator <= 0) return null;
    final sheet = displayLabel.substring(0, separator);
    final cell = displayLabel.substring(separator + 1);
    final match = _excelCell.firstMatch(cell);
    if (utf8.encode(sheet).length > 124 ||
        match == null ||
        match.end != cell.length) {
      return null;
    }
    final column = match.group(1)!;
    if ((column.length == 3 && column.compareTo('XFD') > 0) ||
        int.parse(match.group(2)!) > 1048576) {
      return null;
    }
    return (
      projectId: projectId,
      documentId: documentId,
      unitId: unitId,
      chunkId: chunkId,
      chunkIndex: chunkIndex,
      sheet: sheet,
      cell: cell,
    );
  }
  return null;
}

bool _isCellText(String value, int maxBytes) =>
    value.trim().isNotEmpty && utf8.encode(value).length <= maxBytes;

sealed class AiAssistantSourcePreview {
  const AiAssistantSourcePreview(this.title);

  final String title;

  static AiAssistantSourcePreview? fromJson(
    Map<String, dynamic> json, {
    required int messageId,
    required int sourceIndex,
    AiAssistantDocumentCellLocator? expectedCellSource,
  }) {
    if (expectedCellSource != null) {
      if (json.length != 6 ||
          json['kind'] != AiAssistantDocumentCellPreview.kind ||
          json['message_id'] != messageId.toString() ||
          json['source_index'] is! int ||
          json['source_index'] != sourceIndex ||
          _readCellLocator(json['source']) != expectedCellSource) {
        return null;
      }
      final cell = json['cell'];
      if (cell is! Map<String, dynamic> || cell.length != 4) return null;
      if (cell
          case {
            'address': Map<String, dynamic> address,
            'value': Map<String, dynamic> value,
            'label': String label,
            'unit': final unit,
          }
          when address.length == 2 &&
              address['sheet'] == expectedCellSource.sheet &&
              address['cell'] == expectedCellSource.cell &&
              value.length == 2 &&
              value['kind'] == 'text' &&
              json['title'] == label &&
              _isCellText(label, 200) &&
              (unit == null ||
                  (unit is String &&
                      _isCellText(unit, 128) &&
                      unit.runes.length <= 32))) {
        final text = value['value'];
        if (text is! String || !_isCellText(text, 8000)) return null;
        return AiAssistantDocumentCellPreview._(
          label,
          '${expectedCellSource.sheet}!${expectedCellSource.cell}',
          text,
          unit as String?,
        );
      }
      return null;
    }
    if (json['kind'] != 'source_chunk_preview' ||
        json.containsKey('cell') ||
        _nullableInt(json['message_id']) != messageId ||
        json['source_index'] != sourceIndex) {
      return null;
    }
    final title = _stringValue(json['title']);
    final content = json['content'];
    if (title == null || content is! String || content.trim().isEmpty) {
      return null;
    }
    return AiAssistantSourceChunkPreview._(
      title,
      content,
      _nullableMap(json['content_range'])?['truncated'] == true,
    );
  }
}

final class AiAssistantSourceChunkPreview extends AiAssistantSourcePreview {
  const AiAssistantSourceChunkPreview._(
    super.title,
    this.content,
    this.truncated,
  );

  final String content;
  final bool truncated;
}

final class AiAssistantDocumentCellPreview extends AiAssistantSourcePreview {
  static const kind = 'source_document_cell_preview';

  const AiAssistantDocumentCellPreview._(
    super.title,
    this.address,
    this.value,
    this.unit,
  );

  final String address;
  final String value;
  final String? unit;
}

class AiImageAttachmentModel {
  const AiImageAttachmentModel({
    required this.id,
    required this.name,
    required this.mime,
    required this.size,
    this.width,
    this.height,
  });

  final String id;
  final String name;
  final String mime;
  final int size;
  final int? width;
  final int? height;

  factory AiImageAttachmentModel.fromJson(Map<String, dynamic> json) =>
      AiImageAttachmentModel(
        id: _stringValue(json['id']) ?? '',
        name: _stringValue(json['name']) ?? 'Изображение',
        mime: _stringValue(json['mime']) ?? 'image/jpeg',
        size: _intValue(json['size']),
        width: _nullableInt(json['width']),
        height: _nullableInt(json['height']),
      );
}

class AiAssistantStructuredPayload {
  const AiAssistantStructuredPayload({
    this.answer,
    this.artifacts = const <AiAssistantArtifact>[],
    this.actions = const <AiAssistantActionModel>[],
    this.raw = const <String, dynamic>{},
  });

  final String? answer;
  final List<AiAssistantArtifact> artifacts;
  final List<AiAssistantActionModel> actions;
  final Map<String, dynamic> raw;

  factory AiAssistantStructuredPayload.fromMetadata(
    Map<String, dynamic>? metadata,
  ) {
    if (metadata == null || metadata.isEmpty) {
      return const AiAssistantStructuredPayload();
    }

    final nested = _nullableMap(metadata['structured_payload']);
    final payload =
        nested == null ? metadata : <String, dynamic>{...metadata, ...nested};
    final artifacts = _asList(payload['artifacts'])
        .map(AiAssistantArtifact.fromJson)
        .where((artifact) => artifact != null)
        .cast<AiAssistantArtifact>()
        .toList(growable: false);
    final actions = <String, AiAssistantActionModel>{};
    for (final value in [
      ..._asList(payload['next_actions']),
      ..._asList(payload['proposed_actions']),
    ]) {
      final json = _nullableMap(value);
      if (json == null) continue;
      final action = AiAssistantActionModel.fromJson({
        ...json,
        'origin_request_id': json['origin_request_id'] ?? payload['request_id'],
      });
      if (action != null) {
        actions[action.id ?? '${action.toolName}:${action.arguments}'] = action;
      }
    }

    return AiAssistantStructuredPayload(
      answer: _stringValue(payload['answer']),
      artifacts: artifacts,
      actions: actions.values.toList(growable: false),
      raw: payload,
    );
  }
}

class AiAssistantActionModel {
  const AiAssistantActionModel({
    this.id,
    required this.type,
    required this.label,
    required this.allowed,
    this.reasonIfDisabled,
    required this.requiresConfirmation,
    required this.actionClass,
    this.toolName,
    this.originRequestId,
    this.arguments = const <String, dynamic>{},
    this.requiredPermissions = const <String>[],
    this.target,
    this.raw = const <String, dynamic>{},
  });

  final String? id;
  final String type;
  final String label;
  final bool allowed;
  final String? reasonIfDisabled;
  final bool requiresConfirmation;
  final String actionClass;
  final String? toolName;
  final String? originRequestId;
  final Map<String, dynamic> arguments;
  final List<String> requiredPermissions;
  final Map<String, dynamic>? target;
  final Map<String, dynamic> raw;

  bool get isExecutableCandidate =>
      allowed && (type == 'navigate' || (toolName?.isNotEmpty ?? false));

  Map<String, dynamic> toJson() {
    return {
      if (id != null) 'id': id,
      'type': type,
      'label': label,
      'allowed': allowed,
      if (reasonIfDisabled != null) 'reason_if_disabled': reasonIfDisabled,
      'requires_confirmation': requiresConfirmation,
      'action_class': actionClass,
      if (toolName != null) 'tool_name': toolName,
      if (originRequestId != null) 'origin_request_id': originRequestId,
      if (arguments.isNotEmpty) 'arguments': arguments,
      if (requiredPermissions.isNotEmpty)
        'required_permissions': requiredPermissions,
      if (target != null) 'target': target,
    };
  }

  static AiAssistantActionModel? fromJson(dynamic value) {
    final json = _nullableMap(value);
    if (json == null) {
      return null;
    }

    final label =
        _stringValue(json['label']) ??
        (json['tool_name'] == null ? null : 'Изменить данные');
    final type =
        _stringValue(json['type']) ??
        (json['tool_name'] == null ? null : 'action');

    if (label == null || type == null) {
      return null;
    }

    return AiAssistantActionModel(
      id: _stringValue(json['id']),
      type: type,
      label: label,
      allowed: _boolValue(json['allowed']),
      reasonIfDisabled: _stringValue(json['reason_if_disabled']),
      requiresConfirmation: _boolValue(json['requires_confirmation']),
      actionClass: _stringValue(json['action_class']) ?? 'safe',
      toolName: _stringValue(json['tool_name']),
      originRequestId: _stringValue(json['origin_request_id']),
      arguments: _nullableMap(json['arguments']) ?? const <String, dynamic>{},
      requiredPermissions: _asList(json['required_permissions'])
          .map((item) => item.toString().trim())
          .where((item) => item.isNotEmpty)
          .toList(growable: false),
      target: _nullableMap(json['target']),
      raw: json,
    );
  }
}

class AiActionSummaryItem {
  const AiActionSummaryItem({required this.label, required this.value});

  final String label;
  final String value;

  static AiActionSummaryItem? fromJson(dynamic value) {
    final json = _nullableMap(value);
    if (json == null) {
      return null;
    }

    final label = _stringValue(json['label']);
    final itemValue = _stringValue(json['value']);

    if (label == null || itemValue == null) {
      return null;
    }

    return AiActionSummaryItem(label: label, value: itemValue);
  }
}

class AiActionPreviewModel {
  const AiActionPreviewModel({
    required this.title,
    required this.description,
    required this.requiresConfirmation,
    required this.actionClass,
    required this.action,
    required this.warnings,
    required this.summaryItems,
    this.navigationTarget,
    required this.executable,
    required this.previewToken,
    this.raw = const <String, dynamic>{},
  });

  final String title;
  final String description;
  final bool requiresConfirmation;
  final String actionClass;
  final AiAssistantActionModel action;
  final List<String> warnings;
  final List<AiActionSummaryItem> summaryItems;
  final Map<String, dynamic>? navigationTarget;
  final bool executable;
  final String previewToken;
  final Map<String, dynamic> raw;

  factory AiActionPreviewModel.fromJson(Map<String, dynamic> json) {
    final action = AiAssistantActionModel.fromJson(json['action']);
    final token = _stringValue(json['preview_token']);

    if (action == null || token == null) {
      throw const FormatException(
        'Некорректный предварительный просмотр действия.',
      );
    }

    return AiActionPreviewModel(
      title: _stringValue(json['title']) ?? action.label,
      description: _stringValue(json['description']) ?? '',
      requiresConfirmation: _boolValue(json['requires_confirmation']),
      actionClass: _stringValue(json['action_class']) ?? action.actionClass,
      action: action,
      warnings: _asList(json['warnings'])
          .map((item) => item.toString().trim())
          .where((item) => item.isNotEmpty)
          .toList(growable: false),
      summaryItems: _asList(json['summary_items'])
          .map(AiActionSummaryItem.fromJson)
          .where((item) => item != null)
          .cast<AiActionSummaryItem>()
          .toList(growable: false),
      navigationTarget: _nullableMap(json['navigation_target']),
      executable: _boolValue(json['executable']),
      previewToken: token,
      raw: json,
    );
  }
}

class AiActionExecutionModel {
  const AiActionExecutionModel({
    this.messageText,
    this.message,
    this.navigationTarget,
    this.action,
    this.result,
    this.raw = const <String, dynamic>{},
  });

  final String? messageText;
  final AiMessageModel? message;
  final Map<String, dynamic>? navigationTarget;
  final AiAssistantActionModel? action;
  final Object? result;
  final Map<String, dynamic> raw;

  factory AiActionExecutionModel.fromJson(Map<String, dynamic> json) {
    final messagePayload = _nullableMap(json['message']);

    return AiActionExecutionModel(
      messageText:
          json['message'] is String
              ? _stringValue(json['message'])
              : _stringValue(messagePayload?['content']),
      message:
          messagePayload == null
              ? null
              : AiMessageModel.fromJson(messagePayload),
      navigationTarget: _nullableMap(json['navigation_target']),
      action: AiAssistantActionModel.fromJson(json['action']),
      result: json['result'],
      raw: json,
    );
  }
}

class AiAssistantArtifact {
  const AiAssistantArtifact({
    this.artifactType,
    this.status,
    this.id,
    this.title,
    this.name,
    this.filename,
    this.fileName,
    this.type,
    this.mimeType,
    this.url,
    this.href,
    this.path,
    this.downloadUrl,
    this.storageDisk,
    this.storagePath,
    this.expiresAt,
    this.reportType,
    this.filters = const <String, dynamic>{},
    this.sourceTool,
    this.reportFileId,
    this.size,
    this.raw = const <String, dynamic>{},
  });

  final Object? id;
  final String? artifactType;
  final String? status;
  final String? title;
  final String? name;
  final String? filename;
  final String? fileName;
  final String? type;
  final String? mimeType;
  final String? url;
  final String? href;
  final String? path;
  final String? downloadUrl;
  final String? storageDisk;
  final String? storagePath;
  final String? expiresAt;
  final String? reportType;
  final Map<String, dynamic> filters;
  final String? sourceTool;
  final Object? reportFileId;
  final int? size;
  final Map<String, dynamic> raw;

  bool get isReportTask => artifactType == 'core_report_task';

  bool get isReport =>
      isReportTask ||
      reportType != null ||
      (sourceTool?.startsWith('generate_') ?? false) ||
      (storagePath?.contains('/reports/') ?? false);

  String get displayTitle {
    final value = title ?? name ?? filename ?? fileName;

    if (value == null || value.trim().isEmpty) {
      return 'Отчет';
    }

    return value.trim();
  }

  static AiAssistantArtifact? fromJson(dynamic value) {
    final json = _nullableMap(value);
    if (json == null) {
      return null;
    }

    return AiAssistantArtifact(
      artifactType: _stringValue(json['artifact_type']),
      status: _stringValue(json['status']),
      id: json['id'] is int || json['id'] is String ? json['id'] : null,
      title: _stringValue(json['title']),
      name: _stringValue(json['name']),
      filename: _stringValue(json['filename']),
      fileName: _stringValue(json['file_name']),
      type: _stringValue(json['type']),
      mimeType: _stringValue(json['mime_type']),
      url: _stringValue(json['url']),
      href: _stringValue(json['href']),
      path: _stringValue(json['path']),
      downloadUrl: _stringValue(json['download_url']),
      storageDisk: _stringValue(json['storage_disk']),
      storagePath: _stringValue(json['storage_path']),
      expiresAt: _stringValue(json['expires_at']),
      reportType: _stringValue(json['report_type']),
      filters: _nullableMap(json['filters']) ?? const <String, dynamic>{},
      sourceTool: _stringValue(json['source_tool']),
      reportFileId:
          json['report_file_id'] is int || json['report_file_id'] is String
              ? json['report_file_id']
              : null,
      size: _nullableInt(json['size']),
      raw: json,
    );
  }
}

class AiConversationDetailsModel {
  const AiConversationDetailsModel({
    required this.conversation,
    required this.messages,
    this.activeRequest,
  });

  final AiConversationModel conversation;
  final List<AiMessageModel> messages;
  final AiAssistantChatRequest? activeRequest;
}

class AiAssistantHomeModel {
  const AiAssistantHomeModel({
    required this.usage,
    required this.conversations,
    this.nextPage,
    this.balance,
  });

  final AiUsageModel usage;
  final List<AiConversationModel> conversations;
  final int? nextPage;
  final AiCreditsBalanceModel? balance;
}

class AiAssistantPage<T> {
  const AiAssistantPage({
    required this.items,
    this.nextPage,
    this.total,
    this.activeRequest,
  });

  final List<T> items;
  final int? nextPage;
  final int? total;
  final AiAssistantChatRequest? activeRequest;

  bool get hasNextPage => nextPage != null;
}

class AiAssistantPublication {
  const AiAssistantPublication({
    required this.version,
    this.outcome,
    this.coverageStatus,
    this.coverageLimitations = const {},
    this.evidence = const [],
    this.uiActions = const [],
    this.chargedMinor,
    this.exportTask,
  });

  final int version;
  final String? outcome;
  final String? coverageStatus;
  final Set<String> coverageLimitations;
  final List<AiAssistantEvidenceModel> evidence;
  final List<AiAssistantUiAction> uiActions;
  final int? chargedMinor;
  final AiAssistantArtifact? exportTask;

  static AiAssistantPublication? fromJson(Map<String, dynamic>? json) {
    final version = _nullableInt(json?['contract_version']);
    if (json == null || version == null || version < 1) return null;
    final task = _nullableMap(json['export_task']);
    final coverage = _nullableMap(json['coverage']);
    return AiAssistantPublication(
      version: version,
      outcome: _stringValue(json['outcome']),
      coverageStatus: _stringValue(coverage?['status']),
      coverageLimitations:
          _asList(coverage?['limitations']).whereType<String>().toSet(),
      evidence: _asList(json['evidence'])
          .map(AiAssistantEvidenceModel.fromJson)
          .whereType<AiAssistantEvidenceModel>()
          .toList(growable: false),
      uiActions: _asList(json['ui_actions'])
          .map(AiAssistantUiAction.fromJson)
          .whereType<AiAssistantUiAction>()
          .toList(growable: false),
      chargedMinor: _nullableInt(
        _nullableMap(json['billing'])?['charged_minor'],
      ),
      exportTask:
          task == null
              ? null
              : AiAssistantArtifact.fromJson({
                ...task,
                'artifact_type': 'core_report_task',
                'type': task['format'],
              }),
    );
  }
}

class AiAssistantUiAction {
  const AiAssistantUiAction({
    required this.type,
    required this.label,
    this.surface,
    this.target,
  });

  final String type;
  final String label;
  final String? surface;
  final String? target;

  static AiAssistantUiAction? fromJson(dynamic value) {
    final json = _nullableMap(value);
    final type = json?['type'];
    final label = json?['label'];
    if (json == null ||
        type is! String ||
        type.trim().isEmpty ||
        label is! String ||
        label.trim().isEmpty) {
      return null;
    }
    return AiAssistantUiAction(
      type: type,
      label: label.trim(),
      surface: json['surface'] is String ? json['surface'] as String : null,
      target: json['target'] is String ? json['target'] as String : null,
    );
  }
}

class AiAssistantKnowledgeSource {
  const AiAssistantKnowledgeSource._(this.slug, this.title);

  final String slug;
  final String? title;

  static AiAssistantKnowledgeSource? fromJson(dynamic value) {
    final json = _nullableMap(value);
    if (json == null ||
        json['source_type'] != 'knowledge' ||
        json['entity_type'] != 'knowledge_article') {
      return null;
    }

    final url = _nullableMap(json['navigation'])?['url'];
    const prefix = '/dashboard/help/knowledge/';
    if (url is! String || !url.startsWith(prefix)) return null;

    final segment = url.substring(prefix.length);
    try {
      final slug = Uri.decodeComponent(segment);
      if (canonicalKnowledgeArticleSlugSegment(slug) != segment) return null;
      final label = json['display_label'];
      return AiAssistantKnowledgeSource._(
        slug,
        label is String ? _stringValue(label) : null,
      );
    } on ArgumentError {
      return null;
    } on FormatException {
      return null;
    }
  }
}

class AiAssistantEvidenceModel {
  const AiAssistantEvidenceModel({
    required this.title,
    this.source,
    this.url,
    this.status,
    this.fetchedAt,
    this.projectId,
    this.entityId,
    this.entityType,
    this.excerpt,
  });

  final String title;
  final String? source;
  final String? url;
  final String? status;
  final DateTime? fetchedAt;
  final String? projectId;
  final String? entityId;
  final String? entityType;
  final String? excerpt;

  static AiAssistantEvidenceModel? fromJson(dynamic value) {
    final json = _nullableMap(value);
    final sourceRef = _nullableMap(json?['source_ref']);
    final title =
        _stringValue(json?['title']) ??
        _stringValue(json?['label']) ??
        _stringValue(json?['display_label']) ??
        _stringValue(sourceRef?['display_label']) ??
        _stringValue(sourceRef?['title'] ?? sourceRef?['label']) ??
        _sourceTitle(json) ??
        _sourceTitle(sourceRef);
    if (json == null || title == null) return null;
    return AiAssistantEvidenceModel(
      title: title,
      source:
          json['source'] is String
              ? _stringValue(json['source'])
              : (json['provenance'] is String
                  ? _stringValue(json['provenance'])
                  : null),
      url:
          _stringValue(_nullableMap(json['navigation'])?['url']) ??
          _stringValue(_nullableMap(json['navigation_target'])?['route']) ??
          _stringValue(json['url']),
      status: _stringValue(json['status']),
      fetchedAt: _dateTimeValue(json['fetched_at'] ?? sourceRef?['fetched_at']),
      projectId: _stringValue(json['project_id']),
      entityId: _stringValue(json['entity_id'] ?? json['id']),
      entityType: _stringValue(
        json['entity_type'] ?? json['source_type'] ?? json['type'],
      ),
      excerpt: _stringValue(json['excerpt']),
    );
  }
}

class AiAssistantSelectedEntity {
  const AiAssistantSelectedEntity({
    required this.id,
    required this.type,
    required this.label,
  });

  final String id;
  final String type;
  final String label;

  static AiAssistantSelectedEntity? fromJson(dynamic value) {
    final json = _nullableMap(value);
    final id =
        _stringValue(json?['id']) ??
        _stringValue(json?['entity_id']) ??
        _stringValue(json?['uuid']);
    if (json == null || id == null) return null;
    return AiAssistantSelectedEntity(
      id: id,
      type: _stringValue(json['type'] ?? json['entity_type']) ?? 'entity',
      label: _stringValue(json['label']) ?? _stringValue(json['name']) ?? id,
    );
  }
}

class AiAssistantProgressModel {
  const AiAssistantProgressModel({
    required this.id,
    required this.code,
    required this.state,
    this.key,
    this.at,
  });

  final int id;
  final String code;
  final String state;
  final String? key;
  final DateTime? at;
}

List<AiAssistantProgressModel> _assistantProgressList(dynamic value) {
  const codes = <String>{
    'rag_search',
    'estimates',
    'estimate_position_search',
    'estimate_position_read',
    'warehouse',
    'projects',
    'contracts',
    'procurement',
    'schedule',
    'work_volumes',
    'materials',
    'reports',
    'financial_data',
    'record_check',
    'composing',
  };
  final unique = <int, AiAssistantProgressModel>{};
  final items = _asList(value);
  for (final item in items.skip(items.length > 24 ? items.length - 24 : 0)) {
    final json = _nullableMap(item);
    if (json == null) continue;
    final id = _intValue(json['id']);
    final code = _stringValue(json['code']);
    final state = _stringValue(json['state']);
    if (id <= 0 ||
        !codes.contains(code) ||
        !const {'started', 'completed', 'failed'}.contains(state)) {
      continue;
    }
    unique[id] = AiAssistantProgressModel(
      id: id,
      code: code!,
      state: state!,
      key: json['key'] is String ? _stringValue(json['key']) : null,
      at: _dateTimeValue(json['at']),
    );
  }
  final result =
      unique.values.toList()
        ..sort((left, right) => left.id.compareTo(right.id));
  return result.take(24).toList(growable: false);
}

class AiAssistantInterimResult {
  const AiAssistantInterimResult({
    required this.revision,
    required this.text,
    required this.isProjectScoped,
    required this.sources,
    required this.publishedAt,
  });

  final int revision;
  final String text;
  final bool isProjectScoped;
  final List<String> sources;
  final DateTime publishedAt;

  static AiAssistantInterimResult? fromJson(dynamic value) {
    final json = _nullableMap(value);
    if (json == null || json['key'] != 'answer') return null;
    final revision = _intValue(json['revision']);
    final text = json['text'];
    final scope = _nullableMap(json['scope']);
    final scopeKind = scope?['kind'];
    final publishedAt = _dateTimeValue(json['published_at']);
    if (revision <= 0 ||
        text is! String ||
        text.trim().isEmpty ||
        publishedAt == null ||
        (scopeKind != 'organization' &&
            (scopeKind != 'project' || _intValue(scope?['project_id']) <= 0))) {
      return null;
    }
    return AiAssistantInterimResult(
      revision: revision,
      text: text.trim(),
      isProjectScoped: scopeKind == 'project',
      sources: [
        for (final source in _asList(json['sources']))
          if (_nullableMap(source)?['label'] case final String label)
            if (label.trim().isNotEmpty) label.trim(),
      ],
      publishedAt: publishedAt,
    );
  }
}

class AiAssistantChatResult {
  const AiAssistantChatResult({
    required this.requestId,
    required this.conversationId,
    this.message,
    this.creditUsage,
    this.publication,
    this.progress = const [],
    this.resultKey,
  });

  final String requestId;
  final int conversationId;
  final AiMessageModel? message;
  final AiCreditUsageModel? creditUsage;
  final AiAssistantPublication? publication;
  final List<AiAssistantProgressModel> progress;
  final String? resultKey;

  factory AiAssistantChatResult.fromJson(Map<String, dynamic> json) {
    final messageJson = _nullableMap(json['message']);
    final metadata = {
      for (final key in const [
        'contract_version',
        'outcome',
        'coverage',
        'evidence',
        'billing',
        'ui_actions',
        'export_task',
        'presentation',
        'source_refs',
        'source_refs_version',
        'decision_contract',
      ])
        if (json.containsKey(key)) key: json[key],
      ...?_nullableMap(messageJson?['metadata']),
    };
    return AiAssistantChatResult(
      requestId: _stringValue(json['request_id']) ?? '',
      conversationId: _intValue(json['conversation_id']),
      message:
          messageJson == null
              ? null
              : AiMessageModel.fromJson({
                ...messageJson,
                if (metadata.isNotEmpty) 'metadata': metadata,
              }),
      creditUsage: AiCreditUsageModel.fromJson(
        _nullableMap(json['credit_usage']),
      ),
      publication: AiAssistantPublication.fromJson(metadata),
      progress: _assistantProgressList(json['progress']),
      resultKey: json['result_key'] == 'answer' ? 'answer' : null,
    );
  }
}

class AiAssistantChatRequest {
  const AiAssistantChatRequest({
    required this.requestId,
    required this.status,
    this.stage,
    this.progress = const [],
    this.conversationId,
    this.result,
    this.errorCode,
    this.canonicalStatus,
    this.acceptedAt,
    this.quoteExpiresAt,
    this.elapsedSeconds,
    this.interimResult,
  });

  final String requestId;
  final String status;
  final String? stage;
  final List<AiAssistantProgressModel> progress;
  final int? conversationId;
  final AiAssistantChatResult? result;
  final String? errorCode;
  final String? canonicalStatus;
  final DateTime? acceptedAt;
  final DateTime? quoteExpiresAt;
  final int? elapsedSeconds;
  final AiAssistantInterimResult? interimResult;

  String get runStatus {
    if (const {
      'queued',
      'running',
      'completed',
      'failed',
      'cancelled',
    }.contains(canonicalStatus)) {
      return canonicalStatus!;
    }
    return switch (status) {
      'cancel_requested' => 'running',
      'running' when stage == 'queued' => 'queued',
      _ => status,
    };
  }

  bool get isActive => runStatus == 'queued' || runStatus == 'running';
  bool get isTerminal =>
      const {'completed', 'failed', 'cancelled'}.contains(runStatus);
  bool get isCancellationPending =>
      isActive && (status == 'cancel_requested' || stage == 'cancel_requested');

  factory AiAssistantChatRequest.fromJson(Map<String, dynamic> json) {
    final status = _stringValue(json['status']) ?? '';
    final canonicalStatus = _stringValue(json['run_status']);
    final response =
        _nullableMap(json['response']) ??
        ((canonicalStatus ?? status) == 'completed' && json['message'] is Map
            ? json
            : null);
    return AiAssistantChatRequest(
      requestId: _stringValue(json['request_id']) ?? '',
      status: status,
      stage: _stringValue(json['stage']),
      progress: _assistantProgressList(json['progress']),
      conversationId:
          json['conversation_id'] == null
              ? null
              : _intValue(json['conversation_id']),
      result:
          response == null ? null : AiAssistantChatResult.fromJson(response),
      errorCode: _stringValue(json['error_code']),
      canonicalStatus: canonicalStatus,
      acceptedAt: _dateTimeValue(json['accepted_at']),
      quoteExpiresAt: _dateTimeValue(json['quote_expires_at']),
      elapsedSeconds: switch (json['elapsed_seconds']) {
        final num elapsed when elapsed.isFinite && elapsed >= 0 =>
          elapsed.floor(),
        _ => null,
      },
      interimResult: AiAssistantInterimResult.fromJson(json['interim_result']),
    );
  }

  static AiAssistantChatRequest? activeFromJson(
    dynamic value,
    int conversation,
  ) {
    final json = _nullableMap(value);
    if (json == null) return null;
    final request = AiAssistantChatRequest.fromJson(json);
    return request.isActive &&
            request.conversationId == conversation &&
            isRequestId(request.requestId)
        ? request
        : null;
  }

  static bool isRequestId(String value) =>
      _assistantRequestIdPattern.hasMatch(value);
}

final _assistantRequestIdPattern = RegExp(
  r'^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$',
  caseSensitive: false,
);

class AiCreditUsageModel {
  const AiCreditUsageModel({
    this.actualCharge,
    this.balance,
    this.availableAfterMinor,
    this.chargingEnabled,
  });

  final String? actualCharge;
  final AiCreditsBalanceModel? balance;
  final int? availableAfterMinor;
  final bool? chargingEnabled;

  static AiCreditUsageModel? fromJson(Map<String, dynamic>? json) {
    if (json == null || json.isEmpty) return null;
    return AiCreditUsageModel(
      actualCharge: formatAiMinor(_intValue(json['charged_minor'])),
      availableAfterMinor: _nullableInt(json['available_after_minor']),
      balance: AiCreditsBalanceModel.fromJson(_nullableMap(json['balance'])),
      chargingEnabled: _nullableBool(json['charging_enabled']),
    );
  }
}

class AiCreditsBalanceModel {
  const AiCreditsBalanceModel({
    required this.organizationName,
    required this.unit,
    required this.base,
    required this.purchased,
    required this.reserved,
    required this.available,
    this.canPurchase = false,
    this.chargingEnabled = false,
    this.billingMode,
    this.canManageBilling = false,
    this.packPurchaseEnabled = false,
    this.packs = const [],
    this.basePeriodExpiresAt,
  });

  final String organizationName;
  final String unit;
  final String base;
  final String purchased;
  final String reserved;
  final String available;
  final bool canPurchase;
  final bool chargingEnabled;
  final String? billingMode;
  final bool canManageBilling;
  final bool packPurchaseEnabled;
  final List<AiCreditPack> packs;
  final DateTime? basePeriodExpiresAt;

  factory AiCreditsBalanceModel.fromJson(Map<String, dynamic>? json) {
    final value = json ?? const <String, dynamic>{};
    return AiCreditsBalanceModel(
      organizationName: _stringValue(value['organization_name']) ?? '',
      unit: _stringValue(value['unit']) ?? 'ед. МОСТ',
      base: formatAiMinor(_intValue(value['included_minor'])),
      purchased: formatAiMinor(_intValue(value['purchased_minor'])),
      reserved: formatAiMinor(_intValue(value['reserved_minor'])),
      available: formatAiMinor(_intValue(value['available_minor'])),
      canPurchase: _boolValue(value['can_purchase']),
      chargingEnabled: _boolValue(value['charging_enabled']),
      billingMode: _stringValue(value['billing_mode']),
      canManageBilling: _boolValue(value['can_manage_billing']),
      packPurchaseEnabled:
          value.containsKey('pack_purchase_enabled')
              ? _boolValue(value['pack_purchase_enabled'])
              : _boolValue(value['can_purchase']),
      basePeriodExpiresAt: _dateTimeValue(value['base_period_expires_at']),
      packs:
          _asList(value['packs'])
              .map((item) => AiCreditPack.fromJson(_nullableMap(item) ?? {}))
              .where((item) => item.id.isNotEmpty)
              .toList(),
    );
  }
}

class AiCreditQuoteModel {
  const AiCreditQuoteModel({
    required this.id,
    required this.amount,
    required this.unit,
    this.expiresAt,
  });

  final String id;
  final String amount;
  final String unit;
  final DateTime? expiresAt;

  bool hasExpired({DateTime? serverExpiry}) {
    final now = DateTime.now();
    return expiresAt?.isAfter(now) == false ||
        serverExpiry?.isAfter(now) == false;
  }

  factory AiCreditQuoteModel.fromJson(Map<String, dynamic> json) {
    return AiCreditQuoteModel(
      id: _stringValue(json['quote_id']) ?? _stringValue(json['id']) ?? '',
      expiresAt: DateTime.tryParse(_stringValue(json['expires_at']) ?? ''),
      amount: formatAiMinor(_intValue(json['max_units_minor'])),
      unit: _stringValue(json['unit']) ?? 'ед. МОСТ',
    );
  }
}

class AiMemoryModel {
  const AiMemoryModel({
    required this.id,
    required this.scope,
    required this.content,
    this.updatedAt,
  });

  final String id;
  final String scope;
  final String content;
  final DateTime? updatedAt;

  factory AiMemoryModel.fromJson(Map<String, dynamic> json) => AiMemoryModel(
    id: _stringValue(json['id']) ?? _stringValue(json['uuid']) ?? '',
    scope: _stringValue(json['scope']) ?? 'user',
    content: _stringValue(json['content']) ?? _stringValue(json['value']) ?? '',
    updatedAt: _dateTimeValue(json['updated_at']),
  );
}

class AiConversationParticipantModel {
  const AiConversationParticipantModel({
    required this.userId,
    required this.role,
    this.name,
  });

  final String userId;
  final String role;
  final String? name;

  factory AiConversationParticipantModel.fromJson(Map<String, dynamic> json) =>
      AiConversationParticipantModel(
        userId: _stringValue(json['user_id']) ?? _stringValue(json['id']) ?? '',
        role: _stringValue(json['role']) ?? 'viewer',
        name: _stringValue(json['name']),
      );
}

int _intValue(dynamic value) {
  if (value is int) {
    return value;
  }

  if (value is num) {
    return value.toInt();
  }

  return int.tryParse(value?.toString() ?? '') ?? 0;
}

double? _nullableDouble(dynamic value) {
  if (value is num) return value.toDouble();
  return double.tryParse(value?.toString() ?? '');
}

DateTime? _dateTimeValue(dynamic value) {
  final raw = value?.toString();
  if (raw == null || raw.trim().isEmpty) {
    return null;
  }

  return DateTime.tryParse(raw);
}

Map<String, dynamic>? _nullableMap(dynamic value) {
  if (value is Map<String, dynamic>) {
    return value;
  }

  if (value is Map) {
    return value.map((key, item) => MapEntry(key.toString(), item));
  }

  return null;
}

List<dynamic> _asList(dynamic value) {
  if (value is List<dynamic>) {
    return value;
  }

  if (value is List) {
    return value.cast<dynamic>();
  }

  return const <dynamic>[];
}

String? _stringValue(dynamic value) {
  final raw = value?.toString().trim();

  if (raw == null || raw.isEmpty) {
    return null;
  }

  return raw;
}

int? _nullableInt(dynamic value) {
  if (value is int) {
    return value;
  }

  if (value is num) {
    return value.toInt();
  }

  return int.tryParse(value?.toString() ?? '');
}

bool? _nullableBool(dynamic value) {
  if (value is bool) return value;
  if (value == null) return null;
  return _boolValue(value);
}

bool _boolValue(dynamic value) {
  if (value is bool) {
    return value;
  }

  if (value is num) {
    return value != 0;
  }

  final raw = value?.toString().trim().toLowerCase();
  return raw == 'true' || raw == '1' || raw == 'yes';
}

String formatAiMinor(int minor) =>
    '${minor < 0 ? '-' : ''}${minor.abs() ~/ 100}.${(minor.abs() % 100).toString().padLeft(2, '0')}';

class AiCreditPack {
  const AiCreditPack({
    required this.id,
    required this.unitsMinor,
    required this.amountMinor,
  });
  final String id;
  final int unitsMinor;
  final int amountMinor;
  factory AiCreditPack.fromJson(Map<String, dynamic> json) => AiCreditPack(
    id: _stringValue(json['id']) ?? '',
    unitsMinor: _intValue(json['units_minor']),
    amountMinor: _intValue(json['amount_minor']),
  );
}

String? _sourceTitle(Map<String, dynamic>? json) {
  if (json == null) return null;
  final type = _stringValue(
    json['type'] ?? json['entity_type'] ?? json['source_type'],
  );
  final label = switch (type) {
    'estimate' || 'estimate_item' || 'estimate_section' => 'Смета',
    'project' => 'Проект',
    'schedule_task' || 'project_schedule' => 'График работ',
    'contract' => 'Договор',
    'completed_work' => 'Выполненные работы',
    'material' => 'Материал',
    'file_document' || 'assistant_document' => 'Документ',
    _ => 'Источник',
  };
  final id = _stringValue(json['id'] ?? json['entity_id'] ?? json['source_id']);
  return id == null ? label : '$label №$id';
}
