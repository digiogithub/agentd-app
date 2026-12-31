// App root and the bottom-nav shell (Panel, Agentes, Hosts, Buzón, Ajustes).

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/services.dart' show SystemUiOverlayStyle;
import 'package:material_ui/material_ui.dart';

import '../core/contracts.dart';
import 'app_lock.dart';
import 'background_controller.dart';
import 'demo_mode.dart';
import 'push_controller.dart';
import 'providers.dart';
import 'screens/approval_screen.dart';
import 'screens/add_host_screen.dart';
import 'screens/app_lock_screen.dart';
import 'screens/session_screen.dart';
import 'screens/agents_screen.dart';
import 'screens/hosts_screen.dart';
import 'screens/mailbox_screen.dart';
import 'screens/panel_screen.dart';
import 'screens/settings_screen.dart';
import 'screens/team_link_screen.dart';
import 'screens/team_screen.dart';
import 'theme.dart';
import 'widgets/bottom_nav.dart';
import 'widgets/host_key_dialog.dart';

/// Root widget. Wrap it in a ProviderScope (overrides in providers.dart).
///
/// Resolves the theme choice (and, for "Sistema", the platform brightness)
/// into an [AppPalette], publishes it in [AppColors.palette] and repaints the
/// whole tree when it changes. Screens keep their state and the navigator
/// keeps its routes: every element is only marked dirty.
class AgentdApp extends ConsumerStatefulWidget {
  const AgentdApp({super.key});

  @override
  ConsumerState<AgentdApp> createState() => _AgentdAppState();
}

