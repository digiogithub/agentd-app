import AVFoundation

/// Speaks Spanish text over the car's audio, ducking what plays.
final class CarSpeaker: NSObject, AVSpeechSynthesizerDelegate {
  private let synth = AVSpeechSynthesizer()

  override init() {
    super.init()
    synth.delegate = self
  }

  func say(_ text: String) {
    let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !t.isEmpty else { return }
    let s = AVAudioSession.sharedInstance()
    try? s.setCategory(.playback, mode: .voicePrompt, options: [.duckOthers, .interruptSpokenAudioAndMixWithOthers])
    try? s.setActive(true)
    synth.stopSpeaking(at: .immediate)
    let u = AVSpeechUtterance(string: t)
    u.voice = AVSpeechSynthesisVoice(language: "es-ES")
    synth.speak(u)
  }

  func stop() {
    synth.stopSpeaking(at: .immediate)
    release()
  }

  func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) {
    if !s.isSpeaking { release() }
  }

  private func release() {
    try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
  }
}
