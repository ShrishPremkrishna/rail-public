import Combine
import Foundation

enum AgentError: Error, LocalizedError {
  case busy
  case noProvider
  /// Every enabled provider was tried or skipped; one line per provider.
  case allFailed([String])

  var errorDescription: String? {
    switch self {
    case .busy: "An agent is already working. Stop it or wait for it to finish."
    case .noProvider: "No agent is turned on. Open Settings to choose one."
    case .allFailed(let notes):
      "No agent could run.\n" + notes.map { "• " + $0 }.joined(separator: "\n")
    }
  }
}

/// What Settings shows for a provider after a local check. Checks never call a model.
enum ProviderState: Equatable, Sendable {
  case unknown
  case checking
  case ready(String)
  case unavailable(String)

  var isUnavailable: Bool { if case .unavailable = self { true } else { false } }
  var detail: String {
    switch self {
    case .unknown: ""
    case .checking: "Checking…"
    case .ready(let s), .unavailable(let s): s
    }
  }
}

/// Owns the agent order and settings, checks sign-ins, and runs one request at a time with a
/// safe fallback: the next provider is tried only when the previous one failed before it changed
/// anything, and paid APIs are never a silent fallback.
@MainActor final class AgentAccounts: ObservableObject {
  let root: URL
  @Published var settings: AgentSettings { didSet { if settings != oldValue { persist() } } }
  @Published private(set) var states: [AgentProviderKind: ProviderState] = [:]
  @Published private(set) var localModels: [String] = []
  @Published private(set) var isRunning = false
  @Published private(set) var signingIn: AgentProviderKind?
  private var settingsFile: URL { root.appendingPathComponent(".rail/agent.json") }

  init(root: URL) {
    self.root = root
    settings = AgentSettings.load(from: root.appendingPathComponent(".rail/agent.json"))
    Task { await refresh() }
  }

  private func persist() {
    try? settings.save(to: settingsFile)
  }

  // MARK: Interface for the app

  /// The provider that would run next, e.g. "Claude Code · opus", for the chat header.
  var summary: String { next?.label ?? "No agent set up" }

  var automaticHandoffs: Bool { settings.automaticHandoffs }

  /// The first provider `run` would try (`settings.runOrder`) that isn't known to be unavailable.
  var next: AgentProvider? {
    settings.runOrder.first { !(states[$0.kind]?.isUnavailable ?? false) }
  }

  /// One request. Every run is read-only today (Claude Code: Read/Glob/Grep; Codex: read-only
  /// sandbox); edits come back as rail-edit output.
  func run(prompt: String, status: @escaping @MainActor (String) -> Void) async throws -> String {
    guard !isRunning else { throw AgentError.busy }
    isRunning = true
    defer { isRunning = false }
    guard settings.providers.contains(where: \.enabled) else { throw AgentError.noProvider }
    let list = settings.runOrder
    var notes: [String] = settings.providers.filter { $0.enabled && !list.contains($0) }
      .map { "\($0.kind.title): skipped, paid fallback is off." }

    for p in list {
      try Task.checkCancellation()
      status(p == list.first ? "Starting \(p.label)" : "Trying \(p.label)")
      do {
        let answer = try await attempt(p, prompt: prompt, status: status)
        return answer
      } catch let e as Attempt {
        // Every run is read-only, so a failure never leaves half-made changes behind.
        switch e {
        case .notStarted(let why):
          states[p.kind] = .unavailable(why)
          notes.append("\(p.kind.title): \(why)")
        case .failedBeforeActing(let why): notes.append("\(p.kind.title): \(why)")
        }
        status("\(p.kind.title) couldn't run")
      }
    }
    throw AgentError.allFailed(notes)
  }

  /// Re-checks enabled providers locally: CLI found and signed in with a plan, key saved,
  /// local server reachable. Disabled ones aren't touched. Never contacts a paid service.
  func refresh(_ only: AgentProviderKind? = nil) async {
    for p in settings.providers where only == nil || p.kind == only {
      guard p.enabled else {
        states[p.kind] = .unknown
        continue
      }
      states[p.kind] = .checking
      states[p.kind] = await check(p)
    }
  }

