import CarPlay
import UIKit

/// One agent of the Panel snapshot (`CarHub` in lib/src/car/car_hub.dart).
/// Drawing only: decisions (option matching, routing) live in Dart.
struct CarAgent {
  struct Question {
    let id: Int
    let body: String
    let headline: String
    let options: [String]
  }

  struct Menu {
    let kind: String
    let question: String
    let detail: String?
    let options: [(id: String, label: String)]
  }

  let key: String
  let hostId: String
  let host: String
  let name: String
  let status: String
  let preview: String?
  let current: String?
  let done: Int
  let total: Int
  let canOperate: Bool
  let blocked: [(title: String, note: String?)]
  let questions: [Question]
  let menu: Menu?

  var waiting: Bool { !questions.isEmpty || menu != nil }

  var statusLabel: String {
    switch status {
    case "working": return "trabajando"
    case "waiting": return "esperando"
    case "idle": return "libre"
    case "starting": return "arrancando"
    case "exited": return "terminada"
    default: return status
    }
  }

  var subtitle: String {
    var parts = [host, statusLabel]
    if total > 0 { parts.append("\(done)/\(total)") }
    if let c = current { parts.append(c) }
    return parts.filter { !$0.isEmpty }.joined(separator: " · ")
  }

  /// What it waits on, in one line.
  var waitingLine: String {
    if let q = questions.first { return "Pregunta: \(q.headline)" }
    if let m = menu { return "\(m.kind == "permission" ? "Pide permiso" : "Espera tu decisión"): \(m.question)" }
    return subtitle
  }

  /// What it waits on, read aloud ("1, Sí. 2, No." as Dart's spokenOptions).
  var waitingSpoken: String {
    func spoken(_ o: [String]) -> String {
      o.enumerated().map { "\($0.offset + 1), \($0.element.trimmingCharacters(in: .whitespaces))." }.joined(separator: " ")
    }
    var out: [String] = []
    for q in questions {
      out.append("Pregunta de \(name): \(String(q.body.trimmingCharacters(in: .whitespacesAndNewlines).prefix(600)))")
      if !q.options.isEmpty { out.append("Opciones: \(spoken(q.options))") }
    }
    if let m = menu {
      out.append("\(m.kind == "permission" ? "\(name) pide permiso" : "\(name) espera tu decisión"): \(String(m.question.prefix(400)))")
      if !m.options.isEmpty { out.append("Opciones: \(spoken(m.options.map { $0.label }))") }
    }
    return out.joined(separator: "\n")
  }

  static func all(_ snap: [String: Any]?) -> [CarAgent] {
    (snap?["agents"] as? [Any] ?? []).compactMap { ($0 as? [String: Any]).flatMap(CarAgent.init) }
  }

  init?(_ m: [String: Any]) {
    guard let key = m["key"] as? String, let name = m["name"] as? String else { return nil }
    self.key = key
    self.name = name
    hostId = m["hostId"] as? String ?? ""
    host = m["host"] as? String ?? ""
    status = m["status"] as? String ?? ""
    preview = m["preview"] as? String
    current = m["current"] as? String
    done = (m["done"] as? NSNumber)?.intValue ?? 0
    total = (m["total"] as? NSNumber)?.intValue ?? 0
    canOperate = m["canOperate"] as? Bool ?? false
    blocked = (m["blocked"] as? [Any] ?? []).compactMap { b in
      guard let b = b as? [String: Any], let t = b["title"] as? String else { return nil }
      return (t, b["note"] as? String)
    }
    questions = (m["questions"] as? [Any] ?? []).compactMap { q in
      guard let q = q as? [String: Any], let id = (q["id"] as? NSNumber)?.intValue else { return nil }
      let body = q["body"] as? String ?? ""
      return Question(id: id, body: body, headline: q["headline"] as? String ?? body, options: q["options"] as? [String] ?? [])
    }
    if let mm = m["menu"] as? [String: Any] {
      menu = Menu(
        kind: mm["kind"] as? String ?? "",
        question: mm["question"] as? String ?? "",
        detail: mm["detail"] as? String,
        options: (mm["options"] as? [Any] ?? []).compactMap { o in
          guard let o = o as? [String: Any], let id = o["id"] as? String else { return nil }
          return (id, o["label"] as? String ?? id)
        }
      )
    } else {
      menu = nil
    }
  }
}

