import SwiftUI

extension Studio {
  func assemble(_ project: Project) {
    perform("Building quick cut") { [self] in
      let version = project.nextVersion
      try await revise(project, version) {
        try await self.space.run("studio", ["init", project.folder.path, version])
      }
    }
  }
  private func editable(_ project: Project, _ movie: Movie) -> String? {
    guard let version = movie.version, project.recipe(version).exists else { return nil }
    return version
  }
  private func initialize(_ project: Project, _ movie: Movie, _ name: String) async throws {
    let src = String(movie.url.path.dropFirst(project.folder.path.count + 1))
    try await space.run("studio", ["init", project.folder.path, name, "--clip", src])
  }
  func edit(_ project: Project, _ movie: Movie, _ arguments: [String]) {
    perform("Updating preview") { [self] in
      let existing = editable(project, movie)
      let version = existing ?? project.nextVersion
      try await revise(project, version) {
        if existing == nil { try await self.initialize(project, movie, version) }
        try await self.space.run("studio", ["edit", project.folder.path, version] + arguments)
      }
    }
  }
  func backup(_ project: Project, _ version: String) -> URL {
    project.folder.appending(path: "versions/.previous/\(version).json")
  }
  func undo(_ project: Project, _ version: String) {
    perform("Restoring previous edit") { [self] in
      let data = try Data(contentsOf: backup(project, version))
      try await revise(project, version) {
        try data.write(to: project.recipe(version), options: .atomic)
      }
    }
  }
  func revise(_ project: Project, _ version: String, _ save: () async throws -> Void) async throws {
    let file = project.recipe(version)
    guard project.folder.containsFile(file) else { throw StudioError("Invalid recipe path.") }
    let original = file.exists ? try Data(contentsOf: file) : nil
    if let original {
      let prior = backup(project, version)
      guard project.folder.containsFile(prior) else {
        throw StudioError("Invalid backup location.")
      }
      try FileManager.default.createDirectory(
        at: prior.deletingLastPathComponent(), withIntermediateDirectories: true)
      try original.write(to: prior, options: .atomic)
    }
    try await save()
    let staged = try Data(contentsOf: file)
    do {
      try await preview(project, version)
    } catch {
      // Don't revert an independent edit made by a headless agent during a render.
      if (try? Data(contentsOf: file)) == staged {
        if let original {
          try original.write(to: file, options: .atomic)
        } else {
          try FileManager.default.removeItem(at: file)
        }
      }
      throw error
    }
  }
  func preview(_ project: Project, _ version: String) async throws {
    try await space.run("studio", ["render", project.folder.path, version, "--preview"])
    refresh()
    guard
      let movie = catalog.first(where: { $0.id == project.id })?.movies.first(where: {
        $0.url == project.preview(version)
      })
    else {
      throw StudioError("The renderer did not produce a preview.")
    }
    if self.project?.id == project.id { selected = movie }
  }
  func export(_ preset: String, _ format: String) {
    guard let project, let selected else { return }
    sheet = nil
    perform("Rendering full quality · \(format.uppercased())") { [self] in
      let existing = editable(project, selected)
      let version = existing ?? project.nextVersion
      if existing == nil { try await initialize(project, selected, version) }
      let folder = project.folder.appending(path: "renders")
      guard project.folder.containsFile(folder) else {
        throw StudioError("Invalid renders folder.")
      }
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      let base = "\(project.id)-\(version)-\(preset)"
      var destination = folder.appending(path: "\(base).\(format)")
      var i = 1
      while destination.exists {
        i += 1
        destination = folder.appending(path: "\(base)-\(i).\(format)")
      }
      try await space.run(
        "studio",
        [
          "render", project.folder.path, version, "--preset", preset, "--format", format,
          "--output", destination.path,
        ])
      exported = destination
      try project.recordExport(destination, version: version, preset: preset)
    }
  }
}

struct ExportPanel: View {
  @ObservedObject var studio: Studio
  @State private var preset = "instagram"
  @State private var format = "mp4"
  var body: some View {
    VStack(alignment: .leading, spacing: 19) {
      Text("Export video").font(.title2.bold())
      Text(studio.selected?.title ?? "").foregroundStyle(.secondary).lineLimit(1)
      Picker("Destination", selection: $preset) {
        Text("Instagram Reels").tag("instagram")
        Text("TikTok").tag("tiktok")
        Text("YouTube Shorts").tag("youtube")
      }.pickerStyle(.segmented).labelsHidden()
      Picker("Container", selection: $format) {
        Text("MP4").tag("mp4")
        Text("MOV").tag("mov")
      }.pickerStyle(.segmented)
      Text("Full quality  ·  9∶16  ·  H.264 + AAC").font(.callout).foregroundStyle(.secondary)
      HStack {
        Button("Cancel") { studio.sheet = nil }.keyboardShortcut(.cancelAction)
        Spacer()
        Button("Export to renders") { studio.export(preset, format) }
          .buttonStyle(.borderedProminent).tint(.railAction).keyboardShortcut(.defaultAction)
      }
    }.padding(24).frame(width: 430)
  }
}

extension Project {
  func recordExport(_ url: URL, version: String, preset: String) throws {
    let file = folder.appending(path: "project.json")
    guard
      var manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: file))
        as? [String: Any]
    else {
      throw StudioError("The movie was exported but project.json could not be read.")
    }
    var renders = manifest["renders"] as? [Any] ?? []
    renders.append([
      "file": "renders/" + url.lastPathComponent,
      "date": String(Date().formatted(Date.ISO8601FormatStyle(timeZone: .current)).prefix(10)),
      "note": "\(preset) export of \(version)", "version": version,
    ])
    manifest["renders"] = renders
    try JSONSerialization.data(
      withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    ).write(to: file, options: .atomic)
  }
}
