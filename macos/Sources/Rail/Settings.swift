import SwiftUI

struct SettingsView: View {
  @ObservedObject var accounts: AgentAccounts
  let root: URL
  let kept: [String]
  let onReport: () -> Void
  let onDone: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 20) {
      VStack(alignment: .leading, spacing: 4) {
        Text("Agents").font(.title2.bold())
        Text("Rail uses the agents on your Mac, with your own accounts.").foregroundStyle(.secondary)
      }
      VStack(spacing: 10) {
        ForEach(AgentKind.allCases) { AgentRow(accounts: accounts, kind: $0) }
      }
      Picker("Start new chats with", selection: $accounts.settings.agent) {
        ForEach(AgentKind.allCases) { Text($0.title).tag($0) }
      }.fixedSize()
      VStack(alignment: .leading, spacing: 6) {
        Picker("Permission", selection: $accounts.settings.mode) {
          ForEach(PermissionMode.allCases, id: \.self) { Text($0.title).tag($0) }
        }.pickerStyle(.segmented)
        Text(accounts.settings.mode.detail).font(.callout).foregroundStyle(.secondary)
      }
      if let failure = accounts.failure { Text(failure).foregroundStyle(.orange) }
      Divider()
      HStack {
        Group {
          Button("Show Rail folder") { NSWorkspace.shared.open(root) }
          Button("Report a problem", action: onReport)
          if let credits = Workspace.credits { Button("Credits") { NSWorkspace.shared.open(credits) } }
        }.tint(.railAccent)
        if !kept.isEmpty {
          Text("Your edited files were kept in the last update")
            .font(.caption).foregroundStyle(.secondary).help(kept.joined(separator: "\n"))
        }
        Spacer()
        Button("Done", action: onDone).keyboardShortcut(.defaultAction)
      }
    }
    .padding(26).frame(width: 540)
    .background(Color.railPanel)
    .tint(.railAction)
    .task { await accounts.refresh() }
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
      Task { await accounts.refresh() }
    }
  }
}

struct AgentRow: View {
  @ObservedObject var accounts: AgentAccounts
  let kind: AgentKind

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 10) {
        Circle().fill(accounts.isReady(kind) ? Color.green : Color.orange).frame(width: 8, height: 8)
        VStack(alignment: .leading, spacing: 2) {
          Text(kind.title).fontWeight(.medium)
          Text(status).font(.callout).foregroundStyle(.secondary)
        }
        Spacer()
        AgentConnect(accounts: accounts, kind: kind)
      }
      if accounts.isReady(kind) {
        HStack(spacing: 14) {
          TextField("Model: your \(kind.title) default", text: $accounts.settings[kind].model)
            .textFieldStyle(.roundedBorder)
          Picker("Effort", selection: $accounts.settings[kind].effort) {
            Text("Default").tag("")
            ForEach(kind.efforts, id: \.self) { Text($0.capitalized).tag($0) }
          }.fixedSize()
        }
        .controlSize(.small)
      }
    }
    .padding(14)
    .background(Color.railCanvas, in: RoundedRectangle(cornerRadius: 10))
  }

  private var status: String {
    switch accounts.status[kind] {
    case .ready(let detail): detail
    case .signedOut:
      accounts.signingIn == kind ? "Finish signing in in your browser" : "Not signed in"
    case .missing: "Not installed"
    case .checking, nil: "Checking"
    }
  }
}

/// The one button that gets an agent from where it is to ready.
struct AgentConnect: View {
  @ObservedObject var accounts: AgentAccounts
  let kind: AgentKind

  var body: some View {
    switch accounts.status[kind] {
    case .missing: Link("Get \(kind.title)", destination: kind.installPage).foregroundStyle(Color.railAccent)
    case .signedOut:
      if accounts.signingIn == kind {
        HStack(spacing: 8) {
          ProgressView().controlSize(.small)
          Button("Cancel") { accounts.cancelSignIn() }
        }
      } else {
        Menu("Sign in to \(kind.title)") {
          ForEach(kind.signIns, id: \.title) { way in
            Button(way.title) { accounts.signIn(kind, with: way.arguments) }
          }
        } primaryAction: {
          accounts.signIn(kind, with: kind.signIns[0].arguments)
        }
        .fixedSize().disabled(accounts.signingIn != nil)
        .help("Opens \(kind.title)'s own sign-in page. Rail never sees your password.")
      }
    default: EmptyView()
    }
  }
}
