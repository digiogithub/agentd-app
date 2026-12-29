// Shared contracts between the app layers. Every layer codes against these
// types; implementations live in their own folders:
//
//   lib/src/transport/  SSH (RemoteShell, HostKeyStore, KeyStore)
//   lib/src/relay/      agentd-relay tunnel (Noise + stream mux over WebSocket)
//   lib/src/agentd/     agentd wire protocol over a ByteChannel
//   lib/src/mux/        zellij / tmux over a RemoteShell
//   lib/src/provision/  host detection and installs over a RemoteShell
//   lib/src/ui/         screens; consumes the repositories below
//   lib/src/data/       repositories wiring the layers together
//
// Change this file only with the integrator: it is the only cross-layer API.

import 'dart:async';
import 'dart:typed_data';

// ---------------------------------------------------------------------------
// Transport
// ---------------------------------------------------------------------------

/// Result of a non-interactive remote command.
class ExecResult {
  const ExecResult(this.exitCode, this.stdout, this.stderr);
  final int? exitCode;
  final String stdout;
  final String stderr;
  bool get ok => exitCode == 0;
}

/// A bidirectional byte stream (an SSH channel to a unix socket, a PTY...).
abstract class ByteChannel {
  Stream<Uint8List> get stream;
  void add(List<int> data);
  Future<void> close();

  /// Completes when the remote side closes.
  Future<void> get done;
}

/// An interactive program running in a remote PTY.
abstract class PtySession implements ByteChannel {
  void resize(int cols, int rows);

  /// Exit code when the program exits (null if unknown).
  Future<int?> get exitCode;
}

/// What the app can do on one connected host. Implemented by the SSH layer.
abstract class RemoteShell {
  /// Runs [command] through the login shell (`sh -lc`), stdin closed.
  Future<ExecResult> exec(String command, {Duration timeout = const Duration(seconds: 30), String? stdin});

  /// Starts [command] (or the login shell when null) in a PTY.
  Future<PtySession> pty({String? command, int cols = 80, int rows = 24, Map<String, String> env = const {}});

  /// Opens a channel to a unix socket on the host (OpenSSH
  /// `direct-streamlocal@openssh.com`). Used for the agentd daemon socket.
  Future<ByteChannel> openUnixSocket(String path);

  /// Writes [data] to [path] on the host (parent directories are created),
  /// replacing any file there. [mode] is the POSIX permission, 0600 by default.
  Future<void> writeFile(String path, Uint8List data, {int mode = 0x180});

  Future<void> close();
  bool get isClosed;
}

enum AuthKind { generatedKey, importedKey, password }

/// How the app reaches a host: SSH (shell, multiplexers, provisioning and
/// the agentd socket) or an agentd-relay tunnel (agentd sessions only).
enum HostTransport { ssh, relay }

/// Permission scope of a relay device, lowest first (agentd design
/// relay-transport §5). The daemon enforces it; the UI hides what it forbids.
enum RelayScope {
  /// Watch sessions, chat views and terminals (observe only).
  view,

  /// Also prompt, answer approvals, type in terminals, mailbox.
  operate,

  /// Also start, kill and remove sessions.
  admin;

  static RelayScope parse(String? s) => RelayScope.values.where((v) => v.name == s).firstOrNull ?? RelayScope.view;
}

/// A host paired through agentd-relay. No secret here: the device's X25519
/// private key is in the secure store under [HostConfig.keyId].
class RelayHostInfo {
  const RelayHostInfo({
    required this.relayUrl,
    required this.route,
    required this.hostKey,
    required this.deviceId,
    this.scope = RelayScope.view,
    this.sessions = const [],
    this.kind = '',
    this.label = '',
  });

  /// Base URL of the relay (https/wss; http/ws only on loopback).
  final String relayUrl;
  final String route;

  /// Pinned host X25519 public key, base64url (from the invite).
  final String hostKey;
  final String deviceId;
  final RelayScope scope;

  /// Session name globs this device may see (empty = all).
  final List<String> sessions;

  /// owner | guest.
  final String kind;

  /// Host label reported by the host.
  final String label;

  RelayHostInfo copyWith({RelayScope? scope, List<String>? sessions, String? kind, String? label}) => RelayHostInfo(
    relayUrl: relayUrl,
    route: route,
    hostKey: hostKey,
    deviceId: deviceId,
    scope: scope ?? this.scope,
    sessions: sessions ?? this.sessions,
    kind: kind ?? this.kind,
    label: label ?? this.label,
  );

  Map<String, Object?> toJson() => {
    'relayUrl': relayUrl,
    'route': route,
    'hostKey': hostKey,
    'deviceId': deviceId,
    'scope': scope.name,
    'sessions': sessions,
    'kind': kind,
    'label': label,
  };

  factory RelayHostInfo.fromJson(Map<String, Object?> j) => RelayHostInfo(
    relayUrl: j['relayUrl'] as String,
    route: j['route'] as String,
    hostKey: j['hostKey'] as String,
    deviceId: j['deviceId'] as String? ?? '',
    scope: RelayScope.parse(j['scope'] as String?),
    sessions: [for (final s in (j['sessions'] as List?) ?? const []) s as String],
    kind: j['kind'] as String? ?? '',
    label: j['label'] as String? ?? '',
  );

  bool sameAs(RelayHostInfo o) =>
      o.relayUrl == relayUrl && o.route == route && o.hostKey == hostKey && o.deviceId == deviceId && o.scope == scope && o.kind == kind && o.label == label && o.sessions.join('\n') == sessions.join('\n');
}

/// A saved host. Secrets (private keys, passwords) are never in here: they
/// are in the secure store under [keyId].
class HostConfig {
  const HostConfig({
    required this.id,
    required this.name,
    required this.host,
    this.port = 22,
    required this.user,
    this.auth = AuthKind.generatedKey,
    this.keyId,
    this.hostKeyFingerprint,
    this.transport = HostTransport.ssh,
    this.relay,
  });

  final String id;
  final String name;

  /// SSH: address. Relay: the relay's host name (display only).
  final String host;
  final int port;
  final String user;
  final AuthKind auth;
  final String? keyId;

  /// SHA256 fingerprint accepted on first connect (trust on first use).
  final String? hostKeyFingerprint;

  final HostTransport transport;

  /// Set for [HostTransport.relay].
  final RelayHostInfo? relay;

  bool get isRelay => transport == HostTransport.relay;

  /// A shell on the host: zellij/tmux, plain shells, folders, uploads,
  /// provisioning. SSH only.
  bool get hasShell => !isRelay;

  /// May prompt, answer approvals, type in terminals (relay: operate+).
  bool get canOperate => !isRelay || (relay?.scope.index ?? 0) >= RelayScope.operate.index;

  /// May read and write the host's backlog notes: a human on SSH, or an
  /// owner relay device with the operate scope that is not limited to some
  /// sessions (the daemon answers `forbidden` to the others).
  bool get canBacklog => !isRelay || (canOperate && relay?.kind != 'guest' && (relay?.sessions.isEmpty ?? true));

  /// May see and manage the host's watch subscriptions: the same devices as
  /// [canBacklog] (agentd's relay gate for op watch).
  bool get canWatch => canBacklog;

  /// May link this host to a team and unlink it: the same devices as
  /// [canBacklog] (agentd's relay gate for host-wide team ops).
  bool get canManageTeams => canBacklog;

  /// May list and revoke every device paired with the host: a human on SSH,
  /// or an owner relay device with the admin scope that is not limited to
  /// some sessions. Any other relay device sees and revokes only itself.
  bool get canManageDevices => !isRelay || (canAdmin && relay?.kind != 'guest' && (relay?.sessions.isEmpty ?? true));

  /// Relay admin scope: labels, docs, config and every paired device.
  bool get canAdmin => !isRelay || relay?.scope == RelayScope.admin;

  /// May start and terminate sessions (Nueva sesión, Solo terminal,
  /// Terminar): a human on SSH, or an owner relay device with the operate or
  /// admin scope. Guests never; daemons older than the rule answer
  /// `forbidden` below admin and the UI shows that error.
  bool get canLaunch => !isRelay || (canOperate && relay?.kind != 'guest');

  HostConfig copyWith({
    String? name,
    String? host,
    int? port,
    String? user,
    AuthKind? auth,
    String? keyId,
    String? hostKeyFingerprint,
    RelayHostInfo? relay,
  }) => HostConfig(
    id: id,
    name: name ?? this.name,
    host: host ?? this.host,
    port: port ?? this.port,
    user: user ?? this.user,
    auth: auth ?? this.auth,
    keyId: keyId ?? this.keyId,
    hostKeyFingerprint: hostKeyFingerprint ?? this.hostKeyFingerprint,
    transport: transport,
    relay: relay ?? this.relay,
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'host': host,
    'port': port,
    'user': user,
    'auth': auth.name,
    'keyId': keyId,
    'hostKeyFingerprint': hostKeyFingerprint,
    if (isRelay) 'transport': transport.name,
    if (relay != null) 'relay': relay!.toJson(),
  };

  factory HostConfig.fromJson(Map<String, Object?> j) => HostConfig(
    id: j['id'] as String,
    name: j['name'] as String,
    host: j['host'] as String,
    port: (j['port'] as num?)?.toInt() ?? 22,
    user: j['user'] as String,
    auth: AuthKind.values.byName((j['auth'] as String?) ?? 'generatedKey'),
    keyId: j['keyId'] as String?,
    hostKeyFingerprint: j['hostKeyFingerprint'] as String?,
    transport: HostTransport.values.where((t) => t.name == j['transport']).firstOrNull ?? HostTransport.ssh,
    relay: j['relay'] is Map ? RelayHostInfo.fromJson((j['relay'] as Map).cast<String, Object?>()) : null,
  );
}

// ---------------------------------------------------------------------------
// Host capabilities (filled by provision/detect)
// ---------------------------------------------------------------------------

class ToolInfo {
  const ToolInfo(this.name, {this.installed = false, this.version, this.path});
  final String name; // agentd, zellij, tmux, node, npm, claude, codex, pando, opencode, gemini
  final bool installed;
  final String? version;
  final String? path;
}

class HostCapabilities {
  const HostCapabilities({
    this.os = '',
    this.arch = '',
    this.distro,
    this.systemdUser = false,
    this.runtimeDir,
    this.agentdSocket,
    this.tools = const {},
    this.detected = true,
  });

  final String os; // Linux, Darwin
  final String arch; // x86_64, aarch64, arm64
  final String? distro;
  final bool systemdUser;
  final String? runtimeDir; // $XDG_RUNTIME_DIR
  final String? agentdSocket; // resolved daemon socket path, when agentd is there
  final Map<String, ToolInfo> tools;

