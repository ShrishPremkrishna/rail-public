import SwiftUI

/// Tells Rail's makers what went wrong. The person sees and can edit every word first, and nothing
/// leaves this Mac until they press the button on GitHub themselves.
struct ReportView: View {
  let studio: Studio
  let onDone: () -> Void
  @State private var text = ""
  @State private var details = ""
  @State private var copied = false
  @Environment(\.openURL) private var openURL

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      VStack(alignment: .leading, spacing: 4) {
        Text("Report a problem").font(.title2.bold())
        Text("Your footage and chats are never included. Reports on GitHub are public, so take out anything private.")
          .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      }
      box("What happened, and what did you expect?", $text).frame(height: 130)
      box("Details that help", $details).frame(height: 130)
      HStack {
        Button("Cancel", role: .cancel, action: onDone).keyboardShortcut(.cancelAction)
        Spacer()
        Button(copied ? "Copied" : "Copy") {
          NSPasteboard.general.clearContents()
          copied = NSPasteboard.general.setString(Report.body(text, details), forType: .string)
        }
        Button("Continue on GitHub") {
          openURL(Report.link(text, details))
          onDone()
        }
        .keyboardShortcut(.defaultAction)
        .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      }
    }
    .padding(24).frame(width: 560)
    .background(Color.railPanel).tint(.railAction)
    .task { details = await Report.details(studio) }
  }

  private func box(_ title: String, _ text: Binding<String>) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(title).fontWeight(.medium)
      TextEditor(text: text).font(.system(size: 13)).scrollContentBackground(.hidden)
        .padding(8).background(Color.railCanvas, in: RoundedRectangle(cornerRadius: 10))
        .accessibilityLabel(title)
    }
  }
}

enum Report {
  @MainActor static func details(_ studio: Studio) async -> String {
    let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "development build"
    let system = ProcessInfo.processInfo.operatingSystemVersion
    #if arch(arm64)
      let chip = "Apple Silicon"
    #else
      let chip = "Intel"
    #endif
    var lines = [
      "Rail \(version), \(chip), macOS \(system.majorVersion).\(system.minorVersion).\(system.patchVersion)"
    ]
    for kind in AgentKind.allCases {
      guard let executable = AgentLocator.find(kind) else {
        lines.append("\(kind.title): not installed")
        continue
      }
      let output = LineCollector()
      _ = try? await AgentChild.run(
        executable: executable, args: ["--version"], env: AgentLocator.environment(root: studio.space.root),
        cwd: studio.space.root, onLine: { output.add($0) })
      lines.append("\(kind.title): \(output.text.prefix(80))\(studio.accounts.isReady(kind) ? "" : ", not signed in")")
    }
    if let problem = studio.lastProblem { lines.append("Last problem: " + clean(problem)) }
    return lines.joined(separator: "\n")
  }

  /// No keys, no account name, and not too long to read.
  static func clean(_ problem: String) -> String {
    String(Redact.text(problem).replacingOccurrences(of: NSHomeDirectory(), with: "~").prefix(1200))
  }

  static func body(_ text: String, _ details: String) -> String { text + "\n\n---\n" + details }

  static func link(_ text: String, _ details: String) -> URL {
    let title = text.split(whereSeparator: \.isNewline).first.map { String($0.prefix(80)) } ?? "Problem"
    var link = URLComponents(string: "https://github.com/ShrishPremkrishna/rail/issues/new")!
    // GitHub turns away addresses much longer than this.
    link.queryItems = [
      URLQueryItem(name: "title", value: title), URLQueryItem(name: "body", value: String(body(text, details).prefix(4000))),
    ]
    link.percentEncodedQuery = link.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
    return link.url!
  }
}
