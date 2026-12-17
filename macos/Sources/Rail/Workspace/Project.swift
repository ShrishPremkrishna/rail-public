import AVFoundation
import Foundation

/// One movie file. Rail doesn't care which tool made it.
struct Movie: Identifiable, Equatable, Sendable {
  enum Kind { case cut, export, footage }

  let url: URL
  let kind: Kind
  let size: Int
  let modified: Date
  var id: String { url.path }
  var title: String { url.deletingPathExtension().lastPathComponent }
}

/// A folder in `projects/`. Everything here is read from disk, so work done with Rail closed shows up
/// like any other.
struct Project: Identifiable, Sendable {
  static let footageFolders = ["inputs", "clips", "broll"]
  static let soundFolders = ["inputs", "audio"]
  static let cutFolders = ["versions"]
  static let exportFolders = ["renders", "exports"]
  static let untitled = "New project"

  let folder: URL
  let title: String
  let footage: [Movie]
  let photos: [URL]
  let sounds: [URL]
  /// Anything else they brought, such as a script, a logo or a video format this Mac can't play.
  let others: [URL]
  /// Newest first.
  var cuts: [Movie]
  var exports: [Movie]
  let chosenPath: String?
  let modified: Date

  var id: String { folder.lastPathComponent }
  var movies: [Movie] { cuts + exports + footage }
  var chosen: Movie? { cuts.first { path($0.url) == chosenPath } }
  /// What to show when the project opens.
  var first: Movie? { chosen ?? cuts.first ?? footage.first }
  var isEmpty: Bool { movies.isEmpty && photos.isEmpty && sounds.isEmpty && others.isEmpty }

  init?(_ folder: URL) {
    guard !folder.lastPathComponent.hasPrefix("_"), folder.isFolder else { return nil }
    self.folder = folder

    func files(_ names: [String]) -> [URL] {
      names.flatMap { name -> [URL] in
        let directory = folder.appending(path: name)
        return folder.containsFile(directory) ? directory.children : []
      }
    }
    func movies(_ names: [String], _ kind: Movie.Kind) -> [Movie] {
      files(names).filter(\.isMovie).compactMap { url in
        guard
          let info = try? url.resourceValues(forKeys: [
            .isRegularFileKey, .fileSizeKey, .contentModificationDateKey,
          ]), info.isRegularFile == true, let size = info.fileSize, size > 0
        else { return nil }
        return Movie(url: url, kind: kind, size: size, modified: info.contentModificationDate ?? .distantPast)
      }
    }
    func newest(_ list: [Movie]) -> [Movie] {
      list.sorted { $0.modified == $1.modified ? $0.id < $1.id : $0.modified > $1.modified }
    }
    footage = movies(Self.footageFolders, .footage).sorted {
      $0.title.localizedStandardCompare($1.title) == .orderedAscending
    }
    photos = files(Self.footageFolders).filter(\.isPhoto)
    sounds = files(Self.soundFolders).filter(\.isSound)
    others = files(["inputs"]).filter { $0.isPlainFile && !$0.isMovie && !$0.isPhoto && !$0.isSound }
    cuts = newest(movies(Self.cutFolders, .cut))
    exports = newest(movies(Self.exportFolders, .export))

    let name = Self.manifest(folder)["displayName"] as? String
    title =
      name
      ?? folder.lastPathComponent.replacing(#/[-_]+/#, with: " ").capitalized
    chosenPath = (try? String(contentsOf: folder.appending(path: "current.txt"), encoding: .utf8))?
      .trimmingCharacters(in: .whitespacesAndNewlines)
    modified = ([folder.modified] + cuts.prefix(1).map(\.modified)).max() ?? .distantPast
  }

  private static func manifest(_ folder: URL) -> JSON {
    let data = try? Data(contentsOf: folder.appending(path: "project.json"))
    return data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? JSON } ?? [:]
  }

  /// How an agent working in this project would write the path.
  func path(_ url: URL) -> String { folder.relativePath(to: url) ?? url.path }

  func choose(_ movie: Movie?) throws {
    let file = folder.appending(path: "current.txt")
    guard let movie else {
      if file.exists { try FileManager.default.removeItem(at: file) }
      return
    }
    try (path(movie.url) + "\n").write(to: file, atomically: true, encoding: .utf8)
  }

