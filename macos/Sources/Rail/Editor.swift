import SwiftUI

struct Recipe: Decodable {
  let trim: [Double]?
  let note: String?
  let layers: [RailLayer]

  var offset: Double { trim?.first ?? 0 }
  var displayedLayers: [RailLayer] {
    let end = trim?.last ?? .infinity
    return layers.compactMap { layer in
      guard layer.start < end, layer.end > offset else { return nil }
      return layer.retimed(start: max(0, layer.start - offset), end: min(layer.end, end) - offset)
    }
  }
  static func load(_ project: Project, _ movie: Movie) -> Recipe? {
    guard let version = movie.version, project.folder.containsFile(project.recipe(version)),
      let data = try? Data(contentsOf: project.recipe(version))
    else { return nil }
    return try? JSONDecoder().decode(Recipe.self, from: data)
  }
}

struct Editor: View {
  @ObservedObject var studio: Studio
  let project: Project
  @ObservedObject var accounts: AgentAccounts

  var body: some View {
    GeometryReader { bounds in
      HStack(spacing: 0) {
        ChatPane(
          project: project.folder, mentions: studio.mentions, references: $studio.references,
          modelName: accounts.summary, automaticHandoffs: accounts.automaticHandoffs,
          onSettings: { studio.sheet = .settings }, onRun: studio.runAgent,
          onBusy: { studio.chatting = $0 }, onStopChange: { studio.stopChat = $0 },
          canRun: studio.progress == nil
        )
        .id(project.id)
        .frame(width: min(485, max(364, bounds.size.width * 0.37)))
        Divider()
        VStack(spacing: 0) {
          if let movie = studio.selected {
            controls(movie)
            let recipe = Recipe.load(project, movie)
            RailViewer(
              url: movie.url, revision: movie.revision, layers: recipe?.displayedLayers ?? [],
              onReference: { studio.attach(movie, $0) },
              onTrim: studio.busy
                ? nil
                : { a, b in
                  let offset = recipe?.offset ?? 0
                  studio.edit(project, movie, ["--trim", String(a + offset), String(b + offset)])
                },
              onMove: recipe == nil || studio.busy
                ? nil
                : { id, x, y in
                  studio.edit(project, movie, ["--move", id, String(x), String(y)])
                })
          } else {
            VStack(spacing: 14) {
              Image(systemName: "film.stack").font(.system(size: 42, weight: .light))
                .foregroundStyle(Color.railAccent)
              Text("Drop footage here").font(.title2.weight(.medium))
              Text("Your first cut will appear here.").foregroundStyle(.secondary)
              Button("Choose files…") { _ = studio.receive(Studio.pickMedia()) }
                .buttonStyle(.borderedProminent).tint(.railAction).controlSize(.large).disabled(
                  studio.busy)
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
          }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
  }

  private func controls(_ movie: Movie) -> some View {
    HStack(spacing: 14) {
      Menu {
        if !project.cuts.isEmpty {
          Section("Versions") {
            ForEach(project.cuts) { choice in
              let note = Recipe.load(project, choice)?.note ?? ""
              Button(note.isEmpty ? choice.title : "\(choice.title) · \(note.prefix(64))") {
                studio.selected = choice
              }
            }
          }
        }
        if !project.unrendered.isEmpty {
          Section("Build preview") {
            ForEach(project.unrendered, id: \.self) { version in
              Button(version) {
                studio.perform("Building preview") { try await studio.preview(project, version) }
              }.disabled(studio.busy)
            }
          }
        }
        Section("Footage") {
          ForEach(project.movies.filter { $0.version == nil }) { choice in
            Button(choice.title) { studio.selected = choice }
          }
        }
      } label: {
        Label(movie.title, systemImage: movie.version == nil ? "film" : "square.stack").lineLimit(1)
      }.menuStyle(.borderlessButton).fixedSize(horizontal: false, vertical: true).frame(
        maxWidth: 255, alignment: .leading)
      Spacer()
      if !studio.busy, let version = movie.version, let recipe = Recipe.load(project, movie) {
        if studio.backup(project, version).exists {
          Button {
            studio.undo(project, version)
          } label: {
            Image(systemName: "arrow.uturn.backward")
          }.help("Swap with the previous edit")
        }
        if recipe.trim != nil {
          Button("Reset trim") { studio.edit(project, movie, ["--untrim"]) }
        }
      }
      if project.cuts.isEmpty && !project.clips.isEmpty {
        Button {
          studio.assemble(project)
        } label: {
          Label("Quick cut", systemImage: "play.rectangle.on.rectangle")
        }.disabled(studio.busy).help("Preview all clips in sequence without a model call")
      }
      Button {
        _ = studio.receive(Studio.pickMedia())
      } label: {
        Label("Add clips", systemImage: "plus")
      }.disabled(studio.busy)
      Button {
        NSWorkspace.shared.open(project.folder)
      } label: {
        Image(systemName: "folder")
      }.help("Show project in Finder")
    }.buttonStyle(.plain).padding(.horizontal, 18).frame(height: 44)
  }
}

struct Comparison: View {
  @ObservedObject var studio: Studio
  @State var path: String
  @Environment(\.openWindow) private var openWindow
  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Picker("Video", selection: $path) {
          ForEach(studio.catalog) { p in
            Section(p.title) {
              ForEach(p.movies) { m in Text("\(p.title) / \(m.title)").tag(m.id) }
            }
          }
        }.labelsHidden().frame(maxWidth: 440)
        Spacer()
        Button(studio.project.map { "Chat · \($0.title)" } ?? "All projects") {
          openWindow(id: "studio")
        }.lineLimit(1)
      }.padding(12)
      if let movie = studio.catalog.lazy.compactMap({ p in p.movies.first { $0.id == path } }).first
      {
        RailViewer(
          url: movie.url, revision: movie.revision, layers: [],
          onReference: { note in
            if studio.project == nil,
              let owner = studio.catalog.first(where: { $0.movies.contains(movie) })
            {
              studio.visit(owner.id)
            }
            studio.attach(movie, note)
            openWindow(id: "studio")
          }, onTrim: nil, onMove: nil)
      } else {
        ContentUnavailableView("Choose a video", systemImage: "film")
      }
    }.background(Color.railCanvas)
  }
}
