# agentd-app — plan

Mobile Flutter client (Android and iOS only) that joins what Moshi, Alma and agentd do:
one inbox of coding agents across hosts, chat view, terminal, approvals, agent mailbox,
and host provisioning over SSH (agentd sessions also through agentd-relay). Design (validated mockups):
https://claude.ai/artifact/T3omboYBBsufo6zJHQpZdP. Background analysis:
`/www/MCP/herdr-movil/{moshi-hook,alma-desktop,ideas-agentd}.md`.

## Architecture decisions

- **Mobile only.** Android + iOS. The Linux/macOS targets were removed (decision by José,
  2026-11-15): the desktop app is a separate native Go program built in the agentd repo.
  Do not add desktop platform folders or desktop-only code paths here.

- **SSH is the main transport.** No gateway, no tokens, no open ports.
  `dartssh2` (pure Dart). Ed25519 key generated on the device, kept in
  `flutter_secure_storage`; host key trust on first use (SHA256 fingerprint shown).
- **agentd**: the app opens `direct-streamlocal@openssh.com` to the daemon socket
  (`$XDG_RUNTIME_DIR/agentd/agentd.sock`, fallback `/tmp/agentd-$UID/agentd.sock`) and speaks
  the daemon wire protocol (newline JSON ops, binary attach frames; see agentd `AGENTS.md`
  "Wire protocol" and `internal/proto`). The daemon sees the sshd child as `human:<user>`
  (uid check + ancestry), so every human op works: `ls`, `view`, `act`, `subscribe`, `send`,
  `inbox`, `queue`, `run`, `attach`. If the socket cannot be opened, fall back to the `agentd`
  CLI with `--json` over exec.
- **zellij / tmux**: detection and listing over exec (`zellij list-sessions -n`,
  `tmux list-sessions -F`), terminal = PTY running `zellij attach` / `tmux attach`. No chat view
  (screen only) for them.
- **Provisioning**: detect (one script, sectioned output), install agentd from the GitHub release
  (`digiogithub/agentd`, checksum verified), `systemctl --user enable --now agentd`,
  optional `[herdr] listen`, `agentd mcp install`, CLIs via npm/release. Every command is shown
  before it runs.
- State: `flutter_riverpod`. Terminal widget: `xterm`. Fonts: `google_fonts` (Inter, JetBrains Mono).
- Flutter 3.50: material is `package:material_ui/material_ui.dart`.

## Layers (`lib/src/`)

Cross-layer API: `core/contracts.dart` only.

| Folder | Owner phase | Content |
|---|---|---|
| `core/` | P0 | contracts, ids |
| `transport/` | P1-A | `SshRemoteShell implements RemoteShell`, key store, host key store, connection pool |
| `relay/` | R | agentd-relay client: Noise IK/IKpsk2 (`noise.dart`), stream mux (`mux.dart`), WebSocket (`msg_conn.dart`), invite + payloads (`wire.dart`), pair/connect/dialer (`client.dart`) |
| `agentd/` | P1-B | wire codec, `AgentdClient` (ops), event subscription, attach frames, model mapping to contracts |
| `mux/` | P1-C | zellij and tmux adapters over `RemoteShell` |
| `provision/` | P1-C | `ProvisionService` implementation, detect script + parser |
| `ui/` | P1-D | theme, screens, widgets, fakes (`ui/fakes/`) |
| `data/` | P2 | real repositories wiring transport + agentd + mux + provision (`AppData.create`), the board repository |

## Phases

- [x] P0 scaffold: project, deps, contracts, plan.
- [x] P1 (parallel): A transport, B agentd client, C mux + provision, D UI on fakes. Each with
  unit/widget tests, `dart analyze` clean.
- [x] P2 integration: `data/` repositories, Riverpod providers, app boots on real repos, fake
  mode flag for demos (`--dart-define=AGENTD_APP_FAKE=true`).
- [ ] P3 field test against a real host (agentd + zellij), Android and iOS builds.
- [x] R relay transport (agentd plan phase 5): Dart Noise + mux + WebSocket, pairing by invite
  link, relay hosts in the inbox, scope-aware UI. See "Relay transport" below.

## Integration (P2) notes

- Contracts added in P2: `HostsRepository.shell` / `enrollWithPassword`, `HostKeyPrompts`
  (TOFU channel between the SSH layer and the UI dialog), `PendingInteraction.kind/detail`,
  `SessionOption.kind/checked`, `SessionSource.shell`, `SessionsRepository.projects`,
  `ChatItem.meta`, `ProvisionEvent.skipped`, `PlannedStep` + `ProvisionService.planSteps`.
- `data/hosts_repository.dart`: hosts in shared_preferences (`agentd.hosts.v1`), secrets only in
  the secure store, one pooled SSH connection per host, detect after connect, reconnect with
  backoff after a lost connection. Password auth is a one-time bootstrap: the app's ed25519
  public key is appended to `~/.ssh/authorized_keys` (idempotent, 0700/0600) and the host is
  saved as `generatedKey`; the password is never stored.
- `data/sessions_repository.dart`: per host one `subscribe` stream (snapshot + events); views
  fetched on demand (`view` with `since_revision`), short views for waiting sessions so the inbox
  cards have their classified question; zellij/tmux polled every 5 s while the list is watched;
  SSH login shells (`SessionSource.shell`) kept in memory with a replay buffer, listed while their
  PTY is open. agentd attach is `passive` with 2000 lines of history.
- `data/mail_repository.dart`: own inbox + peek (`inbox as`) at every session mailbox + work
  queue items, polled every 5 s with `since_digest`.
- Pending kinds (`agentd/mapping.dart` `classifyPending`): the daemon reports no kind for screen
  dialogs, so the app derives permission / plan / question from the dialog text and labels
  (Claude Code tool headers, Codex `$ cmd` lines, "don't ask again", "keep planning"); an OSC 7501
  `program_status.kind` wins when the session reports one.

- [x] Panel (agentd AGED-US-0046, epic AGED-EP-0007): work dashboard tab. See "Panel" below.

## Rules

- English for code, comments, identifiers. UI copy in Spanish (l10n later).
- No real agent CLIs (claude, codex, pando) in automated tests.
- Never log keys, passwords or prompt text.

## Dictation

Chat composer dictation (`lib/src/ui/widgets/dictation/`): `DictationService` (speech_to_text behind an interface, overridable through `dictationServiceProvider`), `DictationButton` (tap = start/stop, long-press = cancel; partial text is spliced live at the cursor by the pure `DictationSplice`), language from the "Dictado" setting (`dictationLocaleProvider`, kept in shared_preferences; automatic = device locale if the recognizer supports it, else `es_ES`). Transcribed text is never logged. Android needs Google speech services (RecognitionService); iOS Speech needs a real device.

## Images

