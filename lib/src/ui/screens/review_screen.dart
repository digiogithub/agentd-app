// Review of the agents with news: one full-height card per agent, its chat
// scrolls vertically and a horizontal swipe moves to the next agent. Opening
// a card subscribes to the session's view, which acknowledges its attention
// flag on the daemon (the dot of the list), so a swiped card is read.

import 'dart:async';

import 'package:flutter/services.dart' show HapticFeedback;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/contracts.dart';
import '../format.dart';
import '../providers.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/questions_badge.dart';
import 'chat_tab.dart';
import 'mailbox_screen.dart';
import 'session_screen.dart';

class ReviewScreen extends ConsumerStatefulWidget {
  const ReviewScreen({super.key, required this.queue});

  /// The agents to review, in order ([reviewQueue] of the list).
  final List<AgentSession> queue;

  @override
  ConsumerState<ReviewScreen> createState() => _ReviewScreenState();
}

class _ReviewScreenState extends ConsumerState<ReviewScreen> {
  final _pages = PageController();

  /// Session keys in review order. It only grows: an agent with news while
  /// the review is open is appended, so the cards already shown keep their
  /// place.
  late final List<String> _keys = [for (final s in widget.queue) s.key];

  /// Last known session per key, for the cards whose session left the list.
  late final Map<String, AgentSession> _known = {for (final s in widget.queue) s.key: s};
  int _index = 0;

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  void _go(int page) {
    unawaited(_pages.animateToPage(page, duration: const Duration(milliseconds: 280), curve: Curves.easeOutCubic));
  }

  void _openFull(AgentSession s) => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => SessionScreen(session: s)));

  @override
  Widget build(BuildContext context) {
    final live = ref.watch(sessionsProvider).value ?? const <AgentSession>[];
    for (final s in live) {
      if (_known.containsKey(s.key)) {
        _known[s.key] = s;
      } else if (hasNews(s)) {
        // New news while reviewing: queue it at the end.
        _keys.add(s.key);
        _known[s.key] = s;
      }
    }
    final n = _keys.length;
    final atEnd = _index >= n;
    final current = atEnd ? null : _known[_keys[_index]];

    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            _Header(
              session: current,
              hostName: current == null ? '' : (ref.watch(hostNamesProvider)[current.hostId] ?? ''),
              index: _index,
              total: n,
              onClose: () => Navigator.of(context).maybePop(),
              onOpen: current == null ? null : () => _openFull(current),
              onNext: atEnd ? null : () => _go(_index + 1),
            ),
            if (current != null) _QuestionsStrip(session: current, onOpen: () => _openFull(current)),
            Expanded(
              child: PageView.builder(
                key: const ValueKey('review-pages'),
                controller: _pages,
                itemCount: n + 1,
                onPageChanged: (i) {
                  HapticFeedback.selectionClick();
                  setState(() => _index = i);
                },
                itemBuilder: (context, i) {
                  if (i >= n) {
                    return _Done(key: const ValueKey('review-done'), count: n, onBack: () => Navigator.of(context).maybePop());
                  }
                  final key = _keys[i];
                  return _ReviewPage(key: ValueKey('review-page:$key'), session: _known[key]!);
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Close, the agent of the current card, its status, open in full and next;
/// below, one segment per card (filled up to the current one).
class _Header extends StatelessWidget {
  const _Header({
    required this.session,
    required this.hostName,
    required this.index,
    required this.total,
    required this.onClose,
    required this.onOpen,
    required this.onNext,
  });
  final AgentSession? session;
  final String hostName;
  final int index;
  final int total;
  final VoidCallback onClose;
  final VoidCallback? onOpen;
  final VoidCallback? onNext;

  @override
  Widget build(BuildContext context) {
    final s = session;
    final sub = s == null
        ? 'Revisión terminada'
        : [
            '${index + 1} de $total',
            if (hostName.isNotEmpty) hostName,
            if (projectPathOf(s).isNotEmpty) shortPath(projectPathOf(s)),
            if (s.updatedAt != null) relativeTime(s.updatedAt),
          ].join(' · ');
    return Container(
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: AppColors.divider)),
      ),
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 10),
      child: Column(
        children: [
          Row(
            children: [
              RoundIconButton(icon: Icons.close, label: 'Cerrar revisión', onPressed: onClose),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Semantics(
                      header: true,
                      child: Text(
                        s == null ? 'Todo revisado' : sessionTitle(s),
                        key: const ValueKey('review-title'),
                        style: AppFonts.inter(size: 16, weight: FontWeight.w600),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(sub, key: const ValueKey('review-subtitle'), style: AppText.caption, overflow: TextOverflow.ellipsis),
                  ],
                ),
              ),
              if (s != null) ...[const SizedBox(width: 8), StatusPill.status(s.status)],
              if (onOpen != null) ...[
                const SizedBox(width: 4),
                RoundIconButton(key: const ValueKey('review-open'), icon: Icons.open_in_full, label: 'Abrir sesión', iconSize: 18, onPressed: onOpen),
              ],
              if (onNext != null) RoundIconButton(key: const ValueKey('review-next'), icon: Icons.chevron_right, label: 'Siguiente agente', onPressed: onNext),
            ],
          ),
          const SizedBox(height: 10),
          _Progress(index: index, total: total),
        ],
      ),
    );
  }
}

