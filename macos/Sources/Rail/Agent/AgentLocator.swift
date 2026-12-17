import Foundation

/// Finds the installed agents and prepares the environment they run in.
enum AgentLocator {
  /// Apps opened from Finder don't get the PATH a terminal has.
  private static var folders: [String] {
    let home = NSHomeDirectory()
    let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
    let usual = [
      "/opt/homebrew/bin", "/usr/local/bin", "\(home)/.local/bin", "\(home)/.claude/local",
      "\(home)/.npm-global/bin", "\(home)/.bun/bin", "\(home)/.volta/bin", "/usr/bin", "/bin",
      "/usr/sbin", "/sbin",
    ]
    var seen = Set<String>()
    return (path.split(separator: ":").map(String.init) + usual).filter { seen.insert($0).inserted }
  }

  static func find(_ kind: AgentKind) -> String? {
    folders.map { $0 + "/" + kind.executable }
      .first { FileManager.default.isExecutableFile(atPath: $0) }
  }

  /// The settings Claude Code reads in Rail: the creator's own, and any their organization manages.
  static var claudeSettings: [URL] {
    let home = URL(fileURLWithPath: NSHomeDirectory()).appending(path: ".claude")
    let own = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"].map { URL(fileURLWithPath: $0) } ?? home
    let managed = URL(fileURLWithPath: "/Library/Application Support/ClaudeCode")
    return [own.appending(path: "settings.json"), managed.appending(path: "managed-settings.json")]
      + managed.appending(path: "managed-settings.d").children
  }

  /// Whether Claude Code's sandbox holds every command. Settings can let some commands skip it, or say
  /// that some must always be asked about. Settings that can't be read count as if they did.
  static func isConfined(by settings: [URL]) -> Bool {
    settings.filter(\.exists).allSatisfy { file in
      guard let data = try? Data(contentsOf: file),
        let json = try? JSONSerialization.jsonObject(with: data) as? JSON
      else { return false }
      let sandbox = json.object("sandbox")
      let exempt = sandbox["excludedCommands"] as? [Any] ?? []
      let ask = json.object("permissions")["ask"] as? [String] ?? []
      return exempt.isEmpty && sandbox["enabled"] as? Bool != false && !ask.contains { $0.hasPrefix("Bash") }
    }
  }

  /// Each agent signs in its own way. Claude Code also accepts a key or a cloud account from the
  /// environment, so those reach it and nothing else does. Settings shows which one it is using.
  /// Rail's tools come first on PATH.
  static func environment(root: URL, for kind: AgentKind? = nil) -> [String: String] {
    let kept = [
      "HOME", "SHELL", "TERM", "USER", "LOGNAME", "TMPDIR", "LANG", "LC_ALL", "LC_CTYPE", "TZ",
      "CLAUDE_CONFIG_DIR", "CODEX_HOME",
    ]
    let accounts = kind == .claude ? ["ANTHROPIC_", "CLAUDE_CODE_USE_", "CLAUDE_CODE_OAUTH_TOKEN", "AWS_"] : []
    var env = ProcessInfo.processInfo.environment.filter { item in
      kept.contains(item.key) || accounts.contains { item.key.hasPrefix($0) }
    }
    let tools = ["", ".runtime/bin", ".venv/bin"].map { root.appending(path: $0).path }
      .filter { FileManager.default.fileExists(atPath: $0) }
    env["PATH"] = (tools + folders.filter { !tools.contains($0) }).joined(separator: ":")
    env["RAIL_HOME"] = root.path
    env["NO_COLOR"] = "1"
    return env
  }
}
