import Foundation

/// How Rail drives the Claude Code and Codex CLIs: arguments, environment, and
/// turning their JSON event streams into a final answer plus short human activity lines.
enum AgentCLI {
  static let executableName: [AgentProviderKind: String] = [.claudeCode: "claude", .codex: "codex"]

  /// Folders GUI apps don't have on PATH but CLIs are usually installed in.
  static func searchDirectories(
    home: String = NSHomeDirectory(), path: String? = ProcessInfo.processInfo.environment["PATH"]
  ) -> [String] {
    let extra = [
      "/opt/homebrew/bin", "/usr/local/bin", "\(home)/.local/bin", "\(home)/.claude/local",
      "\(home)/.npm-global/bin", "\(home)/.bun/bin", "\(home)/.volta/bin", "/usr/bin", "/bin",
    ]
    var seen = Set<String>()
    return ((path ?? "").split(separator: ":").map(String.init) + extra).filter {
      !$0.isEmpty && seen.insert($0).inserted
    }
  }

  /// The executable to run: the override if it's executable, else the first match in the search folders.
  static func locate(_ kind: AgentProviderKind, override: String) -> String? {
    let fm = FileManager.default
    let o = (override as NSString).expandingTildeInPath.trimmingCharacters(in: .whitespaces)
    if !o.isEmpty { return fm.isExecutableFile(atPath: o) ? o : nil }
    guard let name = executableName[kind] else { return nil }
    return searchDirectories().map { "\($0)/\(name)" }.first { fm.isExecutableFile(atPath: $0) }
  }

  /// The child's environment: Rail's own, minus anything that would switch a CLI from the
  /// plan sign-in to per-use billing or confuse it into thinking it's nested in another agent.
  /// ROOT/.venv/bin goes first on PATH so `python3` is RAIL's own environment when it has one.
  /// Use it for any child Rail starts (agents, python3, ffmpeg).
  static func environment(root: URL?, base: [String: String] = ProcessInfo.processInfo.environment)
    -> [String: String]
  {
    let keepClaude: Set<String> = ["CLAUDE_CODE_OAUTH_TOKEN", "CLAUDE_CONFIG_DIR"]
    let dropExact: Set<String> = [
      "OPENAI_API_KEY", "OPENAI_BASE_URL", "OPENAI_ORG_ID", "CODEX_API_KEY",
      "AZURE_OPENAI_API_KEY", "AWS_BEARER_TOKEN_BEDROCK",
    ]
    var env = base.filter { key, _ in
      if keepClaude.contains(key) { return true }
      if dropExact.contains(key) { return false }
      if key.hasPrefix("ANTHROPIC_") || key.hasPrefix("CLAUDE") || key.hasPrefix("CODEX_") {
        return false
      }
      return true
    }
    var dirs = searchDirectories(path: base["PATH"])
    if let root {
      let venv = root.appendingPathComponent(".venv/bin").path
      dirs.removeAll { $0 == venv }
      if FileManager.default.fileExists(atPath: venv) { dirs.insert(venv, at: 0) }
    }
    env["PATH"] = dirs.joined(separator: ":")
    env.removeValue(forKey: "PYTHONHOME")
    if env["HOME"] == nil { env["HOME"] = NSHomeDirectory() }
    env["NO_COLOR"] = "1"
    return env
  }

  /// The only tools Claude Code gets: read-only file tools. No Bash (it can't be limited to
  /// trusted commands without an OS sandbox Rail has verified), no Edit/Write, no web.
  /// In-app edits come back as declarative rail-edit output that the app applies.
  /// Read also shows images, so the agent can look at frames and stills that already exist.
  static let claudeTools = ["Read", "Glob", "Grep"]

  /// Flag-level settings (highest precedence): no hooks from any settings file.
  static let claudeSettings = #"{"disableAllHooks":true}"#

  /// Prompt goes on stdin, never argv (argv is visible to every process on the Mac).
  /// Every run is read-only: Claude Code has read-only file tools and Codex runs in its
  /// read-only, offline OS sandbox.
  static func arguments(for p: AgentProvider, root: URL) -> [String] {
    let model = p.model.trimmingCharacters(in: .whitespaces)
    let effort = p.effort.trimmingCharacters(in: .whitespaces)
    switch p.kind {
    case .claudeCode:
      var a = [
        "-p", "--output-format", "stream-json", "--verbose",
        "--no-session-persistence", "--permission-mode", "dontAsk",
        // Project settings only: no user plugins or MCP servers ride along; hooks off.
        "--setting-sources", "project,local", "--strict-mcp-config",
        "--settings", claudeSettings,
        "--tools", claudeTools.joined(separator: ","),
        "--allowedTools", claudeTools.joined(separator: ","),
        "--disallowedTools", "Bash,Edit,Write,NotebookEdit,WebFetch,WebSearch",
      ]
      if !model.isEmpty { a += ["--model", model] }
      if !effort.isEmpty { a += ["--effort", effort] }
      return a
    case .codex:
      var a = [
        "exec", "--json", "--skip-git-repo-check", "--ephemeral", "--ignore-user-config",
        "--sandbox", "read-only", "-c", "approval_policy=\"never\"",
        "-C", root.path,
      ]
      if !model.isEmpty { a += ["-m", model] }
      if !effort.isEmpty { a += ["-c", "model_reasoning_effort=\"\(effort)\""] }
      return a + ["-"]
    default:
      return []
    }
  }

