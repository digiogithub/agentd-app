# Step-up approval key (alchemai-sentinel)

The phone side of alchemai-sentinel's step-up v2 approvals (milestone B0, story SEN-US-0088). An
agent under agentd asks the Sentinel broker for a secret or a privileged command; the broker signs a
request; the phone verifies it, shows it and approves it with a fingerprint by signing the same
bytes with a hardware key. Contract, decisions and vectors live in the alchemai-sentinel repository:
`docs/broker-protocol.md`, `docs/adr/ADR-009-*`, `docs/adr/ADR-010-device-key-approvals.md`,
`internal/stepup/` (Go reference), `internal/stepup/testdata/vectors.json` (copied unchanged to
`test/stepup/testdata/`).

Status (1.31.0): key, verification module and a debug-only screen. No card in the normal UI, no
agentd transport, no enrolment flow yet (SEN-US-0100 and the agentd contract come later).

## The key

A second P-256 key, separate from the team device key (`agentd/devicekey` is unchanged).

- Android (`android/.../devicekey/ApprovalKeyChannel.kt`, channel `agentd/approvalkey`): alias
  `agentd_stepup_approval_key_v1` in the AndroidKeyStore, StrongBox when the device has it (falls back
  to the TEE if StrongBox refuses), `setUserAuthenticationRequired(true)`, per-use strong biometric
  (`setUserAuthenticationParameters(0, AUTH_BIOMETRIC_STRONG)`; before Android 11
  `setUserAuthenticationValidityDurationSeconds(-1)`), `setInvalidatedByBiometricEnrollment(true)`.
  After creation the key is read back: a software key, or one without per-use authentication, is
  deleted and refused (`software_key` / `keystore`). Creating it needs a strong biometric enrolled.
- Every signature goes through `BiometricPrompt` (`BIOMETRIC_STRONG` only, no device credential,
  confirmation required) with a `CryptoObject` around the `Signature`: the keystore only signs after
  that prompt, one prompt per signature.
- iOS: not implemented (the Dart port answers `unsupported`). The Secure Enclave equivalent is
  `SecAccessControl` with `.privateKeyUsage` + `.biometryCurrentSet`; it waits until iOS push exists
  and can be tested.
- Not verified on a real phone yet: per-use authentication with a signature operation, StrongBox
  accepting per-use keys, invalidation after enrolling a new fingerprint. The debug screen is for that.

Errors (`ApprovalKeyException.code`, Spanish text in `userMessage`): `cancelled`, `no_biometrics`
(none enrolled), `no_biometric_hardware`, `locked_out`, `invalidated` (biometrics changed: delete,
create and enrol again), `software_key`, `no_key`, `busy`, `biometric`, `keystore`, `unsupported`.

## Verification (`lib/src/stepup/stepup.dart`)

- `verifyEnvelope(envelope, brokerSpki:, now:)`: envelope with exactly `v, request, broker, sig`; the
  broker kid must be the enrolled key's; the ES256 signature is checked over
  `alchemai-sentinel/step-up/v2 LF request LF <received bytes>` BEFORE the bytes are read; then the
  request is parsed strictly (UTF-8, exactly the v2 fields, known kind and effect, Go
  `Request.Validate` rules, no NUL) and must be canonical: the Dart encoder (`encodeRequest`, a copy
  of Go `encoding/json` with HTML escaping off, Go 1.22+ escapes) must give the same bytes, which also
  refuses whitespace, reordering and duplicate keys. Past `expires` (phone clock) it is refused.
- `approveEnvelope`: signs `... LF approve LF <received bytes>` with the approval key and checks the
  signature against the key before returning `{"v":2,"id","decision":"approve","device","sig"}`.
  `denyEnvelope` is unsigned (contract).
- The encoder is used only to check and to build samples; the bytes approved are always the
  received ones.