/// The CarPlay client (communication category): the Panel (what waits for a
/// decision, blocked tasks, the other agents), one agent (its options, hear
/// its conclusion, last lines). The same screens as Android Auto, drawn from
/// the Dart snapshot of the car engine.
final class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate {
  private var ui: CPInterfaceController?
  private let speaker = CarSpeaker()
  private var listener: UUID?
  private let panel = CPListTemplate(title: "agentd", sections: [])
  /// The open agent screen and its key.
  private var agentScreen: (key: String, template: CPListTemplate)?
  private var conclusions: [String: String] = [:]

  func templateApplicationScene(_ scene: CPTemplateApplicationScene, didConnect controller: CPInterfaceController) {
    ui = controller
    CarEngine.shared.sessionStarted()
    panel.trailingNavigationBarButtons = [
      CPBarButton(title: "Actualizar") { [weak self] _ in
        CarEngine.shared.call("refresh")
        self?.tell("Reconectando", speak: false)
      },
    ]
    panel.emptyViewTitleVariants = ["Conectando…"]
    controller.setRootTemplate(panel, animated: false, completion: nil)
    listener = CarEngine.shared.addListener { [weak self] in self?.render() }
    render()
  }

  func templateApplicationScene(_ scene: CPTemplateApplicationScene, didDisconnectInterfaceController controller: CPInterfaceController) {
    if let l = listener { CarEngine.shared.removeListener(l) }
    listener = nil
    speaker.stop()
    agentScreen = nil
    ui = nil
    CarEngine.shared.sessionEnded()
  }

  // MARK: Panel

  private func render() {
    renderPanel()
    if let open = agentScreen { renderAgent(open.key, into: open.template) }
  }

  private func renderPanel() {
    let snap = CarEngine.shared.snapshot
    guard snap != nil else {
      panel.updateSections([])
      return
    }
    let agents = CarAgent.all(snap)
    var budget = CPListTemplate.maximumItemCount
    func take(_ items: [CPListItem]) -> [CPListItem] {
      let out = Array(items.prefix(max(0, budget)))
      budget -= out.count
      return out
    }
    let waiting = take(agents.filter { $0.waiting }.map { a in
      item(a.name, a.waitingLine, chevron: true) { [weak self] in self?.openAgent(a.key, speak: a.waitingSpoken) }
    })
    let blocked = take(agents.flatMap { a in a.blocked.map { (a, $0) } }.map { a, b in
      item("\(a.name): \(b.title)", b.note, chevron: true) { [weak self] in self?.openAgent(a.key) }
    })
    let rest = take(agents.filter { !$0.waiting }.map { a in
      item(a.name, a.subtitle, chevron: true) { [weak self] in self?.openAgent(a.key) }
    })
    var sections: [CPListSection] = []
    if !waiting.isEmpty { sections.append(CPListSection(items: waiting, header: "Esperan tu decisión", sectionIndexTitle: nil)) }
    if !blocked.isEmpty { sections.append(CPListSection(items: blocked, header: "Bloqueos", sectionIndexTitle: nil)) }
    if !rest.isEmpty { sections.append(CPListSection(items: rest, header: "Agentes", sectionIndexTitle: nil)) }
    if sections.isEmpty {
      let online = (snap?["online"] as? NSNumber)?.intValue ?? 0
      panel.emptyViewTitleVariants = [online == 0 ? "Ningún host conectado" : "No hay agentes"]
    }
    panel.updateSections(Array(sections.prefix(CPListTemplate.maximumSectionCount)))
  }

  // MARK: Agent

  private func openAgent(_ key: String, speak: String? = nil) {
    guard let ui, let a = CarAgent.all(CarEngine.shared.snapshot).first(where: { $0.key == key }) else { return }
    let t = CPListTemplate(title: a.name, sections: [])
    agentScreen = (key, t)
    renderAgent(key, into: t)
    ui.pushTemplate(t, animated: true, completion: nil)
    if let s = speak, !s.isEmpty { speaker.say(s) }
    loadConclusion(key, speak: false)
  }

