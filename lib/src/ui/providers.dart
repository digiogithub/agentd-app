// Riverpod providers consumed by the UI. The repository providers default to
// the in-memory fakes; lib/main.dart overrides them with the real
// repositories of lib/src/data (unless AGENTD_APP_FAKE=true):
//
//   ProviderScope(overrides: [
//     hostsRepositoryProvider.overrideWithValue(data.hosts),
//     sessionsRepositoryProvider.overrideWithValue(data.sessions),
//     mailRepositoryProvider.overrideWithValue(data.mail),
//     boardRepositoryProvider.overrideWithValue(data.board),
//     devicesRepositoryProvider.overrideWithValue(data.devices),
//     teamRepositoryProvider.overrideWithValue(data.team),
//     watchRepositoryProvider.overrideWithValue(data.watch),
//     provisionServiceProvider.overrideWithValue(data.provision),
//     hostKeyPromptsProvider.overrideWithValue(data.hostKeyPrompts),
//   ], child: const AgentdApp())

import '../platform/background.dart';
import '../platform/push.dart';
import 'dart:convert';

import 'package:flutter/widgets.dart' show BuildContext;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/contracts.dart';
import '../stepup/approval_key.dart';
import '../stepup/broker_pins.dart';
import 'fakes/fake_app_lock_repository.dart';
import 'fakes/fake_repositories.dart';
import 'fakes/fake_team_repository.dart';
import 'fakes/fake_watch_repository.dart';
import 'screens/qr_scan_screen.dart';

final hostsRepositoryProvider = Provider<HostsRepository>((ref) => FakeHostsRepository());
final sessionsRepositoryProvider = Provider<SessionsRepository>((ref) => FakeSessionsRepository());
final mailRepositoryProvider = Provider<MailRepository>((ref) => FakeMailRepository());

/// Battery saver level shared with the real repositories (main.dart
/// overrides it with AppData.power; the app sets it from the settings).
final powerControlProvider = Provider<PowerControl>((ref) => PowerControl());

/// The installed version, "1.11.7" (main.dart overrides it from the
/// platform; empty when unknown).
final appVersionProvider = FutureProvider<String>((ref) async => '');
final boardRepositoryProvider = Provider<BoardRepository>((ref) => FakeBoardRepository());
final provisionServiceProvider = Provider<ProvisionService>((ref) => FakeProvisionService());
final devicesRepositoryProvider = Provider<DevicesRepository>((ref) => FakeDevicesRepository(ref.watch(hostsRepositoryProvider)));

/// Team channels (agentd-hub) through each host's daemon.
final teamRepositoryProvider = Provider<TeamRepository>((ref) => FakeTeamRepository());

/// The teams a host's daemon is linked to (empty when none or unsupported).
final teamStatusProvider = AsyncNotifierProvider.autoDispose.family<TeamStatusNotifier, List<TeamStatus>, String>(TeamStatusNotifier.new, retry: (_, _) => null);

class TeamStatusNotifier extends AsyncNotifier<List<TeamStatus>> {
  TeamStatusNotifier(this.hostId);
  final String hostId;

  @override
  Future<List<TeamStatus>> build() {
    final repo = ref.watch(teamRepositoryProvider);
    // Read again on team status/roster events.
    final sub = repo.events(hostId).where((e) => e.kind == 'status' || e.kind == 'roster').listen((e) {
      if (e.isUnlinked) _drop(e.team);
      ref.invalidateSelf();
    });
    ref.onDispose(sub.cancel);
    return repo.status(hostId);
  }

  /// The host left [team]: it goes now, also when the next read fails, with
  /// what the app kept about it (the host may join it again later).
  void _drop(String team) {
    final now = state.value;
    if (now != null) state = AsyncData([for (final t in now) if (t.team != team) t]);
    final k = (host: hostId, team: team);
    ref.invalidate(teamBoardViewProvider(k));
    ref.invalidate(teamLeaseEscalationsProvider(k));
  }
}

/// Whether the host's daemon can leave a team (agentd `team_unlink`).
final teamCanUnlinkProvider = FutureProvider.autoDispose.family<bool, String>((ref, hostId) => ref.watch(teamRepositoryProvider).canUnlink(hostId), retry: (_, _) => null);

/// One team of one host: the key of the team providers.
typedef TeamRef = ({String host, String team});

