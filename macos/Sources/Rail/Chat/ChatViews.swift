import SwiftUI

// MARK: - Tabs

struct ChatTabBar: View {
  @ObservedObject var store: ChatStore
  let running: UUID?
  let onHandOff: (() -> Void)?

  var body: some View {
    HStack(spacing: 4) {
      ScrollViewReader { proxy in
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: 2) {
            ForEach(store.tabs) { tab in
              tabButton(tab).id(tab.id)
            }
          }
          .padding(.horizontal, 8)
        }
        .onChange(of: store.selectedID) { proxy.scrollTo(store.selectedID) }
      }
      Menu {
        Button("New chat") { store.newTab() }
        if !store.selected.messages.isEmpty {
          Button("Branch this chat") { store.branch(store.selectedID) }
        }
        if let onHandOff {
          Divider()
          Button("Hand off to fresh context", action: onHandOff)
        }
      } label: {
        Image(systemName: "plus")
          .font(.system(size: 12, weight: .medium))
          .frame(width: 26, height: 26)
          .contentShape(Rectangle())
      }
      .menuStyle(.borderlessButton)
      .menuIndicator(.hidden)
      .fixedSize()
      .help("New chat or branch")
      .padding(.trailing, 8)
    }
    .frame(height: 36)
  }

  private func tabButton(_ tab: ChatTab) -> some View {
    let selected = tab.id == store.selectedID
    return Button {
      store.selectedID = tab.id
    } label: {
      HStack(spacing: 5) {
        if running == tab.id { PulseDot(size: 5) }
        Text(tab.title)
          .lineLimit(1)
          .truncationMode(.tail)
          .frame(maxWidth: 140)
      }
      .font(.system(size: 12, weight: selected ? .medium : .regular))
      .foregroundStyle(selected ? Color.railAccent : Color.secondary)
      .padding(.horizontal, 9)
      .padding(.vertical, 5)
      .background(selected ? Color.railCanvas : Color.clear, in: RoundedRectangle(cornerRadius: 6))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .contextMenu {
      if !tab.messages.isEmpty { Button("Branch") { store.branch(tab.id) } }
      if running != tab.id { Button("Close") { store.close(tab.id) } }
    }
  }
}

// MARK: - Activity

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

/// Live run progress: the last few real steps the agent reported, the current one pulsing,
/// elapsed time, and a slim sweep. Older steps fold into a count.
struct ChatActivityRow: View {
  let activity: ChatPane.Activity
  let otherTab: String?

  private static let shownDone = 3

  var body: some View {
    let done = Array(activity.steps.dropLast().suffix(Self.shownDone))
    let firstShown = activity.stepCount - 1 - done.count
    VStack(alignment: .leading, spacing: 4) {
      if firstShown > 0 {
        Text("\(firstShown) earlier step\(firstShown == 1 ? "" : "s")")
          .foregroundStyle(.quaternary)
          .padding(.leading, 15)
      }
      ForEach(Array(done.enumerated()), id: \.offset) { index, step in
        HStack(spacing: 7) {
          Image(systemName: "checkmark")
            .font(.system(size: 8, weight: .semibold))
            .foregroundStyle(Color.railAccent.opacity(0.6))
            .frame(width: 8)
          Text(step).lineLimit(1).truncationMode(.tail)
        }
        .foregroundStyle(.tertiary)
        .id(firstShown + index)
        .transition(.opacity.combined(with: .move(edge: .bottom)))
      }
      HStack(spacing: 7) {
        PulseDot(size: 7).frame(width: 8)
        Text(activity.status)
          .foregroundStyle(.primary.opacity(0.85))
          .lineLimit(1)
          .truncationMode(.tail)
          .contentTransition(.opacity)
        if let otherTab {
          Text("in \(otherTab)").lineLimit(1).foregroundStyle(.tertiary)
        }
        Spacer(minLength: 4)
        TimelineView(.periodic(from: activity.started, by: 1)) { context in
          Text(Self.elapsed(context.date.timeIntervalSince(activity.started)))
            .monospacedDigit()
            .foregroundStyle(.tertiary)
        }
      }
      SweepBar(active: !activity.stopping).padding(.top, 2)
    }
    .font(.caption)
    .foregroundStyle(.secondary)
    .clipped()
  }

