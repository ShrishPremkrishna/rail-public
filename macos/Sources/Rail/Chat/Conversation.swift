import Foundation

/// One chat and the agent behind it. It outlives the screen that shows it, so work continues while
/// the creator looks at something else.
@MainActor final class Conversation: ObservableObject, Identifiable {
  struct Setup {
    var root: URL
    var project: URL
    var mode: PermissionMode
    var choice: AgentSettings.Choice
  }

  @Published private(set) var chat: Chat
  /// The message being written right now.
  @Published private(set) var writing = ""
  @Published private(set) var steps: [String] = []
  @Published private(set) var approvals: [AgentApproval] = [] {
    didSet { if approvals.isEmpty != oldValue.isEmpty { changed() } }
  }
  @Published private(set) var working: Date? {
    didSet {
      guard (working == nil) != (oldValue == nil) else { return }
      chat.unfinished = working == nil ? nil : true
      save(chat)
      changed()
    }
  }
  @Published private(set) var stopping = false

  nonisolated let id: UUID
  private let setup: (AgentKind) -> Setup
  private let save: (Chat) -> Void
  private let changed: () -> Void
  private let tell: (String) -> Void
  /// The preferences as Rail last knew them, to notice a change nobody agreed to.
  private var known: [String] = []
  /// What the creator answered with a button since the agent last heard from them.
  private var answers: [String] = []
  /// The last thing that went wrong, for a problem report.
  private(set) var lastProblem: String?
  private var session: AgentSession?
  /// The settings the running session started with.
  private var running: (mode: PermissionMode, choice: AgentSettings.Choice)?
  private var lastPrompt = ""
  private var resting: Task<Void, Never>?
  /// Ends an agent that ignores a request to stop.
  private var giveUp: Task<Void, Never>?

  init(
    _ chat: Chat, setup: @escaping (AgentKind) -> Setup, save: @escaping (Chat) -> Void,
    changed: @escaping () -> Void = {}, tell: @escaping (String) -> Void = { _ in }
  ) {
    self.chat = chat
    id = chat.id
    self.setup = setup
    self.save = save
    self.changed = changed
    self.tell = tell
  }

  // MARK: What the creator does

  /// Starts the agent, or adds a thought to the work in progress.
  func send(_ text: String, _ references: [Reference] = [], screen: String = "") {
    resting?.cancel()
    let message = ChatMessage(role: .user, text: text, references: references)
    if chat.title == Chat.untitled {
      let line = text.isEmpty ? references.first?.label ?? "" : text
      chat.title = String(line.split(whereSeparator: \.isNewline).first?.prefix(40) ?? "New chat")
    }
    let earlier = !chat.messages.isEmpty
    add(message)
    lastPrompt = AgentBrief.message(message, screen: screen, answers: answers)
    answers = []
    let newTurn = working == nil
    if newTurn {
      working = Date()
      known = preferences.summary
    }
    start(earlier: earlier, newTurn: newTurn)
  }

  func stop() {
    guard working != nil, !stopping else { return }
    stopping = true
    approvals = []
    session?.interrupt()
    giveUp = Task { [weak self] in
      try? await Task.sleep(for: .seconds(4))
      guard let self, !Task.isCancelled else { return }
      self.close()
      self.finish(problem: nil)
    }
  }

  func answer(_ approval: AgentApproval, allow: Bool) {
    approvals.removeAll { $0.id == approval.id }
    session?.answer(approval, allow: allow)
  }

  /// Answers a preference an agent asked about. Nothing is saved any other way.
  func answer(_ message: UUID, _ index: Int, _ answer: PreferenceAnswer) {
    guard let line = record(message, index, answer) else { return }
    answers.append(
      answer.scope.map { "They said yes to the preference “\(line)” for \($0.title). Rail saved it." }
        ?? "They said no to the preference “\(line)”.")
  }

  /// Takes back a yes, such as one the agent heard wrong.
  func undo(_ message: UUID, _ index: Int) {
    guard let place = chat.messages.firstIndex(where: { $0.id == message }),
      let scope = chat.messages[place].answers?[index]?.scope,
      let change = RailCards.asks(chat.messages[place].text).first(where: { $0.index == index })?.change
    else { return }
    if working != nil { notePreferences() }
    do { try preferences.apply(PreferenceChange(add: change.remove, remove: change.add), scope) } catch {
      return add(ChatMessage(role: .note, text: "Couldn't change that preference. " + error.localizedDescription))
    }
    known = preferences.summary
    // The question and the yes in words are about the same change.
    for place in chat.messages.indices {
      for (index, other) in RailCards.asks(chat.messages[place].text)
      where other.same(as: change) && chat.messages[place].answers?[index]?.scope == scope {
        chat.messages[place].answers?[index] = .no
      }
    }
    save(chat)
    answers.append("They took back the preference “\(change.add ?? change.remove ?? "")”. Rail undid it.")
    changed()
  }

  /// Saves the answer and returns the line it was about.
  private func record(_ message: UUID, _ index: Int, _ answer: PreferenceAnswer) -> String? {
    guard let place = chat.messages.firstIndex(where: { $0.id == message }),
      chat.messages[place].answers?[index] == nil,
      let change = RailCards.asks(chat.messages[place].text).first(where: { $0.index == index })?.change
    else { return nil }
    // Anything else that changed meanwhile is shown first, so this answer can't cover for it.
    if working != nil { notePreferences() }
    do {
      if let scope = answer.scope { try preferences.apply(change, scope) }
    } catch {
      add(ChatMessage(role: .note, text: "Couldn't save that preference. " + error.localizedDescription))
      return nil
    }
    known = preferences.summary
    chat.messages[place].answers = (chat.messages[place].answers ?? [:]).merging([index: answer]) { $1 }
    save(chat)
    changed()
    return change.add ?? change.remove
  }

