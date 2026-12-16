import AVFoundation
import Combine
import SwiftUI

/// Current playback time, kept apart from `ViewerModel` so only the few views that
/// show the playhead re-render while playing.
@MainActor
final class PlaybackClock: ObservableObject {
  @Published var time: Double = 0
}

/// Owns one AVPlayer and its observers for a single viewer. Not shared, not synced.
@MainActor
final class ViewerModel: ObservableObject {
  let player = AVPlayer()
  let clock = PlaybackClock()

  @Published private(set) var duration: Double = 0
  @Published private(set) var presentationSize = CGSize(width: 9, height: 16)
  @Published private(set) var isPlaying = false
  @Published private(set) var isReady = false
  @Published private(set) var failure: String?
  @Published private(set) var thumbnails: [CGImage?] = []
  /// Bumps on every load so stale async work can tell it is stale.
  @Published private(set) var generation = 0
  @Published var isMuted = false { didSet { player.isMuted = isMuted } }

  private var asset: AVURLAsset?
  private var loadedURL: URL?
  private var timeObserver: Any?
  private var boundaryObserver: Any?
  private var statusSubscription: AnyCancellable?
  private var seekInFlight = false
  private var pendingSeek: Double?
  private var playAfterSeek = false

  init() {
    player.actionAtItemEnd = .pause
    player.preventsDisplaySleepDuringVideoPlayback = true
    statusSubscription = player.publisher(for: \.timeControlStatus)
      .receive(on: DispatchQueue.main)
      .sink { [weak self] status in
        MainActor.assumeIsolated { self?.isPlaying = status != .paused }
      }
  }

  /// Time to use for references: exact when settled, the scrub target while seeking.
  var currentSeconds: Double {
    if seekInFlight || pendingSeek != nil { return clock.time }
    let t = player.currentTime().seconds
    return t.isFinite ? ViewerMath.clamp(t, 0, duration) : clock.time
  }

  // MARK: Loading

  /// Loads (or reloads, for a replaced file at the same URL) the movie. Keeps the
  /// playhead when the URL is unchanged.
  func load(url: URL) async {
    let keep = url == loadedURL ? clock.time : 0
    generation &+= 1
    let token = generation
    stopRange()
    player.pause()
    playAfterSeek = false
    isReady = false
    failure = nil
    loadedURL = url
    let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
    self.asset = asset
    do {
      let length = try await asset.load(.duration).seconds
      var size = CGSize(width: 9, height: 16)
      if let track = try await asset.loadTracks(withMediaType: .video).first {
        let (natural, transform) = try await track.load(.naturalSize, .preferredTransform)
        let r = CGRect(origin: .zero, size: natural).applying(transform)
        if abs(r.width) > 0, abs(r.height) > 0 {
          size = CGSize(width: abs(r.width), height: abs(r.height))
        }
      }
      guard token == generation, !Task.isCancelled else { return }
      duration = length.isFinite ? max(0, length) : 0
      presentationSize = size
      player.replaceCurrentItem(with: AVPlayerItem(asset: asset))
      player.isMuted = isMuted
      installTimeObserver()
      isReady = true
      seek(to: min(keep, duration))
    } catch {
      guard token == generation else { return }
      player.replaceCurrentItem(with: nil)
      self.asset = nil
      duration = 0
      thumbnails = []
      clock.time = 0
      failure =
        FileManager.default.fileExists(atPath: url.path)
        ? "This video can't be played." : "Video not found."
    }
  }

  /// Releases the item, observers and pending work. Safe to call repeatedly; a later
  /// `load` sets everything up again.
  func teardown() {
    generation &+= 1
    stopRange()
    player.pause()
    if let timeObserver { player.removeTimeObserver(timeObserver) }
    timeObserver = nil
    player.replaceCurrentItem(with: nil)
    asset = nil
    isReady = false
    thumbnails = []
    pendingSeek = nil
    playAfterSeek = false
  }