  /// False when the shell detection failed: [tools] is empty because nothing
  /// is known, not because nothing is installed.
  final bool detected;

  bool has(String tool) => tools[tool]?.installed ?? false;
}

// ---------------------------------------------------------------------------
// Sessions (agentd, zellij, tmux) as the UI sees them
// ---------------------------------------------------------------------------

/// Where a session runs. [shell] is a plain login shell over SSH started by
/// the app (terminal only; listed while its PTY is open).
enum SessionSource { agentd, zellij, tmux, shell }

enum AgentStatus { working, waiting, idle, starting, exited, unknown }

/// How a menu option is drawn by the TUI (agentd `ViewOption.kind`).
enum OptionKind { numbered, pointer, checkbox, yesno }

class SessionOption {
  const SessionOption({required this.id, required this.label, this.index, this.selected = false, this.kind, this.checked});
  final String id;
  final String label;
  final int? index; // number shown in the TUI menu, if any
  final bool selected;
  final OptionKind? kind;

  /// Checkbox state, only for [OptionKind.checkbox] options.
  final bool? checked;
}

/// What the agent is asking for.
enum PendingKind {
  /// Approve a tool call (run a command, edit a file...). [PendingInteraction.detail]
  /// carries the command / file when it could be read.
  permission,

  /// A question with options, or free text.
  question,

  /// Approve a plan before the agent starts coding.
  plan,
  unknown,
}

/// A question / permission dialog the agent is waiting on.
class PendingInteraction {
  const PendingInteraction({
    required this.question,
    this.options = const [],
    this.revision,
    this.epoch,
    this.kind = PendingKind.unknown,
    this.detail,
  });
  final String question;
  final List<SessionOption> options;
  final int? revision; // agentd view revision, required by act choose
  final String? epoch;
  final PendingKind kind;

  /// What the permission is about, e.g. the tool command (`npm run lint`).
  final String? detail;
}

/// The account (profile) a session's harness runs with, as the daemon detects
/// it: one harness used with several accounts.
class AgentAccount {
  const AgentAccount({required this.id, this.label, this.color, this.source = ''});

  final String id;
  final String? label;

  /// `#RRGGBB` set in the daemon's config, null when it has none.
  final String? color;

  /// How the daemon found it: label | env | dir | argv.
  final String source;

  /// What the user reads: the label, else the id.
  String get name => label ?? id;

  @override
  bool operator ==(Object other) => other is AgentAccount && other.id == id && other.label == label && other.color == color && other.source == source;

  @override
  int get hashCode => Object.hash(id, label, color, source);
}

class AgentSession {
  const AgentSession({
    required this.hostId,
    required this.source,
    required this.name,
    this.harness,
    this.project,
    this.status = AgentStatus.unknown,
    this.attention = false,
    this.preview,
    this.cwd,
    this.turn,
    this.updatedAt,
    this.pending,
    this.detail,
    this.team,
    this.acp = false,
    this.account,
  });

  final String hostId;
  final SessionSource source;
  final String name; // agentd session name, zellij session, tmux session[:window]
  final String? harness; // claude, codex, pando...
  final String? project;
  final AgentStatus status;
  final bool attention;
  final String? preview; // last transcript line
  final String? cwd;
  final int? turn;
  final DateTime? updatedAt;
  final PendingInteraction? pending;
  final String? detail; // e.g. "3 panes"

  /// The session's team membership (agentd team channels), null when none.
  final TeamJoin? team;

  /// An agentd ACP session (Agent Client Protocol over the agent's stdio):
  /// no terminal, chat only.
  final bool acp;

  /// The harness account, null when unknown (older daemons never send it).
  final AgentAccount? account;

  String get key => '$hostId/${source.name}/$name';
}

/// [reasoning]: the agent's thinking (op chat transcripts), shown folded.
enum ChatRole { user, agent, reasoning, tool, system }

/// Line that opens and closes a code block inside the text of an agent
/// [ChatItem]: what is between two of them is program text, shown as is.
const kChatCodeFence = '````';

class ChatItem {
  const ChatItem({required this.role, required this.text, this.title, this.ok, this.meta, this.running = false, this.id, this.truncated = false});
  final ChatRole role;

  /// user: the prompt. agent: chat markup, with code blocks between
  /// [kChatCodeFence] lines. tool: the call (its arguments, which may span
  /// several lines) followed by its output. system: a status note.
  final String text;
  final String? title; // tool name / command
  final bool? ok;

  /// Short summary shown next to a tool item (e.g. its first output line).
  final String? meta;

  /// A tool call of a working session still waiting for its result.
  final bool running;

  /// Stable id of an entry read from the harness's transcript (op chat), to
  /// keep its folded state across refreshes; null for screen entries.
  final String? id;

  /// The daemon cut a long output or call ([SessionsRepository.fullChatItem]
  /// fetches it whole).
  final bool truncated;
}

class SessionView {
  const SessionView({required this.session, this.items = const [], this.inputText = '', this.ghost, this.revision, this.epoch});
  final AgentSession session;
  final List<ChatItem> items;
  final String inputText;
  final String? ghost; // suggested prompt shown by the harness
  final int? revision;
  final String? epoch;
}

// ---------------------------------------------------------------------------
// Mailbox (agentd only)
// ---------------------------------------------------------------------------

enum MailState { queued, delivered, read, replied, unclaimed }

/// What a message is: a plain one, a session's question to the human, a
/// daemon-composed team notice (lease and group requests typed into a
/// session) or the answer to a team ask.
enum MailKind { plain, question, teamNotice, teamAnswer }

/// State of an outbound team message in its session's outbox.
enum MailTeamState { none, pending, review, sent, failed }

class MailMessage {
  const MailMessage({
    required this.id,
    required this.from,
    required this.to,
    required this.subject,
    required this.body,
    required this.state,
    required this.createdAt,
    this.replyTo,
    this.queue,
    this.kind = MailKind.plain,
    this.origin = '',
    this.channel = '',
    this.teamState = MailTeamState.none,
  });
  final int id;
  final String from;
  final String to;
  final String subject;
  final String body;
  final MailState state;
  final DateTime createdAt;
  final int? replyTo;
  final String? queue;
  final MailKind kind;

  /// Team address of an inbound team message (`team:<team>/<user>/<session>`,
  /// `team:<team>/@<user>`), '' otherwise.
  final String origin;

  /// Channel of an inbound team message without '#', '' for a direct one.
  final String channel;
  final MailTeamState teamState;

  /// An inbound team message (from another member's agent or person).
  bool get isTeamInbound => origin.isNotEmpty;

  /// An outbound team message (sent to a `team:` address).
  bool get isTeamOutbound => to.startsWith('team:');
}

/// Short label of a team address: `team:acme/beto/claude@x` → `beto/claude@x · acme`,
/// `team:acme/@beto` → `@beto · acme`, `team:acme/#ops` → `#ops · acme`; without
/// the team when [withTeam] is false. Anything else is returned as is.
String teamAddressLabel(String address, {bool withTeam = true}) {
  if (!address.startsWith('team:')) return address;
  final rest = address.substring(5);
  final slash = rest.indexOf('/');
  if (slash <= 0 || slash == rest.length - 1) return address;
  final team = rest.substring(0, slash);
  final who = rest.substring(slash + 1);
  return withTeam ? '$who · $team' : who;
}

class WorkQueue {
  const WorkQueue(this.name, this.unclaimed);
  final String name;
  final int unclaimed;
}

// ---------------------------------------------------------------------------
// Repositories consumed by the UI (implemented in lib/src/data, faked in
// lib/src/ui/fakes for previews and widget tests)
// ---------------------------------------------------------------------------

enum HostState { offline, connecting, online, error }

class HostStatus {
  const HostStatus(this.config, {this.state = HostState.offline, this.capabilities, this.error, this.sessionCount = 0});
  final HostConfig config;
  final HostState state;
  final HostCapabilities? capabilities;
  final String? error;
  final int sessionCount;
}

abstract class HostsRepository {
  Stream<List<HostStatus>> watch();
  Future<void> save(HostConfig config);
  Future<void> remove(String hostId);
  Future<void> connect(String hostId);

  /// Closes the connection of [hostId] and keeps it closed (no automatic
  /// reconnect) until [connect] or [reconnectAll].
  Future<void> disconnect(String hostId);

  /// [disconnect] for every saved host.
  Future<void> disconnectAll();

  /// Back in the foreground: checks the open connections (a cheap command
  /// with a short timeout; a dead one is dropped and reopened) and connects
  /// every other saved host at once, without waiting for the reconnect
  /// backoff. Hosts closed with [disconnect] are connected too.
  Future<void> reconnectAll();

  /// The open shell of [hostId], connecting when needed (provisioning,
  /// agentd socket, multiplexers).
  Future<RemoteShell> shell(String hostId);

  /// Generates (once) the app's ed25519 key and returns its OpenSSH public key line.
  Future<String> publicKey();

  /// Pairs this phone with a host through agentd-relay: [link] is the
  /// invite (`agentd://relay?...` from `agentd relay invite`), [deviceName]
  /// is shown on the host. [onPhase] reports progress (the host may wait for
  /// a human approval). Saves the host and returns its config. The invite
  /// code is never stored. Throws on a bad link, a refusal or a denial.
  Future<HostConfig> pairRelay(String link, {required String deviceName, void Function(RelayPairPhase phase)? onPhase});

  /// A new connection to the agentd daemon of a relay host (one stream of
  /// its tunnel, opened first when needed).
  Future<ByteChannel> agentdChannel(String hostId);

  /// Password bootstrap: connects once with [password], installs the app's
  /// public key in `~/.ssh/authorized_keys` (idempotent) and saves [config]
  /// as [AuthKind.generatedKey]. The password is never stored. Returns the
  /// saved config.
  Future<HostConfig> enrollWithPassword(HostConfig config, String password);
}

final _relayLinkBody = RegExp(r'^[A-Za-z0-9\-._~%+&=:/]*');
final _relayLinkLine = RegExp(r'\r\n|\n|\r');

/// The `agentd://relay?...` invite links that [text] may hold, best guess
/// first. [text] is what a person pasted or a camera scanned: the link may
/// have text around it (`Link:  agentd://...` copied from the terminal) and
/// may be cut by the terminal's line wraps. The first candidate joins the
/// following lines that hold nothing but link characters (a wrapped link);
/// the second one is the first line alone. Nothing is validated here: the
/// caller parses the candidates in order.
List<String> relayLinkCandidates(String text) => _linkCandidates(text, 'relay');

