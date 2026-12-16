import SwiftUI

/// The project's chat: persisted tabs, @ mentions, references, live run activity with cancel,
/// preview cards and deliberate context handoffs. Each send is one fresh `onRun` invocation
/// whose prompt carries its own bounded history; the Bool is true only for handoff runs.
struct ChatPane: View {
  let project: URL
  let mentions: [String]
  @Binding var references: [String]
  let modelName: String
  let automaticHandoffs: Bool
  let onSettings: () -> Void
  let onRun: @MainActor (String, Bool, @escaping @MainActor (String) -> Void) async throws -> String
  let onBusy: (Bool) -> Void
  let onStopChange: ((() -> Void)?) -> Void
  /// False while the host is busy (such as rendering): drafting, tabs, references and branching
  /// keep working, but nothing can be sent or handed off.
  let canRun: Bool

  static let cardPrompt = """
    Preview cards (optional): when showing the user a file helps, such as a render, a still, a clip, \
    a music track or a sound effect, add a fenced block whose language is rail-card holding one JSON \
    object or an array of them: {"path": "projects/NAME/renders/v2.mp4", "title": "Short title", \
    "note": "Optional one line"}. path is relative to the RAIL root and must name an existing image, \
    audio or video file inside it: no URLs, absolute paths, ~ or "..". Up to 6 cards, only when they help; \
    anything malformed is shown as plain text.
    """

  @StateObject private var store: ChatStore
  @State private var activity: Activity?
  @State private var runTask: Task<Void, Never>?
  @State private var declinedHandoff: Set<UUID> = []

  /// A run in progress: the real steps reported so far (latest last) and when it began.
  struct Activity {
    static let keptSteps = 12

    let tabID: UUID
    private(set) var steps: [String]
    private(set) var stepCount = 1
    let started = Date()
    var stopping = false

    init(tabID: UUID, status: String) {
      self.tabID = tabID
      self.steps = [status]
    }

    var status: String { stopping ? "Stopping" : steps.last ?? "" }

    mutating func report(_ step: String) {
      guard step != steps.last else { return }
      steps.append(step)
      stepCount += 1
      if steps.count > Self.keptSteps { steps.removeFirst(steps.count - Self.keptSteps) }
    }
  }

  init(
    project: URL, mentions: [String], references: Binding<[String]>, modelName: String,
    automaticHandoffs: Bool, onSettings: @escaping () -> Void,
    onRun:
      @escaping @MainActor (String, Bool, @escaping @MainActor (String) -> Void) async throws ->
      String,
    onBusy: @escaping (Bool) -> Void, onStopChange: @escaping ((() -> Void)?) -> Void,
    canRun: Bool = true
  ) {
    self.project = project
    self.mentions = mentions
    self._references = references
    self.modelName = modelName
    self.automaticHandoffs = automaticHandoffs
    self.onSettings = onSettings
    self.onRun = onRun
    self.onBusy = onBusy
    self.onStopChange = onStopChange
    self.canRun = canRun
    self._store = StateObject(wrappedValue: ChatStore(project: project))
  }

  private var root: URL { project.deletingLastPathComponent().deletingLastPathComponent() }
  private var projectName: String { project.lastPathComponent }
  private var tab: ChatTab { store.selected }

  private var offersHandoff: Bool {
    canRun && !automaticHandoffs && activity == nil && !declinedHandoff.contains(tab.id)
      && ChatContext.isFull(tab.messages)
  }

  var body: some View {
    VStack(spacing: 0) {
      ChatTabBar(
        store: store,
        running: activity?.tabID,
        onHandOff: canRun && activity == nil && !ChatContext.window(tab.messages).turns.isEmpty
          ? handOff : nil
      )
      Divider().opacity(0.5)
      transcript
      if offersHandoff { handoffBanner }
      ChatComposer(
        drafts: store.drafts,
        tabID: tab.id,
        mentions: mentions,
        project: projectName,
        modelName: modelName,
        activity: activity,
        canRun: canRun,
        activityTab: activity.flatMap { $0.tabID == tab.id ? nil : store.tab($0.tabID)?.title },
        onSend: send,
        onStop: stop,
        onSettings: onSettings
      )
    }
    .background(Color.railPanel)
    // Incoming references are an inbox: each lands in the visible tab's saved draft at once,
    // so the host clearing its list on navigation can't lose them.
    .onAppear(perform: collectReferences)
    .onChange(of: references) { collectReferences() }
    .onDisappear {
      runTask?.cancel()
      store.drafts.flush()
    }
  }

  // MARK: Transcript

