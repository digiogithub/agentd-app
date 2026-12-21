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
- `escapeForDisplay` shows control, bidirectional and invisible formatting characters as `\u{XXXX}`.

## Debug screen

Ajustes > Depuración > **Clave de aprobación**, only in debug builds (`kDebugMode`; checked:
none of its strings are in a release `libapp.so`). It creates and deletes the key (shows kid, level
and the SPKI for enrolment), builds a sample request signed by a throwaway in-app broker (with a
bidi override in the argv to see the escaping), verifies a pasted broker SPKI + envelope, and
approves (fingerprint) or denies, showing the output envelope and the time the prompt took.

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