Composer layout (1.13.0, 2026-11-27): unfocused, the buttons sit around the input (attach, input with
the dictation button inside, stop, send); with the focus they move to a bar below the input
(attach, dictation | stop, send) and the input takes the whole width (up to 8 lines). The field and
the dictation button keep GlobalKeys, so text and a running dictation survive the move. Stop
(`stop-button`, Esc through `act interrupt`) shows while the agent is working. The attach button is
always shown. Uploads go through the daemon when its `info.features` has `upload` (agentd 0.12+,
contract from the agentd agent, msg #1640, 2026-11-27: op `upload {name, ext, data base64}` ->
`{path, size}`, 1..6,000,000 bytes, png/jpg/jpeg/webp/gif, file in the daemon's state dir, relay scope operate+),
on SSH and relay hosts alike; otherwise over the SSH shell as before. A relay host whose daemon lacks
the feature says that it needs agentd 0.12 (`SessionsRepository.canUploadImages`, info cached 30 s).

The composer's "+" attaches up to 6 images (`widgets/attachments/`): gallery (multiple) or camera through `image_picker` (scaled to 2048 px, quality 85) behind `AttachmentSource` (`attachmentSourceProvider`, faked in tests). Tapping a thumbnail opens `screens/image_editor_screen.dart` on the ORIGINAL image: pen, arrow, rectangle, text, 5 colors, thin/thick stroke, undo/redo/clear. Marks live in image space (`ui/annotate/annotation_model.dart`, pure Dart; painter in `annotation_painter.dart`), so "Listo" flattens them to a full-resolution PNG (`renderAnnotatedPng`); the model is kept per attachment to reopen the editor. On send each image is uploaded with `SessionsRepository.uploadImage` (`RemoteShell.writeFile`: SFTP, falling back to `base64 -d`/`-D` over exec) to `${XDG_CACHE_HOME:-$HOME/.cache}/agentd-app/uploads/<session>/<yyyyMMdd-HHmmss>-<n>.<ext>` (dir 0700, file 0600), then ONE prompt is sent: the text, a blank line and one absolute path per line (`composePrompt`). On failure attachments and text stay (uploaded paths are reused on retry). Remote files are not deleted by the app yet (the cache dir can be cleaned by hand). Chat tab only: agentd sessions.

## Theme

Dark, light and system (`ThemeChoice` in Ajustes > Apariencia). `ui/theme.dart`: `AppPalette` (const `dark` = the mockup values, `light`; `AppPalette.resolve(choice, platformBrightness)`), and `AppColors.x` are static getters over `AppColors.palette`, so call sites stay `AppColors.x` but cannot be `const`. The root `AgentdApp` sets the palette (on first build, on a setting change and on `didChangePlatformBrightness`), builds `ThemeData` from it, sets the system bar style, and after a change marks every element dirty so the whole tree repaints without losing state or routes. Never cache colors or TextStyles in `static final`/top-level variables: use getters. Color schemes (1.13.0, 2026-11-27): Ajustes > Apariencia keeps the mode (Oscuro / Claro / Sistema) and adds "Esquema oscuro" (`DarkScheme`: Predeterminado, Moka = Catppuccin Mocha, AMOLED negro, Solarizado oscuro, Nord, Gruvbox, Dracula) and "Esquema claro" (`LightScheme`: Predeterminado, Crema, Latte = Catppuccin Latte, Solarizado claro); "Sistema" switches between the two chosen schemes. Each scheme is `AppPalette.scheme(...)`: 17 colors from the published palette, the tinted state backgrounds and borders mixed from them (`static final`, resolved by `AppPalette.ofDark` / `ofLight`). Latte and Solarized light text is a step darker than the originals: `theme_test.dart` checks WCAG contrast for every scheme (text >= 7, secondary and muted >= 4.5, accent >= 3). Not themed: the terminal (xterm `terminalTheme` and `terminalBg` stay dark in both modes), the annotation mark colors (`AnnotationColors`), and the Android/iOS launch screens. Tests: `test/ui/theme_test.dart`.

## Chat tables, links and send errors

`ui/chat/table_parser.dart` (pure Dart): `parseChatSegments(text)` splits an agent item into text and table segments. It handles Claude Code box-drawing tables (light, heavy, double, rounded; indentation and a `⏺` prefix tolerated; column bounds from `┬┼` positions; cell fragments of one row joined with a space; header = first row when an inner separator follows; without separators between body rows a line with an empty first cell continues the previous row) and markdown pipe tables (separator row required). Inconsistent column counts = no table: the lines stay plain text. `chat_table_view.dart` renders a table (bold header on `raised`, palette borders, columns 80..260 wide, horizontal scroll, long-press a cell or "Copiar tabla" copies). `links.dart`: `findUrls` (http/https, trailing punctuation trimmed unless parens balance) and `urlLauncherProvider` (url_launcher, `LaunchMode.externalApplication`; overridden in tests); `linkified_text.dart` renders `code` + links for user and agent text. Android `<queries>` has a VIEW/https intent and iOS `LSApplicationQueriesSchemes` has `https`. Send failures map `AgentdError.code` to a Spanish toast (`sendErrorMessage` in `chat_tab.dart`). Tests: `test/ui/chat/`.

## Chat selection, tool grouping and code blocks

Same rules as agentd-desktop AGED-US-0051 (agentd commit `17215a3`, `internal/desktopui/app/session/chat.go`
`Items`); its two tests are ported in `test/agentd/mapping_test.dart`. Added on 2026-11-23, version 1.4.0.
No daemon contract change: the app reads one more optional field.

- **Selection**: `ChatTab` wraps the chat `ListView` in a `SelectionArea`: long-press selects, handles
  extend across paragraphs and entries, the platform toolbar copies. The question card and the copy
  button of a code block are `SelectionContainer.disabled`. With a selection up, the first tap only
  dismisses it. A table cell keeps its own long-press (copy the cell). Entries scrolled far out of
  the list are not part of a selection (the list builds lazily). The composer is a plain `TextField`:
  paste always worked.
- **Code block as text** (2026-11-25, version 1.8.0, same behaviour as agentd-desktop): the detection
  sometimes takes prose for code (no wrap, unreadable), so `ChatCodeBlock` has a second button
  (both buttons on a bar above the block since 2026-11-26, version 1.11.6, so the text uses the full width),
  "Mostrar como texto" / "Mostrar como código". Text mode (`chat/code_text.dart` `codeAsProse`):
  indentation trimmed, consecutive lines joined with a space, a list item (`- `, `* `, `• `, `1. `)
  on its own line, a blank line = paragraph break; rendered in the chat font with links, no markup
  (backticks stay). Copy always copies the original block. The choice lives in memory in
  `_ChatTabState` (`CodeBlockModes`), keyed by the block's first two lines (`codeBlockKey`) so it
  survives view refreshes and streaming; it is not persisted. Client only, no wire change.
- **Ocultar herramientas** (2026-12-15, version 1.27.0, same behaviour as agentd-desktop 848583b,
  asked by José): setting `AppSettings.chatHideTools` (JSON `chatHideTools`, default false = all
  shown), in Ajustes > Vista chat. The session's "Más acciones" has a checkable "Mostrar
  herramientas" for agentd chats (also on view-only relay devices): `_SessionScreenState._showTools`,
  memory only, null follows the setting. Hidden roles (`chatItemHidden`): tool, reasoning, system;
  user prompts and agent prose (code blocks included) always show, for transcript and screen items
  alike. While the session is working and the chat ends with hidden entries, one muted row with a
  spinner shows the title of the last hidden tool call of that tail, or "Trabajando…"
  (`hiddenWorkTitle`). Entries are keyed by transcript id or original index, and the open
  tool/reasoning cards live in `_ChatTabState._openCards`, so toggling keeps them open. Client only.
- **Wire**: `AgentdViewLine.code` (JSON `code: true`, view `markup: true`, agentd 0.8.2 or later;
  absent = false, so older daemons give no code blocks). A code line has no `md`.
- **Parser** (`agentd/mapping.dart` `chatItemsFromLines`):
  - Tool header: a bullet line whose `md` starts with a bold run followed by `(` or by nothing
    (`_boldCall`: `**Bash**(go test`, `**Read**`, `**agentd - agentd\_inbox (MCP)**(all: true)`).
    Fallback without `md`: `Name(args` (closing parenthesis optional) and the codex verbs. A code
    line is never a header.
  - Under a tool header, indented lines continue the call until the output mark (`⎿`, codex `└`);
    from there they are output. Blank lines do not end the item; only a line at the left margin
    does. `ChatItem.title` = tool name, `text` = call arguments then output, `meta` = first output
    line.
  - Output that lost its indentation (1.13.3, agentd `internal/chat` FromLines parity): a line at
    the left margin without a bullet, right under a tool item, is that tool's output when the harness
    marks its prose (a pre-pass finds a bullet line that is not a call header) or while the session is
    working; else it starts agent prose. A blank line inside the output is kept once. While working,
    the last item, when it is a tool call without an outcome, is `ChatItem.running` (spinner instead of
    the icon). A line that is only a prompt marker (the empty input box) is dropped.
  - Indented lines after a prompt marker belong to that user item.
  - A turn end note (`✻ Brewed for 8s`, `_turnEnd`) is a system item.
  - A run of code lines becomes one block between `kChatCodeFence` lines (four backticks, in
    `core/contracts.dart`) inside the agent item: text minus the bullet, or minus at most two
    leading spaces. A blank line followed by code stays in the block; a non-code line right under
    code (a lone `}`) belongs to it; a blank line followed by prose closes it.
- **Op chat** (1.14.0, agentd 0.14+, `info.features` "chat"): the open session's feed asks `chat {name,
  limit: 120}` after a view that changed, at most once per `PowerTuning.chatInterval` (2 / 4 / 8 s by
  battery saver level; a later request picks up what changed meanwhile, even with the view unchanged:
  an answer of 500 entries weighs ~430 KB). With agentd 0.14.1 or later (`info.version`; no feature flag) the
  request is conditional and incremental (1.15.0): `since_digest` (the last answer's `digest`;
  `not_modified` keeps the entries), `after` (`chatAfter`: the last entry with an id before the first
  running or live one; a `partial` answer replaces what follows it, `mergeChat`) and `output_max:
  2048` (tool output keeps its tail, the call its head, `truncated`). Opening a cut card fetches it
  whole (`chat {name, id}`, `SessionsRepository.fullChatItem`). A daemon that still answers
  `invalid ... unknown field` is remembered and gets plain requests and shows its entries instead of grouping the view
  lines (`chatItemsFromChat`). The daemon reads the Claude Code / Codex transcript file when it can
  (tool output always in its call, agent CommonMark whose fences become `kChatCodeFence`, reasoning
  as `ChatRole.reasoning`, a folded card) and else groups the screen with the rules above. Stable
  `ChatItem.id`s key the widgets, so a card stays open across refreshes. A failed chat request keeps
  the last entries; a daemon without the feature keeps the local grouping. The pending question,
  status and input still come from the view.
- **Rendering**: `parseChatSegments` yields `CodeSegment` (also for a block still open); `ChatCodeBlock`
  (`ui/chat/chat_table_view.dart`) draws it monospace, no markup, horizontal scroll, `Copiar código`.

## Projects, terminal only, folder browser, terminate

Spec: `agentd/docs/plans/agentd/workspace-ux_plan.md` (same behaviour on the desktop client).

- **Agents by project**: toggle `Proyecto | Estado` (`AppSettings.agentsGrouping`, JSON key `agentsGrouping`, default project; old stored settings parse to the default). `format.dart` `groupByProject`: key = host + `cwd` (else the project name, else `Sin proyecto`); label = path with the home shown as `~` (`shortPath`, guessed from `/home/<u>`, `/Users/<u>`, `/root`; agentd alias names are not used for labels). Order inside a group: needs answer, working, rest by last update; groups by attention then recent activity. Header: label, host name when more than one host, count, attention badge and `+` (New session with host and project prefilled: `NewSessionScreen(hostId, project)`).
- **New session**: `Abrir: Agente | Solo terminal` (`OpenKind`); the old `bash` agent tile is gone. Terminal only passes `harness: kShellHarness` to `SessionsRepository.launch`: agentd `run {target, harness: "shell", cmd: ["sh","-c",'exec "${SHELL:-sh}" -l'], profile: "default"}` (profile `shell` if the daemon has one; name `shell@<label>`), zellij/tmux a pane/window with no command (adapters accept an empty command), SSH `cd` + login shell. Project field: alias chips, `+ Carpeta…` (free text) and `Explorar…`.
- **Folder browser**: `SessionsRepository.listDir(hostId, path, {hidden})` runs one POSIX sh script (`data/list_dir.dart`, path single-quoted, NUL separated output, flag 1/0 for readable+traversable, cap 2000, exit 3 = `No existe`, 4 = `Sin permiso`) over the host shell; the parser is pure Dart. `screens/folder_browser_screen.dart` is a full-screen route (breadcrumb up to `/`, Inicio, Subir, Mostrar ocultas, greyed locked folders, `Usar esta carpeta`). Tests run the script under real `sh` (`test/data/list_dir_test.dart`).
- **Terminate**: `SessionsRepository.terminate(s)`: agentd `kill KILL`, poll `ls` until exited (5 s), `rm` (exited: only `rm`); zellij `kill-session` + `delete-session --force`; tmux `kill-session`; SSH shell closes its PTY. UI (`ui/terminate.dart`): `Terminar` in the session screen menu and long-press on a list row, confirm dialog, then back to the list.

## Terminal key bar (Termux style)

Added on 2026-12-06, version 1.23.0, asked by José. `ui/widgets/key_bar.dart` + `ui/screens/terminal_tab.dart`.

- Two rows: `esc tab ctrl alt altgr home end ~` and `← ↓ ↑ → pg↑ pg↓ | ⏎`. No line input and no
  Interrumpir in the terminal (Interrumpir stays in the session's "Más acciones"): tapping the
  terminal opens the phone's keyboard, which types straight into it.
- Everything typed (keyboard or bar) is written to the attached PTY as bytes, for every source,
  agentd included. Decision: the daemon's `keys` op could refuse while the agent's input had
  text ("No se pudieron enviar las teclas"); a terminal must always deliver ctrl-c. Bar keys go
  through xterm's `Terminal.keyInput` so cursor / keypad modes and modifiers (ctrl+→ =
  `ESC[1;5C`) follow the program; `keyBytes` is the fallback.
- Modifiers: tap = armed for the next key (bar key or typed character), tap again = off, long
  press = locked until tapped. A typed character is changed by `applyModifiers`: ctrl as xterm
  (letters, `@`/space, `[ \ ] ^ _`, `?`, digits 2-8), alt = ESC prefix, altgr = Spanish keyboard
  AltGr layer (`altGrEs`: `| @ # ~ € ¬ \ [ ] { }`). Assumption: AltGr means the ES layout's third
  level, not ctrl+alt.
- Compact (1.24.0): 28 px keys, 4 px bar padding, no hint line. A down arrow at the bar's right
  hides it, a translucent up arrow over the terminal's corner shows it; kept in
  `AppSettings.terminalKeyBar` (JSON `terminalKeyBar`, default true).
- `~` and `|` keys (1.25.0, 2026-12-07): the characters a phone keyboard hides deepest; typed
  as text (`TermKey.text`), so armed modifiers apply (alt + `|` = `ESC |`).

## Broadcast prompt (selection mode of the Agents list)

Same feature as agentd-desktop AGED-US-0050 (agentd `docs/plans/agentd/broadcast-prompt_plan.md`).
Client only: no contract, wire or daemon change. Added on 2026-11-22, version 1.3.0.

- State lives in `_AgentsScreenState` (`ui/screens/agents_screen.dart`): `_selecting`, `_picked`
  (session keys), `_draft`, `_sending`, `_sendError`. Leaving the mode clears the selection.
- Selectable (`_pickBlock` returns null): agentd source, status not `exited` / `starting`,
  `HostConfig.canOperate`. Other rows render as a disabled `PickRow` (`ui/widgets/session_card.dart`)
  with the reason.
- Quick picks (`pick-all`, `pick-host:<id>`, `pick-none`) work on the sessions shown, so the
  filter chips and the search apply. Host picks appear with two or more hosts.
- `_sendAll`: `SessionsRepository.prompt` per target with `Future.wait` (parallel). The
  repository already forces only while the session is `working` and sends no `revision`.
  Delivered sessions are unselected and counted in a toast; refused ones stay selected and are
  named in the bar with the cause of the first refusal (`sendErrorMessage`). All delivered =
  draft cleared (when unchanged) and mode off.
- Mobile layout: the composer is a bar docked under the list and replaces the `Nueva sesión`
  FAB while the mode is on; the quick picks are a horizontally scrolling row under the filters.
- Tests: `test/ui/broadcast_prompt_test.dart` (`FakeSessionsRepository.promptErrors` fails
  single sessions).

## Relay transport (agentd-relay)

Protocol v1 and design live in agentd: `docs/plans/agentd/relay_plan.md` (normative) and
`docs/design/relay-transport.md`; the Go reference is `internal/relaywire` + `internal/relayclient`.

- **Crypto**: package `cryptography` 2.9.0, its synchronous pure-Dart primitives (X25519,
  ChaCha20-Poly1305, SHA-256; HMAC/HKDF written on top per the Noise spec). `IkHandshake` does
  both roles (the responder is used by tests); psk placement 2 mixes every `e` into the chaining
  key. Nonce = 4 zero bytes + 64-bit little-endian counter. `test/relay/noise_vectors_test.dart`
  reproduces the Go vectors byte for byte (msg1, msg2, one transport message each way, initiator
  and responder, IK and IKpsk2).
- **Mux** (`RelayMux`, `RelayStream implements ByteChannel`): odd stream ids from 1, DATA <= 32
  KiB, 256 KiB window per direction, CREDIT granted once the listener consumed >= 64 KiB (a paused
  subscription holds credit back), a window overflow by the peer breaks the tunnel. `close()` sends
  bytes still waiting for credit first, then CLOSE. `AgentdClient` runs on these streams unchanged
  (ops, subscribe, attach).
- **WebSocket**: dart:io `WebSocket.connect(<relay>/v1/connect?route=…, protocols:
  ['agentd-relay.v1'])`, ping every 25 s, binary messages <= 70 KiB. Close codes 4404 host offline,
  4504 host did not answer, 4429 rate limited, 4503 too many tunnels (`RelayFailure`; Spanish text
  in `describeRelayError`).
- **Model**: `HostConfig.transport` (`ssh` | `relay`) + `RelayHostInfo` (relay URL, route, pinned
  host key, device id, scope, sessions, kind, label; JSON in the same `agentd.hosts.v1` list).
  `canOperate` / `canLaunch` / `canAdmin` / `hasShell` drive the UI. Contract additions: `HostsRepository.pairRelay`
  (+ `RelayPairPhase`) and `agentdChannel`.
- **Keys**: one X25519 device key per paired host (decision: revoking or removing one host never
  touches another, and hosts cannot correlate the phone across them), secure store slot
  `agentd.relay.key.<keyId>`; the invite code is used once and never stored.
- **Data**: `SshHostsRepository` keeps one `RelayDialer` (tunnel) per relay host; a new tunnel
  marks the host online with `relayCapabilities` (agentd only, socket `relay`) and refreshes the
  scope from the Welcome (a downgrade on the host shows up at the next connect); a dropped tunnel
  marks it offline and reconnects with the usual backoff; `reconnectAll` pings the live tunnel.
  `shell()` throws `NoShellOverRelay`. `AgentdClients` dials `agentdChannel` for relay hosts. The
  mail poller treats `forbidden` queue / mailbox ops as empty (queues are never exposed over the
  relay; guests have no mailbox). Launch over the relay: harness from the host's profiles (no
  cmd), target = alias or absolute path; "Solo terminal" = `run {target, harness: "shell"}` with no
  cmd when `info.features` has `run_shell` (the daemon runs `$SHELL -l`, name `shell@<label>`,
  numbered on `exists`), else the segment is disabled.
