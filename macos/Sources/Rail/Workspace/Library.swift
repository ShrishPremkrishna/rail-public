import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

extension Color {
  static let railCanvas = Color(red: 0.075, green: 0.074, blue: 0.087)
  static let railPanel = Color(red: 0.113, green: 0.111, blue: 0.131)
  static let railAccent = Color(red: 0.76, green: 0.64, blue: 1)
  static let railAction = Color(red: 0.41, green: 0.25, blue: 0.73)
}

struct ProjectTile: View {
  var project: Project?
  @State private var frame: NSImage?
  @State private var hover = false
  var body: some View {
    VStack(alignment: .leading, spacing: 9) {
      ZStack {
        RoundedRectangle(cornerRadius: 13).fill(
          project == nil ? Color.railAction.opacity(hover ? 0.32 : 0.15) : Color.railPanel)
        if let project {
          if let frame {
            GeometryReader { proxy in
              Image(nsImage: frame).resizable().scaledToFill().frame(
                width: proxy.size.width, height: proxy.size.height
              ).clipped()
            }
          } else {
            Image(systemName: "film").font(.largeTitle).foregroundStyle(.secondary)
          }
          VStack {
            Spacer()
            HStack {
              Spacer()
              if !project.cuts.isEmpty {
                Text("\(project.cuts.count) cut\(project.cuts.count == 1 ? "" : "s")")
                  .font(.caption.weight(.medium)).padding(.horizontal, 8).padding(.vertical, 4)
                  .background(.black.opacity(0.66), in: Capsule())
              }
            }
          }.padding(10)
        } else {
          VStack(spacing: 10) {
            Image(systemName: "plus").font(.system(size: 26, weight: .light))
            Text("New project").font(.system(size: 15, weight: .medium))
          }.foregroundStyle(Color.railAccent)
        }
      }
      .aspectRatio(1.56, contentMode: .fit)
      .clipShape(RoundedRectangle(cornerRadius: 13))
      .overlay(
        RoundedRectangle(cornerRadius: 13).stroke(
          Color.railAccent.opacity(hover ? 0.9 : project == nil ? 0.48 : 0.08),
          style: StrokeStyle(lineWidth: 1, dash: project == nil ? [5, 4] : [])))
      if let project {
        Text(project.title).font(.system(size: 15, weight: .medium)).lineLimit(1)
        Text(
          "\(project.clips.count) clip\(project.clips.count == 1 ? "" : "s")  ·  \(project.modified.formatted(date: .abbreviated, time: .omitted))"
        )
        .font(.callout).foregroundStyle(.secondary)
      } else {
        Text("Drop clips here to start").foregroundStyle(.secondary).font(.callout)
      }
    }
    .onHover { hover = $0 }
    .task(id: project?.first) {
      frame = nil
      guard let url = project?.first?.url else { return }
      let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
      generator.appliesPreferredTrackTransform = true
      generator.maximumSize = CGSize(width: 640, height: 800)
      if let result = try? await generator.image(at: CMTime(seconds: 0.2, preferredTimescale: 600)),
        !Task.isCancelled
      {
        frame = NSImage(cgImage: result.image, size: .zero)
      }
    }
  }
}

struct Library: View {
  @ObservedObject var studio: Studio
  @State private var query = ""
  @State private var renaming: Project?
  @State private var newTitle = ""
  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 24) {
        HStack(spacing: 16) {
          Text("Projects").font(.system(size: 30, weight: .semibold))
          Spacer()
          if studio.catalog.count > 4 {
            TextField("Search projects", text: $query).textFieldStyle(.roundedBorder).frame(
              width: 200)
          }
          Button {
            studio.importProject()
          } label: {
            Label("Import project", systemImage: "folder.badge.plus")
          }.buttonStyle(.plain).foregroundStyle(.secondary).disabled(studio.busy)
        }
        LazyVGrid(
          columns: [GridItem(.adaptive(minimum: 232, maximum: 340), spacing: 20, alignment: .top)],
          alignment: .leading, spacing: 28
        ) {
          Button {
            studio.newProject([])
          } label: {
            ProjectTile()
          }.buttonStyle(.plain).disabled(studio.busy)
          ForEach(
            studio.catalog.filter {
              query.isEmpty || $0.title.localizedCaseInsensitiveContains(query)
            }
          ) { project in
            Button {
              studio.visit(project.id)
            } label: {
              ProjectTile(project: project)
            }
            .buttonStyle(.plain).contextMenu {
              Button("Show in Finder") { NSWorkspace.shared.open(project.folder) }
            }
          }
        }
      }.padding(.horizontal, 40).padding(.vertical, 34)
    }.alert(
      "Rename project",
      isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }),
      presenting: renaming
    ) { project in
      TextField("Project name", text: $newTitle)
      Button("Cancel", role: .cancel) {}
      Button("Rename") {
        do {
          try project.rename(newTitle)
          studio.refresh()
        } catch { studio.failure = error.localizedDescription }
      }
    }
  }
}

struct Creation: View {
  @ObservedObject var studio: Studio
  @State private var name = ""
  @FocusState private var focused: Bool
  var slug: String { Workspace.slug(name) }
  var taken: Bool { !slug.isEmpty && studio.space.projects.appending(path: slug).exists }
  var body: some View {
    VStack(alignment: .leading, spacing: 20) {
      Text("New project").font(.title2.bold())
      TextField("Project name", text: $name).textFieldStyle(.roundedBorder).controlSize(.large)
        .focused($focused)
      if taken { Text("That project already exists.").foregroundStyle(.orange) }
      Button {
        studio.pending += Studio.pickMedia()
      } label: {
        VStack(spacing: 9) {
          Image(systemName: "film.stack").font(.title2)
          Text(
            studio.pending.isEmpty
              ? "Drop clips or choose files" : "\(studio.pending.count) selected · Add files")
        }.frame(maxWidth: .infinity).padding(27).background(
          Color.railAction.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
      }.buttonStyle(.plain).foregroundStyle(Color.railAccent)
        .dropDestination(for: URL.self) { files, _ in
          studio.pending += files.filter { $0.isMovie || $0.isPhoto }
          return true
        }
      HStack {
        Button("Cancel") { studio.sheet = nil }.keyboardShortcut(.cancelAction)
        Spacer()
        Button("Create project") { studio.create(slug, title: name) }
          .buttonStyle(.borderedProminent).tint(Color.railAction).keyboardShortcut(.defaultAction)
          .disabled(slug.isEmpty || taken)
      }
    }.padding(26).frame(width: 420).onAppear {
      name = studio.pending.first?.deletingPathExtension().lastPathComponent ?? ""
      focused = true
    }
  }
}
