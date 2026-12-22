// Step-up v2 of alchemai-sentinel (contract: alchemai-sentinel
// docs/broker-protocol.md, ADR-010; reference code internal/stepup). The secrets
// broker signs a request; the phone verifies that signature over the bytes it
// received, parses them strictly, and approves by signing the SAME bytes with
// its biometric-bound approval key (approval_key.dart).
//
// Nothing here re-encodes a request to sign it. [encodeRequest] exists only to
// check that received bytes are canonical (the broker's Go encoder would have
// produced them byte for byte) and to build sample requests for tests and the
// debug screen. Never logs requests, keys or signatures.

import 'dart:convert';
import 'dart:typed_data';

import 'package:pointycastle/digests/sha256.dart';

import '../team/codec.dart' show b64urlDecode, b64urlEncode;
import '../team/errors.dart';
import '../team/keys.dart';

/// Domain of every step-up v2 signature.
const stepUpDomain = 'alchemai-sentinel/step-up/v2';

/// Request and envelope format version.
const stepUpVersion = 2;

/// Largest request accepted (bytes), as the broker's MaxRequestSize.
const maxRequestSize = 64 << 10;

/// Random bytes in a nonce.
const nonceSize = 32;

/// Largest script text carried in a request (bytes of UTF-8), as the broker's
/// MaxScriptText. A longer script travels with `text` = "".
const maxScriptText = 16 << 10;

/// Why a step-up request or envelope was refused. [code] is stable:
/// `envelope` (malformed envelope), `version`, `unknown_broker` (not the
/// enrolled broker), `signature` (broker signature does not verify),
/// `invalid` (request malformed, unknown field, kind or effect),
/// `not_canonical`, `too_large`, `expired`.
class StepUpException implements Exception {
  const StepUpException(this.code, this.message);

  final String code;

  /// Detail for logs and the debug screen (never request content).
  final String message;

  @override
  String toString() => 'StepUpException($code): $message';
}

/// What an approval allows.
enum StepUpKind { run, window, export }

/// The worst thing the request can do, as declared by its profile.
enum StepUpEffect { read, modify, destroy }

/// A script the command runs, pinned by content.
class StepUpScript {
  const StepUpScript({required this.path, required this.sha256, this.text = ''});

  final String path;

  /// Lowercase hex SHA-256 of the script.
  final String sha256;

  /// The whole pinned content, or "" when it is over [maxScriptText] or not
  /// UTF-8 (the card then warns that the user approves content not shown).
  final String text;
}

/// One command a window lets run (Go `stepup.Allowed`).
class StepUpAllowed {
  const StepUpAllowed({required this.effect, required this.command, required this.dirs, this.open = false});

  /// `read` or `modify`; never `destroy`.
  final StepUpEffect effect;

  /// One line of printable ASCII in the broker's command syntax.
  final String command;

  /// Allowed working directories: at least one, clean and absolute.
  final List<String> dirs;

  /// The program may run code or configuration from its working directory.
  final bool open;
}

/// A step-up v2 request, as parsed from verified bytes. Field order and names
/// mirror Go `stepup.Request`.
class StepUpRequest {
  const StepUpRequest({
    required this.id,
    required this.host,
    required this.broker,
    required this.kind,
    required this.project,
    required this.profile,
    required this.effect,
    required this.secrets,
    required this.argv,
    required this.cwd,
    required this.user,
    required this.scripts,
    this.allows = const [],
    required this.ttlSeconds,
    required this.uses,
    required this.declaredSession,
    required this.declaredReason,
    required this.nonce,
    required this.created,
    required this.expires,
  });

  final String id;
  final String host;

  /// Key id of the broker that signed.
  final String broker;
  final StepUpKind kind;
  final String project;
  final String profile;
  final StepUpEffect effect;

  /// Secret names, never values.
  final List<String> secrets;
  final List<String> argv;
  final String cwd;

  /// Execution user.
  final String user;
  final List<StepUpScript> scripts;

  /// What a window lets run; empty for the other kinds.
  final List<StepUpAllowed> allows;

  /// Grant duration, counted from the approval.
  final int ttlSeconds;

