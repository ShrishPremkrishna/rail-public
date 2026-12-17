import SwiftUI

/// A project's conversations.
struct ChatPane: View {
  @ObservedObject var store: ChatStore
  @ObservedObject var accounts: AgentAccounts
  let project: Project
  let root: URL
  let mentions: [String]
  let screen: () -> String
  let onSettings: () -> Void

  var body: some View {
    VStack(spacing: 0) {
      ChatTabs(store: store)
      Divider().opacity(0.5)
      Transcript(conversation: store.selected, project: project, file: file, onPick: pick)
        .id(store.selectedID)
      ApprovalCards(conversation: store.selected)
      Composer(
        conversation: store.selected, drafts: store.drafts, accounts: accounts, mentions: mentions,
        screen: screen, onSettings: onSettings
      )
      .id(store.selectedID)
    }
    .background(Color.railPanel)
    .alert(
      "Chat",
      isPresented: Binding(get: { store.failure != nil }, set: { if !$0 { store.failure = nil } })
    ) {
      Button("OK") {}
    } message: {
      Text(store.failure ?? "")
    }
  }

  /// Agents write paths from the project. The shared sounds live beside it.
  private func file(_ card: RailCard) -> URL? {
    RailCards.resolve(card.path, root: project.folder) ?? RailCards.resolve(card.path, root: root)
  }

  private func pick(_ card: RailCard) { store.point(at: card.reference) }
}

// MARK: - Tabs

private struct ChatTabs: View {
  @ObservedObject var store: ChatStore

  var body: some View {
    HStack(spacing: 4) {
      ScrollViewReader { proxy in
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: 2) {
            ForEach(store.conversations) { conversation in
              ChatTab(
                conversation: conversation, selected: conversation.id == store.selectedID,
                onSelect: { store.select(conversation.id) }, onClose: { store.close(conversation.id) }
              )
              .id(conversation.id)
            }
          }
          .padding(.horizontal, 8)
        }
        .onChange(of: store.selectedID) { proxy.scrollTo(store.selectedID) }
      }
      Button {
        store.add()
      } label: {
        Image(systemName: "plus").font(.system(size: 12, weight: .medium))
          .frame(width: 26, height: 26).contentShape(Rectangle())
      }
      .buttonStyle(.plain).foregroundStyle(.secondary)
      .keyboardShortcut("t", modifiers: .command)
      .accessibilityLabel("New chat").help("New chat")
      .padding(.trailing, 10)
    }
    .frame(height: 38)
  }
}

private struct ChatTab: View {
  @ObservedObject var conversation: Conversation
  let selected: Bool
  let onSelect: () -> Void
  let onClose: () -> Void

  var body: some View {
    Button(action: onSelect) {
      HStack(spacing: 6) {
        if !conversation.approvals.isEmpty {
          Image(systemName: "hand.raised.fill").font(.system(size: 9)).foregroundStyle(Color.railAccent)
        } else if conversation.working != nil {
          PulseDot(size: 5)
        }
        Text(conversation.chat.title).lineLimit(1).frame(maxWidth: 150)
      }
      .font(.system(size: 12, weight: selected ? .medium : .regular))
      .foregroundStyle(selected ? Color.railAccent : Color.secondary)
      .padding(.horizontal, 9).padding(.vertical, 5)
      .background(selected ? Color.railCanvas : Color.clear, in: RoundedRectangle(cornerRadius: 6))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(selected ? .isSelected : [])
    .accessibilityValue(
      !conversation.approvals.isEmpty ? "Needs you" : conversation.working == nil ? "" : "Working")
    .contextMenu {
      Button("Close chat", action: onClose).disabled(conversation.working != nil)
    }
  }
}

// MARK: - Transcript

private struct Transcript: View {
  @ObservedObject var conversation: Conversation
  let project: Project
  let file: (RailCard) -> URL?
  let onPick: (RailCard) -> Void
  @State private var atEnd = true
  @State private var height: CGFloat = 0

  var body: some View {
    ScrollViewReader { proxy in
      messages
        // The message box growing must not cover the newest line.
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
          if atEnd { proxy.scrollTo("end", anchor: .bottom) }
          height = $0
        }
        .onChange(of: conversation.chat.messages.last?.id) {
          if conversation.chat.messages.last?.role == .user { proxy.scrollTo("end", anchor: .bottom) }
        }
    }
  }

