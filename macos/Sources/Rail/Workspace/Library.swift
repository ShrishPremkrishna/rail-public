import SwiftUI

extension Color {
  static let railCanvas = Color(red: 0.075, green: 0.074, blue: 0.087)
  static let railPanel = Color(red: 0.113, green: 0.111, blue: 0.131)
  static let railAccent = Color(red: 0.76, green: 0.64, blue: 1)
  static let railAction = Color(red: 0.41, green: 0.25, blue: 0.73)
}

/// A movie's first moments, filling whatever space it gets.
struct Poster: View {
  let url: URL?
  /// Changes when the file does.
  var revision: Date?
  @State private var image: CGImage?

  var body: some View {
    Color.railPanel
      .overlay {
        if let image {
          Image(decorative: image, scale: 2).resizable().scaledToFill()
        } else {
          Image(systemName: url.map { MentionKind(path: $0.path).symbol } ?? "film").foregroundStyle(.tertiary)
        }
      }
      .clipped()
      .task(id: [url.map(AnyHashable.init), revision.map(AnyHashable.init)]) {
        guard let url, url.isPhoto || url.isMovie else { return }
        image = await url.isPhoto ? Thumbnails.image(url) : Thumbnails.poster(url)
      }
  }
}

/// Every project, newest first.
struct Library: View {
  @ObservedObject var studio: Studio
  @State private var query = ""
  @State private var renaming: Project?
  @State private var removing: Project?
  @State private var title = ""

  private var matches: [Project] {
    studio.projects.filter { query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) }
  }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 24) {
        HStack(spacing: 16) {
          Text("Projects").font(.system(size: 30, weight: .semibold))
          Spacer()
          if studio.projects.count > 8 {
            TextField("Search", text: $query).textFieldStyle(.roundedBorder).frame(width: 200)
          }
        }
        AgentNotice(accounts: studio.accounts, new: studio.projects.isEmpty)
        LazyVGrid(
          columns: [GridItem(.adaptive(minimum: 232, maximum: 340), spacing: 20, alignment: .top)],
          alignment: .leading, spacing: 28
        ) {
          if query.isEmpty { NewProjectTile { studio.create() } }
          ForEach(matches) { project in
            ProjectTile(
              project: project, working: studio.isWorking(project), asking: studio.isAsking(project),
              new: project.cuts.filter { studio.unseen.contains($0.id) }.count
            ) {
              studio.open(project.id)
            }
            .contextMenu {
              Button("Rename…") {
                title = project.title
                renaming = project
              }
              Button("Show in Finder") { NSWorkspace.shared.open(project.folder) }
              Divider()
              Button("Move to Trash…") { removing = project }
            }
          }
        }
      }
      .padding(.horizontal, 40).padding(.vertical, 34)
    }
    .alert(
      "Rename project",
      isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }),
      presenting: renaming
    ) { project in
      TextField("Title", text: $title)
      Button("Cancel", role: .cancel) {}
      Button("Rename") { studio.rename(project, to: title) }
    }
    .confirmationDialog(
      "Move “\(removing?.title ?? "")” to the Trash?",
      isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
      presenting: removing
    ) { project in
      Button("Move to Trash", role: .destructive) { studio.trash(project) }
    } message: { _ in
      Text("This includes its footage, cuts and chats. You can put it back from the Trash.")
    }
  }
}

private struct NewProjectTile: View {
  let action: () -> Void
  @State private var hover = false

  var body: some View {
    Button(action: action) {
      VStack(alignment: .leading, spacing: 9) {
        VStack(spacing: 10) {
          Image(systemName: "plus").font(.system(size: 26, weight: .light))
          Text("New project").font(.system(size: 15, weight: .medium))
        }
        .foregroundStyle(Color.railAccent)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.railAction.opacity(hover ? 0.32 : 0.15))
        .aspectRatio(1.56, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 13))
        .overlay(
          RoundedRectangle(cornerRadius: 13).strokeBorder(
            Color.railAccent.opacity(hover ? 0.9 : 0.48), style: StrokeStyle(lineWidth: 1, dash: [5, 4])))
        Text("Or drop your footage anywhere").font(.callout).foregroundStyle(.secondary)
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { hover = $0 }
  }
}

private struct ProjectTile: View {
  let project: Project
  let working: Bool
  let asking: Bool
  let new: Int
  let action: () -> Void
  @State private var hover = false

  var body: some View {
    Button(action: action) {
      VStack(alignment: .leading, spacing: 9) {
        Poster(url: project.first?.url ?? project.photos.first, revision: project.first?.modified)
          .aspectRatio(1.56, contentMode: .fit)
          .overlay(alignment: .bottomTrailing) { badge.padding(10) }
          .clipShape(RoundedRectangle(cornerRadius: 13))
          .overlay(
            RoundedRectangle(cornerRadius: 13).strokeBorder(
              Color.railAccent.opacity(hover || working ? 0.9 : 0.08)))
        VStack(alignment: .leading, spacing: 3) {
          Text(project.title).font(.system(size: 15, weight: .medium)).lineLimit(1)
          Text(summary).font(.callout).foregroundStyle(.secondary).lineLimit(1)
        }
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { hover = $0 }
  }

  @ViewBuilder private var badge: some View {
    if asking {
      Label("Needs you", systemImage: "hand.raised.fill").foregroundStyle(Color.railAccent).modifier(Badge())
    } else if working {
      HStack(spacing: 6) {
        PulseDot()
        Text("Working")
      }.modifier(Badge())
    } else if new > 0 {
      Text("\(new) new").modifier(Badge())
    }
  }

  private var summary: String {
    let (cuts, clips) = (project.cuts.count, project.footage.count)
    let files = project.photos.count + project.sounds.count + project.others.count
    let count = [(cuts, "cut"), (clips, "clip"), (files, "file")].first { $0.0 > 0 }
      .map { "\($0.0) \($0.1)\($0.0 == 1 ? "" : "s")" } ?? "Empty"
    return count + "  ·  " + project.modified.formatted(date: .abbreviated, time: .omitted)
  }
}

private struct Badge: ViewModifier {
  func body(content: Content) -> some View {
    content.font(.caption.weight(.medium)).padding(.horizontal, 9).padding(.vertical, 5)
      .background(.black.opacity(0.7), in: Capsule())
  }
}

struct PulseDot: View {
  var size: CGFloat = 6
  @State private var dim = false

  var body: some View {
    Circle()
      .fill(Color.railAccent)
      .frame(width: size, height: size)
      .opacity(dim ? 0.3 : 1)
      .animation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true), value: dim)
      .onAppear { dim = true }
  }
}
