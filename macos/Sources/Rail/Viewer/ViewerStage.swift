import SwiftUI

/// The picture: click references a frame and point, drag references an area, and
/// active layers show handles (while paused) that can be moved or clicked.
struct ViewerStage: View {
  @ObservedObject var model: ViewerModel
  let layers: [RailLayer]
  let onMove: ((String, Double, Double) -> Void)?
  let send: (String) -> Void
  let focus: () -> Void

  fileprivate enum Mark: Equatable {
    case point(CGPoint)
    case rect(CGRect)
  }

  @State private var dragStart: CGPoint?
  @State private var dragNow: CGPoint?
  @State private var dragTime: Double = 0
  @State private var mark: Mark?
  @State private var markTime: Double = 0
  @State private var placed: [String: CGPoint] = [:]

  var body: some View {
    GeometryReader { geo in
      let frame = ViewerMath.fittedRect(
        aspect: model.presentationSize,
        in: CGRect(origin: .zero, size: geo.size).insetBy(dx: 14, dy: 14))
      ZStack {
        PlayerSurface(player: model.player)
          .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
          .opacity(model.isReady ? 1 : 0)
        surface(size: frame.size)
        if model.isReady, !model.isPlaying {
          LayerHandles(
            clock: model.clock, layers: layers, size: frame.size,
            placed: $placed, onMove: onMove, onPick: { send(ViewerText.layer($0)) })
        }
      }
      .frame(width: frame.width, height: frame.height)
      .position(x: frame.midX, y: frame.midY)
    }
    .overlay {
      if let failure = model.failure {
        Label(failure, systemImage: "exclamationmark.triangle")
          .font(.system(size: 12)).foregroundStyle(.secondary)
      } else if !model.isReady {
        ProgressView().controlSize(.small)
      }
    }
    .onChange(of: layers) { placed = [:] }
    .onChange(of: model.generation) {
      mark = nil
      placed = [:]
    }
    .onChange(of: model.isPlaying) { _, playing in if playing { mark = nil } }
  }

  private func surface(size: CGSize) -> some View {
    ZStack(alignment: .topLeading) {
      Color.clear.contentShape(Rectangle())
      if let start = dragStart, let now = dragNow, hypot(now.x - start.x, now.y - start.y) >= 4 {
        let r = CGRect(
          x: min(start.x, now.x), y: min(start.y, now.y),
          width: abs(now.x - start.x), height: abs(now.y - start.y)
        ).intersection(CGRect(origin: .zero, size: size))
        Self.areaBox(r)
      } else if let mark {
        MarkView(clock: model.clock, mark: mark, time: markTime, size: size)
      }
    }
    .frame(width: size.width, height: size.height)
    .gesture(
      DragGesture(minimumDistance: 0)
        .onChanged { value in
          guard model.isReady else { return }
          if dragStart == nil {
            model.pause()
            dragTime = model.currentSeconds
            mark = nil
            focus()
          }
          dragStart = value.startLocation
          dragNow = value.location
        }
        .onEnded { value in
          defer {
            dragStart = nil
            dragNow = nil
          }
          guard model.isReady, dragStart != nil else { return }
          let time = dragTime
          let active = layers.filter { $0.isActive(at: time) }
          let moved = hypot(
            value.location.x - value.startLocation.x, value.location.y - value.startLocation.y)
          if moved < 4 {
            let p = ViewerMath.normalized(value.startLocation, in: size)
            mark = .point(p)
            markTime = time
            send(ViewerText.frame(time: time, point: p, active: active))
          } else {
            let r = ViewerMath.normalizedRect(
              from: value.startLocation, to: value.location, in: size)
            guard r.width > 0, r.height > 0 else { return }
            mark = .rect(r)
            markTime = time
            send(ViewerText.area(time: time, rect: r, active: active))
          }
        }
    )
    .onContinuousHover { phase in
      switch phase {
      case .active: NSCursor.crosshair.set()
      case .ended: NSCursor.arrow.set()
      }
    }
  }

  fileprivate static func areaBox(_ rect: CGRect) -> some View {
    Rectangle()
      .fill(Color.railAccent.opacity(0.12))
      .overlay(Rectangle().strokeBorder(Color.railAccent, lineWidth: 1.5))
      .frame(width: max(rect.width, 1), height: max(rect.height, 1))
      .offset(x: rect.minX, y: rect.minY)
      .allowsHitTesting(false)
  }
}

/// The last referenced point or area, shown only while the playhead stays on its frame.
private struct MarkView: View {
  @ObservedObject var clock: PlaybackClock
  let mark: ViewerStage.Mark
  let time: Double
  let size: CGSize

  var body: some View {
    if abs(clock.time - time) < 0.02 {
      switch mark {
      case .rect(let n):
        ViewerStage.areaBox(
          CGRect(
            x: n.minX * size.width, y: n.minY * size.height,
            width: n.width * size.width, height: n.height * size.height))
      case .point(let p):
        Circle().strokeBorder(Color.railAccent, lineWidth: 1.5)
          .background(Circle().fill(Color.railAccent.opacity(0.18)))
          .frame(width: 16, height: 16)
          .position(x: p.x * size.width, y: p.y * size.height)
          .allowsHitTesting(false)
      }
    }
  }
}

