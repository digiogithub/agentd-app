// AgentdTeamRepository over the fake daemon with real signatures (software
// P-256 keys): roster check, admin roster update, reviewer answer, owner
// confirmation, force release, and the refusals that sign nothing.

import 'dart:convert';
import 'dart:typed_data';

import 'package:agentd_app/src/agentd/agentd.dart';
import 'package:agentd_app/src/core/contracts.dart';
import 'package:agentd_app/src/data/data.dart';
import 'package:agentd_app/src/team/team.dart' as tm;
import 'package:flutter_test/flutter_test.dart';

import '../agentd/fake_daemon.dart';
import 'fakes.dart';

String hostKey(int fill) => tm.b64urlEncode(List.filled(32, fill));

Uint8List scalar(int fill) => Uint8List.fromList(List.filled(31, 0) + [fill]);

void main() {
  late FakeDaemon d;
  late AgentdClients clients;
  late tm.SoftwareDeviceKey me; // jose's phone (admin device)
  late tm.SoftwareDeviceKey beto; // beto's phone (reviewer)
  late tm.DeviceKeyInfo meInfo;
  late tm.DeviceKeyInfo betoInfo;
  late AgentdTeamRepository repo;
  late Uint8List bodyBytes;
  late tm.SignedStatement<tm.RosterStatement> head;
  final now = DateTime.utc(2026, 12, 2, 10, 30);

  Map<String, Object?> body({int version = 1, bool meAdmin = true}) => {
    'team': 'acme',
    'version': version,
    'name': 'Acme',
    'members': [
      {
        'user': 'jose',
        'display': 'José',
        'role': meAdmin ? 'admin' : 'member',
        'hosts': [
          {'key': hostKey(1), 'label': 'portatil'},
        ],
        'devices': [
          {'kid': meInfo.kid, 'pub': meInfo.pub, 'name': 'Pixel', 'hw': true, 'level': 'strongbox', 'admin': meAdmin},
        ],
        'areas': ['infra/*'],
      },
      {
        'user': 'beto',
        'display': 'Beto',
        'role': 'member',
        'hosts': [
          {'key': hostKey(2), 'label': 'beto-pc'},
        ],
        'devices': [
          {'kid': betoInfo.kid, 'pub': betoInfo.pub, 'name': 'iPhone', 'hw': true, 'level': 'se', 'admin': false},
        ],
        'areas': ['db'],
      },
    ],
    'channels': [
      {
        'name': 'backend',
        'members': ['*'],
        'post': ['*'],
      },
    ],
    'resources': [
      {'id': 'staging-db', 'kind': 'database', 'mode': 'exclusive', 'max_lease': '2h', 'stewards': ['jose']},
    ],
    'policy': {'ask_outbound': 'direct'},
  };

  Future<void> serveRoster({bool meAdmin = true, tm.DeviceKeyPort? signer}) async {
    bodyBytes = Uint8List.fromList(utf8.encode(jsonEncode(body(meAdmin: meAdmin))));
    final st = tm.RosterStatement(team: 'acme', version: 1, prev: tm.genesisPrev, body: tm.sha256Hex(bodyBytes), issuedAt: '2026-12-02T09:00:00Z');
    head = await tm.signStatement(signer ?? me, st);
    d.answer('team_members', {'version': 1, 'statement': head.toJson(), 'body': tm.b64urlEncode(bodyBytes)});
  }

  void serveStatus({String user = 'jose'}) => d.answer('team_status', {
    'teams': [
      {'team': 'acme', 'user': user, 'role': 'admin', 'state': 'online', 'roster_version': 1},
    ],
  });

  TeamAsk askFor({String from = 'ana/claude@api', List<String> reviewers = const ['jose'], String question = 'May I raise the pool?\nIt saturated.', TeamAskReview? review}) {
    final i = from.indexOf('/');
    final q = tm.askQhash(team: 'acme', ask: 'a17', from: from, to: 'area:infra', question: question, options: const ['yes', 'no'], task: 't3', created: '2026-12-02T10:00:00Z');
    return TeamAsk(
      team: 'acme',
      ask: 'a17',
      fromUser: from.substring(0, i),
      fromSession: from.substring(i + 1),
      to: 'area:infra',
      reviewers: reviewers,
      question: question,
      options: const ['yes', 'no'],
      task: 't3',
      created: '2026-12-02T10:00:00Z',
      expires: '2026-12-03T10:00:00Z',
      state: review == null ? TeamAskState.pendingReviewer : TeamAskState.pendingOwner,
      qhash: q,
      review: review,
    );
  }

  setUp(() async {
    d = FakeDaemon();
    final hosts = StubHosts([onlineHost('h', testCaps())], {'h': DataShell(daemon: d)});
    clients = AgentdClients(hosts);
    me = tm.SoftwareDeviceKey(privateScalar: scalar(7));
    beto = tm.SoftwareDeviceKey(privateScalar: scalar(9));
    meInfo = (await me.current())!;
    betoInfo = (await beto.current())!;
    repo = AgentdTeamRepository(clients: clients, key: me, now: () => now);
    serveStatus();
    await serveRoster();
  });

  test('status: a daemon without team channels means no team', () async {
    d.handlers.remove('team_status');
    expect(await repo.status('h'), isEmpty);
  });

  group('teams of a host', () {
    final key = hostKey(5);
    final link = 'agentd://team?v=1&u=https%3A%2F%2Frelay.example&r=abcdefghijklmnopqrstuvwx27&k=$key&i=0123456789abcdef&c=$key&t=lab&g=${'a' * 64}';

    Matcher failure(TeamFailure f) => throwsA(isA<TeamException>().having((e) => e.failure, 'failure', f));

    test('two teams on two hubs; an older daemon has no relay_url', () async {
      d.answer('team_status', {
        'teams': [
          {'team': 'acme', 'user': 'jose', 'state': 'online', 'roster_version': 1, 'hub_route': 'abcdefghijklmnopqrstuvwx27', 'relay_url': 'https://relay.one:8443/x'},
          {'team': 'lab', 'user': 'jose', 'state': 'online', 'roster_version': 1, 'hub_route': 'zyxwvutsrqponmlkjihgfedc27'},
        ],
      });
      expect([for (final t in await repo.status('h')) t.hubLabel], ['relay.one:8443 · abcdef…', 'zyxwvu…']);
    });

    test('joinLink sends the link and only what was filled in', () async {
      d.answer('team_join_link', {'team': 'lab', 'user': 'jose', 'state': 'pending'});
      final invite = repo.parseInvite('Link: $link\n');
      expect(await repo.joinLink('h', invite), 'jose');
      expect(d.lastArgs('team_join_link'), {'link': link});
      await repo.joinLink('h', invite, user: 'pepe', display: 'Pepe');
      expect(d.lastArgs('team_join_link'), {'link': link, 'user': 'pepe', 'display': 'Pepe'});
    });

    test('joinLink errors are typed and never carry the link', () async {
      final invite = repo.parseInvite(link);
      for (final (code, f) in [
        ('invalid', TeamFailure.invalid),
        ('exists', TeamFailure.conflict),
        ('forbidden', TeamFailure.forbidden),
        ('not_ready', TeamFailure.unavailable),
      ]) {
        d.on('team_join_link', (c) => c.fail('bad $link', code: code));
        await expectLater(
          repo.joinLink('h', invite),
          throwsA(isA<TeamException>().having((e) => e.failure, code, f).having((e) => '$e', 'text', isNot(contains(key)))),
        );
      }
    });

    test('unlink: always names the team; conflict, then force', () async {
      d.on('team_unlink', (c) {
        if (c.args['force'] != true) return c.fail('only admin host', code: 'conflict');
        c.ok({'team': 'acme', 'sessions': ['claude@api'], 'dropped_messages': 2, 'cancelled_asks': 1, 'in_roster': true});
      });
      await expectLater(repo.unlink('h', 'acme'), failure(TeamFailure.conflict));
      expect(d.lastArgs('team_unlink'), {'team': 'acme'});
      final r = await repo.unlink('h', 'acme', force: true);
      expect(d.lastArgs('team_unlink'), {'team': 'acme', 'force': true});
      expect((r.team, r.sessions.single, r.droppedMessages, r.cancelledAsks, r.inRoster), ('acme', 'claude@api', 2, 1, true));
    });

    test('canUnlink follows info.features', () async {
      d.answer('info', {'features': ['chat']});
      expect(await repo.canUnlink('h'), isFalse);
      d.answer('info', {'features': ['chat', 'team_unlink']});
      expect(await repo.canUnlink('h'), isTrue);
    });
  });

  test('roster: checked, mapped, this device marked', () async {
    final r = await repo.roster('h', 'acme');
    expect((r.team, r.version, r.name, r.askOutbound), ('acme', 1, 'Acme', 'direct'));
    final jose = r.member('jose')!;
    expect((jose.role, jose.label, jose.hosts.single, jose.areas.single), (TeamRole.admin, 'José', 'portatil', 'infra/*'));
    expect((jose.devices.single.isThisDevice, jose.devices.single.admin, jose.devices.single.level), (true, true, 'strongbox'));
    expect(r.member('beto')!.devices.single.isThisDevice, isFalse);
    expect((r.channels.single.name, r.resources.single.id), ('backend', 'staging-db'));
    expect(r.resources.single.stewards, ['jose']);
  });

  test('roster: a tampered body or a non-admin signer is refused', () async {
    final other = Uint8List.fromList(utf8.encode(jsonEncode(body()..['name'] = 'Evil')));
    d.answer('team_members', {'version': 1, 'statement': head.toJson(), 'body': tm.b64urlEncode(other)});
    await expectLater(repo.roster('h', 'acme'), throwsA(isA<TeamException>().having((e) => e.failure, 'failure', TeamFailure.verification)));
    await serveRoster(signer: beto);
    await expectLater(repo.roster('h', 'acme'), throwsA(isA<TeamException>().having((e) => e.failure, 'failure', TeamFailure.verification)));
  });

  test('registerDevice sends the public key, never more', () async {
    d.answer('team_device_add', {'kid': meInfo.kid, 'state': 'pending'});
    expect(await repo.registerDevice('h', 'acme', name: 'Pixel'), isFalse);
    expect(d.lastArgs('team_device_add'), {'team': 'acme', 'pub': meInfo.pub, 'name': 'Pixel', 'hw': false, 'level': 'software'});
  });

  test('admit: roster N+1 verifies against N and carries the new member and device', () async {
    final ipad = (await tm.SoftwareDeviceKey(privateScalar: scalar(13)).current())!;
    d.on('team_roster_propose', (c) => c.ok({'version': c.args['statement'] is Map ? (c.args['statement'] as Map)['version'] : 0}));
    final v = await repo.admit(
      'h',
      'acme',
      members: [TeamAdmission(PendingTeamMember(user: 'carla', display: 'Carla', hostKey: hostKey(3), hostLabel: 'carla-mac'), role: TeamRole.observer, areas: const ['docs'])],
      devices: [PendingTeamDevice(user: 'beto', kid: ipad.kid, pub: ipad.pub, name: 'iPad', hw: true, level: 'se')],
    );
    expect(v, 2);
    final args = d.lastArgs('team_roster_propose');
    final next = tm.SignedStatement<tm.RosterStatement>.fromJson((args['statement'] as Map).cast<String, Object?>(), tm.RosterStatement.fromJson);
    final nextBody = tm.b64urlDecode(args['body'] as String);
    final prev = tm.checkRosterBody(head, bodyBytes);
    final verified = tm.verifyRosterUpdate(prev, next, nextBody);
    expect((verified.version, next.statement.prev, next.statement.issuedAt), (2, prev.hash, '2026-12-02T10:30:00Z'));
    final carla = verified.body.members.firstWhere((m) => m.user == 'carla');
    expect((carla.role, carla.display, carla.hosts.single.label), ('observer', 'Carla', 'carla-mac'));
    expect(carla.areas, ['docs']);
    final betoDevices = verified.body.members.firstWhere((m) => m.user == 'beto').devices;
    expect([for (final x in betoDevices) x.kid], [betoInfo.kid, ipad.kid]);
    expect(betoDevices.last.admin, isFalse);
  });

  test('admit: refused when this device is not an admin device', () async {
    await serveRoster(meAdmin: false);
    // The roster itself must still be signed by an admin: sign with a
    // throwaway admin to isolate the check.
    final admin = tm.SoftwareDeviceKey(privateScalar: scalar(11));
    final ai = (await admin.current())!;
    final b = body(meAdmin: false);
    (b['members'] as List).add({
      'user': 'root',
      'role': 'admin',
      'hosts': <Object?>[],
      'devices': [
        {'kid': ai.kid, 'pub': ai.pub, 'name': 'x', 'hw': false, 'admin': true},
      ],
    });
    bodyBytes = Uint8List.fromList(utf8.encode(jsonEncode(b)));
    head = await tm.signStatement(admin, tm.RosterStatement(team: 'acme', version: 1, prev: '-', body: tm.sha256Hex(bodyBytes), issuedAt: '2026-12-02T09:00:00Z'));
    d.answer('team_members', {'version': 1, 'statement': head.toJson(), 'body': tm.b64urlEncode(bodyBytes)});
    await expectLater(
      repo.admit('h', 'acme', members: const [TeamAdmission(PendingTeamMember(user: 'carla'))]),
      throwsA(isA<TeamException>().having((e) => e.failure, 'failure', TeamFailure.forbidden)),
    );
    expect(d.requests.where((r) => r['op'] == 'team_roster_propose'), isEmpty);
  });

  test('admit: a pending device whose kid is not its key is refused', () async {
    final ipad = (await tm.SoftwareDeviceKey(privateScalar: scalar(13)).current())!;
    await expectLater(
      repo.admit('h', 'acme', devices: [PendingTeamDevice(user: 'beto', kid: betoInfo.kid, pub: ipad.pub)]),
      throwsA(isA<TeamException>().having((e) => e.failure, 'failure', TeamFailure.verification)),
    );
    expect(d.requests.where((r) => r['op'] == 'team_roster_propose'), isEmpty);
  });

  tm.RosterBody proposedBody() {
    final args = d.lastArgs('team_roster_propose');
    final next = tm.SignedStatement<tm.RosterStatement>.fromJson((args['statement'] as Map).cast<String, Object?>(), tm.RosterStatement.fromJson);
    return tm.verifyRosterUpdate(tm.checkRosterBody(head, bodyBytes), next, tm.b64urlDecode(args['body'] as String)).body;
  }

  test('admit: a device of an admin member can be admitted as an admin device', () async {
    final desktop = (await tm.SoftwareDeviceKey(privateScalar: scalar(15)).current())!;
    d.on('team_roster_propose', (c) => c.ok({'version': 2}));
    await repo.admit('h', 'acme', devices: [PendingTeamDevice(user: 'jose', kid: desktop.kid, pub: desktop.pub, name: 'Desktop')], adminDevices: {desktop.kid});
    final jose = proposedBody().members.firstWhere((m) => m.user == 'jose');
    expect([for (final x in jose.devices) (x.kid, x.admin)], [(meInfo.kid, true), (desktop.kid, true)]);
  });

  test('admit: a member device cannot be an admin device', () async {
    final ipad = (await tm.SoftwareDeviceKey(privateScalar: scalar(13)).current())!;
    await expectLater(
      repo.admit('h', 'acme', devices: [PendingTeamDevice(user: 'beto', kid: ipad.kid, pub: ipad.pub)], adminDevices: {ipad.kid}),
      throwsA(isA<TeamException>().having((e) => e.failure, 'failure', TeamFailure.invalid)),
    );
    expect(d.requests.where((r) => r['op'] == 'team_roster_propose'), isEmpty);
  });

  test('setDeviceAdmin: promotes and demotes in a verified roster N+1, never the last signer', () async {
    d.on('team_roster_propose', (c) => c.ok({'version': 2}));
    // The only admin device cannot stop signing.
    await expectLater(
      repo.setDeviceAdmin('h', 'acme', user: 'jose', kid: meInfo.kid, admin: false),
      throwsA(isA<TeamException>().having((e) => e.failure, 'failure', TeamFailure.invalid)),
    );
    // A member's device cannot sign rosters; a device not in the roster is refused.
    await expectLater(repo.setDeviceAdmin('h', 'acme', user: 'beto', kid: betoInfo.kid, admin: true), throwsA(isA<TeamException>()));
    await expectLater(repo.setDeviceAdmin('h', 'acme', user: 'jose', kid: 'knope', admin: true), throwsA(isA<TeamException>()));
    expect(d.requests.where((r) => r['op'] == 'team_roster_propose'), isEmpty);

    // A second device of jose, not admin, in version 1: promote it.
    final desktop = (await tm.SoftwareDeviceKey(privateScalar: scalar(15)).current())!;
    final b = body();
    ((b['members'] as List).first as Map)['devices'] = [
      ...(((b['members'] as List).first as Map)['devices'] as List),
      {'kid': desktop.kid, 'pub': desktop.pub, 'name': 'Desktop', 'hw': false, 'level': 'software', 'admin': false},
    ];
    bodyBytes = Uint8List.fromList(utf8.encode(jsonEncode(b)));
    head = await tm.signStatement(me, tm.RosterStatement(team: 'acme', version: 1, prev: tm.genesisPrev, body: tm.sha256Hex(bodyBytes), issuedAt: '2026-12-02T09:00:00Z'));
    d.answer('team_members', {'version': 1, 'statement': head.toJson(), 'body': tm.b64urlEncode(bodyBytes)});
    expect(await repo.setDeviceAdmin('h', 'acme', user: 'jose', kid: desktop.kid, admin: true), 2);
    final jose = proposedBody().members.firstWhere((m) => m.user == 'jose');
    expect([for (final x in jose.devices) (x.kid, x.admin)], [(meInfo.kid, true), (desktop.kid, true)]);
  });

  test('createGenesis: version 1 with this user admin, the host key and this device', () async {
    d.answer('team_status', {
      'teams': [
        {'team': 'acme', 'user': 'jose', 'state': 'pending', 'roster_version': 0, 'host_key': hostKey(5), 'host_label': 'portatil'},
      ],
    });
    d.on('team_roster_propose', (c) => c.ok({'version': 1}));
    expect(await repo.createGenesis('h', 'acme', name: 'Acme backend', display: 'José', deviceName: 'Pixel'), 1);
    final a = d.lastArgs('team_roster_propose');
    final signed = tm.SignedStatement<tm.RosterStatement>.fromJson((a['statement'] as Map).cast<String, Object?>(), tm.RosterStatement.fromJson);
    final g = tm.verifyRosterGenesis(signed, tm.b64urlDecode(a['body'] as String));
    final jose = g.body.members.single;
    expect((g.body.name, jose.user, jose.display, jose.role, jose.hosts.single.key, jose.hosts.single.label), ('Acme backend', 'jose', 'José', 'admin', hostKey(5), 'portatil'));
    expect((jose.devices.single.kid, jose.devices.single.admin, jose.devices.single.name), (meInfo.kid, true, 'Pixel'));
    expect((signed.statement.prev, signed.statement.issuedAt), ('-', '2026-12-02T10:30:00Z'));
  });

  test('createGenesis: refused with a roster already, or without the host key', () async {
    await expectLater(repo.createGenesis('h', 'acme', deviceName: 'x'), throwsA(isA<TeamException>().having((e) => e.failure, 'failure', TeamFailure.invalid)));
    d.answer('team_status', {
      'teams': [
        {'team': 'acme', 'user': 'jose', 'state': 'pending', 'roster_version': 0},
      ],
    });
    await expectLater(repo.createGenesis('h', 'acme', deviceName: 'x'), throwsA(isA<TeamException>().having((e) => e.failure, 'failure', TeamFailure.unavailable)));
    expect(d.requests.where((r) => r['op'] == 'team_roster_propose'), isEmpty);
  });

  test('answer: signs a review over the shown ask', () async {
    d.answer('team_ask_answer', {'state': 'pending_owner'});
    final ask = askFor();
    await repo.answer('h', ask, ReviewDecision.changes, 'Only after 20:00');
    final a = d.lastArgs('team_ask_answer');
    expect((a['team'], a['ask'], a['text']), ('acme', 'a17', 'Only after 20:00'));
    final signed = tm.SignedStatement<tm.ReviewStatement>.fromJson((a['review'] as Map).cast<String, Object?>(), tm.ReviewStatement.fromJson);
    final st = signed.statement;
    expect((st.qhash, st.reviewer, st.decision, st.text, st.at, st.expires), (ask.qhash, 'jose', 'changes', tm.textHash('Only after 20:00'), '2026-12-02T10:30:00Z', ask.expires));
    signed.verify((kid) => kid == meInfo.kid ? meInfo.spki : throw tm.TeamUnknownKidException(kid));
  });

  test('answer: a question that differs from its hash signs nothing', () async {
    final good = askFor();
    final shown = askFor(question: 'Something else');
    final tampered = TeamAsk(
      team: shown.team,
      ask: shown.ask,
      fromUser: shown.fromUser,
      fromSession: shown.fromSession,
      to: shown.to,
      reviewers: shown.reviewers,
      question: shown.question,
      options: shown.options,
      task: shown.task,
      created: shown.created,
      expires: shown.expires,
      qhash: good.qhash,
    );
    await expectLater(repo.answer('h', tampered, ReviewDecision.approve, ''), throwsA(isA<TeamException>().having((e) => e.failure, 'failure', TeamFailure.verification)));
    await expectLater(repo.answer('h', askFor(reviewers: ['ana']), ReviewDecision.approve, ''), throwsA(isA<TeamException>().having((e) => e.failure, 'failure', TeamFailure.forbidden)));
    expect(d.requests.where((r) => r['op'] == 'team_ask_answer'), isEmpty);
  });

  Future<TeamAskReview> betoReview(TeamAsk ask, {String text = 'Fine by me'}) async {
    final st = tm.ReviewStatement(team: 'acme', ask: ask.ask, qhash: ask.qhash, reviewer: 'beto', decision: 'approve', text: tm.textHash(text), at: '2026-12-02T10:20:00Z', expires: ask.expires);
    final s = await tm.signStatement(beto, st);
    return TeamAskReview(reviewer: 'beto', decision: ReviewDecision.approve, text: text, textHash: st.text, at: st.at, expires: st.expires, kid: s.kid, sig: s.sig);
  }

  test('confirm: checks the reviewer signature and signs over the review hash', () async {
    d.answer('team_ask_confirm', {'state': 'confirmed'});
    final base = askFor(from: 'jose/claude@agentd', reviewers: const ['beto']);
    final review = await betoReview(base);
    final ask = askFor(from: 'jose/claude@agentd', reviewers: const ['beto'], review: review);
    await repo.confirm('h', ask, approve: true, instruction: 'Do it tonight');
    final a = d.lastArgs('team_ask_confirm');
    expect(a['text'], 'Do it tonight');
    final signed = tm.SignedStatement<tm.ConfirmStatement>.fromJson((a['confirm'] as Map).cast<String, Object?>(), tm.ConfirmStatement.fromJson);
    final reviewSt = tm.ReviewStatement(team: 'acme', ask: 'a17', qhash: ask.qhash, reviewer: 'beto', decision: 'approve', text: review.textHash, at: review.at, expires: review.expires);
    expect((signed.statement.owner, signed.statement.decision, signed.statement.review, signed.statement.text), ('jose', 'confirm', reviewSt.sha256Hex(), tm.textHash('Do it tonight')));
    signed.verify((kid) => meInfo.spki);
  });

  test('confirm: a forged or altered review is refused before signing', () async {
    final base = askFor(from: 'jose/claude@agentd', reviewers: const ['beto']);
    final review = await betoReview(base);
    final altered = TeamAskReview(reviewer: 'beto', decision: ReviewDecision.approve, text: 'Something else', textHash: review.textHash, at: review.at, expires: review.expires, kid: review.kid, sig: review.sig);
    final flipped = TeamAskReview(reviewer: 'beto', decision: ReviewDecision.reject, text: review.text, textHash: review.textHash, at: review.at, expires: review.expires, kid: review.kid, sig: review.sig);
    for (final r in [altered, flipped]) {
      await expectLater(
        repo.confirm('h', askFor(from: 'jose/claude@agentd', reviewers: const ['beto'], review: r), approve: true),
        throwsA(isA<TeamException>().having((e) => e.failure, 'failure', TeamFailure.verification)),
      );
    }
    // Not the owner of the asking agent.
    final foreign = await betoReview(askFor(reviewers: const ['beto']));
    await expectLater(
      repo.confirm('h', askFor(reviewers: const ['beto'], review: foreign), approve: true),
      throwsA(isA<TeamException>().having((e) => e.failure, 'failure', TeamFailure.forbidden)),
    );
    expect(d.requests.where((r) => r['op'] == 'team_ask_confirm'), isEmpty);
  });

  test('confirm: owner_first pre-approval signs review "-" over the bare question', () async {
    d.answer('team_ask_confirm', {'state': 'pending_reviewer'});
    final base = askFor(from: 'jose/claude@agentd', reviewers: const ['beto']);
    final pre = TeamAsk(
      team: base.team,
      ask: base.ask,
      fromUser: base.fromUser,
      fromSession: base.fromSession,
      to: base.to,
      reviewers: base.reviewers,
      question: base.question,
      options: base.options,
      task: base.task,
      created: base.created,
      expires: base.expires,
      qhash: base.qhash,
      state: TeamAskState.pendingOwnerPre,
    );
    await repo.confirm('h', pre, approve: false, instruction: '');
    final signed = tm.SignedStatement<tm.ConfirmStatement>.fromJson((d.lastArgs('team_ask_confirm')['confirm'] as Map).cast<String, Object?>(), tm.ConfirmStatement.fromJson);
    expect((signed.statement.review, signed.statement.decision, signed.statement.text, signed.statement.qhash), ('-', 'reject', tm.textHash(''), base.qhash));
    expect(d.lastArgs('team_ask_confirm').containsKey('text'), isFalse);
    signed.verify((kid) => meInfo.spki);
  });

  test('respondLease answers for the holder session; bad answers never reach the daemon', () async {
    d.answer('team_lease_respond', null);
    const l = TeamLease(resource: 'ci-runner', lease: 'l12', holder: TeamLeaseHolder(user: 'jose', session: 'claude@agentd'));
    await repo.respondLease('h', 'acme', l, TeamLeaseAnswer.release);
    expect(d.lastArgs('team_lease_respond'), {'team': 'acme', 'lease': 'l12', 'name': 'claude@agentd', 'answer': 'release'});
    await repo.respondLease('h', 'acme', l, TeamLeaseAnswer.eta, etaMinutes: 60);
    expect(d.lastArgs('team_lease_respond'), {'team': 'acme', 'lease': 'l12', 'name': 'claude@agentd', 'answer': 'eta', 'eta_minutes': 60});
    final invalid = throwsA(isA<TeamException>().having((e) => e.failure, 'failure', TeamFailure.invalid));
    await expectLater(repo.respondLease('h', 'acme', l, TeamLeaseAnswer.eta), invalid);
    await expectLater(repo.respondLease('h', 'acme', l, TeamLeaseAnswer.eta, etaMinutes: 2000), invalid);
    await expectLater(repo.respondLease('h', 'acme', l, TeamLeaseAnswer.none), invalid);
    await expectLater(repo.respondLease('h', 'acme', const TeamLease(resource: 'x', lease: 'l1'), TeamLeaseAnswer.refuse), invalid);
    d.on('team_lease_respond', (c) => c.fail('not the holder', code: 'forbidden'));
    await expectLater(repo.respondLease('h', 'acme', l, TeamLeaseAnswer.refuse), throwsA(isA<TeamException>().having((e) => e.failure, 'failure', TeamFailure.forbidden)));
  });

  test('forceRelease signs a force_release statement', () async {
    d.answer('team_lease_force', null);
    await repo.forceRelease('h', 'acme', const TeamLease(resource: 'staging-db', lease: 'l9'));
    final a = d.lastArgs('team_lease_force');
    final signed = tm.SignedStatement<tm.ForceReleaseStatement>.fromJson((a['statement'] as Map).cast<String, Object?>(), tm.ForceReleaseStatement.fromJson);
    expect((signed.statement.resource, signed.statement.lease, signed.statement.by, signed.statement.at), ('staging-db', 'l9', 'jose', '2026-12-02T10:30:00Z'));
    signed.verify((kid) => meInfo.spki);
  });

  test('join: channels the daemon would keep after a merge are left', () async {
    d.answer('team_roster', {
      'team': 'acme',
      'name': 'claude@api',
      'channels': ['backend', 'releases'],
      'caps': ['post'],
    });
    d.on('team_join', (c) => c.ok({'name': 'claude@api', 'team': 'acme', 'channels': ['backend', 'releases', 'ops'], 'caps': c.args['caps'], 'delivery': 'all', 'outbound': 'auto'}));
    d.answer('team_leave', {'name': 'claude@api', 'team': 'acme', 'channels': ['backend', 'ops']});
    final j = await repo.join('h', const TeamJoin(session: 'claude@api', team: 'acme', channels: ['backend', 'ops'], caps: ['post', 'ask'], delivery: 'all'));
    expect(d.lastArgs('team_leave'), {
      'name': 'claude@api',
      'team': 'acme',
      'channels': ['releases'],
    });
    expect(j.channels, ['backend', 'ops']);
    expect(j.caps, ['post', 'ask']);
  });

  test('join: "no group" leaves the current group first (an omitted group keeps it)', () async {
    d.answer('team_roster', {
      'team': 'acme',
      'name': 's',
      'group': 'ops',
      'channels': ['ops', 'backend'],
      'caps': ['post'],
    });
    d.answer('team_leave', null);
    d.on('team_join', (c) => c.ok({'name': 's', 'team': 'acme', 'channels': c.args['channels'], 'caps': c.args['caps']}));
    final j = await repo.join('h', const TeamJoin(session: 's', team: 'acme', channels: ['backend'], caps: ['post']));
    expect(d.requests.where((r) => r['op'] == 'team_leave').map((r) => r['args']), [
      {'name': 's', 'team': 'acme', 'group': 'ops'},
    ]);
    expect(d.lastArgs('team_join').containsKey('group'), isFalse);
    expect(j.group, '');
  });

  test('join: a session not joined yet sends no leave', () async {
    d.on('team_roster', (c) => c.ok({'team': 'acme', 'user': 'jose', 'members': <Object?>[]}));
    d.on('team_join', (c) => c.ok({'name': 's', 'team': 'acme', 'channels': c.args['channels'], 'caps': c.args['caps']}));
    final j = await repo.join('h', const TeamJoin(session: 's', team: 'acme', channels: ['backend'], caps: ['post']));
    expect(j.channels, ['backend']);
    expect(d.requests.where((r) => r['op'] == 'team_leave'), isEmpty);
  });

  test('daemon errors map to TeamFailure', () async {
    d.on('team_board', (c) => c.fail('admin only', code: 'forbidden'));
    await expectLater(repo.board('h', 'acme'), throwsA(isA<TeamException>().having((e) => e.failure, 'failure', TeamFailure.forbidden)));
    d.on('team_outbox_review', (c) => c.fail('no such item', code: 'not_found'));
    await expectLater(repo.reviewOutbox('h', 9, approve: true), throwsA(isA<TeamException>().having((e) => e.failure, 'failure', TeamFailure.notFound)));
    expect(d.lastArgs('team_outbox_review'), {'id': 9, 'action': 'approve'});
  });

  test('events: team.* bus events become TeamEvents', () async {
    d.on('subscribe', (c) {
      c.ok({'epoch': 'e1', 'seq': 0});
      c.line({'seq': 1, 'epoch': 'e1', 'time': '2026-12-02T10:00:00Z', 'kind': 'team.ask', 'data': {'team': 'acme', 'ask': 'a17', 'state': 'pending_owner', 'role': 'owner'}});
    });
    final e = await repo.events('h').first.timeout(const Duration(seconds: 2));
    expect((e.hostId, e.kind, e.team, e.ask), ('h', 'ask', 'acme', 'a17'));
    expect(d.lastArgs('subscribe')['kinds'], teamEventKinds);
  });

  test('events: a daemon that refuses a kind gets the subscription again without it', () async {
    var n = 0;
    d.on('subscribe', (c) {
      n++;
      final kinds = (c.args['kinds'] as List).cast<String>();
      if (kinds.contains('team.group')) {
        c.fail('subscribe: unknown kind "team.group"', code: 'invalid');
        return;
      }
      c.ok({'epoch': 'e1', 'seq': 0});
      c.line({'seq': 1, 'epoch': 'e1', 'time': '2026-12-02T10:00:00Z', 'kind': 'team.ask', 'data': {'team': 'acme', 'ask': 'a17'}});
    });
    final e = await repo.events('h').first.timeout(const Duration(seconds: 3));
    expect((e.kind, e.ask), ('ask', 'a17'));
    expect(d.lastArgs('subscribe')['kinds'], [for (final k in teamEventKinds) if (k != 'team.group') k]);
    expect(n, 2);
    expect(unknownEventKind('subscribe: subscribe: unknown kind "team.lease"'), 'team.lease');
    expect(unknownEventKind('no such session'), isNull);
  });

  test('events: an older daemon refusing team.pending and team.group keeps the rest', () async {
    var n = 0;
    d.on('subscribe', (c) {
      n++;
      final kinds = (c.args['kinds'] as List).cast<String>();
      for (final k in ['team.pending', 'team.group']) {
        if (kinds.contains(k)) {
          c.fail('subscribe: unknown kind "$k"', code: 'invalid');
          return;
        }
      }
      c.ok({'epoch': 'e1', 'seq': 0});
      c.line({'seq': 1, 'epoch': 'e1', 'time': '2026-12-02T10:00:00Z', 'kind': 'team.roster', 'data': {'team': 'acme'}});
    });
    final e = await repo.events('h').first.timeout(const Duration(seconds: 3));
    expect(e.kind, 'roster');
    expect(d.lastArgs('subscribe')['kinds'], [for (final k in teamEventKinds) if (k != 'team.group' && k != 'team.pending') k]);
    expect(n, 3);
  });

  test('events: team.lease carries lease, resource, state and reason', () async {
    d.on('subscribe', (c) {
      c.ok({'epoch': 'e1', 'seq': 0});
      c.line({'seq': 1, 'epoch': 'e1', 'time': '2026-12-02T10:00:00Z', 'kind': 'team.lease', 'data': {'team': 'acme', 'resource': 'staging-db', 'state': 'requested', 'lease': 'l9', 'reason': 'unanswered'}});
    });
    final e = await repo.events('h').first.timeout(const Duration(seconds: 2));
    expect((e.kind, e.lease, e.resource, e.state, e.reason, e.isLeaseEscalation), ('lease', 'l9', 'staging-db', 'requested', 'unanswered', true));
    expect(const TeamEvent(hostId: 'h', kind: 'lease', state: 'requested').isLeaseEscalation, isFalse);
    expect(const TeamEvent(hostId: 'h', kind: 'lease', state: 'released', reason: 'refused').isLeaseEscalation, isFalse);
  });

  group('groups (a daemon folding with the Dart GroupState)', () {
    late tm.GroupState gs;
    late AgentdTeamRepository betoRepo;
    var daemonUser = 'jose';
    tm.SignedStatement<tm.GroupStatement>? interloper;

    setUp(() {
      final b = body()
        ..['groups'] = [
          {
            'name': 'core',
            'members': ['jose'],
            'join': 'closed',
          },
        ];
      gs = tm.GroupState.fold(tm.RosterBody.parse(Uint8List.fromList(utf8.encode(jsonEncode(b)))));
      daemonUser = 'jose';
      interloper = null;
      d.on('team_groups', (c) => c.ok(gs.result(daemonUser).toJson()));
      d.on('team_group_statement', (c) {
        final signed = tm.signedGroupStatementFromJson((c.args['statement'] as Map).cast<String, Object?>());
        final first = interloper;
        if (first != null) {
          // Another statement of this user (another device) lands first.
          interloper = null;
          gs.append(tm.LedgerEntry(gs.lseq + 1, first), now: now);
          return c.fail('stale seq', code: 'conflict');
        }
        try {
          final state = gs.append(tm.LedgerEntry(gs.lseq + 1, signed), now: now);
          return c.ok({'team': 'acme', 'lseq': gs.lseq, 'type': signed.statement.type, 'group': signed.statement.group, 'user': signed.statement.user, 'state': state});
        } on tm.GroupException catch (e) {
          return c.fail(e.message, code: e.code);
        }
      });
      betoRepo = AgentdTeamRepository(clients: clients, key: beto, now: () => now);
    });

    test('create, join, request, approve, leave and dissolve, every statement signed and chained', () async {
      expect(await repo.createGroup('h', 'acme', 'web', display: 'Web'), TeamGroupResult.created);
      expect(await repo.createGroup('h', 'acme', 'ops', join: TeamGroupJoinMode.approval), TeamGroupResult.created);
      final sent = d.lastArgs('team_group_statement')['statement'] as Map;
      expect((sent['user'], sent['seq'], sent['roster'], sent['join'], sent['kid']), ('jose', 2, 1, 'approval', meInfo.kid));

      daemonUser = 'beto';
      expect(await betoRepo.joinGroup('h', 'acme', 'web'), TeamGroupResult.member);
      expect(await betoRepo.joinGroup('h', 'acme', 'ops'), TeamGroupResult.pending);
      final g = await betoRepo.groups('h', 'acme');
      expect(g.user, 'beto');
      expect(g.mine, ['web']);
      expect(g.requested, ['ops']);

      daemonUser = 'jose';
      final ops = (await repo.groups('h', 'acme')).group('ops')!;
      expect(ops.pending.single.user, 'beto');
      expect(await repo.decideGroupRequest('h', 'acme', 'ops', ops.pending.single, approve: true), TeamGroupResult.approved);
      expect(gs.isMember('beto', 'ops'), isTrue);

      daemonUser = 'beto';
      expect(await betoRepo.leaveGroup('h', 'acme', 'ops'), TeamGroupResult.left);
      daemonUser = 'jose';
      expect(await repo.leaveGroup('h', 'acme', 'ops'), TeamGroupResult.dissolved);
      expect(gs.group('ops'), isNull);
      expect(gs.problems, isEmpty);
    });

    test('refusals keep their codes: pinned leave, taken name, closed group', () async {
      await expectLater(repo.leaveGroup('h', 'acme', 'core'), throwsA(isA<TeamException>().having((e) => e.failure, 'failure', TeamFailure.conflict)));
      await expectLater(repo.createGroup('h', 'acme', 'backend'), throwsA(isA<TeamException>().having((e) => e.failure, 'failure', TeamFailure.conflict)));
      daemonUser = 'beto';
      await expectLater(betoRepo.joinGroup('h', 'acme', 'core'), throwsA(isA<TeamException>().having((e) => e.failure, 'failure', TeamFailure.forbidden)));
    });

    test('a stale chain is read again and signed anew, once', () async {
      interloper = await tm.signStatement(me, tm.GroupStatement.create(team: 'acme', user: 'jose', seq: 1, prev: '-', roster: 1, group: 'other', at: '2026-12-02T10:29:00Z'));
      expect(await repo.createGroup('h', 'acme', 'web'), TeamGroupResult.created);
      final sent = tm.signedGroupStatementFromJson((d.lastArgs('team_group_statement')['statement'] as Map).cast<String, Object?>());
      expect(sent.statement.seq, 2, reason: 'after the statement that landed first');
      expect(gs.group('web')!.owners, ['jose']);
    });

    test('a request no longer open is not signed', () async {
      await expectLater(
        repo.decideGroupRequest('h', 'acme', 'core', const TeamGroupRequest(user: 'beto', request: 'gone'), approve: true),
        throwsA(isA<TeamException>().having((e) => e.failure, 'failure', TeamFailure.conflict)),
      );
      expect(d.requests.where((r) => r['op'] == 'team_group_statement'), isEmpty);
    });
  });
}
