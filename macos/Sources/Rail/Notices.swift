import AppKit
import UserNotifications

/// Tells the creator when an agent finishes or needs an answer while they are in another app.
@MainActor final class Notices: NSObject, UNUserNotificationCenterDelegate {
  private let onOpen: (String) -> Void
  // The system has no notifications for a program outside an app bundle, such as the tests.
  private let center = Bundle.main.bundleURL.pathExtension == "app" ? UNUserNotificationCenter.current() : nil
  private var asked = false

  /// `onOpen` gets the project a clicked notification was about.
  init(onOpen: @escaping (String) -> Void) {
    self.onOpen = onOpen
    super.init()
    center?.delegate = self
  }

  /// Asks once, when there is first something to wait for.
  func prepare() {
    guard !asked else { return }
    asked = true
    center?.requestAuthorization(options: [.alert, .sound]) { _, _ in }
  }

  func post(_ project: Project, _ text: String) {
    guard NSApp?.isActive == false else { return }
    NSApp.requestUserAttention(.informationalRequest)
    let content = UNMutableNotificationContent()
    content.title = project.title
    content.body = text
    content.sound = .default
    content.userInfo = ["project": project.id]
    // A newer notice about a project replaces the last one.
    center?.add(UNNotificationRequest(identifier: project.id, content: content, trigger: nil))
  }

  nonisolated func userNotificationCenter(
    _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
  ) async {
    guard let id = response.notification.request.content.userInfo["project"] as? String else { return }
    await MainActor.run { onOpen(id) }
  }
}