  /// Runs allowed; 0 for a window.
  final int uses;

  /// Untrusted caller text: shown labelled as declared by the agent.
  final String declaredSession;
  final String declaredReason;

  /// base64url of [nonceSize] random bytes.
  final String nonce;

  /// RFC 3339 UTC whole seconds, as on the wire.
  final String created;

  /// Last moment an approval is accepted (RFC 3339 UTC, as on the wire).
  final String expires;

  DateTime get createdAt => DateTime.parse(created);
  DateTime get expiresAt => DateTime.parse(expires);
}

/// A broker-signed request whose signature verified against the enrolled
/// broker key. [bytes] are the exact received bytes: the only thing ever
/// signed to approve it.
class VerifiedStepUp {
  const VerifiedStepUp._(this.bytes, this.request);

  final Uint8List bytes;
  final StepUpRequest request;
}

Uint8List _message(String purpose, Uint8List request) {
  final head = utf8.encode('$stepUpDomain\n$purpose\n');
  return Uint8List(head.length + request.length)
    ..setAll(0, head)
    ..setAll(head.length, request);
}

/// The bytes the broker signs for [request].
Uint8List requestMessage(Uint8List request) => _message('request', request);

/// The bytes a device signs to approve [request].
Uint8List approvalMessage(Uint8List request) => _message('approve', request);

// --- envelopes --------------------------------------------------------------

Map<String, Object?> _object(String s, String what) {
  final Object? v;
  try {
    v = jsonDecode(s);
  } on FormatException {
    throw StepUpException('envelope', '$what is not JSON');
  }
  if (v is! Map<String, Object?>) throw StepUpException('envelope', '$what is not an object');
  return v;
}

Uint8List _b64(Object? v, String field) {
  if (v is! String || v.isEmpty) throw StepUpException('envelope', '$field is missing');
  try {
    return b64urlDecode(v);
  } on FormatException {
    throw StepUpException('envelope', '$field is not base64url');
  }
}

/// Verifies a broker-to-phone envelope
/// `{"v":2,"request":"<b64url>","broker":"<kid>","sig":"<b64url DER>"}`
/// against the enrolled broker key [brokerSpki] (SPKI DER), then parses the
/// request strictly and refuses it once [now] is past `expires`.
///
/// Order matters: the signature is checked over the received bytes before any
/// of their content is read. Throws [StepUpException].
VerifiedStepUp verifyEnvelope(String envelope, {required Uint8List brokerSpki, required DateTime now}) {
  final e = _object(envelope, 'envelope');
  const keys = {'v', 'request', 'broker', 'sig'};
  if (e.length != keys.length || !e.keys.every(keys.contains)) {
    throw const StepUpException('envelope', 'unexpected or missing envelope fields');
  }
  if (e['v'] != stepUpVersion) throw StepUpException('version', 'envelope version ${e['v']}');
  final String brokerKid;
  try {
    brokerKid = kidFromSpki(brokerSpki);
  } on TeamException {
    throw const StepUpException('unknown_broker', 'the enrolled broker key is not a P-256 SPKI');
  }
  if (e['broker'] != brokerKid) throw const StepUpException('unknown_broker', 'not signed by the enrolled broker');
  final bytes = _b64(e['request'], 'request');
  final sig = _b64(e['sig'], 'sig');
  if (bytes.length > maxRequestSize) throw const StepUpException('too_large', 'request over 64 KiB');
  if (!es256Valid(spkiDer: brokerSpki, message: requestMessage(bytes), derSig: sig)) {
    throw const StepUpException('signature', 'broker signature does not verify');
  }
  final req = parseRequest(bytes);
  if (req.broker != brokerKid) throw const StepUpException('unknown_broker', 'request names another broker');
  if (now.isAfter(req.expiresAt)) {
    throw const StepUpException('expired', 'request is past expires');
  }
  return VerifiedStepUp._(bytes, req);
}

