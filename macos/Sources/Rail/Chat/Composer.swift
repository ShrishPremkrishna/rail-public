import SwiftUI

/// Where thoughts go in. Works the same whether the agent is idle or busy.
struct Composer: View {
  @ObservedObject var conversation: Conversation
  @ObservedObject var drafts: ChatDrafts
  @ObservedObject var accounts: AgentAccounts
  let mentions: [String]
  let screen: () -> String
  let onSettings: () -> Void

  @State private var highlighted = 0
  @FocusState private var focused: Bool

  private var id: UUID { conversation.id }
  private var agent: AgentKind { conversation.chat.agent }
  private var working: Bool { conversation.working != nil }
  private var query: String? { Mentions.query(in: drafts[id].text) }
  private var matches: [String] { query.map { Mentions.matches($0, in: mentions) } ?? [] }
  private var connected: Bool {
    switch accounts.status[agent] {
    case .signedOut, .missing: false
    default: true
    }
  }
  private var canSend: Bool { connected && !drafts[id].isEmpty && !conversation.stopping }

  var body: some View {
    VStack(alignment: .leading, spacing: 9) {
      if !matches.isEmpty { picker }
      if !drafts[id].references.isEmpty {
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: 6) {
            ForEach(drafts[id].references, id: \.self) { reference in
              ReferenceChip(reference: reference) {
                drafts[id].references.removeAll { $0 == reference }
              }
            }
          }
        }
      }
      HStack(alignment: .bottom, spacing: 8) {
        TextField(
          working ? "Add a thought" : "Describe what you want",
          text: Binding(get: { drafts[id].text }, set: { drafts[id].text = $0 }), axis: .vertical
        )
        .textFieldStyle(.plain).lineLimit(1...12).focused($focused)
        .accessibilityHint("Type @ to mention a file")
        .onSubmit(submit)
        .onKeyPress(.upArrow) { move(-1) }
        .onKeyPress(.downArrow) { move(1) }
        .onKeyPress(.tab) {
          guard !matches.isEmpty else { return .ignored }
          insert(matches[highlighted])
          return .handled
        }
        .onKeyPress(.escape) {
          guard !matches.isEmpty else { return .ignored }
          drafts[id].text += " "
          return .handled
        }
        .onChange(of: query) { highlighted = 0 }
        if working {
          Button(action: conversation.stop) {
            Image(systemName: "stop.circle.fill").font(.system(size: 20))
          }
          .foregroundStyle(.secondary).disabled(conversation.stopping)
          .keyboardShortcut(".", modifiers: .command)
          .accessibilityLabel("Stop").help("Stop")
        }
        if canSend || !working {
          Button(action: submit) {
            Image(systemName: "arrow.up.circle.fill").font(.system(size: 20))
          }
          .foregroundStyle(canSend ? Color.railAccent : Color.secondary.opacity(0.4))
          .disabled(!canSend)
          .accessibilityLabel("Send").help("Send")
        }
      }
      .buttonStyle(.plain)
      .padding(.horizontal, 12).padding(.vertical, 10)
      .background(Color.railCanvas, in: RoundedRectangle(cornerRadius: 11))
      .overlay(
        RoundedRectangle(cornerRadius: 11).strokeBorder(Color.white.opacity(focused ? 0.14 : 0.06)))
      footer
    }
    .padding(.horizontal, 12).padding(.top, 8).padding(.bottom, 11)
    .onAppear { focused = true }
  }

  private var footer: some View {
    HStack(spacing: 14) {
      Menu(agent.title) {
        ForEach(AgentKind.allCases) { kind in
          Button(kind.title + (accounts.isReady(kind) ? "" : " · not connected")) {
            conversation.use(kind)
            accounts.settings.agent = kind
          }
        }
      }
      .disabled(working)
      .help("Which agent works in this chat")
      Menu(accounts.settings.mode.title) {
        ForEach(PermissionMode.allCases, id: \.self) { mode in
          Button(mode.title) { accounts.settings.mode = mode }.help(mode.detail)
        }
      }
      .help(accounts.settings.mode.detail)
      Spacer(minLength: 0)
      if !connected { AgentConnect(accounts: accounts, kind: agent).buttonStyle(.borderless) }
    }
    .menuStyle(.borderlessButton).fixedSize(horizontal: false, vertical: true)
    .font(.callout).foregroundStyle(.secondary).tint(.secondary)
  }

  private var picker: some View {
    VStack(alignment: .leading, spacing: 0) {
      ForEach(Array(matches.enumerated()), id: \.element) { index, path in
        let kind = MentionKind(path: path)
        Button {
          insert(path)
        } label: {
          HStack(spacing: 9) {
            Image(systemName: kind.symbol).frame(width: 16).foregroundStyle(Color.railAccent)
            Text((path as NSString).lastPathComponent).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 6)
            Text(kind.rawValue).foregroundStyle(.tertiary)
          }
          .font(.callout).padding(.horizontal, 8).padding(.vertical, 6)
          .background(
            index == highlighted ? Color.railAccent.opacity(0.14) : .clear,
            in: RoundedRectangle(cornerRadius: 5)
          )
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { if $0 { highlighted = index } }
      }
    }
    .padding(4)
    .background(Color.railCanvas, in: RoundedRectangle(cornerRadius: 9))
  }

  private func submit() {
    if matches.indices.contains(highlighted) { return insert(matches[highlighted]) }
    guard canSend else { return }
    let draft = drafts[id]
    drafts[id] = ChatDraft()
    conversation.send(
      draft.text.trimmingCharacters(in: .whitespacesAndNewlines), draft.references, screen: screen())
  }

  private func move(_ step: Int) -> KeyPress.Result {
    guard !matches.isEmpty else { return .ignored }
    highlighted = (highlighted + step + matches.count) % matches.count
    return .handled
  }

  private func insert(_ path: String) {
    drafts[id].text = Mentions.insert(path, into: drafts[id].text)
    focused = true
  }
}
