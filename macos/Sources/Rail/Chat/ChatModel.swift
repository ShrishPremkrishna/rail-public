import Foundation

// Chat data and text rules. Nothing here touches the screen or a process.

struct ChatMessage: Codable, Identifiable, Equatable {
  enum Role: String, Codable {
    case user, assistant
    /// Something Rail says, such as "Stopped".
    case note
  }

  var id = UUID()
  var role: Role
  var text: String
  var references: [Reference] = []
  var date = Date()
  /// What the person said to each preference this message asks about, by its place in the message.
  var answers: [Int: PreferenceAnswer]?
}

/// One saved conversation, in the project's `chats/` folder. Any agent can read it.
struct Chat: Codable, Identifiable, Equatable {
  static let untitled = "New chat"

  var id = UUID()
  var title = Chat.untitled
  var created = Date()
  var agent: AgentKind
  /// The agent's own conversation ID, so it can pick up where it left off.
  var session: String?
  /// Set while the agent works, so a chat that was cut off can say so.
  var unfinished: Bool?
  var messages: [ChatMessage] = []

  /// Chats travel with a project, so a file may come from someone else. Agents only make plain IDs.
  static func isPlain(_ session: String) -> Bool {
    session.range(of: "^[A-Za-z0-9][A-Za-z0-9_-]*$", options: .regularExpression) != nil
  }
}

/// Something the creator pointed at: a file, or a moment or area in one.
struct Reference: Codable, Hashable {
  /// Relative to the project.
  var path: String
  /// What the chip shows, such as "0:04" or "0:04–0:10".
  var moment: String?
  /// Exact wording for the agent.
  var detail: String

  var label: String {
    let name = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
    let short = name.count > 20 ? name.prefix(9) + "…" + name.suffix(8) : name[...]
    return moment.map { "\(short) · \($0)" } ?? String(short)
  }
  var line: String { detail.isEmpty ? path : path + ", " + detail }
}

struct ChatDraft: Codable, Equatable {
  var text = ""
  var references: [Reference] = []
  var isEmpty: Bool {
    text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && references.isEmpty
  }
}

// MARK: - Preview cards

struct RailCard: Decodable, Equatable {
  enum Kind: Equatable { case image, audio, video }

  let path: String
  let title: String?
  let note: String?

  var reference: Reference { Reference(path: path, moment: nil, detail: title ?? "") }
  var kind: Kind? { RailCards.kind(of: path) }
  var name: String { title?.isEmpty == false ? title! : (path as NSString).lastPathComponent }
}

enum ChatSegment: Equatable {
  case text(String)
  case cards([RailCard])
  /// A preference the agent wants to add, change or drop.
  case ask(PreferenceChange)
  /// Preferences that shaped this cut.
  case used([String])
}

enum RailCards {
  /// The blocks an agent can add to a message. Each holds JSON.
  private static let fences: [String: (Data) -> ChatSegment?] = [
    "rail-card": { parse($0).map(ChatSegment.cards) },
    "rail-preference": { try? .ask(JSONDecoder().decode(PreferenceChange.self, from: $0)) },
    "rail-used": { try? .used(JSONDecoder().decode([String].self, from: $0)) },
  ]
  static let maxPerCarousel = 12

  static func kind(of path: String) -> RailCard.Kind? {
    switch (path as NSString).pathExtension.lowercased() {
    case "jpg", "jpeg", "png", "heic", "gif", "webp", "tif", "tiff": return .image
    case "mp3", "m4a", "wav", "aif", "aiff", "caf", "aac", "flac", "ogg": return .audio
    case "mp4", "mov", "m4v": return .video
    default: return nil
    }
  }

  /// Project-relative, no scheme, no absolute or home paths, no `.`/`..` components.
  static func isSafe(_ path: String) -> Bool {
    guard !path.isEmpty, path.count < 512, !path.hasPrefix("/"), !path.hasPrefix("~"),
      !path.contains("\\"), !path.contains(":"), !path.contains("\0")
    else { return false }
    return path.split(separator: "/", omittingEmptySubsequences: false)
      .allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
  }

  /// Existing file inside root, with symlinks resolved, or nil.
  static func resolve(_ path: String, root: URL) -> URL? {
    guard isSafe(path) else { return nil }
    let base = root.standardizedFileURL.resolvingSymlinksInPath().path
    let url = root.appendingPathComponent(path).standardizedFileURL.resolvingSymlinksInPath()
    var isDirectory: ObjCBool = false
    guard url.path.hasPrefix(base + "/"),
      FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
      !isDirectory.boolValue
    else { return nil }
    return url
  }

