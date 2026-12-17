import Foundation

struct AgentSettings: Codable, Equatable {
  struct Choice: Codable, Equatable {
    /// Empty means the agent's own default.
    var model = ""
    var effort = ""
  }

  /// Used for new chats.
  var agent = AgentKind.claude
  var mode = PermissionMode.auto
  private var choices: [String: Choice] = [:]

  init() {}

  /// Anything missing or unknown falls back to its default, so old settings keep working.
  init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    agent = (try? values.decode(AgentKind.self, forKey: .agent)) ?? agent
    mode = (try? values.decode(PermissionMode.self, forKey: .mode)) ?? mode
    choices = (try? values.decode([String: Choice].self, forKey: .choices)) ?? choices
  }

  subscript(kind: AgentKind) -> Choice {
    get { choices[kind.rawValue] ?? Choice() }
    set { choices[kind.rawValue] = newValue }
  }
}

/// Which agents this Mac has, whether they are signed in, and how the creator wants them to work.
@MainActor final class AgentAccounts: ObservableObject {
  enum Status: Equatable {
    case checking, ready(String), signedOut, missing
  }

  let root: URL
  @Published var settings: AgentSettings { didSet { if settings != oldValue { save() } } }
  @Published private(set) var status: [AgentKind: Status] = [:]
  @Published private(set) var signingIn: AgentKind?
  @Published var failure: String?
  private var login: Task<Void, Never>?
  private var file: URL { root.appending(path: ".rail/agent.json") }

  init(root: URL) {
    self.root = root
    let data = try? Data(contentsOf: root.appending(path: ".rail/agent.json"))
    settings = data.flatMap { try? JSONDecoder().decode(AgentSettings.self, from: $0) } ?? AgentSettings()
  }

  private func save() {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    do {
      try FileManager.default.createDirectory(
        at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
      try encoder.encode(settings).write(to: file, options: .atomic)
    } catch { failure = "Couldn't save settings. " + error.localizedDescription }
  }

  /// Asks each installed agent whether it is signed in. Never contacts a model.
  func refresh() async {
    for kind in AgentKind.allCases { await check(kind) }
    // Start people on an agent that works.
    if !isReady(settings.agent), let other = AgentKind.allCases.first(where: isReady) {
      settings.agent = other
    }
  }

  func isReady(_ kind: AgentKind) -> Bool {
    if case .ready = status[kind] { true } else { false }
  }

  private func check(_ kind: AgentKind) async {
    guard let executable = AgentLocator.find(kind) else {
      status[kind] = .missing
      return
    }
    if status[kind] == nil { status[kind] = .checking }
    let output = LineCollector()
    _ = try? await AgentChild.run(
      executable: executable, args: kind == .claude ? ["auth", "status", "--json"] : ["login", "status"],
      env: AgentLocator.environment(root: root, for: kind), cwd: root,
      onErrorLine: { output.add($0) }, onLine: { output.add($0) })
    status[kind] = kind == .claude ? Self.claude(output.text) : Self.codex(output.text)
  }

  nonisolated static func claude(_ text: String) -> Status {
    guard let start = text.firstIndex(of: "{"),
      let json = try? JSONSerialization.jsonObject(with: Data(text[start...].utf8)) as? JSON,
      json["loggedIn"] as? Bool == true
    else { return .signedOut }
    if let plan = json.text("subscriptionType") { return .ready("Signed in with your \(plan.capitalized) plan") }
    // Say which key, since it decides who pays.
    return .ready(json.text("apiKeySource").map { "Using \($0). Billed per use" } ?? "Signed in. Billed per use")
  }

  nonisolated static func codex(_ text: String) -> Status {
    let text = text.lowercased()
    guard text.contains("logged in"), !text.contains("not logged in") else { return .signedOut }
    return .ready(text.contains("api key") ? "Signed in. Billed per use" : "Signed in with your ChatGPT plan")
  }

  /// The agent opens the browser and keeps the credentials. Rail never sees them.
  func signIn(_ kind: AgentKind, with arguments: [String]) {
    guard signingIn == nil, let executable = AgentLocator.find(kind) else { return }
    signingIn = kind
    login = Task {
      _ = try? await AgentChild.run(
        executable: executable, args: arguments, env: AgentLocator.environment(root: root, for: kind), cwd: root, onLine: { _ in })
      signingIn = nil
      await refresh()
    }
  }

  func cancelSignIn() { login?.cancel() }
}

final class LineCollector: @unchecked Sendable {
  private let lock = NSLock()
  private var lines: [String] = []
  func add(_ line: String) { lock.withLock { lines.append(line) } }
  var text: String { lock.withLock { lines.joined(separator: "\n") } }
}
