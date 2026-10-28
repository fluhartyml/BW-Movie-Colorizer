//
//  NotificationRelay.swift
//  BWMovieColorizer
//
//  "Your queue is done" — and tapping it shows the new file.
//
// REM  HIS ASK, 2026-10-28: "a notification when the queue is done maybe opens the finder to the new file?"
// REM  On the Mac, tapping it reveals the newest color copy in Finder. On iPhone and iPad it opens the app on the
// REM  finished list — opening the Files app straight to a network or USB folder isn't something the app can rely on.
//

import Foundation
import UserNotifications
#if os(macOS)
import AppKit
#endif

final class NotificationRelay: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationRelay()
    private static let savedKey = "savedBookmark"

    static func askPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    static func queueDone(count: Int, lastSaved: Data?) {
        let content = UNMutableNotificationContent()
        content.title = "Your queue is done"
        content.body = count == 1 ? "1 movie was colorized." : "\(count) movies were colorized."
        content.sound = .default
        if let lastSaved { content.userInfo = [savedKey: lastSaved] }
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        #if os(macOS)
        guard let mark = response.notification.request.content.userInfo[Self.savedKey] as? Data,
              let url = Bookmarks.resolve(mark) else { return }
        await MainActor.run {
            let scoped = url.startAccessingSecurityScopedResource()
            NSWorkspace.shared.activateFileViewerSelecting([url])
            if scoped { url.stopAccessingSecurityScopedResource() }
        }
        #endif
    }
}
