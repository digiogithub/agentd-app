// Terminal view: the real PTY stream (agentd attach, zellij / tmux attach)
// rendered by xterm, with a Termux-style key bar. Everything typed, from the
// phone's keyboard or the bar, is written to the attached PTY as bytes, so
// ctrl-c and the rest always reach the program whatever is on screen.

import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:xterm/xterm.dart' show Terminal, TerminalView, TerminalTheme, TerminalStyle;

import '../../core/contracts.dart';
import '../providers.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/key_bar.dart';
import '../widgets/terminal_touch_scroll.dart';

// The terminal stays dark in both modes: agent TUIs assume a dark background.
final _d = AppPalette.dark;
final terminalTheme = TerminalTheme(
  cursor: _d.accent,
  selection: Color(0x559DB4FF),
  foreground: _d.secondary,
  background: _d.terminalBg,
  black: Color(0xFF0D1117),
  red: Color(0xFFFF7B72),
  green: _d.success,
  yellow: Color(0xFFD29922),
  blue: _d.working,
  magenta: Color(0xFFD2A8FF),
  cyan: Color(0xFF39C5CF),
  white: _d.secondary,
  brightBlack: _d.faint,
  brightRed: _d.danger,
  brightGreen: _d.successText,
  brightYellow: _d.waiting,
  brightBlue: _d.accent,
  brightMagenta: Color(0xFFE2C5FF),
  brightCyan: Color(0xFF56D4DD),
  brightWhite: _d.text,
  searchHitBackground: _d.waitingBg,
  searchHitBackgroundCurrent: _d.waiting,
  searchHitForeground: _d.text,
);

class TerminalTab extends ConsumerStatefulWidget {
  const TerminalTab({super.key, required this.session, required this.observe, this.onSize});
  final AgentSession session;

  /// Observe mode: read-only attach, nothing typed reaches the agent.
  final bool observe;
  final void Function(int cols, int rows)? onSize;

  @override
  ConsumerState<TerminalTab> createState() => _TerminalTabState();
}

class _TerminalTabState extends ConsumerState<TerminalTab> {
  late final Terminal _terminal = Terminal(maxLines: 5000, onOutput: _onTerminalOutput, onResize: _onResize);
  PtySession? _pty;
  StreamSubscription<String>? _sub;

  /// ctrl / alt / altgr from the bar: armed for the next key or locked.
  final Map<TermModifier, ModState> _mods = {};

  /// Set while a bar key is sent through the terminal (modifiers already
  /// applied by xterm).
  bool _fromBar = false;
  String? _error;
  int _generation = 0;
  Timer? _resizeTimer;
  (int, int)? _sent;

  static const _fontSize = 11.5;
  static const _lineHeight = 1.25;

  /// Coalesces view size changes (soft keyboard, rotation) before the PTY is
  /// resized: every resize makes the agent redraw its whole screen.
  static const resizeDelay = Duration(milliseconds: 200);

  @override
  void initState() {
    super.initState();
    _connect();
  }

  @override
  void didUpdateWidget(TerminalTab old) {
    super.didUpdateWidget(old);
    if (old.observe != widget.observe || old.session.key != widget.session.key) _connect();
  }

  @override
  void dispose() {
    _generation++;
    _resizeTimer?.cancel();
    _sub?.cancel();
    _pty?.close();
    super.dispose();
  }

  Future<void> _connect() async {
    final gen = ++_generation;
    final oldSub = _sub;
    final oldPty = _pty;
    _sub = null;
    _pty = null;
    unawaited(oldSub?.cancel());
    unawaited(oldPty?.close());
    try {
      final pty = await ref
          .read(sessionsRepositoryProvider)
          .terminal(widget.session, cols: _terminal.viewWidth, rows: _terminal.viewHeight, observe: widget.observe);
      if (!mounted || gen != _generation) {
        unawaited(pty.close());
        return;
      }
      _pty = pty;
      _sent = null;
      // A new attach starts with a full redraw: drop what the previous one drew.
      _terminal.write('\x1b[H\x1b[2J\x1b[3J');
      _sub = pty.stream
          .cast<List<int>>()
          .transform(const Utf8Decoder(allowMalformed: true))
          .listen(_terminal.write, onError: (Object _) => _setError('Se perdió la conexión con la terminal'));
      if (_error != null) setState(() => _error = null);
      // agentd attaches passive: in Control mode the view's size is sent now.
      _applySize();
    } catch (_) {
      _setError('No se pudo abrir la terminal');
    }
  }

  void _setError(String e) {
    if (mounted) setState(() => _error = e);
  }

  // Keystrokes from the TerminalView (hardware / soft keyboard) and the bar
  // keys sent through [Terminal.keyInput]. An armed modifier changes the
  // next typed character (ctrl + c from the phone's keyboard = ETX).
  void _onTerminalOutput(String data) {
    if (widget.observe) return;
    if (!_fromBar && _mods.values.any((m) => m != ModState.off)) {
      data = applyModifiers(data, ctrl: _on(TermModifier.ctrl), alt: _on(TermModifier.alt), altGr: _on(TermModifier.altGr));
      _releaseArmed();
    }
    _send(data);
  }