class _AgentdAppState extends ConsumerState<AgentdApp>
    with WidgetsBindingObserver {
  Brightness get _platform =>
      WidgetsBinding.instance.platformDispatcher.platformBrightness;

  late final BackgroundController _background;
  late final PushController _push;
  StreamSubscription<PushOpen>? _pushOpens;
  StreamSubscription<String>? _opens;
  StreamSubscription<Uri>? _links;
  final _navigator = GlobalKey<NavigatorState>();
  bool _voiceAllowed = false;
  final _shell = GlobalKey<AppShellState>();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _background = BackgroundController(
      hosts: ref.read(hostsRepositoryProvider),
      sessions: ref.read(sessionsRepositoryProvider),
      bridge: ref.read(backgroundBridgeProvider),
      settings: () => ref.read(settingsProvider),
      pushHosts: () => _push.pushHosts,
    )..start();
    _opens = _background.opens.listen(_openSession);
    ref.read(powerControlProvider).level = ref.read(settingsProvider).batterySaver;
    _push = PushController(
      hosts: ref.read(hostsRepositoryProvider),
      push: ref.read(pushRepositoryProvider),
      messaging: ref.read(pushMessagingProvider),
      enabled: () => ref.read(settingsProvider).pushEnabled,
    );
    _pushOpens = _push.opens.listen(_openPush);
    unawaited(_push.start());
    _links = ref.read(appLinksProvider).listen(_openLink, onError: (Object _) {});
    // First frame: nothing is built yet, so no repaint walk is needed.
    final s = ref.read(settingsProvider);
    AppColors.palette = AppPalette.resolve(s.theme, _platform, darkScheme: s.darkScheme, lightScheme: s.lightScheme);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _opens?.cancel();
    _links?.cancel();
    _pushOpens?.cancel();
    unawaited(_push.dispose());
    unawaited(_background.dispose());
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.resumed:
        _background.setForeground(true);
        ref.read(appLockProvider.notifier).resumed();
        // Boards kept from before the pause may be stale, and an event
        // subscription may sit in a 30 s backoff: ask now.
        unawaited(ref.read(boardRepositoryProvider).refreshAll());
      case AppLifecycleState.paused || AppLifecycleState.hidden || AppLifecycleState.detached:
        _background.setForeground(false);
        ref.read(appLockProvider.notifier).hidden();
      case AppLifecycleState.inactive:
        break; // notification shade, app switcher: still on screen
    }
  }

  /// A tapped agent notification: open that session. A team push drawn by
  /// the native receiver has no session: its key carries the push data.
  void _openSession(String key) {
    final push = PushOpen.fromOpenKey(key);
    if (push != null) {
      unawaited(_openPush(push));
      return;
    }
    final s = ref.read(sessionsProvider).value?.where((x) => x.key == key).firstOrNull;
    final nav = _navigator.currentState;
    if (s == null || nav == null) return;
    nav.push(MaterialPageRoute<void>(builder: (_) => SessionScreen(session: s)));
  }

  /// A tapped push: a question or a team message (`team_direct`) opens the
  /// Panel (its card is there), any other team reason Equipo > Pendientes (a group join request Equipo > Grupos, a
  /// lease escalation Equipo > Tablero), any other reason the session's chat. The host may still be connecting
  /// (cold start): wait a little for the session to show up.
  Future<void> _openPush(PushOpen p) async {
    // A team ask to review or to confirm: Equipo > Pendientes of that team;
    // a request to join a group this user approves: Equipo > Grupos.
    final team = p.team;
    // A typed approval: straight to its card (approve is never offered in
    // the notification itself).
    final approval = p.approvalId;
    if (p.reason == 'approval' && approval != null) {
      final nav = _navigator.currentState;
      if (nav == null) return;
      nav.popUntil((r) => r.isFirst);
      nav.push(MaterialPageRoute<void>(builder: (_) => ApprovalScreen(hostId: p.hostId, approvalId: approval, requester: p.session)));
      return;
    }
    // A person of the team wrote to this user: its card is on the Panel.
    if (p.reason == 'team_direct') {
      _navigator.currentState?.popUntil((r) => r.isFirst);
      _shell.currentState?.select(0);
      return;
    }
    if (p.isTeam && team != null) {
      final nav = _navigator.currentState;
      if (nav == null) return;
      nav.popUntil((r) => r.isFirst);
      final tab = switch (p.reason) {
        'team_group_request' => TeamTab.grupos,
        'team_lease' => TeamTab.tablero,
        _ => TeamTab.pendientes,
      };
      nav.push(MaterialPageRoute<void>(builder: (_) => TeamScreen(hostId: p.hostId, team: team, initialTab: tab)));
      return;
    }
    if (p.reason == 'question') {
      _navigator.currentState?.popUntil((r) => r.isFirst);
      _shell.currentState?.select(0);
      return;
    }
    final deadline = DateTime.now().add(const Duration(seconds: 20));
    while (mounted) {
      final s = ref.read(sessionsProvider).value?.where((x) => x.key == p.sessionKey).firstOrNull;
      final nav = _navigator.currentState;
      if (s != null && nav != null) {
        nav.push(MaterialPageRoute<void>(builder: (_) => SessionScreen(session: s)));
        return;
      }
      if (DateTime.now().isAfter(deadline)) break;
      await Future<void>.delayed(const Duration(milliseconds: 400));
    }
    // Not found in time: at least show the Panel.
    _shell.currentState?.select(0);
  }

  /// An invite opened from another app (or the camera): `agentd://relay?...`
  /// is Añadir host and `agentd://team?...` Unirse a un equipo, with the link
  /// filled in. The link is never logged.
  void _openLink(Uri uri) {
    if (uri.scheme != 'agentd' || (uri.host != 'relay' && uri.host != 'team')) return;
    final link = uri.toString();
    void push() {
      final nav = _navigator.currentState;
      if (nav == null) return;
      nav.push(MaterialPageRoute<void>(builder: (_) => uri.host == 'team' ? TeamLinkScreen(link: link) : AddHostScreen(relayLink: link)));
    }

    // A cold start delivers the link before the navigator exists.
    if (_navigator.currentState == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => push());
    } else {
      push();
    }
  }

  @override
  void didChangePlatformBrightness() => _apply(ref.read(settingsProvider));

  /// Switches to the palette of [s] (theme and schemes); repaints everything
  /// if it changed.
  void _apply(AppSettings s) {
    final next = AppPalette.resolve(s.theme, _platform, darkScheme: s.darkScheme, lightScheme: s.lightScheme);
    if (identical(next, AppColors.palette)) return;
    setState(() => AppColors.palette = next);
    _rebuildAll(context as Element);
  }

  /// Many widgets are const or cached and read [AppColors] only in build, so
  /// the new palette reaches them only if they rebuild: mark every element.
  static void _rebuildAll(Element root) {
    void visit(Element e) {
      e.markNeedsBuild();
      e.visitChildren(visit);
    }

    visit(root);
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(settingsProvider.select((s) => (s.theme, s.darkScheme, s.lightScheme)), (_, _) => _apply(ref.read(settingsProvider)));
    ref.listen(settingsProvider.select((s) => s.keepConnected), (_, _) => _background.settingsChanged());
    ref.listen(settingsProvider.select((s) => s.pushEnabled), (_, _) => unawaited(_push.settingsChanged()));
    ref.listen(settingsProvider.select((s) => s.batterySaver), (_, l) => ref.read(powerControlProvider).level = l);
    // Keeps the lock (and its screen-off subscription) alive from the start.
    final locked = ref.watch(appLockProvider.select((s) => s.locked));
    // The voice mode may start outside the app only once the app has been
    // on screen unlocked in this process.
    if (!locked && !_voiceAllowed) {
      _voiceAllowed = true;
      unawaited(ref.read(backgroundBridgeProvider).allowVoice());
    }
    final p = AppColors.palette;
    final dark = p.brightness == Brightness.dark;
    final theme = buildAppTheme(p);
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle(
        statusBarColor: const Color(0x00000000),
        statusBarIconBrightness: dark ? Brightness.light : Brightness.dark,
        statusBarBrightness: dark ? Brightness.dark : Brightness.light,
        systemNavigationBarColor: p.navBg,
        systemNavigationBarIconBrightness: dark
            ? Brightness.light
            : Brightness.dark,
      ),
      child: MaterialApp(
        navigatorKey: _navigator,
        title: 'agentd',
        debugShowCheckedModeBanner: false,
        theme: theme,
        darkTheme: theme,
        themeMode: dark ? ThemeMode.dark : ThemeMode.light,
        themeAnimationDuration: Duration.zero,
        home: PushScope(controller: _push, child: AppShell(key: _shell)),
        // The app lock covers the navigator: routes, dialogs and sheets.
        builder: (context, child) => AppLockGate(child: child ?? const SizedBox.shrink()),
      ),
    );
  }
}

