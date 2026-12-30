import 'dart:async';

import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../../core/sync/sync_queue_provider.dart';
import '../../../core/sync/sync_queue_service.dart';

typedef SiteRequestAttachmentDeliveryKey =
    ({String scope, int requestId, int? projectId});

final siteRequestAttachmentDeliveryProvider = StreamProvider.autoDispose.family<
  List<SiteRequestAttachmentDelivery>,
  SiteRequestAttachmentDeliveryKey
>((ref, key) {
  final queue = ref.watch(syncQueueServiceProvider).valueOrNull;
  if (queue == null) return const Stream.empty();

  return Stream.multi((controller) {
    void emit() => controller.addSync(
      queue.siteRequestAttachmentDeliveries(
        scope: key.scope,
        requestId: key.requestId,
        projectId: key.projectId,
      ),
    );

    final changes = queue.changes.listen((_) => emit());
    controller.onCancel = changes.cancel;
    emit();
  });
});
