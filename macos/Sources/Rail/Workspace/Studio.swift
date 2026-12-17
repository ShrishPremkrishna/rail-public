import SwiftUI

/// Everything the window shows: the projects on disk, the one that's open, and work in progress.
@MainActor final class Studio: ObservableObject {
  struct Job: Identifiable {
    let id = UUID()
    let label: String
    /// The project this copies files into, and how many.
    var importing: (project: String, files: Int)?
    var task: Task<Void, Never>?
  }

  let space: Workspace
  let accounts: AgentAccounts
  let viewer = ViewerModel()
  /// The right-hand player when comparing.
  let second = ViewerModel()

  @Published private(set) var projects: [Project] = []
  @Published private(set) var sounds: [URL] = []
  @Published private(set) var openID: String?
  @Published private(set) var selected: Movie?
  @Published var compared: Movie?
  /// Cuts that arrived and haven't been watched.
  @Published private(set) var unseen: Set<String> = []
  @Published private(set) var jobs: [Job] = []
  @Published var exported: URL?
  @Published var failure: String? { didSet { if let failure { failed = failure } } }
  private var failed: String?
  @Published var showingSettings = false
  @Published var showingPreferences = false
  @Published var showingReport = false
  private(set) var keptFiles: [String] = []

  private var stores: [String: ChatStore] = [:]
  private lazy var notices = Notices { [weak self] in self?.open($0) }
  private var lastViewed: [String: String] = [:]
  private var observer: FolderObserver?
  private var stale: Set<String> = []
  private var staleAll = false
  private var scanning = false
  private var edits = 0
  /// The first look at launch lists files without opening them. Later ones check that cuts play.
  private var checked = false

  init(space: Workspace, seed: URL? = Workspace.seed) {
    self.space = space
    accounts = AgentAccounts(root: space.root)
    do {
      keptFiles = try space.prepare(seed: seed)
      projects = space.catalog()
      sounds = space.sounds()
    } catch { failure = error.localizedDescription }
  }

  var project: Project? { projects.first { $0.id == openID } }
  var isBusy: Bool { !jobs.isEmpty || stores.values.contains(where: \.isWorking) }

  // MARK: Projects

  func open(_ id: String?) {
    guard id != openID else { return }
    if let openID { lastViewed[openID] = selected?.id }
    openID = id
    compared = nil
    selected = project.flatMap { project in
      project.movies.first { $0.id == lastViewed[project.id] } ?? project.first
    }
    if let selected { unseen.remove(selected.id) }
  }

  func create(_ files: [URL] = []) {
    // A dropped folder usually has a name that means something. Camera file names never do.
    let title = files.count == 1 && files[0].isFolder ? files[0].lastPathComponent : Project.untitled
    do {
      let folder = try Project.create(title, in: space.projects)
      reload(folder)
      open(folder.lastPathComponent)
      if !files.isEmpty { receive(files) }
    } catch { failure = error.localizedDescription }
  }

  func rename(_ project: Project, to title: String) {
    let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !title.isEmpty else { return }
    do {
      try Project.rename(project.folder, to: title)
      reload(project.folder)
    } catch { failure = error.localizedDescription }
  }

  func trash(_ project: Project) {
    do {
      try FileManager.default.trashItem(at: project.folder, resultingItemURL: nil)
      stores[project.id]?.stopAll()
      stores[project.id] = nil
      if openID == project.id { open(nil) }
      reload(project.folder)
    } catch { failure = error.localizedDescription }
  }

  /// Takes one file out of a project. It can be put back from the Trash.
  func trash(_ file: URL, in project: Project) {
    do {
      try FileManager.default.trashItem(at: file, resultingItemURL: nil)
      reload(project.folder)
    } catch { failure = error.localizedDescription }
  }

  /// Adds dropped files to the open project, or starts a new one with them.
  @discardableResult func receive(_ files: [URL]) -> Bool {
    // Dragging a cut around inside the window isn't an import.
    let outside = files.filter { file in !projects.contains { $0.folder.containsFile(file) } }
    guard !outside.isEmpty else { return false }
    let files = URL.files(in: outside)
    guard !files.isEmpty else {
      failure = "There are no files in there to add."
      return false
    }
    guard let project else {
      create(outside)
      return true
    }
    let label = "Adding \(files.count) file\(files.count == 1 ? "" : "s")"
    perform(label, importing: (project.id, files.count)) { [self] in
      let folder = project.folder
      let copy = Task.detached { try Project.add(files, to: folder) }
      try await withTaskCancellationHandler { try await copy.value } onCancel: { copy.cancel() }
      reload(folder)
    }
    return true
  }