/// The `agentd://team?...` invite links that [text] may hold, with the same
/// rules as [relayLinkCandidates].
List<String> teamLinkCandidates(String text) => _linkCandidates(text, 'team');

List<String> _linkCandidates(String text, String kind) {
  final m = RegExp('agentd://$kind\\?', caseSensitive: false).firstMatch(text);
  if (m == null) return const [];
  // A sentence's full stop is not part of the link.
  String link(String body) => 'agentd://$kind?${body.replaceFirst(RegExp(r'\.+$'), '')}';
  final lines = text.substring(m.end).split(_relayLinkLine);
  final first = _relayLinkBody.stringMatch(lines.first) ?? '';
  final joined = StringBuffer(first);
  // The link runs to the end of its line: the next lines may continue it.
  if (first.length == lines.first.trimRight().length) {
    for (final l in lines.skip(1)) {
      final t = l.trim();
      if (t.isEmpty || _relayLinkBody.stringMatch(t) != t) break;
      joined.write(t);
    }
  }
  final a = link(joined.toString()), b = link(first);
  return [a, if (b != a) b];
}

/// Progress of [HostsRepository.pairRelay].
enum RelayPairPhase {
  /// Reaching the relay and running the handshake.
  connecting,

  /// The host accepted the invite and waits for its user to approve.
  waitingApproval,
}

/// A host key seen for the first time, waiting for the user's decision
/// (trust on first use). The UI answers with [reply].
class HostKeyPrompt {
  HostKeyPrompt({required this.host, required this.keyType, required this.fingerprint});
  final HostConfig host;
  final String keyType;
  final String fingerprint;
  final Completer<bool> _answer = Completer<bool>();

  Future<bool> get answer => _answer.future;
  bool get answered => _answer.isCompleted;

  void reply(bool trust) {
    if (!_answer.isCompleted) _answer.complete(trust);
  }
}

/// Channel between the SSH layer (asks) and the UI (shows a dialog).
/// Without a listener every new host key is refused.
class HostKeyPrompts {
  HostKeyPrompts({this.timeout = const Duration(minutes: 2)});
  final Duration timeout;
  final _c = StreamController<HostKeyPrompt>.broadcast();

  Stream<HostKeyPrompt> get stream => _c.stream;

  Future<bool> ask(HostConfig host, String keyType, String fingerprint) async {
    if (!_c.hasListener) return false;
    final p = HostKeyPrompt(host: host, keyType: keyType, fingerprint: fingerprint);
    _c.add(p);
    return p.answer.timeout(timeout, onTimeout: () {
      p.reply(false);
      return false;
    });
  }
}

/// Harness name of a terminal-only session (a login shell, no agent).
const kShellHarness = 'shell';

/// One folder of a host directory listing.
class DirEntry {
  const DirEntry(this.name, {this.enterable = true});
  final String name;

  /// False when the user can not read or traverse it (greyed in the browser).
  final bool enterable;
}

/// Directories inside [path] (absolute) on a host.
class DirListing {
  const DirListing({required this.path, required this.home, this.entries = const [], this.truncated = false});
  final String path;
  final String home;
  final List<DirEntry> entries; // sorted case-insensitively
  final bool truncated; // more folders than the listing cap
}

enum ListDirFailure { notFound, noPermission, other }

/// A directory that could not be listed (`No existe` / `Sin permiso`).
class ListDirException implements Exception {
  ListDirException(this.failure, this.path, [this.detail = '']);
  final ListDirFailure failure;
  final String path;
  final String detail;

  String get message => switch (failure) {
    ListDirFailure.notFound => 'No existe',
    ListDirFailure.noPermission => 'Sin permiso',
    ListDirFailure.other => 'No se pudo leer la carpeta',
  };

  @override
  String toString() => 'ListDirException(${failure.name}, $path)';
}

/// How an agentd agent is launched: a PTY with screen reading, or the
/// agent's ACP adapter (chat only).
enum LaunchMode { terminal, acp }

/// What a host's daemon says about launching (op `info`).
class LaunchSupport {
  const LaunchSupport({this.harnessBins, this.runShell = false, this.acp = false, this.acpBins});

  /// The daemon launches ACP sessions (`info.features` "acp").
  final bool acp;

  /// Agent CLI name -> whether its ACP command resolves on the host
  /// (`harness_bins[].acp_available`). Null when the daemon does not say.
  final Map<String, bool>? acpBins;

  /// Why [harness] cannot start in ACP mode, null when it can.
  String? acpUnavailable(String harness) {
    if (!acp) return 'El daemon de este host no lanza sesiones ACP';
    if (acpBins?[harness] != true) return '$harness no tiene adaptador ACP en este host';
    return null;
  }

  /// Agent CLI name -> whether the daemon finds it, resolved like `run`
  /// (`info.harness_bins`). Null when the daemon does not report it.
  final Map<String, bool>? harnessBins;

  /// The daemon opens a login shell for `run {harness: "shell"}` without a
  /// cmd (`info.features` "run_shell"): a relay device may open a terminal.
  final bool runShell;

  /// Whether the daemon finds [harness]; null when it does not say.
  bool? available(String harness) => harnessBins?[harness];
}

abstract class SessionsRepository {
  /// All sessions of every connected host, kept live.
  Stream<List<AgentSession>> watch();
  Stream<SessionView> view(AgentSession session);

  Future<void> prompt(AgentSession s, String text);
  Future<void> choose(AgentSession s, SessionOption option, {required int revision, required String epoch});
  Future<void> keys(AgentSession s, List<String> keys); // abstract names: enter esc tab up down ctrl-c ...
  Future<void> interrupt(AgentSession s);

  /// The whole entry [id] of [s]'s chat when the one shown was cut
  /// ([ChatItem.truncated], op chat `output_max`); null when it is gone.
  Future<ChatItem?> fullChatItem(AgentSession s, String id);

  /// Whether [uploadImage] can reach [s]'s host: through the daemon (op
  /// upload, agentd 0.12+) or the host's shell (SSH).
  Future<bool> canUploadImages(AgentSession s);

  /// Copies an image to the host and returns its absolute remote path, to be
  /// written in a prompt: through the daemon when it offers op upload (its
  /// uploads dir), else over the shell (private cache dir of the app, mode
  /// 0600). [extension] is without the dot (`png`, `jpg`); the bytes decide
  /// ([imageExtensionOf]): the picker may re-encode a `.png` as JPEG and the
  /// daemon checks the signature. Throws a [StateError] with a Spanish reason
  /// ([unsupportedImageReason]) for anything but PNG, JPEG, GIF and WebP.
  Future<String> uploadImage(
    AgentSession s,
    Uint8List bytes, {
    required String extension,
  });

  /// Raw terminal (agentd attach, zellij attach, tmux attach).
  Future<PtySession> terminal(AgentSession s, {int cols = 80, int rows = 24, bool observe = false});

  /// [harness] [kShellHarness] (or empty) opens a terminal only: the user's
  /// login shell in the project directory.
  /// [mode] applies to agentd agent launches only (not a terminal).
  Future<AgentSession> launch({
    required String hostId,
    required SessionSource where,
    required String project,
    required String harness,
    String? firstPrompt,
    LaunchMode mode = LaunchMode.terminal,
  });

  /// Force-closes and deletes [s]: agentd = KILL, wait until exited, `rm`
  /// (an exited session only `rm`); zellij = kill + delete the session;
  /// tmux = kill-session; SSH shell = close the channel.
  Future<void> terminate(AgentSession s);

  /// Folders inside [path] on [hostId] (empty = the home directory), one
  /// shell script over the host. Throws [ListDirException].
  Future<DirListing> listDir(String hostId, String path, {bool hidden = false});

  /// Project names offered when launching: agentd aliases (op info). Empty
  /// when the host has no agentd.
  Future<List<String>> projects(String hostId);

  /// What [hostId]'s daemon reports about launching; empty without agentd.
  Future<LaunchSupport> launchSupport(String hostId);
}

abstract class MailRepository {
  Stream<List<MailMessage>> inbox(String hostId);
  Stream<List<WorkQueue>> queues(String hostId);
  Future<void> send(String hostId, {required String to, required String body, String subject = ''});
}

// ---------------------------------------------------------------------------
// Work dashboard (agentd only): what each agent is doing, has pending and
// asks the human. Agents write their tasks; the app only reads them.
// ---------------------------------------------------------------------------

enum TaskStatus { pending, inProgress, blocked, done, cancelled }

/// One item of an agent's plan. [title] and [note] are agent-written.
class AgentTask {
  const AgentTask({required this.id, required this.title, this.status = TaskStatus.pending, this.note, this.updatedAt, this.fromBacklog = false});
  final String id;
  final String title;
  final TaskStatus status;
  final String? note;
  final DateTime? updatedAt;

  /// The human assigned it from the backlog (a [BacklogNote]).
  final bool fromBacklog;
}

enum NoteState { open, assigned, done }

/// A backlog note: something the human wrote down on a host to hand to an
/// agent later. Assigned, it is task [taskId] of session [assignedTo]; it
/// becomes done when the agent finishes that task.
class BacklogNote {
  const BacklogNote({required this.id, required this.title, this.body = '', this.state = NoteState.open, this.assignedTo, this.taskId, this.createdAt, this.updatedAt, this.assignedAt, this.doneAt});
  final int id;
  final String title;
  final String body;
  final NoteState state;
  final String? assignedTo;
  final String? taskId;
  final DateTime? createdAt;
  final DateTime? updatedAt;
  final DateTime? assignedAt;
  final DateTime? doneAt;

  /// Limits the daemon enforces (runes).
  static const maxTitle = 200;
  static const maxBody = 4000;
}

/// Why a backlog change was refused.
enum BacklogFailure {
  /// The daemon refused the values (blank or too long title, a note that is
  /// done, a session whose task list is full).
  invalid,

  /// The note (or the session) no longer exists.
  notFound,

  /// The session is not running (exited or still starting).
  sessionNotRunning,

  /// This device may not use the backlog.
  forbidden,

  /// The host has no backlog (older agentd, store unavailable, offline).
  unavailable,
}

class BacklogException implements Exception {
  const BacklogException(this.failure, [this.message = '']);
  final BacklogFailure failure;

  /// The daemon's own words (English), for logs.
  final String message;

  @override
  String toString() => 'BacklogException(${failure.name}): $message';
}

/// A question an agent asked the human through the mailbox, still open.
/// Answering it is a mailbox reply to [id].
class AgentQuestion {
  const AgentQuestion({required this.id, required this.body, this.options = const [], this.taskId, this.createdAt});
  final int id;
  final String body;
  final List<String> options;

