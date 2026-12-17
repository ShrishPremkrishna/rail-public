import SwiftUI

/// Filmstrip with playhead and range selection.
/// Click seeks, drag selects a range (grab an edge to adjust it), hover previews.
struct ViewerTimeline: View {
  @ObservedObject var model: ViewerModel
  @Binding var selection: ClosedRange<Double>?
  let focus: () -> Void

  static let stripHeight: CGFloat = 44

  private enum DragMode {
    case pending(Double)
    case selecting(anchor: Double)
  }
  @State private var drag: DragMode?
  @State private var hoverX: CGFloat?

  private struct ThumbRequest: Equatable {
    let generation: Int
    let ready: Bool
    let count: Int
  }

  var body: some View {
    GeometryReader { geo in strip(width: geo.size.width) }
      .frame(height: Self.stripHeight)
      .disabled(!model.isReady)
  }

  // MARK: Strip

  private func strip(width: CGFloat) -> some View {
    let aspect = model.presentationSize.width / max(model.presentationSize.height, 1)
    let count = max(1, min(48, Int((width / max(Self.stripHeight * aspect, 8)).rounded(.up))))
    return ZStack(alignment: .topLeading) {
      thumbnails(width: width)
      selectionOverlay(width: width)
      StripPlayhead(
        clock: model.clock, duration: model.duration, width: width, height: Self.stripHeight)
    }
    .frame(width: width, height: Self.stripHeight)
    .contentShape(Rectangle())
    .gesture(scrubGesture(width: width))
    .onContinuousHover { phase in
      switch phase {
      case .active(let p): hoverX = p.x
      case .ended: hoverX = nil
      }
    }
    .overlay(alignment: .topLeading) { hoverPreview(width: width, aspect: aspect) }
    .task(id: ThumbRequest(generation: model.generation, ready: model.isReady, count: count)) {
      guard model.isReady else { return }
      try? await Task.sleep(nanoseconds: 200_000_000)  // settle while resizing
      guard !Task.isCancelled else { return }
      await model.makeThumbnails(count: count, pixelHeight: Self.stripHeight * 2)
    }
  }