/// Reads a team provider again on the `team.*` events of [kinds] for its
/// host and team (events without a team count for every team).
void _reReadOnTeamEvents(Ref ref, TeamRef k, Set<String> kinds) {
  final sub = ref
      .watch(teamRepositoryProvider)
      .events(k.host)
      .where((e) => kinds.contains(e.kind) && (e.team.isEmpty || e.team == k.team))
      .listen((_) => ref.invalidateSelf());
  ref.onDispose(sub.cancel);
}

/// The cross asks of a team as this user sees them, split by what they
/// need: [review] (this user is a reviewer, the ask waits for the review),
/// [owner] (this user's agent asked; the ask waits for this user's
/// confirmation) and [closed] (confirmed, rejected, expired, cancelled),
/// newest first.
class TeamAskLists {
  const TeamAskLists({this.review = const [], this.owner = const [], this.open = const [], this.closed = const []});

  factory TeamAskLists.of({required List<TeamAsk> asReviewer, required List<TeamAsk> asOwner}) {
    const closedStates = {TeamAskState.confirmed, TeamAskState.rejected, TeamAskState.expired, TeamAskState.cancelled, TeamAskState.verifyFailed};
    final seen = <String>{};
    final all = [
      for (final a in [...asReviewer, ...asOwner])
        if (seen.add(a.ask)) a,
    ];
    int newest(TeamAsk a, TeamAsk b) => b.created.compareTo(a.created);
    return TeamAskLists(
      review: [for (final a in asReviewer) if (a.state == TeamAskState.pendingReviewer) a]..sort(newest),
      owner: [for (final a in asOwner) if (a.state == TeamAskState.pendingOwner || a.state == TeamAskState.pendingOwnerPre) a]..sort(newest),
      open: [for (final a in asOwner) if (a.state == TeamAskState.pendingReviewer) a]..sort(newest),
      closed: [for (final a in all) if (closedStates.contains(a.state)) a]..sort(newest),
    );
  }

  final List<TeamAsk> review;
  final List<TeamAsk> owner;

  /// This user's agents' asks still waiting for their reviewer.
  final List<TeamAsk> open;
  final List<TeamAsk> closed;

  /// Asks that wait for this user (to review or to confirm).
  int get waiting => review.length + owner.length;
}

final teamAsksProvider = FutureProvider.autoDispose.family<TeamAskLists, TeamRef>((ref, k) async {
  _reReadOnTeamEvents(ref, k, const {'ask'});
  final repo = ref.watch(teamRepositoryProvider);
  final r = await Future.wait([repo.asks(k.host, k.team, TeamAskRole.reviewer), repo.asks(k.host, k.team, TeamAskRole.owner)]);
  return TeamAskLists.of(asReviewer: r[0], asOwner: r[1]);
}, retry: (_, _) => null);

/// The checked roster of a team.
final teamRosterProvider = FutureProvider.autoDispose.family<TeamRoster, TeamRef>((ref, k) {
  _reReadOnTeamEvents(ref, k, const {'roster'});
  return ref.watch(teamRepositoryProvider).roster(k.host, k.team);
}, retry: (_, _) => null);

/// Members and devices waiting for an admin (admins only).
final teamPendingProvider = FutureProvider.autoDispose.family<TeamPending, TeamRef>((ref, k) {
  _reReadOnTeamEvents(ref, k, const {'roster', 'status', 'pending'});
  return ref.watch(teamRepositoryProvider).pending(k.host, k.team);
}, retry: (_, _) => null);

/// What the team board shows: the viewer's groups (default), one group
/// ([group] set) or the whole team ([scope] team, admins).
typedef TeamBoardView = ({TeamBoardScope scope, String group});

class TeamBoardViewNotifier extends Notifier<TeamBoardView> {
  TeamBoardViewNotifier(this.team);
  final TeamRef team;

  @override
  TeamBoardView build() => (scope: TeamBoardScope.groups, group: '');

  void set(TeamBoardView v) => state = v;
}

/// The board view picked per team (the group selector of the team screen).
final teamBoardViewProvider = NotifierProvider.family<TeamBoardViewNotifier, TeamBoardView, TeamRef>(TeamBoardViewNotifier.new);

/// Lease escalations seen on this host's `team.lease` events since the team
/// was first shown, by lease id (deadlock | refused | unanswered |
/// eta_passed). A lease that is granted again or ends drops out. The daemon's
/// listing may carry the reason too (`TeamLease.escalation`), which wins.
class TeamLeaseEscalationsNotifier extends Notifier<Map<String, String>> {
  TeamLeaseEscalationsNotifier(this.team);
  final TeamRef team;

