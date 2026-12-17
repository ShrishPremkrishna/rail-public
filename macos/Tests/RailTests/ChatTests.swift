import XCTest

@testable import Rail

final class ChatTests: XCTestCase {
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
    let line = String(repeating: "a", count: 201)
    for body in [#"{"for": "all"}"#, #"{"add": ""}"#, #"{"add": "a\nb"}"#, #"{"add": "\#(line)"}"#, #"{"add": "a", "for": "everyone"}"#] {
      let block = "```rail-preference\n\(body)\n```"
      XCTAssertEqual(RailCards.segments(block), [.text(block)], body)
    }
    XCTAssertEqual(
      RailCards.segments("Okay?\n```rail-preference\n{\"add\": \"Start fast\", \"for\": \"project\"}\n```\n```rail-used\n[\"No music\"]\n```"),
      [.text("Okay?"), .ask(PreferenceChange(add: "Start fast", scope: .project)), .used(["No music"])])
    XCTAssertEqual(RailCards.segments("Done\n```rail-used\n[]\n```"), [.text("Done")], "None used, nothing shown")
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

  func testCardBeingWrittenStaysHidden() {
    XCTAssertEqual(RailCards.visible("Here\n```rail-card\n[{\"pa"), "Here\n")
    XCTAssertEqual(RailCards.visible("a ```code"), "a ```code")
    let closed = "Here\n```rail-card\n[]\n```\nDone"
    XCTAssertEqual(RailCards.visible(closed), closed)
  }

  func testMentions() {
    XCTAssertEqual(Mentions.query(in: "use @bea"), "bea")
    XCTAssertNil(Mentions.query(in: "me@home"))
    XCTAssertNil(Mentions.query(in: "use @beach now"))
    XCTAssertEqual(Mentions.insert("inputs/a b.mov", into: "use @a"), "use @\"inputs/a b.mov\" ")
    XCTAssertEqual(
      Mentions.matches("bea", in: ["inputs/my-beach.mov", "beam/x.mov", "inputs/beach.mov"]),
      ["inputs/beach.mov", "inputs/my-beach.mov", "beam/x.mov"])
    XCTAssertEqual(MentionKind(path: "versions/v1.mp4"), .cut)
    XCTAssertEqual(MentionKind(path: "renders/v1.mov"), .export)
    XCTAssertEqual(MentionKind(path: "inputs/v1.mov"), .footage)
    XCTAssertEqual(MentionKind(path: "sfx/pop.ogg"), .sound)
  }

  func testPointingKeepsExactWordsAndAShortLabel() {
    let moment = Moment.point(CGPoint(x: 0.25, y: 0.5), at: 64.2)
    let reference = Reference(path: "versions/opening.mp4", moment: moment.label, detail: moment.detail)
    XCTAssertEqual(reference.label, "opening · 1:04 spot")
    XCTAssertEqual(
      reference.line,
      "versions/opening.mp4, the spot 25% across and 50% down the frame at 64.20 s")
    XCTAssertEqual(Moment.range(4...10.5).label, "0:04–0:10")
    let message = ChatMessage(role: .user, text: "Lose this", references: [reference])
    XCTAssertEqual(
      AgentBrief.message(message, screen: "On screen: versions/opening.mp4 at 64.20 s"),
      """
      Lose this

      Pointing at:
      - \(reference.line)

      (On screen: versions/opening.mp4 at 64.20 s)
      """)
  }

  func testMessageStyling() {
    let text = String(
      MessageText.styled("## Plan\n- **Cut** it\n```\na * b\n```\n[x](https://e.com)\n> Start fast").characters)
    XCTAssertEqual(text, "Plan\n•  Cut it\na * b\nx\nStart fast")
  }

  private func temporaryFolder() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: url) }
    return url.resolvingSymlinksInPath()
  }
}
