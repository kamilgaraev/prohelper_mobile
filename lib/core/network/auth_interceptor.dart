import 'package:dio/dio.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'api_exception.dart';
import '../storage/secure_storage_service.dart';
import '../sync/field_attachment_contract.dart';
import '../sync/site_request_creation.dart';
import '../sync/sync_queue_draft.dart';
import '../../features/auth/domain/auth_provider.dart';
import '../../features/auth/domain/auth_session_provider.dart';

const scopedReadSessionExtra = 'scoped_read_session';
const _attachmentSessionVersionExtra = 'attachment_session_version';

typedef ScopedReadSession = ({String owner, int sessionVersion});

final authRefreshClientFactoryProvider = Provider<Dio Function(BaseOptions)>(
  (ref) => (options) => Dio(options),
);

final authRetryClientFactoryProvider = Provider<Dio Function()>(
  (ref) => () => Dio(),
);

class AuthInterceptor extends Interceptor {
  ({String? scope, int version, Future<String?> token})? _activeRefresh;
  final Ref _ref;

  AuthInterceptor(this._ref);

  @override
  Future<void> onRequest(
    RequestOptions options,
    RequestInterceptorHandler handler,
  ) async {
    if (options.extra['skip_auth'] == true) {
      handler.next(options);
      return;
    }
    if (options.extra.containsKey(attachmentScopeExtra)) {
      options.extra.putIfAbsent(
        _attachmentSessionVersionExtra,
        () => _ref.read(authSessionVersionProvider),
      );
    }

    if (!_requestContextCurrent(options)) {
      handler.reject(_contextChanged(options));
      return;
    }
    if (_hasAuthorizationHeader(options.headers)) {
      handler.next(options);
      return;
    }

    final token = await _ref.read(secureStorageProvider).getToken();
    if (!_requestContextCurrent(options)) {
      handler.reject(_contextChanged(options));
      return;
    }
    if (token != null && token.isNotEmpty) {
      options.headers['Authorization'] = 'Bearer $token';
    } else if (_expectedScope(options) != null || _isOfflineUnlocked()) {
      handler.reject(
        DioException(
          requestOptions: options,
          type: DioExceptionType.connectionError,
          message: 'Sign-in with password is required before server access.',
        ),
      );
      return;
    }
    handler.next(options);
  }

  Object? _expectedScope(RequestOptions options) {
    final readSession = options.extra[scopedReadSessionExtra];
    return options.extra[attachmentScopeExtra] ??
        options.extra[siteRequestCreationScopeExtra] ??
        options.extra[durableCommandScopeExtra] ??
        (readSession is ScopedReadSession ? readSession.owner : null);
  }

  bool _requestContextCurrent(RequestOptions options) {
    final expected = _expectedScope(options);
    final attachmentVersion = options.extra[_attachmentSessionVersionExtra];
    if (attachmentVersion != null &&
        attachmentVersion != _ref.read(authSessionVersionProvider)) {
      return false;
    }
    final readSession = options.extra[scopedReadSessionExtra];
    if (readSession != null &&
        (readSession is! ScopedReadSession ||
            options.method.toUpperCase() != 'GET' ||
            readSession.owner != expected ||
            readSession.sessionVersion !=
                _ref.read(authSessionVersionProvider))) {
      return false;
    }
    if (expected == null) return true;
    return _ref.read(authOrganizationSwitchCountProvider) == 0 &&
        attachmentScopeForAuth(_ref.read(authProvider)) == expected;
  }

  DioException _contextChanged(RequestOptions options) =>
      DioException(requestOptions: options, type: DioExceptionType.cancel);

  bool _isOfflineUnlocked() {
    try {
      final auth = _ref.read(authProvider);
      return auth is AuthAuthenticated && auth.needsReauthentication;
    } catch (_) {
      return false;
    }
  }

  @override
  void onResponse(
    Response<dynamic> response,
    ResponseInterceptorHandler handler,
  ) {
    final options = response.requestOptions;
    if ((options.extra.containsKey(attachmentScopeExtra) ||
            options.extra.containsKey(siteRequestCreationScopeExtra) ||
            options.extra.containsKey(durableCommandScopeExtra) ||
            options.extra.containsKey(scopedReadSessionExtra)) &&
        !_requestContextCurrent(options)) {
      handler.reject(_contextChanged(options));
      return;
    }
    handler.next(response);
  }

