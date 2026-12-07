// Key bar of the terminal view, Termux style: two rows with esc, tab, the
// modifiers (ctrl, alt, altgr), home / end, `~`, arrows, page up / down, `|`
// and enter.
// A modifier applies to the next key: one of the bar or a character typed
// on the phone's keyboard.

import 'package:material_ui/material_ui.dart';
import 'package:xterm/xterm.dart' show TerminalKey;

import '../theme.dart';

/// Modifier keys of the bar.
enum TermModifier { ctrl, alt, altGr }

/// State of one modifier: off, armed for the next key, or locked until
/// tapped again (long press).
enum ModState { off, armed, locked }

class TermKey {
  const TermKey(this.label, this.semantic, this.name, {this.key, this.modifier, this.text});
  final String label; // shown on the key
  final String semantic; // Spanish accessibility label
  final String name; // abstract key name (agentd act names)

  /// The xterm key it sends (so the terminal's cursor / keypad modes apply).
  final TerminalKey? key;

  /// Set for ctrl / alt / altgr: a modifier, not a key.
  final TermModifier? modifier;

  /// A character typed as is (`~`, `|`): hard to reach on a phone keyboard.
  final String? text;
}

const terminalKeyRows = [
  [
    TermKey('esc', 'Escape', 'esc', key: TerminalKey.escape),
    TermKey('tab', 'Tabulador', 'tab', key: TerminalKey.tab),
    TermKey('ctrl', 'Control', 'ctrl', modifier: TermModifier.ctrl),
    TermKey('alt', 'Alt', 'alt', modifier: TermModifier.alt),
    TermKey('altgr', 'Alt Gr', 'altgr', modifier: TermModifier.altGr),
    TermKey('home', 'Inicio', 'home', key: TerminalKey.home),
    TermKey('end', 'Fin', 'end', key: TerminalKey.end),
    TermKey('~', 'Virgulilla', 'tilde', text: '~'),
  ],
  [
    TermKey('←', 'Izquierda', 'left', key: TerminalKey.arrowLeft),
    TermKey('↓', 'Abajo', 'down', key: TerminalKey.arrowDown),
    TermKey('↑', 'Arriba', 'up', key: TerminalKey.arrowUp),
    TermKey('→', 'Derecha', 'right', key: TerminalKey.arrowRight),
    TermKey('pg↑', 'Página arriba', 'pgup', key: TerminalKey.pageUp),
    TermKey('pg↓', 'Página abajo', 'pgdown', key: TerminalKey.pageDown),
    TermKey('|', 'Barra vertical', 'pipe', text: '|'),
    TermKey('⏎', 'Intro', 'enter', key: TerminalKey.enter),
  ],
];

final terminalKeys = [for (final r in terminalKeyRows) ...r];

class KeyBar extends StatelessWidget {
  const KeyBar({super.key, required this.onKey, this.onLock, this.modifiers = const {}, this.enabled = true, this.rows = terminalKeyRows});

  /// A tap: a key, or a modifier to arm / release.
  final ValueChanged<TermKey> onKey;

  /// A long press on a modifier: lock it.
  final ValueChanged<TermKey>? onLock;
  final Map<TermModifier, ModState> modifiers;
  final bool enabled;
  final List<List<TermKey>> rows;