  /// Splits a reply into text and card carousels. Adjacent card blocks share one carousel;
  /// a block that fails to parse or validate stays as plain text.
  static func segments(_ text: String) -> [ChatSegment] {
    var segments: [ChatSegment] = []
    var prose: [Substring] = []
    let lines = text.split(separator: "\n", omittingEmptySubsequences: false)

    func flush() {
      let body = prose.joined(separator: "\n").trimmingCharacters(in: .newlines)
      prose = []
      guard !body.trimmingCharacters(in: .whitespaces).isEmpty else { return }
      segments.append(.text(body))
    }

    var index = 0
    while index < lines.count {
      let line = lines[index]
      guard let read = opening(line),
        let close = lines[(index + 1)...].firstIndex(where: {
          $0.trimmingCharacters(in: .whitespaces) == "```"
        })
      else {
        prose.append(line)
        index += 1
        continue
      }

      let body = lines[(index + 1)..<close].joined(separator: "\n")
      if let segment = read(Data(body.utf8)) {
        flush()
        if case .cards(let cards) = segment {
          var previous: [RailCard] = []
          if case .cards(let last)? = segments.last {
            previous = last
            segments.removeLast()
          }
          segments.append(.cards(Array((previous + cards).prefix(maxPerCarousel))))
        } else if segment != .used([]) {
          segments.append(segment)
        }
      } else {
        prose.append(contentsOf: lines[index...close])
      }
      index = close + 1
    }
    flush()
    return segments
  }

  /// The preferences a message asks about, by their place in it.
  static func asks(_ text: String) -> [(index: Int, change: PreferenceChange)] {
    segments(text).enumerated().compactMap { index, segment in
      if case .ask(let change) = segment { (index, change) } else { nil }
    }
  }

  /// A message still being written, without a block that hasn't closed yet.
  static func visible(_ partial: String) -> String {
    guard let open = partial.range(of: "```rail-", options: .backwards),
      !partial[open.upperBound...].contains("```")
    else { return partial }
    return String(partial[..<open.lowerBound])
  }

  private static func parse(_ data: Data) -> [RailCard]? {
    let decoder = JSONDecoder()
    let cards =
      (try? decoder.decode([RailCard].self, from: data))
      ?? (try? decoder.decode(RailCard.self, from: data)).map { [$0] }
    guard let cards, !cards.isEmpty,
      cards.allSatisfy({ isSafe($0.path) && $0.kind != nil })
    else { return nil }
    return cards
  }

  private static func opening(_ line: Substring) -> ((Data) -> ChatSegment?)? {
    let trimmed = line.trimmingCharacters(in: .whitespaces)
    guard trimmed.hasPrefix("```") else { return nil }
    return fences[trimmed.dropFirst(3).trimmingCharacters(in: .whitespaces)]
  }
}

// MARK: - Mentions

enum MentionKind: String {
  case cut = "Cut"
  case export = "Export"
  case footage = "Footage"
  case photo = "Photo"
  case sound = "Sound"
  case file = "File"

  init(path: String) {
    let url = URL(fileURLWithPath: path)
    let folder = path.split(separator: "/").first.map(String.init) ?? ""
    if url.isSound {
      self = .sound
    } else if url.isPhoto {
      self = .photo
    } else if url.isMovie {
      self =
        Project.footageFolders.contains(folder)
        ? .footage : Project.exportFolders.contains(folder) ? .export : .cut
    } else {
      self = .file
    }
  }

  var symbol: String {
    switch self {
    case .cut: "square.stack.3d.up"
    case .export: "square.and.arrow.up"
    case .footage: "film"
    case .photo: "photo"
    case .sound: "waveform"
    case .file: "doc"
    }
  }
}

enum Mentions {
  static let limit = 8

  /// The `@query` being typed at the end of the draft, if any.
  static func query(in text: String) -> String? {
    guard let at = text.lastIndex(of: "@") else { return nil }
    if at > text.startIndex, !text[text.index(before: at)].isWhitespace { return nil }
    let query = text[text.index(after: at)...]
    return query.contains(where: \.isWhitespace) ? nil : String(query)
  }

  /// Replaces the trailing `@query` with the chosen path.
  static func insert(_ path: String, into text: String) -> String {
    guard query(in: text) != nil, let at = text.lastIndex(of: "@") else { return text }
    let token = path.contains(where: \.isWhitespace) ? "@\"\(path)\"" : "@" + path
    return String(text[..<at]) + token + " "
  }

  /// Best matches: name prefix, then name, then path.
  static func matches(_ query: String, in all: [String], limit: Int = limit) -> [String] {
    let q = query.lowercased()
    var scored: [(score: Int, path: String)] = []
    for path in all {
      let lower = path.lowercased()
      let name = (lower as NSString).lastPathComponent
      let score: Int
      if q.isEmpty || name.hasPrefix(q) {
        score = 0
      } else if name.contains(q) {
        score = 1
      } else if lower.contains(q) {
        score = 2
      } else {
        continue
      }
      scored.append((score, path))
    }
    scored.sort { $0.score != $1.score ? $0.score < $1.score : $0.path.count < $1.path.count }
    return scored.prefix(limit).map(\.path)
  }
}