- The request carries `scripts[].text` (the whole pinned script or `""`; refused when its SHA-256
  is not `sha256` or it is over 16 KiB) and `allows[]` (window commands: effect `read|modify`,
  printable-ASCII `command`, clean absolute `dirs`, `open`; only for a window, at least one, the
  request effect is the worst of them).
- `displayText(s, lines:)` is the contract's Display rule (Go `stepup.Display`): an allow-list
  (printable ASCII and the Latin-1 letters stay), a tab is `→` plus three spaces, a newline is one
  only in script text, everything else `<U+XXXX>` (runs `<U+XXXX*n>`), and `<U+` itself is
  `<U+003C>`. Shared cases: `test/stepup/testdata/display-vectors.json`.

## Approval card (SEN-US-0100, `ui/screens/approval_screen.dart`)

Transport: agentd's typed approvals (agentd `docs/design/api/approvals.md`). The board carries the
pending approvals (`HostBoard.approvals`, no envelope; the Panel lists them first as
**Aprobación** cards); the board repository subscribes to `approval` events when `info.features`
has `approval`. Opening a card reads the envelope with op `approvals`, picks the pinned broker by
the kid the envelope names (`stepup/broker_pins.dart`, secure storage), verifies it, and draws only
the verified request:

- Always host, kind, effect, project, profile, user, secrets, duration; `declared` under
  "Declarado por quien pide (no verificado)". `run`: argv one argument per numbered line, cwd, and
  for each script its path, the first 16 digits of the digest, the number of lines and the whole
  text, or the warning that the text is not shown. `window`: every allowed command with its effect
  and dirs, and the warning on `open` ones. `export`: the value cannot be taken back.
- Duration (`stepup/card_text.dart`): "Puede ejecutarse una vez, en cualquier momento hasta las
  HH:MM (en N h). Si entonces sigue en marcha, se detiene."; n uses, "Destruye algo." for
  `destroy`, the line on files past one hour, the date when it is not today. It counts from the
  phone's clock and is redrawn every 15 s; never "runs now".
- Every request string goes through the Display rule, in JetBrains Mono with ligatures off, left
  to right, wrapped; a wrapped line has no gutter mark, so it never looks like a new line. Nothing
  is cut; the card is not lazy.
- **Aprobar con huella** is enabled only when the request verified, is not past `expires`, and the
  end of the card has been on screen; one biometric prompt signs the received bytes and the
  response goes back with op `approval_answer`. **Rechazar** is one tap, no prompt. An unknown
  broker, a bad signature or a refused request shows the reason and no card. `created` more than
  2 minutes ahead warns about the clock.
- Push `reason: approval` (with or without `session`): Android draws a plain alert (no Reply, not
  in the car) whose tap opens the card; `resolved` with `resolves: approval` removes it. Tapping a
  system-drawn push opens the card too.

The requester shown on the card comes from agentd, not from the signed bytes: it is drawn with
the Display rule inside the "not verified" block, labelled as such.

Large text (accessibility): labelled fields stack the label above the value, the line gutter grows
with the text size, the two buttons stack, and each field and line is one semantics node. Tested
with 100 arguments and a 3,000-character argument at text scale 1 and 2: everything drawn,
nothing overflows, approve waits for the end.

## Enrolment (`stepup/enrol.dart`, `stepup/enrolment.dart`, `ui/screens/enrol_screen.dart`)

