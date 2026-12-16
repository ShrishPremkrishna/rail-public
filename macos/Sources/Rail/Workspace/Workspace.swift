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
  var isMovie: Bool { ["mp4", "mov", "m4v"].contains(pathExtension.lowercased()) }
  var isSound: Bool {
    ["mp3", "wav", "aif", "aiff", "m4a", "ogg", "flac", "aac"].contains(pathExtension.lowercased())
  }
  var isPhoto: Bool {
    ["png", "jpg", "jpeg", "webp", "heic", "heif", "gif", "tiff", "bmp"].contains(
      pathExtension.lowercased())
  }
}

struct Movie: Identifiable, Hashable {
  let url: URL
  let version: String?
  let revision: Date
  let id: String
  init(project: URL, url: URL, version: String?) {
    self.url = url
    self.version = version
    revision = url.modified
    id = version.map { project.appending(path: "versions/" + $0 + ".json").path } ?? url.path
  }
  var title: String { version ?? url.lastPathComponent }
}

struct Project: Identifiable {
  let folder: URL
  let movies: [Movie]
  let clips: [URL]
  let images: [URL]
  let title: String
  let modified: Date
  var id: String { folder.lastPathComponent }
  var cuts: [Movie] { movies.filter { $0.version != nil } }
  var first: Movie? { movies.first }
  var unrendered: [String] {
    let existing = Set(cuts.map(\.title))
    return folder.appending(path: "versions").children.compactMap { url -> String? in
      let name = url.deletingPathExtension().lastPathComponent
      guard url.pathExtension == "json", folder.containsFile(url), !existing.contains(name),
        name.range(of: #"^[A-Za-z0-9][A-Za-z0-9_-]{0,63}$"#, options: .regularExpression) != nil
      else { return nil }
      return name
    }.sorted()
  }

  init?(_ folder: URL) {
    let manifest = folder.appending(path: "project.json")
    guard folder.containsFile(manifest), manifest.exists, !folder.lastPathComponent.hasPrefix("_")
    else { return nil }
    self.folder = folder
    let fallbackTitle =
      folder.lastPathComponent.replacingOccurrences(of: "-", with: " ").replacingOccurrences(
        of: "_", with: " "
      ).capitalized
    let sources = folder.appending(path: "clips").children.filter {
      $0.isMovie && folder.containsFile($0)
    }
    .sorted {
      $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
    }
    clips = sources
    images = folder.appending(path: "broll").children.filter {
      ($0.isPhoto || $0.isMovie) && folder.containsFile($0)
    }
    let info = (try? Data(contentsOf: manifest)).flatMap {
      try? JSONSerialization.jsonObject(with: $0) as? [String: Any]
    }
    title = (info?["displayName"] as? String) ?? fallbackTitle
    var exports = [String: String]()
    for row in info?["renders"] as? [[String: Any]] ?? [] {
      if let file = row["file"] as? String, let version = row["version"] as? String,
        version.range(of: #"^[A-Za-z0-9][A-Za-z0-9_-]{0,63}$"#, options: .regularExpression) != nil
      {
        exports[file] = version
      }
    }
    let versions = ["renders", "samples", "work/previews"].flatMap {
      folder.appending(path: $0).children
    }
    .filter { $0.isMovie && folder.containsFile($0) }
    .map {
      Movie(
        project: folder, url: $0,
        version: exports[
          $0.deletingLastPathComponent().lastPathComponent + "/" + $0.lastPathComponent]
          ?? $0.deletingPathExtension().lastPathComponent)
    }
    .sorted { $0.revision > $1.revision }
    var seen = Set<String>()
    movies =
      versions.filter { seen.insert($0.title).inserted }
      + sources.map { Movie(project: folder, url: $0, version: nil) }
    modified = max(manifest.modified, versions.first?.revision ?? .distantPast)
  }

  func rename(_ title: String) throws {
    let value = title.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !value.isEmpty else { throw StudioError("Enter a project name.") }
    let file = folder.appending(path: "project.json")
    guard folder.containsFile(file),
      var json = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]
    else { throw StudioError("Cannot read this project.") }
    json["displayName"] = value
    try JSONSerialization.data(
      withJSONObject: json, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    ).write(to: file, options: .atomic)
  }

  func recipe(_ name: String) -> URL { folder.appending(path: "versions/\(name).json") }
  func preview(_ name: String) -> URL { folder.appending(path: "work/previews/\(name).mp4") }
  var nextVersion: String {
    var i = 1
    while recipe("v\(i)").exists || cuts.contains(where: { $0.version == "v\(i)" }) { i += 1 }
    return "v\(i)"
  }
}

struct Workspace {
  let root: URL
  var projects: URL { root.appending(path: "projects", directoryHint: .isDirectory) }
  var settings: URL { root.appending(path: ".rail", directoryHint: .isDirectory) }
  static var current: Workspace {
    let env = ProcessInfo.processInfo.environment
    if let home = env["RAIL_HOME"] {
      return Workspace(root: URL(fileURLWithPath: home, isDirectory: true))
    }
    // Running macos/.dist/rail.app uses the checkout that built it.
    let dist = Bundle.main.bundleURL.deletingLastPathComponent()
    let checkout = dist.deletingLastPathComponent().deletingLastPathComponent()
    if dist.lastPathComponent == ".dist", checkout.appending(path: "tools/studio.py").exists {
      return Workspace(root: checkout)
    }
    return Workspace(root: FileManager.default.homeDirectoryForCurrentUser
      .appending(path: "rail-headless", directoryHint: .isDirectory))
  }
  static func slug(_ name: String) -> String {
    let normalized = name.applyingTransform(.toLatin, reverse: false) ?? name
    return String(
      normalized.folding(options: .diacriticInsensitive, locale: .current).lowercased()
        .components(
          separatedBy: CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789").inverted
        )
        .filter { !$0.isEmpty }.joined(separator: "-").prefix(80))
  }
  func relative(_ url: URL) -> String {
    let base = root.standardizedFileURL.path + "/"
    if url.path.hasPrefix(base) { return String(url.path.dropFirst(base.count)) }
    guard let resolved = url.canonical, let dir = root.canonical else {
      return url.lastPathComponent
    }
    return String(resolved.path.dropFirst(dir.path.count + 1))
  }