  private func installTimeObserver() {
    guard timeObserver == nil else { return }
    timeObserver = player.addPeriodicTimeObserver(
      forInterval: CMTime(value: 1, timescale: 30), queue: .main
    ) { [weak self] time in
      MainActor.assumeIsolated {
        guard let self, !self.seekInFlight, self.pendingSeek == nil else { return }
        let t = time.seconds
        if t.isFinite, abs(t - self.clock.time) > 0.0005 {
          self.clock.time = ViewerMath.clamp(t, 0, self.duration)
        }
      }
    }
  }

  // MARK: Thumbnails

  /// Generates `count` evenly spaced thumbnails `pixelHeight` tall. Fills in as they
  /// arrive on first load; on a resize swaps the whole strip at once to avoid flicker.
  func makeThumbnails(count: Int, pixelHeight: CGFloat) async {
    guard let asset, isReady, duration > 0, count > 0 else { return }
    let token = generation
    let step = duration / Double(count)
    let aspect = presentationSize.width / max(presentationSize.height, 1)
    let generator = AVAssetImageGenerator(asset: asset)
    generator.appliesPreferredTrackTransform = true
    generator.maximumSize = CGSize(width: (pixelHeight * aspect).rounded(.up), height: pixelHeight)
    let tolerance = CMTime(seconds: step / 2, preferredTimescale: 600)
    generator.requestedTimeToleranceBefore = tolerance
    generator.requestedTimeToleranceAfter = tolerance
    let times = (0..<count).map {
      CMTime(seconds: (Double($0) + 0.5) * step, preferredTimescale: 600)
    }

    let progressive = thumbnails.isEmpty
    var fresh = [CGImage?](repeating: nil, count: count)
    if progressive { thumbnails = fresh }
    await withTaskCancellationHandler {
      for await result in generator.images(for: times) {
        if Task.isCancelled || token != generation { break }
        guard let image = try? result.image else { continue }
        let index = Int((result.requestedTime.seconds / step - 0.5).rounded())
        guard fresh.indices.contains(index) else { continue }
        fresh[index] = image
        if progressive { thumbnails = fresh }
      }
    } onCancel: {
      generator.cancelAllCGImageGeneration()
    }
    if !Task.isCancelled, token == generation, !progressive { thumbnails = fresh }
  }

  // MARK: Transport

  func togglePlay() {
    if isPlaying {
      pause()
      return
    }
    guard isReady else { return }
    stopRange()
    if duration > 0, currentSeconds >= duration - 0.05 { seek(to: 0) }
    play()
  }

  func pause() {
    playAfterSeek = false
    stopRange()
    player.pause()
  }

  /// Plays `range` once, then stops at its end.
  func play(range: ClosedRange<Double>) {
    guard isReady else { return }
    stopRange()
    player.pause()
    seek(to: range.lowerBound)
    let end = CMTime(seconds: range.upperBound, preferredTimescale: 600)
    boundaryObserver = player.addBoundaryTimeObserver(forTimes: [NSValue(time: end)], queue: .main)
    { [weak self] in
      MainActor.assumeIsolated { self?.pause() }
    }
    play()
  }

  func step(frames: Int) {
    guard isReady, let item = player.currentItem else { return }
    pause()
    if item.canStepForward || item.canStepBackward { item.step(byCount: frames) }
  }

  /// Exact seek that coalesces while scrubbing: only the latest target runs next.
  func seek(to seconds: Double) {
    guard isReady else { return }
    let target = ViewerMath.clamp(seconds, 0, duration)
    clock.time = target
    pendingSeek = target
    if !seekInFlight { runSeek() }
  }

  private func play() {
    if seekInFlight || pendingSeek != nil { playAfterSeek = true } else { player.play() }
  }

  private func runSeek() {
    guard let target = pendingSeek else { return }
    pendingSeek = nil
    seekInFlight = true
    player.seek(
      to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: .zero,
      toleranceAfter: .zero
    ) { [weak self] _ in
      Task { @MainActor in self?.seekFinished() }
    }
  }

  private func seekFinished() {
    seekInFlight = false
    if pendingSeek != nil {
      runSeek()
      return
    }
    if playAfterSeek {
      playAfterSeek = false
      player.play()
    }
  }

  private func stopRange() {
    if let boundaryObserver { player.removeTimeObserver(boundaryObserver) }
    boundaryObserver = nil
  }
}