Ajustes > Aprobaciones > **Brokers de sentinel** lists the pinned brokers (host, broker kid, the
phone's key kid, attested or not) with **Olvidar** (pin and key go; revoke on the computer too) and
**Dar de alta con un QR**. A courier approval (`{"v":2,"enroll":"<id>"}`) on the Panel opens the
same flow, restricted to a QR with that id; **Rechazar el alta** answers
`{"v":2,"id","decision":"deny"}`.

1. Scan or paste `agentd://sentinel?v=2&h&k&i&c` (strict: one of each, id 24 hex, P-256 broker
   SPKI, 32-byte code). The host and broker key come only from the QR.
2. Name the phone (1 to 64 printable Latin-1 characters, no space at the ends). **Crear clave y
   firmar** makes a NEW key in a slot of its own, `<broker kid>-<suffix>` (alias
   `agentd_stepup_<slot>`), with `setAttestationChallenge(SHA-256(code))`, then signs the
   enrolment text with one biometric prompt. A working key of an earlier enrolment of the same
   broker keeps working until the new one is confirmed. The MAC is HMAC-SHA256(raw code, text);
   the code is wiped right after, also on failure (scan again then). A cancelled prompt deletes
   the new key.
3. The answer (all eight fields, chain leaf first) goes as `approval_answer` to the newest pending
   courier with that id on any connected host, polled every 3 s, and again to every newer courier
   while the comparison code is on screen (the courier asks up to 5 times, and another process of
   the agents' user may open one first). **Copiar respuesta** (for
   `sentinel device courier <id> --answer-from`) stays next to the code.
4. "Delivered" is not "enrolled": the screen shows the comparison code (16 hex in groups of four)
   and whether a chain was sent. **Coincide** pins the broker with the new key and deletes the
   old one; **No coincide**, or leaving the screen before answering, deletes the new key and
   leaves any earlier enrolment as it was.

Shared vectors: `test/stepup/testdata/enroll-vectors.json` (the app side of the accepted cases:
QR, text, MAC, comparison code, challenge, answer).

Not done: iOS key; the debug screen still pins a broker by SPKI (answered by the debug key) for
quick tests.

## Debug screen

Ajustes > Depuración > **Clave de aprobación**, only in debug builds (`kDebugMode`; checked:
none of its strings are in a release `libapp.so`). It creates and deletes the key (shows kid, level
and the SPKI for enrolment), builds a sample request signed by a throwaway in-app broker (with a
bidi override in the argv to see the escaping), verifies a pasted broker SPKI + envelope, and
approves (fingerprint) or denies, showing the output envelope and the time the prompt took.
**Fijar este broker** pins the pasted SPKI for the approval card; **Brokers fijados** lists and
removes pins.

To try it on a phone: `flutter run --debug` (or install a debug APK), then Ajustes > Depuración.

## Push latency measurement (SEN-US-0089): plan, not run

Goal: how long from the daemon sending a push until the phone has it, with the app open, killed
and the phone locked, to size the approval timeout. Run only with José.

What to record, per push, on the phone (a debug-only addition to `AgentdPushReceiver`, appended to
`files/push_latency.csv` and shown in the debug screen; nothing in release builds):

- `google.message_id`, `google.sent_time` (ms, when FCM accepted the message; FCM adds it to every
  data message), received wall time (`System.currentTimeMillis()`), so FCM-to-phone latency =
  received - sent_time (both clocks NTP-synced; error of tens of ms).
- `google.original_priority` / `google.delivered_priority` (HIGH pushes demoted to NORMAL show here).
- App state: foreground (`MainActivity.visible`), background, or cold start (the process started
  less than 2 s before the push); screen on (`PowerManager.isInteractive`), Doze
  (`isDeviceIdleMode`), battery saver (`isPowerSaveMode`), network type.

On the host: the loop that sends, one push every 60 s (FCM throttles bursts of high-priority
messages; distinct pushes so `collapse_key` does not merge them), with `agentd push test <id>` for
the phone's token, logging the local send time; the daemon-to-FCM leg is the duration of that call.

Scenarios, 30 pushes each: A app on screen; B app in background (home button); C app killed by
swiping it from recents (never Force stop: it blocks FCM until the app is opened); D screen locked
for 5 min; E Doze forced (`adb shell dumpsys deviceidle force-idle`); F battery saver on. Report
p50, p95, max and lost (no row after 5 min) per scenario, and the demoted count.

Also from the debug screen: time from tapping Aprobar to the signed envelope (the prompt), which is
human time and is shown on each approval.