  private var transcript: some View {
    ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 14) {
          if tab.messages.isEmpty { emptyState }
          ForEach(tab.messages) { message in
            ChatMessageRow(
              message: message,
              root: root,
              onBranch: { store.branch(tab.id, through: message.id) },
              onMention: { path in store.drafts.attach([path], to: tab.id) }
            )
            .id(message.id)
          }
          Color.clear.frame(height: 1).id(bottomID)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
      }
      .onAppear { proxy.scrollTo(bottomID, anchor: .bottom) }
      .onChange(of: tab.messages.count) {
        withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(bottomID, anchor: .bottom) }
      }
      .onChange(of: store.selectedID) { proxy.scrollTo(bottomID, anchor: .bottom) }
    }
  }

  private let bottomID = "chat-bottom"

  private var emptyState: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Ask RAIL to cut, caption or score this project.")
        .foregroundStyle(.secondary)
      if let suggestion = ChatSuggestions.firstCut(project: projectName, mentions: mentions) {
        SuggestionButton(text: suggestion) {
          let id = tab.id
          var draft = store.drafts[id]
          draft.text = draft.text.isEmpty ? suggestion : draft.text + "\n" + suggestion
          store.drafts[id] = draft
        }
      } else {
        Text("Add footage to the project, then ask for a first cut.")
          .font(.caption)
          .foregroundStyle(.tertiary)
      }
      Text("Type @ to mention clips, versions, music or sound effects.")
        .font(.caption)
        .foregroundStyle(.tertiary)
    }
    .padding(.top, 24)
  }

  private func collectReferences() {
    guard !references.isEmpty else { return }
    store.drafts.attach(references, to: tab.id)
    references = []
  }

  private var handoffBanner: some View {
    HStack(spacing: 10) {
      Text("This chat is getting long. Summarize it and continue with fresh context?")
        .font(.caption)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      Spacer(minLength: 4)
      Button("Not now") { declinedHandoff.insert(tab.id) }
        .buttonStyle(.borderless)
        .font(.caption)
      Button("Hand off", action: handOff)
        .controlSize(.small)
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 8)
    .background(Color.railCanvas.opacity(0.6))
  }

  // MARK: Runs

  private func send() {
    let tabID = tab.id
    let draft = store.drafts[tabID]
    let text = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
    let refs = draft.references
    guard canRun, activity == nil, !text.isEmpty || !refs.isEmpty else { return }
    let request = ChatMessage(role: .user, text: text, references: refs)
    store.drafts[tabID] = ChatDraft()
    store.append(request, to: tabID)

    perform(tabID, status: "Starting") { status in
      if automaticHandoffs, let messages = store.tab(tabID)?.messages, ChatContext.isFull(messages)
      {
        status("Writing handoff")
        let earlier = Array(messages.prefix { $0.id != request.id })
        let line = try await writeHandoff(earlier, status: status)
        store.insert(line, before: request.id, in: tabID)
        status("Continuing with fresh context")
      }
      let history = (store.tab(tabID)?.messages ?? []).prefix { $0.id != request.id }
      let prompt = ChatContext.prompt(
        project: projectName, messages: Array(history), request: text, references: refs)
      let reply = try await onRun(prompt, false, status)
      store.append(ChatMessage(role: .assistant, text: reply), to: tabID)
    }
  }

  private func handOff() {
    guard canRun, activity == nil else { return }
    let tabID = tab.id
    let messages = tab.messages
    perform(tabID, status: "Writing handoff") { status in
      let line = try await writeHandoff(messages, status: status)
      store.append(line, to: tabID)
    }
  }

  private func writeHandoff(
    _ messages: [ChatMessage], status: @escaping @MainActor (String) -> Void
  ) async throws -> ChatMessage {
    let reply = try await onRun(
      ChatContext.handoffPrompt(project: projectName, messages: messages), true, status)
    let line = ChatContext.handoffLine(reply)
    guard !line.isEmpty else { throw HandoffError() }
    return ChatMessage(role: .handoff, text: line, handoffDetails: String(reply.prefix(1600)))
  }

  private struct HandoffError: LocalizedError {
    var errorDescription: String? { "The handoff came back empty." }
  }

  private func perform(
    _ tabID: UUID, status: String,
    _ work: @escaping @MainActor (@escaping @MainActor (String) -> Void) async throws -> Void
  ) {
    activity = Activity(tabID: tabID, status: status)
    onBusy(true)
    onStopChange(stop)
    runTask = Task { @MainActor in
      let update: @MainActor (String) -> Void = { text in
        let line = ChatContext.oneLine(text, cap: 140)
        if !line.isEmpty, activity?.stopping == false {
          withAnimation(.easeOut(duration: 0.25)) { activity?.report(line) }
        }
      }
      do {
        try await work(update)
      } catch {
        let stopped = error is CancellationError || Task.isCancelled || activity?.stopping == true
        let note =
          stopped
          ? "Stopped" : "Run failed: " + ChatContext.oneLine(error.localizedDescription, cap: 300)
        store.append(ChatMessage(role: .note, text: note), to: tabID)
      }
      activity = nil
      runTask = nil
      onStopChange(nil)
      onBusy(false)
    }
  }

  private func stop() {
    guard activity != nil else { return }
    activity?.stopping = true
    runTask?.cancel()
  }
}
