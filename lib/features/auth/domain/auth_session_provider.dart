import 'package:hooks_riverpod/hooks_riverpod.dart';

final authSessionVersionProvider = StateProvider<int>((ref) => 0);

final authOrganizationSwitchCountProvider = StateProvider<int>((ref) => 0);
