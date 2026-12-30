import '../network/mobile_api_response.dart';
import 'queued_sync_operation.dart';

const siteRequestCreationScopeExtra = 'site_request_creation_scope';

bool isSiteRequestCreation(QueuedSyncOperation operation) =>
    operation.moduleSlug == 'site_requests' &&
    operation.operationType == 'create_site_request' &&
    operation.method.toUpperCase() == 'POST' &&
    operation.endpoint == '/site-requests';

int? siteRequestPositiveId(Object? value) {
  final id = int.tryParse('${value ?? ''}');
  return id != null && id > 0 ? id : null;
}

({int id, String? status})? confirmedSiteRequestCreation(
  int? httpStatus,
  Object? responseBody, {
  required int? expectedProjectId,
  SiteRequestOutboxScope? expectedScope,
}) {
  if (httpStatus == null ||
      httpStatus < 200 ||
      httpStatus >= 300 ||
      (responseBody is Map && responseBody['success'] == false)) {
    return null;
  }

  final data = MobileApiResponse.dataMap(responseBody);
  final candidate = switch (data) {
    {'primary_request': final primary} => primary,
    {'requests': final List requests} => requests.firstOrNull,
    _ => data,
  };
  if (candidate is! Map<String, dynamic>) return null;
  final id = siteRequestPositiveId(candidate['id']);
  final projectId = siteRequestPositiveId(candidate['project_id']);
  if (id == null ||
      (expectedProjectId != null && projectId != expectedProjectId)) {
    return null;
  }
  if (expectedScope != null &&
      ((candidate.containsKey('organization_id') &&
              siteRequestPositiveId(candidate['organization_id']) !=
                  expectedScope.organizationId) ||
          (candidate.containsKey('user_id') &&
              siteRequestPositiveId(candidate['user_id']) !=
                  expectedScope.userId))) {
    return null;
  }
  return (
    id: id,
    status: switch (candidate['status']) {
      final String status => status,
      _ => null,
    },
  );
}

typedef SiteRequestOutboxScope =
    ({String owner, int userId, int organizationId, int projectId});

SiteRequestOutboxScope? siteRequestOutboxScope(String? owner, int? projectId) {
  if (owner == null || projectId == null || projectId <= 0) return null;
  final parts = owner.split(':');
  if (parts.length < 3 || parts[2].isEmpty) return null;
  final userId = siteRequestPositiveId(parts[0]);
  final organizationId = siteRequestPositiveId(parts[1]);
  if (userId == null || organizationId == null) return null;
  return (
    owner: owner,
    userId: userId,
    organizationId: organizationId,
    projectId: projectId,
  );
}

class SiteRequestCreationReceipt {
  const SiteRequestCreationReceipt({
    required this.operationId,
    required this.serverId,
    required this.createdAt,
    required this.serverStatus,
  });

  static const retention = Duration(days: 7);

  final int operationId;
  final int serverId;
  final DateTime createdAt;
  final String? serverStatus;
}
