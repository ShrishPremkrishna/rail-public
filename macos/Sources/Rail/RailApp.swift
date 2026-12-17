import SwiftUI

@main enum Main {
  /// `--setup` prepares the Rail folder without opening a window and prints where it is, for the `rail` command.
  static func main() {
    guard CommandLine.arguments.contains("--setup") else { return RailApp.main() }
    do {
      let found = Workspace.found
      if found == nil, let gone = Workspace.recorded() {
        throw StudioError("Rail's folder isn't at \(gone.path) any more. Open Rail to say where it is.")
      }
      let space = found ?? .current
      // `rail doctor` lists any files an upgrade left alone.
      try space.prepare(seed: Workspace.seed)
      if found == nil { try space.remember() }
      print(space.root.path)
    } catch {
      FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
      exit(1)
    }
  }
}

struct RailApp: App {
  @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

  var body: some Scene {
    Window("Rail", id: "studio") {
      Front(app: delegate).frame(minWidth: 960, minHeight: 630)
    }
    .defaultSize(width: 1280, height: 820)
    .windowStyle(.hiddenTitleBar)
    .commands {
      // macOS drops a menu that is empty at launch for good, so items wait greyed out instead.
      CommandGroup(replacing: .newItem) {
        OnceReady(app: delegate) {
          Button("New Project") {
            delegate.studio?.open(nil)
            delegate.studio?.create()
          }.keyboardShortcut("n")
          Button("Add Footage…") { delegate.studio?.receive(Studio.pickFiles()) }.keyboardShortcut("o")
        }
        Divider()
        ExportMenu(app: delegate)
      }
      CommandGroup(replacing: .help) {
        OnceReady(app: delegate) { Button("Report a Problem…") { delegate.studio?.showingReport = true } }
        if let credits = Workspace.credits { Button("Credits and Licenses") { NSWorkspace.shared.open(credits) } }
      }
      CommandGroup(replacing: .appSettings) {
        OnceReady(app: delegate) {
          Button("Settings…") { delegate.studio?.showingSettings = true }.keyboardShortcut(",")
        }
      }
    }
  }
}

/// The window: the projects, or the welcome until there is somewhere to keep them.
private struct Front: View {
  @ObservedObject var app: AppDelegate

  var body: some View {
    if let studio = app.studio {
      Desk(studio: studio)
        .onAppear { studio.observe() }
        .task { await studio.accounts.refresh() }
    } else {
      Welcome(problem: app.problem) { app.start(in: $0) }
    }
  }
}

/// Menu items that need somewhere to work.
private struct OnceReady<Items: View>: View {
  @ObservedObject var app: AppDelegate
  @ViewBuilder let items: Items

  var body: some View { items.disabled(app.studio == nil) }
}

private struct ExportMenu: View {
  @ObservedObject var app: AppDelegate

  var body: some View {
    if let studio = app.studio { Ready(studio: studio) } else { Button("Export") {}.disabled(true) }
  }

  private struct Ready: View {
    @ObservedObject var studio: Studio

    var body: some View {
      Menu("Export") { ExportButtons(studio: studio) }.disabled(studio.exportable == nil)
    }
  }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, ObservableObject {
  /// Nil until Rail has a folder to work in.
  @Published private(set) var studio = Workspace.found.map { Studio(space: $0) }
  @Published private(set) var problem: String?
  /// Files that arrived before there was anywhere to put them.
  private var waiting: [URL] = []

  func start(in folder: URL) {
    let studio = Studio(space: Workspace(root: folder))
    problem = studio.failure
    guard problem == nil else { return }
    do { try studio.space.remember() } catch {
      problem = error.localizedDescription
      return
    }
    self.studio = studio
    if !waiting.isEmpty { studio.receive(waiting) }
    waiting = []
  }

  /// Footage dropped on the Dock icon, or opened with Rail from Finder.
  func application(_ application: NSApplication, open urls: [URL]) {
    if let studio { studio.receive(urls) } else { waiting += urls }
  }

  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    guard studio?.isBusy == true else { return .terminateNow }
    let alert = NSAlert()
    alert.messageText = "Rail is still working"
    alert.informativeText = "Quitting stops it. You can pick the chat back up later."
    alert.addButton(withTitle: "Keep working")
    alert.addButton(withTitle: "Quit anyway")
    return alert.runModal() == .alertSecondButtonReturn ? .terminateNow : .terminateCancel
  }

  func applicationWillTerminate(_ notification: Notification) {
    studio?.close()
    AgentChild.terminateAll()
    try? FileManager.default.removeItem(at: SoundPreview.cache)
  }
}

struct Desk: View {
  @ObservedObject var studio: Studio
  @State private var targeted = false
  @State private var renaming = false
  @State private var title = ""