  static func elapsed(_ seconds: TimeInterval) -> String {
    let s = max(0, Int(seconds))
    return String(format: "%d:%02d", s / 60, s % 60)
  }
}

/// A slim track with a soft highlight drifting across while work runs; animated by Core Animation.
struct SweepBar: View {
  let active: Bool
  @State private var phase = false

  var body: some View {
    GeometryReader { geometry in
      Capsule()
        .fill(
          LinearGradient(
            colors: [.clear, Color.railAccent.opacity(active ? 0.75 : 0.25), .clear],
            startPoint: .leading, endPoint: .trailing)
        )
        .frame(width: geometry.size.width * 0.35)
        .offset(x: phase ? geometry.size.width : -geometry.size.width * 0.35)
    }
    .frame(height: 2)
    .background(Color.railAccent.opacity(0.08), in: Capsule())
    .clipShape(Capsule())
    .onAppear {
      withAnimation(.easeInOut(duration: 1.8).repeatForever(autoreverses: false)) { phase = true }
    }
  }
}

/// A tappable first prompt. It only fills the composer; nothing runs until the user sends.
struct SuggestionButton: View {
  let text: String
  let action: () -> Void
  @State private var hovering = false

  var body: some View {
    Button(action: action) {
      HStack(alignment: .top, spacing: 9) {
        Image(systemName: "sparkles")
          .foregroundStyle(Color.railAccent)
          .padding(.top, 1)
        Text(text)
          .multilineTextAlignment(.leading)
          .fixedSize(horizontal: false, vertical: true)
        Spacer(minLength: 0)
      }
      .font(.callout)
      .padding(.horizontal, 12)
      .padding(.vertical, 10)
      .background(
        Color.railAccent.opacity(hovering ? 0.14 : 0.08), in: RoundedRectangle(cornerRadius: 10)
      )
      .overlay(
        RoundedRectangle(cornerRadius: 10).strokeBorder(Color.railAccent.opacity(0.18))
      )
      .contentShape(RoundedRectangle(cornerRadius: 10))
    }
    .buttonStyle(.plain)
    .onHover { hovering = $0 }
    .animation(.easeOut(duration: 0.15), value: hovering)
    .help("Put this in the message box to edit or send")
  }
}

/// A compact reference: "v2 · 0:04–0:10" with its kind's symbol; the raw text is the tooltip.
struct ReferenceChip: View {
  let reference: String
  var onRemove: (() -> Void)?

  var body: some View {
    HStack(spacing: 4) {
      Image(systemName: ReferenceLabel.kind(reference).symbol)
        .font(.system(size: 9))
        .foregroundStyle(Color.railAccent.opacity(0.8))
      Text(ReferenceLabel.compact(reference)).lineLimit(1)
      if let onRemove {
        Button(action: onRemove) {
          Image(systemName: "xmark").font(.system(size: 8, weight: .bold))
        }
        .buttonStyle(.plain)
        .help("Remove")
      }
    }
    .font(.caption2)
    .foregroundStyle(.secondary)
    .padding(.horizontal, 8)
    .padding(.vertical, 4)
    .background(Color.railAccent.opacity(0.1), in: Capsule())
    .help(reference)
  }
}

// MARK: - Composer

struct ChatComposer: View {
  @ObservedObject var drafts: ChatDrafts
  let tabID: UUID
  let mentions: [String]
  let project: String
  let modelName: String
  let activity: ChatPane.Activity?
  let canRun: Bool
  let activityTab: String?
  let onSend: () -> Void
  let onStop: () -> Void
  let onSettings: () -> Void

  @State private var highlighted = 0
  @FocusState private var focused: Bool

