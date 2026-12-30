import 'package:flutter_test/flutter_test.dart';
import 'package:prohelpers_mobile/features/schedule/data/schedule_model.dart';

void main() {
  test('parses overview only from complete schedule contract', () {
    final overview = ScheduleOverviewModel.fromJson({
      'project': {'id': 15, 'name': 'Дом 300м Царево'},
      'summary': {
        'total_schedules': 1,
        'active_schedules': 1,
        'completed_schedules': 0,
        'average_progress_percent': 66.67,
      },
      'schedules': [
        {
          'id': 1,
          'project_id': 15,
          'name': 'Фундамент',
          'status': 'active',
          'status_label': 'Активный',
          'status_color': '#3B82F6',
          'overall_progress_percent': 66.67,
          'progress_method': 'hours',
          'ready_for_completion': false,
          'completion_blockers': ['Не все работы подтверждены.'],
          'progress_color': '#3B82F6',
          'health_status': 'at_risk',
          'critical_path_calculated': true,
          'tasks_count': 5,
          'completed_tasks_count': 2,
          'overdue_tasks_count': 1,
        },
      ],
    });

    expect(overview.project.name, 'Дом 300м Царево');
    expect(overview.summary.averageProgressPercent, 66.67);
    final schedule = overview.schedules.single;
    expect(schedule.statusLabel, 'Активный');
    expect(schedule.overallProgressPercent, 66.67);
    expect(schedule.progressMethod, ScheduleProgressMethod.hours);
    expect(schedule.readyForCompletion, isFalse);
    expect(schedule.completionBlockers, ['Не все работы подтверждены.']);
    expect(schedule.isCompleted, isFalse);
  });

  test(
    'график принимает конечные состояния и отклоняет неизвестную оценку',
    () {
      ScheduleItemModel decode(String status, String? health) =>
          ScheduleItemModel.fromJson({
            'id': 12,
            'project_id': 15,
            'name': 'План объекта',
            'status': status,
            'status_label': status == 'completed' ? 'Завершён' : 'Отменён',
            'status_color': '#007AFF',
            'overall_progress_percent': status == 'completed' ? 100 : 75,
            'progress_color': '#007AFF',
            'health_status': health,
            'critical_path_calculated': false,
            'tasks_count': 4,
            'completed_tasks_count': status == 'completed' ? 4 : 3,
            'overdue_tasks_count': 0,
          });

      expect(decode('completed', 'completed').healthStatus, 'completed');
      expect(decode('cancelled', 'cancelled').healthStatus, 'cancelled');
      expect(decode('completed', null).healthStatus, isNull);
      expect(() => decode('completed', 'unrecognized'), throwsFormatException);
    },
  );

  test('rejects missing overview summary', () {
    expect(
      () => ScheduleOverviewModel.fromJson({
        'project': {'id': 15, 'name': 'Дом 300м Царево'},
        'schedules': [],
      }),
      throwsFormatException,
    );
  });

  test('rejects unknown schedule and task statuses', () {
    expect(
      () => ScheduleItemModel.fromJson({
        'id': 1,
        'project_id': 15,
        'name': 'Фундамент',
        'status': 'started',
        'status_label': 'Начат',
        'status_color': '#3B82F6',
        'overall_progress_percent': 42.5,
        'progress_color': '#3B82F6',
        'critical_path_calculated': true,
        'tasks_count': 5,
        'completed_tasks_count': 2,
        'overdue_tasks_count': 1,
      }),
      throwsFormatException,
    );

    expect(
      () => ScheduleTaskModel.fromJson({
        'id': 7,
        'name': 'Армирование',
        'task_type': 'activity',
        'task_type_label': 'Работа',
        'status': 'not_started',
        'status_label': 'Не начата',
        'status_color': '#6B7280',
        'progress_percent': 0,
        'is_critical': false,
        'level': 0,
        'children_count': 0,
      }),
      throwsFormatException,
    );
  });
}