  /// Only a click in Settings starts OAuth. The CLI owns the browser callback and credentials.
  func login(_ provider: AgentProvider) async {
    let kind = provider.kind
    guard signingIn == nil, !isRunning, provider.enabled,
      let args = AgentCLI.loginArguments(kind),
      let exe = AgentCLI.locate(kind, override: provider.path)
    else { return }
    signingIn = kind
    defer { signingIn = nil }
    do {
      let outcome = try await AgentChild.run(
        executable: exe, args: args, env: AgentCLI.environment(root: root),
        cwd: root, onLine: { _ in })
      guard outcome.status == 0 || Task.isCancelled else {
        states[kind] = .unavailable(
          "Sign-in didn't finish. In Terminal, run \(kind == .claudeCode ? "claude auth login --claudeai" : "codex login")."
        )
        return
      }
    } catch {
      states[kind] = .unavailable("Couldn't start \(kind.title) sign-in.")
      return
    }
    if Task.isCancelled {
      states[kind] = .unavailable("Sign-in cancelled.")
    } else {
      await refresh(kind)
    }
  }

  func hasKey(_ kind: AgentProviderKind) -> Bool { AgentKeychain.hasKey(for: kind) }

  func setKey(_ key: String?, for kind: AgentProviderKind) {
    AgentKeychain.setKey(key, for: kind)
    Task { await refresh(kind) }
  }

  // MARK: Checks

  private func check(_ p: AgentProvider) async -> ProviderState {
    switch p.kind {
    case .claudeCode, .codex:
      guard let exe = AgentCLI.locate(p.kind, override: p.path) else {
        return .unavailable(
          p.path.isEmpty
            ? "\(AgentCLI.executableName[p.kind] ?? "CLI") isn't installed."
            : "No executable at that path.")
      }
      switch await signIn(p.kind, exe: exe) {
      case .plan(let s): return .ready(s)
      case .paid(let s): return .unavailable(s + " Rail only runs CLIs on a plan sign-in.")
      case .signedOut(let s): return .unavailable(s)
      }
    case .localModel:
      guard let models = await AgentHTTP.localModels(p) else {
        localModels = []
        return .unavailable("No server answering at \(p.baseURL).")
      }
      localModels = models
      if p.model.isEmpty { return .unavailable("Choose a model.") }
      return models.contains(p.model)
        ? .ready("Running on this Mac.") : .unavailable("\(p.model) isn't on the server.")
    case .anthropicAPI, .openAIAPI:
      if (try? AgentHTTP.baseURL(for: p)) == nil { return .unavailable("Check the address.") }
      if p.model.trimmingCharacters(in: .whitespaces).isEmpty {
        return .unavailable("Choose a model.")
      }
      return AgentKeychain.hasKey(for: p.kind)
        ? .ready("Key saved. Billed per use.") : .unavailable("No API key saved.")
    }
  }

  private func signIn(_ kind: AgentProviderKind, exe: String) async -> AgentCLI.SignIn {
    let args = kind == .claudeCode ? ["auth", "status", "--json"] : ["login", "status"]
    let collected = LineCollector()
    let outcome = try? await AgentChild.run(
      executable: exe, args: args, env: AgentCLI.environment(root: root), cwd: root,
      onErrorLine: { collected.add($0) }, onLine: { collected.add($0) })
    guard outcome != nil else { return .signedOut("Couldn't start \(kind.title).") }
    return kind == .claudeCode
      ? AgentCLI.parseClaudeAuth(collected.text) : AgentCLI.parseCodexLogin(collected.text)
  }

  // MARK: Attempts

  private enum Attempt: Error {
    case notStarted(String)  // missing, signed out, paid sign-in: safe to fall back
    case failedBeforeActing(String)  // ran and failed; runs are read-only, so safe to fall back
  }