/// The phone-to-broker approval envelope for [v], signed with [sign] (the
/// biometric-bound approval key) over [approvalMessage] of the received
/// bytes. [deviceKid] is the approval key's kid; [deviceSpki], when given, is
/// used to check the signature before it is returned.
Future<String> approveEnvelope(
  VerifiedStepUp v, {
  required String deviceKid,
  required Future<Uint8List> Function(Uint8List message) sign,
  Uint8List? deviceSpki,
}) async {
  final msg = approvalMessage(v.bytes);
  final sig = await sign(msg);
  if (deviceSpki != null && !es256Valid(spkiDer: deviceSpki, message: msg, derSig: sig)) {
    throw const StepUpException('signature', 'approval signature does not verify with the device key');
  }
  return jsonEncode({'v': stepUpVersion, 'id': v.request.id, 'decision': 'approve', 'device': deviceKid, 'sig': b64urlEncode(sig)});
}

/// The phone-to-broker denial (unsigned by design: dropping a request already
/// denies it).
String denyEnvelope(StepUpRequest r) => jsonEncode({'v': stepUpVersion, 'id': r.id, 'decision': 'deny'});

// --- strict request parsing -------------------------------------------------

const _fields = [
  'v', 'id', 'host', 'broker', 'kind', 'project', 'profile', 'effect', 'secrets', 'argv', 'cwd', 'user', //
  'scripts', 'allows', 'ttl_s', 'uses', 'declared', 'nonce', 'created', 'expires',
];

Never _invalid(String m) => throw StepUpException('invalid', m);

String _str(Map<String, Object?> m, String k) {
  final v = m[k];
  if (v is! String) _invalid('$k is not a string');
  if (v.contains('\u0000')) _invalid('$k contains NUL');
  return v;
}

int _int(Map<String, Object?> m, String k) {
  final v = m[k];
  if (v is! int) _invalid('$k is not an integer');
  return v;
}

List<String> _strings(Map<String, Object?> m, String k) {
  final v = m[k];
  if (v is! List) _invalid('$k is not a list');
  return [
    for (final s in v)
      if (s is String && !s.contains('\u0000')) s else _invalid('$k has a non-string'),
  ];
}

final _hex24 = RegExp(r'^[0-9a-f]{24}$');
final _hex64 = RegExp(r'^[0-9a-f]{64}$');
final _utcSeconds = RegExp(r'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$');

DateTime _time(String s, String k) {
  if (!_utcSeconds.hasMatch(s)) _invalid('$k is not RFC 3339 UTC whole seconds');
  final t = DateTime.tryParse(s);
  if (t == null || _formatTime(t) != s) _invalid('$k is not a valid time');
  return t;
}

String _formatTime(DateTime t) {
  final u = t.toUtc();
  String two(int n) => n.toString().padLeft(2, '0');
  return '${u.year.toString().padLeft(4, '0')}-${two(u.month)}-${two(u.day)}T${two(u.hour)}:${two(u.minute)}:${two(u.second)}Z';
}

/// Formats [t] as the wire time (RFC 3339, UTC, whole seconds).
String formatStepUpTime(DateTime t) => _formatTime(DateTime.fromMillisecondsSinceEpoch(t.millisecondsSinceEpoch ~/ 1000 * 1000, isUtc: true));