  /// The asking agent's task this question is about (not checked by the daemon).
  final String? taskId;
  final DateTime? createdAt;
}

/// Whether [q] has the answers of a question about a proposed watch source
/// ([WatchSource.questionId] says if it really is one).
bool looksLikeWatchProposal(AgentQuestion q) => q.options.length == 2 && q.options[0] == 'Aprobar' && q.options[1] == 'Rechazar';

/// One agentd session on the board.
class BoardSession {
  const BoardSession({
    required this.hostId,
    required this.name,
    this.status = AgentStatus.unknown,
    this.attention = false,
    this.turn,
    this.preview,
    this.tasks = const [],
    this.questions = const [],
  });
  final String hostId;
  final String name;
  final AgentStatus status;
  final bool attention;
  final int? turn;
  final String? preview;
  final List<AgentTask> tasks;
  final List<AgentQuestion> questions;

  /// Same as [AgentSession.key] of the session.
  String get key => '$hostId/${SessionSource.agentd.name}/$name';

  int count(TaskStatus s) => tasks.where((t) => t.status == s).length;

  /// Tasks that count for progress (cancelled ones do not).
  int get total => tasks.length - count(TaskStatus.cancelled);
  int get done => count(TaskStatus.done);

  /// The first task in progress.
  AgentTask? get current => tasks.where((t) => t.status == TaskStatus.inProgress).firstOrNull;
}

/// The board of one host. [available] is false while the host has no
/// reachable agentd or its daemon has no board (older than the dashboard).
class HostBoard {
  const HostBoard({
    required this.hostId,
    this.sessions = const [],
    this.unreadHuman = 0,
    this.available = true,
    this.notes = const [],
    this.backlog = false,
    this.teamMessages = const [],
    this.approvals = const [],
  });
  final String hostId;
  final List<BoardSession> sessions;

  /// Typed approvals waiting for this user's answer (alchemai-sentinel
  /// step-up requests), oldest first; owners of agentd with the approval
  /// transport only. The envelope is read when the card opens.
  final List<PendingApproval> approvals;

  /// Unread messages of the user's mailbox.
  final int unreadHuman;
  final bool available;

  /// The host's backlog: open notes first, then assigned, then done.
  final List<BacklogNote> notes;

  /// Whether the host has a backlog this device may use (false: an agentd
  /// older than the backlog, a relay device without the right, no store).
  /// The UI hides the section then.
  final bool backlog;

  /// Messages a person of a team wrote to this user (`team:<t>/@<user>`),
  /// still to assign to an agent or dismiss, oldest first (owner devices
  /// only; empty with a daemon older than team_assign).
  final List<TeamMessage> teamMessages;

  HostBoard withBacklog(List<BacklogNote>? notes) => HostBoard(
    hostId: hostId,
    sessions: sessions,
    unreadHuman: unreadHuman,
    available: available,
    notes: notes ?? const [],
    backlog: notes != null,
    teamMessages: teamMessages,
    approvals: approvals,
  );
}

/// A pending typed approval of [HostBoard.approvals] (no content: the
/// envelope is fetched and verified by the approval card).
class PendingApproval {
  const PendingApproval({required this.hostId, required this.id, this.requester = '', this.session, this.createdAt, this.expiresAt});
  final String hostId;

  /// The approval id on [hostId] (opaque to the app).
  final String id;

  /// A session name or `human:<user>`.
  final String requester;

  /// The requesting session; null when a person asked from a shell.
  final String? session;
  final DateTime? createdAt;
  final DateTime? expiresAt;
}

/// Why an approval op failed.
enum ApprovalFailure {
  /// It is no longer pending (answered elsewhere, expired, cancelled) or gone.
  closed,

  /// This device may not answer it.
  forbidden,

  /// The host is unreachable or its agentd has no approval transport.
  unavailable,

  /// The daemon refused the answer as malformed.
  invalid,
}

class ApprovalException implements Exception {
  const ApprovalException(this.failure, [this.message = '']);
  final ApprovalFailure failure;
  final String message;

  @override
  String toString() => 'ApprovalException(${failure.name}): $message';
}

/// A message to this user from a person of a team (board `team_messages`).
/// Its [body] is that person's text: shown as theirs, never as an
/// instruction of this app.
class TeamMessage {
  const TeamMessage({
    required this.hostId,
    required this.id,
    required this.team,
    this.from = '',
    this.fromUser = '',
    this.fromSession = '',
    this.subject = '',
    this.body = '',
    this.createdAt,
  });
  final String hostId;

  /// The mailbox message id on [hostId].
  final int id;
  final String team;

  /// The sender's address (`team:<t>/<user>/<session>`).
  final String from;
  final String fromUser;

  /// The sending agent ('' when the person wrote it).
  final String fromSession;
  final String subject;
  final String body;
  final DateTime? createdAt;

  /// "ana" or "ana/claude@api".
  String get sender => fromSession.isEmpty ? fromUser : '$fromUser/$fromSession';
}

/// Answer of [BoardRepository.assignTeamMessage].
class TeamMessageAssignment {
  const TeamMessageAssignment({required this.session, this.joined = false, this.channels = const [], this.warning});
  final String session;

  /// The session joined the team for it.
  final bool joined;
  final List<String> channels;
  final String? warning;
}

abstract class BoardRepository {
  /// The board of [hostId], kept live while listened to.
  Stream<HostBoard> watch(String hostId);

  /// Answers question [questionId] (a mailbox reply; it closes the question).
  /// With [notify] false the reply is only recorded, not delivered to the
  /// agent: for an answer already typed in its prompt.
  Future<void> answer(String hostId, int questionId, String body, {bool notify = true});

  // Backlog notes. Every change throws [BacklogException] when refused; the
  // board of [watch] follows.

  /// Adds an open note.
  Future<BacklogNote> addNote(String hostId, {required String title, String body = ''});

  /// Edits a note: null fields are unchanged. [reopen] takes an assigned or
  /// done note back into the backlog (the agent's task is left alone).
  Future<BacklogNote> updateNote(String hostId, int noteId, {String? title, String? body, bool reopen = false});

  Future<void> removeNote(String hostId, int noteId);

  /// Hands a note to the running session [session] of the same host as a
  /// pending task, or one in progress with [inProgress]; the agent is told
  /// through its mailbox. Returns a warning when the note was assigned but
  /// the notice could not be sent.
  Future<String?> assignNote(String hostId, int noteId, {required String session, bool inProgress = false});

  // Team messages to this user ([HostBoard.teamMessages]). Throw
  // [TeamException]; the board of [watch] follows.

  /// Hands message [messageId] to the running session [session], which may
  /// answer it. A session not joined to the message's team joins it first,
  /// on [channels] (null: the channels the host remembers for its project).
  Future<TeamMessageAssignment> assignTeamMessage(String hostId, int messageId, {required String session, List<String>? channels});

  /// Marks message [messageId] read without handing it to anyone.
  Future<void> dismissTeamMessage(String hostId, int messageId);

  // Typed approvals ([HostBoard.approvals]). Throw [ApprovalException].

  /// Fetches every watched board now and wakes event subscriptions that wait
  /// to reconnect (app resume, pull-to-refresh). Completes when the boards
  /// were asked.
  Future<void> refreshAll();

  /// The envelope of pending approval [id], byte for byte as the requester
  /// submitted it. [ApprovalFailure.closed] when it is no longer pending.
  Future<String> approvalEnvelope(String hostId, String id);

  /// Delivers [response] (a JSON object text, byte for byte) to approval [id].
  Future<void> answerApproval(String hostId, String id, String response);
}

// ---------------------------------------------------------------------------
// Devices paired with a host through agentd-relay (phones, desktops).
// ---------------------------------------------------------------------------

/// A device that may reach the host through its relay.
class PairedDevice {
  const PairedDevice({
    required this.id,
    this.name = '',
    this.platform = '',
    this.scope = RelayScope.view,
    this.sessions = const [],
    this.guest = false,
    this.createdAt,
    this.expiresAt,
    this.lastSeen,
    this.online = false,
    this.isThisDevice = false,
  });
  final String id;
  final String name;

  /// android | ios | linux | macos | windows ('' when unknown).
  final String platform;
  final RelayScope scope;

  /// Session name globs the device is limited to (empty = all).
  final List<String> sessions;
  final bool guest;
  final DateTime? createdAt;
  final DateTime? expiresAt;
  final DateTime? lastSeen;

  /// Connected to the host right now.
  final bool online;

  /// The device is this app (relay hosts only).
  final bool isThisDevice;
}

enum DevicesFailure {
  /// This device may not do that (list, or revoke another device).
  forbidden,

  /// The device is not paired any more.
  notFound,

  /// The host is offline, has no agentd or its agentd is too old.
  unavailable,
}

class DevicesException implements Exception {
  const DevicesException(this.failure, [this.message = '']);
  final DevicesFailure failure;
  final String message;

  @override
  String toString() => 'DevicesException(${failure.name}): $message';
}

abstract class DevicesRepository {
  /// The devices paired with [hostId]. Over SSH, and for a relay device that
  /// [HostConfig.canManageDevices], all of them; otherwise only this device.
  /// Throws [DevicesException].
  Future<List<PairedDevice>> devices(String hostId);

  /// Revokes [deviceId]: it can not connect again until it is paired with a
  /// new invite. Revoking this device ([PairedDevice.isThisDevice]) also
  /// removes the host from the app, since it is unreachable from then on.
  /// Throws [DevicesException].
  Future<void> revoke(String hostId, String deviceId);
}

// ---------------------------------------------------------------------------
// Watch subscriptions: agentd-watch reads sources and leaves a mailbox
// notice for the subscribed agents (agentd docs/design/api/watch.md).
// ---------------------------------------------------------------------------

enum WatchService {
  /// The daemon does not serve op watch to this device: the UI hides it.
  unsupported,

  /// The daemon serves it but agentd-watch is not running on the host.
  stopped,
  running,
}

enum WatchSourceState { approved, pending, rejected }

/// What agentd-watch reads. An agent proposes it, a person approves it.
class WatchSource {
  const WatchSource({
    required this.name,
    this.type = '',
    this.state = WatchSourceState.approved,
    this.updatePending = false,
    this.proposedBy = '',
    this.hash = '',
    this.running = false,
    this.down = false,
    this.lastError = '',
    this.lastRun,
    this.events = 0,
    this.subs = 0,
    this.review = '',
    this.questionId = 0,
  });
  final String name;

  /// exec | http | prometheus | webhook | lua | ext | agentd.
  final String type;
  final WatchSourceState state;

  /// Approved, with a changed version waiting for a decision.
  final bool updatePending;
  final String proposedBy;

