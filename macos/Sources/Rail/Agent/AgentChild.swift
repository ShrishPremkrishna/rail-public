import Darwin
import Foundation

/// One child command (an agent, python3, ffmpeg) in a process group that never outlives its work.
/// `launch` keeps stdin open for a conversation. `run` sends one input and waits for the result.
/// - the whole group (the command and everything it started) gets SIGTERM, then SIGKILL,
///   when the Swift task is cancelled or ends;
/// - a tiny /bin/sh guard in the group kills it if Rail itself quits or crashes.
/// Output lines split on \n or \r (ffmpeg progress uses \r). `stderrTail` is redacted.
final class AgentChild: @unchecked Sendable {
  struct Outcome: Sendable {
    var status: Int32
    var cancelled: Bool
    var stderrTail: String
  }

  enum Failure: Error, LocalizedError {
    case spawn(String, Int32)
    var errorDescription: String? {
      switch self {
      case .spawn(let name, let code):
        "Couldn't start \(name) (\(String(cString: strerror(code))))."
      }
    }
  }

  // Live process groups, so app termination can clean them up.
  private static let registryLock = NSLock()
  nonisolated(unsafe) private static var liveGroups = Set<pid_t>()

  /// Ends every running agent at once (call on app termination).
  static func terminateAll() {
    registryLock.lock()
    let groups = liveGroups
    registryLock.unlock()
    for g in groups { kill(-g, SIGTERM) }
  }

  /// Guard script: $1 cwd, $2 parent pid, rest the command. Waits on the command directly (no
  /// polling delay); a separate watcher kills the group if Rail goes away. Exits with its status.
  private static let guardScript = """
    cd "$1" || exit 126
    parent=$2
    shift 2
    "$@" <&0 &
    child=$!
    ( while kill -0 "$parent" 2>/dev/null; do sleep 2; done; kill -TERM 0 ) </dev/null >/dev/null 2>&1 &
    watch=$!
    trap 'kill -TERM "$child" 2>/dev/null' TERM INT HUP
    while :; do
      wait "$child"; status=$?
      kill -0 "$child" 2>/dev/null || break
    done
    kill "$watch" 2>/dev/null
    exit $status
    """

  private let lock = NSLock()
  private var pgid: pid_t = 0
  private var finished = false
  private var cancelled = false

  private let writer = DispatchQueue(label: "rail.child.stdin")
  private let drained = DispatchGroup()
  private var stdin: Int32 = -1  // touched only on `writer`
  private var wakeRead: Int32 = -1

  /// Starts the command and leaves stdin open. `onLine` and `onExit` arrive on background threads,
  /// every line before `onExit`.
  static func launch(
    executable: String, args: [String], env: [String: String], cwd: URL,
    onErrorLine: (@Sendable (String) -> Void)? = nil,
    onLine: @escaping @Sendable (String) -> Void,
    onExit: @escaping @Sendable (Outcome) -> Void
  ) throws -> AgentChild {
    let child = AgentChild()
    try child.start(
      executable: executable, args: args, env: env, cwd: cwd,
      onErrorLine: onErrorLine, onLine: onLine, done: onExit)
    return child
  }

