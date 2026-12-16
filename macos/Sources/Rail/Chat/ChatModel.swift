import Foundation

// Pure chat data and logic: messages, bounded context, preview cards and @ mentions.
// Nothing here touches the UI, so it is cheap to test.

struct ChatMessage: Codable, Identifiable, Equatable {
  enum Role: String, Codable {
    case user, assistant
    case handoff  // one-line summary that starts a fresh context
    case note  // local status such as "Stopped"; never sent to the model
  }

  var id = UUID()
  var role: Role
  var text: String
  var references: [String] = []
  var date = Date()
  var handoffDetails: String?
}

struct ChatTab: Codable, Identifiable, Equatable {
  static let untitled = "New chat"

  var id = UUID()
  var title: String = ChatTab.untitled
  var created = Date()
  var messages: [ChatMessage] = []
}

// MARK: - Context

/// Each run is a fresh invocation, so every prompt carries its own bounded history.
/// History since the last handoff is sent newest-first until the budget is spent;
/// once older turns stop fitting, the context is "full" and a handoff is offered.
enum ChatContext {
  static let historyBudget = 12_000  // characters of history per prompt
  static let messageCap = 1_500  // characters kept from any one past message
  static let handoffCap = 240

  /// The latest handoff line and the user/assistant turns after it.
  static func window(_ messages: [ChatMessage]) -> (handoff: String?, turns: [ChatMessage]) {
    var turns: [ChatMessage] = []
    for message in messages.reversed() {
      switch message.role {
      case .handoff: return (message.handoffDetails ?? message.text, turns.reversed())
      case .user, .assistant: turns.append(message)
      case .note: continue
      }
    }
    return (nil, turns.reversed())
  }

  static func isFull(_ messages: [ChatMessage]) -> Bool {
    window(messages).turns.reduce(0) { $0 + entry($1).count } > historyBudget * 4 / 5
  }

  static func prompt(
    project: String, messages: [ChatMessage], request: String, references: [String]
  ) -> String {
    var parts = ["Project: projects/\(project) (chats on this project share its versions)."]
    let history = transcript(messages)
    if !history.isEmpty { parts.append("Conversation so far:\n" + history) }
    parts.append("Latest request:\n" + (request.isEmpty ? "(see references)" : request))
    if !references.isEmpty {
      parts.append(
        "Attached references:\n"
          + references.map { "- " + oneLine($0, cap: 600) }.joined(separator: "\n"))
    }
    return parts.joined(separator: "\n\n")
  }

  static func handoffPrompt(project: String, messages: [ChatMessage]) -> String {
    """
    Write one short summary line for projects/\(project), then a compact handoff of at most 1200 characters.
    Include approved choices, exact must-keep wording, versions and key paths, open questions and next steps. No cards or edits.

    Conversation so far:
    \(transcript(messages))
    """
  }

  /// The first meaningful line of a reply, cleaned to a single bounded line.
  static func handoffLine(_ reply: String) -> String {
    let line =
      reply.split(whereSeparator: \.isNewline)
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .first { !$0.isEmpty && !$0.hasPrefix("```") } ?? ""
    return oneLine(line, cap: handoffCap)
  }

  static func oneLine(_ text: String, cap: Int) -> String {
    let flat = text.split(whereSeparator: \.isNewline).joined(separator: " ")
      .trimmingCharacters(in: .whitespaces)
    return flat.count > cap ? String(flat.prefix(cap - 1)) + "…" : flat
  }

  private static func transcript(_ messages: [ChatMessage]) -> String {
    let (handoff, turns) = window(messages)
    var lines: [String] = []
    var used = 0
    var omitted = 0
    for message in turns.reversed() {
      let line = entry(message)
      if used + line.count > historyBudget {
        omitted = turns.count - lines.count
        break
      }
      used += line.count
      lines.append(line)
    }
    if omitted > 0 { lines.append("(\(omitted) earlier messages left out)") }
    if let handoff { lines.append("Handoff from earlier context: " + handoff) }
    return lines.reversed().joined(separator: "\n\n")
  }