  @override
  Map<String, String> build() {
    final sub = ref
        .watch(teamRepositoryProvider)
        .events(team.host)
        .where((e) => e.kind == 'lease' && e.lease.isNotEmpty && (e.team.isEmpty || e.team == team.team))
        .listen(_on);
    ref.onDispose(sub.cancel);
    return const {};
  }

  void _on(TeamEvent e) {
    if (e.isLeaseEscalation) {
      if (state[e.lease] != e.reason) state = {...state, e.lease: e.reason};
    } else if (e.state != 'requested' && state.containsKey(e.lease)) {
      state = {...state}..remove(e.lease);
    }
  }
}

final teamLeaseEscalationsProvider = NotifierProvider.family<TeamLeaseEscalationsNotifier, Map<String, String>, TeamRef>(TeamLeaseEscalationsNotifier.new);

/// The team board (people, sessions, open asks, leases) in the picked view.
final teamBoardProvider = FutureProvider.autoDispose.family<TeamBoard, TeamRef>((ref, k) {
  _reReadOnTeamEvents(ref, k, const {'board', 'ask', 'lease', 'roster', 'group'});
  final v = ref.watch(teamBoardViewProvider(k));
  return ref.watch(teamRepositoryProvider).board(k.host, k.team, scope: v.scope, group: v.group);
}, retry: (_, _) => null);

/// The team's groups (roster baseline plus the signed ledger).
final teamGroupsProvider = FutureProvider.autoDispose.family<TeamGroups, TeamRef>((ref, k) {
  _reReadOnTeamEvents(ref, k, const {'group', 'roster'});
  return ref.watch(teamRepositoryProvider).groups(k.host, k.team);
}, retry: (_, _) => null);

/// Outgoing team messages of this host's sessions held for review.
final teamOutboxProvider = FutureProvider.autoDispose.family<List<TeamOutboxItem>, TeamRef>((ref, k) {
  _reReadOnTeamEvents(ref, k, const {'outbox'});
  return ref.watch(teamRepositoryProvider).outbox(k.host, team: k.team);
}, retry: (_, _) => null);

/// The project directories [TeamRef.host] remembers for the team (null: a
/// daemon without project memory, or a device that may not read it).
final teamProjectsProvider = FutureProvider.autoDispose.family<List<TeamProject>?, TeamRef>((ref, k) {
  _reReadOnTeamEvents(ref, k, const {'roster', 'group'});
  return ref.watch(teamRepositoryProvider).projects(k.host, team: k.team);
}, retry: (_, _) => null);

/// The agents joined to the team that this user may see (null: a daemon
/// without the directory).
final teamAgentsProvider = FutureProvider.autoDispose.family<List<TeamAgent>?, TeamRef>((ref, k) {
  _reReadOnTeamEvents(ref, k, const {'board', 'roster', 'group'});
  return ref.watch(teamRepositoryProvider).agents(k.host, k.team);
}, retry: (_, _) => null);

/// This app's device key (one per install).
final teamDeviceKeyProvider = FutureProvider.autoDispose<DeviceKeyStatus>((ref) => ref.watch(teamRepositoryProvider).deviceKey(), retry: (_, _) => null);

/// The teams of a host with how many asks wait for this user in each
/// (Panel banner, Ajustes). Empty when the host has no team or the reads
/// fail.
final teamWaitingProvider = FutureProvider.autoDispose.family<List<(TeamStatus, int)>, String>((ref, hostId) async {
  final List<TeamStatus> teams;
  try {
    teams = await ref.watch(teamStatusProvider(hostId).future);
  } catch (_) {
    return const [];
  }
  final out = <(TeamStatus, int)>[];
  for (final t in teams) {
    var n = 0;
    try {
      n = (await ref.watch(teamAsksProvider((host: hostId, team: t.team)).future)).waiting;
    } catch (_) {}
    out.add((t, n));
  }
  return out;
}, retry: (_, _) => null);

/// New host keys waiting for the user's decision (TOFU dialog, see app.dart).
/// Android background connection + notifications (main.dart overrides it on
/// Android); a no-op elsewhere and in tests.
final backgroundBridgeProvider = Provider<BackgroundBridge>((ref) => NoopBackgroundBridge());

/// Links that opened the app (app_links in main.dart; nothing in tests and
/// on the fakes). `agentd://relay?...` opens Añadir host with the invite,
/// `agentd://team?...` opens Unirse a un equipo.
final appLinksProvider = Provider<Stream<Uri>>((ref) => const Stream.empty());

