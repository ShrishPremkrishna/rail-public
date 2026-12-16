import Foundation
import XCTest

@testable import Rail

final class ToolBridgeTests: XCTestCase {
  func testRealRailPlanVoiceAndChecks() async throws {
    let fm = FileManager.default
    let checkout = URL(
      fileURLWithPath: ProcessInfo.processInfo.environment["RAIL_SOURCE"]
        ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent()
          .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().path)
    guard checkout.appending(path: ".venv/bin/python").exists else {
      throw XCTSkip("Local RAIL checkout unavailable")
    }
    let root = fm.temporaryDirectory.appending(path: UUID().uuidString)
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    for file in ["tools", ".venv"] {
      try fm.createSymbolicLink(
        at: root.appending(path: file), withDestinationURL: checkout.appending(path: file))
    }
    let workspace = Workspace(root: root)
    try await workspace.run("project", ["new", "fixture"])
    let folder = workspace.projects.appending(path: "fixture")
    let source = folder.appending(path: "clips/source.mp4")
    try await workspace.command([
      "ffmpeg", "-v", "error", "-nostdin", "-f", "lavfi", "-i", "color=black:s=180x320:r=30:d=3",
      "-f", "lavfi", "-i", "sine=frequency=400:duration=3", "-af",
      "volume='if(between(t,1,2),0,1)':eval=frame", "-c:v", "libx264", "-c:a", "aac", source.path,
    ])
    try fm.copyItem(at: source, to: folder.appending(path: "renders/fixture.mp4"))
    let project = try XCTUnwrap(Project(folder))
    let ticks = String(repeating: "\u{60}", count: 3)
    let request = try XCTUnwrap(
      Inspection.parse(
        ticks + "rail-inspect\n"
          + #"{"voice":["clips/source.mp4"],"cuts":["clips/source.mp4"],"checks":["fixture.mp4"]}"#
          + "\n" + ticks))
    let result = try await request.perform(project, in: workspace, status: { _ in })
    XCTAssertTrue(result.report.contains("work/source-voice.wav"), result.report)
    XCTAssertTrue(result.report.contains("Suggested source ranges"), result.report)
    XCTAssertTrue(result.report.contains("report.json"), result.report)
    XCTAssertTrue(folder.appending(path: "work/rail-plans/source-keep.json").exists)
    XCTAssertNil(result.cards)
    let unsafe = try XCTUnwrap(
      Inspection.parse(ticks + "rail-inspect\n" + #"{"voice":["../somewhere.mov"]}"# + "\n" + ticks)
    )
    do {
      _ = try await unsafe.perform(project, in: workspace, status: { _ in })
      XCTFail("An external path must never be processed.")
    } catch { XCTAssertTrue(error.localizedDescription.contains("clip")) }
  }
}
