import 'site_request_model.dart';

bool matchesSiteRequestSearch(SiteRequestModel request, String? search) {
  final query = search?.trim().toLowerCase() ?? '';
  if (query.isEmpty) return true;
  return <String?>[
    request.title,
    request.description,
    request.notes,
    request.projectName,
    request.userName,
    request.assignedUserName,
    request.groupTitle,
    request.materialName,
    request.requestTypeLabel,
    request.statusLabel,
    request.priorityLabel,
    request.personnelTypeLabel,
    request.equipmentTypeLabel,
  ].any((field) => field?.toLowerCase().contains(query) ?? false);
}
