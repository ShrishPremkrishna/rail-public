import CoreGraphics
import Foundation
import SwiftUI

/// One layer of the active recipe, on the displayed clock (seconds) with a normalized
/// center on the canvas (0...1, origin top-left). The optional fields mirror the recipe's
/// `w`, `h`, `label` and `text` keys; keep them when re-timing a layer (`retimed`).
struct RailLayer: Identifiable, Decodable, Equatable {
  let id: String
  let type: String
  let start: Double
  let end: Double
  let x: Double
  let y: Double
  /// Box as a fraction of the canvas; nil means the type's default (video 1x1, image 0.8x0.5).
  var w: Double? = nil
  var h: Double? = nil
  var label: String? = nil
  var text: String? = nil

  enum Kind {
    case video, image, text, captions, music, sfx, other

    /// Timeline row order.
    var rank: Int {
      switch self {
      case .video: return 0
      case .image, .text, .other: return 1
      case .captions: return 2
      case .music, .sfx: return 3
      }
    }
  }

  var kind: Kind {
    switch type.lowercased() {
    case "video", "broll": return .video
    case "image", "photo": return .image
    case "text", "title": return .text
    case "captions", "caption", "subtitles": return .captions
    case "music", "audio", "voice": return .music
    case "sfx", "sound": return .sfx
    default: return .other
    }
  }

  func isActive(at time: Double) -> Bool { time >= start && time < end }

  /// Same layer on another clock span, keeping every other field.
  func retimed(start: Double, end: Double) -> RailLayer {
    RailLayer(
      id: id, type: type, start: start, end: end, x: x, y: y, w: w, h: h, label: label, text: text)
  }

  /// The layer's box on the canvas when it has one (video and image layers).
  var box: CGSize? {
    switch kind {
    case .video: return CGSize(width: w ?? 1, height: h ?? 1)
    case .image: return CGSize(width: w ?? 0.8, height: h ?? 0.5)
    default: return w.flatMap { w in h.map { CGSize(width: w, height: $0) } }
    }
  }

  /// The main video track filling the canvas: never shown as movable.
  var isFullFrame: Bool {
    guard kind == .video, let box else { return false }
    return box.width >= 0.98 && box.height >= 0.98
  }

  /// Whether the viewer offers a move handle: placed visuals and picture-in-picture video.
  var isMovable: Bool {
    switch kind {
    case .image, .text, .captions: return true
    case .video: return !isFullFrame
    case .music, .sfx, .other: return false
    }
  }

  /// Short human name: the recipe label, else a text layer's first line, else the id.
  var displayName: String {
    for candidate in [label, text?.components(separatedBy: .newlines).first] {
      if let c = candidate?.trimmingCharacters(in: .whitespaces), !c.isEmpty { return c }
    }
    return id
  }

  var symbol: String {
    switch kind {
    case .video: return "film"
    case .image: return "photo"
    case .text: return "textformat"
    case .captions: return "captions.bubble"
    case .music: return "music.note"
    case .sfx: return "speaker.wave.2"
    case .other: return "square.stack"
    }
  }

  var tint: Color { ViewerMath.tint(for: kind) }
}

