# CarPlay

Added on 2026-12-17, version 1.29.0 (iOS). The same Panel as Android Auto (`docs/android-auto.md`),
drawn with CarPlay templates from the same Dart snapshot.

## What the driver gets

- **Panel** (`CPListTemplate` "agentd"): "Esperan tu decisión" (agents with an open `agentd ask`
  question or a terminal menu; a tap opens the agent and reads what it waits on aloud), "Bloqueos"
  (blocked tasks), "Agentes" (host, status, progress, current task). Bar button "Actualizar"
  reconnects the hosts. Items are capped by `CPListTemplate.maximumItemCount`, waiting items first.
- **Agent**: its last message (tap = read aloud), what it waits on (tap = read aloud with the
  options), the options of the open question or menu (tap = answer / choose; owner devices with
  operate scope only), "Escuchar conclusión", "Últimas líneas" (a list of the last 8 lines, read
  aloud; "Escuchar" repeats them), blocked tasks.
- Outcomes ("Respondido a ...", refusals in the chat's words) are spoken and shown as a short alert.
- Speech: `AVSpeechSynthesizer`, Spanish voice, audio session `.playback` / `.voicePrompt`, ducking
  other audio.

Not done yet (Android Auto has them): dictated replies and free instructions (CarPlay gives third
party apps no dictation; it needs SiriKit messaging, `INSendMessageIntent`), and notifications on
the car screen (communication apps need SiriKit intents and `.allowInCarPlay` categories). The
engine ignores `notify` / `cancel` for now.

## How it runs

- `ios/Runner/CarPlay/CarEngine.swift`: a headless `FlutterEngine` (entry point `carMain`, the same
  Dart body as Android: `lib/src/car/car_bridge.dart`), with its own `AppData` and connections,
  separate from the app's. Channel `agentd/car` (protocol at the top of `car_bridge.dart`). Started
  when the CarPlay scene connects; stopped two minutes after the last CarPlay scene disconnects.
- `ios/Runner/CarPlay/CarPlaySceneDelegate.swift`: `CPTemplateApplicationSceneDelegate`, scene role
  `CPTemplateApplicationSceneSessionRoleApplication` in `Info.plist`. Drawing only: decisions stay in
  Dart (`CarHub`).
- `ios/Runner/CarPlay/CarSpeaker.swift`: text to speech.
- Entitlement `com.apple.developer.carplay-communication` (`ios/Runner/Runner.entitlements`), set
  in the Debug configuration only. Profile and Release (App Store) builds leave it out: a device,
  TestFlight or App Store build needs Apple to grant the CarPlay communication entitlement to the
  DIGIO team first. Once granted, add `CODE_SIGN_ENTITLEMENTS = Runner/Runner.entitlements` to
  Release and Profile.

- Keychain: SSH and relay keys (`SecureKeyStore`) are `first_unlock_this_device` (José,
  2026-12-17), so the engine connects while the iPhone is locked; items from earlier versions are
  rewritten under that level the first time a process reads them. Team device keys already were.

## Build and test (Mac)

```sh
flutter build ios --simulator --debug
xcrun simctl install booted build/ios/iphonesimulator/Runner.app
xcrun simctl launch booted es.digio.agentd
```

Then open the CarPlay display: the agentd icon is on the CarPlay home screen. With Xcode 27.2 the
simulator window is DeviceHub, whose CarPlay window needs Apple's separate CarPlay Simulator tool
(Additional Tools for Xcode); the iOS 27.2 CarPlay home does list the app. An iOS 26.3 simulator
(Xcode 26.3 Simulator > I/O > External Displays > CarPlay) skips it: that CarPlay reads the
entitlement from the code signature, and an ad-hoc build cannot carry a restricted entitlement
there (the app then fails to launch).
New Swift files must be added to the Runner target (`project.pbxproj`), for example with the
`xcodeproj` gem that ships with CocoaPods.
