import Foundation

/// The ways Rail can reach a model. Order and on/off live in `AgentSettings`.
enum AgentProviderKind: String, Codable, CaseIterable, Sendable {
  case claudeCode, codex, localModel, anthropicAPI, openAIAPI

  var title: String {
    switch self {
    case .claudeCode: "Claude Code"
    case .codex: "Codex"
    case .localModel: "Local model"
    case .anthropicAPI: "Anthropic API"
    case .openAIAPI: "OpenAI-compatible API"
    }
  }

  /// One line shown under the title in Settings.
  var blurb: String {
    switch self {
    case .claudeCode: "Uses the claude command and your Claude plan sign-in."
    case .codex: "Uses the codex command and your ChatGPT plan sign-in."
    case .localModel: "An Ollama or LM Studio server on this Mac. Free, no tools."
    case .anthropicAPI: "Your Anthropic API key. Billed per use, no tools."
    case .openAIAPI: "An API key for OpenAI or any compatible service. Billed per use, no tools."
    }
  }

  /// Runs a local agent CLI that can read files and run RAIL's tools itself.
  var isCLI: Bool { self == .claudeCode || self == .codex }
  /// Talks HTTP and answers with text plus a structured edit block.
  var isHTTP: Bool { !isCLI }
  /// Spends money per request. Never used as a silent fallback.
  var isPaidAPI: Bool { self == .anthropicAPI || self == .openAIAPI }
  var needsKey: Bool { isPaidAPI }

  var defaultModel: String {
    switch self {
    case .anthropicAPI: "claude-opus-5-5"
    default: ""
    }
  }

  var defaultBaseURL: String {
    switch self {
    case .localModel: "http://localhost:11434/v1"
    case .anthropicAPI: "https://api.anthropic.com/v1"
    case .openAIAPI: "https://api.openai.com/v1"
    default: ""
    }
  }

  var effortChoices: [String] {
    switch self {
    case .claudeCode, .anthropicAPI: ["", "low", "medium", "high", "xhigh", "max"]
    case .codex, .openAIAPI: ["", "low", "medium", "high", "xhigh"]
    case .localModel: [""]
    }
  }
}

struct AgentProvider: Codable, Identifiable, Equatable, Sendable {
  var kind: AgentProviderKind
  var enabled: Bool
  /// Empty means the CLI's own default model.
  var model: String
  /// Empty means the default effort.
  var effort: String
  /// CLI path override; empty finds it on PATH and the usual install folders.
  var path: String
  /// HTTP base URL ending in /v1.
  var baseURL: String

  var id: String { kind.rawValue }

  init(kind: AgentProviderKind, enabled: Bool) {
    self.kind = kind
    self.enabled = enabled
    model = kind.defaultModel
    effort = ""
    path = ""
    baseURL = kind.defaultBaseURL
  }

  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    kind = try c.decode(AgentProviderKind.self, forKey: .kind)
    enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
    model = try c.decodeIfPresent(String.self, forKey: .model) ?? kind.defaultModel
    effort = try c.decodeIfPresent(String.self, forKey: .effort) ?? ""
    path = try c.decodeIfPresent(String.self, forKey: .path) ?? ""
    baseURL = try c.decodeIfPresent(String.self, forKey: .baseURL) ?? kind.defaultBaseURL
  }

  /// Short name for the chat header, such as "Claude Code · opus".
  var label: String {
    let m = model.trimmingCharacters(in: .whitespaces)
    return m.isEmpty ? kind.title : "\(kind.title) · \(m)"
  }
}

/// Saved in ROOT/.rail/agent.json. Holds no secrets: API keys live in the Keychain.
struct AgentSettings: Codable, Equatable, Sendable {
  /// Tried in this order; the first one that can run does the work.
  var providers: [AgentProvider]
  /// Chat writes a handoff and starts fresh context when history grows. Off by default.
  var automaticHandoffs: Bool
  /// Lets a paid API provider run when a provider above it failed. Off by default,
  /// so a plan hitting its limit never quietly turns into per-use billing.
  var allowPaidFallback: Bool

  static let standard = AgentSettings(
    providers: [
      AgentProvider(kind: .claudeCode, enabled: true),
      AgentProvider(kind: .codex, enabled: true),
      AgentProvider(kind: .localModel, enabled: false),
      AgentProvider(kind: .anthropicAPI, enabled: false),
      AgentProvider(kind: .openAIAPI, enabled: false),
    ],
    automaticHandoffs: false,
    allowPaidFallback: false)

  init(providers: [AgentProvider], automaticHandoffs: Bool, allowPaidFallback: Bool) {
    self.providers = providers
    self.automaticHandoffs = automaticHandoffs
    self.allowPaidFallback = allowPaidFallback
  }

  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    let saved = (try? c.decode([AgentProvider].self, forKey: .providers)) ?? []
    automaticHandoffs = try c.decodeIfPresent(Bool.self, forKey: .automaticHandoffs) ?? false
    allowPaidFallback = try c.decodeIfPresent(Bool.self, forKey: .allowPaidFallback) ?? false
    providers = AgentSettings.normalized(saved)
  }

  /// What `run` tries, in order: enabled providers, minus paid APIs below the top unless paid
  /// fallback is on. The chat header's provider comes from this list too.
  var runOrder: [AgentProvider] {
    providers.filter(\.enabled).enumerated()
      .filter { i, p in !(p.kind.isPaidAPI && i > 0 && !allowPaidFallback) }
      .map(\.element)
  }

  /// One entry per kind, saved order first, new kinds appended in default order.
  static func normalized(_ list: [AgentProvider]) -> [AgentProvider] {
    var seen = Set<AgentProviderKind>()
    var out = list.filter { seen.insert($0.kind).inserted }
    for p in standard.providers where !seen.contains(p.kind) { out.append(p) }
    return out
  }

  static func load(from file: URL) -> AgentSettings {
    guard let data = try? Data(contentsOf: file),
      let s = try? JSONDecoder().decode(AgentSettings.self, from: data)
    else { return .standard }
    return s
  }

  func save(to file: URL) throws {
    try FileManager.default.createDirectory(
      at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    let enc = JSONEncoder()
    enc.outputFormatting = [.prettyPrinted, .sortedKeys]
    try enc.encode(self).write(to: file, options: .atomic)
  }
}