/// Opens the QR scanner and completes with the scanned invite text (null
/// when closed). The camera screen by default; tests override it.
final qrScannerProvider = Provider<Future<String?> Function(BuildContext context)>((ref) => QrScanScreen.open);

/// The scanner of a team invite (`agentd://team?...`), used like
/// [qrScannerProvider].
final teamQrScannerProvider = Provider<Future<String?> Function(BuildContext context)>((ref) => QrScanScreen.openTeam);

/// Step-up approval key (alchemai-sentinel): the platform keystore in
/// main.dart, an in-memory software key in tests and on the fakes.
final approvalKeyProvider = Provider<ApprovalKeyPort>((ref) => SoftwareApprovalKey());

/// Brokers whose step-up requests this phone verifies (secure storage on
/// devices, lib/main.dart).
final brokerPinsProvider = Provider<BrokerPins>((ref) => MemoryBrokerPins());

/// The clock of the approval card (tests pin it).
final stepUpClockProvider = Provider<DateTime Function()>((ref) => DateTime.now);

/// Push notifications (FCM in main.dart; nothing in tests and on the fakes).
final pushMessagingProvider = Provider<PushMessaging>((ref) => const NoopPushMessaging());

/// Push registrations on the hosts' daemons.
final pushRepositoryProvider = Provider<PushRepository>((ref) => FakePushRepository());

final hostKeyPromptsProvider = Provider<HostKeyPrompts>((ref) => HostKeyPrompts());

/// Saved hosts with their live state.
final hostsProvider = StreamProvider<List<HostStatus>>((ref) => ref.watch(hostsRepositoryProvider).watch());

/// Every session of every connected host.
final sessionsProvider = StreamProvider<List<AgentSession>>((ref) => ref.watch(sessionsRepositoryProvider).watch());

/// Project names (agentd aliases) of a host, for the new-session chips.
final projectsProvider = FutureProvider.autoDispose.family<List<String>, String>((ref, hostId) => ref.watch(sessionsRepositoryProvider).projects(hostId));

/// What [hostId]'s daemon reports about launching (`info.harness_bins`,
/// feature `run_shell`).
final launchSupportProvider = FutureProvider.autoDispose.family<LaunchSupport, String>((ref, hostId) => ref.watch(sessionsRepositoryProvider).launchSupport(hostId));

final inboxProvider = StreamProvider.autoDispose.family<List<MailMessage>, String>((ref, hostId) => ref.watch(mailRepositoryProvider).inbox(hostId));

final queuesProvider = StreamProvider.autoDispose.family<List<WorkQueue>, String>((ref, hostId) => ref.watch(mailRepositoryProvider).queues(hostId));

/// The work dashboard of one host (tasks and open questions of its agents).
final boardProvider = StreamProvider.family<HostBoard, String>((ref, hostId) => ref.watch(boardRepositoryProvider).watch(hostId));

typedef AgentRef = ({String host, String name});

/// What one agent asks of the user: its open mailbox questions (board) and
/// its team asks waiting for the user's decision as owner. Not terminal
/// menus (the chat shows them), blocked tasks or asks to review.
class AgentQuestions {
  const AgentQuestions({this.session, this.questions = const [], this.asks = const []});

  /// The agent on the board (null while unknown or off the board).
  final BoardSession? session;
  final List<AgentQuestion> questions;
  final List<TeamAsk> asks;

  int get count => questions.length + asks.length;
}

/// The team asks of [AgentRef] waiting for this user as owner, over every
/// team of its host (`from` = `user/session` with this host's team user). Empty
/// when the host has no team or the reads fail.
final agentTeamAsksProvider = FutureProvider.autoDispose.family<List<TeamAsk>, AgentRef>((ref, k) async {
  final List<TeamStatus> teams;
  try {
    teams = await ref.watch(teamStatusProvider(k.host).future);
  } catch (_) {
    return const [];
  }
  final out = <TeamAsk>[];
  for (final t in teams) {
    try {
      final l = await ref.watch(teamAsksProvider((host: k.host, team: t.team)).future);
      out.addAll(l.owner.where((a) => a.fromUser == t.user && a.fromSession == k.name));
    } catch (_) {}
  }
  return out;
}, retry: (_, _) => null);

final agentQuestionsProvider = Provider.autoDispose.family<AgentQuestions, AgentRef>((ref, k) {
  final session = ref.watch(boardProvider(k.host)).value?.sessions.where((s) => s.name == k.name).firstOrNull;
  final asks = ref.watch(agentTeamAsksProvider(k)).value ?? const <TeamAsk>[];
  return AgentQuestions(session: session, questions: session?.questions ?? const [], asks: asks);
});