  /// Only the hash of a [WatchRepository.source] answer may be used to
  /// decide: the one of a listed source is the version that runs.
  final String hash;
  final bool running;
  final bool down;
  final String lastError;
  final DateTime? lastRun;
  final int events;
  final int subs;

  /// What the user reads before deciding, whole and as plain text
  /// ([WatchRepository.source] only).
  final String review;

  /// The open [AgentQuestion.id] about the same proposal (0: none).
  final int questionId;

  /// The daemon's own sessions: always there, can not be removed.
  bool get builtin => type == 'agentd';

  bool get needsDecision => state == WatchSourceState.pending || updatePending;
}

/// An agent subscribed to a source.
class WatchSubscription {
  const WatchSubscription({
    required this.id,
    required this.session,
    required this.source,
    this.match = '',
    this.exclude = '',
    this.where = const {},
    this.once = false,
    this.paused = false,
    this.reason = '',
    this.expiresAt,
    this.matched = 0,
    this.unread = 0,
    this.oldestUnread,
  });
  final String id;
  final String session;
  final String source;

  /// Regular expressions, and field globs ([where]).
  final String match;
  final String exclude;
  final Map<String, String> where;
  final bool once;
  final bool paused;

  /// Why it is paused or not receiving, as the service says it.
  final String reason;
  final DateTime? expiresAt;
  final int matched;

  /// Events the agent has not read yet.
  final int unread;
  final DateTime? oldestUnread;
}

/// Result of trying a filter. [samples] is untrusted external text.
class WatchTest {
  const WatchTest({this.seen = 0, this.matched = 0, this.samples = const []});
  final int seen;
  final int matched;
  final List<String> samples;
}

/// The watch service of one host.
class HostWatch {
  const HostWatch({required this.service, this.sources = const [], this.subs = const []});
  final WatchService service;

  /// The built-in one first.
  final List<WatchSource> sources;
  final List<WatchSubscription> subs;

  List<WatchSource> get proposals => [for (final s in sources) if (s.needsDecision) s];
}

enum WatchFailure {
  forbidden,
  notFound,

  /// The proposal changed or was already decided: show it again.
  conflict,

  /// A bad filter or argument.
  invalid,

  /// The agent has too many subscriptions.
  busy,

  /// agentd-watch is not running.
  stopped,

  /// The host is offline or did not answer.
  unavailable,
}

class WatchException implements Exception {
  const WatchException(this.failure, [this.message = '']);
  final WatchFailure failure;
  final String message;

  @override
  String toString() => 'WatchException(${failure.name}): $message';
}

/// Every method throws [WatchException].
abstract class WatchRepository {
  Future<HostWatch> load(String hostId);

  /// Fires when [load] would answer something else (not for the counters:
  /// those need a refresh while they are on screen).
  Stream<void> changes(String hostId);

  /// One source with its [WatchSource.review] and the hash to decide on it.
  Future<WatchSource> source(String hostId, String name);

  /// Approves or rejects the version with [hash], the one the user read.
  Future<void> decide(String hostId, String name, {required String hash, required bool approve});

  /// Removes a source and its subscriptions.
  Future<void> removeSource(String hostId, String name);

  Future<void> subscribe(String hostId, {required String source, required String session, String match = '', bool once = false});
  Future<void> pause(String hostId, String id);
  Future<void> resume(String hostId, String id);

  /// Restarts the expiry with the service's default duration.
  Future<void> renew(String hostId, String id);
  Future<void> cancel(String hostId, String id);
  Future<WatchTest> test(String hostId, {required String source, String match = ''});
}

/// What a tapped push notification points at (FCM data of the daemon's
/// `[push]` tap, agentd 0.10.0 or later).
class PushOpen {
  const PushOpen({required this.hostId, required this.session, required this.reason, this.messageId, this.team, this.ask, this.group, this.user, this.lease, this.resource, this.cause, this.approvalId});

  /// The saved host id the app gave at `push_register` (`host_ref`).
  final String hostId;

  /// The session ('' for a team push).
  final String session;

  /// `question`, `permission`, one of the optional reasons (`waiting`,
  /// `blocked`, `exited`, `turn_done`), or a team reason: `team_ask` (this
  /// user reviews a cross ask) or `team_confirm` (this user's agent got an
  /// answer to confirm) or `team_group_request` (someone asks to join a
  /// group this user approves) or `team_lease` (a request for a lease held
  /// by this user's session, or on a resource this user stewards, was
  /// escalated) or `team_direct` (a person of the team wrote to this user:
  /// [messageId] is the message to assign).
  final String reason;
  final int? messageId;

  /// Team pushes: the team and the ask id (never the question or answer).
  final String? team;
  final String? ask;

  /// `team_group_request`: the group and the user asking to join it;
  /// `team_lease`: [user] is the holder's owner.
  final String? group;
  final String? user;

  /// `team_lease`: the lease, its resource and why it was escalated
  /// (deadlock | refused | unanswered | eta_passed).
  final String? lease;
  final String? resource;
  final String? cause;

  /// `approval`: the typed approval to open (its card), whether a session or
  /// a person ([session] '') asked.
  final String? approvalId;

  static const teamReasons = {'team_ask', 'team_confirm', 'team_group_request', 'team_lease', 'team_direct'};

  bool get isTeam => teamReasons.contains(reason);

  /// Reads the notification data; null when it is not an agentd push.
  static PushOpen? fromData(Map<String, Object?> data) {
    final host = data['host_ref'];
    if (data['v'] != '1' || host is! String || host.isEmpty) return null;
    final reason = data['reason'];
    final r = reason is String ? reason : '';
    final session = data['session'];
    String? opt(String k) => data[k] is String && (data[k] as String).isNotEmpty ? data[k] as String : null;
    final id = data['message_id'];
    final messageId = id is String ? int.tryParse(id) : (id is int ? id : null);
    if (teamReasons.contains(r)) {
      final team = opt('team');
      if (team == null) return null;
      return PushOpen(
        hostId: host,
        session: session is String ? session : '',
        reason: r,
        messageId: messageId,
        team: team,
        ask: opt('ask'),
        group: opt('group'),
        user: opt('user'),
        lease: opt('lease'),
        resource: opt('resource'),
        cause: opt('cause'),
      );
    }
    if (r == 'approval') {
      final id = opt('approval_id');
      if (id == null) return null;
      return PushOpen(hostId: host, session: session is String ? session : '', reason: r, approvalId: id);
    }
    if (session is! String) return null;
    return PushOpen(hostId: host, session: session, reason: r, messageId: messageId);
  }

  /// Prefix of the key a native notification of a team push reports when
  /// tapped (`agentd-push:?host_ref=...&reason=...`): such a push has no
  /// session to open.
  static const openKeyScheme = 'agentd-push';

  /// Reads a tapped native notification's key made of the push data
  /// ([openKeyScheme]); null for a session key.
  static PushOpen? fromOpenKey(String key) {
    if (!key.startsWith('$openKeyScheme:')) return null;
    final Uri u;
    try {
      u = Uri.parse(key);
    } on FormatException {
      return null;
    }
    return fromData({...u.queryParameters, 'v': '1'});
  }

  /// The session's key in the app ([AgentSession.key]).
  String get sessionKey => '$hostId/${SessionSource.agentd.name}/$session';

  @override
  bool operator ==(Object other) =>
      other is PushOpen && other.hostId == hostId && other.session == session && other.reason == reason && other.messageId == messageId && other.team == team && other.ask == ask && other.group == group && other.user == user && other.lease == lease && other.resource == resource && other.cause == cause && other.approvalId == approvalId;

  @override
  int get hashCode => Object.hash(hostId, session, reason, messageId, team, ask, group, user, lease, resource, cause, approvalId);
}

/// Extension of an image from its signature: `png`, `jpg`, `gif` or `webp`;
/// null for anything else (HEIC, not an image).
String? imageExtensionOf(List<int> b) {
  bool at(int o, List<int> sig) => b.length >= o + sig.length && [for (var i = 0; i < sig.length; i++) b[o + i] == sig[i]].every((x) => x);
  if (at(0, const [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])) return 'png';
  if (at(0, const [0xFF, 0xD8, 0xFF])) return 'jpg';
  if (at(0, 'GIF87a'.codeUnits) || at(0, 'GIF89a'.codeUnits)) return 'gif';
  if (at(0, 'RIFF'.codeUnits) && at(8, 'WEBP'.codeUnits)) return 'webp';
  return null;
}

/// HEIC / HEIF (an ISO BMFF `ftyp` box with a HEIF brand), the iPhone's
/// default photo format.
bool isHeicImage(List<int> b) {
  if (b.length < 12 || String.fromCharCodes(b.sublist(4, 8)) != 'ftyp') return false;
  return const {'heic', 'heix', 'heim', 'heis', 'hevc', 'hevx', 'mif1', 'msf1'}.contains(String.fromCharCodes(b.sublist(8, 12)));
}

/// Why [b] cannot be sent to an agent (Spanish), or null when it can.
String? unsupportedImageReason(List<int> b) {
  if (imageExtensionOf(b) != null) return null;
  if (isHeicImage(b)) return 'las fotos HEIC no se pueden enviar; usa PNG, JPEG, GIF o WebP (en iPhone: Ajustes > Cámara > Formatos > Más compatible)';
  return 'formato de imagen no admitido; usa PNG, JPEG, GIF o WebP';
}

/// Push registrations of this device on the hosts' daemons (ops
/// `push_register` / `push_unregister`).
abstract class PushRepository {
  /// Registers [token] on [hostId] under [deviceName]; the daemon's push
  /// data carries [hostId] back as `host_ref`. False when the host cannot
  /// take it (offline, no agentd, a daemon without the op, not allowed):
  /// never throws.
  Future<bool> register(String hostId, {required String token, required String deviceName});

  /// Removes [token] from [hostId]; best effort, never throws.
  Future<void> unregister(String hostId, {required String token});
}

// ---------------------------------------------------------------------------
// App lock: a 6-digit PIN (stored hashed) and, optionally, the platform's
// biometrics. The app asks for it at start, when the screen turns off and
// after a minute in the background (docs/plan.md "App lock").
// ---------------------------------------------------------------------------

/// Digits of the app lock PIN.
const int kAppLockPinLength = 6;

/// How long the next PIN try waits after [failures] wrong ones in a row:
/// four free tries, then 30 s, 1 min, 5 min, 15 min and 1 h from the ninth.
Duration pinRetryDelay(int failures) => switch (failures) {
  < 5 => Duration.zero,
  5 => const Duration(seconds: 30),
  6 => const Duration(minutes: 1),
  7 => const Duration(minutes: 5),
  8 => const Duration(minutes: 15),
  _ => const Duration(hours: 1),
};

