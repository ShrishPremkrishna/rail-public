import XCTest

@testable import Rail

final class ChatTests: XCTestCase {
  // MARK: Cards

  func testCardsParseIntoOneCarouselBetweenText() {
    let reply = """
      Here is the new cut.

      ```rail-card
      {"path": "projects/demo/renders/v2.mp4", "title": "V2", "note": "Tighter open"}
      ```
      ```rail-card
      [{"path": "sfx/pop-soft.ogg"}, {"path": "projects/demo/broll/a.jpg"}]
      ```
      Want captions next?
      """
    let segments = RailCards.segments(reply)
    XCTAssertEqual(segments.count, 3)
    XCTAssertEqual(segments.first, .text("Here is the new cut."))
    guard case .cards(let cards) = segments[1] else { return XCTFail("expected cards") }
    XCTAssertEqual(
      cards.map(\.path),
      ["projects/demo/renders/v2.mp4", "sfx/pop-soft.ogg", "projects/demo/broll/a.jpg"])
    XCTAssertEqual(cards.map(\.kind), [.video, .audio, .image])
    XCTAssertEqual(cards[0].name, "V2")
    XCTAssertEqual(cards[1].name, "pop-soft.ogg")
    XCTAssertEqual(segments.last, .text("Want captions next?"))
  }

  func testMalformedOrUnsafeCardsStayPlainText() {
    for body in [
      "{not json}",
      #"{"title": "no path"}"#,
      #"{"path": "../secret.mp4"}"#,
      #"{"path": "/Users/x/a.mp4"}"#,
      #"{"path": "https://example.com/a.mp4"}"#,
      #"{"path": "~/a.mp4"}"#,
      #"{"path": "projects/demo/./a.mp4"}"#,
      #"{"path": "projects/demo/notes.txt"}"#,
      "[]",
    ] {
      let block = "```rail-card\n\(body)\n```"
      XCTAssertEqual(RailCards.segments("Hi\n" + block), [.text("Hi\n" + block)], body)
    }
    // An unclosed fence is text too.
    XCTAssertEqual(
      RailCards.segments("```rail-card\n{\"path\": \"a.png\"}"),
      [.text("```rail-card\n{\"path\": \"a.png\"}")])
  }

  func testResolveStaysInsideRoot() throws {
    let root = try temporaryFolder()
    try FileManager.default.createDirectory(
      at: root.appendingPathComponent("sfx"), withIntermediateDirectories: true)
    try Data([1]).write(to: root.appendingPathComponent("sfx/pop.wav"))
    let outside = try temporaryFolder().appendingPathComponent("outside.wav")
    try Data([1]).write(to: outside)
    try FileManager.default.createSymbolicLink(
      at: root.appendingPathComponent("sfx/link.wav"), withDestinationURL: outside)

    XCTAssertNotNil(RailCards.resolve("sfx/pop.wav", root: root))
    XCTAssertNil(RailCards.resolve("sfx/missing.wav", root: root))
    XCTAssertNil(RailCards.resolve("sfx/link.wav", root: root))
    XCTAssertNil(RailCards.resolve("sfx", root: root))
  }

  // MARK: Mentions

  func testMentionQueryInsertAndKinds() {
    XCTAssertEqual(Mentions.query(in: "use @cli"), "cli")
    XCTAssertEqual(Mentions.query(in: "@"), "")
    XCTAssertNil(Mentions.query(in: "mail me@site"))
    XCTAssertNil(Mentions.query(in: "use @clip now"))
    XCTAssertEqual(Mentions.insert("sfx/pop.ogg", into: "add @po"), "add @sfx/pop.ogg ")
    XCTAssertEqual(
      Mentions.insert("projects/a/clips/IMG 1.MOV", into: "@IMG"),
      "@\"projects/a/clips/IMG 1.MOV\" ")

    XCTAssertEqual(MentionKind(path: "projects/a"), .project)
    XCTAssertEqual(MentionKind(path: "projects/a/versions/v1.json"), .version)
    XCTAssertEqual(MentionKind(path: "projects/a/clips/x.mov"), .clip)
    XCTAssertEqual(MentionKind(path: "music/tracks/x.mp3"), .music)
    XCTAssertEqual(MentionKind(path: "sfx/x.ogg"), .sfx)
    XCTAssertEqual(MentionKind(path: "library/visuals/x.png"), .asset)
  }