/// The agent whose questions the Panel lists first: set by the questions icon
/// of the Agents list (the shell shows the Panel), cleared when the user
/// changes tab.
class PanelFocus extends Notifier<AgentRef?> {
  @override
  AgentRef? build() => null;

  void show(AgentRef agent) => state = agent;
  void clear() => state = null;
}

final panelFocusProvider = NotifierProvider<PanelFocus, AgentRef?>(PanelFocus.new);

/// The devices paired with a host (Ajustes > Dispositivos); read again every
/// time the screen opens and after a revoke (`ref.invalidate`).
/// No automatic retry: a failure is shown with its own "Reintentar".
final devicesProvider = FutureProvider.autoDispose.family<List<PairedDevice>, String>(
  (ref, hostId) => ref.watch(devicesRepositoryProvider).devices(hostId),
  retry: (_, _) => null,
);

final watchRepositoryProvider = Provider<WatchRepository>((ref) => FakeWatchRepository());

/// The watch service of a host (Ajustes > Suscripciones), read again on its
/// changes. No automatic retry, like [devicesProvider].
final watchProvider = AsyncNotifierProvider.autoDispose.family<WatchNotifier, HostWatch, String>(WatchNotifier.new, retry: (_, _) => null);

class WatchNotifier extends AsyncNotifier<HostWatch> {
  WatchNotifier(this.hostId);
  final String hostId;
  bool _running = false;
  bool _again = false;

  @override
  Future<HostWatch> build() async {
    final repo = ref.watch(watchRepositoryProvider);
    final w = await repo.load(hostId);
    // An older daemon refuses the event kind: do not ask it.
    if (w.service != WatchService.unsupported && ref.mounted) {
      final sub = repo.changes(hostId).listen((_) => refresh());
      ref.onDispose(sub.cancel);
    }
    return w;
  }

  /// Reads it again (one request at a time). A failure keeps what is shown.
  Future<void> refresh() async {
    if (_running) {
      _again = true;
      return;
    }
    _running = true;
    try {
      do {
        _again = false;
        try {
          final w = await ref.read(watchRepositoryProvider).load(hostId);
          if (ref.mounted) state = AsyncData(w);
        } on WatchException {
          // Kept: the next change or refresh reads it again.
        }
      } while (_again && ref.mounted);
    } finally {
      _running = false;
    }
  }
}

/// Host name by id ('' when unknown), for subtitles.
/// The saved config of a host (null while unknown). Relay hosts carry their
/// device scope: the UI hides what it forbids ([HostConfig.canOperate],
/// [HostConfig.canLaunch], [HostConfig.canAdmin], [HostConfig.hasShell]).
final hostConfigProvider = Provider.family<HostConfig?, String>(
  (ref, hostId) => (ref.watch(hostsProvider).value ?? const <HostStatus>[]).where((h) => h.config.id == hostId).firstOrNull?.config,
);

final hostNamesProvider = Provider<Map<String, String>>((ref) {
  final hosts = ref.watch(hostsProvider).value ?? const [];
  return {for (final h in hosts) h.config.id: h.config.name};
});

// ---------------------------------------------------------------------------
// Local app settings (persisted by SettingsStore; in memory on the fakes)
// ---------------------------------------------------------------------------

enum ThemeChoice { dark, light, system }

/// Color scheme used when the theme is dark. Stored by name: append only.
enum DarkScheme { standard, mocha, amoled, solarized, nord, gruvbox, dracula }

/// Color scheme used when the theme is light. Stored by name: append only.
enum LightScheme { standard, cream, latte, solarized }

String darkSchemeLabel(DarkScheme s) => switch (s) {
  DarkScheme.standard => 'Predeterminado',
  DarkScheme.mocha => 'Moka (Catppuccin)',
  DarkScheme.amoled => 'AMOLED negro',
  DarkScheme.solarized => 'Solarizado oscuro',
  DarkScheme.nord => 'Nord',
  DarkScheme.gruvbox => 'Gruvbox',
  DarkScheme.dracula => 'Dracula',
};

String lightSchemeLabel(LightScheme s) => switch (s) {
  LightScheme.standard => 'Predeterminado',
  LightScheme.cream => 'Crema',
  LightScheme.latte => 'Latte (Catppuccin)',
  LightScheme.solarized => 'Solarizado claro',
};