/// The agent of the current card has questions for the user (the same count
/// as the badge of its chat): opens its full session, where that badge
/// answers them. Nothing at zero.
class _QuestionsStrip extends ConsumerWidget {
  const _QuestionsStrip({required this.session, required this.onOpen});
  final AgentSession session;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final n = ref.watch(agentQuestionsProvider((host: session.hostId, name: session.name))).count;
    if (n == 0) return const SizedBox.shrink();
    return Semantics(
      container: true,
      button: true,
      label: '${questionsLabel(n)}: abrir sesión para responder',
      onTap: onOpen,
      excludeSemantics: true,
      child: Material(
        color: AppColors.questionBg,
        child: InkWell(
          key: const ValueKey('review-questions'),
          onTap: onOpen,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 44),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(
                children: [
                  Icon(questionsIcon, size: 20, color: AppColors.waiting),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      questionsLabel(n),
                      overflow: TextOverflow.ellipsis,
                      style: AppFonts.inter(size: 13, weight: FontWeight.w600, color: AppColors.waiting),
                    ),
                  ),
                  Icon(Icons.chevron_right, size: 20, color: AppColors.waiting),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Story-style progress: one segment per card.
class _Progress extends StatelessWidget {
  const _Progress({required this.index, required this.total});
  final int index;
  final int total;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: SizedBox(
      height: 3,
      child: Row(
        children: [
          for (var i = 0; i < total; i++) ...[
            if (i > 0) const SizedBox(width: 3),
            Expanded(
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 200),
                decoration: BoxDecoration(color: i <= index ? AppColors.accent : AppColors.raised, borderRadius: BorderRadius.circular(2)),
              ),
            ),
          ],
        ],
      ),
    ),
  );
}

/// One agent: its live chat (transcript, pending question, composer).
/// Mounting it subscribes to the view, which marks the session read.
class _ReviewPage extends ConsumerStatefulWidget {
  const _ReviewPage({super.key, required this.session});
  final AgentSession session;

  @override
  ConsumerState<_ReviewPage> createState() => _ReviewPageState();
}

class _ReviewPageState extends ConsumerState<_ReviewPage> {
  SessionView? _view;
  Object? _error;
  StreamSubscription<SessionView>? _sub;
  final _focus = FocusNode();

  @override
  void initState() {
    super.initState();
    _sub = ref
        .read(sessionsRepositoryProvider)
        .view(widget.session)
        .listen(
          (v) => setState(() {
            _view = v;
            _error = null;
          }),
          onError: (Object e) => setState(() => _error = e),
        );
  }

  @override
  void dispose() {
    _sub?.cancel();
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = _view?.session ?? widget.session;
    final hideTools = ref.watch(settingsProvider.select((x) => x.chatHideTools));
    return ChatTab(
      session: s,
      view: _view,
      error: _error,
      composerFocus: _focus,
      hideTools: hideTools,
      selectable: false,
      onOpenMailbox: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => MailboxScreen(hostId: s.hostId, pushed: true))),
    );
  }
}

/// After the last card.
class _Done extends StatelessWidget {
  const _Done({super.key, required this.count, required this.onBack});
  final int count;
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(32),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.done_all, size: 48, color: AppColors.success),
          const SizedBox(height: 16),
          Text('Al día', style: AppFonts.inter(size: 20, weight: FontWeight.w600)),
          const SizedBox(height: 6),
          Text(
            count == 0 ? 'No hay agentes con novedades' : 'Has revisado ${plural(count, 'agente', 'agentes')}',
            textAlign: TextAlign.center,
            style: AppText.body.copyWith(color: AppColors.muted),
          ),
          const SizedBox(height: 20),
          AppButton(key: const ValueKey('review-back'), label: 'Volver a Agentes', style: AppButtonStyle.accent, onPressed: onBack),
        ],
      ),
    ),
  );
}
