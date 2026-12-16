import Foundation

/// Persisted chat tabs for one project, in root/.rail/chats/PROJECTNAME/:
/// `tabs.json` (order and selection) plus one `<id>.json` per tab, so a save
/// rewrites only the tab that changed. Closed tabs move to `closed/`, never deleted.
@MainActor
final class ChatStore: ObservableObject {
  @Published private(set) var tabs: [ChatTab] = []
  @Published var selectedID: UUID {
    didSet { if oldValue != selectedID { saveIndex() } }
  }

  let folder: URL
  /// Unsent drafts per tab. A separate object so typing redraws only the composer.
  let drafts: ChatDrafts

  private struct Index: Codable {
    var order: [UUID]
    var selected: UUID?
  }

  convenience init(project: URL) {
    let root = project.deletingLastPathComponent().deletingLastPathComponent()
    self.init(
      folder: root.appendingPathComponent(
        ".rail/chats/\(project.lastPathComponent)", isDirectory: true))
  }

  init(folder: URL) {
    self.folder = folder
    self.drafts = ChatDrafts(file: folder.appendingPathComponent("drafts.json"))
    let loaded = Self.load(folder)
    let tabs = loaded.tabs.isEmpty ? [ChatTab()] : loaded.tabs
    self.tabs = tabs
    self.selectedID =
      tabs.contains { $0.id == loaded.selected } ? loaded.selected! : tabs[tabs.count - 1].id
    // A fresh first tab is written at once so a draft typed into it survives a reload.
    if loaded.tabs.isEmpty { save(tabs[0]) }
  }

  var selected: ChatTab { tab(selectedID) ?? tabs[0] }

  func tab(_ id: UUID) -> ChatTab? { tabs.first { $0.id == id } }

  // MARK: Tabs

  func newTab() {
    let tab = ChatTab()
    tabs.append(tab)
    selectedID = tab.id
    save(tab)
  }

  /// Copies a tab's history, up to and including `messageID` when given, into a new tab.
  func branch(_ id: UUID, through messageID: UUID? = nil) {
    guard let source = tab(id) else { return }
    var messages = source.messages
    if let messageID, let end = messages.firstIndex(where: { $0.id == messageID }) {
      messages = Array(messages[...end])
    }
    var tab = ChatTab(
      title: source.title == ChatTab.untitled ? source.title : "\(source.title) (branch)")
    tab.messages = messages.map {
      var copy = $0
      copy.id = UUID()
      return copy
    }
    if let index = tabs.firstIndex(where: { $0.id == id }) {
      tabs.insert(tab, at: index + 1)
    } else {
      tabs.append(tab)
    }
    selectedID = tab.id
    save(tab)
  }

  func close(_ id: UUID) {
    guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
    let closed = folder.appendingPathComponent("closed", isDirectory: true)
    try? FileManager.default.createDirectory(at: closed, withIntermediateDirectories: true)
    let file = url(for: id)
    if FileManager.default.fileExists(atPath: file.path) {
      try? FileManager.default.moveItem(
        at: file, to: closed.appendingPathComponent(file.lastPathComponent))
    }
    tabs.remove(at: index)
    drafts.remove(id)
    if tabs.isEmpty {
      tabs = [ChatTab()]
      write(tabs[0], to: url(for: tabs[0].id))
    }
    if !tabs.contains(where: { $0.id == selectedID }) {
      selectedID = tabs[min(index, tabs.count - 1)].id
    } else {
      saveIndex()
    }
  }

  // MARK: Messages

  func append(_ message: ChatMessage, to id: UUID) {
    update(id) { tab in
      if tab.title == ChatTab.untitled, message.role == .user {
        let title = ChatContext.oneLine(
          message.text.isEmpty ? (message.references.first ?? "") : message.text, cap: 28)
        if !title.isEmpty { tab.title = title }
      }
      tab.messages.append(message)
    }
  }

