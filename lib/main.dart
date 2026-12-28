import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'core/localization/most_localizations.dart';
import 'core/storage/encrypted_local_file_cache.dart';
import 'core/sync/sync_queue_provider.dart';
import 'core/sync/sync_retry_schedule.dart';
import 'core/widgets/app_loading_state.dart';
import 'core/widgets/mobile_app_shell.dart';
import 'core/theme/pro_theme.dart';
import 'core/theme/theme_mode_provider.dart';
import 'features/auth/domain/auth_provider.dart';
import 'features/auth/presentation/lock_screen.dart';
import 'features/auth/presentation/login_screen.dart';
import 'features/auth/presentation/quick_unlock_settings_screen.dart';
import 'features/projects/domain/projects_provider.dart';
import 'features/projects/presentation/project_selection_screen.dart';
import 'features/notifications/data/mobile_push_service.dart';
import 'features/notifications/data/push_message.dart';
import 'features/notifications/data/push_message_target.dart';
import 'features/notifications/domain/notifications_provider.dart';
import 'features/notifications/presentation/notification_detail_screen.dart';
import 'features/notifications/presentation/notifications_screen.dart';
import 'features/site_requests/data/site_requests_repository.dart';
import 'features/site_requests/presentation/screens/site_request_detail_screen.dart';
import 'features/construction_journal/data/construction_journal_repository.dart';
import 'features/construction_journal/presentation/journal_entry_detail_screen.dart';
import 'features/schedule/data/schedule_repository.dart';
import 'features/schedule/presentation/schedule_details_screen.dart';
import 'features/warehouse/data/warehouse_repository.dart';
import 'features/warehouse/presentation/warehouse_tasks_screen.dart';

bool authTransitionClosesRoutes(AuthState? previous, AuthState next) =>
    previous is AuthAuthenticated && next is! AuthAuthenticated;

final GlobalKey<NavigatorState> mostNavigatorKey = GlobalKey<NavigatorState>();

enum _PushContextResult { ready, waiting, unavailable }

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await EncryptedLocalFileCache().clearTemporaryPlaintext();
  final pushReady = await MobilePushService.initialize();
  runApp(ProviderScope(child: MostApp(pushReady: pushReady)));
}

class MostApp extends ConsumerStatefulWidget {
  const MostApp({super.key, this.pushReady = false});

  final bool pushReady;

  @override
  ConsumerState<MostApp> createState() => _MostAppState();
}

