import CryptoKit
import Foundation

struct StudioError: LocalizedError {
  let errorDescription: String?
  init(_ reason: String) { errorDescription = reason }
}

extension URL {
  var exists: Bool { FileManager.default.fileExists(atPath: path) }
  var modified: Date {
    (try? resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
      ?? .distantPast
  }
  var children: [URL] {
    (try? FileManager.default.contentsOfDirectory(
      at: self, includingPropertiesForKeys: [.contentModificationDateKey],
      options: .skipsHiddenFiles)) ?? []
  }
  // Foundation canonicalizes aliases differently for nonexistent paths. Resolve the
  // nearest existing ancestor, rejecting a dangling symlink instead of treating it as new.
  fileprivate var canonical: URL? {
    var cursor = standardizedFileURL
    var missing = [String]()
    while !cursor.exists {
      guard cursor.path != "/", !cursor.path.isEmpty,
        (try? FileManager.default.destinationOfSymbolicLink(atPath: cursor.path)) == nil
      else { return nil }
      missing.append(cursor.lastPathComponent)
      cursor.deleteLastPathComponent()
    }
    return missing.reversed().reduce(cursor.resolvingSymlinksInPath().standardizedFileURL) {
      $0.appending(path: $1)
    }
  }
  func containsFile(_ file: URL) -> Bool {
    guard let parent = canonical, let child = file.canonical else { return false }
    return child.path.hasPrefix(parent.path + "/")
  }
  func relativePath(to file: URL) -> String? {
    let prefix = standardizedFileURL.path + "/"
    if file.path.hasPrefix(prefix) { return String(file.path.dropFirst(prefix.count)) }
    guard let resolved = file.canonical, let dir = canonical,
      resolved.path.hasPrefix(dir.path + "/")
    else { return nil }
    return String(resolved.path.dropFirst(dir.path.count + 1))
  }
  var isMovie: Bool { ["mp4", "mov", "m4v"].contains(pathExtension.lowercased()) }
  var isSound: Bool {
    ["mp3", "wav", "aif", "aiff", "m4a", "ogg", "flac", "aac"].contains(pathExtension.lowercased())
  }
  var isPhoto: Bool {
    ["png", "jpg", "jpeg", "webp", "heic", "heif", "gif", "tiff", "bmp"].contains(
      pathExtension.lowercased())
  }
}

struct Workspace {
  /// The folder's real path, even when it was opened through a link. Codex refuses to work through one.
  let root: URL

  init(root: URL) {
    func real(_ url: URL) -> URL? {
      guard let path = realpath(url.path, nil) else { return nil }
      defer { free(path) }
      return URL(fileURLWithPath: String(cString: path), isDirectory: true)
    }
    // Before the first launch only the folder above exists.
    self.root =
      real(root) ?? real(root.deletingLastPathComponent())?.appending(
        path: root.lastPathComponent, directoryHint: .isDirectory) ?? root
  }

  var projects: URL { root.appending(path: "projects", directoryHint: .isDirectory) }
  var settings: URL { root.appending(path: ".rail", directoryHint: .isDirectory) }
  /// The copy of the Rail folder inside the app.
  static var seed: URL? { Bundle.main.resourceURL?.appending(path: "rail-headless") }
  /// Whose work the installed app includes, and under which terms. A development build includes none.
  static var credits: URL? {
    Bundle.main.resourceURL.map { $0.appending(path: "runtime/licenses/credits.html") }.flatMap { $0.exists ? $0 : nil }
  }
  private static var home: URL { FileManager.default.homeDirectoryForCurrentUser }
  static var current: Workspace { found ?? Workspace(root: suggested(in: home)) }
  /// Nil until the person has said where Rail should keep its folder, or when it isn't there any more.
  static var found: Workspace? {
    let env = ProcessInfo.processInfo.environment
    if let home = env["RAIL_HOME"], !home.isEmpty {
      return Workspace(root: URL(fileURLWithPath: home, isDirectory: true))
    }
    // Running macos/.dist/Rail.app uses the checkout that built it.
    let dist = Bundle.main.bundleURL.deletingLastPathComponent()
    let checkout = dist.deletingLastPathComponent().deletingLastPathComponent()
    if dist.lastPathComponent == ".dist", checkout.appending(path: "tools/studio.py").exists {
      return Workspace(root: checkout)
    }
    return chosen(in: home)
  }

