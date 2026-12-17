// New session: host, where it runs, project, agent, first message.

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/contracts.dart';
import '../format.dart';
import '../providers.dart';
import '../theme.dart';
import '../widgets/common.dart';
import 'folder_browser_screen.dart';
import 'provision_screen.dart';
import 'session_screen.dart';

enum LaunchTarget { agentd, zellij, tmux, shell }

/// What to open: an agent or just a terminal (the user's login shell).
enum OpenKind { agent, terminal }

class AgentChoice {
  const AgentChoice(this.id, this.label);
  final String id; // harness / tool name
  final String label;
}

const agentChoices = [
  AgentChoice('claude', 'Claude Code'),
  AgentChoice('codex', 'Codex'),
  AgentChoice('pando', 'Pando'),
  AgentChoice('opencode', 'opencode'),
  AgentChoice('gemini', 'Gemini CLI'),
  AgentChoice('grok', 'Grok'),
];

const _targetHints = {
  LaunchTarget.agentd: 'Recomendado: vista chat, aprobaciones con revisión, buzón entre agentes y estado fiable.',
  LaunchTarget.zellij: 'Pane nuevo en la sesión zellij del host. Terminal completa; el chat se deduce de la pantalla.',
  LaunchTarget.tmux: 'Ventana nueva en tmux. Terminal completa; el chat se deduce de la pantalla.',
  LaunchTarget.shell: 'Shell de login por SSH sin multiplexor: solo terminal, se pierde al desconectar o al cerrar la app.',
};

const _terminalHints = {
  LaunchTarget.agentd: 'Shell de login dentro de agentd: sobrevive a desconexiones y aparece en la lista.',
  LaunchTarget.zellij: 'Pane nuevo con la shell por defecto de zellij, en la carpeta del proyecto.',
  LaunchTarget.tmux: 'Ventana nueva con la shell por defecto de tmux, en la carpeta del proyecto.',
  LaunchTarget.shell: 'Shell de login por SSH sin multiplexor: se pierde al desconectar o al cerrar la app.',
};

class NewSessionScreen extends ConsumerStatefulWidget {
  /// [hostId] and [project] (alias or absolute path) prefill the form.
  const NewSessionScreen({super.key, this.hostId, this.project});
  final String? hostId;
  final String? project;

  @override
  ConsumerState<NewSessionScreen> createState() => _NewSessionScreenState();
}

class _NewSessionScreenState extends ConsumerState<NewSessionScreen> {
  String? _hostId;
  OpenKind _kind = OpenKind.agent;
  LaunchTarget _target = LaunchTarget.agentd;
  String? _project;
  String _agent = 'claude';
  final List<String> _extraProjects = [];
  final _prompt = TextEditingController();
  bool _launching = false;

  /// The Modo chosen on this screen; null follows the "Modo de lanzamiento
  /// por defecto" setting.
  LaunchMode? _mode;

  @override
  void initState() {
    super.initState();
    _hostId = widget.hostId;
    final p = widget.project?.trim() ?? '';
    if (p.isNotEmpty) {
      _project = p;
      _extraProjects.add(p);
    }
  }

  @override
  void dispose() {
    _prompt.dispose();
    super.dispose();
  }

  HostStatus? _host(List<HostStatus> hosts) {
    final online = hosts.where((h) => h.state == HostState.online).toList();
    final byId = hosts.where((h) => h.config.id == _hostId).firstOrNull;
    return byId ?? online.where((h) => h.capabilities?.has('agentd') ?? false).firstOrNull ?? online.firstOrNull ?? hosts.firstOrNull;
  }

  bool _targetAvailable(HostStatus? h, LaunchTarget t) {
    final caps = h?.capabilities;
    // A relay host reaches agentd only (no shell, no multiplexers).
    if (h != null && h.config.isRelay) return t == LaunchTarget.agentd && caps != null;
    if (caps == null) return t == LaunchTarget.shell;
    return switch (t) {
      // A daemon that answers (info loaded) counts even when detection missed it.
      LaunchTarget.agentd => caps.has('agentd') || _support.harnessBins != null,
      LaunchTarget.zellij => caps.has('zellij'),
      LaunchTarget.tmux => caps.has('tmux'),
      LaunchTarget.shell => true,
    };
  }

