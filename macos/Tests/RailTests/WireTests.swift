import XCTest

@testable import Rail

/// The exact lines come from real Claude Code 2.1.326 and Codex app-server sessions.
final class WireTests: XCTestCase {
  private func launch(
    _ kind: AgentKind, mode: PermissionMode = .auto, resume: String? = nil
  ) -> AgentLaunch {
    AgentLaunch(
      kind: kind, project: URL(fileURLWithPath: "/rail/projects/a"), root: URL(fileURLWithPath: "/rail"),
      mode: mode, instructions: "Hi", resume: resume)
  }

  private func receive(_ wire: inout any AgentWire, _ json: String) -> (events: [AgentEvent], replies: [JSON]) {
    wire.receive(try! JSONSerialization.jsonObject(with: Data(json.utf8)) as! JSON)
  }

  // MARK: Claude Code

  func testClaudeTurn() {
    var wire = launch(.claude).wire
    XCTAssertEqual(
      receive(&wire, #"{"type":"system","subtype":"init","session_id":"s1"}"#).events,
      [.session("s1"), .turnBegan])
    XCTAssertEqual(
      receive(&wire, #"{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"Hel"}}}"#).events,
      [.delta("Hel")])
    XCTAssertEqual(
      receive(
        &wire,
        #"{"type":"assistant","message":{"content":[{"type":"text","text":"Hello"},{"type":"tool_use","name":"Bash","input":{"command":"rail look a b"}}]}}"#
      ).events, [.message("Hello"), .step("Looking at frames")])
    XCTAssertEqual(
      receive(&wire, #"{"type":"assistant","parent_tool_use_id":"t","message":{"content":[{"type":"text","text":"helper talk"}]}}"#).events, [])
    XCTAssertEqual(
      receive(&wire, #"{"type":"result","subtype":"success","is_error":false}"#).events,
      [.turnEnded(problem: nil)])
    XCTAssertEqual(
      receive(&wire, #"{"type":"result","subtype":"success","is_error":true,"result":"Limit reached"}"#).events,
      [.turnEnded(problem: "Limit reached")])
  }

  func testClaudeIsNotDoneWhileItsOwnJobRuns() {
    var wire = launch(.claude).wire
    let done = #"{"type":"result","subtype":"success","is_error":false}"#
    _ = receive(&wire, #"{"type":"system","subtype":"background_tasks_changed","tasks":[{"description":"Render"}]}"#)
    XCTAssertEqual(receive(&wire, done).events, [.step("Waiting for: Render")])
    _ = receive(&wire, #"{"type":"system","subtype":"background_tasks_changed","tasks":[]}"#)
    XCTAssertEqual(receive(&wire, done).events, [.turnEnded(problem: nil)])
  }

  func testClaudeApproval() throws {
    var wire = launch(.claude, mode: .ask).wire
    let asked = receive(
      &wire,
      #"{"type":"control_request","request_id":"r1","request":{"subtype":"can_use_tool","tool_name":"Bash","input":{"command":"rm x","description":"Tidy up","dangerouslyDisableSandbox":true},"description":"Tidy up"}}"#
    )
    XCTAssertEqual(
      asked.events,
      [
        .approval(
          AgentApproval(
            id: "r1", title: "Claude Code wants to run this command",
            detail: "rm x\ndangerouslyDisableSandbox: true\ndescription: Tidy up"))
      ])
    let reply = try XCTUnwrap(wire.answer("r1", allow: true).first).object("response").object("response")
    XCTAssertEqual(reply.text("behavior"), "allow")
    XCTAssertEqual(reply.object("updatedInput").text("command"), "rm x")
    XCTAssertTrue(wire.answer("r1", allow: true).isEmpty, "Answered once")
  }

  func testAutoOnlyAnswersForCommandsTheSandboxHolds() {
    let ask = { (tool: String, input: String) in
      #"{"type":"control_request","request_id":"r","request":{"subtype":"can_use_tool","tool_name":"\#(tool)","input":\#(input)}}"#
    }
    let loop = ask("Bash", #"{"command":"for f in *; do echo $f; done"}"#)
    var held = launch(.claude).wire
    let answered = receive(&held, loop)
    XCTAssertTrue(answered.events.isEmpty)
    XCTAssertEqual(
      answered.replies.first?.object("response").object("response").text("behavior"), "allow")
    let leaving = ask("Bash", #"{"command":"touch /x","dangerouslyDisableSandbox":true}"#)
    for line in [leaving, ask("Write", #"{"file_path":"/x"}"#), ask("WebFetch", #"{"url":"https://x"}"#)] {
      let asked = receive(&held, line)
      XCTAssertEqual(asked.events.count, 1, line)
      XCTAssertTrue(asked.replies.isEmpty, line)
    }
    var exempt = launch(.claude)
    exempt.confined = false
    for launch in [exempt, launch(.claude, mode: .ask)] {
      var wire = launch.wire
      XCTAssertEqual(receive(&wire, loop).events.count, 1)
    }
  }

  func testOwnSettingsDecideWhetherCommandsAreConfined() throws {
    let file = FileManager.default.temporaryDirectory.appending(path: "rail-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: file) }
    XCTAssertTrue(AgentLocator.isConfined(by: [file]))
    let cases = [
      (#"{"permissions":{"ask":["WebFetch"]}}"#, true), (#"{"sandbox":{"excludedCommands":["docker *"]}}"#, false),
      (#"{"permissions":{"ask":["Bash(git *)"]}}"#, false), ("not json", false),
      (#"{"sandbox":{"enabled":false}}"#, false),
    ]
    for (text, confined) in cases {
      try Data(text.utf8).write(to: file)
      XCTAssertEqual(AgentLocator.isConfined(by: [file]), confined, text)
    }
  }

  func testSavedValuesCannotBecomeOptions() {
    let flag = "--dangerously-skip-permissions"
    var start = launch(.claude, resume: flag)
    start.model = flag
    XCTAssertFalse(start.wire.arguments.contains(flag))
    XCTAssertFalse(Chat.isPlain(flag))
    XCTAssertFalse(Chat.isPlain("a b"))
    XCTAssertTrue(Chat.isPlain("1ad9a025-9b14-47a7-9d74-b618267e935a"))
  }

  func testClaudeMissingSessionIsLostOnlyBeforeItStarts() {
    let failed = #"{"type":"result","subtype":"error_during_execution","is_error":true}"#
    var wire = launch(.claude, resume: "old").wire
    XCTAssertEqual(receive(&wire, failed).events, [.lost])
    wire = launch(.claude, resume: "old").wire
    _ = receive(&wire, #"{"type":"system","subtype":"init","session_id":"old"}"#)
    XCTAssertEqual(receive(&wire, failed).events, [.turnEnded(problem: "Claude Code stopped early.")])
  }

  func testClaudeArgumentsKeepProjectsFromConfiguringTheAgent() throws {
    for mode in PermissionMode.allCases {
      let list = launch(.claude, mode: mode).wire.arguments
      XCTAssertEqual(list[try XCTUnwrap(list.firstIndex(of: "--setting-sources")) + 1], "user")
      XCTAssertEqual(list.contains("bypassPermissions"), mode == .full)
      XCTAssertEqual(list.contains { $0.contains(#""enabled":true"#) }, mode == .auto)
      XCTAssertEqual(
        list[try XCTUnwrap(list.firstIndex(of: "--disallowedTools")) + 1],
        "AskUserQuestion,EnterPlanMode,ExitPlanMode,Edit(//rail/preferences.md),Edit(//rail/projects/a/preferences.md)",
        "Claude's own editor never touches preferences, even with full access")
      XCTAssertEqual(
        list.contains { $0.contains(#""denyWrite":["/rail/preferences.md","/rail/projects/a/preferences.md"]"#) },
        mode == .auto, "Nor do the commands it runs")
      XCTAssertFalse(list[try XCTUnwrap(list.firstIndex(of: "--allowedTools")) + 1].contains("Edit"))
    }
  }

  // MARK: Codex

  private func codexReady(_ mode: PermissionMode = .auto, resume: String? = nil, sending: [String] = [])
    throws -> (wire: any AgentWire, thread: JSON, after: [JSON])
  {
    var wire = launch(.codex, mode: mode, resume: resume).wire
    XCTAssertEqual(wire.open().first?.text("method"), "initialize")
    for text in sending { XCTAssertTrue(wire.send(text).isEmpty, "Waits until the thread is open") }
    let hello = receive(&wire, #"{"id":1,"result":{}}"#).replies
    XCTAssertEqual(hello.map { $0.text("method") }, ["initialized", resume == nil ? "thread/start" : "thread/resume"])
    let opened = receive(&wire, #"{"id":2,"result":{"thread":{"id":"t1"},"activePermissionProfile":{"id":"rail-project"}}}"#)
    XCTAssertEqual(opened.events, [.session("t1")])
    return (wire, hello[1].object("params"), opened.replies)
  }

  func testCodexStartsSteersAndRestarts() throws {
    var (wire, thread, after) = try codexReady(sending: ["First", "Second"])
    XCTAssertNil(thread["sandbox"], "Codex takes a sandbox or a permission profile, not both")
    let config = thread.object("config")
    XCTAssertEqual(config.text("default_permissions"), "rail-project")
    XCTAssertEqual(config.object("permissions.rail-project").text("extends"), ":workspace")
    XCTAssertEqual(
      config.object("permissions.rail-project").object("filesystem").object(":workspace_roots").text("preferences.md"), "read",
      "Only Rail writes preferences")
    XCTAssertEqual(thread.text("cwd"), "/rail/projects/a")
    XCTAssertEqual(after.first?.text("method"), "turn/start")
    XCTAssertEqual(
      after.first?.object("params").objects("input").first?.text("text"), "First\n\nSecond")
    XCTAssertEqual(
      receive(&wire, #"{"method":"turn/started","params":{"threadId":"t1","turn":{"id":"u1"}}}"#).events,
      [.turnBegan])
    let steer = wire.send("Warmer")
    XCTAssertEqual(steer.first?.text("method"), "turn/steer")
    XCTAssertEqual(steer.first?.object("params").text("expectedTurnId"), "u1")
    // The turn ended first, so the thought starts the next turn instead of getting lost.
    let retried = receive(&wire, #"{"id":4,"error":{"code":-1,"message":"no active turn"}}"#).replies
    XCTAssertEqual(retried.first?.text("method"), "turn/start")
    XCTAssertEqual(
      receive(&wire, #"{"method":"turn/completed","params":{"threadId":"t1","turn":{"id":"u1","status":"failed","error":{"message":"Limit"}}}}"#).events,
      [.turnEnded(problem: "Limit")])
  }

  func testCodexMessagesStepsAndHelpers() throws {
    var (wire, _, _) = try codexReady()
    XCTAssertEqual(
      receive(&wire, #"{"method":"item/started","params":{"threadId":"t1","item":{"type":"commandExecution","command":"/bin/zsh -lc 'ffmpeg -i a'"}}}"#).events,
      [.step("Processing video")])
    XCTAssertEqual(
      receive(&wire, #"{"method":"item/completed","params":{"threadId":"t1","item":{"type":"agentMessage","text":"Done"}}}"#).events,
      [.message("Done")])
    XCTAssertEqual(
      receive(&wire, #"{"method":"item/completed","params":{"threadId":"t2","item":{"type":"agentMessage","text":"helper talk"}}}"#).events, [])
  }

  func testCodexApprovalsKeepTheRequestID() throws {
    var (wire, _, _) = try codexReady(.ask)
    let asked = receive(
      &wire,
      #"{"id":7,"method":"item/commandExecution/requestApproval","params":{"threadId":"t1","reason":"Needs the network","command":"/bin/zsh -lc 'curl x'"}}"#
    )
    XCTAssertEqual(
      asked.events,
      [
        .approval(
          AgentApproval(
            id: "7", title: "Codex wants to run this command", detail: "curl x\nreason: Needs the network"))
      ])
    let access = receive(
      &wire,
      #"{"id":9,"method":"item/permissions/requestApproval","params":{"threadId":"t1","permissions":{"network":{"enabled":true}}}}"#
    )
    XCTAssertEqual(
      access.events,
      [.approval(AgentApproval(id: "9", title: "Codex wants to have more access", detail: #"{"network":{"enabled":true}}"#))])
    let reply = try XCTUnwrap(wire.answer("7", allow: false).first)
    XCTAssertEqual(reply["id"] as? Int, 7)
    XCTAssertEqual(reply.object("result").text("decision"), "decline")
    XCTAssertNotNil(receive(&wire, #"{"id":8,"method":"something/new","params":{}}"#).replies.first?["error"])
  }

  func testCodexRunsNothingUntilItConfirmsItsLimits() {
    var wire = launch(.codex).wire
    _ = wire.open()
    _ = wire.send("First")
    _ = receive(&wire, #"{"id":1,"result":{}}"#)
    let old = receive(&wire, #"{"id":2,"result":{"thread":{"id":"t1"}}}"#)
    XCTAssertTrue(old.replies.isEmpty, "The request is never sent")
    XCTAssertEqual(
      old.events, [.turnEnded(problem: "This Codex can't keep to Rail's limits. Update Codex, then try again.")])
  }

  func testCodexMissingThreadIsLost() {
    var wire = launch(.codex, resume: "gone").wire
    _ = wire.open()
    _ = receive(&wire, #"{"id":1,"result":{}}"#)
    XCTAssertEqual(receive(&wire, #"{"id":2,"error":{"message":"no rollout found"}}"#).events, [.lost])
  }

  // MARK: Words

  func testActivityNamesFilesButNotPaths() {
    XCTAssertEqual(Activity.claude("Read", ["file_path": "/x/frame.png"]), "Looking at frame.png")
    XCTAssertEqual(Activity.claude("Read", ["file_path": "/x/work/draft_sheet.jpg"]), "Looking at frames")
    XCTAssertEqual(Activity.claude("Write", ["file_path": "/x/cut.py"]), "Editing cut.py")
    XCTAssertEqual(Activity.claude("Bash", ["command": "ls", "description": "List clips"]), "List clips")
    XCTAssertEqual(Activity.command("ls -la"), "Running a command")
  }

  @MainActor func testSignInAnswers() {
    XCTAssertEqual(
      AgentAccounts.claude(#"{"loggedIn":true,"subscriptionType":"max"}"#), .ready("Signed in with your Max plan"))
    XCTAssertEqual(AgentAccounts.claude(#"{"loggedIn":false}"#), .signedOut)
    XCTAssertEqual(
      AgentAccounts.claude(#"{"loggedIn":true,"authMethod":"api_key","apiKeySource":"ANTHROPIC_API_KEY"}"#),
      .ready("Using ANTHROPIC_API_KEY. Billed per use"), "It says who pays")
    XCTAssertEqual(AgentAccounts.codex("Logged in using ChatGPT"), .ready("Signed in with your ChatGPT plan"))
    XCTAssertEqual(AgentAccounts.codex("Not logged in"), .signedOut)
  }

  func testClaudeKeepsItsOwnWaysToSignInAndCodexGetsNone() {
    let names = ["ANTHROPIC_API_KEY", "CLAUDE_CODE_USE_BEDROCK", "RAIL_TEST_OTHER"]
    let before = names.map { ProcessInfo.processInfo.environment[$0] }
    for name in names { setenv(name, "x", 1) }
    defer { for (name, value) in zip(names, before) { if let value { setenv(name, value, 1) } else { unsetenv(name) } } }
    let root = URL(fileURLWithPath: "/rail")
    let claude = AgentLocator.environment(root: root, for: .claude)
    XCTAssertEqual(names.map { claude[$0] != nil }, [true, true, false])
    let codex = AgentLocator.environment(root: root, for: .codex)
    XCTAssertEqual(names.map { codex[$0] != nil }, [false, false, false])
  }

  func testAProblemReportHidesKeysAndTheAccountName() throws {
    let clean = Report.clean("Couldn't read \(NSHomeDirectory())/rail/a.mov, api_key=hunter2hunter2")
    XCTAssertEqual(clean, "Couldn't read ~/rail/a.mov, api_key=[redacted]")
    let link = Report.link("Export + sound\nsecond line", "Rail 1")
    let items = try XCTUnwrap(URLComponents(url: link, resolvingAgainstBaseURL: false)?.queryItems)
    XCTAssertEqual(items.map(\.value), ["Export + sound", "Export + sound\nsecond line\n\n---\nRail 1"])
    XCTAssertFalse(link.absoluteString.contains("+"), "GitHub would read a plus as a space")
  }
}