  void _send(String data) => _pty?.add(utf8.encode(data));

  bool _on(TermModifier m) => (_mods[m] ?? ModState.off) != ModState.off;

  /// After a key: armed modifiers go off, locked ones stay.
  void _releaseArmed() {
    if (!_mods.values.contains(ModState.armed)) return;
    setState(() => _mods.removeWhere((_, v) => v == ModState.armed));
  }

  // Control mode: the PTY follows this view (the daemon gives the session the
  // size of its most recently active client and restores the profile size
  // when the last one detaches). Observe never resizes.
  void _onResize(int cols, int rows, int pw, int ph) {
    widget.onSize?.call(cols, rows);
    if (widget.observe) return;
    _resizeTimer?.cancel();
    _resizeTimer = Timer(resizeDelay, _applySize);
  }

  void _applySize() {
    final pty = _pty;
    final size = (_terminal.viewWidth, _terminal.viewHeight);
    if (widget.observe || pty == null || size == _sent || size.$1 < 10 || size.$2 < 3) return;
    _sent = size;
    pty.resize(size.$1, size.$2);
  }

  void _onKey(TermKey k) {
    if (widget.observe) return;
    final m = k.modifier;
    if (m != null) {
      setState(() => _on(m) ? _mods.remove(m) : _mods[m] = ModState.armed);
      return;
    }
    final ctrl = _on(TermModifier.ctrl);
    final alt = _on(TermModifier.alt);
    final altGr = _on(TermModifier.altGr);
    _releaseArmed();
    final text = k.text;
    if (text != null) return _send(applyModifiers(text, ctrl: ctrl, alt: alt, altGr: altGr));
    // Through the terminal: it knows the program's cursor and keypad modes.
    _fromBar = true;
    try {
      final key = k.key;
      if (key == null || !_terminal.keyInput(key, ctrl: ctrl, alt: alt)) {
        final b = keyBytes(k.name);
        if (b != null) _send('${alt ? '\x1b' : ''}${String.fromCharCodes(b)}');
      }
    } finally {
      _fromBar = false;
    }
  }

  void _onLock(TermKey k) {
    final m = k.modifier;
    if (widget.observe || m == null) return;
    setState(() => _mods[m] = ModState.locked);
  }

  @override
  Widget build(BuildContext context) {
    final control = !widget.observe;
    final showBar = ref.watch(settingsProvider.select((s) => s.terminalKeyBar));
    return Column(
      children: [
        Expanded(
          child: Stack(
            children: [
              Positioned.fill(child: _screen()),
              if (!showBar) Positioned(right: 6, bottom: 6, child: _barToggle(show: true, size: 36)),
            ],
          ),
        ),
        if (showBar)
          Container(
            padding: const EdgeInsets.fromLTRB(8, 4, 6, 4),
            decoration: BoxDecoration(
              color: AppColors.navBg,
              border: Border(top: BorderSide(color: AppColors.divider)),
            ),
            child: Row(
              children: [
                Expanded(
                  child: KeyBar(onKey: _onKey, onLock: _onLock, modifiers: _mods, enabled: control),
                ),
                const SizedBox(width: 4),
                _barToggle(show: false, size: KeyBar.keyHeight * 2 + 3),
              ],
            ),
          ),
      ],
    );
  }

  void _setBar(bool show) => ref.read(settingsProvider.notifier).update((s) => s.copyWith(terminalKeyBar: show));

  /// Shows / hides the key bar (kept in the settings).
  Widget _barToggle({required bool show, required double size}) => Semantics(
    container: true,
    button: true,
    label: show ? 'Mostrar teclas' : 'Ocultar teclas',
    excludeSemantics: true,
    child: SizedBox(
      width: show ? size : 30,
      height: size,
      child: Material(
        color: show ? AppColors.navBg.withValues(alpha: 0.85) : Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(8),
          side: show ? BorderSide(color: AppColors.border) : BorderSide.none,
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => _setBar(show),
          child: Icon(show ? Icons.keyboard_arrow_up : Icons.keyboard_arrow_down, size: 20, color: AppColors.muted),
        ),
      ),
    ),
  );

  Widget _screen() => Container(
    color: AppColors.terminalBg,
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
    child: _error != null
        ? Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(_error!, style: AppText.body.copyWith(color: AppColors.danger)),
                const SizedBox(height: 12),
                AppButton(label: 'Reintentar', style: AppButtonStyle.outline, onPressed: _connect),
              ],
            ),
          )
        : Semantics(
            label: 'Terminal de la sesión',
            child: TerminalTouchScroll(
              terminal: _terminal,
              lineHeight: MediaQuery.textScalerOf(context).scale(_fontSize) * _lineHeight,
              enabled: !widget.observe,
              child: TerminalView(
                _terminal,
                theme: terminalTheme,
                textStyle: TerminalStyle(fontSize: _fontSize, height: _lineHeight, fontFamily: AppFonts.monoFamily),
                readOnly: widget.observe,
                keyboardAppearance: Brightness.dark,
              ),
            ),
          ),
  );
}