  /// Runs `executable args` in `cwd` with `env`, writes `input` to stdin, and calls
  /// `onLine` for each stdout line on a background thread. Returns when the group is gone.
  static func run(
    executable: String, args: [String], env: [String: String], cwd: URL,
    input: Data = Data(),
    onErrorLine: (@Sendable (String) -> Void)? = nil,
    onLine: @escaping @Sendable (String) -> Void
  ) async throws -> Outcome {
    let child = AgentChild()
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Outcome, Error>) in
        do {
          try child.start(
            executable: executable, args: args, env: env, cwd: cwd,
            onErrorLine: onErrorLine, onLine: onLine
          ) { cont.resume(returning: $0) }
          child.write(input)
          child.closeInput()
        } catch {
          cont.resume(throwing: error)
        }
      }
    } onCancel: {
      child.cancel()
    }
  }

  /// Queued in order. Dropped once the command has stopped reading.
  func write(_ data: Data) {
    writer.async { [self] in
      data.withUnsafeBytes { raw in
        var off = 0
        while stdin >= 0, off < raw.count {
          guard Self.ready(stdin, events: Int16(POLLOUT), wake: wakeRead) else { return }
          let n = Darwin.write(stdin, raw.baseAddress! + off, raw.count - off)
          if n > 0 {
            off += n
          } else if n >= 0 || (errno != EINTR && errno != EAGAIN) {
            return
          }
        }
      }
    }
  }

  func closeInput() {
    writer.async { [self] in
      guard stdin >= 0 else { return }
      close(stdin)
      stdin = -1
      drained.leave()
    }
  }

  func cancel() {
    lock.lock()
    cancelled = true
    let g = pgid
    let done = finished
    lock.unlock()
    if g > 0 && !done { stop(group: g) }
  }

  /// SIGTERM to the group, SIGKILL whatever is left after a short grace period.
  private func stop(group g: pid_t) {
    kill(-g, SIGTERM)
    DispatchQueue.global().asyncAfter(deadline: .now() + 4) { [weak self] in
      guard let self else { return }
      self.lock.lock()
      let done = self.finished
      self.lock.unlock()
      if !done { kill(-g, SIGKILL) }
    }
  }

  private func start(
    executable: String, args: [String], env: [String: String], cwd: URL,
    onErrorLine: (@Sendable (String) -> Void)?,
    onLine: @escaping @Sendable (String) -> Void,
    done: @escaping @Sendable (Outcome) -> Void
  ) throws {
    var inPipe: [Int32] = [0, 0]
    var outPipe: [Int32] = [0, 0]
    var errPipe: [Int32] = [0, 0]
    guard pipe(&inPipe) == 0 else { throw Failure.spawn(executable, errno) }
    guard pipe(&outPipe) == 0 else {
      close(inPipe[0])
      close(inPipe[1])
      throw Failure.spawn(executable, errno)
    }
    guard pipe(&errPipe) == 0 else {
      [inPipe[0], inPipe[1], outPipe[0], outPipe[1]].forEach { close($0) }
      throw Failure.spawn(executable, errno)
    }
    // A thrown launch error must guarantee the agent never ran. Allocate the
    // pipe that wakes readers before spawning, including on low-FD systems.
    var wake: [Int32] = [0, 0]
    guard pipe(&wake) == 0 else {
      let code = errno
      (inPipe + outPipe + errPipe).forEach { close($0) }
      throw Failure.spawn(executable, code)
    }
    let wakeRead = wake[0]
    let wakeWrite = wake[1]

    var actions: posix_spawn_file_actions_t?
    posix_spawn_file_actions_init(&actions)
    defer { posix_spawn_file_actions_destroy(&actions) }
    posix_spawn_file_actions_adddup2(&actions, inPipe[0], 0)
    posix_spawn_file_actions_adddup2(&actions, outPipe[1], 1)
    posix_spawn_file_actions_adddup2(&actions, errPipe[1], 2)

    var attr: posix_spawnattr_t?
    posix_spawnattr_init(&attr)
    defer { posix_spawnattr_destroy(&attr) }
    // Own process group (so one kill reaches everything), no inherited fds, default signals.
    posix_spawnattr_setflags(
      &attr,
      Int16(
        POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT
          | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))
    posix_spawnattr_setpgroup(&attr, 0)
    var defaults = sigset_t()
    sigemptyset(&defaults)
    for s in [SIGPIPE, SIGTERM, SIGINT, SIGHUP, SIGCHLD] { sigaddset(&defaults, s) }
    posix_spawnattr_setsigdefault(&attr, &defaults)
    var empty = sigset_t()
    sigemptyset(&empty)
    posix_spawnattr_setsigmask(&attr, &empty)

    let argv =
      ["/bin/sh", "-c", Self.guardScript, "rail-agent", cwd.path, String(getpid()), executable]
      + args
    let envp = env.map { "\($0.key)=\($0.value)" }
    var pid: pid_t = 0
    let rc = withCStrings(argv) { a in
      withCStrings(envp) { e in posix_spawn(&pid, "/bin/sh", &actions, &attr, a, e) }
    }
    close(inPipe[0])
    close(outPipe[1])
    close(errPipe[1])
    guard rc == 0 else {
      close(inPipe[1])
      close(outPipe[0])
      close(errPipe[0])
      close(wakeRead)
      close(wakeWrite)
      throw Failure.spawn(executable, rc)
    }

    lock.lock()
    pgid = pid
    let wasCancelled = cancelled
    lock.unlock()
    Self.registryLock.lock()
    Self.liveGroups.insert(pid)
    Self.registryLock.unlock()
    if wasCancelled { stop(group: pid) }

    let group = drained

    // No SIGPIPE if the command stops reading early.
    _ = fcntl(inPipe[1], F_SETNOSIGPIPE, 1)
    _ = fcntl(inPipe[1], F_SETFL, fcntl(inPipe[1], F_GETFL) | O_NONBLOCK)
    group.enter()
    let input = inPipe[1]
    writer.async { [self] in
      stdin = input
      self.wakeRead = wakeRead
    }

    // stdout and stderr: split into lines; drop the rest of any line over 8 MB.
    let tail = TailBuffer(limit: 16_384)
    for (fd, isErr) in [(outPipe[0], false), (errPipe[0], true)] {
      group.enter()
      Thread.detachNewThread {
        var buffer = Data()
        var skipping = false
        var chunk = [UInt8](repeating: 0, count: 65536)
        func emit(_ line: Data) {
          guard !line.isEmpty else { return }
          let text = String(decoding: line, as: UTF8.self)
          if isErr { onErrorLine?(Redact.text(text)) } else { onLine(text) }
        }
        while Self.ready(fd, events: Int16(POLLIN), wake: wakeRead) {
          let n = read(fd, &chunk, chunk.count)
          if n < 0 && errno == EINTR { continue }
          if n <= 0 { break }
          if isErr { tail.append(chunk[0..<n]) }
          if isErr && onErrorLine == nil { continue }
          // Only new bytes are searched. One line can hold a whole picture.
          for piece in chunk[0..<n].split(
            maxSplits: .max, omittingEmptySubsequences: false, whereSeparator: { $0 == 10 || $0 == 13 })
          {
            if piece.startIndex > 0 {
              if !skipping { emit(buffer) }
              skipping = false
              buffer.removeAll(keepingCapacity: true)
            }
            buffer.append(contentsOf: piece)
          }
          if buffer.count > 8 << 20 {
            buffer.removeAll()
            skipping = true
          }
        }
        if !skipping { emit(buffer) }
        close(fd)
        group.leave()
      }
    }

    // Wait for exit without reaping, clear the group while the pid can't be reused, then reap.
    Thread.detachNewThread { [self] in
      var info = siginfo_t()
      while waitid(P_PID, id_t(pid), &info, WEXITED | WNOWAIT) != 0 && errno == EINTR {}
      // Stray background commands the CLI left behind; SIGKILL if they still hold the pipes.
      stop(group: pid)
      closeInput()
      var status: Int32 = 0
      while waitpid(pid, &status, 0) < 0 && errno == EINTR {}
      // Output still buffered is drained normally; anything holding the pipes past the
      // grace period (stop() has SIGKILLed the group by then) is cut off.
      if group.wait(timeout: .now() + 6) == .timedOut {
        var byte: UInt8 = 1
        _ = Darwin.write(wakeWrite, &byte, 1)
        group.wait()
      }
      close(wakeRead)
      close(wakeWrite)
      lock.lock()
      finished = true
      let outcome = Outcome(
        status: Self.exitCode(status), cancelled: cancelled,
        stderrTail: Redact.text(tail.text))
      lock.unlock()
      Self.registryLock.lock()
      Self.liveGroups.remove(pid)
      Self.registryLock.unlock()
      done(outcome)
    }
  }

  /// Waits until `fd` is ready (or hung up) or the wake pipe fires. False means stop.
  private static func ready(_ fd: Int32, events: Int16, wake: Int32) -> Bool {
    var fds = [
      pollfd(fd: fd, events: events, revents: 0),
      pollfd(fd: wake, events: Int16(POLLIN), revents: 0),
    ]
    while true {
      let rc = poll(&fds, 2, -1)
      if rc < 0 {
        if errno == EINTR { continue }
        return false
      }
      if fds[1].revents != 0 { return false }
      return fds[0].revents != 0
    }
  }

  private static func exitCode(_ status: Int32) -> Int32 {
    let low = status & 0x7f
    return low == 0 ? (status >> 8) & 0xff : 128 + low
  }
}

private final class TailBuffer: @unchecked Sendable {
  private let lock = NSLock()
  private var data = Data()
  private let limit: Int
  init(limit: Int) { self.limit = limit }
  func append(_ bytes: ArraySlice<UInt8>) {
    lock.lock()
    defer { lock.unlock() }
    data.append(contentsOf: bytes)
    if data.count > limit { data.removeFirst(data.count - limit) }
  }
  var text: String {
    lock.lock()
    defer { lock.unlock() }
    return String(decoding: data, as: UTF8.self)
  }
}

private func withCStrings<R>(
  _ strings: [String], _ body: (UnsafePointer<UnsafeMutablePointer<CChar>?>) -> R
) -> R {
  var ptrs: [UnsafeMutablePointer<CChar>?] = strings.map { strdup($0) }
  ptrs.append(nil)
  defer { ptrs.forEach { free($0) } }
  return ptrs.withUnsafeBufferPointer { body($0.baseAddress!) }
}
