import SwiftUI

/// One project: the conversation on the left, the movies on the right.
struct Editor: View {
  @ObservedObject var studio: Studio
  let project: Project

  var body: some View {
    GeometryReader { bounds in
      HStack(spacing: 0) {
        ChatPane(
          store: studio.chats(project), accounts: studio.accounts, project: project,
          root: studio.space.root, mentions: studio.mentions, screen: { studio.screen },
          onSettings: { studio.showingSettings = true }
        )
        .id(project.id)
        .frame(width: min(485, max(364, bounds.size.width * 0.37)))
        Divider()
        VStack(spacing: 0) {
          if !project.isEmpty {
            Shelf(studio: studio, project: project)
            Divider().opacity(0.5)
          }
          if studio.selected == nil { empty } else { players }
        }
      }
    }
  }

  private var empty: some View {
    VStack(spacing: 14) {
      Image(systemName: "film.stack").font(.system(size: 42, weight: .light))
        .foregroundStyle(Color.railAccent)
      Text(project.isEmpty ? "Drop your footage here" : "Nothing to play yet").font(.title2.weight(.medium))
      Text(
        project.isEmpty
          ? "Videos, photos, music, whole folders. Then say what you want."
          : "The first cut opens here. You can still drop in more.")
        .foregroundStyle(.secondary)
      Button("Choose files…") { studio.receive(Studio.pickFiles()) }
        .buttonStyle(.borderedProminent).tint(.railAction).controlSize(.large)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  /// The left player stays in place when comparing starts or ends, so it keeps its position.
  private var players: some View {
    HStack(spacing: 0) {
      if let movie = studio.selected {
        MoviePane(studio: studio, project: project, movie: movie, model: studio.viewer) {
          studio.show($0)
        }
      }
      if let movie = studio.compared {
        Divider()
        MoviePane(studio: studio, project: project, movie: movie, model: studio.second) {
          studio.compared = $0
        }
        .modifier(PlayTogether(first: studio.viewer, second: studio.second))
      }
    }
    .overlay(alignment: .top) { arrival }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  /// A finished cut announces itself but never takes over the player.
  @ViewBuilder private var arrival: some View {
    if let new = project.cuts.first(where: { studio.unseen.contains($0.id) }) {
      Button {
        studio.show(new)
      } label: {
        HStack(spacing: 8) {
          Image(systemName: "sparkles").foregroundStyle(Color.railAccent)
          Text("New cut: \(new.title)").lineLimit(1).truncationMode(.middle)
          Text("Watch").fontWeight(.semibold).foregroundStyle(Color.railAccent)
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(.thickMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(Color.railAccent.opacity(0.4)))
      }
      .buttonStyle(.plain)
      .frame(maxWidth: 420).padding(.top, 48)
      .transition(.move(edge: .top).combined(with: .opacity))
    }
  }
}

/// Links both players once they are ready.
private struct PlayTogether: ViewModifier {
  @ObservedObject var first: ViewerModel
  @ObservedObject var second: ViewerModel

  func body(content: Content) -> some View {
    content.task(id: first.isReady && second.isReady) {
      if first.isReady, second.isReady, !second.linked { second.link(to: first) }
    }
  }
}

/// A player with its name and the choice it offers.
private struct MoviePane: View {
  @ObservedObject var studio: Studio
  let project: Project
  let movie: Movie
  let model: ViewerModel
  let onSwitch: (Movie) -> Void

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 10) {
        if studio.compared == nil {
          Text(movie.title).fontWeight(.medium).lineLimit(1)
        } else {
          Menu(movie.title) {
            ForEach(project.movies) { item in Button(item.title) { onSwitch(item) } }
          }
          .menuStyle(.borderlessButton).fixedSize()
        }
        Spacer(minLength: 8)
        if movie.kind == .cut {
          let chosen = project.chosen?.id == movie.id
          Button {
            studio.choose(chosen ? nil : movie)
          } label: {
            Label(chosen ? "Your pick" : "Pick this cut", systemImage: chosen ? "star.fill" : "star")
          }
          .foregroundStyle(chosen ? Color.railAccent : Color.secondary)
          .help(chosen ? "Stop using this as your pick" : "Tell the agent this is the one")
        }
      }
      .buttonStyle(.plain).font(.callout)
      .padding(.horizontal, 16).frame(height: 38)
      RailViewer(url: movie.url, revision: movie.modified, model: model) {
        studio.point($0, in: movie)
      }
    }
  }
}

/// Everything in the project as pictures: cuts first, then exports, then what the creator brought.
private struct Shelf: View {
  @ObservedObject var studio: Studio
  let project: Project

