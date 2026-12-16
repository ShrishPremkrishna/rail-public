import Combine
import SwiftUI

@main struct RailApp: App {
  @StateObject private var studio = Studio(space: .current)
  @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate

  var body: some Scene {
    Window("rail", id: "studio") {
      Desk(studio: studio)
        .frame(minWidth: 960, minHeight: 630)
        .onAppear { delegate.studio = studio }
        .onDisappear { studio.cancel() }
        .onReceive(
          NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
        ) { _ in
          if !studio.busy { studio.refresh() }
        }
    }
    .defaultSize(width: 1200, height: 780)
    .windowStyle(.hiddenTitleBar)
    .commands {
      CommandGroup(replacing: .newItem) {
        Button("New Project…") { studio.newProject([]) }.keyboardShortcut("n").disabled(studio.busy)
        Button("Import Project…") { studio.importProject() }.disabled(studio.busy)
        Button("Add Footage…") { _ = studio.receive(Studio.pickMedia()) }.keyboardShortcut("o")
          .disabled(studio.busy)
      }
      CommandGroup(replacing: .appSettings) {
        Button("Settings…") { studio.sheet = .settings }.keyboardShortcut(",").disabled(studio.busy)
      }
    }
    WindowGroup("Compare", for: String.self) { $path in
      if let path {
        Comparison(studio: studio, path: path).frame(minWidth: 500, minHeight: 510)
          .preferredColorScheme(.dark).tint(.railAccent)
      }
    }.defaultSize(width: 620, height: 730)
  }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
  weak var studio: Studio?
  var completion: AnyCancellable?
  func applicationWillTerminate(_ notification: Notification) {
    AgentChild.terminateAll()
    try? FileManager.default.removeItem(at: SoundPreview.cache)
  }
  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    if let studio, studio.busy {
      let alert = NSAlert()
      alert.messageText = "A project is still running"
      alert.informativeText = "Stopping now will cancel the current task."
      alert.addButton(withTitle: "Keep working")
      alert.addButton(withTitle: "Stop and quit")
      if sender.windows.contains(where: { $0.isVisible && $0.canBecomeMain }) {
        guard alert.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
      }
      guard studio.busy else { return .terminateNow }
      completion = studio.$chatting.combineLatest(studio.$progress)
        .filter { !$0.0 && $0.1 == nil }.first().receive(on: DispatchQueue.main)
        .sink { _ in NSApp.reply(toApplicationShouldTerminate: true) }
      studio.cancel()
      return .terminateLater
    }
    return .terminateNow
  }
}

struct Desk: View {
  @ObservedObject var studio: Studio
  @State private var targeted = false
  @Environment(\.openWindow) private var openWindow
  var body: some View {
    VStack(spacing: 0) {
      header
      Divider()
      if let project = studio.project {
        Editor(studio: studio, project: project, accounts: studio.accounts)
      } else {
        Library(studio: studio)
      }
    }
    .background(Color.railCanvas.ignoresSafeArea())
    .overlay {
      if targeted {
        RoundedRectangle(cornerRadius: 12).stroke(Color.railAccent, lineWidth: 3).padding(4)
          .allowsHitTesting(false)
      }
    }
    .overlay(alignment: .bottom) {
      if let progress = studio.progress {
        HStack(spacing: 12) {
          ProgressView().controlSize(.small)
          Text(progress)
          Button("Stop") { studio.cancel() }.buttonStyle(.plain).foregroundStyle(Color.railAccent)
        }.padding(14).background(.thickMaterial, in: Capsule()).padding()
      } else if let url = studio.exported {
        HStack(spacing: 12) {
          Label("Exported \(url.lastPathComponent)", systemImage: "checkmark.circle.fill")
            .lineLimit(1)
          Button("Show in Finder") {
            NSWorkspace.shared.activateFileViewerSelecting([url])
            studio.exported = nil
          }
          Button {
            studio.exported = nil
          } label: {
            Image(systemName: "xmark")
          }.help("Dismiss")
        }.buttonStyle(.plain).padding(14).background(.thickMaterial, in: Capsule()).padding()

      }
    }
    .dropDestination(for: URL.self) { urls, _ in
      studio.receive(urls)
    } isTargeted: {
      targeted = $0
    }
    .preferredColorScheme(.dark).tint(.railAccent)
    .sheet(item: $studio.sheet) { sheet in
      Group {
        switch sheet {
        case .create: Creation(studio: studio)
        case .sounds: SoundLibrary(studio: studio)
        case .export: ExportPanel(studio: studio)
        case .settings:
          VStack(spacing: 0) {
            AccountSettings(accounts: studio.accounts).frame(width: 620, height: 520)
            Divider()
            HStack {
              Button("Show Rail folder") { NSWorkspace.shared.open(studio.space.root) }
              Spacer()
              Button("Done") { studio.sheet = nil }.keyboardShortcut(.defaultAction)
            }.padding(16)
          }
        }
      }.tint(Color.railAction)
    }
    .alert(
      "rail",
      isPresented: Binding(get: { studio.failure != nil }, set: { if !$0 { studio.failure = nil } })
    ) {
      Button("OK") { studio.failure = nil }
    } message: {
      Text(studio.failure ?? "")
    }
  }

