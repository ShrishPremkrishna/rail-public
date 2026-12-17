import CoreGraphics
import Foundation

/// Geometry used by the viewer.
enum ViewerMath {
  static func clamp(_ value: Double, _ low: Double = 0, _ high: Double = 1) -> Double {
    guard value.isFinite else { return low }
    return min(max(value, low), max(low, high))
  }

  /// Largest rect with the given aspect centered in `bounds`.
  static func fittedRect(aspect: CGSize, in bounds: CGRect) -> CGRect {
    guard aspect.width > 0, aspect.height > 0, bounds.width > 0, bounds.height > 0 else {
      return CGRect(x: bounds.midX, y: bounds.midY, width: 0, height: 0)
    }
    let scale = min(bounds.width / aspect.width, bounds.height / aspect.height)
    let size = CGSize(
      width: (aspect.width * scale).rounded(), height: (aspect.height * scale).rounded())
    return CGRect(
      x: (bounds.midX - size.width / 2).rounded(), y: (bounds.midY - size.height / 2).rounded(),
      width: size.width, height: size.height)
  }

  /// Point in a view of `size` to normalized 0...1 coordinates, clamped.
  static func normalized(_ point: CGPoint, in size: CGSize) -> CGPoint {
    guard size.width > 0, size.height > 0 else { return .zero }
    return CGPoint(x: clamp(point.x / size.width), y: clamp(point.y / size.height))
  }

  /// Normalized rect spanned by two view points, clamped to the frame.
  static func normalizedRect(from a: CGPoint, to b: CGPoint, in size: CGSize) -> CGRect {
    let p = normalized(a, in: size)
    let q = normalized(b, in: size)
    return CGRect(x: min(p.x, q.x), y: min(p.y, q.y), width: abs(p.x - q.x), height: abs(p.y - q.y))
  }

  /// Normalized selection from two times; nil when too short to mean anything.
  static func range(_ a: Double, _ b: Double, duration: Double, minimum: Double = 0.04)
    -> ClosedRange<Double>?
  {
    let lo = clamp(min(a, b), 0, duration)
    let hi = clamp(max(a, b), 0, duration)
    return hi - lo >= minimum ? lo...hi : nil
  }
}

/// Something pointed at in a movie: a short label for people and exact wording for the agent.
struct Moment: Equatable {
  let label: String
  let detail: String

  static func frame(_ time: Double) -> Moment {
    Moment(label: short(time), detail: "the frame at \(seconds(time))")
  }

  static func point(_ point: CGPoint, at time: Double) -> Moment {
    Moment(
      label: short(time) + " spot",
      detail: "the spot \(percent(point.x)) across and \(percent(point.y)) down the frame at \(seconds(time))")
  }

  static func area(_ area: CGRect, at time: Double) -> Moment {
    Moment(
      label: short(time) + " area",
      detail:
        "the area from \(percent(area.minX)) to \(percent(area.maxX)) across and \(percent(area.minY)) to \(percent(area.maxY)) down the frame at \(seconds(time))"
    )
  }

  static func range(_ range: ClosedRange<Double>) -> Moment {
    Moment(
      label: short(range.lowerBound) + "–" + short(range.upperBound),
      detail: "from \(seconds(range.lowerBound)) to \(seconds(range.upperBound))")
  }

  static func seconds(_ value: Double) -> String { String(format: "%.2f s", value.isFinite ? value : 0) }
  private static func percent(_ value: Double) -> String { "\(Int((value * 100).rounded()))%" }
  static func short(_ value: Double) -> String {
    let total = Int(max(0, value.isFinite ? value : 0))
    return String(format: "%d:%02d", total / 60, total % 60)
  }

  /// `m:ss.cc`, or `h:mm:ss.cc` past an hour.
  static func clock(_ seconds: Double) -> String {
    let cs = Int((max(0, seconds.isFinite ? seconds : 0) * 100).rounded())
    let h = cs / 360_000
    let m = (cs / 6000) % 60
    let s = (cs / 100) % 60
    let c = cs % 100
    return h > 0
      ? String(format: "%d:%02d:%02d.%02d", h, m, s, c) : String(format: "%d:%02d.%02d", m, s, c)
  }
}
