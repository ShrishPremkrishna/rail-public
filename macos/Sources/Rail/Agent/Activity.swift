import Foundation

/// Turns tool calls into plain words a person can follow, naming files but never full paths.
enum Activity {
  static func fileName(_ path: String) -> String {
    let name = (path as NSString).lastPathComponent
    return name.isEmpty ? "a file" : name
  }

  static func editing(_ path: String) -> String { "Editing " + fileName(path) }

  static func claude(_ name: String, _ input: JSON) -> String {
    switch name {
    case "Bash":
      return known(input.text("command") ?? "") ?? input.text("description") ?? "Running a command"
    case "Read":
      let path = input.text("file_path") ?? ""
      let picture = URL(fileURLWithPath: path).isPhoto
      // Pictures an agent makes for itself have names that mean nothing to anyone else.
      if picture, path.contains("/work/") { return "Looking at frames" }
      return (picture ? "Looking at " : "Reading ") + fileName(path)
    case "Edit", "MultiEdit", "Write", "NotebookEdit":
      return editing(input.text("file_path") ?? input.text("notebook_path") ?? "")
    case "Glob", "Grep", "LS": return "Searching the project"
    case "WebSearch": return "Searching the web"
    case "WebFetch": return "Reading a web page"
    case "Task", "Agent": return "Handing part of the work to a helper"
    case "Skill": return "Using the \(input.text("skill") ?? "") skill"
    default: return name.hasPrefix("Todo") || name.hasPrefix("Task") ? "Planning" : "Using " + name
    }
  }

  /// The heading of a request for permission.
  static func request(_ agent: String, _ tool: String) -> String {
    let wants =
      switch tool {
      case "Bash", "command": "run this command"
      case "Edit", "MultiEdit", "Write", "NotebookEdit", "files": "change a file"
      case "Read": "read a file outside the project"
      case "WebFetch": "open a web page"
      case "WebSearch": "search the web"
      case "permissions": "have more access"
      default: "use " + tool
      }
    return "\(agent) wants to \(wants)"
  }

  static func command(_ raw: String) -> String { known(raw) ?? "Running a command" }

  /// Codex reports commands inside a shell wrapper, such as /bin/zsh -lc '…'.
  static func bare(_ raw: String) -> String {
    guard let start = raw.range(of: #"^\S*sh -l?c "#, options: .regularExpression) else { return raw }
    let command = raw[start.upperBound...]
    guard command.count > 1, let quote = command.first, "'\"".contains(quote), command.last == quote else {
      return String(command)
    }
    return String(command.dropFirst().dropLast())
  }

  private static func known(_ raw: String) -> String? {
    let rules = [
      ("rail export", "Exporting the video"), ("rail verify", "Checking the video"),
      ("rail preview", "Rendering a cut"), ("rail look", "Looking at frames"),
      ("rail listen", "Listening to the sound"), ("rail words", "Transcribing speech"),
      ("rail voice", "Cleaning up the voice"), ("rail find", "Searching transcripts"),
      ("ffprobe", "Inspecting media"), ("ffmpeg", "Processing video"),
    ]
    let text = raw.lowercased()
    return rules.first { text.contains($0.0) }?.1
  }
}
