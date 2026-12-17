import CoreServices
import Foundation

/// Watch the tree instead of tracking individual descriptors. FSEvents also covers
/// newly created subdirectories and atomic saves from external editors.
final class FolderObserver {
  private var stream: FSEventStreamRef?
  private let changed: ([String]?) -> Void

  init(root: URL, changed: @escaping ([String]?) -> Void) throws {
    self.changed = changed
    var context = FSEventStreamContext(
      version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
      retain: nil, release: nil, copyDescription: nil)
    let flags =
      kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes
      | kFSEventStreamCreateFlagNoDefer
    let paths = ["projects", "music", "sfx"].map {
      root.appending(path: $0).resolvingSymlinksInPath().path
    }
    guard
      let stream = FSEventStreamCreate(
        nil,
        { _, context, count, raw, flags, _ in
          guard let context else { return }
          let owner = Unmanaged<FolderObserver>.fromOpaque(context).takeUnretainedValue()
          let lost = (0..<count).contains {
            flags[$0] & FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs) != 0
          }
          let files = unsafeBitCast(raw, to: NSArray.self)
          owner.changed(lost ? nil : files as? [String])
        },
        &context, paths as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.12,
        FSEventStreamCreateFlags(flags))
    else { throw StudioError("Could not watch the Rail folder. Reopen Rail to see new files.") }
    FSEventStreamSetDispatchQueue(stream, .main)
    guard FSEventStreamStart(stream) else {
      FSEventStreamInvalidate(stream)
      FSEventStreamRelease(stream)
      throw StudioError("Live folder updates are unavailable. Reopen Rail to see new files.")
    }
    self.stream = stream
  }

  deinit {
    if let stream {
      FSEventStreamStop(stream)
      FSEventStreamInvalidate(stream)
      FSEventStreamRelease(stream)
    }
  }
}
