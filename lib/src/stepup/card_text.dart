// Wording of the approval card (alchemai-sentinel broker-protocol.md, "What
// the card must show"), kept out of the widget so it is tested. UI copy is
// Spanish; the meaning follows the contract sentence by sentence.

import 'stepup.dart';

String kindLabel(StepUpKind k) => switch (k) {
      StepUpKind.run => 'Ejecutar una orden',
      StepUpKind.window => 'Ventana de un perfil',
      StepUpKind.export => 'Entregar un secreto',
    };

String effectLabel(StepUpEffect e) => switch (e) {
      StepUpEffect.read => 'Solo lee',
      StepUpEffect.modify => 'Modifica',
      StepUpEffect.destroy => 'Destruye',
    };

String _two(int n) => n.toString().padLeft(2, '0');

/// "en 8 h", "en 45 min", "en 1 h 30 min".
String inDuration(Duration d) {
  final m = (d.inSeconds + 59) ~/ 60;
  if (m < 60) return 'en $m min';
  final h = m ~/ 60, r = m % 60;
  return r == 0 ? 'en $h h' : 'en $h h $r min';
}

/// "hasta las 07:30", or "hasta el 23/12 a las 07:30" when [end] is not on
/// [now]'s day (both local).
String untilText(DateTime end, DateTime now) {
  final e = end.toLocal(), n = now.toLocal();
  final time = '${_two(e.hour)}:${_two(e.minute)}';
  final sameDay = e.year == n.year && e.month == n.month && e.day == n.day;
  return sameDay ? 'hasta las $time' : 'hasta el ${e.day}/${e.month}${e.year == n.year ? '' : '/${e.year}'} a las $time';
}

/// The end of the grant if approved [now]: the broker counts `ttl_s` from
/// the approval, so the card recomputes it while it is open.
DateTime grantEnd(StepUpRequest r, DateTime now) => now.add(Duration(seconds: r.ttlSeconds));

/// How long a grant lasts, as lines of the card. For `run`: "May run once,
/// at any time until 07:30 (in 8 h). It is stopped then if it is still
/// running.", with "Destroys something." first for `destroy` and the line on
/// files after an hour. Never "runs now": the caller may keep it.
List<String> durationLines(StepUpRequest r, DateTime now) {
  final end = grantEnd(r, now);
  final until = '${untilText(end, now)} (${inDuration(end.difference(now))})';
  final long = r.ttlSeconds > 3600;
  switch (r.kind) {
    case StepUpKind.run:
      final times = r.uses == 1 ? 'una vez' : 'hasta ${r.uses} veces';
      return [
        '${r.effect == StepUpEffect.destroy ? 'Destruye algo. ' : ''}'
            'Puede ejecutarse $times, en cualquier momento $until. Si entonces sigue en marcha, se detiene.',
        if (long) 'Los ficheros que nombra la orden pueden cambiar hasta entonces.',
      ];
    case StepUpKind.window:
      return ['Las órdenes de la lista pueden ejecutarse $until, cuantas veces se pidan.'];
    case StepUpKind.export:
      return [
        'El valor sale del broker una vez, $until, y no se puede recuperar después.',
      ];
  }
}

/// The first 16 hex digits of a script digest, in groups of four.
String shortDigest(String sha256) {
  final s = sha256.substring(0, 16);
  return [for (var i = 0; i < 16; i += 4) s.substring(i, i + 4)].join(' ');
}

/// Lines of a script text as the contract counts them (a final newline does
/// not start another line).
int lineCount(String text) {
  if (text.isEmpty) return 0;
  final n = '\n'.allMatches(text).length;
  return text.endsWith('\n') ? n : n + 1;
}

/// Whether the phone's clock looks wrong: `created` over two minutes ahead.
bool clockSkewed(StepUpRequest r, DateTime now) => r.createdAt.isAfter(now.add(const Duration(minutes: 2)));
