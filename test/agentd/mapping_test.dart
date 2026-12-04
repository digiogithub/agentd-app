import 'package:agentd_app/src/agentd/client.dart';
import 'package:agentd_app/src/agentd/mapping.dart';
import 'package:agentd_app/src/agentd/models.dart';
import 'package:agentd_app/src/core/contracts.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_daemon.dart';

void main() {
  test('status mapping', () {
    expect(mapStatus('working'), AgentStatus.working);
    expect(mapStatus('waiting'), AgentStatus.waiting);
    expect(mapStatus('idle'), AgentStatus.idle);
    expect(mapStatus('starting'), AgentStatus.starting);
    expect(mapStatus('exited'), AgentStatus.exited);
    expect(mapStatus(null, state: 'starting'), AgentStatus.starting);
    expect(mapStatus(null, state: 'exited'), AgentStatus.exited);
    expect(mapStatus(null, state: 'running'), AgentStatus.unknown);
  });

  test('SessionInfo → AgentSession', () {
    final s = toAgentSession(AgentdSessionInfo.fromJson(sessionInfoJson(status: 'waiting', attention: true)), hostId: 'h1');
    expect(s.key, 'h1/agentd/claude@webapp');
    expect((s.harness, s.project), ('claude', 'webapp'));
    expect(s.status, AgentStatus.waiting);
    expect(s.attention, isTrue);
    expect(s.preview, 'Done.');
    expect(s.turn, 3);
    expect(s.cwd, '/home/u/src/webapp');
    expect(s.updatedAt, DateTime.utc(2026, 11, 15, 10, 5, 0, 500));
  });

  test('labels win over the name; fallbacks to profile and cwd', () {
    final l = toAgentSession(
      AgentdSessionInfo.fromJson(sessionInfoJson(name: 'x@y', labels: {'agentd.harness': 'codex', 'herdr.space': 'api'})),
      hostId: 'h',
    );
    expect((l.harness, l.project), ('codex', 'api'));
    final plain = toAgentSession(AgentdSessionInfo.fromJson(sessionInfoJson(name: 'worker')), hostId: 'h');
    expect((plain.harness, plain.project), ('claude', 'webapp'));
  });

  test('View → SessionView with pending interaction and chat items', () {
    final base = toAgentSession(AgentdSessionInfo.fromJson(sessionInfoJson()), hostId: 'h');
    final v = toSessionView(AgentdView.fromJson(viewJson()), base);
    expect(v.revision, 9);
    expect(v.epoch, 'ep1');
    expect(v.ghost, 'Try "fix tests"');
    expect(v.inputText, '');
    expect(v.session.status, AgentStatus.waiting);
    expect(v.session.attention, isTrue);
    final p = v.session.pending!;
    expect(p.question, 'Do you want to proceed?');
    expect(p.revision, 9);
    expect(p.epoch, 'ep1');
    expect(p.options.map((o) => (o.id, o.label, o.index, o.selected)), [('o1', 'Yes', 1, true), ('o2', 'No', 2, false)]);
    expect(p.options.map((o) => o.kind), [OptionKind.numbered, OptionKind.numbered]);
    expect(p.kind, PendingKind.permission);

    final items = v.items;
    expect(items.map((i) => i.role), [ChatRole.user, ChatRole.agent, ChatRole.tool, ChatRole.system]);
    expect(items[0].text, 'fix the lint errors');
    expect(items[1].text, 'I will run the linter first.');
    expect(items[2].title, 'Bash');
    expect(items[2].text, 'npm run lint\n3 errors found\nsrc/a.ts:1');
    expect(items[2].meta, '3 errors found');
    expect(items[1].meta, isNull);
  });

  test('idle view without dialog has no pending', () {
    final base = toAgentSession(AgentdSessionInfo.fromJson(sessionInfoJson()), hostId: 'h');
    final j = viewJson(status: 'idle')
      ..remove('dialog')
      ..['options'] = [];
    expect(toSessionView(AgentdView.fromJson(j), base).session.pending, isNull);
  });

  test('codex transcript and box borders', () {
    final items = chatItemsFromLines(const [
      AgentdViewLine('╭──────────╮', 'transcript'),
      AgentdViewLine('› add a test', 'transcript'),
      AgentdViewLine('• Ran go test ./...', 'transcript'),
      AgentdViewLine('  └ ok', 'transcript'),
      AgentdViewLine('• All tests pass.', 'transcript'),
      AgentdViewLine('  Second line.', 'transcript'),
    ]);
    expect(items.map((i) => (i.role, i.title)), [(ChatRole.user, null), (ChatRole.tool, 'Ran'), (ChatRole.agent, null)]);
    expect(items[2].text, 'All tests pass.\nSecond line.');
  });

  group('pending classification', () {
    AgentdViewOption opt(String id, String label, {String kind = 'numbered', bool? checked}) =>
        AgentdViewOption(id: id, label: label, index: int.parse(id.substring(1)), kind: kind, checked: checked);

    test('Claude Code Bash permission: header question, command as detail', () {
      final c = classifyPending(
        question: 'Bash command',
        dialogLines: const ['│ Bash command                      │', '│                                   │', '│   go test ./internal/... -race    │', '│   Run the tests                   │', '│ Do you want to proceed?           │', '│ ❯ 1. Yes                          │'],
        options: [opt('o1', 'Yes'), opt('o2', "Yes, and don't ask again for go test commands"), opt('o3', 'No, and tell Claude what to do differently (esc)')],
      );
      expect(c.kind, PendingKind.permission);
      expect(c.detail, 'go test ./internal/... -race');
      expect(c.question, 'Do you want to proceed?');
    });

    test('Codex command approval', () {
      final c = classifyPending(
        question: 'Would you like to run the following command?\n\$ git status --short',
        options: [opt('o1', 'Yes, proceed (y)'), opt('o2', "Yes, and don't ask again for this command (a)"), opt('o3', 'No, and tell Codex what to do differently (esc)')],
      );
      expect(c.kind, PendingKind.permission);
      expect(c.detail, 'git status --short');
      expect(c.question, 'Would you like to run the following command?');
    });

    test('edit permission without a command line', () {
      final c = classifyPending(question: 'Do you want to make this edit to main.go?', options: [opt('o1', 'Yes'), opt('o2', 'No')]);
      expect(c.kind, PendingKind.permission);
      expect(c.detail, isNull);
    });

    test('plan approval', () {
      final c = classifyPending(
        question: 'Would you like to proceed?',
        dialogLines: const ['Ready to code?', "Here is Claude's plan:"],
        options: [opt('o1', 'Yes, and auto-accept edits'), opt('o2', 'Yes, and manually approve edits'), opt('o3', 'No, keep planning')],
      );
      expect(c.kind, PendingKind.plan);
    });

    test('a question with options', () {
      final c = classifyPending(question: '¿Qué base de datos uso?', options: [opt('o1', 'Postgres'), opt('o2', 'SQLite')]);
      expect(c.kind, PendingKind.question);
      expect(c.detail, isNull);
      expect(c.question, '¿Qué base de datos uso?');
    });

    test('nothing on screen is unknown; a reported OSC 7501 kind wins', () {
      expect(classifyPending(question: '').kind, PendingKind.unknown);
      expect(classifyPending(question: 'Do you want to proceed?', options: [opt('o1', 'Yes')], reportedKind: 'question').kind, PendingKind.question);
      expect(classifyPending(question: 'Pick one', reportedKind: 'permission').kind, PendingKind.permission);
    });

    test('checkbox options keep their state', () {
      final j = viewJson()
        ..['options'] = [
          {'id': 'c1', 'label': 'lint', 'index': 1, 'kind': 'checkbox', 'checked': true},
          {'id': 'c2', 'label': 'tests', 'index': 2, 'kind': 'checkbox', 'checked': false},
          {'id': 'c3', 'label': 'Submit', 'index': 3, 'kind': 'pointer'},
        ];
      final p = pendingOf(AgentdView.fromJson(j))!;
      expect(p.options.map((o) => (o.kind, o.checked)), [(OptionKind.checkbox, true), (OptionKind.checkbox, false), (OptionKind.pointer, null)]);
    });
  });

  test('codex tool output lines give the meta', () {
    final items = chatItemsFromLines(const [
      AgentdViewLine('• Ran go test ./...', 'transcript'),
      AgentdViewLine('  └ ok  github.com/x/y  0.4s', 'transcript'),
    ]);
    expect(items.single.title, 'Ran');
    expect(items.single.meta, 'ok  github.com/x/y  0.4s');
  });

  test('agent text uses the chat markup; tools stay plain', () {
    final items = chatItemsFromLines(const [
      AgentdViewLine('● No por ahora. Chunking', 'transcript', md: '● **No por ahora.** Chunking'),
      AgentdViewLine('', 'transcript'),
      AgentdViewLine('  Antes de RAG', 'transcript', md: '  ### Antes de RAG'),
      AgentdViewLine('  - usa grant_call_id', 'transcript', md: '  - usa `grant_call_id`'),
      AgentdViewLine('● Bash(ls *.go)', 'transcript'),
    ]);
    expect(items.first.role, ChatRole.agent);
    expect(items.first.text, '**No por ahora.** Chunking\n\n### Antes de RAG\n- usa `grant_call_id`');
    expect(items.last.role, ChatRole.tool);
    expect(AgentdViewLine.fromJson({'text': 'a', 'role': 'transcript', 'md': '**a**'}).markup, '**a**');
    expect(const AgentdViewLine('a*b', 'transcript').markup, 'a*b');
  });

  // The cases of agentd's TestItemsGroupMultiLineToolCalls.
  test('multi-line, bare and MCP tool calls are grouped in tool items', () {
    final items = chatItemsFromLines(const [
      AgentdViewLine('● Miro el estado.', 'transcript'),
      AgentdViewLine('', 'transcript'),
      AgentdViewLine("● Bash(agentd task set <<'EOF'", 'transcript', md: r"● **Bash**(agentd task set \<\<'EOF'"),
      AgentdViewLine('  [', 'transcript', md: r'  \['),
      AgentdViewLine('', 'transcript'),
      AgentdViewLine('   {"id":"a"}', 'transcript'),
      AgentdViewLine('  EOF)', 'transcript'),
      AgentdViewLine('  ⎿  revision 2', 'transcript'),
      AgentdViewLine('     second line', 'transcript'),
      AgentdViewLine('', 'transcript'),
      AgentdViewLine('● Read', 'transcript', md: '● **Read**'),
      AgentdViewLine('', 'transcript'),
      AgentdViewLine('● agentd - agentd_inbox (MCP)(all: true)', 'transcript', md: r'● **agentd - agentd\_inbox (MCP)**(all: true)'),
      AgentdViewLine('● Listo', 'transcript'),
      AgentdViewLine('✻ Brewed for 8s · done 15:16', 'transcript'),
    ]);
    expect(items.map((i) => i.role), [ChatRole.agent, ChatRole.tool, ChatRole.tool, ChatRole.tool, ChatRole.agent, ChatRole.system]);
    final bash = items[1];
    expect(bash.title, 'Bash');
    // The whole call, then its output; nothing leaks into the prose.
    expect(bash.text, "agentd task set <<'EOF'\n[\n {\"id\":\"a\"}\nEOF)\nrevision 2\nsecond line");
    expect(bash.meta, 'revision 2');
    expect((items[2].title, items[2].text), ('Read', ''));
    expect((items[3].title, items[3].text), ('agentd - agentd_inbox (MCP)', 'all: true'));
    expect(items[4].text, 'Listo');
    expect(items[5].text, '✻ Brewed for 8s · done 15:16');
  });

  test('without markup, an unclosed call still opens a tool item', () {
    final items = chatItemsFromLines(const [
      AgentdViewLine("● Bash(cat <<'EOF'", 'transcript'),
      AgentdViewLine('  hola', 'transcript'),
      AgentdViewLine('  EOF)', 'transcript'),
      AgentdViewLine('  ⎿  hola', 'transcript'),
      AgentdViewLine('● Read(a.go)', 'transcript'),
    ]);
    expect(items.map((i) => (i.role, i.title)), [(ChatRole.tool, 'Bash'), (ChatRole.tool, 'Read')]);
    expect(items[0].text, "cat <<'EOF'\nhola\nEOF)\nhola");
    expect(items[1].text, 'a.go');
  });

  // The cases of agentd's TestItemsFenceCodeAndJoinPrompt.
  test('code lines become one fenced block; a prompt of several lines is one item', () {
    final items = chatItemsFromLines(const [
      AgentdViewLine('❯ primera línea', 'transcript'),
      AgentdViewLine('  segunda línea', 'transcript'),
      AgentdViewLine('● Instálalo así:', 'transcript'),
      AgentdViewLine('', 'transcript'),
      AgentdViewLine('  func main() {', 'transcript', code: true),
      AgentdViewLine('', 'transcript'),
      AgentdViewLine('      run("a_b")', 'transcript', code: true),
      AgentdViewLine('  }', 'transcript'),
      AgentdViewLine('', 'transcript'),
      AgentdViewLine('  Y reinicia `agentd`.', 'transcript', md: r'  Y reinicia \`agentd\`.'),
      AgentdViewLine('● sudo dpkg -i a.deb', 'transcript', code: true),
    ]);
    expect(items.map((i) => i.role), [ChatRole.user, ChatRole.agent, ChatRole.agent]);
    expect(items[0].text, 'primera línea\nsegunda línea');
    expect(items[1].text, 'Instálalo así:\n\n````\nfunc main() {\n\n    run("a_b")\n}\n````\n\nY reinicia \\`agentd\\`.');
    expect(items[2].text, '````\nsudo dpkg -i a.deb\n````');
  });

  test('a daemon without code lines gives no code blocks', () {
    expect(AgentdViewLine.fromJson({'text': 'x := 1', 'role': 'transcript'}).code, isFalse);
    expect(AgentdViewLine.fromJson({'text': 'x := 1', 'role': 'transcript', 'code': true}).code, isTrue);
    final items = chatItemsFromLines(const [AgentdViewLine('● Así:', 'transcript'), AgentdViewLine('', 'transcript'), AgentdViewLine('  x := 1', 'transcript')]);
    expect(items.single.text, 'Así:\n\nx := 1');
  });

  test('mail and queues', () {
    final m = toMailMessage(AgentdMessage.fromJson(messageJson(state: 'unclaimed', queue: 'review')));
    expect((m.id, m.from, m.to, m.state, m.queue), (5, 'codex@api', 'queue:review', MailState.unclaimed, 'review'));
    expect(m.createdAt, DateTime.utc(2026, 11, 15, 9));
    final q = toWorkQueue(const AgentdQueueCount('review', 2));
    expect((q.name, q.unclaimed), ('review', 2));
  });

  test('team mail: kind, origin, channel and outbox state', () {
    final inbound = toMailMessage(AgentdMessage.fromJson({...messageJson(), 'origin': 'team:acme/ana/claude@web', 'channel': 'backend'}));
    expect((inbound.kind, inbound.origin, inbound.channel, inbound.isTeamInbound), (MailKind.plain, 'team:acme/ana/claude@web', 'backend', true));
    final out = toMailMessage(AgentdMessage.fromJson({...messageJson(), 'recipient': 'team:acme/#ops', 'team_state': 'failed'}));
    expect((out.teamState, out.isTeamOutbound, out.isTeamInbound), (MailTeamState.failed, true, false));
    expect(toMailMessage(AgentdMessage.fromJson({...messageJson(), 'kind': 'team_notice'})).kind, MailKind.teamNotice);
    expect(toMailMessage(AgentdMessage.fromJson({...messageJson(), 'kind': 'team_answer'})).kind, MailKind.teamAnswer);
    expect(toMailMessage(AgentdMessage.fromJson({...messageJson(), 'kind': 'question'})).kind, MailKind.question);
    expect(toMailMessage(AgentdMessage.fromJson({...messageJson(), 'channel': '#ops'})).channel, 'ops');
    expect(toMailMessage(AgentdMessage.fromJson(messageJson())).teamState, MailTeamState.none);
  });

  test('team address labels', () {
    expect(teamAddressLabel('team:acme/ana/claude@web'), 'ana/claude@web · acme');
    expect(teamAddressLabel('team:acme/@ana'), '@ana · acme');
    expect(teamAddressLabel('team:acme/#ops', withTeam: false), '#ops');
    expect(teamAddressLabel('claude@web'), 'claude@web');
    expect(teamAddressLabel('team:acme'), 'team:acme');
  });

  test('Go zero time is null', () {
    expect(parseGoTime('0001-01-01T00:00:00Z'), isNull);
    expect(parseGoTime(null), isNull);
  });

  group('tool output grouping (agentd internal/chat FromLines)', () {
    List<AgentdViewLine> tl(List<String> texts) => [for (final t in texts) AgentdViewLine(t, 'transcript')];

    test('output that lost its indentation stays in the tool once prose is marked', () {
      final items = chatItemsFromLines(tl(['● Lanzo los tests.', '● Bash(go test ./...)', '  ⎿  ok   pkg/a  0.2s', 'FAIL pkg/b', '--- FAIL: TestX (0.01s)', '', '● Falla TestX.']));
      expect(items.map((i) => i.role), [ChatRole.agent, ChatRole.tool, ChatRole.agent]);
      expect(items[1].text, 'go test ./...\nok   pkg/a  0.2s\nFAIL pkg/b\n--- FAIL: TestX (0.01s)');
      expect(items[1].running, isFalse);
    });

    test('marked prose later in the screen counts too (pre-pass)', () {
      final items = chatItemsFromLines(tl(['● Bash(go test ./...)', '  ⎿  ok', 'FAIL pkg/b', '● Falla.']));
      expect(items.map((i) => i.role), [ChatRole.tool, ChatRole.agent]);
      expect(items[0].text, endsWith('ok\nFAIL pkg/b'));
    });

    test('while working, unmarked output is output and the newest call is running', () {
      final items = chatItemsFromLines(tl(['● Bash(make build)', '  ⎿  compiling', 'linking']), working: true);
      expect(items.map((i) => i.role), [ChatRole.tool]);
      expect(items[0].running, isTrue);
      expect(items[0].text, 'make build\ncompiling\nlinking');
      expect(chatItemsFromLines(tl(['● Bash(make build)', '  ⎿  compiling']))[0].running, isFalse);
      // Only the last item: a call followed by prose is not running.
      final done = chatItemsFromLines(tl(['● Bash(ls)', '  ⎿  a', '● Hecho.']), working: true);
      expect(done.map((i) => i.running), [false, false]);
    });

    test('a harness that does not mark its prose keeps the old rule when idle', () {
      final items = chatItemsFromLines(tl(['● Bash(go vet ./...)', 'All checks passed.']));
      expect(items.map((i) => i.role), [ChatRole.tool, ChatRole.agent]);
    });

    test('a blank line inside the output is kept once', () {
      final items = chatItemsFromLines(tl(['● Bash(cat x)', '  ⎿  one', '', '', '     two']));
      expect(items[0].text, 'cat x\none\n\ntwo');
    });

    test('codex output under └ is output, not the call going on', () {
      final items = chatItemsFromLines(tl(['• Ran go test ./...', '  └ ok  pkg 0.1s', '    FAIL pkg/b', '• Hay un fallo.']));
      expect(items.map((i) => i.role), [ChatRole.tool, ChatRole.agent]);
      expect(items[0].text, 'go test ./...\nok  pkg 0.1s\nFAIL pkg/b');
    });

    test('an empty prompt line is dropped', () {
      final items = chatItemsFromLines(tl(['● Hecho.', '❯', '›  ', '>']));
      expect(items.map((i) => i.role), [ChatRole.agent]);
      expect(items[0].text, 'Hecho.');
    });
  });

  group('op chat entries', () {
    test('client sends name and limit, parses the answer', () async {
      final d = FakeDaemon();
      final c = AgentdClient(d.dial, timeout: const Duration(seconds: 2));
      d.answer('chat', {'name': 'a', 'source': 'screen', 'status': 'idle', 'epoch': 'e', 'revision': 3, 'more': true, 'items': [{'kind': 'agent', 'text': 'hola', 'live': true}]});
      final r = await c.chat('a', limit: 50);
      expect(d.lastArgs('chat'), {'name': 'a', 'limit': 50});
      expect((r.source, r.revision, r.more, r.items.single.live), ('screen', 3, true, true));
      await c.chat('a');
      expect(d.lastArgs('chat'), {'name': 'a'});
    });

    test('maps kinds; agent fences become chat fences; tools keep call then output', () {
      final items = chatItemsFromChat(const [
        AgentdChatItem(id: 'u', kind: 'user', text: ' hola '),
        AgentdChatItem(id: 'a', kind: 'agent', text: 'Mira:\n```go\nfunc x() {}\n```\nfin'),
        AgentdChatItem(kind: 'reasoning', text: '  '),
        AgentdChatItem(id: 't', kind: 'tool', title: 'Bash(go test ./...)', tool: 'Bash', meta: '4,1 s', text: 'ok\n', ok: true),
        AgentdChatItem(kind: 'tool', title: 'Bash(cat <<EOF', call: 'Bash(cat <<EOF\nhola\nEOF)', text: 'hola'),
        AgentdChatItem(kind: 'tool', title: 'Read', text: ''),
        AgentdChatItem(kind: 'tool', title: 'apply_patch(*** Begin Patch', tool: 'apply_patch', call: '*** Begin Patch\n*** End Patch'),
        AgentdChatItem(kind: 'tool', title: 'Ran make', text: 'ok'),
        AgentdChatItem(kind: 'system', text: 'Interrumpido'),
        AgentdChatItem(kind: 'rare', text: 'algo'),
      ]);
      expect(items.map((i) => i.role), [ChatRole.user, ChatRole.agent, ChatRole.tool, ChatRole.tool, ChatRole.tool, ChatRole.tool, ChatRole.tool, ChatRole.system, ChatRole.agent]);
      expect(items[0].text, 'hola');
      expect(items[1].text, 'Mira:\n$kChatCodeFence\nfunc x() {}\n$kChatCodeFence\nfin');
      expect((items[2].title, items[2].text, items[2].meta, items[2].ok, items[2].id), ('Bash', 'go test ./...\nok', '4,1 s', true, 't'));
      expect((items[3].title, items[3].text, items[3].meta), ('Bash', 'cat <<EOF\nhola\nEOF\nhola', 'hola'));
      expect((items[4].title, items[4].text), ('Read', ''));
      expect(items[1].id, 'a');
      expect((items[5].title, items[5].text), ('apply_patch', '*** Begin Patch\n*** End Patch'));
      expect((items[6].title, items[6].text), ('Ran make', 'ok'));
      expect(items[7].id, isNull);
    });
  });

  group('incremental op chat (agentd 0.14.1)', () {
    test('agentdAtLeast', () {
      expect(agentdAtLeast('0.14.1', 0, 14, 1), isTrue);
      expect(agentdAtLeast('v0.15.0-3-gabc', 0, 14, 1), isTrue);
      expect(agentdAtLeast('1.0.0', 0, 14, 1), isTrue);
      expect(agentdAtLeast('0.14.0', 0, 14, 1), isFalse);
      expect(agentdAtLeast('0.9.9', 0, 14, 1), isFalse);
      expect(agentdAtLeast('', 0, 14, 1), isFalse);
      expect(agentdAtLeast('dev', 0, 14, 1), isFalse);
    });

    test('chatAfter: last settled entry with an id before the first running or live one', () {
      expect(chatAfter(const []), isNull);
      expect(chatAfter(const [AgentdChatItem(kind: 'user', id: 'a'), AgentdChatItem(kind: 'agent', id: 'b')]), 'b');
      expect(
        chatAfter(const [
          AgentdChatItem(kind: 'user', id: 'a'),
          AgentdChatItem(kind: 'agent'),
          AgentdChatItem(kind: 'tool', id: 't', running: true),
          AgentdChatItem(kind: 'agent', id: 'c'),
        ]),
        'a',
      );
      expect(chatAfter(const [AgentdChatItem(kind: 'agent', live: true, id: 'x')]), isNull);
    });

    test('mergeChat keeps up to after and replaces the rest; a full answer replaces all', () {
      const old = [AgentdChatItem(kind: 'user', id: 'a'), AgentdChatItem(kind: 'agent', id: 'b'), AgentdChatItem(kind: 'tool', id: 't', running: true)];
      const partial = AgentdChat(name: 'n', source: 'transcript', partial: true, items: [AgentdChatItem(kind: 'tool', id: 't', ok: true), AgentdChatItem(kind: 'agent', id: 'c')]);
      expect(mergeChat(old, partial, 'b').map((i) => i.id), ['a', 'b', 't', 'c']);
      expect(mergeChat(old, partial, 'gone').map((i) => i.id), ['t', 'c']);
      const full = AgentdChat(name: 'n', source: 'transcript', items: [AgentdChatItem(kind: 'agent', id: 'z')]);
      expect(mergeChat(old, full, 'b').map((i) => i.id), ['z']);
    });

    test('client sends the 0.14.1 args only when given and parses digest, partial, truncated', () async {
      final d = FakeDaemon();
      final c = AgentdClient(d.dial, timeout: const Duration(seconds: 2));
      d.answer('chat', {'name': 'a', 'source': 'transcript', 'digest': 'd2', 'partial': true, 'items': [{'kind': 'tool', 'id': 't', 'truncated': true}]});
      final r = await c.chat('a', limit: 120, sinceDigest: 'd1', after: 'b', outputMax: 2048);
      expect(d.lastArgs('chat'), {'name': 'a', 'limit': 120, 'since_digest': 'd1', 'after': 'b', 'output_max': 2048});
      expect((r.digest, r.partial, r.notModified, r.items.single.truncated), ('d2', true, false, true));
      expect(chatItemsFromChat(r.items).single.truncated, isTrue);
      await c.chat('a', id: 't');
      expect(d.lastArgs('chat'), {'name': 'a', 'id': 't'});
      d.answer('chat', {'name': 'a', 'source': 'transcript', 'digest': 'd2', 'not_modified': true, 'items': []});
      expect((await c.chat('a', sinceDigest: 'd2')).notModified, isTrue);
    });
  });
}
