// Small presentation helpers shared by the screens.

import '../core/contracts.dart';

/// "hace 3 min", "hace 2 h", "hace 2 días".
String relativeTime(DateTime? t, {DateTime? now}) {
  if (t == null) return '';
  final d = (now ?? DateTime.now()).difference(t);
  if (d.inSeconds < 45) return 'ahora';
  if (d.inMinutes < 60) return 'hace ${d.inMinutes < 1 ? 1 : d.inMinutes} min';
  if (d.inHours < 24) return 'hace ${d.inHours} h';
  final days = d.inDays;
  return days == 1 ? 'hace 1 día' : 'hace $days días';
}

/// A day as `24/11/2026` (local time).
String shortDate(DateTime t) {
  final l = t.toLocal();
  return '${l.day}/${l.month}/${l.year}';
}

/// "2 min", "40 s": how long a session has been in its state.
String shortDuration(DateTime? t, {DateTime? now}) {
  if (t == null) return '';
  final d = (now ?? DateTime.now()).difference(t);
  if (d.inSeconds < 60) return '${d.inSeconds < 0 ? 0 : d.inSeconds} s';
  if (d.inMinutes < 60) return '${d.inMinutes} min';
  return '${d.inHours} h';
}

/// Title of a session: agentd names as they are, mux sessions with their source.
String sessionTitle(AgentSession s) => switch (s.source) {
  SessionSource.agentd => s.name,
  SessionSource.shell => 'ssh · ${s.name}',
  _ => '${s.source.name} · ${s.name}',
};

String sourceLabel(SessionSource s) => s == SessionSource.agentd ? 'agentd' : 'SSH';

/// Letter shown in the avatar (codex is "X" in the design).
String avatarLetter(AgentSession s) {
  final h = (s.harness ?? s.name).toLowerCase();
  if (h.startsWith('codex')) return 'X';
  return h.isEmpty ? '?' : h[0].toUpperCase();
}

final _allowRe = RegExp(r'^\s*(\d+[.)]\s*)?(yes|s[ií]|allow|permitir|approve|aprobar)\b', caseSensitive: false);
final _denyRe = RegExp(r'^\s*(\d+[.)]\s*)?(no|deny|denegar|reject|rechazar)\b', caseSensitive: false);

/// A permission (classified by the data layer) that can be answered with
/// Permitir / Denegar: it has an allowing and a denying option.
bool isPermission(PendingInteraction p) => p.kind == PendingKind.permission && allowOption(p) != null && denyOption(p) != null;

/// The option that allows: the first labelled so, else the first option of
/// a permission menu (agents list "Yes" first).
SessionOption? allowOption(PendingInteraction p) {
  for (final o in p.options) {
    if (_allowRe.hasMatch(o.label)) return o;
  }
  return p.kind == PendingKind.permission && p.options.length >= 2 ? p.options.first : null;
}

/// The option that denies: the last labelled so, else the last option of a
/// permission menu.
SessionOption? denyOption(PendingInteraction p) {
  for (final o in p.options.reversed) {
    if (_denyRe.hasMatch(o.label)) return o;
  }
  return p.kind == PendingKind.permission && p.options.length >= 2 ? p.options.last : null;
}

/// Section label of a pending interaction.
String pendingLabel(PendingInteraction p) => switch (p.kind) {
  PendingKind.permission => 'Permiso',
  PendingKind.plan => 'Plan',
  _ => 'Pregunta',
};

/// What a permission is about: the command / file, else the question.
String pendingSubject(PendingInteraction p) => p.detail ?? p.question;

/// Inbox groups of the Agents screen.
enum SessionGroup { needsAnswer, working, done }

SessionGroup groupOf(AgentSession s) {
  if (s.pending != null || s.status == AgentStatus.waiting) return SessionGroup.needsAnswer;
  if (s.status == AgentStatus.working || s.status == AgentStatus.starting) return SessionGroup.working;
  return SessionGroup.done;
}

String plural(int n, String one, String many) => n == 1 ? '$n $one' : '$n $many';

// ---------------------------------------------------------------------------
// Projects (Agents grouped by directory)
// ---------------------------------------------------------------------------

/// Label of the group of sessions with no project.
const noProjectLabel = 'Sin proyecto';

/// A project group of the Agents screen: one host + one directory.
class ProjectGroup {
  ProjectGroup({required this.hostId, required this.path, required this.label, required this.sessions});

  final String hostId;

  /// Directory (or project name) the group is keyed by; '' = no project.
  final String path;
  final String label;
  final List<AgentSession> sessions;

  String get key => '$hostId|$path';
  bool get hasProject => path.isNotEmpty;
  int get needsAnswer => sessions.where((s) => groupOf(s) == SessionGroup.needsAnswer).length;
  DateTime? get latest => sessions.map((s) => s.updatedAt).whereType<DateTime>().fold<DateTime?>(null, (a, b) => a == null || b.isAfter(a) ? b : a);
}

/// Directory a session belongs to: its cwd (trailing slashes removed), else
/// its project name, else '' (no project).
String projectPathOf(AgentSession s) {
  var p = (s.cwd ?? '').trim();
  while (p.length > 1 && p.endsWith('/')) {
    p = p.substring(0, p.length - 1);
  }
  if (p.isNotEmpty) return p;
  return (s.project ?? '').trim();
}

