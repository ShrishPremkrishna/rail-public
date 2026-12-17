import SwiftUI

/// The first thing a new person sees: what Rail is, and where it will keep their work.
struct Welcome: View {
  let problem: String?
  let onStart: (URL) -> Void
  @State private var folder = Workspace.suggested()

  var body: some View {
    VStack(alignment: .leading, spacing: 26) {
      VStack(alignment: .leading, spacing: 10) {
        Text("Welcome to Rail").font(.system(size: 30, weight: .semibold))
        Text("Drop in your footage, say what you want, and an agent edits the video. You watch the cuts and keep adding your thoughts.")
          .foregroundStyle(.secondary)
        Text("Rail works through Claude Code or Codex on your Mac, with your own account.").foregroundStyle(.secondary)
      }
      .font(.title3)
      VStack(alignment: .leading, spacing: 8) {
        if let gone = Workspace.recorded() {
          Text("Your Rail folder isn't at \(shown(gone)) any more. Choose where it is now, or start a new one.")
            .foregroundStyle(.orange)
        }
        HStack(spacing: 12) {
          Image(systemName: "folder").foregroundStyle(Color.railAccent)
          VStack(alignment: .leading, spacing: 2) {
            Text("Your projects and footage will be in").font(.callout).foregroundStyle(.secondary)
            Text(shown(folder)).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
          }
          Spacer()
          Button("Change…", action: choose)
        }
        .padding(14).background(Color.railPanel, in: RoundedRectangle(cornerRadius: 10))
        if let problem { Text(problem).font(.callout).foregroundStyle(.orange) }
      }
      Button("Get started") { onStart(folder) }
        .buttonStyle(.borderedProminent).tint(.railAction).controlSize(.large)
        .keyboardShortcut(.defaultAction)
    }
    .frame(width: 520)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Color.railCanvas.ignoresSafeArea())
    .preferredColorScheme(.dark).tint(.railAccent)
  }

  private func shown(_ url: URL) -> String { (url.path as NSString).abbreviatingWithTildeInPath }

  private func choose() {
    let panel = NSOpenPanel()
    panel.canChooseFiles = false
    panel.canChooseDirectories = true
    panel.canCreateDirectories = true
    panel.prompt = "Choose"
    panel.message = "Rail makes its folder here. If you already have one, choose that."
    if panel.runModal() == .OK, let place = panel.url { folder = Workspace.inside(place) }
  }
}

/// Whether there is an agent to do the work. Says so to newcomers, and to anyone when there isn't one.
struct AgentNotice: View {
  @ObservedObject var accounts: AgentAccounts
  let new: Bool

  private var ready: AgentKind? { AgentKind.allCases.first(where: accounts.isReady) }
  private var known: Bool {
    AgentKind.allCases.allSatisfy { accounts.status[$0] != nil && accounts.status[$0] != .checking }
  }

  var body: some View {
    if let ready {
      if new {
        Label("\(ready.title) is ready to edit for you", systemImage: "checkmark.circle.fill")
          .font(.callout).foregroundStyle(.secondary)
      }
    } else if known {
      VStack(alignment: .leading, spacing: 10) {
        Text("Rail needs an agent to do the editing. Set up either one, then come back.")
        ForEach(AgentKind.allCases) { AgentRow(accounts: accounts, kind: $0) }
      }
      .padding(16).frame(maxWidth: 560, alignment: .leading)
      .background(Color.railPanel, in: RoundedRectangle(cornerRadius: 12))
      .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
        Task { await accounts.refresh() }
      }
    }
  }
}
