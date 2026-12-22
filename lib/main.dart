import 'dart:io' show Platform;

import 'package:app_links/app_links.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'src/car/car_bridge.dart';
import 'src/core/contracts.dart';
import 'src/data/data.dart';
import 'src/platform/app_lock_platform.dart';
import 'src/platform/background.dart';
import 'src/platform/push.dart';
import 'src/stepup/approval_key.dart';
import 'src/stepup/broker_pins.dart';
import 'src/ui/app.dart';
import 'src/ui/providers.dart';

/// `--dart-define=AGENTD_APP_FAKE=true` runs on the in-memory fakes (demos,
/// screenshots); otherwise the app uses the real repositories.
const bool useFakes = bool.fromEnvironment('AGENTD_APP_FAKE');

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (useFakes) {
    runApp(buildApp());
    return;
  }
  final store = PrefsSettingsStore();
  final lock = SecureAppLockRepository(biometrics: Platform.isAndroid || Platform.isIOS ? LocalAuthBiometrics() : null);
  // Read before the first frame: a locked app never shows its content first.
  AppLockStatus lockStatus;
  try {
    lockStatus = await lock.status();
  } catch (_) {
    lockStatus = const AppLockStatus();
  }
  runApp(buildApp(data: AppData.create(), settingsStore: store, settings: await store.load(), appLock: lock, appLockStatus: lockStatus));
}

/// Entry point of the Android Auto engine (`CarEngine.kt`): a headless
/// engine with its own repositories, alive while the phone is in the car.
@pragma('vm:entry-point')
Future<void> carMain() => runCarEngine();

/// The app root: on [data] (real repositories), or on the fakes when null.
/// [settingsStore] + [settings] persist the local settings (theme, mutes);
/// [appLock] + [appLockStatus] are the app lock and its state at start.
Widget buildApp({AppData? data, SettingsStore? settingsStore, AppSettings? settings, AppLockRepository? appLock, AppLockStatus? appLockStatus}) {
  if (data == null) return const ProviderScope(child: AgentdApp());
  return ProviderScope(
    overrides: [
      if (settingsStore != null) settingsStoreProvider.overrideWithValue(settingsStore),
      if (settings != null) initialSettingsProvider.overrideWithValue(settings),
      if (appLock != null) appLockRepositoryProvider.overrideWithValue(appLock),
      if (appLockStatus != null) initialAppLockProvider.overrideWithValue(appLockStatus),
      if (Platform.isAndroid || Platform.isIOS) screenOffProvider.overrideWithValue(screenOffEvents()),
      hostsRepositoryProvider.overrideWithValue(data.hosts),
      sessionsRepositoryProvider.overrideWithValue(data.sessions),
      mailRepositoryProvider.overrideWithValue(data.mail),
      powerControlProvider.overrideWithValue(data.power),
      appVersionProvider.overrideWith((ref) => appVersion()),
      boardRepositoryProvider.overrideWithValue(data.board),
      devicesRepositoryProvider.overrideWithValue(data.devices),
      teamRepositoryProvider.overrideWithValue(data.team),
      pushRepositoryProvider.overrideWithValue(data.push),
      if (Platform.isAndroid || Platform.isIOS) pushMessagingProvider.overrideWithValue(FirebasePushMessaging()),
      if (Platform.isAndroid || Platform.isIOS) approvalKeyProvider.overrideWithValue(ChannelApprovalKey()),
      if (Platform.isAndroid || Platform.isIOS)
        brokerPinsProvider.overrideWithValue(StoredBrokerPins(
          read: () => const SecureKeyValueStore().read(StoredBrokerPins.storageKey),
          write: (v) => const SecureKeyValueStore().write(StoredBrokerPins.storageKey, v),
        )),
      provisionServiceProvider.overrideWithValue(data.provision),
      hostKeyPromptsProvider.overrideWithValue(data.hostKeyPrompts),
      if (Platform.isAndroid) backgroundBridgeProvider.overrideWithValue(MethodChannelBackgroundBridge()),
      // agentd://relay?... and agentd://team?... invite links opened from another app.
      if (Platform.isAndroid || Platform.isIOS) appLinksProvider.overrideWithValue(AppLinks().uriLinkStream),
    ],
    child: const AgentdApp(),
  );
}