/// True for exactly [kAppLockPinLength] ASCII digits.
bool validAppLockPin(String pin) => pin.length == kAppLockPinLength && RegExp(r'^[0-9]+$').hasMatch(pin);

/// What the platform offers for biometric unlock.
enum BiometricKind { none, fingerprint, face, other }

/// The app lock as stored on this device.
class AppLockStatus {
  const AppLockStatus({this.enabled = false, this.biometrics = false, this.failures = 0, this.retryAt});

  /// A PIN is set: the app locks.
  final bool enabled;

  /// Biometrics may unlock too (the PIN always works).
  final bool biometrics;

  /// Wrong PINs in a row (reset by a right one).
  final int failures;

  /// No PIN is checked before this time (too many wrong ones).
  final DateTime? retryAt;
}

/// The answer to a PIN.
class PinCheck {
  const PinCheck({required this.ok, this.failures = 0, this.retryAt});
  final bool ok;

  /// Wrong PINs in a row after this one.
  final int failures;

  /// Set when the next try has to wait (also when this one was refused
  /// without being checked).
  final DateTime? retryAt;
}

/// Where the app lock lives (secure storage on devices). Never logs a PIN.
abstract class AppLockRepository {
  Future<AppLockStatus> status();

  /// Sets (or replaces) the PIN and turns the lock on.
  Future<void> setPin(String pin, {required bool biometrics});

  /// Checks [pin]; wrong ones count and, from the fifth, make the next try
  /// wait. During a wait the PIN is not checked.
  Future<PinCheck> checkPin(String pin);

  Future<void> setBiometrics(bool on);

  /// Turns the lock off and forgets the PIN.
  Future<void> disable();

  /// The biometrics this device can use now (none when not enrolled).
  Future<BiometricKind> biometricKind();

  /// Shows the platform's biometric prompt; true when it succeeded. Never
  /// throws (an error or a cancel is false).
  Future<bool> authenticate(String reason);
}

enum ProvisionStep { download, verify, install, service, hcListener, mcp, cli }

class ProvisionEvent {
  const ProvisionEvent(this.step, this.message, {this.done = false, this.error, this.skipped = false});
  final ProvisionStep step;
  final String message;
  final bool done;
  final String? error;

  /// The step did not run because a step it needs failed.
  final bool skipped;
}

/// One step of an install plan.
class PlannedStep {
  const PlannedStep({required this.step, required this.title, required this.command, required this.group, this.needs = const {}, this.timeout = const Duration(minutes: 5)});

  final ProvisionStep step;
  final String title;

  /// The exact script run through the remote login shell.
  final String command;

  /// Steps of one group stop at the first failure (download → verify →
  /// install of agentd).
  final String group;

  /// Groups that must not have failed for this step to run.
  final Set<String> needs;
  final Duration timeout;
}

abstract class ProvisionService {
  Future<HostCapabilities> detect(RemoteShell shell);

  /// Shell commands that [install] would run, shown to the user first.
  List<String> plan(HostCapabilities caps, {bool agentd = true, bool hcListener = true, bool mcp = true, Set<String> clis = const {}});

  /// The same plan with a title per step.
  List<PlannedStep> planSteps(HostCapabilities caps, {bool agentd = true, bool hcListener = true, bool mcp = true, Set<String> clis = const {}});

  Stream<ProvisionEvent> install(RemoteShell shell, HostCapabilities caps, {bool agentd = true, bool hcListener = true, bool mcp = true, Set<String> clis = const {}});
}

/// Ajustes > Ahorro de batería: how often the app asks the hosts for news.
enum BatterySaver { low, medium, high }

/// Refresh pacing of one [BatterySaver] level.
class PowerTuning {
  const PowerTuning({required this.viewInterval, required this.chatInterval, required this.boardDelay, required this.mailPoll, required this.suspendAfter});

  /// Shortest time between two view requests of an open session.
  final Duration viewInterval;

  /// Shortest time between two op chat requests of an open session (each
  /// answer carries up to [kChatLimit] entries: far heavier than a view).
  final Duration chatInterval;

  /// Delay of a board refresh after an event (not restarted by later ones).
  final Duration boardDelay;

  /// Mailbox poll while a screen shows it.
  final Duration mailPoll;

  /// Time in the background before the hosts that push are disconnected.
  final Duration suspendAfter;

  static const low = PowerTuning(viewInterval: Duration(milliseconds: 600), chatInterval: Duration(seconds: 2), boardDelay: Duration(seconds: 1), mailPoll: Duration(seconds: 15), suspendAfter: Duration(minutes: 1));
  static const medium = PowerTuning(viewInterval: Duration(milliseconds: 1500), chatInterval: Duration(seconds: 4), boardDelay: Duration(seconds: 3), mailPoll: Duration(seconds: 30), suspendAfter: Duration(seconds: 15));
  static const high = PowerTuning(viewInterval: Duration(seconds: 3), chatInterval: Duration(seconds: 8), boardDelay: Duration(seconds: 6), mailPoll: Duration(seconds: 60), suspendAfter: Duration(seconds: 3));

  static PowerTuning of(BatterySaver level) => switch (level) {
    BatterySaver.low => low,
    BatterySaver.medium => medium,
    BatterySaver.high => high,
  };
}

/// The current [PowerTuning], shared by the repositories that poll or
/// throttle; the UI sets [level] from the settings.
class PowerControl {
  PowerControl([this.level = BatterySaver.low]);
  BatterySaver level;
  PowerTuning get tuning => PowerTuning.of(level);
}

// ---------------------------------------------------------------------------
// Team channels (agentd >= team channels, design `team-channels.md` §16.1).
// The app talks only to its own daemon (`team_*` ops); approvals and roster
// updates are signed here with this app's device key (`lib/src/team/`).
// ---------------------------------------------------------------------------

/// State of a daemon's link to a team hub.
enum TeamLinkState { online, offline, connecting, paused, pending, unknown }

/// A member's role in a team roster.
enum TeamRole { admin, member, observer, guest }

/// One team a host's daemon is linked to (`team_status`).
class TeamStatus {
  const TeamStatus({
    required this.team,
    this.user = '',
    this.role = TeamRole.member,
    this.state = TeamLinkState.unknown,
    this.rosterVersion = 0,
    this.members = 0,
    this.since,
    this.lastError,
    this.hostKey = '',
    this.hostLabel = '',
    this.relayUrl = '',
    this.hubRoute = '',
  });
  final String team;

  /// Where the team's hub is reached: the relay ('' on older daemons) and the
  /// hub's route on it. Teams of one host may live on different hubs.
  final String relayUrl;
  final String hubRoute;

  /// `relay.example · abcdef…`, '' when nothing is known.
  String get hubLabel => teamHubLabel(relayUrl, hubRoute);

  /// The daemon's team host key (X25519, base64url) and its default label:
  /// what the genesis roster lists for this host ('' when not reported).
  final String hostKey;
  final String hostLabel;

  /// Linked with no roster yet. After the bootstrap invite this user's app
  /// creates the team by signing the genesis roster; a member who waits for
  /// an admin may look the same (the daemon does not tell them apart).
  bool get needsGenesis => state == TeamLinkState.pending && rosterVersion == 0;

  /// This host's user in the team.
  final String user;
  final TeamRole role;
  final TeamLinkState state;
  final int rosterVersion;
  final int members;
  final DateTime? since;
  final String? lastError;

  bool get isAdmin => role == TeamRole.admin;
}

/// Short label of a hub: the relay's host (and port when it has one) plus the
/// start of the hub's route.
String teamHubLabel(String relayUrl, String hubRoute) {
  final u = Uri.tryParse(relayUrl);
  final host = u == null || u.host.isEmpty ? '' : (u.hasPort ? '${u.host}:${u.port}' : u.host);
  final route = hubRoute.length > 6 ? '${hubRoute.substring(0, 6)}…' : hubRoute;
  return [host, route].where((s) => s.isNotEmpty).join(' · ');
}

/// A checked team invite link. [link] carries a one-time code: never log it,
/// never store it.
class TeamInvite {
  const TeamInvite({required this.link, required this.team, required this.relayUrl, required this.hubRoute, required this.bootstrap});
  final String link;
  final String team;
  final String relayUrl;
  final String hubRoute;

  /// The invite `agentd-hub init` prints: the first admin redeems it and then
  /// creates the team by signing its first roster.
  final bool bootstrap;

  String get hubLabel => teamHubLabel(relayUrl, hubRoute);
}

/// What `team_unlink` did on the host.
class TeamUnlinkResult {
  const TeamUnlinkResult({required this.team, this.sessions = const [], this.droppedMessages = 0, this.cancelledAsks = 0, this.inRoster = false});
  final String team;

  /// Sessions that left the team's channels.
  final List<String> sessions;
  final int droppedMessages;
  final int cancelledAsks;

  /// The signed roster still lists this host: an admin has to remove it.
  final bool inRoster;
}

/// A device key listed in the roster.
class TeamDevice {
  const TeamDevice({required this.kid, this.name = '', this.hw = false, this.level = 'software', this.admin = false, this.isThisDevice = false});
  final String kid;
  final String name;

  /// Hardware-backed key (TEE, StrongBox, Secure Enclave).
  final bool hw;

  /// strongbox | tee | se | software (informative).
  final String level;

  /// May sign roster updates.
  final bool admin;

  /// The key of this app.
  final bool isThisDevice;
}

class TeamMember {
  const TeamMember({required this.user, this.display = '', this.role = TeamRole.member, this.areas = const [], this.devices = const [], this.hosts = const [], this.expires});
  final String user;
  final String display;
  final TeamRole role;

  /// Area globs this member validates (cross asks to `area:x`).
  final List<String> areas;
  final List<TeamDevice> devices;

  /// Host labels of the member's daemons.
  final List<String> hosts;
  final DateTime? expires;

  String get label => display.isEmpty ? user : display;
}

class TeamChannel {
  const TeamChannel({required this.name, this.members = const [], this.post = const [], this.frozen = false});
  final String name;
  final List<String> members;
  final List<String> post;
  final bool frozen;
}

class TeamResource {
  const TeamResource({required this.id, this.kind = '', this.mode = 'exclusive', this.maxLease = '', this.stewards = const []});
  final String id;
  final String kind;

  /// exclusive | shared:N | rw
  final String mode;
  final String maxLease;
  final List<String> stewards;
}