  /// One line naming the folder the person chose.
  private static func record(in home: URL) -> URL {
    home.appending(path: "Library/Application Support/Rail/folder")
  }
  static func recorded(in home: URL = home) -> URL? {
    (try? String(contentsOf: record(in: home), encoding: .utf8)).map {
      URL(fileURLWithPath: $0.trimmingCharacters(in: .newlines), isDirectory: true)
    }
  }
  static func chosen(in home: URL) -> Workspace? {
    // Before there was a choice, the folder was always this one.
    let folder = recorded(in: home) ?? home.appending(path: "rail-headless", directoryHint: .isDirectory)
    return folder.exists ? Workspace(root: folder) : nil
  }
  func remember(in home: URL = home) throws {
    let record = Self.record(in: home)
    try FileManager.default.createDirectory(
      at: record.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data((root.path + "\n").utf8).write(to: record, options: .atomic)
  }
  /// Documents, unless iCloud copies it. Footage should leave this Mac only if the person wants it to.
  static func suggested(in home: URL = home) -> URL {
    let documents = home.appending(path: "Documents", directoryHint: .isDirectory)
    let synced = FileManager.default.isUbiquitousItem(at: documents)
    return inside(synced ? home.appending(path: "Movies", directoryHint: .isDirectory) : documents)
  }
  /// The Rail folder for a place someone picked, which may already be one.
  static func inside(_ place: URL) -> URL {
    place.appending(path: "tools/project.py").exists
      ? place : place.appending(path: "Rail", directoryHint: .isDirectory)
  }
  /// A folder name for a project title.
  static func slug(_ name: String) -> String {
    let normalized = name.applyingTransform(.toLatin, reverse: false) ?? name
    return String(
      normalized.folding(options: .diacriticInsensitive, locale: .current).lowercased()
        .components(
          separatedBy: CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789").inverted
        )
        .filter { !$0.isEmpty }.joined(separator: "-").prefix(80))
  }
  private static let requiredSeedFiles = [
    "tools/project.py", "tools/render_store.py", "tools/studio.py", "studio.md", "tools/doctor.py",
  ]

  /// A managed path must never redirect writes, even to another file inside the workspace.
  private func directPath(_ name: String) -> Bool {
    root.appending(path: name).canonical?.path
      == root.resolvingSymlinksInPath().appending(path: name).standardizedFileURL.path
  }

  /// Older versions stored file hashes but no link receipts. Recognize the exact
  /// pair of links created together, never an arbitrary link into another app.
  private func legacyRuntimeLinks() -> Bool {
    let fm = FileManager.default
    guard let runtime = try? fm.destinationOfSymbolicLink(atPath: root.appending(path: ".runtime").path),
      runtime.hasSuffix(".app/Contents/Resources/runtime"),
      let model = try? fm.destinationOfSymbolicLink(atPath: root.appending(path: "models/small").path)
    else { return false }
    return model == runtime + "/small"
  }

  private func installLink(
    _ name: String, to target: URL, prior: Data?, legacy: Bool
  ) throws -> Bool {
    let fm = FileManager.default
    let link = root.appending(path: name)
    let folder = link.deletingLastPathComponent()
    guard folder.path == root.path || directPath("models") else { return false }
    guard let old = try? fm.destinationOfSymbolicLink(atPath: link.path) else {
      guard !link.exists else { return false }
      try fm.createDirectory(at: folder, withIntermediateDirectories: true)
      try fm.createSymbolicLink(at: link, withDestinationURL: target)
      return true
    }
    if old == target.path { return true }
    guard legacy || prior == Data(SHA256.hash(data: Data(old.utf8))) else { return false }
    // Replace the link itself in one operation, including when the old app has vanished.
    let staged = folder.appending(path: ".rail-link-\(UUID().uuidString)")
    try fm.createSymbolicLink(at: staged, withDestinationURL: target)
    defer { try? fm.removeItem(at: staged) }
    guard try fm.destinationOfSymbolicLink(atPath: link.path) == old else { return false }
    guard rename(staged.path, link.path) == 0 else {
      throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
    return true
  }

  private func updateTools(seed: URL, receipt: URL, installed: [String: Data]) throws -> [String] {
    let fm = FileManager.default
    var hashes = installed
    var preserved = [String]()
    let tools = seed.appending(path: "tools").children.filter { $0.pathExtension == "py" }.map {
      "tools/" + $0.lastPathComponent
    }
    let guides = [
      "rail", "AGENTS.md", "CLAUDE.md", "README.md", "macos/README.md",
      "projects/README.md", "studio.md", "broll.md", "defaults.md", "export.md",
      "recipes.md", "music/README.md", "sfx/README.md",
    ].filter { seed.appending(path: $0).exists }
    for name in tools + guides {
      let target = root.appending(path: name)
      guard directPath(name) else {
        preserved.append(name)
        continue
      }
      let incoming = try Data(contentsOf: seed.appending(path: name))
      let digest = Data(SHA256.hash(data: incoming))
      if target.exists {
        guard let data = try? Data(contentsOf: target) else {
          preserved.append(name)
          continue
        }
        let current = Data(SHA256.hash(data: data))
        if current != digest {
          guard current == installed[name] else {
            preserved.append(name)
            continue
          }
          try incoming.write(to: target, options: .atomic)
        }
      } else {
        try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try incoming.write(to: target, options: .withoutOverwriting)
      }
      if name == "rail", !fm.isExecutableFile(atPath: target.path) {
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: target.path)
      }
      hashes[name] = digest
    }

    let runtime = seed.deletingLastPathComponent().appending(path: "runtime")
    if runtime.appending(path: "bin/python3").exists {
      let legacy = installed["tools/project.py"] != nil && installed[".runtime"] == nil
        && installed["models/small"] == nil && legacyRuntimeLinks()
      for (name, target) in [(".runtime", runtime), ("models/small", runtime.appending(path: "small"))] {
        if target.exists, try installLink(name, to: target, prior: installed[name], legacy: legacy) {
          hashes[name] = Data(SHA256.hash(data: Data(target.path.utf8)))
        } else {
          preserved.append(name)
        }
      }
    }

    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let data = try encoder.encode(hashes)
    if (try? Data(contentsOf: receipt)) != data { try data.write(to: receipt, options: .atomic) }
    let report = settings.appending(path: "upgrade.json")
    let paths = preserved.sorted()
    if paths.isEmpty {
      if report.exists, unlink(report.path) != 0, errno != ENOENT {
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
      }
    } else {
      let warnings = try encoder.encode(paths)
      if (try? Data(contentsOf: report)) != warnings { try warnings.write(to: report, options: .atomic) }
    }
    return paths
  }

  /// Return files left untouched that differ from this version of the app.
  @discardableResult func prepare(seed: URL?) throws -> [String] {
    let fm = FileManager.default
    if let seed, !Self.requiredSeedFiles.allSatisfy({ seed.appending(path: $0).exists }) {
      throw StudioError("Parts of Rail are missing. Install it again.")
    }
    if !root.exists {
      guard let seed, seed.appending(path: "tools/project.py").exists else {
        throw StudioError("Parts of Rail are missing. Install it again.")
      }
      let place = root.deletingLastPathComponent()
      try fm.createDirectory(at: place, withIntermediateDirectories: true)
      let staging = place.appending(path: ".rail-\(UUID().uuidString)")
      defer { if staging.exists { try? fm.removeItem(at: staging) } }
      try fm.copyItem(at: seed, to: staging)
      if let source = ProcessInfo.processInfo.environment["RAIL_SOURCE"] {
        let existing = URL(fileURLWithPath: source)
        for name in [".venv", "models/small"] {
          let target = existing.appending(path: name)
          let link = staging.appending(path: name)
          if target.exists && !link.exists {
            try fm.createDirectory(
              at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.createSymbolicLink(at: link, withDestinationURL: target)
          }
        }
      }
      try fm.moveItem(at: staging, to: root)
    }
    let git = root.appending(path: ".git")
    let checkout = git.exists || (try? fm.destinationOfSymbolicLink(atPath: git.path)) != nil
    guard directPath(".rail"), directPath("projects") else {
      throw StudioError("Workspace settings and projects must use local directories.")
    }
    let receipt = settings.appending(path: "tools.json")
    let canUpgrade = !checkout && seed != nil
    var installed = [String: Data]()
    if canUpgrade {
      guard directPath(".rail/tools.json"), directPath(".rail/upgrade.json") else {
        throw StudioError("Unexpected workspace upgrade record location.")
      }
      installed = (try? JSONDecoder().decode([String: Data].self, from: Data(contentsOf: receipt))) ?? [:]
    }
    guard root.appending(path: "tools/project.py").exists || installed["tools/project.py"] != nil else {
      throw StudioError("\(root.path) already exists and isn't a Rail folder. Nothing in it was changed.")
    }
    for dir in [projects, settings] {
      try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    var preserved = [String]()
    if let seed, canUpgrade {
      preserved = try updateTools(seed: seed, receipt: receipt, installed: installed)
    }
    for name in ["tools/project.py", "tools/studio.py"] where !root.appending(path: name).exists {
      throw StudioError("Missing \(name).")
    }
    return preserved
  }

  func catalog() -> [Project] {
    projects.children.compactMap(Project.init).sorted { $0.modified > $1.modified }
  }

  func sounds() -> [URL] {
    ["music/tracks", "music/imports", "sfx", "sfx/meme", "sfx/imports"]
      .flatMap { root.appending(path: $0).children }
      .filter(\.isSound)
      .sorted { $0.lastPathComponent < $1.lastPathComponent }
  }

  /// Runs one of Rail's own tools and returns what it printed.
  @discardableResult func run(_ arguments: [String]) async throws -> String {
    let output = LineCollector()
    let result = try await AgentChild.run(
      executable: "/usr/bin/env", args: arguments, env: AgentLocator.environment(root: root),
      cwd: root, onLine: { output.add($0) })
    try Task.checkCancellation()
    guard result.status == 0 else {
      let reason = result.stderrTail.trimmingCharacters(in: .whitespacesAndNewlines).suffix(600)
      throw StudioError(reason.isEmpty ? "That didn't work (exit \(result.status))." : String(reason))
    }
    return output.text
  }
}
