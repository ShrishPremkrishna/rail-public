import SwiftUI
import UniformTypeIdentifiers

enum StudioSheet: String, Identifiable {
  case create, sounds, settings, export
  var id: String { rawValue }
}

@MainActor final class Studio: ObservableObject {
  let space: Workspace
  lazy var accounts = AgentAccounts(root: space.root)
  @Published var catalog: [Project] = []
  @Published var sounds: [URL] = []
  @Published var sheet: StudioSheet?
  @Published var pending: [URL] = []
  @Published var failure: String?
  @Published var exported: URL?
  @Published var progress: String?
  @Published var chatting = false
  @Published var references: [String] = []
  @Published var selected: Movie?
  @Published private(set) var history = [""]
  @Published private(set) var cursor = 0
  private var lastViewed: [String: String] = [:]
  private var job: Task<Void, Never>?
  var busy: Bool { chatting || progress != nil }
  var stopChat: (() -> Void)?
  var project: Project? { catalog.first { $0.id == history[cursor] } }
  var mentions: [String] {
    catalog.flatMap { p in [p.folder] + p.movies.map(\.url) + p.images }.map(space.relative)
      + sounds.map(space.relative)
  }

  init(space: Workspace) {
    self.space = space
    do {
      try space.prepare(seed: Bundle.main.resourceURL?.appending(path: "rail-headless"))
      refresh()
    } catch { failure = error.localizedDescription }
  }

  func refresh() {
    catalog = space.catalog()
    sounds = space.audio()
    selected = project?.movies.first { $0.id == selected?.id } ?? project?.first
  }
  func visit(_ id: String) {
    guard !chatting, id != history[cursor] else { return }
    history = Array(history.prefix(cursor + 1)) + [id]
    navigate(1)
  }
  func navigate(_ delta: Int) {
    guard !chatting, history.indices.contains(cursor + delta) else { return }
    exported = nil
    lastViewed[history[cursor]] = selected?.id
    cursor += delta
    references = []
    selected = project?.movies.first { $0.id == lastViewed[history[cursor]] } ?? project?.first
  }
  func perform(_ label: String, operation: @escaping @MainActor () async throws -> Void) {
    guard !busy else { return }
    exported = nil
    progress = label
    job = Task {
      defer {
        job = nil
        progress = nil
        refresh()
      }
      do { try await operation() } catch is CancellationError {} catch {
        if !Task.isCancelled { failure = error.localizedDescription }
      }
    }
  }
  func cancel() {
    job?.cancel()
    stopChat?()
  }
  func newProject(_ urls: [URL]) {
    pending = urls
    sheet = .create
  }
  func create(_ slug: String, title: String) {
    let files = pending
    sheet = nil
    perform("Creating project") { [self] in
      try await space.run("project", ["new", slug])
      try Project(space.projects.appending(path: slug))?.rename(title)
      try await space.add(files, to: space.projects.appending(path: slug))
      progress = nil
      refresh()
      visit(slug)
    }
  }
  func importProject() {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.message = "Choose a RAIL project folder to copy into this workspace."
    guard panel.runModal() == .OK, let source = panel.url else { return }
    guard Project(source) != nil, !source.containsFile(space.projects) else {
      failure = "Choose a project folder containing project.json."
      return
    }
    let name = source.lastPathComponent
    let destination = space.projects.appending(path: name)
    guard !name.hasPrefix("."), !destination.exists else {
      failure = "That project already exists."
      return
    }
    perform("Copying project") { [self] in
      try await Task.detached {
        let staging = destination.deletingLastPathComponent().appending(
          path: ".import-\(UUID().uuidString)")
        defer { if staging.exists { try? FileManager.default.removeItem(at: staging) } }
        try Self.checkProject(source)
        try FileManager.default.copyItem(at: source, to: staging)
        try FileManager.default.moveItem(at: staging, to: destination)
      }.value
      progress = nil
      refresh()
      visit(name)
    }
  }
  nonisolated private static func checkProject(_ source: URL) throws {
    if let files = FileManager.default.enumerator(
      at: source, includingPropertiesForKeys: [.isSymbolicLinkKey])
    {
      for case let file as URL in files {
        if try file.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true {
          throw StudioError(
            "Project contains a symbolic link at \(file.lastPathComponent). Import a self-contained project."
          )
        }
      }
    }
  }
  static func pickMedia() -> [URL] {
    let panel = NSOpenPanel()
    panel.allowsMultipleSelection = true
    panel.allowedContentTypes =
      [.mpeg4Movie, .quickTimeMovie, .image] + [UTType(filenameExtension: "m4v")].compactMap { $0 }
    return panel.runModal() == .OK ? panel.urls : []
  }
  func receive(_ files: [URL]) -> Bool {
    let urls = files.filter { $0.isMovie || $0.isPhoto }
    guard !busy else { return false }
    guard !urls.isEmpty, urls.count == files.count else {
      if !files.isEmpty { failure = "Choose MP4, MOV, M4V or image files." }
      return false
    }
    if let project {
      perform("Importing footage") { [self] in try await space.add(urls, to: project.folder) }
    } else {
      newProject(urls)
    }
    return true
  }
  func attach(_ movie: Movie, _ text: String) {
    let entry = space.relative(movie.url) + " " + text
    if !references.contains(entry) { references.append(entry) }
  }
}
