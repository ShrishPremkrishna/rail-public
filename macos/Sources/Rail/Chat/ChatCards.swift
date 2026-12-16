import AVFoundation
import AVKit
import ImageIO
import SwiftUI

/// Carousel of preview cards with real previews: image thumbnails, playable sound, and movie
/// posters that play inline. Arrows page one card at a time and enable only where there is
/// somewhere to go. Each card can be added to the next message to choose it. Files resolve only
/// inside the RAIL root.
struct CardCarousel: View {
  let cards: [RailCard]
  let root: URL
  let onMention: (String) -> Void

  @State private var current = 0

  var body: some View {
    if cards.indices.contains(current) {
      let card = cards[current]
      VStack(spacing: 8) {
        CardView(card: card, url: RailCards.resolve(card.path, root: root), onMention: onMention)
          .id(current)
        if cards.count > 1 {
          HStack(spacing: 12) {
            arrow("chevron.left", help: "Previous", to: current - 1)
            dots
            arrow("chevron.right", help: "Next", to: current + 1)
          }
        }
      }.frame(maxWidth: .infinity)
        .onChange(of: cards) { current = 0 }
    }
  }

  private func arrow(_ symbol: String, help: String, to index: Int) -> some View {
    Button {
      current = index
    } label: {
      Image(systemName: symbol)
        .font(.system(size: 11, weight: .semibold))
        .foregroundStyle(.white)
        .frame(width: 26, height: 26)
        .background(.black.opacity(0.55), in: Circle())
        .overlay(Circle().strokeBorder(Color.white.opacity(0.12)))
        .contentShape(Circle())
    }
    .buttonStyle(.plain)
    .help(help)
    .disabled(!cards.indices.contains(index))
    .opacity(cards.indices.contains(index) ? 1 : 0.24)
    .accessibilityLabel(help)
  }

  private var dots: some View {
    HStack(spacing: 5) {
      ForEach(cards.indices, id: \.self) { index in
        Circle()
          .fill(index == current ? Color.railAccent : Color.secondary.opacity(0.3))
          .frame(width: 5, height: 5)
      }
      Text("\(current + 1) of \(cards.count)")
        .font(.caption2)
        .monospacedDigit()
        .foregroundStyle(.tertiary)
        .padding(.leading, 3)
    }
    .animation(.easeOut(duration: 0.2), value: current)
  }
}

private struct CardView: View {
  let card: RailCard
  let url: URL?
  let onMention: (String) -> Void

  @State private var added = false
  private var height: CGFloat { card.kind == .audio ? 90 : 236 }

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      preview
        .frame(maxWidth: .infinity).frame(height: height)
        .background(Color.railCanvas)
        .clipShape(RoundedRectangle(cornerRadius: 8))
      HStack(alignment: .firstTextBaseline, spacing: 6) {
        Text(card.name)
          .font(.caption.weight(.medium))
          .lineLimit(1)
          .truncationMode(.middle)
        Spacer(minLength: 0)
        Button {
          onMention(card.path)
          withAnimation(.easeOut(duration: 0.15)) { added = true }
        } label: {
          Label(added ? "Added" : "Choose", systemImage: added ? "checkmark" : "plus")
            .font(.caption2)
            .labelStyle(.titleAndIcon)
            .foregroundStyle(added ? Color.secondary : Color.railAccent)
        }
        .buttonStyle(.plain)
        .help("Add to your next message")
      }
      if let note = card.note, !note.isEmpty {
        Text(ChatContext.oneLine(note, cap: 160))
          .font(.caption2)
          .foregroundStyle(.secondary)
          .lineLimit(2)
      }
    }
    .frame(maxWidth: 296, alignment: .leading)
    .help(card.path)
    .contextMenu {
      Button("Add to message") { onMention(card.path) }
      if let url {
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
      }
    }
  }

  @ViewBuilder private var preview: some View {
    switch (url, card.kind) {
    case (let url?, .image?): ImagePreview(url: url)
    case (let url?, .video?): MoviePreview(url: url)
    case (let url?, .audio?): CardSoundPreview(url: url)
    default: Placeholder(symbol: "questionmark.square.dashed", text: "File not found")
    }
  }
}

private struct Placeholder: View {
  let symbol: String
  var text: String?