  // Upgrade an app tool only if its last installed copy is unmodified.
  private static let managed = ["tools/studio.py", "studio.md", "tools/doctor.py"]
  private func updateTools(seed: URL) throws {
    let receipt = settings.appending(path: "tools.json")
    var hashes =
      (try? JSONDecoder().decode([String: Data].self, from: Data(contentsOf: receipt))) ?? [:]
    for name in Self.managed {
      let target = root.appending(path: name)
      guard root.containsFile(target) else {
        throw StudioError("Unexpected tool location for \(name).")
      }
      let incoming = try Data(contentsOf: seed.appending(path: name))
      let digest = Data(SHA256.hash(data: incoming))
      if target.exists {
        let current = Data(SHA256.hash(data: try Data(contentsOf: target)))
        if current != digest && current != hashes[name] { continue }
        if current != digest { try incoming.write(to: target, options: .atomic) }
      } else {
        try incoming.write(to: target, options: .atomic)
      }
      hashes[name] = digest
    }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let data = try encoder.encode(hashes)
    if (try? Data(contentsOf: receipt)) != data { try data.write(to: receipt, options: .atomic) }
  }
  func prepare(seed: URL?) throws {
    let fm = FileManager.default
    if let seed, !Self.managed.allSatisfy({ seed.appending(path: $0).exists }) {
      throw StudioError("Missing rail tools. Rebuild rail.app with scripts/build.sh.")
    }
    if !root.exists {
      guard let seed, seed.appending(path: "tools/project.py").exists else {
        throw StudioError(
          "The bundled RAIL files are missing. Rebuild rail.app with scripts/build.sh.")
      }
      let staging = root.deletingLastPathComponent().appending(path: ".rail-\(UUID().uuidString)")
      defer { if staging.exists { try? fm.removeItem(at: staging) } }
      try fm.copyItem(at: seed, to: staging)
      let existing =
        ProcessInfo.processInfo.environment["RAIL_SOURCE"].map { URL(fileURLWithPath: $0) }
        ?? fm.homeDirectoryForCurrentUser.appending(path: "workspace/rail")
      for name in [".venv", "models/small"] {
        let target = existing.appending(path: name)
        let link = staging.appending(path: name)
        if target.exists && !link.exists {
          try fm.createDirectory(
            at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
          try fm.createSymbolicLink(at: link, withDestinationURL: target)
        }
      }
      try fm.moveItem(at: staging, to: root)
    }
    guard root.appending(path: "tools/project.py").exists else {
      throw StudioError("No RAIL workspace at \(root.path). Existing files were left in place.")
    }
    for dir in [projects, settings] {
      guard root.containsFile(dir) else {
        throw StudioError("Workspace folder links outside rail-headless.")
      }
      try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    // Never overwrite a source checkout with an older app bundle.
    if let seed, !root.appending(path: ".git").exists { try updateTools(seed: seed) }
    guard root.appending(path: "tools/studio.py").exists else {
      throw StudioError("Missing tools/studio.py.")
    }
  }

  func catalog() -> [Project] {
    projects.children.filter { projects.containsFile($0) }.compactMap(Project.init).sorted {
      $0.modified > $1.modified
    }
  }

  func audio() -> [URL] {
    ["music/tracks", "music/imports", "sfx", "sfx/meme", "sfx/imports"].flatMap {
      root.appending(path: $0).children
    }
    .filter { $0.isSound && root.containsFile($0) }.sorted {
      $0.lastPathComponent < $1.lastPathComponent
    }
  }

  func add(_ files: [URL], to project: URL) async throws {
    for (group, options) in [
      (files.filter(\.isMovie), [String]()), (files.filter(\.isPhoto), ["--broll"]),
    ] where !group.isEmpty {
      try await run("project", ["add", project.path] + options + group.map(\.path))
    }
  }

  func run(_ tool: String, _ arguments: [String]) async throws {
    let python = root.appending(path: ".venv/bin/python")
    try await command(
      [python.exists ? python.path : "python3", "-B", "tools/\(tool).py"] + arguments)
  }
  func command(_ arguments: [String]) async throws {
    var env = AgentCLI.environment(root: root)
    env["RAIL_PROJECTS"] = projects.path
    try Task.checkCancellation()
    let result = try await AgentChild.run(
      executable: "/usr/bin/env", args: arguments,
      env: env, cwd: root, onLine: { _ in })
    try Task.checkCancellation()
    if result.status != 0 {
      let error = String(result.stderrTail.suffix(1300))
      throw StudioError(error.isEmpty ? "The command failed (exit \(result.status))." : error)
    }
  }
}
