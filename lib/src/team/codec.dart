// Encodings shared by the team core: strict base64url, hex SHA-256, the
// statement time layout and team durations. Mirrors agentd internal/team.

import 'dart:convert';
import 'dart:typed_data';

import 'package:pointycastle/digests/sha256.dart';

import 'errors.dart';

/// The only accepted statement time form (Go layout `2006-01-02T15:04:05Z`).
const String teamTimeLayout = '2006-01-02T15:04:05Z';

/// SHA-256 of [data].
Uint8List sha256(List<int> data) => SHA256Digest().process(data is Uint8List ? data : Uint8List.fromList(data));

/// Lowercase hex of [b].
String hexEncode(List<int> b) {
  final sb = StringBuffer();
  for (final x in b) {
    sb.write(x.toRadixString(16).padLeft(2, '0'));
  }
  return sb.toString();
}

/// Decodes lowercase or uppercase hex; throws [FormatException].
Uint8List hexDecode(String s) {
  if (s.length.isOdd) throw const FormatException('odd hex length');
  final out = Uint8List(s.length ~/ 2);
  for (var i = 0; i < out.length; i++) {
    final v = int.tryParse(s.substring(2 * i, 2 * i + 2), radix: 16);
    if (v == null || s.substring(2 * i, 2 * i + 2).contains(RegExp(r'[^0-9a-fA-F]'))) {
      throw const FormatException('bad hex');
    }
    out[i] = v;
  }
  return out;
}

/// Lowercase hex SHA-256 of [b] (Go `HashHex`).
String sha256Hex(List<int> b) => hexEncode(sha256(b));

/// Lowercase hex SHA-256 of a UTF-8 text; the empty text hashes "" (Go `TextHash`).
String textHash(String s) => sha256Hex(utf8.encode(s));

/// Whether [s] is a lowercase hex SHA-256.
bool validHash(String s) => s.length == 64 && _hashRE.hasMatch(s);
final _hashRE = RegExp(r'^[0-9a-f]{64}$');

final _userRE = RegExp(r'^[a-z0-9._-]{1,32}$');
final _nameRE = RegExp(r'^[a-z0-9._-]{1,64}$');

/// Whether [s] is a valid team user name (`[a-z0-9._-]{1,32}`).
bool validTeamUser(String s) => _userRE.hasMatch(s);

/// Whether [s] is a valid team, channel or resource name (`[a-z0-9._-]{1,64}`).
bool validTeamName(String s) => _nameRE.hasMatch(s);

/// base64url without padding (Go `team.B64`).
String b64urlEncode(List<int> b) => base64Url.encode(b).replaceAll('=', '');

/// Strict base64url without padding: padding, the standard alphabet and
/// non-zero trailing bits are refused, so a value has one encoding. Like Go,
/// `\r` and `\n` are ignored. Throws [FormatException].
Uint8List b64urlDecode(String s) {
  final t = s.replaceAll(RegExp('[\r\n]'), '');
  if (!_b64RE.hasMatch(t) || t.length % 4 == 1) throw const FormatException('not base64url without padding');
  final padded = t.length % 4 == 0 ? t : t + '=' * (4 - t.length % 4);
  final out = base64Url.decode(padded);
  if (b64urlEncode(out) != t) throw const FormatException('base64url with non-zero trailing bits');
  return out;
}

final _b64RE = RegExp(r'^[A-Za-z0-9_-]*$');

final _timeRE = RegExp(r'^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2}):(\d{2})Z$');

/// Formats [t] as a statement time: UTC, whole seconds, `Z` (Go `FormatTime`).
String formatTeamTime(DateTime t) {
  final u = t.toUtc();
  String two(int v) => v.toString().padLeft(2, '0');
  return '${u.year.toString().padLeft(4, '0')}-${two(u.month)}-${two(u.day)}T'
      '${two(u.hour)}:${two(u.minute)}:${two(u.second)}Z';
}

/// Parses a statement time; anything but [teamTimeLayout] (offsets, fractional
/// seconds, lowercase letters, out of range values) throws [TeamFormatException].
DateTime parseTeamTime(String s) {
  final m = _timeRE.firstMatch(s);
  TeamFormatException bad() => TeamFormatException('time "$s" is not $teamTimeLayout');
  if (m == null) throw bad();
  final v = [for (var i = 1; i <= 6; i++) int.parse(m.group(i)!)];
  if (v[1] < 1 || v[1] > 12 || v[2] < 1 || v[3] > 23 || v[4] > 59 || v[5] > 59) throw bad();
  final t = DateTime.utc(v[0], v[1], v[2], v[3], v[4], v[5]);
  if (t.month != v[1] || t.day != v[2] || formatTeamTime(t) != s) throw bad();
  return t;
}