  private var messages: some View {
    ScrollView {
      // Not a lazy stack. That one guesses the height of rows out of view, and with replies this tall
      // its guesses and the scroll position chased each other until the app froze.
      VStack(alignment: .leading, spacing: 16) {
        if conversation.chat.messages.isEmpty { welcome }
        ForEach(conversation.chat.messages) { message in
          MessageRow(
            message: message, file: file, onPick: onPick,
            onAnswer: { conversation.answer(message.id, $0, $1) }, onUndo: { conversation.undo(message.id, $0) }
          )
          .equatable()
        }
        if !conversation.writing.isEmpty {
          MessageText(text: RailCards.visible(conversation.writing))
        }
        if let began = conversation.working {
          ActivityRow(steps: conversation.steps, began: began, stopping: conversation.stopping)
        }
        Color.clear.frame(height: 1).id("end")
          .onGeometryChange(for: CGFloat.self) { $0.frame(in: .scrollView).minY } action: { atEnd = $0 < height + 24 }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.horizontal, 16).padding(.top, 16)
    }
    .defaultScrollAnchor(.bottom)
  }

  private var welcome: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text(project.isEmpty ? "Drop in your footage to start." : "What do you want to make?")
        .font(.title3.weight(.medium))
      Text(
        "Say it the way you'd tell an editor: the story, the feeling, who it's for, what has to be in it. Add more thoughts whenever they come to you, even while the agent is working."
      )
      .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
    .padding(.vertical, 12)
  }
}

/// What the agent is doing right now, with the last few things it did.
private struct ActivityRow: View {
  let steps: [String]
  let began: Date
  let stopping: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 5) {
      ForEach(Array(steps.enumerated()).dropLast().suffix(3), id: \.offset) { _, step in
        HStack(spacing: 8) {
          Image(systemName: "checkmark").font(.system(size: 8, weight: .semibold)).frame(width: 8)
          Text(step).lineLimit(1)
        }
        .foregroundStyle(.tertiary)
      }
      HStack(spacing: 8) {
        PulseDot(size: 7).frame(width: 8)
        Text(stopping ? "Stopping" : steps.last ?? "Thinking").lineLimit(1)
        Spacer(minLength: 6)
        TimelineView(.periodic(from: began, by: 1)) { context in
          Text(Moment.short(context.date.timeIntervalSince(began))).monospacedDigit()
            .foregroundStyle(.tertiary)
        }
      }
    }
    .font(.callout).foregroundStyle(.secondary)
    .accessibilityElement(children: .combine)
  }
}

private struct MessageRow: View, Equatable {
  let message: ChatMessage
  let file: (RailCard) -> URL?
  let onPick: (RailCard) -> Void
  let onAnswer: (Int, PreferenceAnswer) -> Void
  let onUndo: (Int) -> Void

  static func == (a: MessageRow, b: MessageRow) -> Bool { a.message == b.message }

  var body: some View {
    switch message.role {
    case .user:
      VStack(alignment: .trailing, spacing: 6) {
        if !message.text.isEmpty {
          Text(message.text).textSelection(.enabled)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(Color.railCanvas, in: RoundedRectangle(cornerRadius: 11))
        }
        ForEach(message.references, id: \.self) { ReferenceChip(reference: $0) }
      }
      .frame(maxWidth: .infinity, alignment: .trailing).padding(.leading, 36)
    case .assistant:
      VStack(alignment: .leading, spacing: 10) {
        ForEach(Array(RailCards.segments(message.text).enumerated()), id: \.offset) { index, segment in
          switch segment {
          case .text(let text): MessageText(text: text)
          case .cards(let cards): CardCarousel(cards: cards, file: file, onPick: onPick)
          case .ask(let change):
            PreferenceCard(
              change: change, answer: message.answers?[index], onAnswer: { onAnswer(index, $0) },
              onUndo: { onUndo(index) })
          case .used(let lines):
            Label {
              Text("Used your preferences: " + lines.joined(separator: " · "))
                .fixedSize(horizontal: false, vertical: true)
            } icon: {
              Image(systemName: "heart.text.square")
            }
            .font(.callout).foregroundStyle(Color.railAccent)
          }
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    case .note:
      Text(message.text).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
        .multilineTextAlignment(.center).frame(maxWidth: .infinity)
    }
  }
}

/// A preference an agent wants to save, change or drop, with the exact line.
private struct PreferenceCard: View {
  let change: PreferenceChange
  let answer: PreferenceAnswer?
  let onAnswer: (PreferenceAnswer) -> Void
  let onUndo: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 9) {
      if let line = change.remove {
        Text(line).strikethrough().foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      }
      if let line = change.add {
        Text(line).fontWeight(.medium).fixedSize(horizontal: false, vertical: true)
      }
      if let answer {
        HStack {
          Text(result(answer)).foregroundStyle(.secondary)
          Spacer()
          if answer != .no { Button("Undo", action: onUndo).buttonStyle(.plain).foregroundStyle(Color.railAccent) }
        }
        .font(.callout)
      } else {
        HStack(spacing: 8) {
          option("All my projects", .all)
          option("Just this one", .project)
          Button("No") { onAnswer(.no) }
        }
        .controlSize(.small)
      }
    }
    .textSelection(.enabled)
    .padding(12).frame(maxWidth: .infinity, alignment: .leading)
    .background(Color.railCanvas, in: RoundedRectangle(cornerRadius: 10))
  }

