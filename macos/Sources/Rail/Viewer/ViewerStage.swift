import SwiftUI

/// The picture. Click to point at a spot, drag to mark an area.
struct ViewerStage: View {
  @ObservedObject var model: ViewerModel
  let send: (Moment) -> Void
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
    .onChange(of: model.generation) { mark = nil }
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
          let moved = hypot(
            value.location.x - value.startLocation.x, value.location.y - value.startLocation.y)
          if moved < 4 {
            let p = ViewerMath.normalized(value.startLocation, in: size)
            mark = .point(p)
            markTime = time
            send(.point(p, at: time))
          } else {
            let r = ViewerMath.normalizedRect(
              from: value.startLocation, to: value.location, in: size)
            guard r.width > 0, r.height > 0 else { return }
            mark = .rect(r)
            markTime = time
            send(.area(r, at: time))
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
