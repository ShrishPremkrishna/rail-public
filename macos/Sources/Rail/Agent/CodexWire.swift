import Foundation

/// Codex's app server, the JSON-RPC interface its own desktop clients use.
struct CodexWire: AgentWire {
  /// The name of Rail's own limits in Codex, unlikely to be one the person already uses.
  private static let limits = "rail-project"
  let launch: AgentLaunch
  private enum Call { case hello, thread, turn, steer(String), interrupt }
  private var calls: [Int: Call] = [:]
  private var count = 0
  private var thread: String?
  private var turn: String?
  /// Messages sent before the conversation was ready.
  private var waiting: [String] = []
  /// Requests from Codex that need an answer, with the exact ID and reply shape it expects.
  private var pending: [String: (id: Any, allow: JSON, deny: JSON)] = [:]
  private var edits: [String: String] = [:]

  init(launch: AgentLaunch) { self.launch = launch }

  var arguments: [String] { ["app-server"] }

  private mutating func call(_ kind: Call, _ method: String, _ params: JSON) -> JSON {
    count += 1
    calls[count] = kind
    return ["id": count, "method": method, "params": params]
  }

  mutating func open() -> [JSON] {
    let client = ["name": "rail", "title": "Rail", "version": "1"]
    return [call(.hello, "initialize", ["clientInfo": client])]
  }

  mutating func send(_ text: String) -> [JSON] {
    guard let thread else {
      waiting.append(text)
      return []
    }
    let input = [["type": "text", "text": text]]
    if let turn {
      return [
        call(
          .steer(text), "turn/steer", ["threadId": thread, "expectedTurnId": turn, "input": input])
      ]
    }
    var params: JSON = ["threadId": thread, "input": input]
    if !launch.effort.isEmpty { params["effort"] = launch.effort }
    return [call(.turn, "turn/start", params)]
  }

  mutating func interrupt() -> [JSON] {
    waiting = []
    guard let thread, let turn else { return [] }
    return [call(.interrupt, "turn/interrupt", ["threadId": thread, "turnId": turn])]
  }

  mutating func answer(_ id: String, allow: Bool) -> [JSON] {
    guard let request = pending.removeValue(forKey: id) else { return [] }
    return [["id": request.id, "result": allow ? request.allow : request.deny]]
  }

  mutating func receive(_ line: JSON) -> (events: [AgentEvent], replies: [JSON]) {
    guard let method = line.text("method") else { return reply(line) }
    let params = line.object("params")
    if let id = line["id"] { return request(method, id, params) }
    // Helpers the agent starts run on their own threads.
    if let other = params.text("threadId"), other != thread { return ([], []) }
    switch method {
    case "turn/started":
      turn = params.object("turn").text("id")
      return ([.turnBegan], [])
    case "item/agentMessage/delta": return ([.delta(params.text("delta") ?? "")], [])
    case "item/started": return (step(params.object("item")).map { [.step($0)] } ?? [], [])
    case "item/completed":
      let item = params.object("item")
      guard item.text("type") == "agentMessage",
        let text = item.text("text")?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty
      else { return ([], []) }
      return ([.message(text)], [])
    case "error":
      return (params["willRetry"] as? Bool == true ? [.step("Reconnecting to Codex")] : [], [])
    case "turn/completed":
      turn = nil
      let ended = params.object("turn")
      let problem = ended.object("error").text("message")
      return ([.turnEnded(problem: ended.text("status") == "completed" ? nil : problem ?? "Codex stopped early.")], [])
    default: return ([], [])
    }
  }