  var body: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(alignment: .top, spacing: 22) {
        group("Cuts", project.cuts)
        group("Exports", project.exports)
        group("Footage", project.footage)
        group("Photos", project.photos)
        group("Sounds", project.sounds)
        group("Files", project.others)
        VStack(alignment: .leading, spacing: 7) {
          Text(" ").font(.caption)
          Button {
            studio.receive(Studio.pickFiles())
          } label: {
            Image(systemName: "plus").frame(width: 56, height: 52)
              .background(Color.railPanel, in: RoundedRectangle(cornerRadius: 6))
              .contentShape(Rectangle())
          }
          .buttonStyle(.plain).foregroundStyle(.secondary)
          .accessibilityLabel("Add footage").help("Add footage")
        }
      }
      .padding(.horizontal, 16).padding(.vertical, 10)
    }
    .frame(height: 112)
  }

  @ViewBuilder private func group(_ name: String, _ movies: [Movie]) -> some View {
    section(name, movies) { movie in
      let current = movie.id == studio.selected?.id
      tile(movie.url, movie.title, revision: movie.modified, current: current) {
        studio.show(movie)
      }
      .overlay(alignment: .topTrailing) {
        if studio.unseen.contains(movie.id) {
          Circle().fill(Color.railAccent).frame(width: 8, height: 8).padding(5)
        } else if project.chosen?.id == movie.id {
          Image(systemName: "star.fill").font(.system(size: 9)).foregroundStyle(Color.railAccent)
            .padding(4).background(.black.opacity(0.6), in: Circle()).padding(3)
        }
      }
      .contextMenu {
        if !current { Button("Compare with this") { studio.compared = movie } }
        actions(movie.url)
      }
    }
  }

  /// These have nothing to play here, so a click adds them to the message.
  @ViewBuilder private func group(_ name: String, _ files: [URL]) -> some View {
    section(name, files.map(File.init)) { file in
      tile(file.id, name == "Files" ? file.id.lastPathComponent : file.id.deletingPathExtension().lastPathComponent) { addToChat(file.id) }
        .help("Add to your message")
        .contextMenu { actions(file.id) }
    }
  }

  private struct File: Identifiable { let id: URL }

  @ViewBuilder private func section<Item: Identifiable>(
    _ name: String, _ items: [Item], @ViewBuilder tile: @escaping (Item) -> some View
  ) -> some View {
    if !items.isEmpty {
      VStack(alignment: .leading, spacing: 7) {
        Text(name).font(.caption).foregroundStyle(.secondary)
        LazyHStack(alignment: .top, spacing: 8) { ForEach(items) { tile($0) } }
      }
    }
  }

  private func tile(
    _ url: URL, _ title: String, revision: Date? = nil, current: Bool = false, action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      VStack(alignment: .leading, spacing: 4) {
        Poster(url: url, revision: revision).frame(width: 92, height: 52)
          .clipShape(RoundedRectangle(cornerRadius: 6))
          .overlay(
            RoundedRectangle(cornerRadius: 6).strokeBorder(
              current ? Color.railAccent : Color.white.opacity(0.08), lineWidth: current ? 2 : 1))
        Text(title).font(.caption2).lineLimit(1).truncationMode(.middle)
          .foregroundStyle(current ? Color.primary : Color.secondary)
          .frame(width: 92, alignment: .leading)
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .draggable(url)
  }

  @ViewBuilder private func actions(_ url: URL) -> some View {
    Button("Add to your message") { addToChat(url) }
    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    Divider()
    Button("Move to Trash") { studio.trash(url, in: project) }
  }

  private func addToChat(_ url: URL) {
    studio.chats(project).point(at: Reference(path: project.path(url), detail: ""))
  }
}