/// Pure geometry and layout used by the viewer.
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

  /// Packs layers into at most `maxLanes` rows so that layers in a row don't overlap
  /// where possible; overflow goes to the row that frees up first. Picture comes first,
  /// then overlays, captions and sound, so rows read top to bottom like the stack.
  static func lanes(for layers: [RailLayer], maxLanes: Int) -> [[RailLayer]] {
    guard maxLanes > 0 else { return [] }
    var lanes: [[RailLayer]] = []
    var ends: [Double] = []
    let ordered = layers.sorted {
      ($0.kind.rank, $0.start, $0.end, $0.id) < ($1.kind.rank, $1.start, $1.end, $1.id)
    }
    for layer in ordered {
      if let i = ends.firstIndex(where: { $0 <= layer.start + 1e-6 }) {
        lanes[i].append(layer)
        ends[i] = layer.end
      } else if lanes.count < maxLanes {
        lanes.append([layer])
        ends.append(layer.end)
      } else if let i = ends.indices.min(by: { ends[$0] < ends[$1] }) {
        lanes[i].append(layer)
        ends[i] = max(ends[i], layer.end)
      }
    }
    return lanes
  }

  /// Normalized selection from two times; nil when too short to mean anything.
  static func range(_ a: Double, _ b: Double, duration: Double, minimum: Double = 0.04)
    -> ClosedRange<Double>?
  {
    let lo = clamp(min(a, b), 0, duration)
    let hi = clamp(max(a, b), 0, duration)
    return hi - lo >= minimum ? lo...hi : nil
  }

  static func tint(for kind: RailLayer.Kind) -> Color {
    switch kind {
    case .text, .captions: return .railAccent
    case .image, .video: return Color(red: 0.56, green: 0.78, blue: 0.86)
    case .music, .sfx: return Color(red: 0.62, green: 0.84, blue: 0.66)
    case .other: return Color(white: 0.72)
    }
  }

  /// Where a move handle sits for an anchor at `anchor` (view points) in a frame of `size`:
  /// beside the content rather than on it, so it never covers letters. `halfHeight` is half
  /// the layer's height in points when known.
  static func handlePoint(anchor: CGPoint, halfHeight: CGFloat?, in size: CGSize) -> CGPoint {
    let reach = (halfHeight ?? max(16, size.height * 0.045)) + 14
    let above = anchor.y - reach
    let y = above >= 12 ? above : anchor.y + reach
    return CGPoint(x: anchor.x, y: min(max(y, 12), max(12, size.height - 12)))
  }
}

/// Plain-text references the viewer hands to chat. The caller adds which file this is.
enum ViewerText {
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

  static func seconds(_ value: Double) -> String {
    String(format: "%.3fs", value.isFinite ? value : 0)
  }

  static func number(_ value: Double) -> String {
    String(format: "%.3f", value.isFinite ? value : 0)
  }

  static let coordinateNote = "normalized frame coordinates, origin top-left"

  static func frame(time: Double, point: CGPoint, active: [RailLayer]) -> String {
    "Frame at \(clock(time)) (t=\(seconds(time))), point (\(number(point.x)), \(number(point.y))) in \(coordinateNote)."
      + activeSuffix(active)
  }

  static func area(time: Double, rect: CGRect, active: [RailLayer]) -> String {
    "Area at \(clock(time)) (t=\(seconds(time))): x \(number(rect.minX)) to \(number(rect.maxX)), "
      + "y \(number(rect.minY)) to \(number(rect.maxY)), center (\(number(rect.midX)), \(number(rect.midY))), "
      + "size \(number(rect.width)) x \(number(rect.height)), in \(coordinateNote)."
      + activeSuffix(active)
  }

  static func range(_ range: ClosedRange<Double>) -> String {
    "Range \(clock(range.lowerBound)) to \(clock(range.upperBound)) "
      + "(t=\(seconds(range.lowerBound)) to \(seconds(range.upperBound)), \(seconds(range.upperBound - range.lowerBound)) long)."
  }

  static func layer(_ layer: RailLayer) -> String {
    let name = layer.displayName == layer.id ? "" : ", \"\(layer.displayName)\""
    return "Layer \(layer.id) (\(layer.type)\(name)), \(seconds(layer.start)) to \(seconds(layer.end)), "
      + "center (\(number(layer.x)), \(number(layer.y))) in \(coordinateNote)."
  }

  private static func activeSuffix(_ active: [RailLayer]) -> String {
    guard !active.isEmpty else { return "" }
    return " Active layers: " + active.map { "\($0.id) (\($0.type))" }.joined(separator: ", ") + "."
  }
}