  /// Hosts whose failed detection was retried while this screen is open.
  final Set<String> _redetected = {};

  /// An online SSH host whose shell detection failed (or never ran) is
  /// detected again once, in the background; the hosts stream redraws the
  /// screen when it finishes. Relay hosts have no shell.
  void _redetect(HostStatus? h) {
    if (h == null || h.config.isRelay || h.state != HostState.online) return;
    if (h.capabilities?.detected ?? false) return;
    if (!_redetected.add(h.config.id)) return;
    final hosts = ref.read(hostsRepositoryProvider);
    Future.microtask(() => hosts.connect(h.config.id)).ignore();
  }

  bool get _terminal => _kind == OpenKind.terminal && (!_relay || _support.runShell);

  /// The chosen host is a relay host (set in build).
  bool _relay = false;

  /// What the chosen host's daemon reports about launching (set in build).
  LaunchSupport _support = const LaunchSupport();

  String _name(String project, LaunchTarget target) {
    final what = _terminal ? kShellHarness : _agent;
    final label = project.split('/').where((p) => p.isNotEmpty).lastOrNull ?? project;
    return target == LaunchTarget.agentd ? '$what@$label' : '${target == LaunchTarget.shell ? 'ssh' : target.name} · $what en $label';
  }

  Future<void> _browse(HostStatus host) async {
    final path = await Navigator.of(context).push<String>(
      MaterialPageRoute<String>(builder: (_) => FolderBrowserScreen(hostId: host.config.id, initialPath: _project != null && _project!.startsWith('/') ? _project! : '')),
    );
    if (path == null || !mounted) return;
    setState(() {
      if (!_extraProjects.contains(path)) _extraProjects.add(path);
      _project = path;
    });
  }