  @override
  Future<void> onError(
    DioException err,
    ErrorInterceptorHandler handler,
  ) async {
    final requestOptions = err.requestOptions;
    if (requestOptions.extra['skip_auth'] == true) {
      handler.next(err);
      return;
    }

    if (!_requestContextCurrent(requestOptions)) {
      handler.next(_contextChanged(requestOptions));
      return;
    }

    if (_isInactiveMembership(err)) {
      await _invalidateSession(requestOptions);
      handler.next(err);
      return;
    }

    if (err.response?.statusCode != 401) {
      handler.next(err);
      return;
    }

    final scopedAttachment = requestOptions.extra.containsKey(
      attachmentScopeExtra,
    );
    final attachmentMutation =
        scopedAttachment && requestOptions.method.toUpperCase() != 'GET';

    if (requestOptions.extra.containsKey(siteRequestCreationScopeExtra) &&
        (requestOptions.data is! Map ||
            requestOptions.headers['Idempotency-Key']
                    ?.toString()
                    .trim()
                    .isNotEmpty !=
                true)) {
      handler.next(err);
      return;
    }
    if (requestOptions.extra.containsKey(durableCommandScopeExtra) &&
        requestOptions.headers['Idempotency-Key']
                ?.toString()
                .trim()
                .isNotEmpty !=
            true) {
      handler.next(err);
      return;
    }

    final isLoginRequest = requestOptions.path.endsWith('/auth/login');
    final isRefreshRequest = requestOptions.path.endsWith('/auth/refresh');
    final isRetried = requestOptions.extra['auth_retry'] == true;

    if (isLoginRequest) {
      handler.next(err);
      return;
    }

    if (isRefreshRequest || isRetried) {
      await _invalidateSession(requestOptions);
      handler.next(err);
      return;
    }

    final String? refreshedToken;
    try {
      refreshedToken = await _refreshToken(requestOptions);
    } on DioException catch (refreshError) {
      if (!_requestContextCurrent(requestOptions)) {
        handler.next(_contextChanged(requestOptions));
        return;
      }
      final rejected = _isSessionRejected(refreshError);
      if (rejected) {
        await _invalidateSession(
          requestOptions,
          failedRequest: refreshError.requestOptions,
        );
      }
      handler.next(
        attachmentMutation
            ? (rejected
                ? err
                : err.copyWith(error: const AttachmentMutationNeedsReview()))
            : refreshError.copyWith(requestOptions: requestOptions),
      );
      return;
    } catch (error, stackTrace) {
      handler.next(
        attachmentMutation
            ? err.copyWith(error: const AttachmentMutationNeedsReview())
            : DioException(
              requestOptions: requestOptions,
              error: error,
              stackTrace: stackTrace,
            ),
      );
      return;
    }
    if (!_requestContextCurrent(requestOptions)) {
      handler.next(_contextChanged(requestOptions));
      return;
    }
    if (refreshedToken == null) {
      handler.next(err);
      return;
    }
    if (attachmentMutation) {
      handler.next(err.copyWith(error: const AttachmentMutationNeedsReview()));
      return;
    }

    requestOptions.headers['Authorization'] = 'Bearer $refreshedToken';
    requestOptions.extra = {...requestOptions.extra, 'auth_retry': true};

    try {
      final retryClient = _ref.read(authRetryClientFactoryProvider)();
      if (!_requestContextCurrent(requestOptions) ||
          ((scopedAttachment ||
                  requestOptions.extra.containsKey(scopedReadSessionExtra)) &&
              requestOptions.cancelToken?.isCancelled == true)) {
        handler.next(_contextChanged(requestOptions));
        return;
      }
      if (requestOptions.data case final FormData form
          when requestOptions.extra.containsKey(durableCommandScopeExtra)) {
        requestOptions.data = form.clone();
      }
      final response = await retryClient.fetch<dynamic>(requestOptions);
      if (!_requestContextCurrent(requestOptions)) {
        handler.next(_contextChanged(requestOptions));
        return;
      }
      handler.resolve(response);
    } on DioException catch (retryError) {
      if (!_requestContextCurrent(requestOptions)) {
        handler.next(_contextChanged(requestOptions));
        return;
      }
      if (_isSessionRejected(retryError)) {
        await _invalidateSession(requestOptions);
      }
      handler.next(retryError);
    }
  }