  private func thumbnails(width: CGFloat) -> some View {
    let images = model.thumbnails
    let slot = images.isEmpty ? width : width / CGFloat(images.count)
    return HStack(spacing: 0) {
      ForEach(images.indices, id: \.self) { i in
        Group {
          if let image = images[i] {
            Image(decorative: image, scale: 2).resizable().aspectRatio(contentMode: .fill)
          } else {
            Color.railPanel
          }
        }
        .frame(width: slot, height: Self.stripHeight)
        .clipped()
      }
    }
    .frame(width: width, height: Self.stripHeight, alignment: .leading)
    .background(Color.railPanel)
    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Color.white.opacity(0.06)))
  }

  @ViewBuilder
  private func selectionOverlay(width: CGFloat) -> some View {
    if let sel = selection, model.duration > 0 {
      let x0 = x(for: sel.lowerBound, width: width)
      let x1 = x(for: sel.upperBound, width: width)
      ZStack(alignment: .topLeading) {
        Color.black.opacity(0.5).frame(width: max(0, x0), height: Self.stripHeight)
        Color.black.opacity(0.5).frame(width: max(0, width - x1), height: Self.stripHeight).offset(
          x: x1)
        RoundedRectangle(cornerRadius: 4, style: .continuous)
          .strokeBorder(Color.railAccent, lineWidth: 2)
          .frame(width: max(x1 - x0, 2), height: Self.stripHeight)
          .offset(x: x0)
        ForEach(0..<2, id: \.self) { i in
          Capsule().fill(Color.railAccent)
            .frame(width: 4, height: 18)
            .offset(x: (i == 0 ? x0 : x1) - 2, y: (Self.stripHeight - 18) / 2)
        }
      }
      // Offsets don't grow a ZStack: pin it to the strip so clipping keeps every part.
      .frame(width: width, height: Self.stripHeight, alignment: .topLeading)
      .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
      .allowsHitTesting(false)
    }
  }

  private func scrubGesture(width: CGFloat) -> some Gesture {
    DragGesture(minimumDistance: 0)
      .onChanged { value in
        let t = time(at: value.location.x, width: width)
        if drag == nil {
          model.pause()
          focus()
          drag =
            edgeAnchor(near: value.startLocation.x, width: width).map { .selecting(anchor: $0) }
            ?? .pending(time(at: value.startLocation.x, width: width))
        }
        if case .pending(let start) = drag, abs(value.translation.width) >= 3 {
          drag = .selecting(anchor: start)
        }
        if case .selecting(let anchor) = drag {
          selection = ViewerMath.range(anchor, t, duration: model.duration)
          model.seek(to: t)
        }
      }
      .onEnded { value in
        if case .pending = drag { model.seek(to: time(at: value.location.x, width: width)) }
        drag = nil
      }
  }

  /// If `x` grabs an edge of the selection, the opposite edge (the anchor to keep).
  private func edgeAnchor(near x: CGFloat, width: CGFloat) -> Double? {
    guard let sel = selection else { return nil }
    let x0 = self.x(for: sel.lowerBound, width: width)
    let x1 = self.x(for: sel.upperBound, width: width)
    if abs(x - x1) <= 6 { return sel.lowerBound }
    if abs(x - x0) <= 6 { return sel.upperBound }
    return nil
  }

  @ViewBuilder
  private func hoverPreview(width: CGFloat, aspect: CGFloat) -> some View {
    let images = model.thumbnails
    if let hx = hoverX, drag == nil, model.duration > 0, !images.isEmpty {
      let height: CGFloat = 84
      let w = min(max(height * aspect, 44), 150)
      let index = min(images.count - 1, max(0, Int(hx / max(width, 1) * CGFloat(images.count))))
      VStack(spacing: 4) {
        Group {
          if let image = images[index] {
            Image(decorative: image, scale: 2).resizable().aspectRatio(contentMode: .fill)
          } else {
            Color.railPanel
          }
        }
        .frame(width: w, height: height)
        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
        Text(Moment.clock(time(at: hx, width: width)))
          .font(.system(size: 10, weight: .medium).monospacedDigit())
          .foregroundStyle(.secondary)
      }
      .padding(4)
      .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.railPanel))
      .overlay(
        RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(
          Color.white.opacity(0.08))
      )
      .shadow(color: .black.opacity(0.35), radius: 8, y: 2)
      .fixedSize()
      .offset(x: min(max(hx - w / 2 - 4, 0), max(0, width - w - 8)), y: -(height + 34))
      .allowsHitTesting(false)
    }
  }

  // MARK: Mapping

  private func time(at x: CGFloat, width: CGFloat) -> Double {
    guard width > 0 else { return 0 }
    return ViewerMath.clamp(Double(x / width)) * model.duration
  }

  private func x(for time: Double, width: CGFloat) -> CGFloat {
    guard model.duration > 0 else { return 0 }
    return CGFloat(ViewerMath.clamp(time / model.duration)) * width
  }
}

/// Playhead line; the only part of the strip that follows the clock.
private struct StripPlayhead: View {
  @ObservedObject var clock: PlaybackClock
  let duration: Double
  let width: CGFloat
  let height: CGFloat

  var body: some View {
    let x = duration > 0 ? CGFloat(ViewerMath.clamp(clock.time / duration)) * width : 0
    RoundedRectangle(cornerRadius: 1)
      .fill(Color.white)
      .frame(width: 2, height: height + 6)
      .shadow(color: .black.opacity(0.6), radius: 1.5)
      .offset(x: min(max(x - 1, 0), max(0, width - 2)), y: -3)
      .allowsHitTesting(false)
  }
}