/// Parses request [bytes] strictly: valid UTF-8, exactly the v2 fields, known
/// kind and effect, the same consistency rules as Go `Request.Validate`, and
/// canonical (the bytes equal [encodeRequest] of the result, which also rules
/// out duplicate keys, reordering and whitespace). Throws [StepUpException].
StepUpRequest parseRequest(Uint8List bytes) {
  if (bytes.length > maxRequestSize) throw const StepUpException('too_large', 'request over 64 KiB');
  final String text;
  try {
    text = utf8.decode(bytes);
  } on FormatException {
    _invalid('request is not UTF-8');
  }
  final Object? raw;
  try {
    raw = jsonDecode(text);
  } on FormatException {
    _invalid('request is not JSON');
  }
  if (raw is! Map<String, Object?>) _invalid('request is not an object');
  for (final k in raw.keys) {
    if (!_fields.contains(k)) _invalid('unknown field $k');
  }
  for (final k in _fields) {
    if (!raw.containsKey(k)) _invalid('missing field $k');
  }
  final v = _int(raw, 'v');
  if (v != stepUpVersion) throw StepUpException('version', 'request version $v');
  final kindName = _str(raw, 'kind');
  final kind = StepUpKind.values.where((k) => k.name == kindName).firstOrNull ?? _invalid('unknown kind');
  final effectName = _str(raw, 'effect');
  final effect = StepUpEffect.values.where((e) => e.name == effectName).firstOrNull ?? _invalid('unknown effect');
  final scriptsRaw = raw['scripts'];
  if (scriptsRaw is! List) _invalid('scripts is not a list');
  final scripts = <StepUpScript>[];
  for (final s in scriptsRaw) {
    _exactKeys(s, const {'path', 'sha256', 'text'}, 'script');
    s as Map<String, Object?>;
    scripts.add(StepUpScript(path: _str(s, 'path'), sha256: _str(s, 'sha256'), text: _str(s, 'text')));
  }
  final allowsRaw = raw['allows'];
  if (allowsRaw is! List) _invalid('allows is not a list');
  final allows = <StepUpAllowed>[];
  for (final a in allowsRaw) {
    _exactKeys(a, const {'effect', 'command', 'dirs', 'open'}, 'allowed command');
    a as Map<String, Object?>;
    final name = _str(a, 'effect');
    final open = a['open'];
    if (open is! bool) _invalid('open is not a boolean');
    allows.add(StepUpAllowed(
      effect: StepUpEffect.values.where((e) => e.name == name).firstOrNull ?? _invalid('unknown effect'),
      command: _str(a, 'command'),
      dirs: _strings(a, 'dirs'),
      open: open,
    ));
  }
  final declared = raw['declared'];
  _exactKeys(declared, const {'session', 'reason'}, 'declared');
  declared as Map<String, Object?>;
  final r = StepUpRequest(
    id: _str(raw, 'id'),
    host: _str(raw, 'host'),
    broker: _str(raw, 'broker'),
    kind: kind,
    project: _str(raw, 'project'),
    profile: _str(raw, 'profile'),
    effect: effect,
    secrets: _strings(raw, 'secrets'),
    argv: _strings(raw, 'argv'),
    cwd: _str(raw, 'cwd'),
    user: _str(raw, 'user'),
    scripts: scripts,
    allows: allows,
    ttlSeconds: _int(raw, 'ttl_s'),
    uses: _int(raw, 'uses'),
    declaredSession: _str(declared, 'session'),
    declaredReason: _str(declared, 'reason'),
    nonce: _str(raw, 'nonce'),
    created: _str(raw, 'created'),
    expires: _str(raw, 'expires'),
  );
  validateRequest(r);
  final again = encodeRequest(r);
  if (again.length != bytes.length || !_equal(again, bytes)) {
    throw const StepUpException('not_canonical', 'request bytes are not canonical');
  }
  return r;
}

void _exactKeys(Object? o, Set<String> keys, String what) {
  if (o is! Map<String, Object?> || o.length != keys.length || !o.keys.every(keys.contains)) _invalid('bad $what');
}

