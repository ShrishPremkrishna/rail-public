import AVFoundation
import Combine
import SwiftUI

/// Current playback time, kept apart from `ViewerModel` so only the few views that
/// show the playhead re-render while playing.
@MainActor
final class PlaybackClock: ObservableObject {
  @Published var time: Double = 0
}

/// Owns one AVPlayer and its observers for a single viewer. An optional second viewer follows transport commands.
@MainActor
final class ViewerModel: ObservableObject {
  let player = AVPlayer()
  let clock = PlaybackClock()

  @Published var selection: ClosedRange<Double>?
  @Published private(set) var duration: Double = 0
  @Published private(set) var presentationSize = CGSize(width: 9, height: 16)
  @Published private(set) var isPlaying = false
  @Published private(set) var isReady = false
  @Published private(set) var failure: String?
  @Published private(set) var thumbnails: [CGImage?] = []
  /// Bumps on every load so stale async work can tell it is stale.
  @Published private(set) var generation = 0
  @Published var isMuted = false { didSet { player.isMuted = isMuted } }

  @Published private(set) var linked = false
  private weak var partner: ViewerModel?
  private var previousMute = false
  private var positions = [URL: Double]()

  func link(to main: ViewerModel) {
    guard main !== self else { return }
    unlink()
    main.unlink()
    main.pause()
    pause()
    previousMute = isMuted
    main.previousMute = main.isMuted
    partner = main
    main.partner = self
    linked = true
    main.linked = true
    isMuted = true
    main.isMuted = false
    seek(to: main.currentSeconds, sync: false)
  }

  func unlink() {
    guard let other = partner else { return }
    pause()
    partner = nil
    other.partner = nil
    linked = false
    other.linked = false
    isMuted = previousMute
    other.isMuted = other.previousMute
  }

  func switchAudio() {
    isMuted.toggle()
    partner?.isMuted = !isMuted
  }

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

  /// Remember the position of each movie when switching versions or reopening a file.
  func load(url: URL) async {
    selection = nil
    if let loadedURL, isReady { positions[loadedURL] = currentSeconds }
    let keep = positions[url] ?? 0
    partner?.pause(sync: false)
    resetSeeks()
    let token = generation
    stopRange()
    player.pause()
    isReady = false
    failure = nil
    if loadedURL != url { thumbnails = [] }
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
      seek(to: partner?.currentSeconds ?? keep, sync: false)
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
    selection = nil
    if let loadedURL, isReady { positions[loadedURL] = currentSeconds }
    unlink()
    resetSeeks()
    stopRange()
    player.pause()
    if let timeObserver { player.removeTimeObserver(timeObserver) }
    timeObserver = nil
    player.replaceCurrentItem(with: nil)
    asset = nil
    isReady = false
    thumbnails = []
  }

  private func resetSeeks() {
    generation &+= 1
    player.currentItem?.cancelPendingSeeks()
    seekInFlight = false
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
    if isPlaying || playAfterSeek {
      pause()
      return
    }
    guard isReady else { return }
    stopRange()
    if duration > 0, currentSeconds >= duration - 0.05 { seek(to: 0) }
    play()
  }

  func pause(sync: Bool = true) {
    if sync { partner?.pause(sync: false) }
    playAfterSeek = false
    stopRange()
    player.pause()
  }

  /// Plays `range` once, then stops at its end.
  func play(range: ClosedRange<Double>) {
    guard isReady else { return }
    pause()
    seek(to: range.lowerBound)
    let end = CMTime(seconds: range.upperBound, preferredTimescale: 600)
    boundaryObserver = player.addBoundaryTimeObserver(forTimes: [NSValue(time: end)], queue: .main)
    { [weak self] in
      MainActor.assumeIsolated { self?.pause() }
    }
    play()
  }

  func step(frames: Int, sync: Bool = true) {
    if sync { partner?.step(frames: frames, sync: false) }
    guard isReady, let item = player.currentItem else { return }
    pause()
    if item.canStepForward || item.canStepBackward { item.step(byCount: frames) }
  }

  /// Exact seek that coalesces while scrubbing: only the latest target runs next.
  func seek(to seconds: Double, sync: Bool = true) {
    guard isReady else { return }
    if sync { partner?.seek(to: seconds, sync: false) }
    let target = ViewerMath.clamp(seconds, 0, duration)
    clock.time = target
    pendingSeek = target
    if !seekInFlight { runSeek() }
  }

  private func play() {
    guard isReady else { return }
    if let partner, partner.isReady {
      partner.stopRange()
      playAfterSeek = true
      partner.playAfterSeek = true
      seek(to: currentSeconds)
      return
    }
    if seekInFlight || pendingSeek != nil { playAfterSeek = true } else { player.play() }
  }

  private func runSeek() {
    guard let target = pendingSeek else { return }
    pendingSeek = nil
    seekInFlight = true
    let token = generation
    player.seek(
      to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: .zero,
      toleranceAfter: .zero
    ) { [weak self] _ in
      Task { @MainActor in
        guard let self, self.generation == token else { return }
        self.seekFinished()
      }
    }
  }

  private func seekFinished() {
    seekInFlight = false
    if pendingSeek != nil {
      runSeek()
      return
    }
    guard playAfterSeek else { return }
    if let partner, partner.playAfterSeek {
      // Both exact seeks have to settle before either player starts advancing.
      guard !partner.seekInFlight, partner.pendingSeek == nil else { return }
      partner.playAfterSeek = false
      partner.player.play()
    }
    playAfterSeek = false
    player.play()
  }

  private func stopRange() {
    if let boundaryObserver { player.removeTimeObserver(boundaryObserver) }
    boundaryObserver = nil
  }
}