  Future<String?> _refreshToken(RequestOptions requestOptions) async {
    final scope = attachmentScopeForAuth(_ref.read(authProvider));
    final version = _ref.read(authSessionVersionProvider);
    final activeRefresh = _activeRefresh;
    if (activeRefresh != null &&
        activeRefresh.scope == scope &&
        activeRefresh.version == version) {
      return activeRefresh.token;
    }

    final refresh = _performRefresh(requestOptions);
    _activeRefresh = (scope: scope, version: version, token: refresh);
    try {
      return await refresh;
    } finally {
      if (identical(_activeRefresh?.token, refresh)) _activeRefresh = null;
    }
  }

  Future<String?> _performRefresh(RequestOptions requestOptions) async {
    final storage = _ref.read(secureStorageProvider);
    final currentToken = await storage.getToken();
    if (!_requestContextCurrent(requestOptions)) {
      throw _contextChanged(requestOptions);
    }
    if (currentToken == null || currentToken.isEmpty) {
      return null;
    }
    final sentAuthorization = _authorizationHeader(requestOptions);
    if (sentAuthorization != null &&
        sentAuthorization != 'Bearer $currentToken') {
      return currentToken;
    }

    final refreshClient = _ref.read(authRefreshClientFactoryProvider)(
      BaseOptions(
        baseUrl: requestOptions.baseUrl,
        connectTimeout: requestOptions.connectTimeout,
        receiveTimeout: requestOptions.receiveTimeout,
        headers: {
          'Accept': 'application/json',
          'Content-Type': 'application/json',
          'Authorization': 'Bearer $currentToken',
        },
      ),
    );

    if (!_requestContextCurrent(requestOptions)) {
      throw _contextChanged(requestOptions);
    }
    final response = await refreshClient.post('/auth/refresh');
    if (!_requestContextCurrent(requestOptions)) {
      throw _contextChanged(requestOptions);
    }
    final responseData = response.data;
    final payload =
        responseData is Map<String, dynamic> ? responseData['data'] : null;
    final refreshedToken =
        payload is Map<String, dynamic> ? payload['token'] : null;

    if (refreshedToken is String && refreshedToken.isNotEmpty) {
      await storage.mutateAuth(() async {
        if (await storage.getToken() != currentToken ||
            !_requestContextCurrent(requestOptions)) {
          throw _contextChanged(requestOptions);
        }
        await storage.saveToken(refreshedToken);
        await storage.rebindOfflineAuthToken(refreshedToken);
      });
      return refreshedToken;
    }

    throw DioException(
      requestOptions: requestOptions,
      response: response,
      error: const FormatException('Missing token in refresh response'),
    );
  }

  Future<void> _invalidateSession(
    RequestOptions requestOptions, {
    RequestOptions? failedRequest,
  }) async {
    final storage = _ref.read(secureStorageProvider);
    await storage.mutateAuth(() async {
      final currentToken = await storage.getToken();
      final authorization = _authorizationHeader(
        failedRequest ?? requestOptions,
      );
      if (!_requestContextCurrent(requestOptions) ||
          currentToken == null ||
          (authorization != null && authorization != 'Bearer $currentToken')) {
        return;
      }
      await storage.clearAccessToken();
      if (_requestContextCurrent(requestOptions)) {
        _ref.read(authSessionVersionProvider.notifier).state++;
      }
    });
  }

  bool _isSessionRejected(DioException error) {
    return error.response?.statusCode == 401 || _isInactiveMembership(error);
  }

  bool _isInactiveMembership(DioException error) {
    final data = error.response?.data;
    return error.response?.statusCode == 403 &&
        data is Map<String, dynamic> &&
        data['code'] == 'organization_membership_inactive';
  }

  String? _authorizationHeader(RequestOptions options) {
    for (final header in options.headers.entries) {
      if (header.key.toLowerCase() == 'authorization') {
        return header.value?.toString();
      }
    }
    return null;
  }

  bool _hasAuthorizationHeader(Map<String, dynamic> headers) {
    return headers.keys.any((key) => key.toLowerCase() == 'authorization');
  }
}