  private var draft: String { drafts[tabID].text }
  private var references: [String] { drafts[tabID].references }
  private var draftBinding: Binding<String> {
    Binding(get: { drafts[tabID].text }, set: { drafts[tabID].text = $0 })
  }

  private var query: String? { Mentions.query(in: draft) }
  private var matches: [String] {
    query.map { Mentions.matches($0, in: mentions, project: project) } ?? []
  }
  private var canSend: Bool {
    canRun && activity == nil
      && (!draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !references.isEmpty)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      if let activity { ChatActivityRow(activity: activity, otherTab: activityTab) }
      if !matches.isEmpty { picker }
      if !references.isEmpty { referenceChips }
      HStack(alignment: .bottom, spacing: 8) {
        TextField("Ask RAIL  ·  @ to mention", text: draftBinding, axis: .vertical)
          .textFieldStyle(.plain)
          .lineLimit(1...8)
          .focused($focused)
          .onSubmit(submit)
          .onKeyPress(.upArrow) { move(-1) }
          .onKeyPress(.downArrow) { move(1) }
          .onKeyPress(.tab) {
            guard !matches.isEmpty else { return .ignored }
            choose(highlighted)
            return .handled
          }
          .onKeyPress(.escape) {
            guard query != nil else { return .ignored }
            drafts[tabID].text += " "
            return .handled
          }
          .onChange(of: query) { highlighted = 0 }
        actionButton
      }
      .padding(.horizontal, 10)
      .padding(.vertical, 8)
      .background(Color.railCanvas, in: RoundedRectangle(cornerRadius: 9))
      Button(action: onSettings) {
        HStack(spacing: 4) {
          Text(modelName).lineLimit(1)
          Image(systemName: "slider.horizontal.3")
        }
        .font(.caption2)
        .foregroundStyle(.tertiary)
      }
      .buttonStyle(.plain)
      .help("Model settings")
    }
    .padding(.horizontal, 12)
    .padding(.top, 8)
    .padding(.bottom, 10)
    .onAppear { focused = true }
    .onChange(of: tabID) { focused = true }
  }

  @ViewBuilder private var actionButton: some View {
    if activity != nil {
      Button(action: onStop) {
        Image(systemName: "stop.circle.fill").font(.system(size: 18))
      }
      .buttonStyle(.plain)
      .foregroundStyle(activity?.stopping == true ? Color.secondary : Color.railAccent)
      .help("Stop")
      .keyboardShortcut(".", modifiers: .command)
    } else if canSend {
      Button(action: submit) {
        Image(systemName: "arrow.up.circle.fill").font(.system(size: 18))
      }
      .buttonStyle(.plain)
      .foregroundStyle(Color.railAccent)
      .help("Send")
      .transition(.opacity)
    }
  }

  private var picker: some View {
    VStack(alignment: .leading, spacing: 0) {
      ForEach(Array(matches.enumerated()), id: \.element) { index, path in
        let kind = MentionKind(path: path)
        Button {
          choose(index)
        } label: {
          HStack(spacing: 8) {
            Image(systemName: kind.symbol)
              .frame(width: 16)
              .foregroundStyle(Color.railAccent)
            VStack(alignment: .leading, spacing: 1) {
              Text((path as NSString).lastPathComponent).lineLimit(1)
              Text("\(kind.label) · \(path)")
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .lineLimit(1)
                .truncationMode(.middle)
            }
            Spacer(minLength: 0)
          }
          .font(.caption)
          .padding(.horizontal, 8)
          .padding(.vertical, 5)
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
    .background(Color.railCanvas, in: RoundedRectangle(cornerRadius: 8))
  }

  private var referenceChips: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: 6) {
        ForEach(references, id: \.self) { reference in
          ReferenceChip(reference: reference) {
            drafts[tabID].references.removeAll { $0 == reference }
          }
        }
      }
    }
  }

  private func submit() {
    if !matches.isEmpty { choose(highlighted) } else if canSend { onSend() }
  }

  private func move(_ step: Int) -> KeyPress.Result {
    guard !matches.isEmpty else { return .ignored }
    highlighted = (highlighted + step + matches.count) % matches.count
    return .handled
  }

  private func choose(_ index: Int) {
    guard matches.indices.contains(index) else { return }
    drafts[tabID].text = Mentions.insert(matches[index], into: draft)
    focused = true
  }
}

