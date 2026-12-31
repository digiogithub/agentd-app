# agentd-app

Mobile client (Android and iOS) for coding agents over SSH: a work dashboard and one inbox of
agent sessions across hosts (agentd, zellij, tmux, plain SSH shells), chat view, terminal,
approvals, the agentd mailbox and host provisioning. The desktop client is a separate native app; this project has no
desktop targets.

Two transports:

- **SSH** (everything): the app generates an ed25519 key on the device (secure storage), trusts
  host keys on first use and talks to the agentd daemon through its unix socket over SSH.
- **agentd-relay** (agentd sessions only, no SSH, no open port on the host): the host's daemon and
  the phone both dial out to a self-hosted `agentd-relay`; the tunnel is end-to-end encrypted
  (Noise) and the relay only forwards bytes. See "Relay hosts" below.

Plan and architecture: `docs/plan.md`.

## Development

```sh
export PATH=/apps/flutter/bin:$PATH
flutter analyze
flutter test
flutter run                                    # real repositories
flutter run --dart-define=AGENTD_APP_FAKE=true # in-memory sample data (demos, screenshots)
flutter build apk --debug
```

Tests never run real agent CLIs or installers; the data layer is tested against a fake daemon
and fake remote shells.

## Release

After pushing a `vX.Y.Z` tag (same version as `pubspec.yaml`), run `scripts/release.sh` on the tagged
commit. It builds the split APKs signed with the upload key (`android/key.properties`,
`docs/signing.md`), writes `dist/release-<version>/` (`agentd-app-<version>-<abi>.apk`, `SHA256SUMS`,
notes from the commits since the previous tag) and publishes them as the latest GitHub Release.
The agentd website links the latest GitHub Release automatically, so keep the asset names.
It also writes two Google Play bundles, not attached to GitHub (versionCodes above the APKs):
`agentd-app-<version>-<6000+build>.aab` for internal testing, with the Android Auto Panel, and
`agentd-app-<version>-<5000+build>.aab` for production, without it (Play accepts the Panel only in
internal and closed testing). Upload them with `scripts/play-upload.sh` (below) or by hand.
`scripts/release.sh --dry-run` builds and checks without publishing.

### Play upload without the browser

`scripts/play-upload.sh [--dry-run] [--track internal] [--notes FILE] [--notes-es FILE] [--no-review] [vX.Y.Z | FILE.aab]` uploads
`dist/release-<version>/agentd-app-<version>-<code>.aab` with the Android Publisher API v3 (bash,
curl, openssl, jq): opens an edit, uploads the bundle (resumable), sets a `completed` release named
`<code> (<version>)` on the track (default `internal`) with en-US notes from the `feat`/`fix`
commits since the previous tag (500 characters max; `--notes` replaces them) and commits the edit.
`--dry-run` validates the edit and deletes it: nothing reaches testers. The version defaults to the
tag on HEAD. `--track production` takes the bundle without the Panel. A review in progress is never
cancelled (the commit fails instead); after a rejection Play only takes `--no-review`, and the
changes are then sent from Play Console > Publishing overview. Publishing is outward-facing: run it only with José's OK.

It authenticates as a Google service account. One-time setup (Play Console admin):

1. Google Cloud console: pick or create a project, enable **Google Play Android Developer API**.
2. IAM > Service accounts: create one (e.g. `agentd-app-play`, no project roles), then Keys > Add key >
   JSON, and download it.