bool _equal(Uint8List a, Uint8List b) {
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// The consistency rules of Go `Request.Validate` (not broker policy).
void validateRequest(StepUpRequest r) {
  if (!_hex24.hasMatch(r.id)) _invalid('id');
  if (!validKid(r.broker)) _invalid('broker key id');
  try {
    if (b64urlDecode(r.nonce).length != nonceSize || b64urlEncode(b64urlDecode(r.nonce)) != r.nonce) _invalid('nonce');
  } on FormatException {
    _invalid('nonce');
  }
  if (r.host.isEmpty) _invalid('host is empty');
  if (r.project.isEmpty) _invalid('project is empty');
  for (final s in r.scripts) {
    if (!s.path.startsWith('/') || !_hex64.hasMatch(s.sha256)) _invalid('script');
    if (s.text.isNotEmpty) {
      final b = utf8.encode(s.text);
      if (b.length > maxScriptText || _hex(SHA256Digest().process(Uint8List.fromList(b))) != s.sha256) {
        _invalid('the text of a script is not the pinned one');
      }
    }
  }
  for (final s in [
    r.host, r.project, r.profile, r.cwd, r.user, r.declaredSession, r.declaredReason, ...r.secrets, ...r.argv, //
    for (final s in r.scripts) ...[s.path, s.text],
  ]) {
    if (s.contains('\u0000')) _invalid('a field is not clean UTF-8 text');
  }
  if (r.secrets.any((s) => s.isEmpty)) _invalid('empty secret name');
  if (r.ttlSeconds <= 0) _invalid('ttl');
  switch (r.kind) {
    case StepUpKind.run:
      if (r.argv.isEmpty || !r.argv.first.startsWith('/') || !r.cwd.startsWith('/') || r.user.isEmpty || r.uses < 1) {
        _invalid('run needs an absolute program, cwd, user and uses');
      }
    case StepUpKind.window:
      if (r.profile.isEmpty || r.argv.isNotEmpty || r.uses != 0 || r.user.isEmpty) {
        _invalid('window needs a profile and a user, and no argv or uses');
      }
      if (r.effect == StepUpEffect.destroy) _invalid('a window cannot cover destructive commands');
    case StepUpKind.export:
      if (r.secrets.isEmpty || r.argv.isNotEmpty || r.uses != 1) _invalid('export needs secrets, one use and no argv');
  }
  _validateAllows(r);
  final created = _time(r.created, 'created');
  final expires = _time(r.expires, 'expires');
  if (!expires.isAfter(created)) _invalid('created or expires');
}

void _validateAllows(StepUpRequest r) {
  if (r.kind != StepUpKind.window) {
    if (r.allows.isNotEmpty) _invalid('only a window has a list of allowed commands');
    return;
  }
  var worst = StepUpEffect.read;
  for (final a in r.allows) {
    switch (a.effect) {
      case StepUpEffect.read:
        break;
      case StepUpEffect.modify:
        worst = StepUpEffect.modify;
      case StepUpEffect.destroy:
        _invalid('effect destroy in a window');
    }
    if (a.command.isEmpty || a.command.codeUnits.any((c) => c < 0x20 || c > 0x7e)) {
      _invalid('an allowed command is not printable ASCII');
    }
    if (a.dirs.isEmpty) _invalid('an allowed command has no directory');
    for (final d in a.dirs) {
      if (!d.startsWith('/') || cleanPath(d) != d || d.contains('\u0000')) _invalid('directory of an allowed command');
    }
  }
  if (r.allows.isEmpty || worst != r.effect) {
    _invalid('a window needs its allowed commands, and the worst of their effects');
  }
}

/// Go `path.Clean` for absolute slash paths: one slash between elements, no
/// `.`, `..` resolved, no trailing slash except the root.
String cleanPath(String p) {
  final out = <String>[];
  for (final e in p.split('/')) {
    if (e.isEmpty || e == '.') continue;
    if (e == '..') {
      if (out.isNotEmpty) out.removeLast();
    } else {
      out.add(e);
    }
  }
  return p.startsWith('/') ? '/${out.join('/')}' : (out.isEmpty ? '.' : out.join('/'));
}

String _hex(Uint8List b) => [for (final x in b) x.toRadixString(16).padLeft(2, '0')].join();

// --- canonical encoding (Go encoding/json, SetEscapeHTML(false)) ------------

/// The canonical bytes of [r], as the broker's Go `Request.Encode` writes them:
/// compact JSON, fields in declaration order, no HTML escaping. Used to check
/// received bytes and to build samples; never to produce bytes to approve.
Uint8List encodeRequest(StepUpRequest r) {
  validateRequest(r);
  final b = StringBuffer('{');
  void field(String k, String json, {bool first = false}) {
    if (!first) b.write(',');
    b
      ..write(goJsonString(k))
      ..write(':')
      ..write(json);
  }

  String strs(List<String> l) => '[${l.map(goJsonString).join(',')}]';
  field('v', '$stepUpVersion', first: true);
  field('id', goJsonString(r.id));
  field('host', goJsonString(r.host));
  field('broker', goJsonString(r.broker));
  field('kind', goJsonString(r.kind.name));
  field('project', goJsonString(r.project));
  field('profile', goJsonString(r.profile));
  field('effect', goJsonString(r.effect.name));
  field('secrets', strs(r.secrets));
  field('argv', strs(r.argv));
  field('cwd', goJsonString(r.cwd));
  field('user', goJsonString(r.user));
  field('scripts', '[${r.scripts.map((s) => '{"path":${goJsonString(s.path)},"sha256":${goJsonString(s.sha256)},"text":${goJsonString(s.text)}}').join(',')}]');
  field('allows', '[${r.allows.map((a) => '{"effect":${goJsonString(a.effect.name)},"command":${goJsonString(a.command)},"dirs":${strs(a.dirs)},"open":${a.open}}').join(',')}]');
  field('ttl_s', '${r.ttlSeconds}');
  field('uses', '${r.uses}');
  field('declared', '{"session":${goJsonString(r.declaredSession)},"reason":${goJsonString(r.declaredReason)}}');
  field('nonce', goJsonString(r.nonce));
  field('created', goJsonString(r.created));
  field('expires', goJsonString(r.expires));
  b.write('}');
  final out = Uint8List.fromList(utf8.encode(b.toString()));
  if (out.length > maxRequestSize) throw const StepUpException('too_large', 'request over 64 KiB');
  return out;
}

const _hexDigits = '0123456789abcdef';

/// A JSON string as Go's encoding/json writes it with HTML escaping off
/// (Go 1.22+): `\"`, `\\`, `\b`, `\f`, `\n`, `\r`, `\t`, other control
/// characters as `\u00xx`, U+2028 and U+2029 as `\u2028` / `\u2029`,
/// everything else (including `<`, `>`, `&`, DEL) raw.
String goJsonString(String s) {
  final b = StringBuffer('"');
  for (final c in s.runes) {
    switch (c) {
      case 0x22:
        b.write(r'\"');
      case 0x5c:
        b.write(r'\\');
      case 0x08:
        b.write(r'\b');
      case 0x0c:
        b.write(r'\f');
      case 0x0a:
        b.write(r'\n');
      case 0x0d:
        b.write(r'\r');
      case 0x09:
        b.write(r'\t');
      case 0x2028:
        b.write(r'\u2028');
      case 0x2029:
        b.write(r'\u2029');
      default:
        if (c < 0x20) {
          b.write(r'\u00');
          b.write(_hexDigits[c >> 4]);
          b.write(_hexDigits[c & 0xf]);
        } else {
          b.writeCharCode(c);
        }
    }
  }
  b.write('"');
  return b.toString();
}

// --- display ----------------------------------------------------------------

bool _shown(int r) =>
    (r >= 0x20 && r <= 0x7e) || (r >= 0xc0 && r <= 0xff && r != 0xd7 && r != 0xf7) || r == 0xa1 || r == 0xaa || r == 0xba || r == 0xbf;

/// [s] as the card must draw it (contract "Display rule", Go `stepup.Display`,
/// cases in `display-vectors.json`). An allow-list: printable ASCII and the
/// Latin-1 letters stay; U+000A is a new line only when [lines] (script text);
/// a tab is an arrow and three spaces; everything else is `<U+XXXX>`, a run
/// of n > 1 equal ones `<U+XXXX*n>`; a `<` followed by `U+` is `<U+003C>`.
String displayText(String s, {bool lines = false}) {
  final rs = s.runes.toList();
  final b = StringBuffer();
  String code(int r) => r.toRadixString(16).toUpperCase().padLeft(4, '0');
  for (var i = 0; i < rs.length; i++) {
    final r = rs[i];
    if (r == 0x0a && lines) {
      b.write('\n');
    } else if (r == 0x09) {
      b.write('\u2192   ');
    } else if (r == 0x3c && i + 2 < rs.length && rs[i + 1] == 0x55 && rs[i + 2] == 0x2b) {
      b.write('<U+003C>');
    } else if (_shown(r)) {
      b.writeCharCode(r);
    } else {
      var n = 1;
      while (i + 1 < rs.length && rs[i + 1] == r) {
        i++;
        n++;
      }
      b.write(n == 1 ? '<U+${code(r)}>' : '<U+${code(r)}*$n>');
    }
  }
  return b.toString();
}