  func insert(_ message: ChatMessage, before messageID: UUID, in id: UUID) {
    update(id) { tab in
      let index = tab.messages.firstIndex { $0.id == messageID } ?? tab.messages.endIndex
      tab.messages.insert(message, at: index)
    }
  }

  private func update(_ id: UUID, _ change: (inout ChatTab) -> Void) {
    guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
    change(&tabs[index])
    save(tabs[index])
  }

  // MARK: Disk

  private func url(for id: UUID) -> URL { folder.appendingPathComponent("\(id.uuidString).json") }

  private func save(_ tab: ChatTab) {
    write(tab, to: url(for: tab.id))
    saveIndex()
  }

  private func saveIndex() {
    write(
      Index(order: tabs.map(\.id), selected: selectedID),
      to: folder.appendingPathComponent("tabs.json"))
  }

  private func write<T: Encodable>(_ value: T, to url: URL) {
    do {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      let encoder = JSONEncoder()
      encoder.dateEncodingStrategy = .iso8601
      try encoder.encode(value).write(to: url, options: .atomic)
    } catch {
      NSLog("Rail chat save failed: \(error.localizedDescription)")
    }
  }

  private static func load(_ folder: URL) -> (tabs: [ChatTab], selected: UUID?) {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    let index = (try? Data(contentsOf: folder.appendingPathComponent("tabs.json")))
      .flatMap { try? decoder.decode(Index.self, from: $0) }
    let files =
      (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil))
      ?? []
    var byID: [UUID: ChatTab] = [:]
    for file in files where file.pathExtension == "json"
      && !["tabs.json", "drafts.json"].contains(file.lastPathComponent)
    {
      guard let data = try? Data(contentsOf: file),
        let tab = try? decoder.decode(ChatTab.self, from: data)
      else { continue }
      byID[tab.id] = tab
    }
    // Indexed order first; any tab file missing from the index follows by creation date.
    var ordered = (index?.order ?? []).compactMap { byID.removeValue(forKey: $0) }
    ordered += byID.values.sorted { $0.created < $1.created }
    return (ordered, index?.selected)
  }
}

/// Unsent text and attached references per tab, kept in `drafts.json` beside the tabs so they
/// survive tab switches, project navigation and relaunch. Writes are coalesced while typing.
@MainActor
final class ChatDrafts: ObservableObject {
  @Published private var byTab: [UUID: ChatDraft]
  private let file: URL
  private var pending: Task<Void, Never>?

  init(file: URL) {
    self.file = file
    let saved = (try? Data(contentsOf: file))
      .flatMap { try? JSONDecoder().decode([String: ChatDraft].self, from: $0) } ?? [:]
    byTab = Dictionary(
      uniqueKeysWithValues: saved.compactMap { key, value in UUID(uuidString: key).map { ($0, value) } })
  }

  subscript(id: UUID) -> ChatDraft {
    get { byTab[id] ?? ChatDraft() }
    set {
      guard newValue != byTab[id] ?? ChatDraft() else { return }
      byTab[id] = newValue.isEmpty ? nil : newValue
      scheduleSave()
    }
  }

  /// Adds references once each, keeping their order.
  func attach(_ references: [String], to id: UUID) {
    var draft = self[id]
    for reference in references where !draft.references.contains(reference) {
      draft.references.append(reference)
    }
    self[id] = draft
  }

  func remove(_ id: UUID) {
    guard byTab.removeValue(forKey: id) != nil else { return }
    flush()
  }

  func flush() {
    pending?.cancel()
    pending = nil
    let saved = Dictionary(uniqueKeysWithValues: byTab.map { ($0.key.uuidString, $0.value) })
    do {
      try FileManager.default.createDirectory(
        at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
      try JSONEncoder().encode(saved).write(to: file, options: .atomic)
    } catch {
      NSLog("Rail chat draft save failed: \(error.localizedDescription)")
    }
  }

  private func scheduleSave() {
    pending?.cancel()
    pending = Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(400))
      guard !Task.isCancelled else { return }
      self?.flush()
    }
  }
}
