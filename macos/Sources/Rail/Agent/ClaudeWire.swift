import Foundation

/// Claude Code's streaming JSON mode.
struct ClaudeWire: AgentWire {
  let launch: AgentLaunch
  private var started = false
  private var requests = 0
  /// Jobs the agent started and will come back to, such as a long render.
  private var background: [String] = []
  /// Claude Code expects the approved tool input back.
  private var pending: [String: JSON] = [:]

  init(launch: AgentLaunch) { self.launch = launch }

  var arguments: [String] {
    let mode =
      switch launch.mode {
      case .ask: "manual"
      case .auto: "acceptEdits"
      case .full: "bypassPermissions"
      }
    // Preferences are written by Rail, once the person agrees.
    let preferences = Preferences(root: launch.root, project: launch.project)
    let kept = Preferences.Scope.allCases.compactMap(preferences.file).map(\.path)
    // In Auto, commands run in Claude Code's sandbox, which can write only to the project.
    let sandbox: JSON = [
      "enabled": true, "autoAllowBashIfSandboxed": true, "failIfUnavailable": true,
      "filesystem": ["denyWrite": kept],
    ]
    let settings =
      launch.mode == .auto
      ? (try? JSONSerialization.data(withJSONObject: ["sandbox": sandbox], options: [.sortedKeys, .withoutEscapingSlashes]))
        .map { String(decoding: $0, as: UTF8.self) } ?? "" : "{}"
    var allowed = ["Read(/\(launch.root.path)/**)"]
    if launch.mode == .auto { allowed.append("WebSearch") }
    var list = [
      "-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
      "--include-partial-messages",
      // The creator's own settings apply. Settings inside an imported project never do.
      "--setting-sources", "user",
      "--permission-mode", mode, "--permission-prompt-tool", "stdio",
      "--settings", settings, "--allowedTools", allowed.joined(separator: ","),
      // The first three open terminal screens. In Rail the agent asks in the chat.
      "--disallowedTools",
      (["AskUserQuestion", "EnterPlanMode", "ExitPlanMode"] + kept.map { "Edit(/\($0))" }).joined(separator: ","),
      "--append-system-prompt", launch.instructions,
    ]
    // Joined with "=", so a saved value can never be read as another option.
    if !launch.model.isEmpty { list.append("--model=" + launch.model) }
    if !launch.effort.isEmpty { list.append("--effort=" + launch.effort) }
    if let id = launch.resume { list.append("--resume=" + id) }
    return list
  }

  func open() -> [JSON] { [] }

  func send(_ text: String) -> [JSON] {
    [["type": "user", "message": ["role": "user", "content": text]]]
  }

  mutating func interrupt() -> [JSON] {
    requests += 1
    return [
      [
        "type": "control_request", "request_id": "rail-\(requests)",
        "request": ["subtype": "interrupt"],
      ]
    ]
  }

  mutating func answer(_ id: String, allow: Bool) -> [JSON] {
    guard let input = pending.removeValue(forKey: id) else { return [] }
    return [
      respond(
        id,
        allow
          ? ["behavior": "allow", "updatedInput": input]
          : ["behavior": "deny", "message": "The creator said no to this."])
    ]
  }

  private func respond(_ id: String, _ response: JSON) -> JSON {
    [
      "type": "control_response",
      "response": ["subtype": "success", "request_id": id, "response": response],
    ]
  }

  mutating func receive(_ line: JSON) -> (events: [AgentEvent], replies: [JSON]) {
    // Helpers the agent starts report here too. Only the agent itself speaks in the chat.
    let helper = line.text("parent_tool_use_id") != nil
    switch line.text("type") {
    case "system":
      switch line.text("subtype") {
      case "init":
        started = true
        return ([.session(line.text("session_id") ?? ""), .turnBegan], [])
      case "background_tasks_changed":
        background = line.objects("tasks").map { $0.text("description") ?? "a background job" }
        return ([], [])
      case "compact_boundary": return ([.step("Tidying up its memory")], [])
      default: return ([], [])
      }

    case "stream_event":
      let delta = line.object("event").object("delta")
      guard !helper, delta.text("type") == "text_delta", let text = delta.text("text") else {
        return ([], [])
      }
      return ([.delta(text)], [])

    case "assistant":
      let events = line.object("message").objects("content").compactMap { block -> AgentEvent? in
        switch block.text("type") {
        case "tool_use":
          return .step(Activity.claude(block.text("name") ?? "", block.object("input")))
        case "text":
          let text = (block.text("text") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
          return helper || text.isEmpty ? nil : .message(text)
        default: return nil
        }
      }
      return (events, [])

    case "control_request":
      let id = line.text("request_id") ?? ""
      let request = line.object("request")
      guard request.text("subtype") == "can_use_tool" else { return ([], [respond(id, [:])]) }
      let input = request.object("input")
      pending[id] = input
      let tool = request.text("tool_name") ?? ""
      if tool == "Bash", launch.mode == .auto, launch.confined, input["dangerouslyDisableSandbox"] == nil {
        // Claude Code asks about anything it can't read ahead of time, such as a loop. Its sandbox
        // still stops the command from writing outside the project, so there is nothing to decide.
        return ([], answer(id, allow: true))
      }
      let main = ["command", "file_path", "notebook_path", "url", "host", "query"].first { input[$0] != nil }
      return (
        [
          .approval(
            AgentApproval(
              id: id, title: Activity.request("Claude Code", tool),
              detail: input.readable(first: main.map { [$0] } ?? [])))
        ], []
      )

    case "control_cancel_request":
      pending[line.text("request_id") ?? ""] = nil
      return ([], [])

    case "result":
      let failed = line["is_error"] as? Bool ?? false
      if failed, launch.resume != nil, !started { return ([.lost], []) }
      guard failed || line.text("subtype") != "success" else {
        // It picks the work up again by itself when the job is done.
        if let job = background.first { return ([.step("Waiting for: " + job)], []) }
        return ([.turnEnded(problem: nil)], [])
      }
      let errors = (line["errors"] as? [String] ?? []).joined(separator: " ")
      return (
        [.turnEnded(problem: line.text("result") ?? (errors.isEmpty ? "Claude Code stopped early." : errors))],
        []
      )

    default: return ([], [])
    }
  }
}
