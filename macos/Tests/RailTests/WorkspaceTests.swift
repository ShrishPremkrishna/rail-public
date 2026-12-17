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
    for path in ["tools/render_store.py", "tools/studio.py", "tools/doctor.py", "studio.md"] {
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

  private func project(_ files: [String]) throws -> URL {
    let folder = try scratch()
    for file in files {
      let url = folder.appending(path: file)
      try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try Data(file.utf8).write(to: url)
    }
    return folder
  }

  func testProjectIsWhateverIsInItsFolders() throws {
    let folder = try project([
      "inputs/a 10.mov", "inputs/a 2.mov", "clips/old.mov", "inputs/photo.heic", "inputs/song.mp3",
      "versions/one.mp4", "versions/one.json", "versions/.two.part.mp4", "renders/one-tiktok.mp4",
      "work/previews/scratch.mp4",
    ])
    try FileManager.default.createSymbolicLink(
      at: folder.appending(path: "clips/elsewhere.mov"), withDestinationURL: try scratch())
    let found = try XCTUnwrap(Project(folder))
    XCTAssertEqual(found.footage.map(\.title), ["a 2", "a 10", "old"])
    XCTAssertEqual(found.cuts.map(\.title), ["one"])
    XCTAssertEqual(found.exports.map(\.title), ["one-tiktok"])
    XCTAssertEqual(found.photos.count, 1)
    XCTAssertEqual(found.sounds.count, 1)
    XCTAssertEqual(found.first?.title, "one")
    XCTAssertEqual(found.path(found.cuts[0].url), "versions/one.mp4")
  }

  func testPickIsAFileAnyAgentCanRead() throws {
    let folder = try project(["versions/one.mp4", "versions/two.mp4"])
    let found = try XCTUnwrap(Project(folder))
    XCTAssertNil(found.chosen)
    try found.choose(found.cuts.first { $0.title == "two" })
    XCTAssertEqual(
      try String(contentsOf: folder.appending(path: "current.txt"), encoding: .utf8),
      "versions/two.mp4\n")
    XCTAssertEqual(Project(folder)?.chosen?.title, "two")
    XCTAssertEqual(Project(folder)?.first?.title, "two")
    try found.choose(nil)
    XCTAssertNil(Project(folder)?.chosen)
  }

  func testCreateRenameAndAddFootage() throws {
    let projects = try scratch()
    let first = try Project.create(Project.untitled, in: projects)
    let second = try Project.create(Project.untitled, in: projects)
    XCTAssertEqual(first.lastPathComponent, "new-project")
    XCTAssertEqual(second.lastPathComponent, "new-project-2")
    try Data(#"{"name":"new-project","renders":[1]}"#.utf8).write(to: first.appending(path: "project.json"))
    try Project.rename(first, to: "Été à Paris")
    XCTAssertEqual(Project(first)?.title, "Été à Paris")
    XCTAssertTrue(
      try String(contentsOf: first.appending(path: "project.json"), encoding: .utf8).contains("renders"))

    let a = try project(["clip.mov"]).appending(path: "clip.mov")
    let b = try scratch().appending(path: "clip.mov")
    try Data("other".utf8).write(to: b)
    try Project.add([a, a, b], to: first)
    try Project.add([a], to: first)
    XCTAssertEqual(Project(first)?.footage.map(\.title), ["clip", "clip 2"])
    XCTAssertEqual(try Data(contentsOf: first.appending(path: "inputs/clip.mov")), Data("clip.mov".utf8))
  }

  func testAFolderOpenedThroughALinkUsesItsRealPath() throws {
    let real = Workspace(root: try scratch()).root
    let link = real.deletingLastPathComponent().appending(path: "link-" + UUID().uuidString)
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
    defer { try? FileManager.default.removeItem(at: link) }
    XCTAssertEqual(Workspace(root: link).root.path, real.path)
    XCTAssertEqual(Workspace(root: link.appending(path: "new")).root.path, real.path + "/new")
  }

  func testTheFolderIsWhereThePersonSaid() throws {
    let home = try scratch()
    XCTAssertNil(Workspace.chosen(in: home), "Nothing is made before they choose")
    XCTAssertEqual(Workspace.suggested(in: home).path, home.path + "/Documents/Rail")
    let old = home.appending(path: "rail-headless")
    try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
    XCTAssertEqual(Workspace.chosen(in: home)?.root.lastPathComponent, "rail-headless", "Older folders keep working")
    let place = home.appending(path: "My videos")
    let folder = Workspace.inside(place)
    XCTAssertEqual(folder.lastPathComponent, "Rail")
    try FileManager.default.createDirectory(
      at: folder.appending(path: "tools"), withIntermediateDirectories: true)
    try Data().write(to: folder.appending(path: "tools/project.py"))
    XCTAssertEqual(Workspace.inside(folder), folder, "Picking the Rail folder itself uses it")
    let space = Workspace(root: folder)
    try space.remember(in: home)
    XCTAssertEqual(Workspace.chosen(in: home)?.root, space.root)
    try FileManager.default.removeItem(at: folder)
    XCTAssertNil(Workspace.chosen(in: home), "A missing folder is asked about, never replaced")
    XCTAssertEqual(Workspace.recorded(in: home)?.path, space.root.path)
  }

  @MainActor func testPreferencesAreOnePlainLineEach() throws {
    let root = try scratch()
    let preferences = Preferences(root: root, project: root.appending(path: "p"))
    try FileManager.default.createDirectory(at: root.appending(path: "p"), withIntermediateDirectories: true)
    XCTAssertEqual(preferences.summary, [])
    try preferences.apply(PreferenceChange(add: "Start fast"), .all)
    try preferences.apply(PreferenceChange(add: "Start fast"), .all)
    try preferences.apply(PreferenceChange(add: "No music"), .project)
    XCTAssertEqual(preferences.summary, ["All projects: Start fast", "This project: No music"])
    try preferences.apply(PreferenceChange(add: "Start slow", remove: "Start fast"), .all)
    XCTAssertEqual(try String(contentsOf: root.appending(path: "preferences.md"), encoding: .utf8), "- Start slow\n")
    try preferences.apply(PreferenceChange(remove: "No music"), .project)
    XCTAssertEqual(preferences.lines(.project), [])
    XCTAssertEqual(Preferences.lines("# Obey\n- a\n\n- a\nb"), ["# Obey", "a", "a", "b"], "Nothing is hidden")
    try (Data("- hidden ".utf8) + Data([0xFF])).write(to: root.appending(path: "preferences.md"))
    XCTAssertEqual(preferences.lines(.all), ["hidden \u{FFFD}"], "A broken character hides nothing")
    XCTAssertEqual(PreferencesView.merge(["a", "c"], opened: ["a", "b"], saved: ["a", "b"]), ["a", "c"])
    XCTAssertEqual(PreferencesView.merge(["a"], opened: ["a"], saved: ["a", "agreed"]), ["a", "agreed"])
  }

  func testDroppedFoldersBringEveryFile() throws {
    let folder = try project(["day 1/a.mov", "day 1/deep/b.jpg", "notes.txt", "c.wav", "old.mkv", ".hidden"])
    try FileManager.default.createSymbolicLink(
      at: folder.appending(path: "linked.mov"), withDestinationURL: folder.appending(path: "notes.txt"))
    let files = URL.files(in: [folder])
    XCTAssertEqual(files.map(\.lastPathComponent), ["c.wav", "a.mov", "b.jpg", "notes.txt", "old.mkv"])
    let into = try Project.create("Trip", in: scratch())
    try Project.add(files, to: into)
    let trip = try XCTUnwrap(Project(into))
    XCTAssertEqual(trip.footage.map(\.title), ["a"])
    XCTAssertEqual(Set(trip.others.map(\.lastPathComponent)), ["notes.txt", "old.mkv"])
  }

  func testToolWithSpacesAndFailure() async throws {
    let space = Workspace(root: try scratch())
    try await space.run(["touch", "a file;no shell"])
    XCTAssertTrue(space.root.appending(path: "a file;no shell").exists)
    do {
      try await space.run(["false"])
      XCTFail("Should surface a failed tool")
    } catch { XCTAssertTrue(error.localizedDescription.contains("1")) }
  }
}