  // MARK: Sign-in checks (local, no model calls)

  static func loginArguments(_ kind: AgentProviderKind) -> [String]? {
    switch kind {
    case .claudeCode: ["auth", "login", "--claudeai"]
    case .codex: ["login"]
    default: nil
    }
  }

  enum SignIn: Equatable, Sendable {
    case plan(String)  // subscription sign-in: uses plan limits, no per-use bill
    case paid(String)  // signed in, but bills per use (API key, cloud provider)
    case signedOut(String)
  }

  /// Reads `claude auth status` JSON.
  static func parseClaudeAuth(_ text: String) -> SignIn {
    guard let start = text.firstIndex(of: "{"),
      let obj = try? JSONSerialization.jsonObject(with: Data(text[start...].utf8)) as? [String: Any]
    else {
      return .signedOut("Couldn't read Claude Code's sign-in status.")
    }
    guard let loggedIn = obj["loggedIn"] as? Bool else {
      return .signedOut("Claude Code did not return a login status.")
    }
    guard loggedIn else {
      return .signedOut("Claude Code needs its own sign-in, separate from other Claude apps.")
    }
    let method = (obj["authMethod"] as? String ?? "").lowercased()
    let provider = (obj["apiProvider"] as? String ?? "firstParty")
    let sub = obj["subscriptionType"] as? String
    if provider != "firstParty" { return .paid("Signed in through \(provider), billed per use.") }
    if sub != nil || method.contains("claude.ai") || method.contains("claudeai")
      || method.contains("oauth") || method.contains("subscription")
    {
      return .plan(
        sub.map { "Signed in with your Claude \($0) plan." } ?? "Signed in with your Claude plan.")
    }
    return .paid(
      "Signed in with an API key (\(method.isEmpty ? "unknown" : method)), billed per use.")
  }

  /// Reads `codex login status` text.
  static func parseCodexLogin(_ text: String) -> SignIn {
    let t = text.lowercased()
    if t.contains("chatgpt") && t.contains("logged in") {
      return .plan("Signed in with your ChatGPT plan.")
    }
    if t.contains("api key") && t.contains("logged in") {
      return .paid("Signed in with an API key, billed per use.")
    }
    return .signedOut("Not signed in. Run codex login in Terminal.")
  }

  // MARK: Event streams

  /// Consumes one CLI's JSONL output. Not thread-safe: feed it from one thread.
  struct StreamParser {
    let kind: AgentProviderKind
    private(set) var finalText: String?
    private(set) var errorText: String?
    /// The agent used a tool beyond reading (shown in tests; runs are read-only, so fallback stays safe).

    private var lastAgentMessage: String?

    init(kind: AgentProviderKind) { self.kind = kind }

    /// Returns a short activity line for the UI, or nil.
    mutating func consume(_ line: String) -> String? {
      guard let data = line.data(using: .utf8),
        let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
      else { return nil }
      return kind == .codex ? codex(obj) : claude(obj)
    }

    /// The answer once the stream ends.
    var answer: String? { finalText ?? lastAgentMessage }

    private mutating func claude(_ o: [String: Any]) -> String? {
      switch o["type"] as? String {
      case "system":
        switch o["subtype"] as? String {
        case "init": return "Reading your request"
        case "compact_boundary": return "Compacting context"
        default: return nil
        }
      case "assistant":
        guard let msg = o["message"] as? [String: Any],
          let content = msg["content"] as? [[String: Any]]
        else { return nil }
        var status: String?
        for block in content {
          switch block["type"] as? String {
          case "tool_use":
            let name = block["name"] as? String ?? ""
            let input = block["input"] as? [String: Any] ?? [:]

            status = Activity.claudeTool(name, input)
          case "text":
            if let t = block["text"] as? String, let s = Activity.firstLine(t) {
              lastAgentMessage = t
              status = s
            }
          case "thinking": status = status ?? "Thinking"
          default: break
          }
        }
        return status
      case "result":
        let text = o["result"] as? String
        let isError =
          (o["is_error"] as? Bool ?? false)
          || (o["subtype"] as? String).map { $0 != "success" } ?? false
        if isError {
          let errs = (o["errors"] as? [Any])?.compactMap { $0 as? String }.joined(separator: " ")
          errorText =
            [text, errs].compactMap { $0?.isEmpty == false ? $0 : nil }.first
            ?? "Claude Code stopped (\(o["subtype"] as? String ?? "error"))."
        } else {
          finalText = text
        }
        return nil
      default:
        return nil
      }
    }

