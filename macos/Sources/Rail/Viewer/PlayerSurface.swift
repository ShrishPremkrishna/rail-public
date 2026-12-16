import AVFoundation
import SwiftUI

/// Bare AVPlayerLayer, no system controls. Mouse input is handled by SwiftUI above it.
struct PlayerSurface: NSViewRepresentable {
  let player: AVPlayer

  func makeNSView(context: Context) -> PlayerLayerView {
    let view = PlayerLayerView()
    view.playerLayer.player = player
    return view
  }

  func updateNSView(_ view: PlayerLayerView, context: Context) {
    if view.playerLayer.player !== player { view.playerLayer.player = player }
  }

  static func dismantleNSView(_ view: PlayerLayerView, coordinator: ()) {
    view.playerLayer.player = nil
  }
}

final class PlayerLayerView: NSView {
  let playerLayer = AVPlayerLayer()

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    playerLayer.videoGravity = .resizeAspect
    playerLayer.backgroundColor = NSColor.black.cgColor
    layer?.addSublayer(playerLayer)
  }

  required init?(coder: NSCoder) { nil }

  override func layout() {
    super.layout()
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    playerLayer.frame = bounds
    CATransaction.commit()
  }

  override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
