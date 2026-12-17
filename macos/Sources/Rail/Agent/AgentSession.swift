import Foundation

/// One running agent: a process, and the wire that understands it.
@MainActor final class AgentSession {
  private var wire: any AgentWire
  private var child: AgentChild?
  private let onEvent: (AgentEvent) -> Void
  private let onExit: (String) -> Void

  /// `onExit` gets the last thing the agent printed to its error output.
  init(
    _ launch: AgentLaunch, executable: String,
    onEvent: @escaping (AgentEvent) -> Void, onExit: @escaping (String) -> Void
  ) throws {
    wire = launch.wire
    self.onEvent = onEvent
    self.onExit = onExit
    struct Line: @unchecked Sendable { let json: JSON }
    child = try AgentChild.launch(
      executable: executable, args: wire.arguments,
      env: AgentLocator.environment(root: launch.root, for: launch.kind), cwd: launch.project,
      onLine: { [weak self] text in
        guard let json = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? JSON else {
          return
        }
        let line = Line(json: json)
        DispatchQueue.main.async { self?.receive(line.json) }
      },
      onExit: { [weak self] outcome in
        DispatchQueue.main.async { self?.exited(outcome.stderrTail) }
      })
    write(wire.open())
  }

  func send(_ text: String) { write(wire.send(text)) }
  func interrupt() { write(wire.interrupt()) }
  func answer(_ approval: AgentApproval, allow: Bool) { write(wire.answer(approval.id, allow: allow)) }

  /// Ends the process and everything it started. No more events arrive.
  func close() {
    child?.cancel()
    child = nil
  }

  private func write(_ lines: [JSON]) {
    for line in lines {
      guard let data = try? JSONSerialization.data(withJSONObject: line, options: .withoutEscapingSlashes)
      else { continue }
      child?.write(data + Data([10]))
    }
  }

  private func receive(_ json: JSON) {
    guard child != nil else { return }
    let (events, replies) = wire.receive(json)
    write(replies)
    for event in events where child != nil { onEvent(event) }
  }

  private func exited(_ output: String) {
    guard child != nil else { return }
    child = nil
    let last = output.split(whereSeparator: \.isNewline).last.map(String.init) ?? ""
    onExit(last)
  }
}