  private mutating func reply(_ line: JSON) -> (events: [AgentEvent], replies: [JSON]) {
    guard let id = line["id"] as? Int, let call = calls.removeValue(forKey: id) else { return ([], []) }
    let problem = (line["error"] as? JSON).map { $0.text("message") ?? "Codex reported an error." }
    switch call {
    case .hello:
      if let problem { return ([.turnEnded(problem: problem)], []) }
      // Rail passes the instructions itself, so they work wherever the folder lives.
      var config: JSON = ["project_doc_max_bytes": 0]
      var params: JSON = [
        "cwd": launch.project.path, "approvalPolicy": launch.mode == .full ? "never" : "on-request",
        "developerInstructions": launch.instructions,
      ]
      switch launch.mode {
      case .ask: params["sandbox"] = "read-only"
      case .full: params["sandbox"] = "danger-full-access"
      case .auto:
        // The project is writable, except for the preferences. Rail writes those once the person agrees.
        config["default_permissions"] = Self.limits
        config["permissions.\(Self.limits)"] =
          ["extends": ":workspace", "filesystem": [":workspace_roots": ["preferences.md": "read"]]] as JSON
      }
      params["config"] = config
      if !launch.model.isEmpty { params["model"] = launch.model }
      if let resume = launch.resume {
        params["threadId"] = resume
        params["excludeTurns"] = true
      }
      return (
        [],
        [
          ["method": "initialized"],
          self.call(.thread, launch.resume == nil ? "thread/start" : "thread/resume", params),
        ]
      )
    case .thread:
      if let problem { return ([launch.resume == nil ? .turnEnded(problem: problem) : .lost], []) }
      // An older Codex ignores limits it doesn't know. Nothing runs until it confirms them.
      if launch.mode == .auto, line.object("result").object("activePermissionProfile").text("id") != Self.limits {
        return ([.turnEnded(problem: "This Codex can't keep to Rail's limits. Update Codex, then try again.")], [])
      }
      let opened = line.object("result").object("thread").text("id") ?? ""
      thread = opened
      let text = waiting.joined(separator: "\n\n")
      waiting = []
      return ([.session(opened)], text.isEmpty ? [] : send(text))
    case .turn: return (problem.map { [.turnEnded(problem: $0)] } ?? [], [])
    case .steer(let text):
      // The turn finished just before this arrived, so it starts the next one.
      guard problem != nil else { return ([], []) }
      turn = nil
      return ([], send(text))
    case .interrupt: return ([], [])
    }
  }

  private mutating func request(_ method: String, _ id: Any, _ params: JSON)
    -> (events: [AgentEvent], replies: [JSON])
  {
    var allow: JSON = ["decision": "accept"]
    var deny: JSON = ["decision": "decline"]
    var shown = params
    let tool: String
    switch method {
    case "item/commandExecution/requestApproval":
      tool = "command"
      shown["command"] = params.text("command").map(Activity.bare)
    case "item/fileChange/requestApproval":
      tool = "files"
      shown["files"] = edits[params.text("itemId") ?? ""]
    case "item/permissions/requestApproval":
      tool = "permissions"
      (allow, deny) = (["permissions": params.object("permissions")], ["permissions": JSON()])
    default:
      return ([], [["id": id, "error": ["code": -32601, "message": "Ask in the chat instead."]]])
    }
    let key = "\(id)"
    pending[key] = (id, allow, deny)
    // Protocol bookkeeping says nothing about what would happen. Any other field is shown.
    let bookkeeping: Set = [
      "threadId", "turnId", "itemId", "approvalId", "startedAtMs", "commandActions", "availableDecisions",
      "proposedExecpolicyAmendment", "proposedNetworkPolicyAmendments",
    ]
    let detail = shown.readable(first: [tool], hiding: bookkeeping)
    return ([.approval(AgentApproval(id: key, title: Activity.request("Codex", tool), detail: detail))], [])
  }

  private mutating func step(_ item: JSON) -> String? {
    switch item.text("type") {
    case "commandExecution": return Activity.command(item.text("command") ?? "")
    case "fileChange":
      let paths = item.objects("changes").compactMap { $0.text("path") }
      edits[item.text("id") ?? ""] = paths.joined(separator: "\n")
      return Activity.editing(paths.first ?? "")
    case "webSearch": return "Searching the web"
    case "imageView": return "Looking at " + Activity.fileName(item.text("path") ?? "")
    case "mcpToolCall": return "Using " + (item.text("tool") ?? "a tool")
    case "collabAgentToolCall": return "Handing part of the work to a helper"
    case "contextCompaction": return "Tidying up its memory"
    default: return nil
    }
  }
}