/// The accepted roster of a team, as this app read and checked it.
class TeamRoster {
  const TeamRoster({required this.team, required this.version, this.name = '', this.members = const [], this.channels = const [], this.resources = const [], this.askOutbound = 'direct', this.approvalsRequireHw = false});
  final String team;
  final int version;
  final String name;
  final List<TeamMember> members;
  final List<TeamChannel> channels;
  final List<TeamResource> resources;

  /// direct | owner_first
  final String askOutbound;
  final bool approvalsRequireHw;

  TeamMember? member(String user) => members.where((m) => m.user == user).firstOrNull;
}

/// A daemon that redeemed an invite and waits for an admin (`team_pending`).
class PendingTeamMember {
  const PendingTeamMember({required this.user, this.display = '', this.hostKey = '', this.hostLabel = '', this.requestedAt, this.requestedRole});
  final String user;

  /// The role the invite was made for (the admin may still change it).
  final TeamRole? requestedRole;
  final String display;
  final String hostKey;
  final String hostLabel;
  final DateTime? requestedAt;
}

/// A device key registered by a member and waiting for an admin.
class PendingTeamDevice {
  const PendingTeamDevice({required this.user, required this.kid, this.pub = '', this.name = '', this.hw = false, this.level = 'software', this.requestedAt});
  final String user;
  final String kid;

  /// SPKI DER, base64url.
  final String pub;
  final String name;
  final bool hw;
  final String level;
  final DateTime? requestedAt;
}

class TeamPending {
  const TeamPending({this.members = const [], this.devices = const []});
  final List<PendingTeamMember> members;
  final List<PendingTeamDevice> devices;
  bool get isEmpty => members.isEmpty && devices.isEmpty;
}

/// A pending member to add in a roster update, with the role the admin gives.
class TeamAdmission {
  const TeamAdmission(this.member, {this.role = TeamRole.member, this.areas = const []});
  final PendingTeamMember member;
  final TeamRole role;
  final List<String> areas;
}

enum TeamAskRole { reviewer, owner, agent }

/// [verifyFailed]: the owner's daemon refused the hub's data (signatures,
/// hashes) and told the agent nothing.
enum TeamAskState { pendingOwnerPre, pendingReviewer, pendingOwner, confirmed, rejected, expired, cancelled, verifyFailed, unknown }

enum ReviewDecision { approve, reject, changes }

/// The reviewer's signed answer as the daemon holds it.
class TeamAskReview {
  const TeamAskReview({required this.reviewer, required this.decision, this.text = '', required this.textHash, required this.at, required this.expires, required this.kid, required this.sig});
  final String reviewer;
  final ReviewDecision decision;
  final String text;

  /// Raw statement fields (hex hash, team times) to rebuild the signed bytes.
  final String textHash;
  final String at;
  final String expires;
  final String kid;
  final String sig;
}

/// The owner's signed decision.
class TeamAskConfirm {
  const TeamAskConfirm({required this.owner, required this.confirmed, this.text = ''});
  final String owner;
  final bool confirmed;
  final String text;
}

/// A cross ask (`team_asks`): an agent asks a person of another user to
/// validate; that person answers (review) and the agent's owner confirms.
class TeamAsk {
  const TeamAsk({
    required this.team,
    required this.ask,
    required this.fromUser,
    required this.fromSession,
    required this.to,
    required this.question,
    required this.created,
    required this.qhash,
    this.reviewers = const [],
    this.options = const [],
    this.task = '',
    this.expires = '',
    this.state = TeamAskState.unknown,
    this.review,
    this.confirm,
  });
  final String team;
  final String ask;
  final String fromUser;
  final String fromSession;

  /// `@user` or `area:x`.
  final String to;
  final List<String> reviewers;
  final String question;
  final List<String> options;
  final String task;

  /// Raw team times (`2006-01-02T15:04:05Z`), kept as received: they are
  /// part of the signed bytes.
  final String created;
  final String expires;
  final TeamAskState state;
  final String qhash;
  final TeamAskReview? review;
  final TeamAskConfirm? confirm;

  DateTime? get createdAt => DateTime.tryParse(created);
  DateTime? get expiresAt => DateTime.tryParse(expires);
  String get from => '$fromUser/$fromSession';
}

/// A session's membership of a team (`team_join` / `SessionInfo.team`).
class TeamJoin {
  const TeamJoin({required this.session, required this.team, this.group = '', this.channels = const [], this.caps = const [], this.delivery = 'mentions', this.outbound = 'auto'});
  final String session;
  final String team;

  /// The one group the session joins ('' = none: team-wide channels only).
  final String group;
  final List<String> channels;

  /// read | post | direct | ask | resources | board
  final List<String> caps;

  /// mentions | digest | all
  final String delivery;

  /// auto | review
  final String outbound;
}

/// A project directory the host remembers for a team (op `team_projects`):
/// agents started there are asked to join (or, with [remember], join).
class TeamProject {
  const TeamProject({
    required this.dir,
    required this.team,
    this.group = '',
    this.channels = const [],
    this.caps = const [],
    this.remember = false,
    this.lastSession = '',
    this.updatedAt,
  });
  final String dir;
  final String team;
  final String group;
  final List<String> channels;
  final List<String> caps;

  /// New agents there join without asking.
  final bool remember;
  final String lastSession;
  final DateTime? updatedAt;
}

/// An agent joined to the team (op `team_agents`), of any user the caller
/// may see.
class TeamAgent {
  const TeamAgent({
    required this.user,
    required this.session,
    this.display = '',
    this.address = '',
    this.channels = const [],
    this.caps = const [],
    this.group = '',
    this.status = AgentStatus.unknown,
    this.attention = false,
    this.self = false,
  });
  final String user;
  final String session;
  final String display;

  /// `team:<team>/<user>/<session>`.
  final String address;
  final List<String> channels;
  final List<String> caps;
  final String group;
  final AgentStatus status;
  final bool attention;

  /// The entry is the caller session itself.
  final bool self;
}

/// An outgoing team message held for the owner's review.
class TeamOutboxItem {
  const TeamOutboxItem({required this.id, required this.session, required this.to, this.subject = '', this.body = '', this.createdAt});
  final int id;
  final String session;
  final String to;
  final String subject;
  final String body;
  final DateTime? createdAt;
}

class TeamBoardSession {
  const TeamBoardSession({required this.name, this.group = '', this.status = AgentStatus.unknown, this.attention = false, this.turn = 0, this.tasks = const []});
  final String name;

  /// The session's group ('' = none).
  final String group;
  final AgentStatus status;
  final bool attention;
  final int turn;
  final List<AgentTask> tasks;

  int count(TaskStatus s) => tasks.where((t) => t.status == s).length;
}

class TeamBoardMember {
  const TeamBoardMember({required this.user, this.display = '', this.sessions = const []});
  final String user;
  final String display;
  final List<TeamBoardSession> sessions;
  String get label => display.isEmpty ? user : display;
}

class TeamBoardAsk {
  const TeamBoardAsk({required this.ask, required this.from, required this.to, this.state = TeamAskState.unknown, this.age = Duration.zero});
  final String ask;
  final String from;
  final String to;
  final TeamAskState state;
  final Duration age;
}

class TeamLeaseHolder {
  const TeamLeaseHolder({required this.user, required this.session});
  final String user;
  final String session;
  @override
  String toString() => '$user/$session';
}

/// A granted lease on a shared resource.
/// The holder's answer to a request to give a lease up.
enum TeamLeaseAnswer { none, release, eta, refuse }

class TeamLease {
  const TeamLease({
    required this.resource,
    this.lease = '',
    this.holder,
    this.mode = '',
    this.token = 0,
    this.purpose = '',
    this.expires,
    this.queue = const [],
    this.requestedBy,
    this.answer = TeamLeaseAnswer.none,
    this.eta,
    this.escalation = '',
    this.requestedAt,
    this.escalatedAt,
  });
  final String resource;
  final String lease;
  final TeamLeaseHolder? holder;
  final String mode;

  /// Fencing token.
  final int token;
  final String purpose;
  final DateTime? expires;

  /// Who waits for the resource, in order.
  final List<TeamLeaseHolder> queue;

  /// The first waiter the holder was asked to make room for, null when
  /// nobody asked.
  final TeamLeaseHolder? requestedBy;
  final TeamLeaseAnswer answer;

  /// When the holder said it would release (answer eta).
  final DateTime? eta;

  /// Why the request reached the owner and stewards: deadlock | refused |
  /// unanswered | eta_passed ('' = not escalated).
  final String escalation;

  /// When the holder was asked to make room, and when the request was last
  /// escalated (hub listing, agentd >= the lease escalation release).
  final DateTime? requestedAt;
  final DateTime? escalatedAt;

  TeamLease withQueue(List<TeamLeaseHolder> q) => TeamLease(
    resource: resource,
    lease: lease,
    holder: holder,
    mode: mode,
    token: token,
    purpose: purpose,
    expires: expires,
    queue: q,
    requestedBy: requestedBy,
    answer: answer,
    eta: eta,
    escalation: escalation,
    requestedAt: requestedAt,
    escalatedAt: escalatedAt,
  );

  TeamLease withEscalation(String reason) => TeamLease(
    resource: resource,
    lease: lease,
    holder: holder,
    mode: mode,
    token: token,
    purpose: purpose,
    expires: expires,
    queue: queue,
    requestedBy: requestedBy,
    answer: answer,
    eta: eta,
    escalation: reason,
    requestedAt: requestedAt,
    escalatedAt: escalatedAt,
  );
}

/// Which sessions a team board shows: the viewer's groups (default) or the
/// whole team (admins).
enum TeamBoardScope { groups, team }

class TeamBoard {
  const TeamBoard({
    required this.team,
    this.scope = TeamBoardScope.groups,
    this.group = '',
    this.groups = const [],
    this.members = const [],
    this.asks = const [],
    this.leases = const [],
    this.digest = '',
  });
  final String team;
  final TeamBoardScope scope;

  /// The group filter ('' = none) and the viewer's groups.
  final String group;
  final List<String> groups;
  final List<TeamBoardMember> members;
  final List<TeamBoardAsk> asks;
  final List<TeamLease> leases;
  final String digest;
}

/// How people get into a group: by themselves, on an owner's approval, or
/// only through the admin-signed roster.
enum TeamGroupJoinMode { open, approval, closed }

/// An open request to join an `approval` group.
class TeamGroupRequest {
  const TeamGroupRequest({required this.user, required this.request, this.at = '', this.lseq = 0});
  final String user;

  /// Hex SHA-256 of the requester's signed `group_join` (what an approval signs).
  final String request;

  /// Raw team time (`2006-01-02T15:04:05Z`).
  final String at;
  final int lseq;
}