  func testMentionMatchesRankLocalAndNameFirst() {
    let all = [
      "projects/other/clips/pop.mov",
      "sfx/pop-soft.ogg",
      "projects/demo/clips/pop.mov",
      "music/tracks/lollipop.mp3",
      "projects/demo/versions/v1.json",
    ]
    let found = Mentions.matches("pop", in: all, project: "demo")
    XCTAssertEqual(found.first, "projects/demo/clips/pop.mov")
    XCTAssertEqual(
      Set(found.prefix(3)),
      ["projects/demo/clips/pop.mov", "sfx/pop-soft.ogg", "projects/other/clips/pop.mov"])
    XCTAssertEqual(found.last, "music/tracks/lollipop.mp3")
    XCTAssertFalse(found.contains("projects/demo/versions/v1.json"))
    XCTAssertEqual(
      Mentions.matches("", in: Array(repeating: "sfx/a.ogg", count: 30), project: "demo").count,
      Mentions.limit)
  }

  // MARK: Context

  func testPromptIsBoundedAndStartsAfterHandoff() {
    var messages = [
      ChatMessage(role: .user, text: "very old request"),
      ChatMessage(role: .handoff, text: "Goal: 30s reel; v2 is current; next captions"),
    ]
    for i in 0..<40 {
      messages.append(
        ChatMessage(
          role: i.isMultiple(of: 2) ? .user : .assistant,
          text: "turn \(i) " + String(repeating: "x", count: 2_000)))
    }
    messages.append(ChatMessage(role: .note, text: "Stopped"))

    XCTAssertTrue(ChatContext.isFull(messages))
    let prompt = ChatContext.prompt(
      project: "demo", messages: messages, request: "add captions",
      references: ["projects/demo/versions/v2.json @ 3.2s"])
    XCTAssertLessThan(prompt.count, ChatContext.historyBudget + 1_000)
    XCTAssertFalse(prompt.contains("very old request"))
    XCTAssertFalse(prompt.contains("Stopped"))
    XCTAssertTrue(prompt.contains("Handoff from earlier context: Goal: 30s reel"))
    XCTAssertTrue(prompt.contains("earlier messages left out"))
    XCTAssertTrue(prompt.contains("turn 39"))
    XCTAssertTrue(prompt.hasSuffix("Attached references:\n- projects/demo/versions/v2.json @ 3.2s"))

    XCTAssertFalse(ChatContext.isFull(Array(messages.prefix(4))))
  }

  func testHandoffLineIsOneBoundedLine() {
    XCTAssertEqual(
      ChatContext.handoffLine("\n  Goal: reel. Next: captions.\nmore"),
      "Goal: reel. Next: captions.")
    XCTAssertEqual(
      ChatContext.handoffLine(String(repeating: "a", count: 500)).count, ChatContext.handoffCap)
    XCTAssertEqual(ChatContext.handoffLine("```\n"), "")
  }

  // MARK: Store

  @MainActor
  func testStorePersistsTabsBranchesAndClosesWithoutDeleting() throws {
    let root = try temporaryFolder()
    let project = root.appendingPathComponent("projects/demo")
    let store = ChatStore(project: project)
    let first = store.selectedID
    let question = ChatMessage(role: .user, text: "Make the intro punchier please")
    store.append(question, to: first)
    store.append(ChatMessage(role: .assistant, text: "Done in v2"), to: first)
    XCTAssertEqual(store.selected.title, "Make the intro punchier ple…")

    store.branch(first, through: question.id)
    let branch = store.selectedID
    XCTAssertNotEqual(branch, first)
    XCTAssertEqual(store.selected.messages.map(\.text), ["Make the intro punchier please"])
    store.newTab()
    XCTAssertEqual(store.tabs.count, 3)

    let reloaded = ChatStore(project: project)
    XCTAssertEqual(reloaded.tabs.map(\.id), store.tabs.map(\.id))
    XCTAssertEqual(reloaded.selectedID, store.selectedID)
    XCTAssertEqual(reloaded.tab(first)?.messages.count, 2)

    reloaded.close(first)
    let folder = root.appendingPathComponent(".rail/chats/demo")
    XCTAssertTrue(
      FileManager.default.fileExists(
        atPath: folder.appendingPathComponent("closed/\(first.uuidString).json").path))
    XCTAssertEqual(ChatStore(project: project).tabs.count, 2)
  }