  private func renderAgent(_ key: String, into t: CPListTemplate) {
    guard let a = CarAgent.all(CarEngine.shared.snapshot).first(where: { $0.key == key }) else {
      t.emptyViewTitleVariants = ["Este agente ya no está en el panel"]
      t.updateSections([])
      return
    }
    var items: [CPListItem] = []
    if let c = conclusions[key], !c.isEmpty {
      items.append(item("Último mensaje", String(c.prefix(200)), chevron: false) { [weak self] in self?.speaker.say(c) })
    }
    if a.waiting {
      items.append(item(a.waitingLine, a.subtitle, chevron: false) { [weak self] in self?.speaker.say(a.waitingSpoken) })
    }
    if a.canOperate, let q = a.questions.first {
      for (i, o) in q.options.enumerated() {
        items.append(item("\(i + 1). \(o)", "Responder: \(q.headline.prefix(80))", chevron: false) { [weak self] in
          CarEngine.shared.call(
            "answer", ["hostId": a.hostId, "questionId": q.id, "text": o],
            onResult: { _ in self?.tell("Respondido a \(a.name): \(o)") }, onError: { self?.tell($0) }
          )
        })
      }
    } else if a.canOperate, let m = a.menu {
      for (i, o) in m.options.enumerated() {
        items.append(item("\(i + 1). \(o.label)", String(m.question.prefix(80)), chevron: false) { [weak self] in
          CarEngine.shared.call(
            "choose", ["key": a.key, "optionId": o.id],
            onResult: { _ in self?.tell("Elegido en \(a.name): \(o.label)") }, onError: { self?.tell($0) }
          )
        })
      }
    }
    items.append(item("Escuchar conclusión", a.subtitle, chevron: false) { [weak self] in self?.loadConclusion(key, speak: true) })
    items.append(item("Últimas líneas", nil, chevron: true) { [weak self] in self?.openLines(a) })
    for b in a.blocked {
      items.append(item("Bloqueada: \(b.title)", b.note, chevron: false, onTap: nil))
    }
    t.updateSections([CPListSection(items: Array(items.prefix(CPListTemplate.maximumItemCount)))])
  }

  private func loadConclusion(_ key: String, speak: Bool) {
    CarEngine.shared.call("conclusion", ["key": key], onResult: { [weak self] r in
      guard let self else { return }
      let text = r as? String ?? ""
      self.conclusions[key] = text
      if let open = self.agentScreen, open.key == key { self.renderAgent(key, into: open.template) }
      if speak { self.speaker.say(text.isEmpty ? "Sin mensajes" : text) }
    }, onError: { [weak self] e in if speak { self?.tell(e) } })
  }

  // MARK: Last lines

  private func openLines(_ a: CarAgent) {
    let t = CPListTemplate(title: "\(a.name): últimas líneas", sections: [])
    t.emptyViewTitleVariants = ["Cargando…"]
    var spoken = ""
    t.trailingNavigationBarButtons = [CPBarButton(title: "Escuchar") { [weak self] _ in self?.speaker.say(spoken) }]
    ui?.pushTemplate(t, animated: true, completion: nil)
    CarEngine.shared.call("lastLines", ["key": a.key, "n": 8], onResult: { [weak self] r in
      let lines = (r as? [Any] ?? []).compactMap { $0 as? String }
      spoken = lines.map { $0.hasPrefix("> ") ? String($0.dropFirst(2)) : $0 }.joined(separator: ". ")
      if spoken.trimmingCharacters(in: .whitespaces).isEmpty { spoken = "Sin líneas todavía" }
      t.emptyViewTitleVariants = ["Sin líneas todavía"]
      t.updateSections([CPListSection(items: lines.map { CPListItem(text: $0, detailText: nil) })])
      self?.speaker.say(spoken)
    }, onError: { [weak self] e in
      t.emptyViewTitleVariants = [e]
      t.updateSections([])
      self?.tell(e)
    })
  }

  // MARK: Helpers

  private func item(_ text: String, _ detail: String?, chevron: Bool, onTap: (() -> Void)?) -> CPListItem {
    let i = CPListItem(text: text, detailText: detail?.isEmpty == true ? nil : detail)
    if chevron { i.accessoryType = .disclosureIndicator }
    if let onTap {
      i.handler = { _, done in
        onTap()
        done()
      }
    }
    return i
  }

  /// Says what happened (spoken and as a short alert).
  private func tell(_ text: String, speak: Bool = true) {
    if speak { speaker.say(text) }
    guard let ui else { return }
    if ui.presentedTemplate != nil { ui.dismissTemplate(animated: false, completion: nil) }
    let alert = CPAlertTemplate(titleVariants: [text], actions: [
      CPAlertAction(title: "Vale", style: .cancel) { _ in ui.dismissTemplate(animated: true, completion: nil) },
    ])
    ui.presentTemplate(alert, animated: true, completion: nil)
    DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak ui] in
      guard let ui, ui.presentedTemplate === alert else { return }
      ui.dismissTemplate(animated: true, completion: nil)
    }
  }
}
