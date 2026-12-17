import Foundation
import XCTest

@testable import Rail

final class WorkspaceUpgradeTests: XCTestCase {
  private let fm = FileManager.default

  private func fixture() throws -> Workspace {
    let parent = fm.temporaryDirectory.resolvingSymlinksInPath().appending(path: UUID().uuidString)
    try fm.createDirectory(at: parent, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: parent) }
    return Workspace(root: parent.appending(path: "My Rail folder"))
  }

  private func write(_ text: String, _ path: URL) throws {
    try fm.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: path)
  }

  private func seed(_ space: Workspace, _ version: String) throws -> URL {
    let resources = space.root.deletingLastPathComponent()
      .appending(path: "Rail \(version).app/Contents/Resources")
    let result = resources.appending(path: "rail-headless")
    for path in [
      "tools/project.py", "tools/studio.py", "tools/render_store.py", "tools/doctor.py",
      "AGENTS.md", "studio.md", "projects/README.md", "rail",
    ] {
      try write(version, result.appending(path: path))
    }
    for path in ["runtime/bin/python3", "runtime/small/model.bin"] {
      try write(version, resources.appending(path: path))
    }
    return result
  }

  private func read(_ file: URL) throws -> String {
    try String(contentsOf: file, encoding: .utf8)
  }

  func testRelocationRefreshesIntactAndDanglingLinksAndUnmodifiedGuides() throws {
    let space = try fixture()
    let first = try seed(space, "first")
    let newer = try seed(space, "newer")
    let latest = try seed(space, "latest")
    XCTAssertEqual(try space.prepare(seed: first), [])
    let footage = space.root.appending(path: "projects/demo/clips/raw.mp4")
    try write("my clip", footage)
    let runtime = space.root.appending(path: ".runtime/bin/python3")
    let model = space.root.appending(path: "models/small/model.bin")
    XCTAssertEqual(try read(runtime), "first")
    XCTAssertEqual(try space.prepare(seed: newer), [])
    XCTAssertEqual(try read(runtime), "newer")
    XCTAssertEqual(try read(model), "newer")
    XCTAssertEqual(try read(space.root.appending(path: "AGENTS.md")), "newer")
    try fm.removeItem(at: newer.deletingLastPathComponent())
    XCTAssertFalse(runtime.exists)
    XCTAssertEqual(try space.prepare(seed: latest), [])
    XCTAssertEqual(try read(runtime), "latest")
    XCTAssertEqual(try read(model), "latest")
    XCTAssertEqual(try read(footage), "my clip")
    XCTAssertEqual(try read(first.deletingLastPathComponent().appending(path: "runtime/bin/python3")), "first")
  }

  func testLegacyReceiptUpgradesBundleLinksAndRecoversMissingProjectTool() throws {
    let space = try fixture()
    try space.prepare(seed: seed(space, "old"))
    let receipt = space.settings.appending(path: "tools.json")
    var saved = try JSONDecoder().decode([String: Data].self, from: Data(contentsOf: receipt))
    saved[".runtime"] = nil
    saved["models/small"] = nil
    try JSONEncoder().encode(saved).write(to: receipt)
    try fm.removeItem(at: space.root.appending(path: "tools/project.py"))
    XCTAssertEqual(try space.prepare(seed: seed(space, "new")), [])
    for name in ["tools/project.py", ".runtime/bin/python3", "models/small/model.bin", "AGENTS.md"] {
      XCTAssertEqual(try read(space.root.appending(path: name)), "new")
    }
  }

  func testCustomGuideToolAndLinksStayUntouchedWithWarning() throws {
    let space = try fixture()
    try space.prepare(seed: seed(space, "first"))
    let newer = try seed(space, "next")
    let paths = ["AGENTS.md", "tools/studio.py"]
    for name in paths { try write("mine", space.root.appending(path: name)) }
    let model = space.root.appending(path: "models/small")
    try fm.removeItem(at: model)
    let custom = space.root.appending(path: "custom")
    try write("my model", custom.appending(path: "model.bin"))
    try fm.createSymbolicLink(at: model, withDestinationURL: custom)
    let expected = ["AGENTS.md", "models/small", "tools/studio.py"]
    XCTAssertEqual(try space.prepare(seed: newer), expected)
    XCTAssertEqual(try space.prepare(seed: newer), expected)
    let report = space.settings.appending(path: "upgrade.json")
    XCTAssertEqual(try JSONDecoder().decode([String].self, from: Data(contentsOf: report)), expected)
    for name in paths { XCTAssertEqual(try read(space.root.appending(path: name)), "mine") }
    XCTAssertEqual(try read(model.appending(path: "model.bin")), "my model")
    XCTAssertEqual(try read(space.root.appending(path: ".runtime/bin/python3")), "next")
    for name in paths { try fm.removeItem(at: space.root.appending(path: name)) }
    try fm.removeItem(at: model)
    XCTAssertEqual(try space.prepare(seed: newer), [])
    XCTAssertFalse(report.exists)
  }

  func testUnrecognizedGuideAndProjectRedirectArePreserved() throws {
    let space = try fixture()
    let old = try seed(space, "old")
    try fm.copyItem(at: old, to: space.root)
    let project = space.root.appending(path: "projects/demo")
    let custom = project.appending(path: "README.md")
    try write("creator notes", custom)
    try fm.createSymbolicLink(at: space.root.appending(path: "macos"), withDestinationURL: project)
    let newer = try seed(space, "new")
    try write("new guide", newer.appending(path: "macos/README.md"))
    let report = try space.prepare(seed: newer)
    XCTAssertTrue(report.contains("AGENTS.md"))
    XCTAssertTrue(report.contains("macos/README.md"))
    XCTAssertEqual(try read(space.root.appending(path: "AGENTS.md")), "old")
    XCTAssertEqual(try read(custom), "creator notes")
  }

  func testSourceWorktreeNeverUpgradesEvenWithAnOldReceipt() throws {
    let space = try fixture()
    try space.prepare(seed: seed(space, "original"))
    try write("gitdir: ../checkout", space.root.appending(path: ".git"))
    let oldReceipt = try Data(contentsOf: space.settings.appending(path: "tools.json"))
    XCTAssertEqual(try space.prepare(seed: seed(space, "other")), [])
    for name in ["tools/studio.py", "AGENTS.md", ".runtime/bin/python3", "models/small/model.bin"] {
      XCTAssertEqual(try read(space.root.appending(path: name)), "original")
    }
    XCTAssertEqual(try Data(contentsOf: space.settings.appending(path: "tools.json")), oldReceipt)
  }
}