3. Play Console (DIGIO account) > Users and permissions > Invite new users: the service account
   email; App permissions: `es.digio.agentd` with "Release to testing tracks" (add "Release to
   production" only if it should ever publish there). Send the invite; no acceptance is needed.
4. Store the key outside the repository, readable only by you:
   `install -m 600 -D ~/Downloads/<key>.json ~/.config/agentd-app/play-service-account.json`
   (or point `PLAY_SERVICE_ACCOUNT_JSON` at it). The script refuses a key that is not 0600/0400 or
   that lives inside the repository, and never prints the key or the token.
5. Check with `scripts/play-upload.sh --dry-run vX.Y.Z` (the bundle must have a new versionCode).

iOS (App Store): on the Mac, `flutter build ipa --release --export-options-plist=ios/ExportOptions.plist`
from the tagged commit writes `build/ios/ipa/agentd_app.ipa` (bundle id `es.digio.agentd`, DIGIO team
`LRE923483J`, automatic signing), uploaded to App Store Connect by José (Transporter or `altool`).

## Demo mode

Without hosts, the Panel and Hosts screens offer **Probar la demostración**: the app restarts on
in-memory sample data (hosts, agents, questions, mailbox, teams) and never opens a connection. A
banner on top says so and **Salir** goes back to the real hosts; Ajustes > Demostración toggles it
too. The choice survives a restart. It is how store reviewers and people without an agentd host
see the app. Developers can still build straight on the sample data with
`--dart-define=AGENTD_APP_FAKE=true`.

## Privacy

The app talks only to your hosts (SSH or your agentd relay); Firebase Cloud Messaging carries the
push notifications. The policy is at https://digiogithub.github.io/agentd/privacy/ (Spanish:
`/agentd/es/privacy/`), linked from Ajustes > Información and from the Play listing.

## Review the agents with news

When agents have new screen text you have not seen (the dot of the list) or wait for an answer,
the Agentes tab shows **Revisar novedades · N** under the filters. It opens one full-height card
per agent: its chat scrolls vertically, a horizontal swipe (or the `›` button) moves to the next
agent. Agents waiting for an answer come first, then the most recently updated. A card you reach
is marked read on the daemon, as opening the session does. You can answer the question or send a
prompt on the card; **Abrir sesión** opens the full session (terminal, text selection). Agents
with news while the review is open are added at the end; after the last card, **Al día**.
When the agent of the card has questions pending for you, a strip under the header says how many;
tapping it opens the full session, whose header icon answers them.

## Agent accounts (profiles)

When you run the same harness with several accounts, the app shows which one each agent uses (the
agentd daemon detects it; with older daemons nothing changes). In the Agentes tab each card has a
stripe of the account's color and a chip with its name; **Perfil** groups the list by account, and
with two or more accounts a row of chips filters it (**Todos los perfiles** clears it). An open session shows the
chip next to its tabs, a soft tint in the header and a thin border on the terminal. The color
comes from the daemon's `[accounts.<id>]` config, or is derived from the account id.

## One prompt to several agents

In the Agentes tab, the checklist button of the header (**Seleccionar varios**) turns the list
into checkboxes: a tap picks a session instead of opening it. Quick picks under the filters
select every session shown (**Mostrados**, the filter and the search apply), every session of
one host (when more than one host has sessions that can be picked) or none. The bar at the
bottom sends the text as a prompt to each picked agent at once.

- Only agentd sessions that are running can be picked, on hosts where this device may operate.
  zellij, tmux and terminal-only rows, finished or starting sessions and view-only relay hosts
  are listed but disabled, with the reason.
- An agent that is working gets the prompt anyway (as in the chat); the others get it normally.
- Agents that took the prompt are unselected and counted in the confirmation. Agents that
  refused it stay selected, named with the cause, so you can retry. When all took it, the draft
  is cleared and the selection mode ends. Leaving the mode clears the selection.

## ACP sessions (agentd 0.23+)