  private static func entry(_ message: ChatMessage) -> String {
    var text = message.text
    if text.count > messageCap {
      text = String(text.prefix(messageCap / 2)) + "\n…\n" + String(text.suffix(messageCap / 2))
    }
    if !message.references.isEmpty {
      text +=
        "\n(references: " + message.references.map { oneLine($0, cap: 200) }.joined(separator: "; ")
        + ")"
    }
    return (message.role == .user ? "User: " : "RAIL: ") + text
  }
}

// MARK: - Preview cards

struct RailCard: Decodable, Equatable {
  enum Kind: Equatable { case image, audio, video }

  let path: String
  let title: String?
  let note: String?

  var kind: Kind? { RailCards.kind(of: path) }
  var name: String { title?.isEmpty == false ? title! : (path as NSString).lastPathComponent }
}

enum ChatSegment: Equatable {
  case text(String)
  case cards([RailCard])
}

enum RailCards {
  static let fence = "rail-card"
  static let maxPerCarousel = 12

  static func kind(of path: String) -> RailCard.Kind? {
    switch (path as NSString).pathExtension.lowercased() {
    case "jpg", "jpeg", "png", "heic", "gif", "webp", "tif", "tiff": return .image
    case "mp3", "m4a", "wav", "aif", "aiff", "caf", "aac", "flac", "ogg": return .audio
    case "mp4", "mov", "m4v": return .video
    default: return nil
    }
  }

  /// Root-relative, no scheme, no absolute or home paths, no `.`/`..` components.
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
      guard isOpening(line),
        let close = lines[(index + 1)...].firstIndex(where: {
          $0.trimmingCharacters(in: .whitespaces) == "```"
        })
      else {
        prose.append(line)
        index += 1
        continue
      }

      let body = lines[(index + 1)..<close].joined(separator: "\n")
      if let cards = parse(body) {
        flush()
        if case .cards(let previous)? = segments.last {
          segments[segments.count - 1] = .cards(Array((previous + cards).prefix(maxPerCarousel)))
        } else {
          segments.append(.cards(Array(cards.prefix(maxPerCarousel))))
        }
      } else {
        prose.append(contentsOf: lines[index...close])
      }
      index = close + 1
    }
    flush()
    return segments
  }

  static func parse(_ json: String) -> [RailCard]? {
    guard let data = json.data(using: .utf8) else { return nil }
    let decoder = JSONDecoder()
    let cards =
      (try? decoder.decode([RailCard].self, from: data))
      ?? (try? decoder.decode(RailCard.self, from: data)).map { [$0] }
    guard let cards, !cards.isEmpty,
      cards.allSatisfy({ isSafe($0.path) && $0.kind != nil })
    else { return nil }
    return cards
  }

  private static func isOpening(_ line: Substring) -> Bool {
    let trimmed = line.trimmingCharacters(in: .whitespaces)
    guard trimmed.hasPrefix("```") else { return false }
    return trimmed.dropFirst(3).trimmingCharacters(in: .whitespaces) == fence
  }
}

// MARK: - Mentions

enum MentionKind {
  case project, version, clip, music, sfx, asset

  init(path: String) {
    let parts = path.split(separator: "/")
    switch parts.first {
    case "music": self = .music
    case "sfx": self = .sfx
    case "projects" where parts.count == 2: self = .project
    case "projects"
    where parts.count > 3
      && (["versions", "renders", "samples"].contains(parts[2])
        || parts[2...].starts(with: ["work", "previews"])):
      self = .version
    case "projects" where parts.count > 3 && parts[2] == "clips": self = .clip
    default: self = .asset
    }
  }

  var label: String {
    switch self {
    case .project: "Project"
    case .version: "Version"
    case .clip: "Clip"
    case .music: "Music"
    case .sfx: "Sound effect"
    case .asset: "Asset"
    }
  }

