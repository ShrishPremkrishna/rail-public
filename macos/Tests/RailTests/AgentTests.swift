import XCTest

@testable import Rail

/// Agent tests use no network, no Keychain, and no real claude or codex.
final class AgentTests: XCTestCase {
  func testSettingsDefaultsAndMigration() throws {
    XCTAssertFalse(AgentSettings.standard.automaticHandoffs)
    XCTAssertFalse(AgentSettings.standard.allowPaidFallback)
    let old = #"{"providers":[{"kind":"codex","enabled":true,"model":"gpt"}]}"#
    let s = try JSONDecoder().decode(AgentSettings.self, from: Data(old.utf8))
    XCTAssertFalse(s.automaticHandoffs)
    XCTAssertEqual(s.providers.first?.kind, .codex)
    XCTAssertEqual(s.providers.first?.model, "gpt")
    XCTAssertEqual(Set(s.providers.map(\.kind)), Set(AgentProviderKind.allCases))
    XCTAssertEqual(s.providers.count, AgentProviderKind.allCases.count)
  }

  func testSettingsRoundTripHasNoSecrets() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    var s = AgentSettings.standard
    s.providers.swapAt(0, 1)
    let file = dir.appendingPathComponent(".rail/agent.json")
    try s.save(to: file)
    XCTAssertEqual(AgentSettings.load(from: file), s)
    let text = try String(contentsOf: file, encoding: .utf8)
    XCTAssertFalse(text.lowercased().contains("key\""))
  }

  func testEnvironmentDropsBillingAndNestingVariables() {
    let root = URL(fileURLWithPath: "/tmp/rail-root")
    let env = AgentCLI.environment(
      root: root,
      base: [
        "PATH": "/usr/bin", "HOME": "/Users/x", "ANTHROPIC_API_KEY": "a", "OPENAI_API_KEY": "b",
        "CLAUDECODE": "1", "CLAUDE_CODE_ENTRYPOINT": "x", "CODEX_API_KEY": "c",
        "CLAUDE_CODE_OAUTH_TOKEN": "keep", "LANG": "en_US.UTF-8",
      ])
    for k in [
      "ANTHROPIC_API_KEY", "OPENAI_API_KEY", "CLAUDECODE", "CLAUDE_CODE_ENTRYPOINT",
      "CODEX_API_KEY",
    ] {
      XCTAssertNil(env[k], k)
    }
    XCTAssertEqual(env["CLAUDE_CODE_OAUTH_TOKEN"], "keep")
    XCTAssertEqual(env["LANG"], "en_US.UTF-8")
    XCTAssertTrue(env["PATH"]!.contains("/opt/homebrew/bin"))
  }

  func testArgumentsKeepPromptOffArgvAndSupportReadOnly() {
    let root = URL(fileURLWithPath: "/tmp/rail-root")
    var claude = AgentProvider(kind: .claudeCode, enabled: true)
    claude.model = "opus"
    let a = AgentCLI.arguments(for: claude, root: root)
    XCTAssertTrue(a.contains("-p") && a.contains("stream-json") && a.contains("dontAsk"))
    XCTAssertEqual(a[a.firstIndex(of: "--model")! + 1], "opus")
    XCTAssertEqual(a[a.firstIndex(of: "--tools")! + 1], "Read,Glob,Grep")
    XCTAssertEqual(a[a.firstIndex(of: "--allowedTools")! + 1], "Read,Glob,Grep")
    XCTAssertTrue(a[a.firstIndex(of: "--disallowedTools")! + 1].contains("Bash"))
    XCTAssertTrue(a[a.firstIndex(of: "--settings")! + 1].contains("\"disableAllHooks\":true"))
    XCTAssertFalse(a.joined(separator: " ").contains("Bash("))

    let codex = AgentProvider(kind: .codex, enabled: true)
    let c = AgentCLI.arguments(for: codex, root: root)
    XCTAssertEqual(c.first, "exec")
    XCTAssertEqual(c.last, "-")
    XCTAssertEqual(c[c.firstIndex(of: "--sandbox")! + 1], "read-only")
  }

  @MainActor func testSignInUsesChosenCLIAndRechecksStatus() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let exe = root.appending(path: "Test CLI")
    let script = """
      #!/bin/sh
      case "$*" in
        "auth login --claudeai") touch signed-in ;;
        "auth status --json")
          if test -f signed-in; then echo '{"loggedIn":true,"authMethod":"claude.ai"}'
          else echo '{"loggedIn":false}'; fi ;;
        *) exit 1 ;;
      esac
      """
    try script.write(to: exe, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: exe.path)
    var settings = AgentSettings.standard
    for i in settings.providers.indices {
      settings.providers[i].enabled = settings.providers[i].kind == .claudeCode
      settings.providers[i].path = exe.path
    }
    try settings.save(to: root.appending(path: ".rail/agent.json"))
    let accounts = AgentAccounts(root: root)
    await accounts.refresh(.claudeCode)
    XCTAssertFalse(root.appending(path: "signed-in").exists)
    XCTAssertNil(accounts.next)
    await accounts.login(try XCTUnwrap(settings.providers.first(where: { $0.kind == .claudeCode })))
    XCTAssertEqual(accounts.next?.kind, .claudeCode)
    XCTAssertNil(accounts.signingIn)
    XCTAssertNil(AgentCLI.loginArguments(.localModel))
    XCTAssertEqual(AgentCLI.loginArguments(.codex), ["login"])
  }

  func testSignInParsing() {
    XCTAssertEqual(
      AgentCLI.parseClaudeAuth(#"{"loggedIn":false,"authMethod":"none"}"#),
      .signedOut("Claude Code needs its own sign-in, separate from other Claude apps."))
    if case .plan = AgentCLI.parseClaudeAuth(
      #"{"loggedIn":true,"authMethod":"claude.ai","subscriptionType":"max"}"#)
    {
    } else {
      XCTFail()
    }
    if case .paid = AgentCLI.parseClaudeAuth(
      #"{"loggedIn":true,"authMethod":"api_key","apiProvider":"firstParty"}"#)
    {
    } else {
      XCTFail()
    }
    if case .paid = AgentCLI.parseClaudeAuth(
      #"{"loggedIn":true,"authMethod":"claude.ai","apiProvider":"bedrock"}"#)
    {
    } else {
      XCTFail()
    }
    if case .plan = AgentCLI.parseCodexLogin("Logged in using ChatGPT") {} else { XCTFail() }
    if case .paid = AgentCLI.parseCodexLogin("Logged in using an API key - sk-***") {
    } else {
      XCTFail()
    }
    if case .signedOut = AgentCLI.parseCodexLogin("Not logged in") {} else { XCTFail() }
  }

  func testProgressDoesNotExposeToolPayloads() {
    XCTAssertEqual(Activity.firstLine("```rail-inspect\n{\"samples\": []}\n```"), "Preparing media")
    XCTAssertEqual(Activity.firstLine("```rail-edit\n{}\n```"), "Planning the edit")
    XCTAssertNil(Activity.firstLine("{\"version\":\"v2\"}"))
  }

  func testClaudeStream() {
    var p = AgentCLI.StreamParser(kind: .claudeCode)
    XCTAssertEqual(p.consume(#"{"type":"system","subtype":"init"}"#), "Reading your request")
    XCTAssertEqual(
      p.consume(
        #"{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Read","input":{"file_path":"/a/b/v1.json"}}]}}"#
      ), "Reading v1.json")
    XCTAssertEqual(
      p.consume(
        #"{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Bash","input":{"command":"python3 tools/studio.py render /p v1 --preview"}}]}}"#
      ), "Rendering a preview")
    XCTAssertNil(p.consume("not json"))
    _ = p.consume(
      #"{"type":"result","subtype":"success","is_error":false,"result":"Trimmed the intro."}"#)
    XCTAssertEqual(p.answer, "Trimmed the intro.")
    XCTAssertNil(p.errorText)

    var e = AgentCLI.StreamParser(kind: .claudeCode)
    _ = e.consume(
      #"{"type":"result","subtype":"success","is_error":true,"result":"Claude usage limit reached"}"#
    )
    XCTAssertEqual(e.errorText, "Claude usage limit reached")
  }

  func testCodexStream() {
    var p = AgentCLI.StreamParser(kind: .codex)
    XCTAssertEqual(
      p.consume(
        #"{"type":"item.started","item":{"type":"command_execution","command":"bash -lc 'ffprobe a.mov'"}}"#
      ), "Inspecting media")
    XCTAssertEqual(
      p.consume(
        #"{"type":"item.completed","item":{"type":"file_change","changes":[{"path":"/r/projects/x/versions/v2.json","kind":"add"}]}}"#
      ), "Editing v2.json")
    _ = p.consume(
      #"{"type":"item.completed","item":{"type":"agent_message","text":"Made v2.\nDetails…"}}"#)
    XCTAssertEqual(p.answer, "Made v2.\nDetails…")
    var f = AgentCLI.StreamParser(kind: .codex)
    _ = f.consume(#"{"type":"turn.failed","error":{"message":"You've hit your usage limit"}}"#)
    XCTAssertEqual(f.errorText, "You've hit your usage limit")
  }

  func testRedaction() {
    Redact.register("my-very-secret-value")
    let out = Redact.text(
      "x my-very-secret-value sk-ant-api03-abcdefghij Bearer abc.def.ghijkl api_key=hunter2hunter2 ok"
    )
    XCTAssertFalse(out.contains("my-very-secret-value"))
    XCTAssertFalse(out.contains("sk-ant-api03"))
    XCTAssertFalse(out.contains("abc.def.ghijkl"))
    XCTAssertFalse(out.contains("hunter2"))
    XCTAssertTrue(out.contains("api_key=[redacted]"))
    XCTAssertTrue(out.hasSuffix(" ok"))
  }

  func testAnswersMaskOnlyRegisteredKeys() {
    Redact.register("registered-key-123456")
    let prose =
      "The ring bearer accidentally dropped it. The secret: nobody knows. password: swordfish"
    XCTAssertEqual(Redact.knownKeys(prose), prose)
    XCTAssertEqual(Redact.knownKeys("use registered-key-123456 here"), "use [redacted] here")
  }

  func testRunOrderMatchesPaidFallbackRule() {
    var s = AgentSettings.standard
    for i in s.providers.indices {
      s.providers[i].enabled = [.localModel, .anthropicAPI].contains(s.providers[i].kind)
    }
    XCTAssertEqual(s.runOrder.map(\.kind), [.localModel])
    s.allowPaidFallback = true
    XCTAssertEqual(s.runOrder.map(\.kind), [.localModel, .anthropicAPI])
    s.allowPaidFallback = false
    let paid = s.providers.firstIndex { $0.kind == .anthropicAPI }!
    s.providers.insert(s.providers.remove(at: paid), at: 0)
    XCTAssertEqual(s.runOrder.map(\.kind), [.anthropicAPI, .localModel])
  }

  func testHTTPAddressRules() throws {
    var local = AgentProvider(kind: .localModel, enabled: true)
    XCTAssertNoThrow(try AgentHTTP.baseURL(for: local))
    local.baseURL = "http://example.com/v1"
    XCTAssertThrowsError(try AgentHTTP.baseURL(for: local))
    var paid = AgentProvider(kind: .openAIAPI, enabled: true)
    paid.baseURL = "http://api.example.com/v1"
    XCTAssertThrowsError(try AgentHTTP.baseURL(for: paid))
    paid.baseURL = "https://user:pw@api.example.com/v1"
    XCTAssertThrowsError(try AgentHTTP.baseURL(for: paid))
    paid.baseURL = "https://openrouter.ai/api/v1/"
    XCTAssertEqual(try AgentHTTP.baseURL(for: paid).absoluteString, "https://openrouter.ai/api/v1")
  }

  func testHTTPReplies() throws {
    let a: [String: Any] = [
      "stop_reason": "end_turn",
      "content": [["type": "thinking", "thinking": ""], ["type": "text", "text": "Hi"]],
    ]
    XCTAssertEqual(try AgentHTTP.anthropicText(a), "Hi")
    XCTAssertThrowsError(try AgentHTTP.anthropicText(["stop_reason": "refusal", "content": []]))
    let o: [String: Any] = ["choices": [["message": ["content": "Yo"], "finish_reason": "stop"]]]
    XCTAssertEqual(try AgentHTTP.openAIText(o), "Yo")
    let msg = AgentHTTP.errorMessage(
      code: 401, obj: ["error": ["message": "bad key sk-ant-api03-zzzzzzzzzz"]], data: Data())
    XCTAssertTrue(msg.hasPrefix("The API key was refused"))
    XCTAssertFalse(msg.contains("zzzzzzzzzz"))
  }

  func testChildRunsAndReportsQuickly() async throws {
    let start = Date()
    let lines = Lines()
    let o = try await AgentChild.run(
      executable: "/bin/sh", args: ["-c", "cat; echo done; echo oops >&2; exit 3"],
      env: AgentCLI.environment(root: nil),
      cwd: FileManager.default.temporaryDirectory,
      input: Data("in\n".utf8)
    ) { lines.add($0) }
    XCTAssertEqual(lines.all, ["in", "done"])
    XCTAssertEqual(o.status, 3)
    XCTAssertTrue(o.stderrTail.contains("oops"))
    XCTAssertFalse(o.cancelled)
    XCTAssertLessThan(Date().timeIntervalSince(start), 1.0)
  }

  func testChildCancellationEndsGroup() async throws {
    let marker = FileManager.default.temporaryDirectory.appendingPathComponent(
      "rail-\(UUID().uuidString).pid")
    defer { try? FileManager.default.removeItem(at: marker) }
    let task = Task {
      try await AgentChild.run(
        executable: "/bin/sh", args: ["-c", "sleep 300 & echo $! > '\(marker.path)'; wait"],
        env: AgentCLI.environment(root: nil),
        cwd: FileManager.default.temporaryDirectory
      ) { _ in }
    }
    try await Task.sleep(nanoseconds: 500_000_000)
    task.cancel()
    let o = try await task.value
    XCTAssertTrue(o.cancelled)
    let pid = Int32(
      (try String(contentsOf: marker, encoding: .utf8)).trimmingCharacters(
        in: .whitespacesAndNewlines))!
    XCTAssertNotEqual(kill(pid, 0), 0, "grandchild should be gone")
  }

  func testDetachedGrandchildHoldingStdoutDoesNotHang() async throws {
    let marker = FileManager.default.temporaryDirectory.appendingPathComponent(
      "rail-\(UUID().uuidString).pid")
    defer {
      if let text = try? String(contentsOf: marker, encoding: .utf8),
        let pid = Int32(text.trimmingCharacters(in: .whitespacesAndNewlines))
      {
        kill(pid, SIGKILL)
      }
      try? FileManager.default.removeItem(at: marker)
    }
    // A grandchild in its own session escapes the group kill and keeps stdout open.
    let script =
      "perl -MPOSIX -e 'POSIX::setsid(); open(F, q{>}, $ARGV[0]); print F $$; close F; sleep 300' '\(marker.path)' & while [ ! -s '\(marker.path)' ]; do sleep 0.05; done; echo started"
    let start = Date()
    let lines = Lines()
    let o = try await AgentChild.run(
      executable: "/bin/sh", args: ["-c", script],
      env: AgentCLI.environment(root: nil),
      cwd: FileManager.default.temporaryDirectory
    ) { lines.add($0) }
    XCTAssertEqual(o.status, 0)
    XCTAssertEqual(lines.all, ["started"])
    XCTAssertLessThan(Date().timeIntervalSince(start), 15)
    let pid = Int32(
      try String(contentsOf: marker, encoding: .utf8).trimmingCharacters(
        in: .whitespacesAndNewlines))!
    XCTAssertEqual(
      kill(pid, 0), 0, "the detached grandchild should still be alive, holding the pipe")
  }

  func testActivityLines() {
    XCTAssertEqual(
      Activity.command("python3 tools/studio.py edit /p v1 --trim 1 2"), "Trimming the edit")
    XCTAssertEqual(Activity.command("ls -la"), "Running a command")
    XCTAssertEqual(
      Activity.claudeTool("Read", ["file_path": "/x/frame.png"]), "Looking at frame.png")
    XCTAssertEqual(Activity.firstLine("```\ncode\n```\n## **Plan**: cut"), "code")
  }
}

private final class Lines: @unchecked Sendable {
  private let lock = NSLock()
  private var items: [String] = []
  func add(_ s: String) {
    lock.lock()
    items.append(s)
    lock.unlock()
  }
  var all: [String] {
    lock.lock()
    defer { lock.unlock() }
    return items
  }
}