/// How the Agents screen groups sessions.
enum AgentsGrouping { project, status, profile }

class MutedSession {
  const MutedSession(this.session, this.until);
  final String session;
  final String until; // human text: "hasta mañana"
}

class AppSettings {
  const AppSettings({
    this.notifyWaiting = true,
    this.notifyTurnDone = true,
    this.notifyExit = false,
    this.replyFromNotification = true,
    this.theme = ThemeChoice.dark,
    this.muted = const [MutedSession('claude@docs', 'hasta mañana')],
    this.agentsGrouping = AgentsGrouping.project,
    this.chatFontSize = kDefaultChatFontSize,
    this.chatFont = ChatFont.sans,
    this.chatLineHeight = ChatLineHeight.normal,
    this.chatHideTools = false,
    this.keepConnected = true,
    this.pushEnabled = true,
    this.batterySaver = BatterySaver.low,
    this.darkScheme = DarkScheme.standard,
    this.lightScheme = LightScheme.standard,
    this.voiceHeadsetMic = true,
    this.terminalKeyBar = true,
    this.launchMode = LaunchMode.terminal,
  });

  final bool notifyWaiting;
  final bool notifyTurnDone;
  final bool notifyExit;
  final bool replyFromNotification;
  final ThemeChoice theme;
  final List<MutedSession> muted;
  final AgentsGrouping agentsGrouping;

  /// Size of the chat view's prose (kMinChatFontSize..kMaxChatFontSize).
  final double chatFontSize;

  /// Font of the chat view's prose.
  final ChatFont chatFont;

  /// Line spacing of the chat view's prose.
  final ChatLineHeight chatLineHeight;

  /// Chats start with tool calls, reasoning and status notes hidden (each
  /// chat can show them from its "Más acciones" menu, in memory only).
  final bool chatHideTools;

  /// Android: while a host is online keep a "connected" notification (a
  /// foreground service) so connections and agent notifications survive in
  /// the background.
  final bool keepConnected;

  /// Register this device for push notifications (FCM) on the hosts, so a
  /// blocking agent question or permission reaches it while the app is
  /// closed.
  final bool pushEnabled;

  /// How often the app asks the hosts for news, and how soon it drops the
  /// connections of hosts that push once in the background (PowerTuning).
  final BatterySaver batterySaver;

  /// Schemes of the dark and light themes ("Sistema" switches between them).
  final DarkScheme darkScheme;
  final LightScheme lightScheme;

  /// Voice mode: listen through the headset microphone (call quality while
  /// listening); false = the phone's microphone.
  final bool voiceHeadsetMic;

  /// The terminal view shows its key bar (hidden with its own button).
  final bool terminalKeyBar;

  /// Nueva sesión starts agentd agents in this mode (terminal = screen
  /// reading, acp = Agent Client Protocol, chat only) when the host can.
  final LaunchMode launchMode;

  AppSettings copyWith({
    bool? notifyWaiting,
    bool? notifyTurnDone,
    bool? notifyExit,
    bool? replyFromNotification,
    ThemeChoice? theme,
    List<MutedSession>? muted,
    AgentsGrouping? agentsGrouping,
    double? chatFontSize,
    ChatFont? chatFont,
    ChatLineHeight? chatLineHeight,
    bool? chatHideTools,
    bool? keepConnected,
    bool? pushEnabled,
    BatterySaver? batterySaver,
    DarkScheme? darkScheme,
    LightScheme? lightScheme,
    bool? voiceHeadsetMic,
    bool? terminalKeyBar,
    LaunchMode? launchMode,
  }) => AppSettings(
    notifyWaiting: notifyWaiting ?? this.notifyWaiting,
    notifyTurnDone: notifyTurnDone ?? this.notifyTurnDone,
    notifyExit: notifyExit ?? this.notifyExit,
    replyFromNotification: replyFromNotification ?? this.replyFromNotification,
    theme: theme ?? this.theme,
    muted: muted ?? this.muted,
    agentsGrouping: agentsGrouping ?? this.agentsGrouping,
    chatFontSize: chatFontSize ?? this.chatFontSize,
    chatFont: chatFont ?? this.chatFont,
    chatLineHeight: chatLineHeight ?? this.chatLineHeight,
    chatHideTools: chatHideTools ?? this.chatHideTools,
    keepConnected: keepConnected ?? this.keepConnected,
    pushEnabled: pushEnabled ?? this.pushEnabled,
    batterySaver: batterySaver ?? this.batterySaver,
    darkScheme: darkScheme ?? this.darkScheme,
    lightScheme: lightScheme ?? this.lightScheme,
    voiceHeadsetMic: voiceHeadsetMic ?? this.voiceHeadsetMic,
    terminalKeyBar: terminalKeyBar ?? this.terminalKeyBar,
    launchMode: launchMode ?? this.launchMode,
  );
}