/// `/home/u/src/api` -> `~/src/api` (the home directory guessed from the
/// path itself: `/home/<u>`, `/Users/<u>`, `/root`).
String shortPath(String path) {
  final m = RegExp(r'^(/home/[^/]+|/Users/[^/]+|/root)(?=/|$)').firstMatch(path);
  return m == null ? path : '~${path.substring(m.end)}';
}

/// Alphabetical, case-insensitive order of sessions (title, then key). It
/// never depends on status or activity, so live updates do not reorder a list.
int compareSessions(AgentSession a, AgentSession b) {
  final ta = sessionTitle(a), tb = sessionTitle(b);
  final c = ta.toLowerCase().compareTo(tb.toLowerCase());
  if (c != 0) return c;
  final d = ta.compareTo(tb);
  return d != 0 ? d : a.key.compareTo(b.key);
}

/// Sessions grouped by host + project. The order never follows live data
/// (status, attention, last update), so the list does not jump on refresh:
/// groups alphabetically by label (then host), sessions by title.
List<ProjectGroup> groupByProject(Iterable<AgentSession> sessions) {
  final byKey = <String, ProjectGroup>{};
  for (final s in sessions) {
    final path = projectPathOf(s);
    final g = byKey.putIfAbsent(
      '${s.hostId}|$path',
      () => ProjectGroup(hostId: s.hostId, path: path, label: path.isEmpty ? noProjectLabel : shortPath(path), sessions: []),
    );
    g.sessions.add(s);
  }
  for (final g in byKey.values) {
    g.sessions.sort(compareSessions);
  }
  final list = byKey.values.toList()
    ..sort((a, b) {
      final l = a.label.toLowerCase().compareTo(b.label.toLowerCase());
      if (l != 0) return l;
      final m = a.label.compareTo(b.label);
      return m != 0 ? m : a.hostId.compareTo(b.hostId);
    });
  return list;
}

// ---------------------------------------------------------------------------
// Accounts (profiles)
// ---------------------------------------------------------------------------

/// Label of the group of sessions whose account is unknown.
const noAccountLabel = 'Sin perfil';

/// A profile group of the Agents screen: one host + one account id.
class AccountGroup {
  AccountGroup({required this.hostId, required this.account, required this.sessions});

  final String hostId;

  /// Null = [noAccountLabel].
  final AgentAccount? account;
  final List<AgentSession> sessions;

  String get label => account?.name ?? noAccountLabel;
  int get needsAnswer => sessions.where((s) => groupOf(s) == SessionGroup.needsAnswer).length;
}

/// Sessions grouped by host + account id, in an order live data never
/// changes: by label (then host), the sessions without account last.
List<AccountGroup> groupByAccount(Iterable<AgentSession> sessions) {
  final byKey = <String, AccountGroup>{};
  for (final s in sessions.toList()..sort(compareSessions)) {
    byKey.putIfAbsent('${s.hostId}|${s.account?.id ?? ''}', () => AccountGroup(hostId: s.hostId, account: s.account, sessions: [])).sessions.add(s);
  }
  return byKey.values.toList()..sort((a, b) {
    if ((a.account == null) != (b.account == null)) return a.account == null ? 1 : -1;
    final l = a.label.toLowerCase().compareTo(b.label.toLowerCase());
    return l != 0 ? l : a.hostId.compareTo(b.hostId);
  });
}

/// One account per id (the first with a label, else the first), by name.
List<AgentAccount> accountsOf(Iterable<AgentSession> sessions) {
  final byId = <String, AgentAccount>{};
  for (final a in sessions.map((s) => s.account).whereType<AgentAccount>()) {
    final old = byId[a.id];
    if (old == null || (old.label == null && a.label != null)) byId[a.id] = a;
  }
  return byId.values.toList()..sort((a, b) {
    final c = a.name.toLowerCase().compareTo(b.name.toLowerCase());
    return c != 0 ? c : a.id.compareTo(b.id);
  });
}

// ---------------------------------------------------------------------------
// Review (swipe through the agents with news)
// ---------------------------------------------------------------------------

/// An agentd session with something to look at: new screen text not seen
/// yet (the daemon's attention flag, the dot of the list) or a question or
/// permission waiting for an answer. Finished sessions are left out.
bool hasNews(AgentSession s) => s.source == SessionSource.agentd && s.status != AgentStatus.exited && (s.attention || groupOf(s) == SessionGroup.needsAnswer);

/// The sessions [hasNews] picks, in review order: those waiting for an
/// answer first (they block an agent), then the most recently updated.
List<AgentSession> reviewQueue(Iterable<AgentSession> sessions) {
  final list = sessions.where(hasNews).toList();
  int rank(AgentSession s) => groupOf(s) == SessionGroup.needsAnswer ? 0 : 1;
  list.sort((a, b) {
    final r = rank(a) - rank(b);
    if (r != 0) return r;
    final ta = a.updatedAt, tb = b.updatedAt;
    if (ta != null && tb != null && ta != tb) return tb.compareTo(ta);
    if (ta != tb) return ta == null ? 1 : -1;
    return compareSessions(a, b);
  });
  return list;
}
