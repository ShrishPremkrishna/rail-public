import XCTest

@testable import Rail

final class WorkspaceTests: XCTestCase {
  private func scratch() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: url) }
    return url
  }

  func testFirstRunAndReopen() throws {
    let source = try scratch()
    let tool = source.appending(path: "tools/project.py")
    try FileManager.default.createDirectory(
      at: tool.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data().write(to: tool)
    for path in ["tools/studio.py", "tools/doctor.py", "studio.md"] {
      try Data().write(to: source.appending(path: path))
    }
    let space = Workspace(
      root: source.deletingLastPathComponent().appending(path: UUID().uuidString))
    defer { try? FileManager.default.removeItem(at: space.root) }
    try space.prepare(seed: source)
    XCTAssertTrue(space.settings.exists)
    let owner = space.root.appending(path: "tools/project.py")
    try Data("changed".utf8).write(to: owner)
    try Data("custom".utf8).write(to: space.root.appending(path: "studio.md"))
    try Data("upgrade".utf8).write(to: source.appending(path: "tools/studio.py"))
    try space.prepare(seed: source)
    XCTAssertEqual(try Data(contentsOf: owner), Data("changed".utf8))
    XCTAssertEqual(
      try Data(contentsOf: space.root.appending(path: "studio.md")), Data("custom".utf8))
    XCTAssertEqual(
      try Data(contentsOf: space.root.appending(path: "tools/studio.py")), Data("upgrade".utf8))
  }

  func testCatalogAndEscapingLinks() throws {
    let root = try scratch()
    let fm = FileManager.default
    let space = Workspace(root: root)
    let folder = space.projects.appending(path: "summer")
    for name in ["clips", "renders", "versions", "work/previews"] {
      try fm.createDirectory(at: folder.appending(path: name), withIntermediateDirectories: true)
    }
    for name in [
      "project.json", "renders/v1.mp4", "clips/old clip.mov", "versions/v2.json",
      "work/previews/v1.mp4",
    ] {
      try Data().write(to: folder.appending(path: name))
    }
    try fm.createSymbolicLink(
      at: folder.appending(path: "clips/not-mine.mov"), withDestinationURL: root)
    let p = try XCTUnwrap(space.catalog().first)
    XCTAssertEqual(p.movies.count, 2)
    XCTAssertEqual(p.first?.version, "v1")
    XCTAssertEqual(p.nextVersion, "v3")
    XCTAssertTrue(p.folder.containsFile(p.recipe("v3")))
    XCTAssertFalse(p.folder.containsFile(p.folder.appending(path: "clips/not-mine.mov/elsewhere")))
    XCTAssertFalse(p.folder.containsFile(p.folder.appending(path: "../other/file")))
    XCTAssertEqual(space.relative(p.clips[0]), "projects/summer/clips/old clip.mov")
    XCTAssertEqual(MentionKind(path: "projects/summer/work/previews/v1.mp4"), .version)
    XCTAssertEqual(MentionKind(path: "projects/summer/renders/v1.mov"), .version)
  }

  func testExportKeepsWindowIdentityAndDisplayName() throws {
    let folder = try scratch()
    let fm = FileManager.default
    for name in ["work/previews", "renders"] {
      try fm.createDirectory(at: folder.appending(path: name), withIntermediateDirectories: true)
    }
    try Data("{}".utf8).write(to: folder.appending(path: "project.json"))
    try Data().write(to: folder.appending(path: "work/previews/v1.mp4"))
    let first = try XCTUnwrap(Project(folder))
    try first.rename("QA Reel One")
    let export = folder.appending(path: "renders/promo-v1-tiktok.mp4")
    try Data().write(to: export)
    try first.recordExport(export, version: "v1", preset: "tiktok")
    let updated = try XCTUnwrap(Project(folder))
    XCTAssertEqual(updated.title, "QA Reel One")
    XCTAssertEqual(updated.first?.id, first.first?.id)
    XCTAssertEqual(updated.movies.count, 1)
  }

  func testEditAndDisplayedTime() throws {
    let ticks = String(repeating: "\u{60}", count: 3)
    let answer = """
      Tightened the opening.
      \(ticks)rail-edit
      {"version":"v3","recipe":{"schema":1,"trim":[2,5],"layers":[{"id":"title","type":"text","start":1,"end":3,"x":0.5,"y":0.5,"text":"City"}]}}
      \(ticks)
      """
    let proposed = try XCTUnwrap(ProposedEdit.parse(answer, allowed: ["v3"]))
    guard case .recipe(let data) = proposed.source else { return XCTFail("Expected recipe") }
    let recipe = try JSONDecoder().decode(Recipe.self, from: data)
    XCTAssertEqual(proposed.message, "Tightened the opening.")
    XCTAssertEqual(recipe.displayedLayers.first?.start, 0)
    XCTAssertEqual(recipe.displayedLayers.first?.end, 1)
    XCTAssertThrowsError(try ProposedEdit.parse(answer, allowed: ["v2"]))
    XCTAssertThrowsError(try ProposedEdit.parse(answer + answer, allowed: ["v3"]))
    XCTAssertNil(try ProposedEdit.parse("Can you pick a song?", allowed: ["v1"]))
  }

  func testComposeOnlyUsesVersionsPresentAtStartOfTurn() throws {
    let folder = try scratch()
    try Data("{}".utf8).write(to: folder.appending(path: "project.json"))
    try FileManager.default.createDirectory(
      at: folder.appending(path: "versions"), withIntermediateDirectories: true)
    let file = folder.appending(path: "versions/v1.json")
    try Data(
      #"{"schema":1,"layers":[{"id":"a","type":"video","start":0,"end":8,"x":0.5,"y":0.5}],"trim":[1,6],"note":"Opener"}"#
        .utf8
    ).write(to: file)
    let project = try XCTUnwrap(Project(folder))
    let versions = VersionContext(project: project, selected: "v1", request: "")
    XCTAssertEqual(versions.lines, ["v1 5.000s 1 layers · Opener"])
    try versions.check("v1", in: project)
    XCTAssertThrowsError(try versions.check("../other", in: project))
    let ticks = String(repeating: "\u{60}", count: 3)
    let reply =
      "\(ticks)rail-edit\n" + #"{"version":"v2","segments":[{"version":"v1","start":1,"end":4}]}"#
      + "\n\(ticks)"
    let proposal = try XCTUnwrap(ProposedEdit.parse(reply, allowed: ["v2"]))
    guard case .segments(_, let sources) = proposal.source else {
      return XCTFail("Expected segments")
    }
    XCTAssertEqual(sources, ["v1"])
    try Data("{}".utf8).write(to: file)
    XCTAssertThrowsError(try versions.check("v1", in: project))
  }

  func testCommandWithSpacesAndFailure() async throws {
    let space = Workspace(root: try scratch())
    try await space.command(["touch", "a file;no shell"])
    XCTAssertTrue(space.root.appending(path: "a file;no shell").exists)
    do {
      try await space.command(["false"])
      XCTFail("Should surface a failed tool")
    } catch { XCTAssertTrue(error.localizedDescription.contains("1")) }
  }
}