  static func pickFiles() -> [URL] {
    let panel = NSOpenPanel()
    panel.allowsMultipleSelection = true
    panel.canChooseDirectories = true
    return panel.runModal() == .OK ? panel.urls : []
  }

  // MARK: Chat

  func chats(_ project: Project) -> ChatStore {
    if let store = stores[project.id] { return store }
    let store = ChatStore(
      project: project.folder, accounts: accounts,
      changed: { [weak self] in
        self?.objectWillChange.send()
        self?.notices.prepare()
      },
      tell: { [weak self] text in
        guard let self, let project = projects.first(where: { $0.id == project.id }) else { return }
        notices.post(project, text)
      })
    stores[project.id] = store
    return store
  }

  func isWorking(_ project: Project) -> Bool { stores[project.id]?.isWorking == true }
  func isAsking(_ project: Project) -> Bool { stores[project.id]?.isAsking == true }

  /// The latest thing that went wrong, in the open chat or anywhere else.
  var lastProblem: String? { project.flatMap { chats($0).selected.lastProblem } ?? failed }

  var preferences: Preferences { Preferences(root: space.root, project: project?.folder) }

  /// What @ can complete: everything in this project, then the shared sounds.
  var mentions: [String] {
    guard let project else { return [] }
    return (project.movies.map(\.url) + project.photos + project.sounds + project.others).map(project.path)
      + sounds.compactMap(space.root.relativePath)
  }

  func point(_ moment: Moment, in movie: Movie) {
    guard let project else { return }
    chats(project).point(
      at: Reference(path: project.path(movie.url), moment: moment.label, detail: moment.detail))
  }

  /// One line that lets the agent understand "this one" and "here".
  var screen: String {
    guard let project else { return "" }
    var parts: [String] = []
    if let selected {
      let time = Moment.seconds(viewer.currentSeconds)
      let other = compared.map { ", next to " + project.path($0.url) } ?? ""
      parts.append("On screen: \(project.path(selected.url)) at \(time)\(other)")
    }
    if let chosen = project.chosen { parts.append("Chosen cut: \(project.path(chosen.url))") }
    let coming = jobs.compactMap(\.importing).filter { $0.project == project.id }.map(\.files).reduce(0, +)
    if coming > 0 { parts.append("Still copying \(coming) file\(coming == 1 ? "" : "s") into inputs/") }
    return parts.joined(separator: ". ")
  }

  // MARK: Cuts

  /// Looking at a cut never changes which one is chosen.
  func show(_ movie: Movie) {
    selected = movie
    if compared?.id == movie.id { compared = nil }
    unseen.remove(movie.id)
  }

  /// Picking a cut also tells the agent, so it can ask whether the reason holds for other videos.
  func choose(_ movie: Movie?) {
    guard let project else { return }
    do {
      try project.choose(movie)
      reload(project.folder)
    } catch { return failure = error.localizedDescription }
    let chat = chats(project).selected
    guard let movie, accounts.isReady(chat.chat.agent) else { return }
    chat.send("I'm picking this cut.", [Reference(path: project.path(movie.url), detail: "")], screen: screen)
  }

  /// Opens the most useful comparison: the chosen cut, or else the newest other one.
  func toggleCompare() {
    guard compared == nil, let project, let selected else {
      compared = nil
      return
    }
    let others = ([project.chosen].compactMap { $0 } + project.movies).filter { $0.id != selected.id }
    compared = others.first
    if let compared { unseen.remove(compared.id) }
  }

  /// Footage is already the creator's own file.
  var exportable: Movie? { project == nil || selected?.kind == .footage ? nil : selected }

  func export(_ movie: Movie, _ target: ExportTarget) {
    guard let project else { return }
    let path = project.path(movie.url)
    perform("Exporting \(movie.title) · \(target.title)") { [self] in
      let output = try await space.run(
        ["rail", "export", project.id, path, "--preset", target.rawValue])
      let file = URL(fileURLWithPath: output.split(whereSeparator: \.isNewline).last.map(String.init) ?? "")
      guard file.isMovie, file.exists else { throw StudioError("The export didn't produce a movie.") }
      exported = file
      reload(project.folder)
    }
  }

  // MARK: Work

