import Foundation

/// Converts sounds macOS can't play by itself, such as .ogg.
enum SoundPreview {
  static let cache = FileManager.default.temporaryDirectory.appending(
    path: "rail-audio-\(UUID().uuidString)")
  static func playable(_ url: URL) async throws -> URL {
    guard url.pathExtension.lowercased() == "ogg" else { return url }
    try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
    let target = cache.appending(
      path: "\(url.path.hashValue)-\(url.modified.timeIntervalSince1970).m4a")
    if !target.exists {
      let tmp = cache.appending(path: "\(UUID().uuidString).m4a")
      defer { if tmp.exists { try? FileManager.default.removeItem(at: tmp) } }
      try await Workspace.current.run([
        "ffmpeg", "-nostdin", "-v", "error", "-i", url.path, "-vn", "-c:a", "aac", tmp.path,
      ])
      if !target.exists { try FileManager.default.moveItem(at: tmp, to: target) }
    }
    return target
  }
}
