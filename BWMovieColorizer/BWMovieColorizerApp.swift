//
//  BWMovieColorizerApp.swift
//  BWMovieColorizer
//
//  B&W Movie Colorizer — pick black-and-white movies, queue them, and get a color copy of each next to the original.
//
// REM  His idea, 2026-10-27; designed with him 2026-10-28 (Mind: project_colorizer_app_design.md). Name his:
// REM  "yes B&W Movie Colorizer". Mac and iOS: "lets make it for mac and ios."
//

import SwiftUI
import UserNotifications

@main
struct BWMovieColorizerApp: App {
    @State private var queue = QueueStore()

    init() {
        #if os(macOS)
        CLIRunner.runIfRequested()
        #endif
        UNUserNotificationCenter.current().delegate = NotificationRelay.shared
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(queue)
        }
        #if os(macOS)
        .defaultSize(width: 1100, height: 800)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("About B&W Movie Colorizer") { AboutWindow.show() }
            }
        }
        #endif
    }
}

#if os(macOS)
import AppKit

/// The About window on the Mac — the same page the iPhone and iPad show as a sheet.
enum AboutWindow {
    private static var window: NSWindow?

    static func show() {
        if window == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: AboutView()))
            w.title = "About B&W Movie Colorizer"
            w.setContentSize(NSSize(width: 640, height: 720))
            w.isReleasedWhenClosed = false
            window = w
        }
        window?.center()
        window?.makeKeyAndOrderFront(nil)
    }
}
#endif