  /// Compact keys (Termux-like) to leave the screen to the terminal: below
  /// the 44 px touch target of the rest of the app, on purpose (José,
  /// 2026-12-06); the keys are wide and spaced.
  static const keyHeight = 28.0;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      for (final (r, row) in rows.indexed) ...[
        if (r > 0) const SizedBox(height: 3),
        Row(
          children: [
            for (final (i, k) in row.indexed) ...[if (i > 0) const SizedBox(width: 4), Expanded(child: _key(k))],
          ],
        ),
      ],
    ],
  );

  Widget _key(TermKey k) {
    final state = k.modifier == null ? ModState.off : (modifiers[k.modifier] ?? ModState.off);
    final on = state != ModState.off;
    final locked = state == ModState.locked;
    return Semantics(
      container: true,
      button: true,
      enabled: enabled,
      toggled: k.modifier != null ? on : null,
      label: locked ? '${k.semantic} fijado' : k.semantic,
      excludeSemantics: true,
      child: Opacity(
        opacity: enabled ? 1 : 0.4,
        child: SizedBox(
          height: keyHeight,
          child: Material(
            color: locked ? AppColors.accent : (on ? AppColors.accentBg : AppColors.surface),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(8),
              side: BorderSide(color: on ? AppColors.accent : AppColors.border),
            ),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: enabled ? () => onKey(k) : null,
              onLongPress: enabled && k.modifier != null && onLock != null ? () => onLock!(k) : null,
              child: Center(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    k.label,
                    style: AppFonts.mono(size: 12, weight: FontWeight.w500, color: locked ? AppColors.text : (on ? AppColors.accentLight : AppColors.text)),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// AltGr layer of the Spanish (ES) keyboard: the characters a phone
/// keyboard hides behind several pages. Others pass unchanged.
const altGrEs = <String, String>{
  '1': '|',
  '2': '@',
  '3': '#',
  '4': '~',
  '5': '€',
  '6': '¬',
  'e': '€',
  'º': '\\',
  'ª': '\\',
  "'": '\\',
  '`': '[',
  '^': '[',
  '+': ']',
  '*': ']',
  '´': '{',
  '¨': '{',
  'ç': '}',
  'Ç': '}',
  '<': '|',
};

/// What a typed [data] sends with the modifiers on. Only one character is
/// modified (a phone keyboard sends one per key); longer text is passed as
/// is. Ctrl follows xterm: letters, `@` / space (NUL), `[ \ ] ^ _`, `?`
/// (DEL) and the digits 2-8; Alt prefixes ESC; AltGr uses [altGrEs].
String applyModifiers(String data, {bool ctrl = false, bool alt = false, bool altGr = false}) {
  if (data.runes.length != 1) return data;
  var c = data;
  if (altGr) c = altGrEs[c] ?? c;
  if (ctrl) c = ctrlChar(c) ?? c;
  if (alt) c = '\x1b$c';
  return c;
}

/// The control character of [c] (`c` → ETX), null when it has none.
String? ctrlChar(String c) {
  if (c.length != 1) return null;
  final u = c.codeUnitAt(0);
  if (u >= 0x61 && u <= 0x7a) return String.fromCharCode(u - 0x60); // a-z
  if (u >= 0x41 && u <= 0x5a) return String.fromCharCode(u - 0x40); // A-Z
  if (u >= 0x5b && u <= 0x5f) return String.fromCharCode(u - 0x40); // [ \ ] ^ _
  const special = {
    '@': '\x00',
    ' ': '\x00',
    '2': '\x00',
    '?': '\x7f',
    '8': '\x7f',
    '3': '\x1b',
    '4': '\x1c',
    '5': '\x1d',
    '6': '\x1e',
    '7': '\x1f',
    '/': '\x1f',
    '-': '\x1f',
  };
  return special[c];
}

/// Bytes of an abstract key name (agentd act names) for a raw PTY, in
/// normal cursor mode. Unknown names give null.
List<int>? keyBytes(String name) {
  const fixed = <String, String>{
    'enter': '\r',
    'esc': '\x1b',
    'tab': '\t',
    'shift-tab': '\x1b[Z',
    'up': '\x1b[A',
    'down': '\x1b[B',
    'right': '\x1b[C',
    'left': '\x1b[D',
    'home': '\x1b[H',
    'end': '\x1b[F',
    'pgup': '\x1b[5~',
    'pgdown': '\x1b[6~',
    'backspace': '\x7f',
    'space': ' ',
  };
  final f = fixed[name];
  if (f != null) return f.codeUnits;
  final ctrl = RegExp(r'^ctrl-([a-z])$').firstMatch(name);
  if (ctrl != null) return [ctrl.group(1)!.codeUnitAt(0) - 0x60];
  return null;
}