  var body: some View {
    VStack(spacing: 0) {
      header
      Divider()
      if let project = studio.project {
        Editor(studio: studio, project: project)
      } else {
        Library(studio: studio)
      }
    }
    // The header shares its row with the window's own buttons.
    .ignoresSafeArea(.container, edges: .top)
    .background(Color.railCanvas.ignoresSafeArea())
    .overlay {
      if targeted {
        RoundedRectangle(cornerRadius: 12).strokeBorder(Color.railAccent, lineWidth: 3).padding(4)
          .allowsHitTesting(false)
      }
    }
    .overlay(alignment: .bottomTrailing) {
      // Clear of the player's controls.
      status.padding(18).padding(.bottom, studio.selected == nil ? 0 : 92)
    }
    .dropDestination(for: URL.self) { urls, _ in
      studio.receive(urls)
    } isTargeted: {
      targeted = $0
    }
    .preferredColorScheme(.dark).tint(.railAccent)
    .sheet(isPresented: $studio.showingSettings) {
      SettingsView(
        accounts: studio.accounts, root: studio.space.root, kept: studio.keptFiles,
        onReport: {
          studio.showingSettings = false
          studio.showingReport = true
        },
        onDone: { studio.showingSettings = false })
    }
    .sheet(isPresented: $studio.showingReport) { ReportView(studio: studio) { studio.showingReport = false } }
    .sheet(isPresented: $studio.showingPreferences) {
      PreferencesView(preferences: studio.preferences, project: studio.project?.title) {
        studio.showingPreferences = false
      }
    }
    .alert(
      "Rail",
      isPresented: Binding(get: { studio.failure != nil }, set: { if !$0 { studio.failure = nil } })
    ) {
      Button("OK") {}
    } message: {
      Text(studio.failure ?? "")
    }
    .alert("Rename project", isPresented: $renaming, presenting: studio.project) { project in
      TextField("Title", text: $title)
      Button("Cancel", role: .cancel) {}
      Button("Rename") { studio.rename(project, to: title) }
    }
  }

  private var header: some View {
    HStack(spacing: 14) {
      if let project = studio.project {
        Button {
          studio.open(nil)
        } label: {
          Label("Projects", systemImage: "chevron.left")
        }
        .keyboardShortcut("[", modifiers: .command).foregroundStyle(.secondary)
        Divider().frame(height: 18)
        Button {
          title = project.title
          renaming = true
        } label: {
          Text(project.title).fontWeight(.semibold).lineLimit(1)
        }
        .help("Rename")
      } else {
        Text("Rail").font(.system(size: 17, weight: .bold, design: .rounded))
      }
      Spacer()
      if let project = studio.project {
        if project.movies.count > 1 {
          Button {
            studio.toggleCompare()
          } label: {
            Label("Compare", systemImage: "rectangle.split.2x1")
          }
          .foregroundStyle(studio.compared == nil ? Color.primary : Color.railAccent)
          .keyboardShortcut("d").help("Watch two side by side")
        }
        Button {
          NSWorkspace.shared.open(project.folder)
        } label: {
          Image(systemName: "folder")
        }
        .accessibilityLabel("Show project in Finder").help("Show project in Finder")
      }
      Button {
        studio.showingPreferences = true
      } label: {
        let count = studio.preferences.summary.count
        Label(count == 0 ? "Preferences" : "Preferences · \(count)", systemImage: "heart.text.square")
      }
      .help("What your agents follow about how you like your videos")
      Button {
        studio.showingSettings = true
      } label: {
        Image(systemName: "gearshape")
      }
      .accessibilityLabel("Settings").help("Settings")
      if let movie = studio.exportable {
        Menu {
          Section(movie.title) { ExportButtons(studio: studio) }
        } label: {
          Label("Export", systemImage: "square.and.arrow.up").fontWeight(.medium)
        }
        .menuStyle(.button).buttonStyle(.borderedProminent).tint(.railAction).fixedSize()
      }
    }
    .buttonStyle(.plain)
    // Room for the window's own buttons.
    .padding(.leading, 84).padding(.trailing, 18).frame(height: 38)
  }

  private var status: some View {
    VStack(alignment: .trailing, spacing: 8) {
      ForEach(studio.jobs) { job in
        HStack(spacing: 12) {
          ProgressView().controlSize(.small)
          Text(job.label).lineLimit(1)
          Button("Stop") { job.task?.cancel() }.foregroundStyle(Color.railAccent)
        }.modifier(Pill())
      }
      if let url = studio.exported {
        HStack(spacing: 12) {
          Label("Exported \(url.lastPathComponent)", systemImage: "checkmark.circle.fill").lineLimit(1)
          Button("Show in Finder") {
            NSWorkspace.shared.activateFileViewerSelecting([url])
            studio.exported = nil
          }.foregroundStyle(Color.railAccent)
          Button {
            studio.exported = nil
          } label: {
            Image(systemName: "xmark")
          }.accessibilityLabel("Dismiss")
        }.modifier(Pill())
      }
    }
    .buttonStyle(.plain)
  }
}

private struct ExportButtons: View {
  @ObservedObject var studio: Studio

  var body: some View {
    ForEach(ExportTarget.allCases) { target in
      Button(target.title) { if let movie = studio.exportable { studio.export(movie, target) } }
    }
  }
}

private struct Pill: ViewModifier {
  func body(content: Content) -> some View {
    content.padding(.horizontal, 16).padding(.vertical, 11).background(.thickMaterial, in: Capsule())
  }
}
