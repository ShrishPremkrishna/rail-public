import AVFoundation
import ImageIO

/// Small decoded previews, cached by path and modification date so a replaced render refreshes.
enum Thumbnails {
  static let maxPixels = 640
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
