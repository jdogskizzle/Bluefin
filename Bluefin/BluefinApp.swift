//
//  BluefinApp.swift
//  Bluefin
//
//  Created by Jacob Marcuson on 8/19/26.
//

import SwiftUI
import SwiftData

/// Reconnects to the background download session at launch, and hands iOS's background-session
/// completion handler to it — required so a download that finished while the app was suspended or
/// terminated actually gets acknowledged and the delegate callbacks for it get delivered.
#if os(iOS)
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        BackgroundDownloadSession.shared.activate()
        EQDeviceProfileStore.shared.activate()
        return true
    }

    func application(
        _ application: UIApplication,
        handleEventsForBackgroundURLSession identifier: String,
        completionHandler: @escaping () -> Void
    ) {
        BackgroundDownloadSession.shared.activate()
        BackgroundDownloadSession.shared.backgroundCompletionHandler = completionHandler
    }
}
#else
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var keyMonitor: Any?

    func applicationDidFinishLaunching(_ notification: Notification) {
        BackgroundDownloadSession.shared.activate()
        EQDeviceProfileStore.shared.activate()
        // Space toggles playback like Music for Mac, except while typing in a text field.
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.keyCode == 49,
                  event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty,
                  !(event.window?.firstResponder is NSText)
            else { return event }
            MainActor.assumeIsolated { AudioPlayerManager.shared.togglePlayPause() }
            return nil
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}
#endif

@main
struct BluefinApp: App {
    #if os(iOS)
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    #else
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    #endif
    @StateObject private var apiClient = JellyfinAPIClient.shared

    var body: some Scene {
        WindowGroup {
            Group {
                if apiClient.isAuthorized {
                    #if os(macOS)
                    MacRootView()
                    #else
                    MainTabView()
                    #endif
                } else {
                    LoginView()
                }
            }
            .environmentObject(apiClient)
            .animation(.default, value: apiClient.isAuthorized)
        }
        .modelContainer(Persistence.shared)
        #if os(macOS)
        .commands { MacPlaybackCommands() }
        #endif

        #if os(macOS)
        Settings {
            NavigationStack {
                SettingsView()
            }
            .frame(minWidth: 520, minHeight: 560)
            .environmentObject(apiClient)
        }
        .modelContainer(Persistence.shared)
        #endif
    }
}