// MARK: - Messages

struct ChatMessageRow: View {
  let message: ChatMessage
  let root: URL
  let onBranch: () -> Void
  let onMention: (String) -> Void

  @State private var expanded = false
  private static let collapseAt = 2_400

  var body: some View {
    switch message.role {
    case .user: user
    case .assistant: assistant
    case .handoff: handoff
    case .note:
      Text(message.text)
        .font(.caption)
        .foregroundStyle(.tertiary)
        .frame(maxWidth: .infinity, alignment: .center)
        .textSelection(.enabled)
    }
  }

  private var user: some View {
    VStack(alignment: .trailing, spacing: 5) {
      if !message.text.isEmpty {
        Text(bounded)
          .textSelection(.enabled)
          .padding(.horizontal, 11)
          .padding(.vertical, 7)
          .background(Color.railCanvas, in: RoundedRectangle(cornerRadius: 10))
      }
      if !message.references.isEmpty {
        HStack(spacing: 5) {
          ForEach(Array(message.references.prefix(3).enumerated()), id: \.offset) { _, reference in
            ReferenceChip(reference: reference)
          }
        }
      }
      if message.references.count > 3 {
        Text("+\(message.references.count - 3) more")
          .font(.caption2)
          .foregroundStyle(.tertiary)
          .help(message.references.dropFirst(3).joined(separator: "\n"))
      }
      moreButton
    }
    .frame(maxWidth: .infinity, alignment: .trailing)
    .padding(.leading, 36)
    .contextMenu { menu }
  }

  private var assistant: some View {
    VStack(alignment: .leading, spacing: 10) {
      ForEach(Array(RailCards.segments(bounded).enumerated()), id: \.offset) { _, segment in
        switch segment {
        case .text(let text):
          Text(Self.markdown(text))
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
        case .cards(let cards):
          CardCarousel(cards: cards, root: root, onMention: onMention)
        }
      }
      moreButton
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .contextMenu { menu }
  }

  private var handoff: some View {
    VStack(spacing: 6) {
      HStack(spacing: 8) {
        line
        Text("Fresh context").font(.caption2).foregroundStyle(.tertiary).fixedSize()
        line
      }
      Text(message.text)
        .lineLimit(1).help(message.handoffDetails ?? message.text)
        .font(.caption)
        .italic()
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
        .textSelection(.enabled)
    }
    .padding(.vertical, 4)
  }

  private var line: some View { Rectangle().fill(Color.secondary.opacity(0.25)).frame(height: 1) }

  @ViewBuilder private var menu: some View {
    Button("Copy") {
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(message.text, forType: .string)
    }
    Button("Branch from here", action: onBranch)
  }

  @ViewBuilder private var moreButton: some View {
    if message.text.count > Self.collapseAt {
      Button(expanded ? "Show less" : "Show more") { expanded.toggle() }
        .buttonStyle(.borderless)
        .font(.caption)
    }
  }

  /// Very long messages are collapsed; cut at a line break so card fences stay whole where possible.
  private var bounded: String {
    guard !expanded, message.text.count > Self.collapseAt else { return message.text }
    let head = message.text.prefix(Self.collapseAt)
    let cut = head.lastIndex(of: "\n") ?? head.endIndex
    return String(head[..<cut]) + "\n…"
  }

  static func markdown(_ text: String) -> AttributedString {
    let options = AttributedString.MarkdownParsingOptions(
      interpretedSyntax: .inlineOnlyPreservingWhitespace)
    var result = (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    // Links stay inert: the chat never opens external URLs.
    for run in result.runs where run.link != nil { result[run.range].link = nil }
    return result
  }
}
