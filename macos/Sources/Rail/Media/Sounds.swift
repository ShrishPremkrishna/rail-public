import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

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
      try await Workspace.current.command([
        "ffmpeg", "-nostdin", "-v", "error", "-i", url.path, "-vn", "-c:a", "aac", tmp.path,
      ])
      if !target.exists { try FileManager.default.moveItem(at: tmp, to: target) }
    }
    return target
  }
}

struct SoundLibrary: View {
  @ObservedObject var studio: Studio
  @State private var category = "music"
  @State private var search = ""
  @State private var player: AVAudioPlayer?
  @State private var playing: URL?
  @State private var error: String?
  @State private var task: Task<Void, Never>?
  var matches: [URL] {
    studio.sounds.filter { url in
      studio.space.relative(url).hasPrefix(category + "/")
        && (search.isEmpty || url.lastPathComponent.localizedCaseInsensitiveContains(search))
    }
  }
  var body: some View {
    VStack(spacing: 15) {
      HStack {
        Text("Sounds").font(.title2.bold())
        Spacer()
        Picker("Library", selection: $category) {
          Text("Music").tag("music")
          Text("Effects").tag("sfx")
        }.labelsHidden().pickerStyle(.segmented).frame(width: 180)
      }
      TextField("Search sounds", text: $search).textFieldStyle(.roundedBorder)
      if let error { Text(error).foregroundStyle(.orange) }
      ScrollView {
        LazyVStack(spacing: 2) {
          ForEach(matches, id: \.self) { url in
            HStack(spacing: 14) {
              Button {
                play(url)
              } label: {
                Image(systemName: playing == url ? "stop.circle.fill" : "play.circle.fill")
                  .font(.title2).foregroundStyle(Color.railAccent)
              }.buttonStyle(.plain).help("Preview sound")
              Text(url.deletingPathExtension().lastPathComponent).lineLimit(1)
              Spacer()
              let path = studio.space.relative(url)
              Text(
                path.contains("/imports/")
                  ? "Imported"
                  : category == "music"
                    ? "CC BY" : path.hasPrefix("sfx/meme/") ? "Check rights" : "CC0"
              )
              .font(.caption).foregroundStyle(.secondary)
              if studio.project != nil {
                Button("Add to chat") {
                  if !studio.references.contains(path) { studio.references.append(path) }
                  studio.sheet = nil
                }
              }
            }.padding(.horizontal, 12).frame(height: 44).background(
              Color.railPanel, in: RoundedRectangle(cornerRadius: 6))
          }
          if matches.isEmpty { Text("No matching sounds").padding(36).foregroundStyle(.secondary) }
        }
      }
      HStack {
        Button("Import \(category == "music" ? "music" : "effects")…") { importFiles() }.disabled(
          studio.busy)
        Spacer()
        Button("Done") { studio.sheet = nil }.keyboardShortcut(.defaultAction)
      }
    }.padding(20).frame(width: 540, height: 530)
      .onChange(of: category) {
        stop()
        search = ""
      }
      .onDisappear { stop() }
  }
  private func stop() {
    task?.cancel()
    player?.stop()
    player = nil
    playing = nil
  }
  private func play(_ url: URL) {
    let same = playing == url
    stop()
    guard !same else { return }
    playing = url
    error = nil
    task = Task {
      do {
        let playable = try await SoundPreview.playable(url)
        try Task.checkCancellation()
        let audio = try AVAudioPlayer(contentsOf: playable)
        player = audio
        guard audio.play() else { throw StudioError("This sound could not be played.") }
        try await Task.sleep(for: .seconds(audio.duration))
        stop()
      } catch is CancellationError {} catch {
        if !Task.isCancelled {
          self.error = error.localizedDescription
          stop()
        }
      }
    }
  }
  private func importFiles() {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.audio] + [UTType(filenameExtension: "ogg")].compactMap { $0 }
    panel.allowsMultipleSelection = true
    guard panel.runModal() == .OK else { return }
    do {
      let folder = studio.space.root.appending(path: "\(category)/imports")
      guard studio.space.root.containsFile(folder) else {
        throw StudioError("Invalid library folder.")
      }
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      defer { studio.refresh() }
      for source in panel.urls {
        guard source.isSound else {
          throw StudioError("Unsupported audio file \(source.lastPathComponent)")
        }
        try FileManager.default.copyItem(
          at: source, to: folder.appending(path: source.lastPathComponent))
      }
      search = ""
      error = nil
    } catch { self.error = error.localizedDescription }
  }
}