  static func rename(_ folder: URL, to title: String) throws {
    var json = manifest(folder)
    if json["name"] == nil { json["name"] = folder.lastPathComponent }
    json["displayName"] = title
    let options: JSONSerialization.WritingOptions = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    try JSONSerialization.data(withJSONObject: json, options: options)
      .write(to: folder.appending(path: "project.json"), options: .atomic)
  }

  /// Makes an empty project folder with a name nothing else uses.
  static func create(_ title: String, in projects: URL) throws -> URL {
    let name = Workspace.slug(title).isEmpty ? "project" : Workspace.slug(title)
    var folder = projects.appending(path: name)
    var number = 2
    while folder.exists {
      folder = projects.appending(path: "\(name)-\(number)")
      number += 1
    }
    for part in ["inputs", "versions"] {
      try FileManager.default.createDirectory(
        at: folder.appending(path: part), withIntermediateDirectories: true)
    }
    try rename(folder, to: title)
    return folder
  }

  /// Copies files in. On the same disk this is instant and takes no extra space, whatever their size.
  static func add(_ files: [URL], to folder: URL) throws {
    let fm = FileManager.default
    let inputs = folder.appending(path: "inputs")
    try fm.createDirectory(at: inputs, withIntermediateDirectories: true)
    for file in files {
      try Task.checkCancellation()
      let name = file.deletingPathExtension().lastPathComponent
      var target = inputs.appending(path: file.lastPathComponent)
      var number = 2
      // Dropping the same file twice changes nothing. A different file with the same name gets a number.
      while target.exists, !same(file, target) {
        target = inputs.appending(path: "\(name) \(number).\(file.pathExtension)")
        number += 1
      }
      if target.exists { continue }
      // A half-copied file never appears under its real name.
      let partial = inputs.appending(path: ".copying-\(UUID().uuidString)")
      defer { try? fm.removeItem(at: partial) }
      try fm.copyItem(at: file, to: partial)
      try fm.moveItem(at: partial, to: target)
    }
  }

  private static func same(_ a: URL, _ b: URL) -> Bool {
    let size = { (url: URL) in try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize }
    return size(a) == size(b) && FileManager.default.contentsEqual(atPath: a.path, andPath: b.path)
  }

  /// Leaves out cuts that don't play yet, because something is still writing them. A cut being replaced
  /// keeps its previous entry. Returns whether to look again soon.
  mutating func settle(_ previous: Project?) async -> Bool {
    var waiting = false
    func ready(_ list: [Movie], _ old: [Movie]) async -> [Movie] {
      var result: [Movie] = []
      for movie in list {
        let known = old.first { $0.id == movie.id }
        if known == movie {
          result.append(movie)
        } else if await movie.plays {
          result.append(movie)
        } else {
          if let known { result.append(known) }
          // A file nobody has touched for a while is broken, not unfinished.
          waiting = waiting || movie.modified.timeIntervalSinceNow > -30
        }
      }
      return result
    }
    cuts = await ready(cuts, previous?.cuts ?? [])
    exports = await ready(exports, previous?.exports ?? [])
    return waiting
  }
}

extension Movie {
  /// True once the file opens as a video and nobody has written to it since it was listed.
  fileprivate var plays: Bool {
    get async {
      let asset = AVURLAsset(url: url)
      guard let duration = try? await asset.load(.duration), duration.seconds > 0,
        let tracks = try? await asset.loadTracks(withMediaType: .video), !tracks.isEmpty
      else { return false }
      return url.modified == modified
    }
  }
}

extension URL {
  var isFolder: Bool { (try? resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }

  fileprivate var isPlainFile: Bool { (try? resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }

  /// Every file in a dropped selection, looking inside folders. What each one is for is the agent's call.
  /// Links are skipped, since a folder from someone else could use one to pull in a file from elsewhere
  /// on this Mac.
  static func files(in urls: [URL]) -> [URL] {
    urls.flatMap { url -> [URL] in
      guard url.isFolder else { return url.isPlainFile ? [url] : [] }
      return files(in: url.children.sorted { $0.path < $1.path })
    }
  }
}
