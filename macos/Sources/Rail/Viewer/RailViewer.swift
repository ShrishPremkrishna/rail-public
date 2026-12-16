import SwiftUI

/// Native viewer for one movie: AVFoundation playback, filmstrip timeline, frame/area/range
/// references for chat, trim and layer moves. Each instance plays on its own.
///
/// Keys (when focused): space play/pause, ←/→ step a frame, I/O set range in/out, esc clears.
struct RailViewer: View {
  let url: URL
  let revision: Date
  let layers: [RailLayer]
  let onReference: (String) -> Void
  let onTrim: ((Double, Double) -> Void)?
  let onMove: ((String, Double, Double) -> Void)?

  @StateObject private var model = ViewerModel()
  @State private var selection: ClosedRange<Double>?
  @State private var notice: String?
  @State private var noticeToken = 0
  @FocusState private var focused: Bool

  private struct LoadKey: Equatable {
    let url: URL
    let revision: Date
  }

  var body: some View {
    VStack(spacing: 0) {
      ViewerStage(
        model: model, layers: layers, onMove: onMove, send: send, focus: { focused = true }
      )
      .overlay(alignment: .top) { noticeChip }
      ViewerTimeline(model: model, layers: layers, selection: $selection, focus: { focused = true })
        .padding(.horizontal, 14)
        .padding(.top, 2)
      controls
    }
    .background(Color.railCanvas)
    .focusable()
    .focusEffectDisabled()
    .focused($focused)
    .onKeyPress(.space) {
      model.togglePlay()
      return .handled
    }
    .onKeyPress(.leftArrow) {
      model.step(frames: -1)
      return .handled
    }
    .onKeyPress(.rightArrow) {
      model.step(frames: 1)
      return .handled
    }
    .onKeyPress(.escape) {
      guard selection != nil else { return .ignored }
      selection = nil
      return .handled
    }
    .onKeyPress(characters: CharacterSet(charactersIn: "iIoO")) { press in
      guard model.isReady else { return .ignored }
      let t = model.currentSeconds
      if press.characters.lowercased() == "i" {
        selection = ViewerMath.range(
          t, selection?.upperBound ?? model.duration, duration: model.duration)
      } else {
        selection = ViewerMath.range(selection?.lowerBound ?? 0, t, duration: model.duration)
      }
      return .handled
    }
    .task(id: LoadKey(url: url, revision: revision)) {
      selection = nil
      await model.load(url: url)
    }
    .onDisappear { model.teardown() }
  }

  // MARK: Controls

  private var controls: some View {
    HStack(spacing: 8) {
      IconButton(
        symbol: model.isPlaying ? "pause.fill" : "play.fill", help: "Play or pause (space)"
      ) {
        model.togglePlay()
      }
      TimeReadout(clock: model.clock, duration: model.duration)
      Spacer(minLength: 6)
      if let sel = selection {
        ViewThatFits(in: .horizontal) {
          selectionActions(sel, labels: true, summary: true)
          selectionActions(sel, labels: true, summary: false)
          selectionActions(sel, labels: false, summary: false)
        }
      } else {
        Text("Click frame to reference · drag to mark an area or range")
          .font(.system(size: 11))
          .foregroundStyle(.tertiary)
          .lineLimit(1)
          .truncationMode(.tail)
      }
      IconButton(symbol: model.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill", help: "Mute")
      {
        model.isMuted.toggle()
      }
    }
    .disabled(!model.isReady)
    .padding(.horizontal, 10)
    .frame(height: 40)
  }

  private func selectionActions(_ sel: ClosedRange<Double>, labels: Bool, summary: Bool)
    -> some View
  {
    HStack(spacing: 4) {
      if summary {
        Text("\(ViewerText.clock(sel.lowerBound))–\(ViewerText.clock(sel.upperBound))")
          .font(.system(size: 11).monospacedDigit())
          .foregroundStyle(.secondary)
          .fixedSize()
          .padding(.trailing, 4)
      }
      QuietButton(
        title: "Play", symbol: "play", showsTitle: labels, help: "Play the selected range"
      ) {
        model.play(range: sel)
      }
      QuietButton(
        title: "Send to chat", symbol: "text.bubble", showsTitle: labels, prominent: true,
        help: "Reference this range in chat"
      ) {
        send(ViewerText.range(sel))
      }
      if let onTrim {
        QuietButton(
          title: "Trim", symbol: "scissors", showsTitle: labels,
          help: "Trim the video to this range"
        ) {
          onTrim(sel.lowerBound, sel.upperBound)
          selection = nil
          show("Trim requested")
        }
      }
      IconButton(symbol: "xmark", help: "Clear selection (esc)") { selection = nil }
    }
    .fixedSize()
  }

  @ViewBuilder
  private var noticeChip: some View {
    if let notice {
      Text(notice)
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(.primary)
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(Capsule().fill(Color.railPanel.opacity(0.92)))
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.08)))
        .padding(.top, 10)
        .transition(.opacity)
        .allowsHitTesting(false)
    }
  }

  // MARK: Actions

  private func send(_ text: String) {
    onReference(text)
    show("Added to chat")
  }

  private func show(_ text: String) {
    noticeToken &+= 1
    let token = noticeToken
    withAnimation(.easeOut(duration: 0.15)) { notice = text }
    Task { @MainActor in
      try? await Task.sleep(nanoseconds: 1_400_000_000)
      guard token == noticeToken else { return }
      withAnimation(.easeIn(duration: 0.25)) { notice = nil }
    }
  }
}

// MARK: - Small controls

private struct TimeReadout: View {
  @ObservedObject var clock: PlaybackClock
  let duration: Double

  var body: some View {
    HStack(spacing: 4) {
      Text(ViewerText.clock(clock.time)).foregroundStyle(.primary)
      Text("/").foregroundStyle(.tertiary)
      Text(ViewerText.clock(duration)).foregroundStyle(.secondary)
    }
    .font(.system(size: 11, weight: .medium).monospacedDigit())
    .fixedSize()
  }
}

private struct IconButton: View {
  let symbol: String
  let help: String
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      Image(systemName: symbol)
        .font(.system(size: 12, weight: .medium))
        .frame(width: 26, height: 26)
    }
    .buttonStyle(QuietButtonStyle())
    .help(help)
  }
}

private struct QuietButton: View {
  let title: String
  let symbol: String
  var showsTitle = true
  var prominent = false
  let help: String
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      HStack(spacing: 5) {
        Image(systemName: symbol).font(.system(size: 11, weight: .medium))
        if showsTitle { Text(title).font(.system(size: 12, weight: .medium)) }
      }
      .padding(.horizontal, showsTitle ? 8 : 0)
      .frame(minWidth: 26, minHeight: 26)
    }
    .buttonStyle(QuietButtonStyle(prominent: prominent))
    .help(help)
  }
}

private struct QuietButtonStyle: ButtonStyle {
  var prominent = false

  func makeBody(configuration: Configuration) -> some View {
    QuietButtonBody(configuration: configuration, prominent: prominent)
  }

  private struct QuietButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let prominent: Bool
    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
      configuration.label
        .foregroundStyle(
          prominent ? Color.railAccent : (hovering ? Color.primary : Color.secondary)
        )
        .background(
          RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(
              Color.white.opacity(
                configuration.isPressed ? 0.14 : hovering ? 0.08 : prominent ? 0.05 : 0))
        )
        .contentShape(Rectangle())
        .opacity(isEnabled ? 1 : 0.4)
        .onHover { hovering = $0 && isEnabled }
        .animation(.easeOut(duration: 0.12), value: hovering)
    }
  }
}