Nueva sesión has a **Modo** for agents launched with agentd: **Terminal** (the PTY with screen reading, chat and
terminal) or **ACP** (the agent's Agent Client Protocol adapter: no terminal, chat only). ACP is disabled, with the
reason, when the host's daemon does not offer it (`info.features` "acp") or the agent has no ACP adapter there
(`harness_bins[].acp_available`). The initial choice comes from Ajustes > **Modo de lanzamiento por defecto**
(Terminal by default). An ACP session opens as chat only (no Chat/Terminal selector; links to the terminal open
the chat); permission requests are the usual option buttons and Detener interrupts the turn. Lists mark these
sessions `ACP`.

## Chat: select, copy, tool calls and code

- Long-press any text of the chat (your prompts, the agent's answer, the output of a tool, code)
  to select it; drag the handles to extend the selection over several paragraphs or entries, then
  **Copy**. **Select all** takes the whole chat that is loaded. The composer takes a paste as any
  text field.
- A tool call of the agent is one card: its name, then, expanded, the whole call (also when the
  command spans several lines) and its output. Calls still being written and MCP calls are cards
  too; none of it shows as prose.
- With agentd 0.14 or later on the host the chat comes from the agent's own transcript (Claude
  Code, Codex): tool output always inside its card, the answer in Markdown and the agent's reasoning
  as a folded **Razonamiento** card. While the agent works, its newest tool call shows a spinner.
  With agentd 0.14.1 only what changed is fetched and long outputs come cut; opening the card loads
  the whole output. Older daemons: the app groups what the screen shows.
- Code in the agent's answer is a block in a monospace font, as written (no markup), that scrolls
  sideways and has a copy button. This needs agentd 0.8.2 or later on the host; older daemons
  show code as plain text.
  When prose was taken for code, the button next to copy shows the block as normal wrapped text
  (and back); copy still copies the original.
- Ajustes > Vista chat > **Ocultar herramientas** (off by default) makes chats show only your
  prompts and the agent's text with its code blocks: tool calls, reasoning and status notes are
  hidden. Each chat can show them again from Más acciones > **Mostrar herramientas** (that chat
  only, not saved). While the agent works with its last steps hidden, one row with a spinner names
  the tool it is running. Same behaviour as agentd-desktop.

## Terminal

Tap the terminal to open the phone's keyboard; it types straight into the session. The key bar
(Termux style) has `esc tab ctrl alt altgr home end ~` and `← ↓ ↑ → pg↑ pg↓ | ⏎`. ctrl, alt and
altgr apply to the next key, from the bar or the keyboard (ctrl then `c` = ctrl-c); a long press
locks one until tapped again. altgr follows the Spanish layout (`2` → `@`, `e` → `€`, `º` → `\`).
Keys are written to the session's terminal directly, so ctrl-c always gets through. Observar is
read-only. The arrow at the bar's right hides it (a small arrow over the terminal brings it back);
the choice is kept.

## Panel (work dashboard)

The first tab. It shows, across every connected host whose agentd has the
work dashboard (op `board`, agentd 0.8.0 or later):

- **Te esperan**: what needs you. Questions agents asked with `agentd ask` (mailbox messages of
  kind `question`), menus on an agent's terminal (permissions, questions, plans) and tasks an
  agent marked as blocked. The first two are shown; the rest open with "N más".
- **Agentes**: one card per agentd session with the progress of its plan (`done / total`,
  cancelled tasks do not count) and the task in progress. Agents that reported no tasks show
  their status and last line.
- Counters (te esperan, tasks in progress, tasks pending) and a host filter.
- Pull down to ask every host again. Coming back to the app does the same, and an event
  subscription that waits to reconnect (after the relay dropped in the background) reconnects
  at once.
- **Backlog** (one section per host, agentd 0.9.0 or later): notes and future tasks you write
  down on the host. **Añadir nota** takes a title and an optional detail; tapping a note edits,
  deletes (after a confirmation) or reopens it. **Asignar** hands an open note to a running
  agent of the same host as a *pendiente* or *en curso* task: the agent is told through its
  mailbox, the task shows in its plan as "Del backlog", and the note becomes *hecha* when the
  agent finishes it. Notes live in the daemon, so the desktop app and `agentd note` see the same
  list. Hosts with an older agentd, and relay devices that are guests, view-only or limited to
  some sessions, have no Backlog section.

Answering without opening the session:

- A question opens a sheet. Tapping one of its options answers it through the mailbox. Your own
  text goes where you choose: **Buzón** replies to the question (the agent gets the reply when
  it is free); **Prompt** types the text in the agent's terminal now, even while it works, and
  then records it as a quiet reply (`reply` with `notify: false`), so the question closes
  without the text being typed twice.
- A permission menu has **Sí** / **No**; other menus list their options in a sheet. Both use
  `act choose` with the menu's revision and epoch, so a screen that changed is refused.
- A card opens the agent's task view: tasks grouped as en curso / bloqueadas / pendientes /
  hechas / canceladas, its open questions, and a message box to its mailbox or its prompt.

Only agents write tasks (`agentd task ...`, MCP `agentd_tasks_set`): the app never adds or edits
them (assigning a backlog note asks the daemon to add that one task). Hosts whose daemon has no board yet list their agentd sessions with status and preview.
Relay devices follow their scope: `view` reads the Panel but can not answer or write; questions
are only shown to owner devices (the daemon filters them).

**Questions of one agent.** A question push opens the agent's chat; its header then shows an icon
with how many questions of that agent wait for you: its open mailbox questions and its team asks
waiting for your decision as owner (terminal menus already show in the chat, blocked tasks and
asks to review stay in the Panel and Equipo). Tapping it opens **Preguntas de <agente>** with the
same question cards (answered with the Panel's sheet) and owner cards (Confirmar / Rechazar /
Reenviar) as Equipo; answering the last one leaves the screen empty, and **Abrir chat** goes back.

In the Agentes tab, the card of an agent with open mailbox questions shows the same icon with their
number. Tapping it goes to the Panel with that agent's questions first, ready to answer; changing
tab brings back the usual order.

## Push notifications

With the app closed or disconnected, a host can still tell the phone that an agent needs a
decision: an `agentd ask` question to you, or a permission dialog. The daemon sends it through
Firebase Cloud Messaging (agentd 0.10.0 or later with `[push]` enabled and a service account key on
the host); tapping it opens the app on the Panel (question) or on that agent's chat (permission).
The app registers itself on every agentd host it connects to; Ajustes > **Notificaciones push**
turns it off. Builds without a Firebase config (`android/app/google-services.json`, not in git) run
without push: see `docs/push.md`.

Battery: with push working, a host is disconnected after one minute in the background (questions
and permission dialogs keep arriving by push) and connected again when the app comes back. In the
foreground the app limits how often it asks a busy agent for its screen and the mailbox.
Ajustes > Apariencia: dark, light or system mode, each with its color scheme (dark: default, Moka,
AMOLED black, Solarized, Nord, Gruvbox, Dracula; light: default, Cream, Latte, Solarized).
Ajustes > **Ahorro de batería** (Bajo, Medio, Alto) stretches those intervals and disconnects sooner;
the installed version is shown below it.

## Voice mode (Bluetooth headphones)

Hands-free use without looking at the screen: the launcher icon **agentd voz** (or "Hey Google,
abre agentd voz", or Ajustes > Modo voz) starts it. One headphone press talks, a double press
repeats. Say "agentes", "pendientes", "conclusión", "opciones", "opción dos", "dicta …",
"nuevo agente en <proyecto>", "para", "ayuda" or "salir"; every send is read back and confirmed.
Google TTS and speech recognition, headset mic while listening. Details and limits:
`docs/voice-mode.md`.

## Android Auto

The Panel on the car screen: agents waiting for a decision (listen and answer by voice), blocked
tasks and the other agents; per agent, "Escuchar conclusión" (read aloud), "Últimas líneas" and a
dictated instruction. Questions and permission menus also arrive as messaging notifications that
Google Assistant reads and answers by voice ("dos", "sí", or the option's words; free words answer
the question or go to the agent as an instruction). Works with the app closed (it has its own
connection). The car Panel needs the Play build (internal testing): a sideloaded APK gets only the notifications in a real car, even with Android Auto's "Unknown sources". Details and
a Desktop Head Unit test: `docs/android-auto.md`.

## CarPlay

The same car Panel on iOS (1.29.0): agents waiting for a decision, blocked tasks, the other agents;
per agent its options (tap to answer), "Escuchar conclusión" and "Últimas líneas", read aloud. No
dictated replies or car notifications yet (they need SiriKit). Needs Apple's CarPlay communication
entitlement on a device, so Release builds (App Store) leave it out until Apple grants it: the scene
is there but CarPlay does not list the app. Details: `docs/carplay.md`.

## Relay hosts

1. On the host: `[relay] enabled = true` and `url = "wss://relay.example"` in
   `~/.config/agentd/config.toml`, then `agentd relay invite [--scope view|operate|admin]`.
2. On the phone: Hosts > + > **Invitación relay**, tap **Escanear QR** and point the camera at the
   QR that `agentd relay invite` prints, or paste the `agentd://relay?...` link (or open
   it on the phone: Android and iOS register the `agentd://relay` link), give the device a name,
   **Emparejar**, and approve on the host (`Approve? [y/N]`).
   The link may be pasted as the terminal shows it: the `Link:` prefix, the text after it and
   line wraps are ignored. A failed pairing stays on screen with its reason and a **Reintentar**
   button; "El host no está conectado al relay" means the host's daemon is not linked to the
   relay (`agentd relay status` on the host), so no invite can work until it is.
3. The host appears with a `relay` tag and its scope. Only agentd sessions are listed (no
   zellij/tmux/shells/provisioning/folder browser/image upload: those need a shell, SSH only).
   The UI follows the scope the host granted: `view` = read-only chat, approvals shown but not
   answerable, terminal observe only; `operate` = prompts, approvals, terminal control, mailbox,
   new sessions (alias or absolute folder, harness from the host's profiles), "Solo terminal" (a
   login shell managed by agentd, daemons with `run_shell`) and Terminar, owner devices only
   (guests never launch nor terminate; daemons before that rule ask for `admin`); `admin` = also
   devices, labels and configuration. Agent tiles follow the daemon's own lookup of the CLIs
   (`info.harness_bins`): "no encontrado en el host" disables Lanzar. The daemon enforces the
   same rules. On an SSH host whose detection failed, Nueva sesión uses the same daemon
   lookup, shows unknown agents as "sin detectar" (not "Instalar…") and detects the host again.

Each pairing generates a new X25519 device key for that host (secure storage, never leaves the
phone); removing the host deletes it (revoke it on the host too: `agentd relay devices revoke`).
Protocol and code: `lib/src/relay/` (Noise IK / IKpsk2, stream mux, WebSocket), interop pinned by
the Go vectors in `test/relay/testdata/noise_vectors.json`. Optional live test:

```sh
AGENTD_RELAY_TEST_INVITE='agentd://relay?...' flutter test test/relay/ws_test.dart
```

(an invite from a throwaway daemon: `agentd relay invite --no-approve --scope admin`; the test
starts and removes a `sh` session).

## App lock (PIN and biometrics)

The app reaches the computers where your agents run, so it can lock itself. Ajustes > Seguridad >
**Bloqueo de la app** turns on a 6-digit PIN (typed twice; repeated or consecutive digits are
refused) and, when the phone has them, unlocking with fingerprint, face, Touch ID or Face ID (the
PIN always works). With it on, the app asks at start, as soon as the screen turns off (iOS: the
device locks) and when it comes back after a minute or more in the background. The lock only
covers the screen: connections, notifications, a running voice mode and Android Auto keep going.
Notifications have no Reply on the phone (open the app to answer); Reply only shows while Android
Auto is connected. The voice mode starts from its launcher icon or the headset only after the app
has been opened and unlocked once since the phone (or the app's process) started. Turning
it off or changing the PIN asks for the current one. After five wrong PINs the next try waits
30 s, then 1, 5 and 15 minutes and one hour, also across restarts. A forgotten PIN has no
recovery: clear the app's data or reinstall it, then add the hosts again.

## Image uploads

The extension sent comes from the image's bytes (PNG, JPEG, GIF, WebP), not its name: the picker
scales pictures to 2048 px and may re-encode a screenshot `.png` as JPEG, which the daemon refuses
when the extension does not match. HEIC and other formats are refused when picked, with the reason.

## Step-up approval key (alchemai-sentinel, debug only)

A second hardware key, separate from the team device key, that signs only after a strong biometric
check for each signature (Android Keystore, StrongBox or TEE, invalidated when fingerprints change;
software keys refused). With it the phone approves alchemai-sentinel step-up requests: it verifies
the broker's signature over the bytes it received, parses them strictly and signs the same bytes.
For now only a debug build shows Ajustes > Depuración > **Clave de aprobación** to create the
key and approve a sample or pasted request; iOS is not done yet. Requests that arrive through
agentd (op `approvals`, agentd with the approval transport) show on the Panel as **Aprobación**
cards and in a push that opens the card: it verifies the request against a pinned broker, shows
all of it (argv one per line, scripts, allowed commands, hidden characters as `<U+XXXX>`) and
offers **Aprobar con huella** only after the end was on screen; **Rechazar** is one tap. Brokers
are enrolled in Ajustes > Aprobaciones > **Brokers de sentinel** (scan the QR of
`sudo sentinel device add`, one new attested key per broker, compare the code on both screens). Details, errors and the push latency
measurement plan: `docs/approval-key.md`.

## Paired devices

Ajustes > **Dispositivos** lists the connected hosts that run agentd; each one opens the devices
(over the relay this needs agentd 0.9.0 or later on the host; older ones refuse the list)
paired with it through agentd-relay (name, platform, scope, guest, session limits, last seen,
connected). **Revocar** asks for confirmation and closes that device's access until it is paired
again with a new invite. Over SSH every device is listed and revocable. Over the relay an owner
device with the `admin` scope (not limited to some sessions) sees and revokes all of them; any
other device sees only itself and may revoke only itself. Revoking the phone you are holding
removes the host from the app (the dialog says so): pair it again with `agentd relay invite`.


## Watch subscriptions

Ajustes > Suscripciones lists the hosts whose agentd serves watch subscriptions (agentd-watch: it
reads commands, webs, mail and other sources, and leaves a notice in the mailbox of the subscribed
agents). It needs SSH, or an owner relay device with the operate scope and no session limit;
elsewhere, and with an older agentd, the section is hidden. If the service is stopped the screen
shows how to start it.

- **Por revisar**: sources proposed by an agent. **Revisar** shows the whole text the host wrote
  about it; **Aprobar** asks for the fingerprint or face (a confirmation on a phone without one),
  because the source then runs unattended with your permissions. If the proposal changed meanwhile,
  nothing is sent and the new text is shown. Answering its question in the Panel opens the same
  screen; from the car or the voice mode it can not be answered.
- **Agentes suscritos**: pause, resume, renew or cancel a subscription.
- **Fuentes**: state and last error, subscribe a running agent (with a filter you can try first),
  see what it does, remove it.

New sources are created on the host (`agentd watch`) or proposed by an agent, not in the app.

## Team channels: device key (M1)

Each install has one team device key (ECDSA P-256, `es256`) that signs approvals, roster updates
and join confirmations. It lives in the platform keystore and is never exported: Android Keystore
(StrongBox when present, else the TEE), iOS Secure Enclave (a software keychain key on the
simulator). No biometric prompt per signature in v1. The pure Dart core (`lib/src/team/`) builds
the canonical statements, verifies signatures and the admin-signed roster chain, and is checked
against agentd's Go test vectors (`test/team/testdata/statements.json`).

## Equipos (team channels)

When a host's agentd is linked to a team (`agentd team join`), the app shows it in Ajustes >
**Equipo** (one row per team and host, with its link state and how many validations wait for you)
and, when something waits, a banner on the Panel ("N validaciones de equipo pendientes"). A team
push (`team_ask`, `team_confirm`, `team_group_request`, `team_lease`) opens the same screen. **Equipo** has five tabs:

- **Pendientes**: cross asks that need you. As a reviewer you read the whole question and answer
  Aprobar / Rechazar / Pedir cambios with an optional comment; the answer is signed with this
  device's key and the asking agent only sees it after its owner confirms. As the owner you see the
  reviewer's decision and text (framed as another person's text) and Confirmar / Rechazar with an
  optional instruction for the agent, or forward the ask to `@user` / `area:x`. With the team
  policy `owner_first` you also approve your agent's question before reviewers see it. Closed asks
  are listed collapsed.
- **Tablero**: by default the sessions of your groups (pick one group, or the whole team as an
  admin); per person their sessions (status, task progress, blocked tasks), open asks, and
  shared resources with their leases; stewards and admins can force a release (signed). A lease
  shows who asked for it and the holder's answer (lo libera, lo liberará en N min, se niega, sin
  respuesta); when the request is escalated to the owner and the stewards (deadlock, refused,
  unanswered, eta passed) the card is marked until the lease is granted again or ends. When the
  lease is held by one of your sessions you answer for it: Liberar, Dar plazo (15 min to 2 h) or
  Negarse; the session is told what you answered.