/// One effective group of a team (roster baseline plus the signed ledger).
class TeamGroup {
  const TeamGroup({
    required this.name,
    this.display = '',
    this.join = TeamGroupJoinMode.open,
    this.fromRoster = false,
    this.pinned = const [],
    this.owners = const [],
    this.members = const [],
    this.pending = const [],
    this.channels = const [],
  });
  final String name;
  final String display;
  final TeamGroupJoinMode join;

  /// Declared by the admin-signed roster (its listed people are pinned)
  /// rather than created by a member.
  final bool fromRoster;

  /// People the roster lists for this group (owners and members): they
  /// cannot leave it from the app.
  final List<String> pinned;
  final List<String> owners;

  /// Members include the owners.
  final List<String> members;
  final List<TeamGroupRequest> pending;

  /// The group's own channel (named like the group) and its roster channels.
  final List<String> channels;

  String get label => display.isEmpty ? name : display;
}

/// The groups of a team as this host's daemon folded them (`team_groups`).
class TeamGroups {
  const TeamGroups({
    required this.team,
    required this.user,
    this.rosterVersion = 0,
    this.canCreate = false,
    this.adminsOnlyCreate = false,
    this.groups = const [],
    this.mine = const [],
    this.requested = const [],
  });
  final String team;

  /// This host's team user.
  final String user;
  final int rosterVersion;
  final bool canCreate;

  /// Roster policy: only admins create groups.
  final bool adminsOnlyCreate;
  final List<TeamGroup> groups;

  /// Groups [user] is a member of, and groups it asked to join.
  final List<String> mine;
  final List<String> requested;

  TeamGroup? group(String name) => groups.where((g) => g.name == name).firstOrNull;

  /// Whether [user] decides join requests of [g]: its owners and team admins.
  bool canApprove(TeamGroup g, {required bool isAdmin}) => isAdmin || g.owners.contains(user);
}

/// What a signed group statement did.
enum TeamGroupResult { created, member, pending, left, withdrawn, dissolved, approved, denied, unknown }

/// This app's device key (one per install, shared by every host and team).
class DeviceKeyStatus {
  const DeviceKeyStatus({required this.kid, this.hw = false, this.level = 'software'});
  final String kid;
  final bool hw;
  final String level;
}

enum TeamFailure {
  /// This device may not do that (scope, not admin, a session caller).
  forbidden,

  /// No such team, ask, item or lease.
  notFound,

  /// Refused as invalid by the daemon or the hub (stale ask, bad args).
  invalid,

  /// Already done, or the state moved on (a name taken, already a member,
  /// a newer statement of this user): read again and retry.
  conflict,

  /// Too many requests for now (group statements: 30 per user and hour).
  busy,

  /// A signature or a hash did not check out: nothing was signed or sent.
  verification,

  /// The device key is missing or the keystore refused.
  deviceKey,

  /// Offline host, no agentd, or a daemon without team channels.
  unavailable,
}

class TeamException implements Exception {
  const TeamException(this.failure, [this.message = '']);
  final TeamFailure failure;
  final String message;

  @override
  String toString() => 'TeamException(${failure.name}): $message';
}

/// A team change the daemon announced (bus events `team.*`): screens read
/// their data again.
class TeamEvent {
  const TeamEvent({required this.hostId, required this.kind, this.team = '', this.ask, this.lease = '', this.resource = '', this.state = '', this.reason = ''});

  /// status | roster | pending | ask | outbox | board | lease | group
  final String kind;
  final String hostId;
  final String team;
  final String? ask;

  /// Lease events: the lease, its resource, the state afterwards (queued,
  /// held, requested, released, expired, forced, cancelled) and the reason
  /// (deadlock, refused, unanswered, eta_passed, or why it ended).
  final String lease;
  final String resource;
  final String state;
  final String reason;

  /// The host left [team] (`team.status` of a `team_unlink`).
  bool get isUnlinked => kind == 'status' && state == 'unlinked';

  /// A lease request that reached the holder's owner and the stewards.
  bool get isLeaseEscalation => kind == 'lease' && state == 'requested' && teamLeaseEscalations.contains(reason);
}

/// Reasons a lease request is escalated to the holder's owner and stewards.
const teamLeaseEscalations = {'deadlock', 'refused', 'unanswered', 'eta_passed'};

/// Team channels over a host's daemon. Every method throws [TeamException].
abstract class TeamRepository {
  /// The teams [hostId]'s daemon is linked to (empty when none).
  Future<List<TeamStatus>> status(String hostId);

  /// Checks a pasted or scanned invite on this device only (nothing is
  /// sent). Throws [TeamFailure.invalid] without the link in the message.
  TeamInvite parseInvite(String text);

  /// Redeems [invite] on [hostId]'s daemon and answers the team user it asked
  /// for. An empty [user] is the host's own user name. An admin has to approve
  /// it, or with a bootstrap invite [createGenesis] follows.
  /// [TeamFailure.conflict]: already linked to a team with that name;
  /// [TeamFailure.forbidden]: the hub refused the invite.
  Future<String> joinLink(String hostId, TeamInvite invite, {String user = '', String display = ''});

  /// Whether [hostId]'s daemon can leave a team ([unlink]).
  Future<bool> canUnlink(String hostId);

  /// Takes the host out of [team]. [TeamFailure.conflict] (with the daemon's
  /// message): it is the only host of an admin; [force] unlinks anyway.
  Future<TeamUnlinkResult> unlink(String hostId, String team, {bool force = false});

  /// `team.*` events of [hostId] while listened to.
  Stream<TeamEvent> events(String hostId);

  /// This app's device key, created on first use.
  Future<DeviceKeyStatus> deviceKey();

  /// The team's roster, checked (body hash and signature).
  Future<TeamRoster> roster(String hostId, String team);

  /// Registers this app's device key with the team (pending until an admin
  /// signs a roster with it, or active when already listed).
  Future<bool> registerDevice(String hostId, String team, {required String name});

  /// Creates the team: signs roster version 1 with this user as admin, this
  /// host's daemon and this app's device key (admin). Only for the daemon
  /// that redeemed the bootstrap invite ([TeamStatus.needsGenesis]).
  Future<int> createGenesis(String hostId, String team, {String name = '', String display = '', required String deviceName});

  /// Members and devices waiting for an admin.
  Future<TeamPending> pending(String hostId, String team);

  /// Admin: signs and proposes the next roster version adding [members] and
  /// [devices]; the devices whose kid is in [adminDevices] may sign rosters
  /// (only for admin members). Returns the new version.
  Future<int> admit(String hostId, String team, {List<TeamAdmission> members = const [], List<PendingTeamDevice> devices = const [], Set<String> adminDevices = const {}});

  /// Admin: signs and proposes the next roster version where [user]'s device
  /// [kid] may ([admin] true, admin members only) or may no longer sign
  /// rosters. Refused when the team would have no admin device left.
  /// Returns the new version.
  Future<int> setDeviceAdmin(String hostId, String team, {required String user, required String kid, required bool admin});

  Future<List<TeamAsk>> asks(String hostId, String team, TeamAskRole role, {List<TeamAskState>? states});

  /// Reviewer: signs and sends the answer to [ask] as shown to the user
  /// (refused when the shown question no longer matches its hash).
  Future<void> answer(String hostId, TeamAsk ask, ReviewDecision decision, String text);

  /// Owner: confirms or rejects the review of [ask], with an optional
  /// instruction for the agent. Checks the reviewer's signature first.
  Future<void> confirm(String hostId, TeamAsk ask, {required bool approve, String instruction = ''});

  /// Owner: cancels [ask] and opens a new one to [to]; returns its id.
  Future<String> forward(String hostId, TeamAsk ask, String to);

  /// Joins [session] to a team (replaces its channels and caps).
  Future<TeamJoin> join(String hostId, TeamJoin join);

  /// Leaves [channels] of a team, or the whole team when null.
  Future<void> leave(String hostId, {required String session, required String team, List<String>? channels});

  /// The team board: by default the viewer's groups (and ungrouped sessions
  /// on channels the viewer reads); [TeamBoardScope.team] = every session
  /// (admins); [group] = one group's sessions.
  Future<TeamBoard> board(String hostId, String team, {TeamBoardScope scope = TeamBoardScope.groups, String group = ''});

  /// The team's groups as this host's daemon folded them.
  Future<TeamGroups> groups(String hostId, String team);

  /// Signs and sends a `group_create`: this user becomes its owner.
  Future<TeamGroupResult> createGroup(String hostId, String team, String name, {String display = '', TeamGroupJoinMode join = TeamGroupJoinMode.open});

  /// Signs a `group_join`: member at once ([TeamGroupResult.member]) or a
  /// request for the group's approvers ([TeamGroupResult.pending]).
  Future<TeamGroupResult> joinGroup(String hostId, String team, String group);

  /// Signs a `group_leave`: leaves the group or withdraws the open request.
  Future<TeamGroupResult> leaveGroup(String hostId, String team, String group);

  /// Owner or admin: signs a `group_approve` deciding [request].
  Future<TeamGroupResult> decideGroupRequest(String hostId, String team, String group, TeamGroupRequest request, {required bool approve});

  Future<List<TeamOutboxItem>> outbox(String hostId, {String? team});

  /// Sends ([approve]) or drops an outgoing message held for review.
  Future<void> reviewOutbox(String hostId, int id, {required bool approve});

  Future<List<TeamLease>> leases(String hostId, String team);

  /// Steward or admin: signs a force_release of [lease].
  Future<void> forceRelease(String hostId, String team, TeamLease lease);

  /// The owner answers a request to give up [lease], held by one of this
  /// host's sessions, on its behalf: release, eta (with [etaMinutes],
  /// 1..1440) or refuse. The holder session is told what its owner answered.
  Future<void> respondLease(String hostId, String team, TeamLease lease, TeamLeaseAnswer answer, {int? etaMinutes});

  /// Drops the host's link to the hub (outgoing messages keep queuing), or
  /// brings it back with [paused] false. Returns the new status.
  Future<TeamStatus> setPaused(String hostId, String team, {required bool paused});

  /// The project directories [hostId] remembers for [team] (null: every
  /// team). Null when its daemon has no project memory (older than
  /// `team_projects`, or this device may not read it).
  Future<List<TeamProject>?> projects(String hostId, {String? team});

  /// Turns the automatic join of agents started in [dir] on or off.
  Future<void> setProjectRemember(String hostId, String dir, {required bool remember});

  /// Forgets [dir]: new agents there are not asked any more.
  Future<void> forgetProject(String hostId, String dir);

  /// The agents joined to [team] that this user may see. Null when the
  /// daemon has no directory (older than `team_agents`).
  Future<List<TeamAgent>?> agents(String hostId, String team);
}