final _durDaysRE = RegExp(r'^([0-9]+)d([^\n]*)$');

/// Parses a team duration (Go `team.ParseDuration`): a Go duration with an
/// optional leading whole-days part ("90m", "2h", "30d", "1d12h"). Throws
/// [FormatException].
Duration parseTeamDuration(String s) => Duration(microseconds: parseTeamDurationNanos(s) ~/ 1000);

/// [parseTeamDuration] in nanoseconds (Go `time.Duration`).
int parseTeamDurationNanos(String s) {
  if (s.isEmpty) throw const FormatException('empty duration');
  var days = 0;
  final m = _durDaysRE.firstMatch(s);
  if (m != null) {
    final n = BigInt.parse(m.group(1)!);
    if (n > BigInt.from(0x7fffffff) || n > BigInt.from(3650)) throw FormatException('duration "$s"');
    days = n.toInt() * 24 * 3600 * 1000000000;
    s = m.group(2)!;
    if (s.isEmpty) return days;
  }
  return days + _goParseDuration(s);
}

final _max = BigInt.one << 63;
final _units = <String, BigInt>{
  'ns': BigInt.one,
  'us': BigInt.from(1000),
  'µs': BigInt.from(1000),
  'μs': BigInt.from(1000),
  'ms': BigInt.from(1000000),
  's': BigInt.from(1000000000),
  'm': BigInt.from(60000000000),
  'h': BigInt.from(3600000000000),
};

bool _digit(String c) => c.codeUnitAt(0) >= 0x30 && c.codeUnitAt(0) <= 0x39;

/// Port of Go `time.ParseDuration` (nanoseconds).
int _goParseDuration(String s) {
  final orig = s;
  FormatException bad() => FormatException('duration "$orig"');
  var d = BigInt.zero;
  var neg = false;
  if (s.isNotEmpty && (s[0] == '-' || s[0] == '+')) {
    neg = s[0] == '-';
    s = s.substring(1);
  }
  if (s == '0') return 0;
  if (s.isEmpty) throw bad();
  while (s.isNotEmpty) {
    var v = BigInt.zero;
    var f = BigInt.zero;
    var scale = 1.0;
    if (!(s[0] == '.' || _digit(s[0]))) throw bad();
    // leadingInt
    var i = 0;
    for (; i < s.length && _digit(s[i]); i++) {
      if (v > _max ~/ BigInt.from(10)) throw bad();
      v = v * BigInt.from(10) + BigInt.from(s.codeUnitAt(i) - 0x30);
      if (v > _max) throw bad();
    }
    final pre = i > 0;
    s = s.substring(i);
    var post = false;
    if (s.isNotEmpty && s[0] == '.') {
      s = s.substring(1);
      // leadingFraction
      var j = 0;
      var overflow = false;
      for (; j < s.length && _digit(s[j]); j++) {
        if (overflow) continue;
        if (f > (_max - BigInt.one) ~/ BigInt.from(10)) {
          overflow = true;
          continue;
        }
        final y = f * BigInt.from(10) + BigInt.from(s.codeUnitAt(j) - 0x30);
        if (y > _max) {
          overflow = true;
          continue;
        }
        f = y;
        scale *= 10;
      }
      post = j > 0;
      s = s.substring(j);
    }
    if (!pre && !post) throw bad();
    var k = 0;
    for (; k < s.length; k++) {
      final c = s[k];
      if (c == '.' || _digit(c)) break;
    }
    if (k == 0) throw bad();
    final unit = _units[s.substring(0, k)];
    if (unit == null) throw bad();
    s = s.substring(k);
    if (v > _max ~/ unit) throw bad();
    v = v * unit;
    if (f > BigInt.zero) {
      v += BigInt.from(f.toDouble() * (unit.toDouble() / scale));
      if (v > _max) throw bad();
    }
    d += v;
    if (d > _max) throw bad();
  }
  if (neg) return (-d).toInt();
  if (d > _max - BigInt.one) throw bad();
  return d.toInt();
}