  @ViewBuilder private func option(_ title: String, _ scope: Preferences.Scope) -> some View {
    let button = Button(title) { onAnswer(PreferenceAnswer(scope)) }
    if scope == change.scope {
      button.buttonStyle(.borderedProminent).tint(.railAction)
    } else {
      button
    }
  }

  private func result(_ answer: PreferenceAnswer) -> String {
    guard let scope = answer.scope else { return "Not saved" }
    return (change.add == nil ? "Removed from preferences for " : "Saved to preferences for ") + scope.title
  }
}

struct MessageText: View {
  let text: String
  var body: some View {
    Text(Self.styled(text)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
      .frame(maxWidth: .infinity, alignment: .leading)
  }

  /// The small part of Markdown agents use in chat: emphasis, headings, lists, quotes and code.
  static func styled(_ text: String) -> AttributedString {
    var result = AttributedString()
    var code = false
    for (index, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
      let trimmed = line.trimmingCharacters(in: .whitespaces)
      if trimmed.hasPrefix("```") {
        code.toggle()
        continue
      }
      if index > 0, !result.characters.isEmpty { result += AttributedString("\n") }
      if code {
        var plain = AttributedString(String(line))
        plain.font = .system(.callout, design: .monospaced)
        result += plain
        continue
      }
      let hashes = trimmed.prefix { $0 == "#" }.count
      let heading = (1...6).contains(hashes) && trimmed.dropFirst(hashes).hasPrefix(" ")
      var source = heading ? String(trimmed.dropFirst(hashes + 1)) : String(line)
      let quote = trimmed.hasPrefix("> ")
      if quote { source = String(trimmed.dropFirst(2)) }
      if let bullet = source.range(of: #"^\s*[-*] "#, options: .regularExpression) {
        source.replaceSubrange(bullet, with: source[bullet].dropLast(2) + "•  ")
      }
      var styled =
        (try? AttributedString(
          markdown: source, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
        ?? AttributedString(source)
      // A link in a reply could lead anywhere, so it stays plain text.
      for run in styled.runs where run.link != nil { styled[run.range].link = nil }
      if heading { styled.font = .body.weight(.semibold) }
      if quote { styled.font = .body.italic() }
      result += styled
    }
    return result
  }
}

/// Something pointed at, such as "opening · 0:04".
struct ReferenceChip: View {
  let reference: Reference
  var onRemove: (() -> Void)?

  var body: some View {
    HStack(spacing: 5) {
      Image(systemName: MentionKind(path: reference.path).symbol).font(.system(size: 9))
        .foregroundStyle(Color.railAccent.opacity(0.8))
      Text(reference.label).lineLimit(1)
      if let onRemove {
        Button(action: onRemove) { Image(systemName: "xmark").font(.system(size: 8, weight: .bold)) }
          .buttonStyle(.plain).accessibilityLabel("Remove " + reference.label)
      }
    }
    .font(.caption).foregroundStyle(.secondary)
    .padding(.horizontal, 9).padding(.vertical, 4)
    .background(Color.railAccent.opacity(0.1), in: Capsule())
    .help(reference.line)
  }
}

// MARK: - Approvals

private struct ApprovalCards: View {
  @ObservedObject var conversation: Conversation

  var body: some View {
    if let approval = conversation.approvals.first {
      VStack(alignment: .leading, spacing: 10) {
        Text(approval.title).fontWeight(.medium).fixedSize(horizontal: false, vertical: true)
        if !approval.detail.isEmpty {
          ScrollView {
            Text(approval.detail).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
              .frame(maxWidth: .infinity, alignment: .leading)
          }
          .frame(maxHeight: 180).fixedSize(horizontal: false, vertical: true)
        }
        HStack {
          Spacer()
          Button("Don't allow") { conversation.answer(approval, allow: false) }
          Button("Allow") { conversation.answer(approval, allow: true) }
            .buttonStyle(.borderedProminent).tint(.railAction)
        }
      }
      .padding(13)
      .background(Color.railCanvas, in: RoundedRectangle(cornerRadius: 11))
      .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(Color.railAccent.opacity(0.45)))
      .padding(.horizontal, 12).padding(.top, 8)
      .id(approval.id)
    }
  }
}