- **Grupos**: the team's groups (from the roster or created by members). Join an open group, ask
  to join an approval group, leave a group or withdraw a request; owners and admins approve or deny
  join requests (counted on the tab and in Pendientes); "Crear grupo" with a name, display name and
  join mode (open, approval, closed). Every action is signed with this device's key. People the
  roster lists for a group cannot leave it from the app.
- **Miembros**: the roster, this device's key and "Registrar este dispositivo" when it is not in
  the roster yet; admins approve pending members (with a role and areas) and devices, which signs
  the next roster version. A device of an admin member is approved as an admin device by default
  (it can sign the roster, e.g. your desktop); "Hacer administrador" / "Quitar admin" changes an
  admin member's device later, and the team's last admin device cannot be removed.
- **Salida**: messages of sessions with outbound review, sent or dropped by you.

**Miembros** also lists the **Agentes del equipo** (every agent joined to the team that you may see:
person, group, channels and status) and the **Proyectos recordados** of the host: project
directories whose earlier agents were in the team. A new agent started there asks you (a normal
question card: Sí, Sí y recordar, No) whether it joins; with **Recordar** on it joins without asking,
and **Olvidar** stops asking. Both sections need agentd 0.22 (`team_agents`, `team_projects`).

A message a person of the team writes to you (`team:<team>/@you`) shows on the Panel as a
**Mensaje de equipo** card (sender, team, subject and the text, marked as that person's, not your
agents'), counted in "Te esperan", with a push (`team_direct`) that opens the Panel. **Asignar** hands
it to a running agent of that host (agents already in the team first): one that is not in the team
joins it on the channels you tick (by default the ones remembered for its project, else the first
channel you can read), and the agent can answer it. **Descartar** marks it read. Needs agentd 0.22
(`team_assign`) and, through the relay, a device with the operate permission.

A host can be in several teams, on different hubs. Ajustes > Equipo > **Unirse a un equipo** redeems
an invite (`agentd://team?...`, pasted, scanned or opened from another app) on the host you pick: it
shows the team and its hub first, and then an admin of the team has to approve it (with the hub's
bootstrap invite you create the team instead). The invite works once and is never stored. Each team
shows its hub (relay and start of the route). The link-off button of the team screen takes the host
out of the team (agentd with `team_unlink`): its sessions leave the channels, unsent messages are
dropped and open questions cancelled; coming back needs a new invite.

In a session, Más acciones > **Equipo** joins the agent to the team: at most one of your groups
(which offers that group's channels besides the team-wide ones), channels, permissions (post,
direct messages, asks, resources, board; read is always on), what reaches it (mentions, digest,
everything) and whether its messages leave directly or after your review.

The **Buzón** marks team mail: a message from another member shows its sender as
`user/session · team` with an "Equipo" tag and its `#channel`; a message an agent sends to the team
shows the outbox state (Pendiente de envío, En revisión, Enviado al equipo, Envío fallido) instead of
the mailbox one (agentd lists only the ones held in the outbox, see Salida); a notice agentd typed into a session (a lease or group request) comes from
"agentd · equipo" with an "Aviso de equipo" tag, and the answer to a team ask is tagged "Respuesta de
equipo".
