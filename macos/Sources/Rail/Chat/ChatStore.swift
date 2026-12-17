import Foundation

/// The conversations of one project, saved as plain files in its `chats/` folder.
@MainActor final class ChatStore: ObservableObject {
  @Published private(set) var conversations: [Conversation] = []
  @Published private(set) var selectedID: UUID
  let drafts: ChatDrafts
  @Published var failure: String?

  let folder: URL
  private let project: URL
  private let accounts: AgentAccounts
  private let changed: () -> Void
  private let tell: (String) -> Void

  /// `tell` gets one line when an agent finishes or needs an answer.
  init(
    project: URL, accounts: AgentAccounts, changed: @escaping () -> Void = {},
    tell: @escaping (String) -> Void = { _ in }
  ) {
    self.project = project
    self.accounts = accounts
    self.changed = changed
    self.tell = tell
    folder = project.appending(path: "chats")
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    var chats = folder.children.filter { UUID(uuidString: $0.deletingPathExtension().lastPathComponent) != nil }
      .compactMap { try? decoder.decode(Chat.self, from: Data(contentsOf: $0)) }
      .sorted { $0.created < $1.created }
    for index in chats.indices where chats[index].session.map(Chat.isPlain) == false {
      chats[index].session = nil
    }
    drafts = ChatDrafts(file: folder.appending(path: ".drafts.json"))
    for index in chats.indices where chats[index].unfinished == true {
      chats[index].unfinished = nil
      chats[index].messages.append(
        ChatMessage(role: .note, text: "Rail closed while this was being worked on. Say “continue” to pick it up."))
    }
    if chats.isEmpty { chats = [Chat(agent: accounts.settings.agent)] }
    selectedID = chats.max { $0.latest < $1.latest }!.id
    conversations = chats.map(open)
  }

  var selected: Conversation { conversations.first { $0.id == selectedID } ?? conversations[0] }
  var isWorking: Bool { conversations.contains { $0.working != nil } }
  var isAsking: Bool { conversations.contains { !$0.approvals.isEmpty } }

  func select(_ id: UUID) { selectedID = id }

  func add() {
    if let empty = conversations.first(where: { $0.chat.messages.isEmpty }) {
      selectedID = empty.id
      return
    }
    let conversation = open(Chat(agent: accounts.settings.agent))
    conversations.append(conversation)
    selectedID = conversation.id
  }

  /// Closed chats stay on disk in `chats/closed`.
  func close(_ id: UUID) {
    guard let index = conversations.firstIndex(where: { $0.id == id }) else { return }
    let conversation = conversations[index]
    guard conversation.working == nil else { return }
    conversation.close()
    do {
      let file = file(id)
      if file.exists {
        let closed = folder.appending(path: "closed")
        try FileManager.default.createDirectory(at: closed, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: file, to: closed.appending(path: file.lastPathComponent))
      }
    } catch {
      failure = error.localizedDescription
      return
    }
    conversations.remove(at: index)
    drafts[id] = ChatDraft()
    if conversations.isEmpty { conversations = [open(Chat(agent: accounts.settings.agent))] }
    if selectedID == id { selectedID = conversations[min(index, conversations.count - 1)].id }
  }

  func stopAll() {
    for conversation in conversations { conversation.close() }
  }

  /// Adds something the creator pointed at to the visible chat's next message.
  func point(at reference: Reference) {
    if !drafts[selectedID].references.contains(reference) {
      drafts[selectedID].references.append(reference)
    }
  }

  // MARK: Files

  private func open(_ chat: Chat) -> Conversation {
    let accounts = accounts
    let project = project
    return Conversation(
      chat,
      setup: { kind in
        Conversation.Setup(
          root: accounts.root, project: project, mode: accounts.settings.mode,
          choice: accounts.settings[kind])
      },
      save: { [weak self] in self?.save($0) },
      changed: { [weak self] in
        self?.objectWillChange.send()
        self?.changed()
      },
      tell: tell)
  }

  private func file(_ id: UUID) -> URL { folder.appending(path: id.uuidString + ".json") }

  private func save(_ chat: Chat) {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
    do {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      try encoder.encode(chat).write(to: file(chat.id), options: .atomic)
    } catch { failure = "Couldn't save this chat. " + error.localizedDescription }
  }
}

/// Unsent messages, kept in their own file. Separate from the store so that typing redraws only the
/// message box.
@MainActor final class ChatDrafts: ObservableObject {
  @Published private var all: [UUID: ChatDraft]
  private let file: URL
  private var saving: Task<Void, Never>?

  init(file: URL) {
    self.file = file
    all = (try? JSONDecoder().decode([UUID: ChatDraft].self, from: Data(contentsOf: file))) ?? [:]
  }

  subscript(id: UUID) -> ChatDraft {
    get { all[id] ?? ChatDraft() }
    set {
      all[id] = newValue.isEmpty && newValue.text.isEmpty ? nil : newValue
      saving?.cancel()
      saving = Task { [weak self] in
        try? await Task.sleep(for: .milliseconds(400))
        if !Task.isCancelled { self?.flush() }
      }
    }
  }

  func flush() {
    if all.isEmpty {
      try? FileManager.default.removeItem(at: file)
      return
    }
    try? FileManager.default.createDirectory(
      at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try? JSONEncoder().encode(all).write(to: file, options: .atomic)
  }
}

extension Chat {
  var latest: Date { messages.last?.date ?? created }
}