- **Launch and Terminar over the relay** (1.22.0, 2026-12-06, agentd brief #2947, approved by José
  in #2950): `HostConfig.canLaunch` = SSH, or an owner relay device (kind != guest) with operate or
  admin; it gates Nueva sesión, "+" on project groups, Terminar (session screen, agents list), and
  Android Auto / voice launches (snapshot key `canLaunch`). `canAdmin` stays for devices, labels,
  docs and config. Daemons older than the rule answer `forbidden` below admin: the error is shown,
  no extra gating. `SessionsRepository.launchSupport(hostId)` (`LaunchSupport`) exposes
  `info.harness_bins` (`{name, available}`, `path` omitted over the relay) and the `run_shell`
  feature; `launchSupportProvider`. Agent tiles: for agentd launches (and always over the relay)
  a reported entry wins: available = "instalado" (version from the shell detection if any), not
  available = "no encontrado en el host" on relay (no provisioning, Lanzar disabled) or
  "Instalar…" on SSH; not reported = "en el host" on relay, the shell detection on SSH.
  Failed shell detection (1.28.1, 2026-12-17, same rules as agentd-desktop): the host keeps
  `HostCapabilities(detected: false)` (tools unknown, not missing; the host row reads
  "SSH · sin detectar") and the next connect detects again. Nueva sesión then: target agentd is
  available when the daemon answers (`info.harness_bins` loaded) even without detected agentd;
  agent tiles on any target fall back to the daemon's lookup (same machine), and with neither they
  read "sin detectar" (launchable, never "Instalar…"); opening it on such an online SSH host runs
  the detection once in the background (`connect`), the hosts stream redraws the screen.
- **UI**: Añadir host has `SSH | Invitación relay` (paste, device name, "Aprueba en el host" while
  the host waits); `agentd://relay` links open it (app_links; Android intent filter, iOS URL scheme;
  Flutter's route deep linking is off). Hosts list: `relay` + scope tags, offline reason. Session
  screen / agents list / new session hide what the scope forbids (`hostConfigProvider`).
- **Invite text** (2026-11-24): `relayLinkCandidates` (`core/contracts.dart`) finds the link in
  pasted or scanned text: text around it (`Link:  agentd://...`), an upper-case scheme, and
  terminal line wraps (the following lines that hold only link characters are joined; the first
  line alone is the second candidate). `RelayInvite.parse` validates the candidates in order, so
  the fixed-length fields (route, keys, invite id) decide. The invite field is multi-line so a
  system paste keeps the line breaks. Bug fixed: the form refused anything that did not start with
  `agentd://relay?`, which is what a line copied from `agentd relay invite` (`Link:  ...`) is.
- **Pairing errors**: a failed pairing is an inline box (`relay-pair-error`, reason +
  `pairErrorHint`) and the button becomes "Reintentar"; the link stays in the field. A host that
  is not linked to the relay answers at once (the relay closes the tunnel with 4404 =
  `RelayFailure.hostOffline`); the relay dial and the handshake have 15 s and 20 s timeouts.
- **Tests**: vectors, mux (window, credit, close, limits, tunnel drop), invite parser, client
  against an in-memory fake host that follows the protocol (`test/relay/fake_host.dart`), a
  loopback WebSocket server, the repository (`test/data/relay_hosts_test.dart`), UI
  (`test/ui/relay_ui_test.dart`). `AGENTD_RELAY_TEST_INVITE` runs a live test against a real relay
  + daemon (done on 2026-11-19 against the Go `agentd-relay` and daemon from the agentd working
  tree: pair, ping, run, ls, attach observe, kill, rm all passed).
- **QR scan** (2026-11-24): "Escanear QR" in both forms of Añadir host opens
  `screens/qr_scan_screen.dart` (`mobile_scanner`, QR format only). The screen ignores codes that
  hold no `agentd://relay` link (it says so) and pops with the text of the first invite; the form
  puts it in the invite field, so it follows the path of a pasted link (`relayLinkCandidates` +
  `RelayInvite.parse`) and the user still confirms the device name before "Emparejar". The scanner
  is behind `qrScannerProvider` (tests override it; `QrScanScreen.preview` replaces the camera).
  Camera failures (permission denied, no camera) are a Spanish text that offers the paste. Android:
  `CAMERA` permission, camera feature not required, bundled ML Kit model (no Play Services download,
  a few MB more); iOS: `NSCameraUsageDescription`. The scanned text is a secret: never logged.

## App lock (Ajustes > Seguridad > Bloqueo de la app)

2026-12-05, version 1.21.0. The app gives shell access to the user's computers, so a PIN (and
biometrics) gate its UI.

- **Rules** (`ui/app_lock.dart`, `AppLockNotifier`): with a PIN set the app is locked at start,
  when the screen turns off (even in the background) and on returning after `kAppLockGrace`
  (1 min) or more paused/hidden; `inactive` (notification shade, app switcher, a Face ID sheet)
  does not count. The state at start is read in `main.dart` before `runApp`
  (`initialAppLockProvider`), so a locked app never draws its content first.
- **Gate** (`screens/app_lock_screen.dart`): `MaterialApp.builder` puts `AppLockGate` above the
  navigator, so routes, dialogs and sheets are covered; the app below stays mounted (connections,
  pushes, voice mode, Android Auto go on) behind `IgnorePointer`, `ExcludeFocus` and
  `ExcludeSemantics`. The PIN pad (`widgets/pin_pad.dart`) is its own keypad: no TextField, no
  Overlay needed there. Biometrics are offered when the lock screen shows with the app on screen
  and after each real trip to the background (not after inactive → resumed, so a failed Face ID
  does not loop).
- **Storage** (`data/app_lock_repository.dart`, `SecureAppLockRepository`): one JSON record in
  flutter_secure_storage (`agentd.applock.v1`): PBKDF2-HMAC-SHA256 hash (100k rounds, 16-byte
  random salt, computed in an isolate), biometrics flag, wrong-PIN count and the next allowed
  try (`pinRetryDelay`: 4 free, then 30 s, 1 min, 5 min, 15 min, 1 h), so killing the app does not
  reset a wait; during a wait the PIN is not checked. The record carries an install id kept in
  shared_preferences: iOS keeps the Keychain across a reinstall, and a lock from an earlier
  install (PIN maybe forgotten) is dropped with the rest of the app data. The PIN is a UI gate:
  keys stay in Keystore / Keychain, not encrypted with it. Never logged.
- **Platform** (`platform/app_lock_platform.dart`): local_auth (`biometricOnly`, fallback button
  "Usar PIN"). Android: `MainActivity` is a `FlutterFragmentActivity` (BiometricPrompt needs it),
  Launch/Normal themes are AppCompat (local_auth on Android 7-8), `androidx.appcompat`. Channel
  `agentd/screen` (events): Android registers `ACTION_SCREEN_OFF` while Dart listens; iOS sends
  "off" on `protectedDataWillBecomeUnavailable` (device locked with a passcode); both in the
  existing activity / AppDelegate, no logic. iOS: `NSFaceIDUsageDescription`.
- **Outside the UI** (José, 2026-12-05): notifications get Reply only while Android Auto is
  connected (`CarEngine.inCar`), and `CarReplyReceiver` refuses a reply outside the car; the voice
  mode starts from the launcher / a stale "Hablar" only after `AgentdApp` has shown the app unlocked
  in this process (`BackgroundBridge.allowVoice` → `VoiceService.allowed`, never taken back).
- **Image uploads** (agentd #2926): `imageExtensionOf` (core) reads the signature; the picker, the
  composer (`Attachment.sendExtension`) and `uploadImage` (daemon and SSH) use it, so a re-encoded
  screenshot `.png` goes as `jpg`; `unsupportedImageReason` refuses HEIC and the rest when picked
  and in `uploadImage` (Spanish reason).
- **Removed**: the "Pedir huella para aprobar" mockup row and its unused `biometricApprove`
  setting (stored values are ignored).
- **Tests**: `test/data/app_lock_repository_test.dart`, `test/ui/app_lock_test.dart`.

## Paired devices (Ajustes > Dispositivos)

2026-11-24, version 1.7.0; contract in agentd `docs/plans/agentd/backlog-notes_plan.md`, section
"Relay devices". Relay devices may use the op from agentd 0.9.0 (before it, `forbidden`).

- **Wire**: op `relay {action: "devices"}` → `devices[]` (`AgentdRelayDevice`: id, name, platform,
  scope, sessions, kind, created_at, expires_at, last_seen, online; invites are ignored) and
  `relay {action: "revoke", device: <id>}`. Humans on the socket (SSH) and owner admin relay devices
  that are not session-limited get every device; any other relay device gets its own entry and may
  revoke only itself (`forbidden` otherwise).
- **Contracts**: `PairedDevice` (`isThisDevice` = the id of `RelayHostInfo.deviceId`),
  `DevicesRepository` (`devices`, `revoke`), `DevicesException`, `HostConfig.canManageDevices`.
- **Data** (`data/devices_repository.dart`): this device first, then the connected ones, then by
  name. A self revoke removes the host from the app after the daemon's answer (the daemon closes
  the tunnel about 300 ms later and refuses the device from then on; `HostsRepository.remove`
  also deletes the device key). A failed revoke keeps the host.
- **UI**: `screens/devices_screen.dart`; a confirmation before every revoke, with its own text for
  this device (access lost, host removed, pair again). `devicesProvider` has no automatic retry
  (the error state has "Reintentar") and is invalidated after a revoke. The settings section lists
  online hosts with an agentd socket.
- **Tests**: `test/data/devices_repository_test.dart`, `test/ui/devices_screen_test.dart`,
  and the devices case of `test/agentd/live_notes_test.dart`.

## Panel (work dashboard)

Mobile side of the agentd work dashboard (agentd `docs/plans/agentd/dashboard_plan.md`, normative
contract; story AGED-US-0046, 2026-11-22). Design: canvas
https://claude.ai/artifact/187awNfuofy4KQZ2zYBLSG (Panel, answer sheet, agent tasks).

- **Wire** (`agentd/`): ops `board {since_digest?}` and `tasks {name}`; `reply {notify?}`;
  `Message.kind / options / task`; event `task.changed` (`TaskChangedEvent`); `mail.*` events carry `kind`;
  `SessionInfo.tasks` summary. `reply` already existed. The app never sends `tasks_set` /
  `task_update` (session-only ops) and never sends `kind: "question"`.
- **Contracts**: `AgentTask`, `AgentQuestion`, `BoardSession`, `HostBoard`, `BoardRepository`
  (`watch(hostId)`, `answer(hostId, questionId, body, {notify})`).
- **Data** (`data/board_repository.dart`): one `board` call per host, then its own `subscribe`
  with `kinds: [session, status, attention, mail, task]`; every such event schedules a debounced
  (250 ms) `board` with `since_digest` (`not_modified` emits nothing). The subscription opens only
  after a first successful board, so a daemon without the op (before 0.8.0) is never sent the
  `task` kind: its board is `available: false` and asked again every 20 s. Nothing runs while
  nobody listens.
- **Terminal menus** are not in the board: the Panel joins `AgentSession.pending` of the sessions
  repository (classified view, revision + epoch) with the board by host + name.
- **UI**: `ui/panel_model.dart` (pure: waiting items, counters, agent order), `screens/
  panel_screen.dart`, `screens/panel_sheets.dart` (question sheet, menu sheet),
  `screens/panel_agent_screen.dart`, `widgets/panel_widgets.dart`. The bottom nav has five tabs:
  Panel, Agentes, Hosts, Buzón, Ajustes (the mockup drew four; Ajustes stays reachable).
- **Destinations**: Buzón = `reply` for a question, `send` to the session for a free message;
  Prompt = `act prompt` (forced while the agent works, as in the chat). Question options always
  answer by `reply`; the Buzón / Prompt toggle is for free text. A question answered through the
  prompt is then closed with `reply {notify: false}` (agentd AGED-US-0049: stored as delivered,
  never injected); if that reply fails (a daemon without `notify`) the prompt result is kept and
  a toast says the question is still open.
- **Backlog notes** (2026-11-24; agentd `docs/plans/agentd/backlog-notes_plan.md`, normative;
  version 1.6.0; needs agentd 0.9.0). Wire: ops `notes {states?, since_digest?}`, `note_add {title, body?}`,
  `note_update {id, title?, body?, state?: "open"}`, `note_rm {id}`,
  `note_assign {id, session, status?: in_progress, notify?: false}` (defaults are not sent), event
  `note.changed` (`NoteChangedEvent`, no session), `Task.origin` (`AgentTask.fromBacklog`).
  Contracts: `BacklogNote`, `NoteState`, `HostBoard.notes` / `backlog`, `BoardRepository.addNote /
  updateNote / removeNote / assignNote`, `BacklogException` (`BacklogFailure`),
  `HostConfig.canBacklog` (SSH, or an owner relay device with operate and no session globs).
  Data: the notes travel with the board (`_fetchNotes`, their own digest) and never take it down:
  `invalid` (an agentd before the backlog: unknown op) or `forbidden` = no section and not asked
  again for that client; `not_ready` is asked again at the next refresh. The subscription adds the
  `note` kind only after op notes answered (an older daemon refuses unknown kinds) and is reopened
  when that changes. UI: `screens/panel_backlog.dart` (`BacklogSection` per host after "Agentes",
  note sheet, assign sheet with the board's sessions of that host and Pendiente / En curso; done
  notes behind "N notas hechas"). The app never writes tasks itself: `note_assign` makes the daemon
  add the task. Tests: `test/agentd/notes_test.dart`, `test/data/board_repository_test.dart`
  (group backlog notes), `test/ui/panel_backlog_test.dart`; `test/agentd/live_notes_test.dart` runs
  against a throwaway daemon (`AGENTD_TEST_SOCKET`, passed on 2026-11-24 against agentd 8b9e817).
- **Relay**: `board` and `tasks` are allowed to every scope; `canOperate` hides the answer
  controls for `view` devices; guests get no questions from the daemon.
- **Fakes**: `sampleBoards` puts the mockup's plans on the sample sessions
  (`FakeBoardRepository`). Tests: `test/agentd/board_test.dart`,
  `test/data/board_repository_test.dart` (fake daemon), `test/ui/panel_screen_test.dart`.
- Not done: push notifications (AGED-US-0047 / 0048, through agentd-relay), the unread mail
  count of the board (`HostBoard.unreadHuman` is carried but not drawn).
- Questions of one agent (1.20.0, 2026-12-05, asked by José through agentd #2898, confirmed in
  #2900; same contract as the desktop, no daemon change): `agentQuestionsProvider((host, name))` =
  the session's `board.sessions[name].questions` + `agentTeamAsksProvider`, the owner asks
  (`pending_owner`, `pending_owner_pre`) of every team of the host whose `from` is
  `<that team's user>/<session>`. `AgentQuestionsBadge` in the chat header (hidden at zero,
  semantics "N preguntas pendientes") opens `AgentQuestionsScreen`: `PanelWaitingCard` +
  `showQuestionSheet` for questions, `TeamOwnerAskCard` (extracted from Equipo > Pendientes into
  `team_ask_card.dart`, with the shared `teamAskHeader` / `teamAskDetails` / `teamQuote` /
  `showTeamConfirmDialog`) for asks. Relay scopes as in the Panel and Equipo (view only reads).

## Push notifications (FCM)

Added on 2026-11-25, version 1.9.0, against agentd `push-fcm_plan.md` (phase P5). Details and how the
gitignored `google-services.json` is supplied: `docs/push.md`.

- Decisions (José, 2026-11-25): each daemon sends to FCM itself (service account key on the host);
  triggers = questions to the human + permission dialogs; no agent text in the payload by default;
  the Firebase config stays out of git (public repo), CI gets it from a GitHub secret.
- Contract: `PushOpen` (tap data: `host_ref`, `session`, `reason`, `message_id`), `PushRepository`
  (`register` / `unregister`, never throw). Wire: `AgentdClient.pushRegister` / `pushUnregister`.
- `PushController` (UI layer, started in `AgentdApp`): registration per online agentd host, cleared
  when the host goes offline so a reconnect registers again; token refresh moves every registration;
  the setting `pushEnabled` (default on) unregisters all when off; `PushScope.forget` before a host is
  removed. A daemon without the op answers `invalid` and the host is simply left out.
- Token API: the classic FCM registration token (`getToken` / `onTokenRefresh`, deprecated in
  firebase_messaging 17 in favour of installation ids) because FCM HTTP v1 `message.token` takes it.
- Taps: `question` = Panel tab; other reasons = that session's chat, waiting up to 20 s for the host
  to connect after a cold start (then the Panel). Foreground pushes are not shown; they reconnect.
- Tests: `test/data/push_repository_test.dart` (fake daemon), `test/ui/push_controller_test.dart`,
  `test/ui/push_ui_test.dart` (app on the fakes). No Firebase in tests (`NoopPushMessaging` default).

## Battery (background and foreground)

Changed on 2026-11-27, version 1.11.7 (unreleased, shipped in 1.12.0) (José: the app drained the battery in the background over the
relay; in the background it should only get the questions).

- Background: a host whose daemon pushes to this device (`PushController.pushHosts`: registered with
  the current token, kept while offline, cleared when push is turned off, the token changes or the
  host is forgotten) is disconnected by `BackgroundController` after `suspendAfter` (1 min) in the
  background: no relay pings, event subscriptions, views, board or mail polls. The connection
  service stops when no host is left online. Questions and permission dialogs still arrive by push;
  the local "turn done / exited" notifications of those hosts do not (they came from the live
  connection). Back in the foreground `reconnectAll` connects every host again. Hosts without push
  (push off, older daemon, no Firebase config) keep the old behaviour. The car engine has its own
  connections and is not affected.
- Foreground: an open session's view is fetched at most every `viewInterval` (600 ms) and the event
  debounce is no longer restarted by later events (a busy agent used to cause back-to-back view
  requests); the board refresh waits 1 s and is not restarted either; the mailbox polls every 15 s
  (was 5 s) and only while a screen shows it (`inboxProvider` / `queuesProvider` are autoDispose: an
  opened chat used to keep a 5 s poll per host for the life of the app).
- Ajustes > Ahorro de batería (1.12.0, 2026-11-27): `AppSettings.batterySaver` (low = the values
  above, default; medium; high) picks a `PowerTuning` (contracts): view interval 0.6 / 1.5 / 3 s,
  op chat interval 2 / 4 / 8 s (1.14.2),
  board delay 1 / 3 / 6 s, mailbox poll 15 / 30 / 60 s, background suspend 60 / 15 / 3 s.
  `AppData.power` (`PowerControl`, `powerControlProvider`) is read by the sessions, board and mail
  repositories on every use (the mail poll is a chained timer so a change applies at the next tick);
  `AgentdApp` sets it from the setting. The car engine keeps low. Fixed durations passed to the
  constructors (tests) win over the level.
- The installed version shows at the end of Ajustes (`appVersionProvider`; Android channel
  `agentd/background` method `appVersion` = versionName; empty on iOS for now).
- Tests: `test/ui/background_controller_test.dart` (suspend, level), `test/ui/push_controller_test.dart`
  (`pushHosts`), `test/ui/settings_store_test.dart`, `test/ui/mail_settings_test.dart` (control, version).

## Voice mode

Added on 2026-11-27, version 1.13.0 (José: drive every agent through Bluetooth headphones with
Google's native speech, a headphone button for commands). Design, channel, limits and the manual
test: `docs/voice-mode.md`. Built in packages: Dart core (grammar + controller over `CarHub`), Kotlin
native service, bridge + settings (`AppSettings.voiceHeadsetMic`, Ajustes > Modo voz), docs.
Decisions taken on the recommendations (José may revisit): one press talks / double repeats; every
send confirmed ("¿Envío?"); headset mic by default; default harness claude; idle exit after 20 min;
no App Actions (Play) for now; announcements duck the music. Not field-tested yet: button routing
with other players, SCO capture by the Google recognizer, the lock screen.

## Android Auto

Added on 2026-11-25, version 1.10.0. Full notes: `docs/android-auto.md`.

- Templated car app (Car App Library 1.7.0, messaging category, `minCarApiLevel` 1; conversations
  from car API 7; the declarations that work on Android Auto 18.2 are in `docs/android-auto.md`): Panel (waiting
  conversations, blocked tasks, agents), agent screen (conversation with dictated reply, option rows,
  "Escuchar conclusión", "Últimas líneas"), text-to-speech through the car.
- Headless Flutter engine (`CarEngine.kt`, entry point `carMain`) with its own `AppData`: works with the
  app closed. Channel `agentd/car`; Dart side `lib/src/car/` (`CarHub`, `CarBridge`, `car_text.dart`).
- MessagingStyle notifications with Reply / Mark as read for open questions and menus; a voice reply
  answers the question, picks the menu option or becomes an instruction (`CarHub.reply`).
- FCM pushes wake the car engine while in the car (`AgentdPushReceiver`). Data-only pushes (agentd
  Android data mode, 2026-11-25, version 1.11.0): the app registers with `mode: "data"` in its one
  `push_register` (1.13.2; before, a call without `mode` and a second one), again without `mode`
  only when a daemon older than 0.11 rejects the field, draws the push itself with Reply / Mark as read, and cancels it on a
  `resolved` push. Older daemons: notification pushes, which Android Auto does not show.
- In a real car the Panel needs a Play install (internal testing): Android Auto rejects sideloaded
  templated apps; "Unknown sources" covers only the notifications (2026-12-14, `docs/android-auto.md`).
- A conversation's "Abrir" action carries an icon: the Car App Library requires one and threw (app
  closed in the car) whenever an agent was waiting (fixed in 1.26.1, 2026-12-15).
- Not done: Assistant "send a message" by app name (needs App Actions / Play).
- Tests: `test/car/` (matching, speech text, hub, bridge). Kotlin side checked by hand on the DHU.

## ACP sessions (1.30.0, 2026-12-18)

AGED-US-0085, José (2026-12-17, relayed by claude@agentd; go in #4538). Contract: agentd plan
`docs/plans/agentd/plans/acp-sessions_plan.md`, wire `internal/proto/acp.go`.

- Wire: `run` `mode` (`terminal` | `acp`) is sent only to daemons with feature `acp` (older ones reject unknown
  fields), always explicit for agent launches there so a profile `run_mode` does not override the app; never for
  `harness: shell`. An ACP launch on a daemon without the feature fails before `run`. `SessionInfo.mode`/`acp` and
  `harness_bins[].acp_available` are parsed (`AgentdAcpInfo`; ACP modes and commands are not offered yet: no op
  switches them).
- Contracts: `LaunchMode`, `AgentSession.acp`, `LaunchSupport.acp`/`acpBins`/`acpUnavailable`,
  `SessionsRepository.launch(mode:)`.
- Setting `launchMode` (Ajustes > Modo de lanzamiento por defecto), per device, not synchronised (plan Q1).
- UI: Nueva sesión `MODO` for agentd agent launches (not Solo terminal, not zellij/tmux/SSH); an ACP session is chat
  only (no selector, no `TerminalTab`, `initialTab: terminal` opens the chat); `AcpTag` in `SessionRow`. Chat, view,
  options (act choose) and Detener (act interrupt) need no change: the daemon serves them for ACP sessions.
- Live check (2026-12-18): `test/agentd/live_acp_test.dart` against a throwaway agentd v0.23.0 daemon whose `claude`
  profile runs agentd's fakeacp (never a real agent): launch in ACP mode, listed acp, chat, permission answered
  with act choose, interrupt mid-turn, attach refused, terminate. Passed.

## CarPlay (1.29.0, 2026-12-17)

Full notes: `docs/carplay.md`.

- iOS CarPlay scene (communication category, `CPTemplateApplicationScene`) over the same headless
  Dart engine body as Android Auto (`carMain`, channel `agentd/car`): Panel, agent (options, last
  message, conclusion), last lines, Spanish text to speech. Swift draws only: `ios/Runner/CarPlay/`.
- First iOS builds: Flutter 3.50.0 on mac-mini-de-digio (`~/development/flutter`), simulator build
  and launch checked on iOS 27.2 (2026-12-17).
- Not done: dictated replies and car notifications (SiriKit `INSendMessageIntent`), Apple's CarPlay
  entitlement for device builds.
- Keychain: `SecureKeyStore` items are `first_unlock_this_device` on iOS (José, 2026-12-17), older
  items rewritten on first read, so CarPlay works with the iPhone locked.
- Simulator check (2026-12-17): the iOS 27.2 CarPlay home lists the app (`Added application:
  es.digio.agentd`); the Panel was not seen, because Xcode 27.2 replaced Simulator.app with
  DeviceHub, whose CarPlay window needs the separate CarPlay Simulator tool. On an iOS 26.3
  simulator (Xcode 26.3 Simulator) CarPlay skips the app: it reads the entitlement from the code
  signature, which an ad-hoc build cannot carry. Parked by José.
- App Store (2026-12-17, José): bundle id `es.digio.agentd` (same as Android), DIGIO team
  `LRE923483J`, display name `agentd`, `ios/ExportOptions.plist` (app-store-connect, automatic
  signing). The CarPlay entitlement is only in the Debug configuration until Apple grants it. No
  `GoogleService-Info.plist` yet: no push on iOS.


## Team channels (M1: device keys and signed statements)

Contract: agentd `docs/design/team-channels.md` §4-§6 and §16.1; Go reference `internal/team`
(`statement.go`, `keys.go`, `roster.go`). Vectors: `test/team/testdata/statements.json`, a copy of
agentd `internal/team/testdata/statements.json` (re-copy it when agentd rewrites it).

- `lib/src/team/` is pure Dart (no Flutter, no I/O; barrel `team.dart`): `codec.dart` (strict
  base64url, hex SHA-256, `textHash`, statement times `2006-01-02T15:04:05Z` only, team durations),
  `keys.dart` (`kidFromSpki`, canonical P-256 SPKI parse/build, `spkiFromX963`, strict DER,
  `verifyEs256` with pointycastle), `statements.dart` (roster, review, confirm incl. the
  owner_first pre-approval `review = "-"`, force_release, ask/qhash; `SignedStatement` = fields +
  `kid` + `sig`), `roster.dart` (`RosterBody.parse` with every Go validation rule, `areaMatches`
  = Go `path.Match` per segment, `verifyRosterGenesis`, `verifyRosterUpdate`, `RosterChain`,
  `RosterUpdate` wire object), `device_key.dart` (`DeviceKeyPort`, `SoftwareDeviceKey`,
  `signStatement`, which checks the platform's signature before returning it).
- Statement bytes are rebuilt from the fields, never from JSON; every hash is over the statement
  bytes only. Signatures are randomized in production: verification accepts any valid DER.
- Errors are typed: `TeamFormatException`, `TeamKeyException`, `TeamSignatureException`,
  `TeamUnknownKidException`, `RosterException(kind)` (one kind per Go roster error, so a fork is
  told apart from a stale push).
- Native key (`device_key_channel.dart`, channel `agentd/devicekey`: `current`, `ensure`, `sign`,
  `delete`; errors `no_key`, `keystore`, `bad_args`): Android `devicekey/DeviceKeyChannel.kt`
  (AndroidKeyStore alias `agentd_team_device_key_v1`, StrongBox with TEE fallback, level from
  `KeyInfo`), iOS `Runner/DeviceKeyChannel.swift` (Secure Enclave, software keychain fallback,
  SPKI = fixed prefix + X9.63 point). One key per install, no user-auth binding. The kid is
  computed in Dart from the SPKI, never taken from the platform.
- Divergences from Go, both only for hand-crafted input: roster JSON keys are matched exactly
  (Go `encoding/json` also matches them case-insensitively), and a roster `version` above 2^63 is
  refused.
- Tests: `test/team/` (all vector cases, statement validation, keys and DER, roster chain and body
  rules, area matching, `SoftwareDeviceKey`, `ChannelDeviceKey` against a mocked channel). The
  native sides are checked by hand on devices.

## Team channels: UI (M2/M3)

Design: agentd `docs/design/team-channels.md` §10-§13, §16. The UI talks only to `TeamRepository`
(`core/contracts.dart`); the fake is `ui/fakes/fake_team_repository.dart`.

- Providers (`ui/providers.dart`), keyed by `TeamRef = ({host, team})`: `teamAsksProvider`
  (`TeamAskLists`: `review` = reviewer + `pendingReviewer`; `owner` = owner + `pendingOwner` or
  `pendingOwnerPre`; `open` = own asks still with the reviewer; `closed`), `teamRosterProvider`,
  `teamPendingProvider`, `teamBoardProvider`, `teamOutboxProvider`, `teamDeviceKeyProvider`, and
  `teamWaitingProvider(hostId)` = `[(TeamStatus, waiting)]` for the Panel and Ajustes. Each one reads
  again on the host's `team.*` events of its kinds (`ask`, `roster`, `board`, `lease`, `outbox`), so
  screens need no own subscription; actions also invalidate after success or failure.
- `screens/team_screen.dart`: `TeamScreen(hostId, team, initialTab)`, tabs Pendientes / Tablero /
  Miembros / Salida (segmented control with counts), pull-to-refresh on each. Every signing action
  (answer, confirm incl. owner pre-approval, admit, force release) goes through a confirmation
  dialog that says it is signed with this device; failures map `TeamFailure` to Spanish
  (`teamErrorText`; `verification` says nothing was signed or sent). Forward and drop also
  confirm; Enviar does not. Relay devices without `canOperate` see everything read-only.
- Owner pre-approval (`ask_outbound = owner_first`, state `pendingOwnerPre`): same owner card
  without a review, "Aprobar envío" / "Rechazar" + optional note, calls the same `confirm`; no
  forward there.
- "Forzar liberación" shows for team admins (`TeamStatus.isAdmin`) and for the resource's
  stewards (`roster.resources[].stewards` contains `TeamStatus.user`). The pending section of
  Miembros shows for admins only. "Este dispositivo" = `TeamDevice.isThisDevice` or the kid of
  `deviceKey()`; "Registrar este dispositivo" shows when that kid is in no member's devices.
- `screens/team_join_sheet.dart`: from Sesión > Más acciones > Equipo (agentd sessions, hosts with
  a team, `canOperate`). Form from `AgentSession.team` (or the last sheet result, kept by the
  session screen until the session info carries it); defaults caps `post,board`, delivery
  `mentions`, outbound `auto`; at least one channel to join; switch off + save = `leave` (whole
  team). Several teams: a team selector on top.
- Entry points: Ajustes > Equipo (one row per team of each online agentd host, value = pending
  count or link state); Panel banner (sum over the online agentd hosts of the host filter; one
  team opens directly, several open a picker); push `team_ask` / `team_confirm` pops to the shell
  and pushes `TeamScreen(initialTab: pendientes)`.
- Tests: `test/ui/team_screen_test.dart`, `team_join_sheet_test.dart`, the banner in
  `panel_screen_test.dart`, team pushes in `push_ui_test.dart`. The fake's async calls use
  microtasks (no zero timers), so screens that only watch team providers end tests without pending
  timers.

## Team channels: data layer, genesis and live checks

- Wire: `agentd/team_models.dart` (`AgentdTeamOps` extension on `AgentdClient`, every `team_*` op of
  design §16.1, tolerant parsers: `team_asks` passes the hub `AskInfo` through, `from` is
  `user/session`, review/confirm texts are `review_text` / `confirm_text`). Test:
  `test/agentd/team_test.dart`.
- Real repository: `data/team_repository.dart` (`AgentdTeamRepository`, built in `AppData.create`
  with `ChannelDeviceKey`). Before signing it checks what the user saw: the ask's qhash recomputed
  from the shown fields, the reviewer's signature against the verified roster (owner confirm), a
  pending device's kid recomputed from its key (admit). Owner pre-approval = confirm with
  `review = "-"`. The roster the app reads is the head only (body hash + signed by an admin device
  of that body); the daemon verifies the chain from the genesis.
- `join` is exact: the daemon merges channels, so the repository reads `team_roster {name}` first
  and leaves the channels the new state drops.
- Genesis: a daemon that redeemed the hub's bootstrap invite reports `state = pending`,
  `roster_version = 0` and its `host_key` / `host_label` (`TeamStatus.needsGenesis`). TeamScreen
  then shows only "Crear el equipo": the app signs roster v1 with this user as admin, that host and
  this device key as admin device, and a `#general` channel (decision: a team starts with one
  channel for everyone).
- Live checks against THROWAWAY daemons (never the user's daemon; skipped without their env):
  `test/agentd/live_team_test.dart` (F1 + join + outbox drop), `live_team_ask_test.dart` (two
  members, signed review + verified confirm, injection) and `live_team_m3_test.dart` (resource in
  roster v2, lease seen on team_leases and the board, app-signed force release, outbox approve,
  leave). All three passed against agentd snapshot 4 on 2026-12-03.
- Follow-ups: editing roster resources and channels from the app, a pause/resume button, iOS build and on-device key checks (StrongBox / TEE / Secure Enclave).
- Team mail in the Buzón (1.18.0, 2026-12-04, agentd >= 0.15): `Message` carries `kind`
  (`question`, `team_notice`, `team_answer`), `origin` (the sender's team address
  `team:<team>/<user>/<session>` or `team:<team>/@<user>`), `channel` and `team_state` (`pending`,
  `review`, `sent`, `failed` on the outbound copy). `MailMessage` maps them to `MailKind`,
  `origin`, `channel` (without '#') and `MailTeamState`; `teamAddressLabel` (contracts) shortens a
  team address to `user/session · team`. The card shows the origin as sender, the kind and channel
  as tags, and for outbound team mail the outbox state instead of the mailbox state. A
  `team_notice` is sent by the local human address, so its sender shows as "agentd · equipo".
  Inbound team copies live in each session's mailbox (the app already peeks every session with
  `inbox {as, all: true}`); outbound copies (sender = session, recipient = `team:...`) are in no
  inbox and `team_outbox` lists only review / pending / failed, so the outbox-state pill shows only
  if a future daemon lists them (agentd proposed `team_sent`, not planned).
- Lease escalation (1.18.0, 2026-12-04): `TeamLease` carries `requestedBy`, `answer`
  (`TeamLeaseAnswer`: release, eta, refuse), `eta` (hub `LeaseInfo requested_by / answer / eta`,
  kept through the queue merge) and `escalation` (`escalated`, proposed for the hub). `TeamEvent`
  carries `lease`, `resource`, `state` and `reason` of `team.lease`; `isLeaseEscalation` = state
  `requested` with reason deadlock, refused, unanswered or eta_passed.
  `teamLeaseEscalationsProvider` keeps those per lease while the app runs (dropped when the lease is
  granted again or ends); the Tablero lease card shows the request, the answer and the escalation.
  agentd side agreed in #2743 and approved by José on 2026-12-04 (#2746), app side built against
  it with fakes: push reason `team_lease` (opt-in in `[push] on`; data `team`, `resource`,
  `lease`, `cause`, `user` = holder's owner, `by`; tag `team/<team>/lease/<lease>`, resolved when
  the lease moves) opens Equipo > Tablero (`PushOpen.lease/resource/cause`); hub `LeaseInfo`
  `requested_at` / `escalated` / `escalated_at` (`TeamLease.requestedAt / escalation /
  escalatedAt`); `team_lease_respond {team, lease, name, answer, eta_minutes?}` by the owner for a
  local holder session (`TeamRepository.respondLease`; the card offers Liberar / Dar plazo /
  Negarse when the lease is this user's and someone asked for it). The daemon's `team.lease` also
  carries `holder_user` / `by_user` (not used). Live check: `test/agentd/live_team_lease_test.dart`
  (two sessions; request, holder refuses, escalated `refused` in the listing and on the bus, owner
  answers eta then release from the app, the holder gets the "answered by owner" notice, the waiter
  gets the lease; a foreign session is refused). Passed against agentd 7775751 on 2026-12-04, with
  the M3, ask and groups live tests (`live_setup.sh` in the scratchpad now also starts bash2@live).
- Team event subscription (1.18.0, 2026-12-04): a daemon refuses a whole `subscribe` that names a
  kind it does not know, and agentd 0.17.0 / 0.17.1 do not accept their own `team.group`, so app
  1.17.0 got no `team.*` live events from them (pull to refresh still worked). The repository now
  drops a refused kind (`unknownEventKind` reads `unknown kind "X"`) and subscribes again with the
  rest; this also covers 0.15 / 0.16 daemons without groups. The daemon fix (add `EvTeamGroup` to
  its known kinds) was reported to agentd (#2750).
- Admin devices (1.19.0, 2026-12-04, proposed by agentd in #2785, approved by José in #2792):
  `admit` used to add every device with `admin: false`, so a desktop approved from the phone could
  never sign roster N+1 nor promote itself. `admit(adminDevices: {kid})` adds those devices with
  `admin: true` (refused for a member who is not `role: admin`); the Miembros card of a pending
  device of an admin member has a "Dispositivo administrador" switch, on by default.
  `setDeviceAdmin(user, kid, admin)` signs roster N+1 with one device's `admin` flipped ("Hacer
  administrador" / "Quitar admin" on admin members' devices); refused when no admin device of an
  admin member would be left (the button is hidden for the last one). Both go through
  `_proposeNext` (admin device check, `RosterBody.parse`, sign, `team_roster_propose`). The
  roster format is unchanged in agentd 0.17.3, whose desktop shows the same "Hacer
  administrador" but needs an admin device to sign it. agentd 0.17.3 adds the `team.pending`
  event (pending members or devices changed): subscribed to and re-reads Pendientes; older daemons
  refuse the kind and the subscription falls back without it.

## Several teams per host: join by link, unlink, hub (1.26.0, 2026-12-12)

- `relay/team_invite.dart` mirrors agentd `internal/team/invite.go` (plus: a repeated query field is
  refused). It only validates and shows team, relay host and hub route; the daemon redeems the link
  (`team_join_link`). The link holds a one-time code: never logged, and `joinLink` drops the daemon's
  error text because it may quote it.
- `screens/team_link_screen.dart`: Ajustes > Equipo > Unirse a un equipo (also without any team),
  `teamQrScannerProvider`, and the deep link `agentd://team` (Android intent filter; iOS takes the
  whole scheme). Hosts offered: online, agentd, `HostConfig.canManageTeams` (as `canBacklog`).
- A pending team with roster version 0 is either a bootstrap invite or a member who waits for an admin,
  and `team_status` does not say which. `TeamScreen.bootstrap` knows it right after the join; opened
  later, the screen shows both cards. The daemon checks the genesis against the invite anyway.
- `team_unlink {team, force?}` (agentd `info.features` `team_unlink`): header button of `TeamScreen`.
  `conflict` (only admin host) shows the daemon's message and a second confirmation that sends `force`.
- `team.status` with state `unlinked`: `TeamStatusNotifier` drops the team at once (also when the next
  read fails) and resets its board view and lease escalations; an open `TeamScreen` says the host left.
- `team_status.teams[].relay_url` (absent on older daemons) + `hub_route` = `TeamStatus.hubLabel`.
- Tests: `test/relay/team_invite_test.dart`, `test/ui/team_link_test.dart`,
  `test/data/team_repository_test.dart`.

## Team messages, project memory and agents directory (1.28.0, 2026-12-16)

agentd plan `docs/plans/agentd/team-agents-assign_plan.md` (epic AGED-EP-0010), section E; request
relayed by claude@agentd (#4202), confirmed by José (#4206). Built against the pinned contract before
agentd 0.22.0 was out.

- Wire: board `team_messages[{id, team, from, from_user, from_session, subject?, body, created_at}]`
  → `HostBoard.teamMessages` (`TeamMessage`); `team_message_assign {id, name, channels?}` →
  `TeamMessageAssignment`; `team_message_dismiss {id}`; `team_projects {team?}`,
  `team_project_set {dir, remember}`, `team_project_forget {dir}`; `team_agents {team?}`.
- `BoardRepository.assignTeamMessage` / `dismissTeamMessage` (errors as `TeamException`, the board is
  read again); `TeamRepository.projects` / `agents` answer null when the daemon does not know the op
  or refuses the device (the sections hide), instead of reading `info.features`.
- Panel: `TeamMessageWaiting` after the questions and before the terminal menus;
  `screens/team_message_card.dart` (card + assign sheet). Candidates: running agentd sessions of the
  host, those joined to the message's team first (`AgentSession.team`). A session not in the team gets
  a channel picker: the roster channels the user may read (`members` empty, `*` or the user), checked by
  default with the project memory of its cwd, else the first readable one. The app always sends the
  channels it shows for a joining session.
- Equipo > Miembros: "Agentes del equipo" and "Proyectos recordados" (Recordar switch, Olvidar with a
  confirmation).
- Rejoin question (story B): a normal mailbox question with options; the existing card answers it.
- Push `team_direct` → Panel. Data-mode team pushes (no session) are now drawn natively, see
  `docs/push.md`.
- Tests: `test/agentd/team_assign_test.dart`, `test/data/team_messages_repository_test.dart`,
  `test/ui/team_message_test.dart`, `test/ui/push_ui_test.dart`.
- Live check `test/agentd/live_team_assign_test.dart` (genesis, member admitted, beto's agent writes
  to @jose twice, board order and fields, team_agents, assign to a session not in the team that joins
  #general and gets the message typed in, a second assign refused, dismiss, project remembered,
  remember on, forget). Passed against agentd v0.22.0 on 2026-12-16 (local relay + hub + two
  throwaway daemons). The join briefing is typed into a session right after `team_join`: a command
  sent at once mixes with it, so the test waits for it.
- Pinned by implementation (agentd #4211, #4213): `team_message_assign` takes channels with or
  without `#`, and without channels uses the project memory (else `invalid` "channels required");
  already read / assigned = `conflict`, unknown = `not_found`. The daemon's `team_direct` push is
  keyed and debounced (30 s) per sender; the data has no sender, so the app keys its native
  notification per `message_id` (agreed with agentd).

## Team groups (AGED-US-0075, design §18)

- Core (`lib/src/team/`): roster `groups[]`, `channels[].group`, `members[].since`,
  `policy.groups_create` (all omitempty: pre-groups bodies stay byte-identical); `GroupStatement`
  (`group_create` / `group_join` / `group_leave` / `group_approve`, canonical bytes of §18.3, flat
  wire object); `GroupState` (`group_state.dart`): the fold of roster head + ledger (integrity pass
  with chain truncation, effects pass, implicit group channels, approvers), `check` with the
  daemon's refusal codes and incremental `append`. Reproduces every group vector of agentd
  (`statements[]` group entries, the tampered join, `group_ledger`: states, expected groups and
  self, both incrementally and in one fold, and the seven refusals).
- Wire: `team_groups` (with `self.next_seq` / `next_prev`), `team_group_statement`,
  `team_group_ledger`; `team_join` / `SessionInfo.team` / `team_roster` carry `group`;
  `team_board` takes `scope` (`groups` | `team`) and `group` and its rows carry `group`; event
  `team.group`; push `team_group_request` (ids only).
- Repository: each group action reads `team_groups`, builds the next statement of this user's
  chain (`seq`, `prev`, `roster` from that read, `at` now), signs it with the device key and sends
  it. On `conflict` because the chain moved (another device of the user signed first) it reads again
  and signs a new statement once; it never resends the old one. An approval is signed only for a
  request still open in the fresh read. `admit` sets `since = N+1` on the members it adds. `join`
  sends `group` only when a group is involved (daemons without groups reject unknown args); an
  omitted group keeps the session's current one, so "no group" first sends `team_leave {group}`
  (contract snapshot 1.1). `team_groups` lists per group the people the roster pins (`pinned`): the
  app offers Salir to everyone else.
- The app trusts its own daemon's fold for display (the daemon verifies the ledger; the app does
  not fetch and refold it). `GroupState` is used in tests as a reference daemon.
- New `TeamFailure.conflict` (`conflict` / `exists`, read again) and `busy` (30 statements per user
  and hour).
- Live check: `test/agentd/live_team_groups_test.dart` (two members create, request, approve, join,
  leave and dissolve groups; a session joins `ops` and leaves it keeping `#general`; board by group
  and the admin-only team scope; the raw ledger folds in Dart to the daemon's `team_groups`). Passed
  against agentd 5756666 (groups snapshot 2) on 2026-12-03, with the ask and M3 live tests.

## Play upload script (2026-12-18)

- `scripts/play-upload.sh` replaces the browser drag and drop of the Play bundle: Android Publisher
  API v3 edits (insert, `bundles.upload` resumable, `tracks.update`, `commit`; `--dry-run` uses
  `validate` + `delete`). Any failure deletes the open edit.
- Chosen over fastlane supply (Ruby and gems on every release machine) and gradle-play-publisher
  (changes the Gradle build, runs inside the build): bash, curl, openssl and jq are already needed
  or present. The service account JWT is signed with `openssl dgst -sha256 -sign`; the private key
  reaches openssl through a pipe and the token reaches curl through a config on a pipe, so neither
  lands on disk or in argv.
- Release name `<code> (<version>)`, status `completed`, en-US notes from `feat`/`fix` subjects
  (Play limit 500 characters). The versionCode Play reads from the bundle must match the file name.
- Checked offline against a fake Play API (`PLAY_API_BASE`, fake key with a local `token_uri`):
  dry run, commit, JWT signature verified with the public key, 0644 key refused. Not yet run
  against Play: needs the service account (README "Play upload without the browser").
- 1.37.1 (2026-12-31): the track picks the bundle (production and beta: 5000 + build, no Android Auto
  Panel; others: 6000 + build). The commit always sends `changesInReviewBehavior=ERROR_IF_IN_REVIEW`,
  because the API's default cancels a review in progress; `--no-review` adds
  `changesNotSentForReview=true`, required after a rejection. Details: `docs/android-auto.md`.

## Step-up approval key (1.31.0, 2026-12-21, SEN-US-0088)

- alchemai-sentinel B0: a second ES256 key, biometric per signature, for broker approvals (ADR-010 of
  that repository). The team device key is untouched. Android only; iOS answers `unsupported`.
- `lib/src/stepup/stepup.dart` verifies the broker envelope over the received bytes, parses strictly,
  checks canonical form with a Dart copy of Go's JSON encoder (escapes checked against the shared
  `escapes` vector) and builds approve/deny envelopes; `approval_key.dart` is the port, the channel
  client and a software key for tests.
- Debug-only screen behind `kDebugMode` (release `libapp.so` checked for its strings: none).
- Tests: the 8 shared vectors (4 accept with broker and approval signatures, 4 reject), changed byte,
  changed signature, purpose separation, wrong key, expiry boundary, envelope errors, unknown
  field/kind/effect/version, non-canonical forms, NUL, invalid UTF-8, kind rules, size; channel error
  mapping; debug screen flows.
- Not verified on a real phone: per-use auth with signing, StrongBox with per-use keys, invalidation
  after a new enrolment, prompt texts. Push latency (SEN-US-0089): plan in `docs/approval-key.md`,
  not run.

## Approval card (1.32.0, 2026-12-22, SEN-US-0100)

- Request wire brought to sentinel's final contract: `scripts[].text`, `allows[]`, Display rule
  `<U+XXXX>` (`displayText`); 21 request and 16 display vectors copied from alchemai-sentinel.
- Transport through agentd typed approvals: `AgentdClient.approvals` / `approvalAnswer`, event
  `approval.changed`, board `approvals`; `BoardRepository.approvalEnvelope` / `answerApproval`
  (`ApprovalException`). Subscribed to `approval` only when `info.features` has it (an older daemon
  refuses unknown kinds).
- Panel: `ApprovalWaiting` first in the waiting list. Push `approval` (session optional):
  `PushOpen.approvalId`, Android receiver branch before the team and session ones (plain alert, no
  Reply, never in the car), tap opens `ApprovalScreen`.
- Decisions: approve gated on the end of a non-lazy card having been on screen; deny only for a
  verified request (the deny envelope needs the request id); pins keyed by broker kid, recomputed
  from the SPKI on load; one approval key for every broker until attestation (part A) adds one key
  per broker kid.
- Out of scope (José answered #5216, the card only): enrolment, attestation, accessibility pass.

## Enrolment, attestation, accessibility (1.33.0, 2026-12-22, SEN-US-0100 parts A, B, D)

- José answered #5219 "A: yes, all of A-D (local commits, no push)" (#5255).
- A: `ApprovalKeyPort` methods take a `slot` (the broker kid; "" = debug key) and `create(slot,
  challenge)` makes a new key with `setAttestationChallenge` and returns the chain. One key per
  broker, as the contract asks; re-enrolling replaces it.
- B: `EnrolQr`, `enrolText`, `enrolMac`, `comparisonCode`, `enrolAnswer`, `courierEnrolId`
  (exact `{"v":2,"enroll"}`), `Enrolment` (prepare / confirm / discard / forget), `EnrolScreen`,
  `BrokersScreen`, courier view in `ApprovalScreen`. Pins carry the key slot, device kid and
  whether a chain was sent. Decision: the device name accepts printable Latin-1 only (a subset of
  Go `unicode.IsPrint`, no Unicode tables).
- D: large-text layouts, semantics per field and line; 100-argument and long-argument tests.
- Sentinel review (#5261): the requester header came from agentd unverified: now inside the "not
  verified" block through the Display rule.

## Panel refresh on resume (1.33.1, 2026-12-23)

Found in the first live step-up test: an approval pending while the app was in the background
did not show on the Panel. The relay client of a host is the same object across relay
reconnects, so the host coming back did not refresh its board; the board then waited for its
event subscription, which had backed off to 30 s while every dial failed in the background
and often failed once more on resume, before the relay link was up. The foreground windows
(20 to 40 s) were shorter than that.

- `AgentdSubscription.wake()`: a subscription sleeping in its backoff reconnects now and its
  backoff starts again from the minimum. No effect while connected.
- `BoardRepository.refreshAll()`: every watched board wakes its subscription and is fetched at
  once; it completes when the fetches are done. `_BoardHost.refresh()` now returns that future
  (one fetch at a time, a call during one runs another after it).
- The app calls it on `AppLifecycleState.resumed`; the Panel has pull-to-refresh
  (`RefreshIndicator`, also on the empty state).
- Tests: an approval that came while away shows at once after `refreshAll` (and the
  subscription reconnects in under a second, which fails without the wake); one answered or
  expired meanwhile goes away; a host that comes back online is asked at once; pull-to-refresh
  and resume call `refreshAll`.


## Review the agents with news (1.34.0, 2026-12-23)

Client only: no contract, wire or daemon change.

- Entry: `_ReviewBanner` in the header of `AgentsScreen` (not in selection mode) when
  `reviewQueue` (`ui/format.dart`) is not empty. `hasNews`: agentd source, not `exited`,
  `attention` or `groupOf == needsAnswer`. Order: waiting first, then newest `updatedAt`.
- `ReviewScreen` (`ui/screens/review_screen.dart`): `PageView` of `_ReviewPage`, each one a
  `ChatTab` on its own `SessionsRepository.view` subscription. The real repository acks the
  attention flag (`view_ack`) when a view gets its first listener, so a reached card is read;
  the fake clears `attention` on `view` the same way. Pages are not kept alive: leaving a card
  drops its subscription.
- The queue is a list of keys that only grows: a session that gets news while the review is
  open is appended, so pages keep their index. A session read earlier that gets news again is
  not moved (it shows in the list).
- Header: close, title, `i de N · host · project · time`, status, **Abrir sesión**
  (`SessionScreen`), `›` next; story-style progress segments. Last page: `_Done`.
- `ChatTab.selectable: false` in the review: `SelectionArea`'s
  `TapAndHorizontalDragGestureRecognizer` declares victory on any horizontal drag on Android and
  would eat the page swipe. Copying text needs the full session.
- Tests: `test/ui/review_screen_test.dart`.

## Questions icon in Agentes and in the review (1.37.0, 2026-12-31)

Client only: no contract, wire or daemon change.

- `QuestionsBadge` (`ui/widgets/questions_badge.dart`) is the icon + count of the chat header, now
  shared. `SessionRow`, `QuestionCard` and `ApprovalCard` take it as `badge`.
- Agents list: counts `boardProvider` questions only (what the Panel can answer), not the owner
  team asks: those would need team reads per listed agent and are answered in Equipo or the chat.
- Its tap sets `panelFocusProvider`: `AppShell` selects the Panel, `PanelScreen` drops a filter on
  another host, scrolls to the top and lists that agent's questions first, all of them
  (`questionsFirst`). A tap on the bottom bar clears the focus.
- Review: `_QuestionsStrip` under the header (the header row has no room for another 44 px target),
  same count as the chat badge (`agentQuestionsProvider`), opens `SessionScreen`.
- Tests: `test/ui/questions_icon_test.dart`.

## Demo mode (1.35.0, 2026-12-23)

For the Play production review (reviewers have no agentd host) and for people trying the app.
Client only.

- `ui/demo_mode.dart`: `DemoControl` (`active`, `setActive`) in `demoControlProvider` (null in tests,
  the `AGENTD_APP_FAKE` build and the car engine: then nothing is offered), `DemoBanner`,
  `DemoStartButton`, `NoHostsHint`.
- `main.dart`: `DemoRoot` keeps the flag (SharedPreferences `agentd.demo.v1`) and rebuilds the app
  under a new `ProviderScope` keyed by the mode: `buildDemoApp` (no overrides = the fakes) or
  `buildApp` on the real `AppData`, created on first use so a demo start opens no connection. The
  real scope gets the app lock status read at start, so coming back from the demo is locked again
  when a lock is set.
- Entry points: Panel empty state when the hosts list loaded empty (`noHosts`), Hosts empty state,
  Ajustes > Demostración. `AppShell` shows `DemoBanner` above the tabs while active.
- Tests: `test/ui/demo_mode_test.dart` (`Fakes` takes `boards` for an empty Panel).

## New icon and privacy link (1.35.1, 2026-12-23)

- Launcher icon from the agentd repository's `packaging/icon/` SVGs (the refined logo, light
  variant: blue mailbox with `>_` and an orange flag on white). Rendered with inkscape:
  `ic_launcher` (legacy, `agentd-icon.svg`), `ic_launcher_foreground` (108 dp canvas,
  `agentd-foreground.svg`), new `ic_launcher_monochrome` for the Android 13 themed icon
  (`agentd-monochrome.svg`), adaptive background `#FFFFFF`; the iOS AppIcon set is the full icon
  flattened on white without alpha. The status bar icon `ic_stat_agentd` (white `>_`) stays.
- Ajustes > Información > Política de privacidad opens `privacyPolicyUrl` through
  `urlLauncherProvider` (Play asks for the policy inside the app too). Test:
  `test/ui/privacy_link_test.dart`.

## Agent accounts (1.36.1, 2026-12-26)

AGED-US-0089. The daemon reports `SessionInfo.account` `{id, label?, color?, source}` and the event
`session.account {account}` (null = unknown); older daemons send neither and the UI stays as before.

- Wire `AgentdAccount.parse` (an invalid id is unknown, a malformed color is dropped),
  `SessionAccountEvent`; contract `AgentSession.account` (`AgentAccount`). Every place that copies a
  session carries it; the event can clear it.
- `ui/widgets/account.dart`: `accountColor` (configured, else 32-bit FNV-1a of the id over the 8
  hues agentd-desktop uses, same order), `accountConfiguredColorProvider` (one id = one color across hosts),
  `AccountChip`, `AccountStripe`. The chip text uses the theme's text color, so any configured
  color stays readable.
- Agentes: `AgentsGrouping.profile` (`groupByAccount`: host + id, "Sin perfil" last), offered only
  when some session has an account, and the filter row from two accounts on.
- Session: the chip sits in the tab row, not next to the name: on the terminal tab the name shares
  its row with the status, mode and menu. ACP sessions have no tabs, so theirs is next to the name.
  The terminal frame keeps the same widgets with or without account, so a late detection does not
  restart the terminal.
- Tests: `test/ui/account_test.dart`, `test/data/sessions_repository_test.dart`.

## Watch subscriptions (1.37.0, 2026-12-30)

Phase 4 of agentd's watch subscriptions; contract: `docs/design/api/watch.md` of the agentd
repository. Needs an agentd that is not released yet.

- Wire: `AgentdClient.watch(action, ...)`, `AgentdWatchSource` / `AgentdWatchSub` /
  `AgentdWatchResult`, `WatchChangedEvent`. `hook_token` (a secret, sent over SSH) is not parsed.
- `data/watch_repository.dart`: hidden (`WatchService.unsupported`) without `info.features`
  `watch`, without `HostConfig.canWatch`, or when the daemon answers `forbidden` / `invalid`;
  `not_ready` is `stopped`. `decide` refuses an empty hash: over SSH the daemon would take it as
  "whatever waits now".
- `watchProvider(host)`: read again on `watch.changed`; the screen also refreshes every 10 s while
  it is on top and the app in front (counters have no event). A failed refresh keeps the list.
- `ui/screens/watch_screen.dart`: `WatchScreen`, `WatchSourceScreen` (review text as plain
  monospace; the hash sent is the one of the answer on screen; `conflict` reloads and never
  retries), `WatchSubscribeSheet`. Approving goes through `AppLockRepository.authenticate`, also
  when the app lock is off; a dialog without biometrics.
- No duplicated attention: a proposal is already a question in the Panel, so its count is only on
  the host's row in Ajustes. `openWatchProposal` matches that question by
  `WatchSource.questionId` and opens the review instead of the answer sheet (the question's text
  may be cut, and the sheet has no biometric prompt). If the host can not be read, or does not
  send the id, the sheet opens as before.
- Android Auto, CarPlay and the voice mode (`CarHub`) refuse to answer that question and send the
  user to the phone; also when the host can not be read and the question has the
  Aprobar / Rechazar options.
- Creating a source is not offered (the daemon takes `source_add` only on the host).
- Tests: `test/data/watch_repository_test.dart`, `test/ui/watch_screen_test.dart`.