  private func attempt(
    _ p: AgentProvider, prompt: String, status: @escaping @MainActor (String) -> Void
  ) async throws -> String {
    p.kind.isCLI
      ? try await runCLI(p, prompt: prompt, status: status)
      : try await runHTTP(p, prompt: prompt, status: status)
  }

  private func runCLI(
    _ p: AgentProvider, prompt: String, status: @escaping @MainActor (String) -> Void
  ) async throws -> String {
    guard let exe = AgentCLI.locate(p.kind, override: p.path) else {
      throw Attempt.notStarted("\(AgentCLI.executableName[p.kind] ?? "CLI") isn't installed.")
    }
    // Checked every run: a CLI signed in with an API key would bill per use.
    switch await signIn(p.kind, exe: exe) {
    case .plan(let s): states[p.kind] = .ready(s)
    case .paid(let s): throw Attempt.notStarted(s + " Rail only runs CLIs on a plan sign-in.")
    case .signedOut(let s): throw Attempt.notStarted(s)
    }
    try Task.checkCancellation()

    let box = ParserBox(kind: p.kind)
    let outcome: AgentChild.Outcome
    do {
      outcome = try await AgentChild.run(
        executable: exe, args: AgentCLI.arguments(for: p, root: root),
        env: AgentCLI.environment(root: root),
        cwd: root, input: Data(prompt.utf8)
      ) { line in
        guard let s = box.consume(line) else { return }
        DispatchQueue.main.async { MainActor.assumeIsolated { status(s) } }
      }
    } catch {
      throw Attempt.notStarted(error.localizedDescription)
    }
    if outcome.cancelled || Task.isCancelled { throw CancellationError() }

    let parsed = box.snapshot
    if outcome.status == 0, parsed.error == nil, let answer = parsed.answer, !answer.isEmpty {
      return Redact.knownKeys(answer)
    }
    let why = Redact.text(
      parsed.error ?? lastLine(outcome.stderrTail) ?? "exited with code \(outcome.status).")
    // CLI runs are read-only (see AgentCLI.arguments), so nothing changed: falling back is safe.
    throw Attempt.failedBeforeActing(why)
  }

  private func runHTTP(
    _ p: AgentProvider, prompt: String, status: @escaping @MainActor (String) -> Void
  ) async throws -> String {
    var key: String?
    if p.kind.needsKey {
      key = AgentKeychain.key(for: p.kind)
      guard key != nil else { throw Attempt.notStarted("No API key saved.") }
    }
    status("Asking \(p.label)")
    do {
      return Redact.knownKeys(try await AgentHTTP.complete(p, key: key, prompt: prompt))
    } catch is CancellationError {
      throw CancellationError()
    } catch let e as URLError where e.code == .cancelled {
      throw CancellationError()
    } catch {
      // HTTP models have no tools, so nothing changed: safe to try the next provider.
      throw Attempt.failedBeforeActing(Redact.text(error.localizedDescription))
    }
  }

  private func lastLine(_ text: String) -> String? {
    text.split(whereSeparator: \.isNewline).last.map { String($0.prefix(300)) }
  }
}

/// Holds a stream parser fed from the child's reader thread.
private final class ParserBox: @unchecked Sendable {
  private let lock = NSLock()
  private var parser: AgentCLI.StreamParser
  private var lastStatus: String?

  init(kind: AgentProviderKind) { parser = AgentCLI.StreamParser(kind: kind) }

  /// Returns a status line only when it changed.
  func consume(_ line: String) -> String? {
    lock.lock()
    defer { lock.unlock() }
    guard let s = parser.consume(line), s != lastStatus else { return nil }
    lastStatus = s
    return s
  }

  var snapshot: (answer: String?, error: String?) {
    lock.lock()
    defer { lock.unlock() }
    return (parser.answer, parser.errorText)
  }
}

private final class LineCollector: @unchecked Sendable {
  private let lock = NSLock()
  private var lines: [String] = []
  func add(_ s: String) {
    lock.lock()
    if lines.count < 200 { lines.append(s) }
    lock.unlock()
  }
  var text: String {
    lock.lock()
    defer { lock.unlock() }
    return lines.joined(separator: "\n")
  }
}