  var body: some View {
    VStack(spacing: 6) {
      Image(systemName: symbol).font(.system(size: 20, weight: .light))
      if let text { Text(text).font(.caption2) }
    }
    .foregroundStyle(.tertiary)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

// MARK: - Image

private struct ImagePreview: View {
  let url: URL
  @State private var image: CGImage?
  @State private var failed = false

  var body: some View {
    Group {
      if let image {
        Image(decorative: image, scale: 2).resizable().scaledToFit()
      } else if failed {
        Placeholder(symbol: "photo", text: "No preview")
      } else {
        Color.clear
      }
    }
    .task(id: url) {
      image = await Thumbnails.image(url)
      failed = image == nil
    }
  }
}

// MARK: - Movie

private struct MoviePreview: View {
  let url: URL
  @State private var poster: CGImage?
  @State private var player: AVPlayer?

  var body: some View {
    ZStack {
      if let player {
        VideoPlayer(player: player)
      } else {
        if let poster {
          Image(decorative: poster, scale: 2).resizable().scaledToFit()
        }
        Button {
          let player = AVPlayer(url: url)
          self.player = player
          player.play()
        } label: {
          Image(systemName: "play.fill")
            .font(.system(size: 14))
            .foregroundStyle(.white)
            .frame(width: 34, height: 34)
            .background(.black.opacity(0.45), in: Circle())
        }
        .buttonStyle(.plain)
        .help("Play")
      }
    }
    .task(id: url) { poster = await Thumbnails.poster(url) }
    .onDisappear {
      player?.pause()
      player = nil
    }
  }
}

// MARK: - Sound

private struct CardSoundPreview: View {
  let url: URL
  @State private var player: AVPlayer?
  @State private var playing = false
  @State private var loading = false
  @State private var failed = false
  @State private var duration: Double?

  var body: some View {
    VStack(spacing: 8) {
      Button(action: toggle) {
        Group {
          if loading {
            ProgressView().controlSize(.small)
          } else {
            Image(systemName: failed ? "speaker.slash" : playing ? "pause.fill" : "play.fill")
          }
        }
        .font(.system(size: 15))
        .foregroundStyle(failed ? Color.secondary : Color.railAccent)
        .frame(width: 38, height: 38)
        .background(Color.railAccent.opacity(0.12), in: Circle())
      }
      .buttonStyle(.plain)
      .help(failed ? "Can't play this file here" : playing ? "Pause" : "Play")
      Text(failed ? "No preview" : duration.map { ChatActivityRow.elapsed($0.rounded(.up)) } ?? " ")
        .font(.caption2)
        .monospacedDigit()
        .foregroundStyle(.tertiary)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .task(id: url) {
      let seconds = try? await AVURLAsset(url: url).load(.duration).seconds
      duration = seconds.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
    }
    .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime)) { note in
      guard let item = note.object as? AVPlayerItem, item === player?.currentItem else { return }
      playing = false
      item.seek(to: .zero, completionHandler: nil)
    }
    .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemFailedToPlayToEndTime)) {
      note in
      guard let item = note.object as? AVPlayerItem, item === player?.currentItem else { return }
      playing = false
      failed = true
    }
    .onDisappear {
      player?.pause()
      playing = false
    }
  }

  private func toggle() {
    guard !failed, !loading else { return }
    if let player {
      if playing { player.pause() } else { player.play() }
      playing.toggle()
      return
    }
    loading = true
    Task { @MainActor in
      // SoundPreview.playable converts formats AVFoundation can't decode (such as .ogg).
      guard let playable = try? await SoundPreview.playable(url) else {
        loading = false
        failed = true
        return
      }
      let player = AVPlayer(url: playable)
      self.player = player
      loading = false
      player.play()
      playing = true
      if duration == nil {
        let seconds = try? await AVURLAsset(url: playable).load(.duration).seconds
        duration = seconds.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
      }
    }
  }
}

// MARK: - Thumbnails

/// Small decoded previews, cached by path and modification date so a replaced render refreshes.
private enum Thumbnails {
  static let maxPixels = 480
  nonisolated(unsafe) static let cache = NSCache<NSString, CGImage>()

  static func image(_ url: URL) async -> CGImage? {
    await cached(url, "image") {
      let options = [kCGImageSourceShouldCache: false] as CFDictionary
      guard let source = CGImageSourceCreateWithURL(url as CFURL, options) else { return nil }
      let thumb =
        [
          kCGImageSourceCreateThumbnailFromImageAlways: true,
          kCGImageSourceCreateThumbnailWithTransform: true,
          kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ] as CFDictionary
      return CGImageSourceCreateThumbnailAtIndex(source, 0, thumb)
    }
  }

  static func poster(_ url: URL) async -> CGImage? {
    await cached(url, "poster") {
      let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
      generator.appliesPreferredTrackTransform = true
      generator.maximumSize = CGSize(width: maxPixels, height: maxPixels)
      return try? await generator.image(at: CMTime(seconds: 0.3, preferredTimescale: 600)).image
    }
  }

  private static func cached(
    _ url: URL, _ kind: String, _ make: @escaping @Sendable () async -> CGImage?
  ) async -> CGImage? {
    let modified =
      (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)?
      .timeIntervalSince1970 ?? 0
    let key = "\(kind):\(url.path):\(modified)" as NSString
    if let hit = cache.object(forKey: key) { return hit }
    let image = await Task.detached(priority: .utility) { await make() }.value
    if let image { cache.setObject(image, forKey: key) }
    return image
  }
}