class _MostAppState extends ConsumerState<MostApp> with WidgetsBindingObserver {
  final Connectivity _connectivity = Connectivity();
  late final MobilePushService _pushService;
  StreamSubscription<PushMessage>? _foregroundPushSubscription;
  StreamSubscription<PushMessage>? _openedPushSubscription;
  StreamSubscription<List<ConnectivityResult>>? _connectivitySubscription;
  Timer? _queueRetryTimer;
  Future<void>? _queueRetryInFlight;
  bool? _connectivityAvailable;
  PushMessage? _pendingOpenedMessage;
  bool _pushNavigationScheduled = false;
  bool _pushNavigationInProgress = false;
  final Set<String> _handledPushMessages = <String>{};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(ref.read(authProvider.notifier).checkAuth());
    _pushService = ref.read(mobilePushServiceProvider);
    _foregroundPushSubscription = _pushService.foregroundMessages.listen(
      _onForegroundPush,
    );
    _openedPushSubscription = _pushService.openedMessages.listen(_onOpenedPush);
    ref.listenManual<AuthState>(authProvider, (previous, state) {
      unawaited(_pushService.setAuthenticated(state is AuthAuthenticated));
      if (authTransitionClosesRoutes(previous, state)) {
        _closeOpenedRoutes();
      }
      if (state is AuthAuthenticated &&
          state.isOnlineVerified &&
          !(previous is AuthAuthenticated && previous.isOnlineVerified)) {
        _scheduleQuickUnlockOffer();
      }
      if (state is AuthAuthenticated) {
        unawaited(_retryOfflineQueue());
        _scheduleOpenPendingPush();
      } else {
        _queueRetryTimer?.cancel();
      }
    });
    ref.listenManual<ProjectsState>(projectsProvider, (_, state) {
      if (state.selectedProject != null) _scheduleOpenPendingPush();
    });
    unawaited(_pushService.start(pushReady: widget.pushReady));
    unawaited(_watchConnectivity());
  }

  Future<void> _watchConnectivity() async {
    try {
      final initial = await _connectivity.checkConnectivity();
      if (!mounted) return;
      _connectivityAvailable = _hasNetwork(initial);
      if (_connectivityAvailable == true) unawaited(_retryOfflineQueue());
      _connectivitySubscription = _connectivity.onConnectivityChanged.listen((
        results,
      ) {
        final available = _hasNetwork(results);
        if (_connectivityAvailable == false && available) {
          unawaited(_retryOfflineQueue());
        } else if (!available) {
          _queueRetryTimer?.cancel();
        }
        _connectivityAvailable = available;
      });
    } catch (_) {}
  }

  bool _hasNetwork(List<ConnectivityResult> results) =>
      results.any((result) => result != ConnectivityResult.none);

  Future<void> _retryOfflineQueue() {
    return _queueRetryInFlight ??= _retryOfflineQueueOnce().whenComplete(() {
      _queueRetryInFlight = null;
    });
  }

  Future<void> _retryOfflineQueueOnce() async {
    if (!mounted) return;
    if (ref.read(authProvider) is! AuthAuthenticated) return;
    _queueRetryTimer?.cancel();
    try {
      await ref.read(syncQueueProvider.notifier).retryPending();
    } catch (_) {}
    if (!mounted || _connectivityAvailable != true) return;
    try {
      final service = await ref.read(syncQueueServiceProvider.future);
      final scope = service.currentScope;
      final operations = await service.all();
      if (!mounted ||
          _connectivityAvailable != true ||
          scope != service.currentScope) {
        return;
      }
      final delay = nextSyncRetryDelay(
        operations,
        scope: scope,
        now: DateTime.now(),
      );
      if (delay != null) {
        _queueRetryTimer = Timer(delay, () => unawaited(_retryOfflineQueue()));
      }
    } catch (_) {}
  }

  void _onForegroundPush(PushMessage message) {
    if (ref.read(authProvider) is! AuthAuthenticated) return;
    final notifier = ref.read(notificationsProvider.notifier);
    unawaited(notifier.load(refresh: true));
    unawaited(notifier.refreshUnreadCount());
  }

  void _onOpenedPush(PushMessage message) {
    final messageId = message.messageId;
    if (messageId != null && !_handledPushMessages.add(messageId)) return;
    _pendingOpenedMessage = message;
    if (ref.read(authProvider) is AuthAuthenticated) _scheduleOpenPendingPush();
  }

  bool _quickUnlockOfferScheduled = false;

  void _closeOpenedRoutes() {
    final navigator = mostNavigatorKey.currentState;
    if (navigator == null || !navigator.mounted) return;
    navigator.popUntil((route) => route.isFirst);
  }

  void _scheduleQuickUnlockOffer() {
    if (_quickUnlockOfferScheduled) return;
    _quickUnlockOfferScheduled = true;
    unawaited(
      Future<void>.delayed(const Duration(seconds: 1), () async {
        _quickUnlockOfferScheduled = false;
        final navigatorContext = mostNavigatorKey.currentContext;
        final auth = ref.read(authProvider);
        if (!mounted ||
            navigatorContext == null ||
            !navigatorContext.mounted ||
            auth is! AuthAuthenticated ||
            !auth.isOnlineVerified) {
          return;
        }
        await offerQuickUnlockSetup(navigatorContext, ref);
      }).catchError((Object _) {}),
    );
  }

  void _scheduleOpenPendingPush() {
    if (_pushNavigationScheduled || _pushNavigationInProgress) return;
    _pushNavigationScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _pushNavigationScheduled = false;
      final message = _pendingOpenedMessage;
      final context = mostNavigatorKey.currentContext;
      if (message == null || context == null) return;
      _pushNavigationInProgress = true;
      unawaited(
        _openPendingPush(message, context).whenComplete(() {
          _pushNavigationInProgress = false;
        }),
      );
    });
  }

  Future<void> _openPendingPush(
    PushMessage message,
    BuildContext context,
  ) async {
    final pushTarget = PushMessageTarget.fromData(message.data);
    if (ref.read(authProvider) is! AuthAuthenticated) return;
    final contextResult = await _preparePushContext(pushTarget);
    if (contextResult == _PushContextResult.waiting) return;
    final projectsAtStart = ref.read(projectsProvider);
    final authAtStart = ref.read(authProvider);
    if (authAtStart is! AuthAuthenticated) return;
    final sessionIdentity = authAtStart.sessionIdentity;
    final projectId = projectsAtStart.selectedProject?.serverId;

    Widget? destination;
    final target = pushTarget.destination;
    if (target != null) {
      try {
        destination = switch (target.type) {
          PushDestinationType.siteRequest => await _siteRequestDestination(
            target.id,
          ),
          PushDestinationType.journalEntry => await _journalDestination(
            target.id,
          ),
          PushDestinationType.schedule => await _scheduleDestination(target.id),
          PushDestinationType.warehouseTask => await _warehouseDestination(
            target.parentId!,
            target.id,
          ),
        };
      } catch (_) {
        destination = null;
      }
    }

    final currentAuth = ref.read(authProvider);
    final currentProject = ref.read(projectsProvider).selectedProject;
    if (!context.mounted ||
        currentAuth is! AuthAuthenticated ||
        currentAuth.sessionIdentity != sessionIdentity ||
        currentProject?.serverId != projectId) {
      _pendingOpenedMessage = message;
      return;
    }
    destination ??=
        pushTarget.notificationId?.isNotEmpty == true
            ? NotificationDetailScreen(
              notificationId: pushTarget.notificationId!,
            )
            : const NotificationsScreen();
    _pendingOpenedMessage = null;
    unawaited(
      Navigator.of(
        context,
      ).push(MaterialPageRoute<void>(builder: (_) => destination!)),
    );
    final notifier = ref.read(notificationsProvider.notifier);
    unawaited(notifier.load(refresh: true));
    unawaited(notifier.refreshUnreadCount());
  }

  Future<_PushContextResult> _preparePushContext(
    PushMessageTarget target,
  ) async {
    var auth = ref.read(authProvider);
    if (auth is! AuthAuthenticated) return _PushContextResult.waiting;

    if (target.organizationId != null &&
        target.organizationId != auth.user.currentOrganizationId) {
      final hasOrganization = auth.user.organizations.any(
        (organization) =>
            int.tryParse(organization['id']?.toString() ?? '') ==
            target.organizationId,
      );
      if (!hasOrganization) return _PushContextResult.unavailable;
      try {
        await ref
            .read(authProvider.notifier)
            .switchOrganization(target.organizationId!);
      } catch (_) {
        return _PushContextResult.waiting;
      }
      final updatedAuth = ref.read(authProvider);
      if (updatedAuth is! AuthAuthenticated ||
          updatedAuth.user.currentOrganizationId != target.organizationId) {
        return _PushContextResult.waiting;
      }
    }

    var projects = ref.read(projectsProvider);
    if (!projects.hasLoaded) {
      await ref.read(projectsProvider.notifier).loadProjects();
      projects = ref.read(projectsProvider);
    }

    final projectId = target.projectId;
    if (projectId == null) {
      return projects.selectedProject == null
          ? _PushContextResult.waiting
          : _PushContextResult.ready;
    }
    final accessibleProjects = projects.projects
        .where((project) => project.serverId == projectId)
        .toList(growable: false);
    if (accessibleProjects.isEmpty) return _PushContextResult.unavailable;
    final accessibleProject = accessibleProjects.first;
    if (projects.selectedProject?.serverId != projectId) {
      ref.read(projectsProvider.notifier).selectProject(accessibleProject);
    }
    return _PushContextResult.ready;
  }

  Future<Widget> _siteRequestDestination(int id) async {
    await ref.read(siteRequestsRepositoryProvider).fetchSiteRequestDetails(id);
    return SiteRequestDetailScreen(id: id);
  }

  Future<Widget> _journalDestination(int entryId) async {
    final entry = await ref
        .read(constructionJournalRepositoryProvider)
        .fetchEntryDetail(entryId);
    return JournalEntryDetailScreen(
      journalId: entry.journalId,
      entryId: entryId,
    );
  }

  Future<Widget> _scheduleDestination(int id) async {
    await ref.read(scheduleRepositoryProvider).fetchScheduleDetails(id);
    return ScheduleDetailsScreen(scheduleId: id);
  }

  Future<Widget> _warehouseDestination(int warehouseId, int taskId) async {
    final repository = ref.read(warehouseRepositoryProvider);
    await repository.fetchTask(warehouseId, taskId);
    final summary = await repository.fetchWarehouseSummary();
    return WarehouseTasksScreen(
      summary: summary,
      initialWarehouseId: warehouseId,
      initialEntityType: 'task',
      initialEntityId: taskId,
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_pushService.start(pushReady: widget.pushReady));
      unawaited(_retryOfflineQueue());
      if (ref.read(authProvider) is AuthAuthenticated) {
        unawaited(_pushService.setAuthenticated(true));
      }
      _scheduleOpenPendingPush();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_foregroundPushSubscription?.cancel());
    unawaited(_openedPushSubscription?.cancel());
    unawaited(_connectivitySubscription?.cancel());
    _queueRetryTimer?.cancel();
    unawaited(_pushService.dispose());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final authState = ref.watch(authProvider);
    final projectsState = ref.watch(projectsProvider);
    final Widget home;

    if (authState is AuthAuthenticated) {
      home =
          projectsState.selectedProject != null
              ? const MobileAppShell()
              : const ProjectSelectionScreen();
    } else if (authState is AuthLocked) {
      home = const LockScreen();
    } else if (authState is AuthInitial) {
      home = const Scaffold(
        body: AppLoadingState(message: 'Проверяем сессию', minHeight: 156),
      );
    } else {
      home = const LoginScreen();
    }

    return MaterialApp(
      navigatorKey: mostNavigatorKey,
      title: 'МОСТ',
      debugShowCheckedModeBanner: false,
      theme: MostTheme.lightTheme,
      darkTheme: MostTheme.darkTheme,
      themeMode: ref.watch(themeModeProvider),
      locale: MostLocalizations.ru,
      localizationsDelegates: MostLocalizations.delegates,
      supportedLocales: MostLocalizations.supportedLocales,
      builder: (context, child) {
        return AnnotatedRegion<SystemUiOverlayStyle>(
          value: MostTheme.systemUiOverlayStyleFor(
            Theme.of(context).brightness,
          ),
          child: child ?? const SizedBox.shrink(),
        );
      },
      home: home,
    );
  }
}