/// Move handles for the movable layers active at the playhead (text, captions, images,
/// picture-in-picture video; never the full-frame video or sound). Each handle sits beside
/// its layer on a short leader to a dot at the exact anchor, so it never covers letters.
/// Separate view so only it follows the clock.
private struct LayerHandles: View {
  @ObservedObject var clock: PlaybackClock
  let layers: [RailLayer]
  let size: CGSize
  @Binding var placed: [String: CGPoint]
  let onMove: ((String, Double, Double) -> Void)?
  let onPick: (RailLayer) -> Void

  private static let space = "railViewerStage"
  @State private var dragID: String?
  @State private var dragPoint: CGPoint = .zero
  @State private var hoverID: String?

  var body: some View {
    ZStack(alignment: .topLeading) {
      ForEach(layers.filter { $0.isMovable && $0.isActive(at: clock.time) }) { layer in
        guide(layer)
      }
      ForEach(layers.filter { $0.isMovable && $0.isActive(at: clock.time) }) { layer in
        let a = anchor(of: layer)
        let h = ViewerMath.handlePoint(anchor: a, halfHeight: halfHeight(layer), in: size)
        handle(layer).position(h)
      }
    }
    .frame(width: size.width, height: size.height)
    .coordinateSpace(.named(Self.space))
  }

  /// Anchor in view points: the live drag position, else the last move sent, else the recipe's.
  private func anchor(of layer: RailLayer) -> CGPoint {
    let p = dragID == layer.id ? dragPoint : (placed[layer.id] ?? CGPoint(x: layer.x, y: layer.y))
    return CGPoint(x: ViewerMath.clamp(p.x) * size.width, y: ViewerMath.clamp(p.y) * size.height)
  }

  private func halfHeight(_ layer: RailLayer) -> CGFloat? {
    layer.box.map { $0.height * size.height / 2 }
  }

  /// Anchor dot, leader line and (while hovered or dragged) the layer's box. Not hit-testable.
  private func guide(_ layer: RailLayer) -> some View {
    let a = anchor(of: layer)
    let h = ViewerMath.handlePoint(anchor: a, halfHeight: halfHeight(layer), in: size)
    let tint = layer.tint
    let emphasized = dragID == layer.id || hoverID == layer.id
    return ZStack(alignment: .topLeading) {
      if emphasized, let box = layer.box {
        let w = box.width * size.width
        let ht = box.height * size.height
        Rectangle()
          .strokeBorder(tint.opacity(0.8), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
          .frame(width: w, height: ht)
          .position(a)
      }
      Path { path in
        path.move(to: a)
        path.addLine(to: h)
      }
      .stroke(tint.opacity(emphasized ? 0.85 : 0.45), lineWidth: 1)
      Circle()
        .fill(Color.white)
        .overlay(Circle().strokeBorder(Color.black.opacity(0.6), lineWidth: 1))
        .frame(width: 5, height: 5)
        .position(a)
    }
    .frame(width: size.width, height: size.height)
    .allowsHitTesting(false)
  }

  private func handle(_ layer: RailLayer) -> some View {
    let tint = layer.tint
    let emphasized = dragID == layer.id || hoverID == layer.id
    return Image(systemName: onMove == nil ? layer.symbol : "arrow.up.and.down.and.arrow.left.and.right")
      .font(.system(size: 8, weight: .bold))
      .foregroundStyle(tint)
      .frame(width: 18, height: 18)
      .background(Circle().fill(Color.black.opacity(emphasized ? 0.75 : 0.55)))
      .overlay(Circle().strokeBorder(tint.opacity(emphasized ? 0.95 : 0.5), lineWidth: 1))
      .contentShape(Circle().inset(by: -3))
      .overlay(alignment: .leading) {
        if emphasized {
          Text(layer.displayName == layer.id ? layer.type : "\(layer.type) · \(layer.displayName)")
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(.white)
            .lineLimit(1)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(Capsule().fill(Color.black.opacity(0.72)))
            .frame(maxWidth: 180, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .offset(x: 24)
            .allowsHitTesting(false)
        }
      }
      .help(
        "\(layer.type.capitalized) \(layer.displayName) · \(ViewerText.clock(layer.start))–\(ViewerText.clock(layer.end))"
          + (onMove == nil ? "\nClick to reference." : "\nDrag to move, click to reference.")
      )
      .onHover { inside in
        if inside { hoverID = layer.id } else if hoverID == layer.id { hoverID = nil }
      }
      .gesture(
        DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.space))
          .onChanged { value in
            guard onMove != nil, hypot(value.translation.width, value.translation.height) >= 3
            else { return }
            // The anchor moves by exactly the pointer's travel; the handle keeps its offset.
            let p = placed[layer.id] ?? CGPoint(x: layer.x, y: layer.y)
            dragID = layer.id
            dragPoint = CGPoint(
              x: ViewerMath.clamp(ViewerMath.clamp(p.x) + value.translation.width / max(size.width, 1)),
              y: ViewerMath.clamp(ViewerMath.clamp(p.y) + value.translation.height / max(size.height, 1)))
          }
          .onEnded { _ in
            if dragID == layer.id, let onMove {
              let p = dragPoint
              placed[layer.id] = p
              dragID = nil
              onMove(layer.id, p.x, p.y)
            } else {
              dragID = nil
              onPick(layer)
            }
          }
      )
  }
}
