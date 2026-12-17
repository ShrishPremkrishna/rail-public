import SwiftUI

/// Everything the agents follow about how this person likes their videos, in their own hands.
struct PreferencesView: View {
  let preferences: Preferences
  let project: String?
  let onDone: () -> Void
  @State private var opened: [Preferences.Scope: [String]] = [:]
  @State private var text: [Preferences.Scope: String] = [:]
  @State private var failure: String?

  private var scopes: [Preferences.Scope] { project == nil ? [.all] : [.project, .all] }
  private var changed: Bool { scopes.contains { Preferences.lines(text[$0] ?? "") != opened[$0] } }

  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      VStack(alignment: .leading, spacing: 4) {
        Text("Preferences").font(.title2.bold())
        Text("One per line. Agents follow these, and ask you before adding or changing any.")
          .foregroundStyle(.secondary)
      }
      ForEach(scopes, id: \.self) { scope in
        VStack(alignment: .leading, spacing: 6) {
          Text(scope == .all ? "All projects" : "Only “\(project ?? "")”").fontWeight(.medium)
          TextEditor(text: Binding(get: { text[scope] ?? "" }, set: { text[scope] = $0 }))
            .font(.system(size: 14)).lineSpacing(5).scrollContentBackground(.hidden)
            .padding(10).background(Color.railCanvas, in: RoundedRectangle(cornerRadius: 10))
            .overlay(alignment: .topLeading) {
              if (text[scope] ?? "").isEmpty {
                Text("None yet").foregroundStyle(.tertiary).padding(.leading, 15).padding(.top, 10)
                  .allowsHitTesting(false)
              }
            }
            .accessibilityLabel(scope == .all ? "All projects" : "This project")
        }
      }
      if let failure { Text(failure).foregroundStyle(.orange) }
      HStack {
        Button("Cancel", role: .cancel, action: onDone).keyboardShortcut(.cancelAction)
        Spacer()
        Button("Save", action: save).keyboardShortcut(.defaultAction).disabled(!changed)
      }
    }
    .padding(24).frame(width: 600, height: project == nil ? 440 : 580)
    .background(Color.railPanel).tint(.railAction)
    .onAppear {
      for scope in scopes {
        opened[scope] = preferences.lines(scope)
        text[scope] = preferences.lines(scope).joined(separator: "\n")
      }
    }
  }

  private func save() {
    do {
      for scope in scopes {
        let merged = Self.merge(
          Preferences.lines(text[scope] ?? ""), opened: opened[scope] ?? [], saved: preferences.lines(scope))
        try preferences.save(merged, scope)
      }
      onDone()
    } catch { failure = error.localizedDescription }
  }

  /// Keeps lines that were agreed in a chat while this was open.
  static func merge(_ lines: [String], opened: [String], saved: [String]) -> [String] {
    lines + saved.filter { !opened.contains($0) && !lines.contains($0) }
  }
}