  /// Runs beside everything else. Nothing in the app locks while it works.
  private func perform(
    _ label: String, importing: (project: String, files: Int)? = nil,
    _ operation: @escaping @MainActor () async throws -> Void
  ) {
    var job = Job(label: label, importing: importing)
    let id = job.id
    job.task = Task { [weak self] in
      do { try await operation() } catch {
        if !Task.isCancelled { self?.failure = error.localizedDescription }
      }
      self?.jobs.removeAll { $0.id == id }
    }
    jobs.append(job)
  }

  func close() {
    for job in jobs { job.task?.cancel() }
    for store in stores.values {
      store.drafts.flush()
      store.stopAll()
    }
  }

  // MARK: Following the folder

  func observe() {
    guard observer == nil else { return }
    do { observer = try FolderObserver(root: space.root) { [weak self] in self?.filesChanged($0) } } catch {
      failure = error.localizedDescription
    }
    refresh()
  }

  private static let watched = Set(
    Project.footageFolders + Project.soundFolders + Project.cutFolders + Project.exportFolders
      + ["current.txt", "project.json", "preferences.md"])

  /// `nil` means the system lost track and everything should be read again.
  func filesChanged(_ paths: [String]?) {
    guard let paths, let real = realpath(space.root.path, nil) else { return refresh() }
    defer { free(real) }
    let base = String(cString: real) + "/"
    var ids: Set<String> = []
    for path in paths where path.hasPrefix(base) {
      let parts = path.dropFirst(base.count).split(separator: "/").map(String.init)
      if parts.first != "projects" || parts.count < 2 {
        refresh()
      } else if !parts.contains(where: { $0.hasPrefix(".") }),
        parts.count == 2 || Self.watched.contains(parts[2])
      {
        ids.insert(parts[1])
      }
    }
    if !ids.isEmpty { refresh(ids) }
  }

  /// Reads projects again in the background. Bursts of changes become one read.
  func refresh(_ ids: Set<String>? = nil) {
    if let ids { stale.formUnion(ids) } else { staleAll = true }
    guard !scanning else { return }
    scanning = true
    Task {
      while staleAll || !stale.isEmpty {
        try? await Task.sleep(for: .milliseconds(250))
        await scan()
      }
      scanning = false
    }
  }

  private func scan() async {
    let (all, ids, start, previous, space) = (staleAll, stale, edits, checked ? projects : [], space)
    staleAll = false
    stale = []
    let (found, waiting, audio) = await Task.detached(priority: .utility) {
      var found =
        all ? space.catalog() : ids.compactMap { Project(space.projects.appending(path: $0)) }
      var waiting: Set<String> = []
      for index in found.indices {
        let id = found[index].id
        if await found[index].settle(previous.first { $0.id == id }) { waiting.insert(id) }
      }
      return (found, waiting, all ? space.sounds() : nil)
    }.value
    // Something changed here meanwhile, so what was read may be out of date.
    guard start == edits else { return staleAll = true }
    if let audio, audio != sounds { sounds = audio }
    checked = checked || all
    install(all ? found : projects.filter { !ids.contains($0.id) } + found)
    if !waiting.isEmpty {
      Task {
        try? await Task.sleep(for: .seconds(1))
        refresh(waiting)
      }
    }
  }

  /// Reads one project right now, after Rail itself changed it.
  private func reload(_ folder: URL) {
    edits += 1
    install(projects.filter { $0.id != folder.lastPathComponent } + [Project(folder)].compactMap { $0 })
  }

  private func install(_ fresh: [Project]) {
    var arrived: [Movie] = []
    for project in fresh {
      guard let old = projects.first(where: { $0.id == project.id }) else { continue }
      let new = project.cuts.filter { !old.cuts.contains($0) && $0.id != selected?.id }
      unseen.formUnion(new.map(\.id))
      if project.id == openID { arrived = new }
    }
    projects = fresh.sorted { $0.modified > $1.modified }
    guard let project else {
      if openID != nil { open(nil) }
      return
    }
    let current = project.movies.first { $0.id == selected?.id }
    if current?.kind != .cut, !viewer.isPlaying, let newest = arrived.first {
      // The first cut opens by itself. Later ones wait, so they never interrupt a thought.
      show(newest)
    } else if current != selected || current == nil {
      selected = current ?? project.first
    }
    if let compared { self.compared = project.movies.first { $0.id == compared.id } }
  }
}

enum ExportTarget: String, CaseIterable, Identifiable {
  case source, instagram, tiktok, shorts
  var id: String { rawValue }
  var title: String {
    switch self {
    case .source: "Original"
    case .instagram: "Instagram"
    case .tiktok: "TikTok"
    case .shorts: "YouTube Shorts"
    }
  }
}