  Future<void> _pickHost(List<HostStatus> hosts) async {
    final id = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final h in hosts)
              ListTile(
                enabled: h.state == HostState.online,
                leading: _Dot(online: h.state == HostState.online),
                title: Text(h.config.name, style: AppFonts.inter(size: 15, weight: FontWeight.w600)),
                subtitle: Text(_hostSub(h), style: AppText.caption),
                onTap: () => Navigator.pop(ctx, h.config.id),
              ),
          ],
        ),
      ),
    );
    if (id != null) setState(() => _hostId = id);
  }

  Future<void> _addFolder() async {
    final c = TextEditingController();
    final v = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Carpeta o alias', style: AppFonts.inter(size: 18, weight: FontWeight.w600)),
        content: AppTextField(controller: c, hint: '~/src/proyecto', mono: true, onSubmitted: (v) => Navigator.pop(ctx, v)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancelar')),
          TextButton(onPressed: () => Navigator.pop(ctx, c.text), child: const Text('Añadir')),
        ],
      ),
    );
    c.dispose();
    final p = v?.trim() ?? '';
    if (p.isEmpty) return;
    setState(() {
      if (!_extraProjects.contains(p)) _extraProjects.add(p);
      _project = p;
    });
  }

  Future<void> _launch(HostStatus host, String project, LaunchTarget target, LaunchMode mode) async {
    setState(() => _launching = true);
    try {
      final s = await ref
          .read(sessionsRepositoryProvider)
          .launch(
            hostId: host.config.id,
            where: SessionSource.values.byName(target.name),
            project: project,
            harness: _terminal ? kShellHarness : _agent,
            firstPrompt: _terminal || _prompt.text.trim().isEmpty ? null : _prompt.text.trim(),
            mode: mode,
          );
      if (!mounted) return;
      Navigator.of(context).pushReplacement(MaterialPageRoute<void>(builder: (_) => SessionScreen(session: s)));
    } on ArgumentError {
      // Relay hosts: no shell to resolve `~` or relative folders.
      if (mounted) showToast(context, 'Por relay elige un alias o una ruta absoluta (/…)');
    } catch (_) {
      if (mounted) showToast(context, 'No se pudo lanzar la sesión');
    } finally {
      if (mounted) setState(() => _launching = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    // Relay devices start sessions as owners with the operate scope or more.
    final hosts = (ref.watch(hostsProvider).value ?? const <HostStatus>[]).where((h) => h.config.canLaunch).toList();
    final sessions = ref.watch(sessionsProvider).value ?? const <AgentSession>[];
    final host = _host(hosts);
    _relay = host?.config.isRelay ?? false;
    _support = host == null ? const LaunchSupport() : (ref.watch(launchSupportProvider(host.config.id)).value ?? const LaunchSupport());
    final caps = host?.capabilities;
    _redetect(host);
    final target = _targetAvailable(host, _target) ? _target : LaunchTarget.values.firstWhere((t) => _targetAvailable(host, t));

    // agentd aliases first; without agentd (or aliases) the projects of the
    // host's sessions.
    final aliases = host == null ? const <String>[] : (ref.watch(projectsProvider(host.config.id)).value ?? const <String>[]);
    final projects = <String>[...aliases];
    if (projects.isEmpty) {
      for (final s in sessions.where((s) => host == null || s.hostId == host.config.id)) {
        final p = s.project;
        if (p != null && p.isNotEmpty && !projects.contains(p)) projects.add(p);
      }
    }
    projects.addAll(_extraProjects.where((p) => !projects.contains(p)));
    final project = _project ?? projects.firstOrNull;
    final installed = _terminal || _agentState(_agent, caps, target).launchable;
    // Launch mode: agentd agent launches only. ACP needs the daemon's
    // feature and the agent's ACP adapter on the host.
    final modeApplies = !_terminal && target == LaunchTarget.agentd;
    final acpReason = _support.acpUnavailable(_agent);
    final wantedMode = _mode ?? ref.watch(settingsProvider.select((s) => s.launchMode));
    final mode = modeApplies && wantedMode == LaunchMode.acp && acpReason == null ? LaunchMode.acp : LaunchMode.terminal;

    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            const RouteHeader(title: 'Nueva sesión', close: true),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 6, 16, 16),
                children: [
                  const SectionLabel('Host'),
                  const SizedBox(height: 8),
                  Semantics(
                    container: true,
                    button: true,
                    label: 'Host: ${host?.config.name ?? 'ninguno'}',
                    excludeSemantics: true,
                    child: Material(
                      color: AppColors.surface,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                        side: BorderSide(color: AppColors.border),
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: InkWell(
                        onTap: hosts.isEmpty ? null : () => _pickHost(hosts),
                        child: SizedBox(
                          height: 52,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 14),
                            child: Row(
                              children: [
                                _Dot(online: host?.state == HostState.online),
                                const SizedBox(width: 10),
                                Text(host?.config.name ?? 'Sin hosts', style: AppFonts.inter(size: 15, weight: FontWeight.w600)),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Text(host == null ? '' : _hostSub(host), style: AppText.caption, overflow: TextOverflow.ellipsis),
                                ),
                                Icon(Icons.expand_more, size: 18, color: AppColors.muted),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 18),
                  const SectionLabel('Abrir'),
                  const SizedBox(height: 8),
                  SegmentedControl<OpenKind>(
                    radio: true,
                    options: const [(OpenKind.agent, 'Agente'), (OpenKind.terminal, 'Solo terminal')],
                    value: _terminal ? OpenKind.terminal : OpenKind.agent,
                    enabled: (k) => k == OpenKind.agent || !_relay || _support.runShell,
                    onChanged: (k) => setState(() => _kind = k),
                  ),
                  const SizedBox(height: 18),
                  const SectionLabel('Dónde corre'),
                  const SizedBox(height: 8),
                  SegmentedControl<LaunchTarget>(
                    radio: true,
                    options: const [(LaunchTarget.agentd, 'agentd'), (LaunchTarget.zellij, 'zellij'), (LaunchTarget.tmux, 'tmux'), (LaunchTarget.shell, 'SSH')],
                    value: target,
                    enabled: (t) => _targetAvailable(host, t),
                    onChanged: (t) => setState(() => _target = t),
                  ),
                  const SizedBox(height: 8),
                  Text((_terminal ? _terminalHints : _targetHints)[target]!, style: AppFonts.inter(size: 12, color: AppColors.muted, height: 1.4)),
                  const SizedBox(height: 18),
                  const SectionLabel('Proyecto'),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 0,
                    children: [
                      for (final p in projects)
                        FilterPill(label: shortPath(p), selected: p == project, mono: true, height: 38, radius: 10, onTap: () => setState(() => _project = p)),
                      if (host != null && host.config.hasShell) _outlinePill('Explorar…', () => _browse(host), 'Explorar carpetas del host'),
                      Semantics(
                        container: true,
                        button: true,
                        label: 'Añadir carpeta',
                        excludeSemantics: true,
                        child: GestureDetector(
                          onTap: _addFolder,
                          behavior: HitTestBehavior.opaque,
                          child: SizedBox(
                            height: 44,
                            child: Center(
                              widthFactor: 1,
                              child: Container(
                                height: 38,
                                padding: const EdgeInsets.symmetric(horizontal: 12),
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(10),
                                  border: Border.all(color: AppColors.border),
                                ),
                                child: Center(
                                  widthFactor: 1,
                                  child: Text('+ Carpeta…', style: AppFonts.inter(size: 13, color: AppColors.muted)),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (!_terminal) ...[
                  const SizedBox(height: 18),
                  const SectionLabel('Agente'),
                  const SizedBox(height: 8),
                  for (var i = 0; i < agentChoices.length; i += 2) ...[
                    if (i > 0) const SizedBox(height: 8),
                    IntrinsicHeight(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Expanded(child: _agentTile(agentChoices[i], caps, host, target)),
                          const SizedBox(width: 8),
                          Expanded(child: i + 1 < agentChoices.length ? _agentTile(agentChoices[i + 1], caps, host, target) : const SizedBox.shrink()),
                        ],
                      ),
                    ),
                  ],
                  if (modeApplies) ...[
                    const SizedBox(height: 18),
                    const SectionLabel('Modo'),
                    const SizedBox(height: 8),
                    SegmentedControl<LaunchMode>(
                      radio: true,
                      options: const [(LaunchMode.terminal, 'Terminal'), (LaunchMode.acp, 'ACP')],
                      value: mode,
                      enabled: (m) => m == LaunchMode.terminal || acpReason == null,
                      onChanged: (m) => setState(() => _mode = m),
                    ),
                    const SizedBox(height: 8),
                    Text(kLaunchModeHints[mode]!, style: AppFonts.inter(size: 12, color: AppColors.muted, height: 1.4)),
                    if (acpReason != null) ...[
                      const SizedBox(height: 4),
                      Text(
                        'ACP no disponible: $acpReason.',
                        key: const ValueKey('acp-unavailable'),
                        style: AppFonts.inter(size: 12, color: wantedMode == LaunchMode.acp ? AppColors.waiting : AppColors.muted, height: 1.4),
                      ),
                    ],
                  ],
                  const SizedBox(height: 18),
                  Text('PRIMER MENSAJE (OPCIONAL)', style: AppText.sectionLabel),
                  const SizedBox(height: 6),
                  AppTextField(controller: _prompt, hint: 'Qué debe hacer el agente', semanticLabel: 'Primer mensaje'),
                  ],
                ],
              ),
            ),
            Container(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 18),
              decoration: BoxDecoration(
                border: Border(top: BorderSide(color: AppColors.divider)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (project != null)
                    Text.rich(
                      TextSpan(
                        style: AppFonts.inter(size: 12.5, color: AppColors.muted),
                        children: [
                          const TextSpan(text: 'Se creará '),
                          TextSpan(
                            text: _name(project, target),
                            style: AppFonts.mono(size: 12.5, color: AppColors.accentLight),
                          ),
                        ],
                      ),
                    ),
                  const SizedBox(height: 8),
                  AppButton(
                    label: _launching ? 'Lanzando…' : 'Lanzar',
                    height: 52,
                    radius: 14,
                    fontSize: 15,
                    bold: true,
                    expand: true,
                    onPressed: host == null || project == null || !installed || _launching ? null : () => _launch(host, project, target, mode),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _outlinePill(String text, VoidCallback onTap, String label) => Semantics(
    container: true,
    button: true,
    label: label,
    excludeSemantics: true,
    child: GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: SizedBox(
        height: 44,
        child: Center(
          widthFactor: 1,
          child: Container(
            height: 38,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            decoration: BoxDecoration(borderRadius: BorderRadius.circular(10), border: Border.all(color: AppColors.accent)),
            child: Center(
              widthFactor: 1,
              child: Text(text, style: AppFonts.inter(size: 13, color: AppColors.accentLight)),
            ),
          ),
        ),
      ),
    ),
  );

  /// Whether agent [id] can be launched and how its tile reads. The daemon's
  /// own lookup (`info.harness_bins`) wins for agentd launches and always
  /// over the relay; otherwise the shell detection of the host. Without a
  /// detection (failed or not run yet) the daemon's lookup stands in (same
  /// machine); with neither the agent is unknown, not missing.
  _AgentState _agentState(String id, HostCapabilities? caps, LaunchTarget target) {
    final tool = caps?.tools[id];
    final version = tool?.version != null ? ' · ${tool!.version}' : '';
    final detected = caps?.detected ?? false;
    final daemon = _relay || target == LaunchTarget.agentd || !detected ? _support.available(id) : null;
    if (daemon == true) return _AgentState('instalado$version');
    if (_relay) return daemon == false ? const _AgentState('no encontrado en el host', launchable: false, warn: true) : const _AgentState('en el host');
    if (!detected && daemon == null) return const _AgentState('sin detectar', warn: true);
    if (daemon == false || !(tool?.installed ?? false)) return const _AgentState('Instalar…', launchable: false, warn: true, install: true);
    return _AgentState('instalado$version');
  }

  Widget _agentTile(AgentChoice a, HostCapabilities? caps, HostStatus? host, LaunchTarget target) {
    final state = _agentState(a.id, caps, target);
    final missing = state.install;
    final sub = state.label;
    return SelectTile(
      selected: _agent == a.id,
      radio: true,
      semanticLabel: '${a.label}, $sub',
      onTap: () {
        if (missing && host != null) {
          Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => ProvisionScreen(hostId: host.config.id, preselect: {a.id}),
            ),
          );
          return;
        }
        setState(() => _agent = a.id);
      },
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Text(
            a.label,
            style: AppFonts.inter(size: 14, weight: FontWeight.w600),
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: 2),
          Text(
            sub,
            style: AppFonts.inter(size: 12, color: state.warn ? AppColors.waiting : AppColors.muted),
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
    );
  }
}

/// How an agent tile reads and whether Lanzar is allowed with it.
class _AgentState {
  const _AgentState(this.label, {this.launchable = true, this.warn = false, this.install = false});
  final String label;
  final bool launchable;
  final bool warn; // drawn in the waiting color
  final bool install; // a tap opens the provisioning screen (SSH hosts)
}

String _hostSub(HostStatus h) {
  final v = h.capabilities?.tools['agentd'];
  if (h.state != HostState.online) return 'Sin conexión';
  if (h.config.isRelay) return 'agentd · relay';
  if (!(h.capabilities?.detected ?? false)) return 'SSH · sin detectar';
  return (v?.installed ?? false) ? 'agentd ${v!.version ?? ''} · SSH'.replaceAll('  ', ' ') : 'SSH · sin agentd';
}

class _Dot extends StatelessWidget {
  const _Dot({required this.online});
  final bool online;

  @override
  Widget build(BuildContext context) => Container(
    width: 8,
    height: 8,
    decoration: BoxDecoration(
      color: online ? AppColors.success : Colors.transparent,
      shape: BoxShape.circle,
      border: online ? null : Border.all(color: AppColors.faint, width: 1.5),
    ),
  );
}
