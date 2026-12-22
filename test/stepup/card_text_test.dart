import 'package:agentd_app/src/stepup/card_text.dart';
import 'package:agentd_app/src/stepup/stepup.dart';
import 'package:flutter_test/flutter_test.dart';

StepUpRequest req({StepUpKind kind = StepUpKind.run, StepUpEffect effect = StepUpEffect.modify, int ttl = 900, int uses = 1}) => StepUpRequest(
      id: '0123456789abcdef01234567',
      host: 'h',
      broker: 'k',
      kind: kind,
      project: 'p',
      profile: 'aws',
      effect: effect,
      secrets: const ['s'],
      argv: const ['/bin/true'],
      cwd: '/',
      user: 'u',
      scripts: const [],
      ttlSeconds: ttl,
      uses: uses,
      declaredSession: '',
      declaredReason: '',
      nonce: '',
      created: '2026-12-22T10:00:00Z',
      expires: '2026-12-22T10:05:00Z',
    );

void main() {
  final now = DateTime(2026, 12, 22, 23, 0);

  test('run once: the contract sentence, never "runs now"', () {
    final l = durationLines(req(ttl: 900), now);
    expect(l, ['Puede ejecutarse una vez, en cualquier momento hasta las 23:15 (en 15 min). Si entonces sigue en marcha, se detiene.']);
  });

  test('run n times, destroy and over one hour; the date when not today', () {
    final l = durationLines(req(effect: StepUpEffect.destroy, ttl: 8 * 3600, uses: 3), now);
    expect(l.first, startsWith('Destruye algo. Puede ejecutarse hasta 3 veces, en cualquier momento hasta el 23/12 a las 07:00 (en 8 h).'));
    expect(l.last, 'Los ficheros que nombra la orden pueden cambiar hasta entonces.');
  });

  test('window and export', () {
    expect(durationLines(req(kind: StepUpKind.window, uses: 0, ttl: 5400), now).single, contains('hasta el 23/12 a las 00:30 (en 1 h 30 min)'));
    expect(durationLines(req(kind: StepUpKind.export), now).single, contains('no se puede recuperar'));
  });

  test('digest, lines, clock', () {
    expect(shortDigest('0123456789abcdef' * 4), '0123 4567 89ab cdef');
    expect(lineCount(''), 0);
    expect(lineCount('a'), 1);
    expect(lineCount('a\nb\n'), 2);
    expect(lineCount('a\nb'), 2);
    expect(clockSkewed(req(), DateTime.utc(2026, 12, 22, 9, 57)), isTrue);
    expect(clockSkewed(req(), DateTime.utc(2026, 12, 22, 9, 59)), isFalse);
  });
}
