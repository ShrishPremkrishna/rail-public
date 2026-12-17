import XCTest

@testable import Rail

final class AgentChildTests: XCTestCase {
  private let root = FileManager.default.temporaryDirectory

  func testChildRunsAndReportsQuickly() async throws {
    let start = Date()
    let lines = LineCollector()
    let o = try await AgentChild.run(
      executable: "/bin/sh", args: ["-c", "cat; echo done; echo oops >&2; exit 3"],
      env: AgentLocator.environment(root: root),
      cwd: FileManager.default.temporaryDirectory,
      input: Data("in\n".utf8)
    ) { lines.add($0) }
    XCTAssertEqual(lines.text, "in\ndone")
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
        env: AgentLocator.environment(root: root),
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
    let lines = LineCollector()
    let o = try await AgentChild.run(
      executable: "/bin/sh", args: ["-c", script],
      env: AgentLocator.environment(root: root),
      cwd: FileManager.default.temporaryDirectory
    ) { lines.add($0) }
    XCTAssertEqual(o.status, 0)
    XCTAssertEqual(lines.text, "started")
    XCTAssertLessThan(Date().timeIntervalSince(start), 15)
    let pid = Int32(
      try String(contentsOf: marker, encoding: .utf8).trimmingCharacters(
        in: .whitespacesAndNewlines))!
    XCTAssertEqual(
      kill(pid, 0), 0, "the detached grandchild should still be alive, holding the pipe")
  }

  func testStaysOpenForMoreInput() async throws {
    let lines = LineCollector()
    let ended = expectation(description: "ended")
    let child = try AgentChild.launch(
      executable: "/bin/cat", args: [], env: AgentLocator.environment(root: root), cwd: root,
      onLine: { lines.add($0) }, onExit: { _ in ended.fulfill() })
    for word in ["one", "two"] {
      child.write(Data((word + "\n").utf8))
      for _ in 0..<100 where !lines.text.hasSuffix(word) { try await Task.sleep(for: .milliseconds(20)) }
      XCTAssertTrue(lines.text.hasSuffix(word))
    }
    child.closeInput()
    await fulfillment(of: [ended], timeout: 5)
    XCTAssertEqual(lines.text, "one\ntwo")
  }

  func testOneHugeLineArrivesWholeAndFast() async throws {
    let lines = LineCollector()
    let start = Date()
    _ = try await AgentChild.run(
      executable: "/usr/bin/perl", args: ["-e", "print 'x' x 6_000_000, qq{\\nend\\n}"],
      env: AgentLocator.environment(root: root), cwd: root, onLine: { lines.add($0) })
    XCTAssertEqual(lines.text.count, 6_000_004)
    XCTAssertLessThan(Date().timeIntervalSince(start), 3)
  }

  func testErrorOutputHidesKeys() async throws {
    let result = try await AgentChild.run(
      executable: "/bin/sh", args: ["-c", "echo 'api_key=hunter2hunter2' >&2"],
      env: AgentLocator.environment(root: root), cwd: root, onLine: { _ in })
    XCTAssertTrue(result.stderrTail.contains("[redacted]"))
    XCTAssertFalse(result.stderrTail.contains("hunter2"))
  }
}
