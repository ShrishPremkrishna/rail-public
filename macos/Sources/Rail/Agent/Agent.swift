import Foundation

/// The agents Rail runs. Both are the creator's own installed apps, with their own sign-in,
/// tools and settings.
enum AgentKind: String, Codable, CaseIterable, Identifiable, Sendable {
  case claude, codex
  var id: String { rawValue }

  var title: String { self == .claude ? "Claude Code" : "Codex" }
  var executable: String { rawValue }
  /// Every way the agent itself can sign in from its own browser page. The first is the usual one.
  var signIns: [(title: String, arguments: [String])] {
    self == .claude
      ? [
        ("Claude plan", ["auth", "login"]),
        ("Claude Console, pay per use", ["auth", "login", "--console"]),
        ("Company single sign-on", ["auth", "login", "--sso"]),
      ] : [("ChatGPT plan", ["login"])]
  }
  var installPage: URL {
    URL(
      string: self == .claude
        ? "https://code.claude.com/docs/en/overview" : "https://developers.openai.com/codex/cli/")!
  }
  var efforts: [String] {
    ["low", "medium", "high", "xhigh"] + (self == .claude ? ["max"] : [])
  }
}

/// How much an agent may do without asking. Each agent enforces this with its own sandbox.
enum PermissionMode: String, Codable, CaseIterable, Sendable {
  case ask, auto, full

  var title: String {
    switch self {
    case .ask: "Ask first"
    case .auto: "Auto"
    case .full: "Full access"
    }
  }
  var detail: String {
    switch self {
    case .ask: "Asks before it changes a file or runs a command that could."
    case .auto: "Works freely inside this project. Asks before anything outside it."
    case .full: "Never asks. Can change any file on this Mac and use the internet."
    }
  }
}

/// Everything needed to start or resume one agent on one project.
struct AgentLaunch: Sendable {
  var kind: AgentKind
  var project: URL
  var root: URL
  var mode: PermissionMode
  var instructions: String
  var model = ""
  var effort = ""
  var resume: String?
  /// Whether every command the agent runs is held inside its sandbox unless it asks to leave.
  var confined = true

  var wire: any AgentWire {
    kind == .claude ? ClaudeWire(launch: self) : CodexWire(launch: self)
  }
}

struct AgentApproval: Equatable, Identifiable, Sendable {
  let id: String
  /// Rail's own words for the kind of request. The agent's explanation only appears in the detail.
  let title: String
  /// Everything the answer covers.
  let detail: String
}

/// What any agent can tell Rail, whichever one is running.
enum AgentEvent: Equatable, Sendable {
  /// The agent's own conversation ID. Saving it lets a later launch continue the conversation.
  case session(String)
  case turnBegan
  /// The next piece of a message being written.
  case delta(String)
  /// A finished message.
  case message(String)
  /// A short line about what the agent is doing.
  case step(String)
  case approval(AgentApproval)
  case turnEnded(problem: String?)
  /// The saved conversation can't be resumed on this Mac.
  case lost
}

typealias JSON = [String: Any]

/// Translates between Rail and one agent's JSON protocol. A wire only holds protocol state. It
/// never starts a process or touches a file.
protocol AgentWire {
  var arguments: [String] { get }
  /// Lines to write as soon as the process starts.
  mutating func open() -> [JSON]
  /// Starts a turn, or adds to the one that is running.
  mutating func send(_ text: String) -> [JSON]
  mutating func interrupt() -> [JSON]
  mutating func answer(_ id: String, allow: Bool) -> [JSON]
  mutating func receive(_ line: JSON) -> (events: [AgentEvent], replies: [JSON])
}

extension Dictionary where Key == String, Value == Any {
  func object(_ key: String) -> JSON { self[key] as? JSON ?? [:] }
  func objects(_ key: String) -> [JSON] { self[key] as? [JSON] ?? [] }
  func text(_ key: String) -> String? { (self[key] as? String).flatMap { $0.isEmpty ? nil : $0 } }

  /// Every field as readable lines, the named ones first.
  func readable(first: [String], hiding hidden: Set<String> = []) -> String {
    let rest = keys.filter { !first.contains($0) && !hidden.contains($0) }.sorted()
    return (first + rest).compactMap { key -> String? in
      guard let value = self[key], !(value is NSNull) else { return nil }
      let data = try? JSONSerialization.data(
        withJSONObject: value, options: [.fragmentsAllowed, .sortedKeys, .withoutEscapingSlashes])
      let text = value as? String ?? data.map { String(decoding: $0, as: UTF8.self) } ?? "\(value)"
      return text.isEmpty ? nil : key == first.first ? text : "\(key): \(text)"
    }.joined(separator: "\n")
  }
}
