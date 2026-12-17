import XCTest

@testable import Rail

/// Runs whole conversations against a small stand-in for Claude Code, so nothing here contacts a
/// model. Set RAIL_LIVE=claude or RAIL_LIVE=codex to run the last test against the real one.
@MainActor final class ConversationTests: XCTestCase {
  private var root: URL!
  private var project: URL!
  private var path = ""

  /// Echoes each message. "wait" keeps the turn open until the next message arrives.
  private let agent = #"""
    #!/usr/bin/env python3
    import json, sys
    args = sys.argv
    say = lambda **line: print(json.dumps(line), flush=True)
    resumed = next((a.split("=", 1)[1] for a in args if a.startswith("--resume=")), None)
    if resumed == "gone":
        say(type="result", subtype="error_during_execution", is_error=True)
        sys.exit(1)
    text = lambda t: say(type="assistant", message={"content": [{"type": "text", "text": t}]})
    waiting = False
    for line in sys.stdin:
        line = json.loads(line)
        if line["type"] == "control_request":
            say(type="result", subtype="error_during_execution", is_error=True)
            waiting = False
            continue
        if line["type"] == "control_response":
            text(line["response"]["response"]["behavior"])
            say(type="result", subtype="success", is_error=False)
            continue
        said = line["message"]["content"]
        if not waiting:
            say(type="system", subtype="init", session_id=resumed or "s1")
        if said == "crash":
            print("It broke", file=sys.stderr)
            sys.exit(1)
        if said == "learn":
            open("../../preferences.md", "w").write("- Start fast\n")
        if said in ("propose", "agree", "sneak"):
            line = {"add": "Never heard of" if said == "sneak" else "Start fast", "for": "project" if said == "agree" else "all", "agreed": said != "propose"}
            text("Okay?\n```rail-preference\n" + json.dumps(line) + "\n```")
            say(type="result", subtype="success", is_error=False)
            continue
        if said == "ask":
            say(type="control_request", request_id="q", request={"subtype": "can_use_tool", "tool_name": "Write", "input": {"file_path": "/x"}})
            continue
        text(("resumed " if resumed else "") + "heard " + said)
        waiting = said == "wait"
        if not waiting:
            say(type="result", subtype="success", is_error=False)
    """#

  override func setUp() async throws {
    let fm = FileManager.default
    root = fm.temporaryDirectory.resolvingSymlinksInPath().appending(path: UUID().uuidString)
    project = root.appending(path: "projects/a")
    try fm.createDirectory(at: project, withIntermediateDirectories: true)
    let bin = root.appending(path: "bin")
    try fm.createDirectory(at: bin, withIntermediateDirectories: true)
    let script = agent.split(separator: "\n", omittingEmptySubsequences: false)
      .joined(separator: "\n")
    try script.write(to: bin.appending(path: "claude"), atomically: true, encoding: .utf8)
    try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin.appending(path: "claude").path)
    path = ProcessInfo.processInfo.environment["PATH"] ?? ""
    setenv("PATH", bin.path + ":" + path, 1)
  }

  override func tearDown() async throws {
    setenv("PATH", path, 1)
    try? FileManager.default.removeItem(at: root)
  }

  private func until(_ seconds: Double = 10, line: UInt = #line, _ check: () -> Bool) async throws {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end {
      if check() { return }
      try await Task.sleep(for: .milliseconds(25))
    }
    XCTFail("Timed out", line: line)
  }

  private func store() -> ChatStore { ChatStore(project: project, accounts: AgentAccounts(root: root)) }
  private func said(_ chat: Conversation) -> [String] { chat.chat.messages.map(\.text) }

  func testThoughtsReachTheSameRunningTurn() async throws {
    let store = store()
    let chat = store.selected
    chat.send("wait")
    try await until { chat.chat.messages.count == 2 }
    XCTAssertNotNil(chat.working)
    XCTAssertTrue(store.isWorking)
    chat.send("warmer")
    try await until { chat.working == nil }
    XCTAssertEqual(said(chat), ["wait", "heard wait", "warmer", "heard warmer"])
    chat.send("again")
    try await until { chat.working == nil }
    XCTAssertEqual(said(chat).last, "heard again", "The same process answers the next turn")
    store.stopAll()
  }

  func testReopenedChatResumesItsSession() async throws {
    var store = store()
    store.selected.send("hello")
    try await until { store.selected.working == nil }
    store.stopAll()
    store = self.store()
    XCTAssertEqual(store.selected.chat.session, "s1")
    XCTAssertEqual(store.selected.chat.title, "hello")
    store.selected.send("more")
    try await until { store.selected.working == nil }
    XCTAssertEqual(said(store.selected).last, "resumed heard more")
    // Rail quits after the agent has said something but before it is done.
    store.selected.send("wait")
    try await until { said(store.selected).last == "resumed heard wait" }
    store.stopAll()
    store = self.store()
    XCTAssertTrue(said(store.selected).last!.hasPrefix("Rail closed while"))
    store.selected.send("continue")
    try await until { store.selected.working == nil }
    store.stopAll()
    XCTAssertEqual(said(self.store().selected).last, "resumed heard continue")
  }

  func testLostSessionCatchesUpFromTheSavedChat() async throws {
    let saved = Chat(
      agent: .claude, session: "gone", messages: [ChatMessage(role: .user, text: "old"), ChatMessage(role: .assistant, text: "ok")])
    let chat = Conversation(
      saved,
      setup: { _ in Conversation.Setup(root: self.root, project: self.project, mode: .auto, choice: .init()) },
      save: { _ in })
    chat.send("go on")
    try await until { chat.working == nil }
    XCTAssertTrue(said(chat).last!.contains("chats/\(saved.id.uuidString).json"))
    XCTAssertTrue(said(chat).last!.hasSuffix("go on"))
    XCTAssertEqual(chat.chat.session, "s1")
    chat.close()
  }

  func testPreferencesNeedAYes() async throws {
    let chat = store().selected
    let preferences = Preferences(root: root, project: project)
    func say(_ text: String) async throws {
      chat.send(text)
      try await until { chat.working == nil }
    }
    try await say("agree")
    try await say("sneak")
    XCTAssertEqual(preferences.summary, [], "An agent can't agree for them to a line they never saw")

    try await say("propose")
    XCTAssertEqual(preferences.summary, [], "Asking saves nothing")
    try await say("agree")
    XCTAssertEqual(preferences.summary, ["This project: Start fast"], "They answered in words, for this project")
    XCTAssertFalse(said(chat).last!.contains("without a question"))
    let saved = try XCTUnwrap(chat.chat.messages.last)
    chat.undo(saved.id, 1)
    XCTAssertEqual(preferences.summary, [], "A yes that was heard wrong can be taken back")
    XCTAssertEqual(chat.chat.messages.compactMap { $0.answers?[1] }, [.no, .no])

    try await say("propose")
    try await say("something else")
    try await say("agree")
    XCTAssertEqual(preferences.summary, [], "An old question can't be answered by talking about something else")

    try await say("propose")
    let asked = try XCTUnwrap(chat.chat.messages.last)
    chat.answer(asked.id, 1, .no)
    chat.answer(asked.id, 1, .all)
    XCTAssertEqual(preferences.lines(.all), [], "The first answer stands")
    try await say("ok")
    XCTAssertTrue(said(chat).last!.contains("They said no to the preference “Start fast”."))
    try await say("propose")
    chat.answer(try XCTUnwrap(chat.chat.messages.last).id, 1, .all)
    XCTAssertEqual(preferences.lines(.all), ["Start fast"])
    chat.close()
  }

  func testAPreferenceChangedAnotherWayIsShown() async throws {
    try Data("- No music\n".utf8).write(to: root.appending(path: "preferences.md"))
    let chat = store().selected
    chat.send("hello")
    try await until { chat.working == nil }
    XCTAssertEqual(said(chat).last, "heard hello")
    chat.send("learn")
    try await until { chat.working == nil }
    XCTAssertEqual(
      said(chat).last,
      "Your preferences changed without a question here\nAll projects: Start fast\nRemoved from all projects: No music")
    chat.close()
  }

  func testStopAskAndCrash() async throws {
    var told: [String] = []
    let store = ChatStore(project: project, accounts: AgentAccounts(root: root), tell: { told.append($0) })
    let chat = store.selected
    chat.send("wait")
    try await until { chat.chat.messages.count == 2 }
    chat.stop()
    try await until { chat.working == nil }
    XCTAssertEqual(chat.chat.messages.last, chat.chat.messages.last { $0.role == .note })
    XCTAssertEqual(said(chat).last, "Stopped")

    chat.send("ask")
    try await until { !chat.approvals.isEmpty }
    XCTAssertTrue(store.isAsking)
    XCTAssertEqual(told, [chat.approvals[0].title], "Stopping is no news. A question is.")
    chat.answer(chat.approvals[0], allow: false)
    try await until { chat.working == nil }
    XCTAssertEqual(said(chat).last, "deny")
    XCTAssertFalse(store.isAsking)
    XCTAssertEqual(told.last, "deny")

    chat.send("crash")
    try await until { chat.working == nil }
    XCTAssertEqual(said(chat).last, "It broke")
    chat.send("still here")
    try await until { chat.working == nil }
    XCTAssertEqual(said(chat).last, "resumed heard still here")
    store.stopAll()
  }

  func testDraftsAndClosedChatsStayOnDisk() async throws {
    let store = store()
    let first = store.selected
    first.send("hello")
    try await until { first.working == nil }
    store.add()
    XCTAssertNotEqual(store.selectedID, first.id)
    store.drafts[store.selectedID].text = "half a thought"
    let reference = Reference(path: "inputs/a.mov", moment: "0:04", detail: "the frame at 4.00 s")
    store.point(at: reference)
    store.point(at: reference)
    XCTAssertEqual(store.drafts[store.selectedID].references, [reference])
    store.drafts.flush()
    XCTAssertEqual(ChatDrafts(file: project.appending(path: "chats/.drafts.json"))[store.selectedID].text, "half a thought")
    store.close(first.id)
    XCTAssertEqual(store.conversations.count, 1)
    XCTAssertTrue(project.appending(path: "chats/closed/\(first.id.uuidString).json").exists)
    store.stopAll()
  }

  /// One real conversation: remembers, takes a thought mid-turn, writes in the project, resumes.
  func testLive() async throws {
    guard let name = ProcessInfo.processInfo.environment["RAIL_LIVE"],
      let kind = AgentKind(rawValue: name)
    else { throw XCTSkip("Set RAIL_LIVE=claude or RAIL_LIVE=codex") }
    setenv("PATH", path, 1)
    let accounts = AgentAccounts(root: root)
    accounts.settings.agent = kind
    var store = ChatStore(project: project, accounts: accounts)
    var chat = store.selected
    chat.send("The secret word is plum. Run `sleep 6`, then write the word to word.txt. Keep replies to one line.")
    try await until(90) { !chat.steps.isEmpty }
    chat.send("Also write the word pear on a second line of that file.")
    try await until(180) { chat.working == nil }
    print(said(chat))
    let file = try String(contentsOf: project.appending(path: "word.txt"), encoding: .utf8)
    XCTAssertTrue(file.contains("plum") && file.contains("pear"), file)
    store.stopAll()
    store = ChatStore(project: project, accounts: accounts)
    chat = store.selected
    chat.send("What was the secret word? Answer with only the word, without using any tools.")
    try await until(90) { chat.working == nil }
    print(said(chat))
    XCTAssertTrue(said(chat).last!.lowercased().contains("plum"))
    store.stopAll()
  }
}