  /// A different agent starts its own session and reads this chat to catch up.
  func use(_ agent: AgentKind) {
    guard agent != chat.agent, working == nil else { return }
    close()
    chat.agent = agent
    chat.session = nil
    save(chat)
  }

  /// Ends the process. The conversation itself can still be resumed.
  func close() {
    session?.close()
    session = nil
    running = nil
  }

  // MARK: The session

  private func start(earlier: Bool, newTurn: Bool) {
    let setup = setup(chat.agent)
    if let session, let running {
      // New settings take effect on the next turn, never in the middle of one.
      if !newTurn || (running.mode == setup.mode && running.choice == setup.choice) {
        return session.send(lastPrompt)
      }
      close()
    }
    do {
      guard let executable = AgentLocator.find(chat.agent) else {
        throw StudioError("\(chat.agent.title) isn't installed on this Mac. Open Settings to get it.")
      }
      var launch = AgentLaunch(
        kind: chat.agent, project: setup.project, root: setup.root, mode: setup.mode,
        instructions: AgentBrief.instructions(root: setup.root, project: setup.project, mode: setup.mode),
        model: setup.choice.model.trimmingCharacters(in: .whitespaces), effort: setup.choice.effort,
        resume: chat.session)
      if chat.agent == .claude { launch.confined = AgentLocator.isConfined(by: AgentLocator.claudeSettings) }
      let opened = try AgentSession(
        launch, executable: executable,
        onEvent: { [weak self] in self?.handle($0) },
        onExit: { [weak self] in self?.exited($0) })
      session = opened
      running = (setup.mode, setup.choice)
      let history = earlier && chat.session == nil
      opened.send(history ? AgentBrief.catchUp(chat) + lastPrompt : lastPrompt)
    } catch {
      finish(problem: error.localizedDescription)
    }
  }

  private func handle(_ event: AgentEvent) {
    switch event {
    case .session(let id):
      guard !id.isEmpty, id != chat.session else { return }
      chat.session = id
      save(chat)
    case .turnBegan:
      if working == nil { working = Date() }
    case .delta(let text): writing += text
    case .message(let text):
      writing = ""
      add(ChatMessage(role: .assistant, text: text))
      saveAgreed(text)
    case .step(let line):
      if line != steps.last { steps.append(line) }
    case .approval(let approval):
      guard !stopping else { return answer(approval, allow: false) }
      approvals.append(approval)
      tell(approval.title)
    case .turnEnded(let problem): finish(problem: problem)
    case .lost:
      close()
      chat.session = nil
      start(earlier: true, newTurn: true)
    }
  }

  private func exited(_ output: String) {
    session = nil
    running = nil
    guard working != nil else { return }
    finish(problem: output.isEmpty ? "\(chat.agent.title) closed unexpectedly." : output)
  }

  private func finish(problem: String?) {
    guard working != nil else { return }
    // Keep whatever was already on screen when the work stopped.
    let partial = writing.trimmingCharacters(in: .whitespacesAndNewlines)
    if !partial.isEmpty { add(ChatMessage(role: .assistant, text: partial)) }
    notePreferences()
    if stopping {
      add(ChatMessage(role: .note, text: "Stopped"))
      // Stop means everything, including jobs the agent left running. The next message resumes the chat.
      close()
    } else {
      if let problem {
        lastProblem = problem
        add(ChatMessage(role: .note, text: problem))
      }
      let last = chat.messages.last { $0.role == .assistant || $0.text == problem }?.text.split(whereSeparator: \.isNewline).first.map(String.init)
      tell(last ?? "Finished")
    }
    writing = ""
    steps = []
    approvals = []
    working = nil
    stopping = false
    giveUp?.cancel()
    // An idle agent uses memory for nothing. Its next message resumes the same conversation.
    resting = Task { [weak self] in
      try? await Task.sleep(for: .seconds(600))
      guard !Task.isCancelled, let self, self.working == nil else { return }
      self.close()
    }
  }

  private var preferences: Preferences {
    let setup = setup(chat.agent)
    return Preferences(root: setup.root, project: setup.project)
  }

  /// The person can also say yes in words. The agent's word for it isn't enough: it must have asked about
  /// the exact line right before they last wrote. Otherwise it stays a question. What it saves can be undone.
  private func saveAgreed(_ text: String) {
    guard let current = chat.messages.last, let spoke = chat.messages.lastIndex(where: { $0.role == .user })
    else { return }
    let before = chat.messages[..<spoke].reversed().drop { $0.role == .user }.prefix { $0.role != .user }
    for (index, change) in RailCards.asks(text) where change.agreed {
      for message in before where message.role == .assistant {
        guard
          let asked = RailCards.asks(message.text).first(where: {
            $0.change.same(as: change) && message.answers?[$0.index] == nil
          })
        else { continue }
        _ = record(message.id, asked.index, PreferenceAnswer(change.scope))
        _ = record(current.id, index, PreferenceAnswer(change.scope))
        break
      }
    }
  }

  /// Full access lets an agent change any file, and nothing stops another app. So it is always shown.
  private func notePreferences() {
    let now = preferences.summary
    let difference = now.difference(from: known)
    let changes = (difference.insertions + difference.removals).map { change in
      switch change {
      case .insert(_, let line, _): line
      case .remove(_, let line, _): "Removed from " + line.prefix(1).lowercased() + line.dropFirst()
      }
    }
    if !changes.isEmpty {
      add(ChatMessage(role: .note, text: "Your preferences changed without a question here\n" + changes.joined(separator: "\n")))
    }
    known = now
  }

  private func add(_ message: ChatMessage) {
    chat.messages.append(message)
    save(chat)
  }
}
