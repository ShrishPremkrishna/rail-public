import XCTest

@testable import Rail

@MainActor
final class FolderObserverTests: XCTestCase {
  private func eventually(_ check: () -> Bool, line: UInt = #line) async throws {
    for _ in 0..<100 {
      if check() { return }
      try await Task.sleep(for: .milliseconds(70))
    }
    XCTFail("Timed out waiting for a folder change", line: line)
  }

  func testExternalCutsAndWorkingSelection() async throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.resolvingSymlinksInPath().appending(path: UUID().uuidString)
    defer { try? fm.removeItem(at: root) }
    try fm.createDirectory(at: root.appending(path: "tools"), withIntermediateDirectories: true)
    for file in ["project", "studio"] {
      try Data().write(to: root.appending(path: "tools/\(file).py"))
    }
    let space = Workspace(root: root)
    let app = Studio(space: space, seed: nil)
    XCTAssertNil(app.failure)
    let test = root.appending(path: "sample.mp4")
    try await space.run([
      "ffmpeg", "-nostdin", "-v", "error", "-f", "lavfi", "-i",
      "color=blue:s=160x90:r=10:d=5", "-c:v", "libx264", test.path,
    ])
    let movie = try Data(contentsOf: test)
    let project = space.projects.appending(path: "demo")
    let input = project.appending(path: "inputs/one.mp4")
    let versions = project.appending(path: "versions")
    let first = versions.appending(path: "A.mp4")
    let second = versions.appending(path: "B.mp4")
    app.observe()
    for path in [input.deletingLastPathComponent(), versions] {
      try fm.createDirectory(at: path, withIntermediateDirectories: true)
    }
    try movie.write(to: input)
    try await eventually { app.projects.first?.footage.count == 1 }
    app.open("demo")
    XCTAssertEqual(app.selected?.url.standardizedFileURL.path, input.standardizedFileURL.path)
    try movie.prefix(80).write(to: first)
    try await Task.sleep(for: .milliseconds(950))
    XCTAssertEqual(app.project?.cuts.count, 0)
    // The first cut opens by itself. The next one waits to be watched.
    try movie.write(to: first, options: .atomic)
    try await eventually { app.selected?.url.lastPathComponent == "A.mp4" }
    try movie.write(to: second)
    try await eventually { app.project?.cuts.count == 2 }
    XCTAssertEqual(app.selected?.url.lastPathComponent, "A.mp4")
    XCTAssertEqual(app.unseen.map { ($0 as NSString).lastPathComponent }, ["B.mp4"])
    app.choose(app.selected)
    XCTAssertEqual(app.project?.chosen?.title, "A")
    XCTAssertNil(app.failure)
    let compare = app.second
    let main = app.viewer
    defer {
      compare.teardown()
      main.teardown()
    }
    await main.load(url: first)
    await compare.load(url: second)
    XCTAssertTrue(main.isReady && compare.isReady)
    compare.link(to: main)
    main.seek(to: 0.5)
    main.togglePlay()
    try await eventually { main.currentSeconds > 0.6 && compare.currentSeconds > 0.6 }
    let generation = main.generation
    try movie.write(to: versions.appending(path: "third.mp4"))
    try await eventually { app.project?.cuts.count == 3 }
    XCTAssertEqual(main.generation, generation)
    XCTAssertTrue(main.isPlaying && compare.isPlaying)
    XCTAssertTrue(main.linked && compare.linked)
    compare.switchAudio()
    XCTAssertTrue(main.isMuted && !compare.isMuted)
    main.pause()
    compare.unlink()
    let time = main.currentSeconds
    compare.seek(to: 0.1)
    XCTAssertEqual(main.currentSeconds, time, accuracy: 0.12)
    try fm.removeItem(at: versions.appending(path: "third.mp4"))
    try fm.moveItem(at: second, to: versions.appending(path: "C.mp4"))
    try await eventually {
      app.project?.cuts.contains { $0.url.lastPathComponent == "C.mp4" } == true
    }
    XCTAssertEqual(app.selected?.url.standardizedFileURL.path, first.standardizedFileURL.path)
    try movie.prefix(80).write(to: versions.appending(path: "partial.mp4"))
    let reopened = Studio(space: space, seed: nil)
    reopened.observe()
    try await eventually { reopened.projects.first?.cuts.count == 2 }
    reopened.open("demo")
    XCTAssertEqual(reopened.selected?.url.standardizedFileURL.path, first.standardizedFileURL.path)
    try fm.removeItem(at: first)
    try await eventually { app.project?.cuts.count == 1 }
    XCTAssertEqual(app.selected?.url.lastPathComponent, "C.mp4")
    try fm.removeItem(at: project)
    try await eventually { app.projects.isEmpty }
    XCTAssertNil(app.selected)
  }
}
