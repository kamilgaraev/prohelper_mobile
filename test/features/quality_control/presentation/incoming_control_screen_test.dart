import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:prohelpers_mobile/features/quality_control/data/incoming_control_model.dart';
import 'package:prohelpers_mobile/features/quality_control/data/incoming_control_repository.dart';
import 'package:prohelpers_mobile/features/quality_control/data/quality_photo_picker.dart';
import 'package:prohelpers_mobile/features/quality_control/domain/incoming_control_provider.dart';
import 'package:prohelpers_mobile/features/quality_control/presentation/incoming_control_screen.dart';

void main() {
  testWidgets(
    'смена владельца во время выбора фото входного контроля отменяет загрузку',
    (tester) async {
      final owner = StateProvider<String?>((ref) => '7:4:old');
      final picker = _SuspendedPhotoPicker();
      final repository = _RecordingIncomingRepository();
      final container = ProviderContainer(
        overrides: [
          incomingControlOwnerScopeProvider.overrideWith(
            (ref) => ref.watch(owner),
          ),
          qualityPhotoPickerProvider.overrideWithValue(picker),
          incomingControlRepositoryProvider.overrideWithValue(repository),
          incomingControlDetailProvider(11).overrideWith(
            (ref) async => IncomingControlModel.fromJson({
              'id': 11,
              'project_id': 4,
              'version': 2,
              'status': 'accepted',
              'material': {'name': 'Плитка'},
              'available_actions': ['attach'],
            }),
          ),
          incomingControlHistoryProvider(11).overrideWith((ref) async => []),
          incomingControlDependenciesProvider(
            11,
          ).overrideWith((ref) async => const {}),
        ],
      );
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(home: IncomingControlDetailScreen(id: 11)),
        ),
      );
      await tester.pumpAndSettle();
      final button = find.text('Добавить фотографию');
      await tester.scrollUntilVisible(
        button,
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(button);
      await tester.pump();
      expect(picker.started, isTrue);
      container.read(owner.notifier).state = '8:5:new';
      picker.result.complete('old-owner.jpg');
      await tester.pumpAndSettle();
      expect(repository.uploads, 0);
    },
  );

  testWidgets(
    'карточка показывает уведомление о скрытых связях без чужих идентификаторов',
    (tester) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            incomingControlDetailProvider(11).overrideWith(
              (ref) async => IncomingControlModel.fromJson({
                'id': 11,
                'project_id': 4,
                'version': 2,
                'status': 'accepted',
                'material': {'name': 'Гвозди'},
                'available_actions': [],
              }),
            ),
            incomingControlHistoryProvider(11).overrideWith((ref) async => []),
            incomingControlDependenciesProvider(11).overrideWith(
              (ref) async => {
                'redacted': true,
                'redaction_notice': 'Часть связей скрыта в другой организации.',
                'balances': [],
                'movements': [],
                'journal_materials': [],
                'completed_works': [],
                'acts': [],
              },
            ),
          ],
          child: const MaterialApp(home: IncomingControlDetailScreen(id: 11)),
        ),
      );
      await tester.pumpAndSettle();
      final title = find.text('Использование и связанные документы');
      await tester.scrollUntilVisible(
        title,
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(title);
      await tester.pumpAndSettle();
      expect(
        find.text('Часть связей скрыта в другой организации.'),
        findsOneWidget,
      );
      expect(find.textContaining('descendant_project_ids'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
}

class _SuspendedPhotoPicker extends QualityPhotoPicker {
  final result = Completer<String?>();
  bool started = false;

  @override
  Future<String?> pickInitialPhoto() {
    started = true;
    return result.future;
  }
}

class _RecordingIncomingRepository extends IncomingControlRepository {
  _RecordingIncomingRepository() : super(Dio());

  int uploads = 0;

  @override
  Future<void> attach(
    IncomingControlModel record,
    String path, {
    required String idempotencyKey,
    String kind = 'inspection_photo',
    Map<String, String> metadata = const {},
  }) async {
    uploads++;
  }
}