/// What each launch mode means (Nueva sesión, Ajustes).
const kLaunchModeHints = {
  LaunchMode.terminal: 'Terminal con lectura de pantalla: chat y terminal.',
  LaunchMode.acp: 'Agent Client Protocol: el agente habla con agentd sin terminal; solo chat.',
};

const double kDefaultChatFontSize = 14.5;
const double kMinChatFontSize = 11;
const double kMaxChatFontSize = 24;

/// Chat prose fonts: Inter, a serif (Noto Serif), JetBrains Mono, and two
/// fonts made for reading: Atkinson Hyperlegible Next (legibility) and
/// Literata (long-form screen reading). Stored by name: append only.
enum ChatFont { sans, serif, mono, legible, reading }

/// Chat fonts in the order the UI offers them.
const chatFontOrder = [ChatFont.sans, ChatFont.legible, ChatFont.reading, ChatFont.serif, ChatFont.mono];

/// Label of a chat font.
String chatFontLabel(ChatFont f) => switch (f) {
  ChatFont.sans => 'Sans (Inter)',
  ChatFont.legible => 'Legible (Atkinson Hyperlegible)',
  ChatFont.reading => 'Lectura (Literata)',
  ChatFont.serif => 'Serif',
  ChatFont.mono => 'Mono',
};

/// Line spacing of the chat prose; [factor] scales the default line height.
enum ChatLineHeight {
  compact(0.9),
  normal(1),
  wide(1.2);

  const ChatLineHeight(this.factor);
  final double factor;
}

/// Label of a chat line spacing.
String chatLineHeightLabel(ChatLineHeight h) => switch (h) {
  ChatLineHeight.compact => 'Compacto',
  ChatLineHeight.normal => 'Normal',
  ChatLineHeight.wide => 'Amplio',
};

extension AppSettingsJson on AppSettings {
  Map<String, Object?> toJson() => {
    'notifyWaiting': notifyWaiting,
    'notifyTurnDone': notifyTurnDone,
    'notifyExit': notifyExit,
    'replyFromNotification': replyFromNotification,
    'theme': theme.name,
    'muted': [for (final m in muted) {'session': m.session, 'until': m.until}],
    'agentsGrouping': agentsGrouping.name,
    'chatFontSize': chatFontSize,
    'chatFont': chatFont.name,
    'chatLineHeight': chatLineHeight.name,
    'chatHideTools': chatHideTools,
    'keepConnected': keepConnected,
    'pushEnabled': pushEnabled,
    'batterySaver': batterySaver.name,
    'darkScheme': darkScheme.name,
    'lightScheme': lightScheme.name,
    'voiceHeadsetMic': voiceHeadsetMic,
    'terminalKeyBar': terminalKeyBar,
    'launchMode': launchMode.name,
  };
}