    private mutating func codex(_ o: [String: Any]) -> String? {
      switch o["type"] as? String {
      case "thread.started", "turn.started": return "Reading your request"
      case "turn.completed":
        errorText = nil
        return nil
      case "turn.failed":
        errorText = ((o["error"] as? [String: Any])?["message"] as? String) ?? "Codex stopped."
        return nil
      case "error":
        // Codex also reports retries here; keep the latest as the reason if the run fails.
        errorText = o["message"] as? String ?? errorText
        return nil
      case "item.started", "item.updated", "item.completed":
        guard let item = o["item"] as? [String: Any] else { return nil }
        let completed = o["type"] as? String == "item.completed"
        switch item["type"] as? String {
        case "command_execution":

          return completed ? nil : Activity.command(item["command"] as? String ?? "")
        case "file_change":

          let path = ((item["changes"] as? [[String: Any]])?.first?["path"] as? String) ?? ""
          return Activity.editing(path)
        case "agent_message":
          guard let t = item["text"] as? String else { return nil }
          if completed { lastAgentMessage = t }
          return Activity.firstLine(t)
        case "reasoning": return "Thinking"
        case "todo_list": return "Planning"
        case "mcp_tool_call": return "Using a tool"
        case "web_search": return "Searching the web"
        case "error":
          errorText = item["message"] as? String ?? errorText
          return nil
        default: return nil
        }
      default:
        return nil
      }
    }
  }
}

/// Turns tool calls into plain words a person can follow, naming files but never full paths.
enum Activity {
  static func firstLine(_ text: String, limit: Int = 90) -> String? {
    let line = text.split(whereSeparator: \.isNewline).lazy
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .first { !$0.isEmpty && $0 != "```" }
    guard var l = line else { return nil }
    if l.hasPrefix("```rail-inspect") { return "Preparing media" }
    if l.hasPrefix("```rail-edit") { return "Planning the edit" }
    if l.hasPrefix("```rail-card") { return "Preparing choices" }
    if l.hasPrefix("```") || l.hasPrefix("{") || l.hasPrefix("[{") { return nil }
    l = l.replacingOccurrences(of: "**", with: "")
    if l.hasPrefix("#") { l = l.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces) }
    return l.count > limit ? String(l.prefix(limit - 1)) + "…" : l
  }

  static func fileName(_ path: String) -> String {
    let name = (path as NSString).lastPathComponent
    return name.isEmpty ? "a file" : name
  }

  static func editing(_ path: String) -> String { "Editing \(fileName(path))" }

  static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "heic"]

  static func claudeTool(_ name: String, _ input: [String: Any]) -> String {
    switch name {
    case "Bash":
      let cmd = input["command"] as? String ?? ""
      let known = command(cmd)
      if known != "Running a command" { return known }
      if let d = input["description"] as? String, let s = firstLine(d, limit: 70) { return s }
      return known
    case "Read":
      let p = input["file_path"] as? String ?? ""
      return imageExtensions.contains((p as NSString).pathExtension.lowercased())
        ? "Looking at \(fileName(p))" : "Reading \(fileName(p))"
    case "Edit", "MultiEdit", "Write", "NotebookEdit":
      return editing(input["file_path"] as? String ?? input["notebook_path"] as? String ?? "")
    case "Glob", "Grep", "LS": return "Searching the project"
    case "TodoWrite": return "Planning"
    case "Task", "Agent": return "Handing part of the work to a helper"
    default: return "Using \(name)"
    }
  }

  /// RAIL's own tools first, then common media commands.
  static func command(_ raw: String) -> String {
    let c = raw.lowercased()
    let rules: [(String, String)] = [
      ("studio.py render", c.contains("--preview") ? "Rendering a preview" : "Rendering the video"),
      ("studio.py init", "Creating a new version"),
      ("studio.py edit", c.contains("--trim") ? "Trimming the edit" : "Moving a layer"),
      ("look.py", "Looking at frames"),
      ("words.py", "Transcribing speech"),
      ("captions.py", "Making captions"),
      ("voice.py", "Cleaning up the voice"),
      ("cut.py", "Cutting clips"),
      ("check.py", "Checking the video"),
      ("project.py", "Setting up the project"),
      ("setup.py", "Checking RAIL's setup"),
      ("ffprobe", "Inspecting media"),
      ("ffmpeg", "Processing video"),
    ]
    return rules.first { c.contains($0.0) }?.1 ?? "Running a command"
  }
}
