import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prohelpers_mobile/core/network/api_exception.dart';

void main() {
  test('normalizes unauthenticated server message with punctuation', () {
    final exception = ApiException.fromDio(
      DioException(
        requestOptions: RequestOptions(
          path: '/mobile/workforce/attendance/self',
        ),
        response: Response<dynamic>(
          requestOptions: RequestOptions(
            path: '/mobile/workforce/attendance/self',
          ),
          statusCode: 401,
          data: const <String, dynamic>{'message': 'Unauthenticated.'},
        ),
        type: DioExceptionType.badResponse,
      ),
    );

    expect(exception.message, 'Сессия истекла. Выполните вход заново.');
  });

  test('normalizes independent organization service authorization errors', () {
    for (final (code, status, expected) in [
      (
        'ai_assistant.access_denied',
        403,
        'Недостаточно прав для этого действия.',
      ),
      ('ai_assistant.unauthorized', 401, 'Пользователь не авторизован.'),
    ]) {
      final request = RequestOptions(path: '/ai-assistant/documents/settings');
      final exception = ApiException.fromDio(
        DioException(
          requestOptions: request,
          response: Response<dynamic>(
            requestOptions: request,
            statusCode: status,
            data: {'message': code},
          ),
          type: DioExceptionType.badResponse,
        ),
      );
      expect(exception.message, expected);
      expect(exception.statusCode, status);
    }
  });

  test('explains certificate failures caused by incorrect device date', () {
    final exception = ApiException.fromDio(
      DioException(
        requestOptions: RequestOptions(path: '/auth/login'),
        type: DioExceptionType.unknown,
        error: const HandshakeException(
          'CERTIFICATE_VERIFY_FAILED: certificate is not yet valid',
        ),
      ),
      fallbackMessage: 'Не удалось выполнить вход.',
    );

    expect(
      exception.message,
      'Проверьте дату и время на устройстве, затем повторите вход.',
    );
  });
}