/// Decodes stored settings; unknown or broken fields keep [fallback]'s values.
AppSettings appSettingsFromJson(Object? json, {AppSettings fallback = const AppSettings(muted: [])}) {
  if (json is! Map) return fallback;
  bool b(String k, bool d) => json[k] is bool ? json[k] as bool : d;
  final theme = ThemeChoice.values.where((t) => t.name == json['theme']).firstOrNull ?? fallback.theme;
  final grouping = AgentsGrouping.values.where((g) => g.name == json['agentsGrouping']).firstOrNull ?? fallback.agentsGrouping;
  final chatFont = ChatFont.values.where((f) => f.name == json['chatFont']).firstOrNull ?? fallback.chatFont;
  final lineHeight = ChatLineHeight.values.where((h) => h.name == json['chatLineHeight']).firstOrNull ?? fallback.chatLineHeight;
  final size = json['chatFontSize'];
  final chatFontSize = size is num ? size.toDouble().clamp(kMinChatFontSize, kMaxChatFontSize) : fallback.chatFontSize;
  final muted = <MutedSession>[];
  if (json['muted'] is List) {
    for (final m in json['muted'] as List) {
      if (m is Map && m['session'] is String && m['until'] is String) muted.add(MutedSession(m['session'] as String, m['until'] as String));
    }
  }
  return AppSettings(
    notifyWaiting: b('notifyWaiting', fallback.notifyWaiting),
    notifyTurnDone: b('notifyTurnDone', fallback.notifyTurnDone),
    notifyExit: b('notifyExit', fallback.notifyExit),
    replyFromNotification: b('replyFromNotification', fallback.replyFromNotification),
    theme: theme,
    muted: json['muted'] is List ? muted : fallback.muted,
    agentsGrouping: grouping,
    chatFontSize: chatFontSize,
    chatFont: chatFont,
    chatLineHeight: lineHeight,
    chatHideTools: b('chatHideTools', fallback.chatHideTools),
    keepConnected: b('keepConnected', fallback.keepConnected),
    pushEnabled: b('pushEnabled', fallback.pushEnabled),
    batterySaver: BatterySaver.values.where((l) => l.name == json['batterySaver']).firstOrNull ?? fallback.batterySaver,
    darkScheme: DarkScheme.values.where((x) => x.name == json['darkScheme']).firstOrNull ?? fallback.darkScheme,
    lightScheme: LightScheme.values.where((x) => x.name == json['lightScheme']).firstOrNull ?? fallback.lightScheme,
    voiceHeadsetMic: b('voiceHeadsetMic', fallback.voiceHeadsetMic),
    terminalKeyBar: b('terminalKeyBar', fallback.terminalKeyBar),
    launchMode: LaunchMode.values.where((x) => x.name == json['launchMode']).firstOrNull ?? fallback.launchMode,
  );
}

/// Where the settings live between runs.
abstract class SettingsStore {
  Future<AppSettings> load();
  Future<void> save(AppSettings settings);
}

/// Memory only (fakes, tests): starts from the mockup defaults.
class MemorySettingsStore implements SettingsStore {
  MemorySettingsStore([this._s = const AppSettings()]);
  AppSettings _s;
  @override
  Future<AppSettings> load() async => _s;
  @override
  Future<void> save(AppSettings settings) async => _s = settings;
}

/// shared_preferences, key `agentd.settings.v1` (JSON).
class PrefsSettingsStore implements SettingsStore {
  PrefsSettingsStore([SharedPreferencesAsync? prefs]) : _prefs = prefs ?? SharedPreferencesAsync();
  static const key = 'agentd.settings.v1';
  final SharedPreferencesAsync _prefs;

  @override
  Future<AppSettings> load() async {
    try {
      final raw = await _prefs.getString(key);
      return appSettingsFromJson(raw == null ? null : jsonDecode(raw));
    } catch (_) {
      return const AppSettings(muted: []);
    }
  }

  @override
  Future<void> save(AppSettings settings) => _prefs.setString(key, jsonEncode(settings.toJson()));
}

final settingsStoreProvider = Provider<SettingsStore>((ref) => MemorySettingsStore());

/// Settings loaded before the first frame (main.dart overrides it), so the
/// first frame already has the right theme.
final initialSettingsProvider = Provider<AppSettings>((ref) => const AppSettings());

class SettingsNotifier extends Notifier<AppSettings> {
  @override
  AppSettings build() => ref.watch(initialSettingsProvider);

  void update(AppSettings Function(AppSettings) f) => _set(f(state));

  void unmute(String session) => _set(state.copyWith(muted: state.muted.where((m) => m.session != session).toList()));

  void _set(AppSettings s) {
    state = s;
    ref.read(settingsStoreProvider).save(s).catchError((Object _) {});
  }
}

final settingsProvider = NotifierProvider<SettingsNotifier, AppSettings>(SettingsNotifier.new);

// ---------------------------------------------------------------------------
// App lock (ui/app_lock.dart decides; main.dart overrides these)
// ---------------------------------------------------------------------------

/// PIN and biometrics of the app lock (off on the fakes).
final appLockRepositoryProvider = Provider<AppLockRepository>((ref) => FakeAppLockRepository());

/// The lock as stored when the app started (read before the first frame,
/// so a locked app never shows its content first).
final initialAppLockProvider = Provider<AppLockStatus>((ref) => const AppLockStatus());

/// One event each time the screen turns off (iOS: the device locks).
final screenOffProvider = Provider<Stream<void>>((ref) => const Stream.empty());

/// The clock of the lock's background time (tests move it).
final appLockClockProvider = Provider<DateTime Function()>((ref) => DateTime.now);

/// The biometrics this device can use for the lock.
final biometricKindProvider = FutureProvider.autoDispose<BiometricKind>((ref) => ref.watch(appLockRepositoryProvider).biometricKind());
