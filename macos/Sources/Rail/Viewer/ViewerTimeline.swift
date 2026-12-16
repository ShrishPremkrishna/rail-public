import SwiftUI

/// Filmstrip with playhead and range selection, plus layer lanes underneath.
/// Click seeks, drag selects a range (grab an edge to adjust it), hover previews.
struct ViewerTimeline: View {
  @ObservedObject var model: ViewerModel
  let layers: [RailLayer]
  @Binding var selection: ClosedRange<Double>?
  let focus: () -> Void

  static let stripHeight: CGFloat = 44
  private static let laneHeight: CGFloat = 11
  private static let laneGap: CGFloat = 2
  private static let maxLanes = 5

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
    VStack(spacing: 6) {
      GeometryReader { geo in strip(width: geo.size.width) }
        .frame(height: Self.stripHeight)
      let lanes = ViewerMath.lanes(for: layers, maxLanes: Self.maxLanes)
      if !lanes.isEmpty, model.duration > 0 {
        GeometryReader { geo in laneView(lanes, width: geo.size.width) }
          .frame(height: CGFloat(lanes.count) * (Self.laneHeight + Self.laneGap) - Self.laneGap)
      }
    }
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
        Text(ViewerText.clock(time(at: hx, width: width)))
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

  // MARK: Lanes

  private func laneView(_ lanes: [[RailLayer]], width: CGFloat) -> some View {
    VStack(alignment: .leading, spacing: Self.laneGap) {
      ForEach(Array(lanes.enumerated()), id: \.offset) { _, lane in
        ZStack(alignment: .topLeading) {
          // Fixes the lane's origin at time 0; bars are placed relative to it.
          Color.clear.frame(width: width, height: Self.laneHeight)
          ForEach(lane) { layer in
            let lo = ViewerMath.clamp(layer.start, 0, model.duration)
            let hi = ViewerMath.clamp(layer.end, 0, model.duration)
            if hi > lo { laneBar(layer, lo: lo, hi: hi, width: width) }
          }
        }
        .frame(width: width, height: Self.laneHeight, alignment: .topLeading)
      }
    }
  }

  /// One layer's span: tinted bar with its kind icon and name where it fits.
  private func laneBar(_ layer: RailLayer, lo: Double, hi: Double, width: CGFloat) -> some View {
    let x0 = x(for: lo, width: width)
    let w = max(x(for: hi, width: width) - x0 - 1, 3)
    let tint = layer.tint
    let selected = isSelected(layer)
    return RoundedRectangle(cornerRadius: 3, style: .continuous)
      .fill(tint.opacity(selected ? 0.42 : 0.18))
      .frame(width: w, height: Self.laneHeight)
      .overlay(alignment: .leading) {
        HStack(spacing: 3) {
          Image(systemName: layer.symbol).font(.system(size: 7, weight: .semibold))
          if w >= 44 {
            Text(layer.displayName).font(.system(size: 9, weight: .medium)).lineLimit(1)
          }
        }
        .foregroundStyle(tint.opacity(selected ? 1 : 0.85))
        .padding(.horizontal, 4)
        .opacity(w >= 18 ? 1 : 0)
      }
      .overlay {
        RoundedRectangle(cornerRadius: 3, style: .continuous)
          .strokeBorder(tint.opacity(selected ? 0.9 : 0.3), lineWidth: 1)
      }
      .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
      .contentShape(Rectangle())
      // A real layout shift (unlike offset), so hit-testing and tooltips land on the bar.
      .alignmentGuide(HorizontalAlignment.leading) { _ in -x0 }
      .help(laneHelp(layer))
      .onTapGesture {
        focus()
        model.pause()
        selection = ViewerMath.range(lo, hi, duration: model.duration, minimum: 0.001)
        model.seek(to: lo)
      }
  }

  private func laneHelp(_ layer: RailLayer) -> String {
    var parts = ["\(layer.type.capitalized) \u{201C}\(layer.displayName)\u{201D}"]
    if layer.displayName != layer.id { parts.append("id \(layer.id)") }
    parts.append(
      "\(ViewerText.clock(layer.start))–\(ViewerText.clock(layer.end)) (\(ViewerText.seconds(layer.end - layer.start)))"
    )
    if layer.isMovable {
      parts.append("center \(ViewerText.number(layer.x)), \(ViewerText.number(layer.y))")
    }
    return parts.joined(separator: " · ") + "\nClick to select this span."
  }

  private func isSelected(_ layer: RailLayer) -> Bool {
    guard let sel = selection else { return false }
    return abs(sel.lowerBound - max(layer.start, 0)) < 0.001
      && abs(sel.upperBound - min(layer.end, model.duration)) < 0.001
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