  private var header: some View {
    HStack(spacing: 16) {
      HStack(spacing: 6) {
        Image(systemName: "rectangle.stack.fill").foregroundStyle(Color.railAccent)
        Text("rail").font(.system(size: 22, weight: .bold, design: .rounded))
      }
      Divider().frame(height: 18)
      Group {
        Button {
          studio.navigate(-1)
        } label: {
          Image(systemName: "chevron.left")
        }
        .keyboardShortcut("[", modifiers: .command).disabled(studio.cursor == 0).help("Back")
        Button {
          studio.navigate(1)
        } label: {
          Image(systemName: "chevron.right")
        }
        .keyboardShortcut("]", modifiers: .command).disabled(
          studio.cursor + 1 == studio.history.count
        ).help("Forward")
        if let project = studio.project {
          Button("All projects") { studio.visit("") }.foregroundStyle(.secondary)
          Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
          Text(project.title).lineLimit(1).fontWeight(.semibold)
        }
      }.disabled(studio.chatting)
      Spacer()
      if studio.project != nil {
        Menu {
          if let movie = studio.selected {
            Button("Open current video") { openWindow(value: movie.id) }
          }
          ForEach(studio.catalog.filter { !$0.movies.isEmpty }) { p in
            Menu(p.title) {
              ForEach(p.movies) { item in
                Button(item.title) { openWindow(value: item.id) }
              }
            }
          }
        } label: {
          Label("Compare", systemImage: "macwindow.on.rectangle")
        }
        .menuStyle(.borderlessButton).fixedSize().disabled(
          studio.catalog.allSatisfy { $0.movies.isEmpty })
        Divider().frame(height: 18)
      }
      Button {
        studio.sheet = .sounds
      } label: {
        Label("Sounds", systemImage: "waveform")
      }.help("Browse music and sound effects")
      Button {
        studio.refresh()
      } label: {
        Image(systemName: "arrow.clockwise")
      }.keyboardShortcut("r").disabled(studio.busy).help("Refresh from disk")
      Button {
        studio.sheet = .settings
      } label: {
        Image(systemName: "gearshape")
      }.disabled(studio.chatting).help("Model accounts and handoffs")
      if studio.project != nil {
        Button {
          studio.sheet = .export
        } label: {
          Label("Export", systemImage: "square.and.arrow.up").fontWeight(.medium)
            .padding(.horizontal, 14).padding(.vertical, 7).background(
              Color.railAction, in: RoundedRectangle(cornerRadius: 8))
        }.disabled(studio.busy || studio.selected == nil).keyboardShortcut("e")
      }
    }.buttonStyle(.plain).padding(.horizontal, 20).frame(height: 51)
  }
}
