import SwiftUI

/// Agent order and accounts. The host supplies the window, frame (~620x520) and Done button.
struct AccountSettings: View {
  @ObservedObject var accounts: AgentAccounts
  @State private var expanded: AgentProviderKind?
  @State private var loginTask: Task<Void, Never>?

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack(alignment: .firstTextBaseline) {
        VStack(alignment: .leading, spacing: 2) {
          Text("Agents").font(.headline)
          Text("Tried top to bottom. The first one that can run does the work.")
            .font(.caption).foregroundStyle(.secondary)
        }
        Spacer()
        if let kind = accounts.signingIn {
          ProgressView().controlSize(.small)
          Text("Finish \(kind.title) sign-in in your browser").font(.caption)
          Button("Cancel") { loginTask?.cancel() }
        } else {
          Button("Check again") { Task { await accounts.refresh() } }.controlSize(.small)
        }
      }

      ScrollView {
        VStack(spacing: 6) {
          ForEach(Array(accounts.settings.providers.enumerated()), id: \.element.id) {
            index, provider in
            ProviderRow(
              accounts: accounts, index: index, provider: provider,
              signIn: { loginTask = Task { await accounts.login(provider) } },
              expanded: Binding(
                get: { expanded == provider.kind },
                set: { expanded = $0 ? provider.kind : nil }))
          }
        }
      }

      .disabled(accounts.signingIn != nil)
      Divider().opacity(0.4)

      Toggle(isOn: $accounts.settings.allowPaidFallback) {
        VStack(alignment: .leading, spacing: 1) {
          Text("Use paid APIs as a fallback")
          Text("Off: an API key is used only when it's at the top of the list.")
            .font(.caption).foregroundStyle(.secondary)
        }
      }
      Toggle(isOn: $accounts.settings.automaticHandoffs) {
        VStack(alignment: .leading, spacing: 1) {
          Text("Automatic handoffs")
          Text("When a chat gets long, save a summary and continue in fresh context.")
            .font(.caption).foregroundStyle(.secondary)
        }
      }
    }
    .toggleStyle(.switch)
    .padding(16)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .background(Color.railPanel)
    .disabled(accounts.isRunning)
    .onDisappear { loginTask?.cancel() }
    .task { await accounts.refresh() }
  }
}

private struct ProviderRow: View {
  @ObservedObject var accounts: AgentAccounts
  let index: Int
  let provider: AgentProvider
  let signIn: () -> Void
  @Binding var expanded: Bool
  @State private var keyDraft = ""

  private var kind: AgentProviderKind { provider.kind }
  private var state: ProviderState { accounts.states[kind] ?? .unknown }
  private var count: Int { accounts.settings.providers.count }

  private func binding<T>(_ path: WritableKeyPath<AgentProvider, T>) -> Binding<T> {
    Binding(
      get: { accounts.settings.providers[index][keyPath: path] },
      set: { accounts.settings.providers[index][keyPath: path] = $0 })
  }

  private func move(_ offset: Int) {
    let to = index + offset
    guard accounts.settings.providers.indices.contains(to) else { return }
    accounts.settings.providers.swapAt(index, to)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 10) {
        Toggle("", isOn: binding(\.enabled)).labelsHidden().controlSize(.small)
          .onChange(of: provider.enabled) { Task { await accounts.refresh(kind) } }
        VStack(alignment: .leading, spacing: 2) {
          HStack(spacing: 6) {
            Text(provider.label).fontWeight(.medium)
            if kind.isPaidAPI { Tag("Paid") }
            if kind.isHTTP { Tag("No tools") }
          }
          HStack(spacing: 5) {
            Circle().fill(dot).frame(width: 6, height: 6)
            Text(state.detail.isEmpty ? kind.blurb : state.detail)
              .font(.caption).foregroundStyle(.secondary).lineLimit(2)
          }
        }
        Spacer()
        if provider.enabled && kind.isCLI && state.isUnavailable
          && AgentCLI.locate(kind, override: provider.path) != nil
        {
          Button("Sign in", action: signIn).foregroundStyle(Color.railAccent)
        }
        Button {
          move(-1)
        } label: {
          Image(systemName: "chevron.up")
        }
        .disabled(index == 0).help("Move up")
        Button {
          move(1)
        } label: {
          Image(systemName: "chevron.down")
        }
        .disabled(index == count - 1).help("Move down")
        Button {
          expanded.toggle()
        } label: {
          Image(systemName: expanded ? "chevron.left" : "slider.horizontal.3")
        }.help("Details")
      }
      .buttonStyle(.borderless)

      if expanded { details.padding(.leading, 34) }
    }
    .padding(10)
    .background(Color.railCanvas.opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
  }

  private var dot: Color {
    switch state {
    case .ready: .green
    case .unavailable: provider.enabled ? .orange : .secondary
    default: .secondary
    }
  }

  @ViewBuilder private var details: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(kind.blurb).font(.caption).foregroundStyle(.secondary)
      Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
        GridRow {
          Text("Model").gridColumnAlignment(.trailing)
          if kind == .localModel && !accounts.localModels.isEmpty {
            Picker("", selection: binding(\.model)) {
              Text("Choose…").tag("")
              ForEach(accounts.localModels, id: \.self) { Text($0).tag($0) }
            }.labelsHidden()
          } else {
            TextField(kind.isCLI ? "Default" : "Model name", text: binding(\.model))
          }
        }
        if kind.effortChoices.count > 1 {
          GridRow {
            Text("Effort")
            Picker("", selection: binding(\.effort)) {
              ForEach(kind.effortChoices, id: \.self) {
                Text($0.isEmpty ? "Default" : $0.capitalized).tag($0)
              }
            }.labelsHidden().fixedSize()
          }
        }
        if kind.isCLI {
          GridRow {
            Text("Path")
            TextField(
              AgentCLI.locate(kind, override: "") ?? "Find automatically", text: binding(\.path))
          }
        } else {
          GridRow {
            Text("Address")
            TextField(kind.defaultBaseURL, text: binding(\.baseURL))
          }
        }
        if kind.needsKey {
          GridRow {
            Text("API key")
            HStack {
              SecureField(
                accounts.hasKey(kind) ? "Saved in Keychain" : "Paste a key", text: $keyDraft)
              Button("Save") {
                accounts.setKey(keyDraft, for: kind)
                keyDraft = ""
              }
              .disabled(keyDraft.trimmingCharacters(in: .whitespaces).isEmpty)
              if accounts.hasKey(kind) {
                Button("Remove") { accounts.setKey(nil, for: kind) }
              }
            }
          }
        }
      }
      .textFieldStyle(.roundedBorder)
      .controlSize(.small)
      if kind.isCLI {
        Text(
          kind == .claudeCode
            ? "Rail checks this Claude Code installation. You can also run claude auth login --claudeai in Terminal. Rail uses read-only file tools."
            : "Sign in once with codex login in Terminal. Rail runs it in Codex's read-only sandbox, offline."
        )
        .font(.caption2).foregroundStyle(.tertiary)
      }
    }
    .onDisappear { Task { await accounts.refresh(kind) } }
  }
}

private struct Tag: View {
  let text: String
  init(_ text: String) { self.text = text }
  var body: some View {
    Text(text).font(.caption2).padding(.horizontal, 5).padding(.vertical, 1)
      .background(Color.secondary.opacity(0.18), in: Capsule())
      .foregroundStyle(.secondary)
  }
}
