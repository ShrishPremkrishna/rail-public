import Foundation

/// The words Rail adds for an agent. The folder's own AGENTS.md does most of the talking, so an agent
/// opened in a terminal and one opened here start from the same page.
enum AgentBrief {
  static func instructions(root: URL, project: URL, mode: PermissionMode) -> String {
    let guide = (try? String(contentsOf: root.appending(path: "AGENTS.md"), encoding: .utf8)) ?? ""
    let limits =
      mode == .full
      ? ""
      : "\nCommands run in a sandbox that can write only inside this project. Hardware video encoding is unavailable there, so use libx264."
    let naming =
      mode != .ask && Project(project)?.title == Project.untitled
      ? "\n\nThis project has no real title yet. Once you know what the video is, set displayName in project.json to a short one."
      : ""
    return """
      \(guide)

      # Right now

      You are in the Rail app, working in \(project.path), which is already your working directory. Run Rail's helpers as `rail`. The guides named above are in \(root.path). A path the person mentions is relative to this project, or to \(root.path) if it isn't here.\(limits)

      The person sees your messages in a chat next to a video player. Each movie you save in versions/ appears there as soon as it is finished. They can send more thoughts while you work. Fold them in and keep going. Keep messages short and plain.\(naming)

      To show a file inside the chat, add a block like this, with paths relative to the project:
      ```rail-card
      [{"path": "versions/opening.mp4", "title": "Faster opening"}]
      ```

      Rail writes both preferences files, so never edit them yourself. To ask about a preference, put the question in your own words and end the message with this block. They can answer with a button:
      ```rail-preference
      {"add": "Captions in Instagram Classic", "for": "all"}
      ```
      "for" is your best guess, "all" for every project or "project" for this one. To change a line, also give the old one exactly, as "remove". To drop one, give only "remove". If they answer yes in words instead, send the same block again with "agreed": true and the "for" they chose. Rail saves it and tells them, so don't say you saved it.

      In the message that presents a cut, list the preferences that shaped it, if any, exactly as they are written:
      ```rail-used
      ["Captions in Instagram Classic"]
      ```
      """
  }

  /// What the creator said, what they pointed at, and what is on screen. "This one" needs all three.
  static func message(_ message: ChatMessage, screen: String, answers: [String] = []) -> String {
    var parts = [message.text]
    if !answers.isEmpty { parts.append("(" + answers.joined(separator: " ") + ")") }
    if !message.references.isEmpty {
      parts.append("Pointing at:\n" + message.references.map { "- " + $0.line }.joined(separator: "\n"))
    }
    if !screen.isEmpty { parts.append("(" + screen + ")") }
    return parts.filter { !$0.isEmpty }.joined(separator: "\n\n")
  }

  static func catchUp(_ chat: Chat) -> String {
    "You are joining a conversation already in progress. Read chats/\(chat.id.uuidString).json in this project first. It has everything said so far. Then answer this:\n\n"
  }
}