  var symbol: String {
    switch self {
    case .project: "folder"
    case .version: "square.stack.3d.up"
    case .clip: "film"
    case .music: "music.note"
    case .sfx: "speaker.wave.2"
    case .asset: "doc"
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

  /// Best matches: name prefix, then name, then path; this project's items first.
  static func matches(_ query: String, in all: [String], project: String, limit: Int = limit)
    -> [String]
  {
    let q = query.lowercased()
    let local = "projects/\(project)"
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
      let isLocal = path == local || path.hasPrefix(local + "/")
      scored.append((score * 2 + (isLocal ? 0 : 1), path))
    }
    scored.sort { $0.score != $1.score ? $0.score < $1.score : $0.path.count < $1.path.count }
    return scored.prefix(limit).map(\.path)
  }
}

// MARK: - References

/// Short chip labels for raw references such as
/// "projects/demo/work/previews/v2.mp4 Range 0:04.00 to 0:10.00 (t=…)" → "v2 · 0:04–0:10".
/// The raw text still goes to the prompt and tooltips.
enum ReferenceLabel {
  private static let markers = [" Frame at ", " Area at ", " Range ", " Layer "]

  static func compact(_ reference: String) -> String {
    let flat = ChatContext.oneLine(reference, cap: 2_000)
    let hit =
      markers
      .compactMap { marker in flat.range(of: marker).map { (range: $0, marker: marker) } }
      .min { $0.range.lowerBound < $1.range.lowerBound }
    let path = hit.map { String(flat[..<$0.range.lowerBound]) } ?? flat
    guard path.contains("/") || !(path as NSString).pathExtension.isEmpty else { return ChatContext.oneLine(flat, cap: 32) }
    let stem = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
    let name = stem.count > 20 ? String(stem.prefix(9)) + "…" + String(stem.suffix(8)) : stem
    guard let hit else { return name }
    let rest = flat[hit.range.upperBound...]
    let detail: String
    switch hit.marker {
    case " Frame at ": detail = "frame " + clock(rest)
    case " Area at ": detail = "area " + clock(rest)
    case " Range ":
      let ends = rest.components(separatedBy: " to ")
      detail = ends.count > 1 ? clock(Substring(ends[0])) + "–" + clock(Substring(ends[1])) : "range"
    default: detail = "layer " + (rest.split(separator: " ").first.map(String.init) ?? "")
    }
    return name + " · " + detail
  }

  static func kind(_ reference: String) -> MentionKind {
    let flat = ChatContext.oneLine(reference, cap: 2_000)
    let cut = markers.compactMap { flat.range(of: $0)?.lowerBound }.min() ?? flat.endIndex
    return MentionKind(path: String(flat[..<cut]))
  }

  /// "0:03.00 (t=…)" → "0:03"; "1:02:03.50" → "1:02:03".
  private static func clock(_ text: Substring) -> String {
    let token = text.split(separator: " ").first.map(String.init) ?? ""
    let trimmed = token.trimmingCharacters(in: CharacterSet(charactersIn: ",.():"))
    return String(trimmed.split(separator: ".").first ?? Substring(trimmed))
  }
}

// MARK: - Drafts

struct ChatDraft: Codable, Equatable {
  var text = ""
  var references: [String] = []
  var isEmpty: Bool { text.isEmpty && references.isEmpty }
}

// MARK: - Onboarding

enum ChatSuggestions {
  /// A first prompt the user can tap into the composer; nothing runs until they send it.
  static func firstCut(project: String, mentions: [String]) -> String? {
    let local = "projects/\(project)/"
    let ours = mentions.filter { $0.hasPrefix(local) }
    let clips = ours.filter { MentionKind(path: $0) == .clip }.count
    guard clips > 0 else { return nil }
    let footage = clips == 1 ? "my clip" : "my \(clips) clips"
    if ours.contains(where: { MentionKind(path: $0) == .version }) {
      return "Make a fresh cut from \(footage): open on the strongest moment, keep the best beats, add captions and music, under 30 seconds."
    }
    return "Make a first cut from \(footage): open on the strongest moment, keep the best beats, add captions and music, under 30 seconds."
  }
}
