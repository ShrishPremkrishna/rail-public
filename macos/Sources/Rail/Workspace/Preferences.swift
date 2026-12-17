import Foundation

/// How this person likes their videos, one line each, in two plain files: one for every project and one
/// for a single project. In the app, agents only propose. Rail writes a line after the person agrees.
struct Preferences: Equatable {
  enum Scope: String, Codable, CaseIterable {
    case all, project
    var title: String { self == .all ? "all projects" : "this project" }
  }

  private let files: [Scope: URL]

  init(root: URL, project: URL? = nil) {
    var files = [Scope.all: root.appending(path: "preferences.md")]
    files[.project] = project?.appending(path: "preferences.md")
    self.files = files
  }

  func file(_ scope: Scope) -> URL? { files[scope] }

  /// A broken character shows as a question mark. It never makes the whole file look empty.
  func lines(_ scope: Scope) -> [String] {
    guard let file = files[scope], let data = try? Data(contentsOf: file) else { return [] }
    return Self.lines(String(decoding: data, as: UTF8.self))
  }

  static func lines(_ text: String) -> [String] {
    text.split(whereSeparator: \.isNewline).map {
      let line = $0.trimmingCharacters(in: .whitespaces)
      return line.hasPrefix("- ") ? String(line.dropFirst(2)) : line
    }.filter { !$0.isEmpty }
  }

  func save(_ lines: [String], _ scope: Scope) throws {
    guard let file = files[scope], lines != self.lines(scope) else { return }
    try Data(lines.map { "- \($0)\n" }.joined().utf8).write(to: file, options: .atomic)
  }

  func apply(_ change: PreferenceChange, _ scope: Scope) throws {
    var lines = lines(scope)
    let index = change.remove.flatMap(lines.firstIndex)
    if let index { lines.remove(at: index) }
    if let line = change.add, !lines.contains(line) { lines.insert(line, at: index ?? lines.count) }
    try save(lines, scope)
  }

  /// Where a line that should change is now.
  func scope(of line: String) -> Scope? { Scope.allCases.first { lines($0).contains(line) } }

  /// Every line with its file, such as "All projects: Start fast", to notice a change nobody agreed to.
  var summary: [String] {
    Scope.allCases.flatMap { scope in lines(scope).map { scope.title.prefix(1).uppercased() + scope.title.dropFirst() + ": " + $0 } }
  }
}

/// One change an agent asks about.
struct PreferenceChange: Decodable, Equatable {
  /// The exact new line.
  var add: String?
  /// The exact line it replaces, or the one to drop.
  var remove: String?
  /// Where the agent thinks it belongs, or what the person answered.
  var scope: Preferences.Scope
  /// The person already said yes in words.
  var agreed: Bool

  private enum Keys: String, CodingKey { case add, remove, scope = "for", agreed }

  init(add: String? = nil, remove: String? = nil, scope: Preferences.Scope = .all, agreed: Bool = false) {
    (self.add, self.remove, self.scope, self.agreed) = (add, remove, scope, agreed)
  }

  init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: Keys.self)
    add = try values.decodeIfPresent(String.self, forKey: .add)?.trimmingCharacters(in: .whitespaces)
    remove = try values.decodeIfPresent(String.self, forKey: .remove)?.trimmingCharacters(in: .whitespaces)
    scope = try values.decodeIfPresent(Preferences.Scope.self, forKey: .scope) ?? .all
    agreed = try values.decodeIfPresent(Bool.self, forKey: .agreed) ?? false
    let lines = [add, remove].compactMap { $0 }
    // What is asked about has to be readable at a glance, and exactly what gets saved.
    guard !lines.isEmpty, lines.allSatisfy({ !$0.isEmpty && $0.count <= 200 && !$0.contains(where: \.isNewline) })
    else { throw StudioError("Not one short line") }
  }

  func same(as other: PreferenceChange) -> Bool { add == other.add && remove == other.remove }
}

/// What the person said to a proposed change.
enum PreferenceAnswer: String, Codable {
  case all, project, no
  init(_ scope: Preferences.Scope) { self = scope == .all ? .all : .project }
  var scope: Preferences.Scope? { Preferences.Scope(rawValue: rawValue) }
}