  // MARK: References, drafts, activity, onboarding

  func testReferenceChipsAreCompact() {
    let base = "projects/demo/work/previews/v2.mp4"
    XCTAssertEqual(
      ReferenceLabel.compact(
        base + " Range 0:04.00 to 0:10.50 (t=4.000s to 10.500s, 6.500s long)."), "v2 · 0:04–0:10")
    XCTAssertEqual(
      ReferenceLabel.compact(
        base
          + " Frame at 0:03.25 (t=3.250s), point (0.500, 0.400) in normalized frame coordinates, origin top-left."
      ), "v2 · frame 0:03")
    XCTAssertEqual(
      ReferenceLabel.compact(base + " Area at 1:02:03.50 (t=3723.500s): x 0.1 to 0.4"),
      "v2 · area 1:02:03")
    XCTAssertEqual(
      ReferenceLabel.compact(base + " Layer cap1 (captions), 1.000s to 2.000s"), "v2 · layer cap1")
    XCTAssertEqual(ReferenceLabel.compact("projects/demo/clips/IMG_9062 3.MOV"), "IMG_9062 3")
    XCTAssertEqual(ReferenceLabel.compact("sfx/pop-soft.ogg"), "pop-soft")
    XCTAssertEqual(ReferenceLabel.kind(base + " Frame at 0:03.25"), .version)
    XCTAssertEqual(ReferenceLabel.kind("sfx/pop-soft.ogg"), .sfx)
    XCTAssertEqual(ReferenceLabel.compact("make it warmer"), "make it warmer")
  }

  @MainActor
  func testDraftsPersistPerTabAndAttachOnce() throws {
    let root = try temporaryFolder()
    let project = root.appendingPathComponent("projects/demo")
    let store = ChatStore(project: project)
    let first = store.selectedID
    store.drafts[first].text = "tighten the open"
    store.drafts.attach(["sfx/pop.ogg", "sfx/pop.ogg", "music/a.mp3"], to: first)
    store.newTab()
    let second = store.selectedID
    store.drafts.attach(["projects/demo/clips/a.mov"], to: second)
    XCTAssertEqual(store.drafts[first].references, ["sfx/pop.ogg", "music/a.mp3"])
    XCTAssertTrue(store.drafts[second].text.isEmpty)
    store.drafts.flush()

    let reloaded = ChatStore(project: project)
    XCTAssertEqual(
      reloaded.drafts[first],
      ChatDraft(text: "tighten the open", references: ["sfx/pop.ogg", "music/a.mp3"]))
    XCTAssertEqual(reloaded.drafts[second].references, ["projects/demo/clips/a.mov"])
    XCTAssertEqual(reloaded.tabs.count, 2)  // drafts.json is not mistaken for a tab

    reloaded.close(second)
    XCTAssertTrue(ChatStore(project: project).drafts[second].isEmpty)
  }

  func testActivityKeepsRecentDistinctSteps() {
    var activity = ChatPane.Activity(tabID: UUID(), status: "Starting")
    activity.report("Starting")
    for i in 0..<20 { activity.report("Step \(i)") }
    XCTAssertEqual(activity.stepCount, 21)
    XCTAssertEqual(activity.steps.count, ChatPane.Activity.keptSteps)
    XCTAssertEqual(activity.status, "Step 19")
    activity.stopping = true
    XCTAssertEqual(activity.status, "Stopping")
  }

  func testFirstCutSuggestionNeedsClips() {
    XCTAssertNil(ChatSuggestions.firstCut(project: "demo", mentions: ["projects/demo", "sfx/a.ogg"]))
    XCTAssertNil(ChatSuggestions.firstCut(project: "demo", mentions: ["projects/other/clips/a.mov"]))
    let suggestion = ChatSuggestions.firstCut(
      project: "demo", mentions: ["projects/demo/clips/a.mov", "projects/demo/clips/b.mov"])
    XCTAssertEqual(suggestion?.hasPrefix("Make a first cut from my 2 clips"), true)
  }

  private func temporaryFolder() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(
      "rail-chat-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: url) }
    return url.resolvingSymlinksInPath()
  }
}