class AppShell extends ConsumerStatefulWidget {
  const AppShell({super.key, this.initialIndex = 0});
  final int initialIndex;

  @override
  ConsumerState<AppShell> createState() => AppShellState();
}

class AppShellState extends ConsumerState<AppShell> {
  late int _index = widget.initialIndex;

  /// Shows tab [i] (0 = Panel).
  void select(int i) {
    if (mounted && i != _index) setState(() => _index = i);
  }
  StreamSubscription<HostKeyPrompt>? _prompts;

  @override
  void initState() {
    super.initState();
    // New host keys (trust on first use) are confirmed in a dialog on top of
    // whatever screen is open.
    _prompts = ref.read(hostKeyPromptsProvider).stream.listen((p) async {
      if (!mounted) return p.reply(false);
      final ok = await showHostKeyDialog(context, p);
      p.reply(ok);
    });
  }

  @override
  void dispose() {
    _prompts?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    const tabs = [PanelScreen(), AgentsScreen(), HostsScreen(), MailboxScreen(), SettingsScreen()];
    final demo = ref.watch(demoControlProvider)?.active ?? false;
    ref.listen(panelFocusProvider, (_, agent) {
      if (agent != null) select(0);
    });
    return Scaffold(
      // Demo mode: its banner on top, the screens below it.
      body: demo
          ? Column(
              children: [
                const SafeArea(bottom: false, child: DemoBanner()),
                Expanded(
                  child: MediaQuery.removePadding(
                    context: context,
                    removeTop: true,
                    child: IndexedStack(index: _index, children: tabs),
                  ),
                ),
              ],
            )
          : IndexedStack(index: _index, children: tabs),
      bottomNavigationBar: AppBottomNav(
        index: _index,
        onTap: (i) {
          ref.read(panelFocusProvider.notifier).clear();
          setState(() => _index = i);
        },
      ),
    );
  }
}
