import SwiftUI
import TempoCore

#if os(macOS)
import AppKit
#else
import AVFoundation
#endif

@main
struct TempoApp: App {
    @StateObject private var app = AppModel()
    @Environment(\.scenePhase) private var phase

    #if os(macOS)
    @NSApplicationDelegateAdaptor(MacDelegate.self) private var delegate
    #endif

    init() {
        #if !os(macOS)
        // Sound plays with the ring switch on silent, as people expect of a video app.
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        #endif
    }

    private var root: some View {
        RootView()
            .environmentObject(app)
            .preferredColorScheme(.dark)
            .tint(Theme.accent)
            .onChange(of: phase) { now in
                if now == .active { app.becameActive() }
            }
    }

    #if os(macOS)
    var body: some Scene {
        WindowGroup {
            root
                .tempoControls()
                .offersUpdates()
                .frame(minWidth: 760, minHeight: 520)
        }
        .defaultSize(width: 1180, height: 760)
        // One window: what is playing belongs to the app, not to a window, and a second
        // window would show the same player twice. So there is no New Window, and
        // `MacDelegate` turns off tabs, which are windows by another name.
        .commands {
            CommandGroup(replacing: .newItem) {}
        }
    }
    #else
    var body: some Scene {
        WindowGroup {
            root
        }
    }
    #endif
}

#if os(macOS)
final class MacDelegate: NSObject, NSApplicationDelegate {
    private var firstWindow: NSObjectProtocol?

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = false
        // Once, when the window first comes up: after that where it sits is the viewer's.
        firstWindow = NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main
        ) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self, let window = note.object as? NSWindow, !(window is NSPanel) else { return }
                Platform.keepOnScreen(window)
                if let token = self.firstWindow { NotificationCenter.default.removeObserver(token) }
                self.firstWindow = nil
            }
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // For reading in Console when the app is up and its window is not.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            let windows = NSApp.windows.map { "\(type(of: $0)) visible=\($0.isVisible) \(Int($0.frame.width))x\(Int($0.frame.height))" }
            let arguments = ProcessInfo.processInfo.arguments.dropFirst().joined(separator: " ")
            playerLog.info("launched with [\(arguments, privacy: .public)], windows: \(windows.joined(separator: "; "), privacy: .public)")
        }
    }

    // With its one window closed there is nothing left of the app to come back to.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}
#endif

struct RootView: View {
    @EnvironmentObject private var app: AppModel

    var body: some View {
        ZStack {
            Theme.background.ignoresSafeArea()
            if let account = app.account {
                HomeView()
                    // A different user starts from Home, not from wherever the last one was.
                    .id(account.id)
            } else {
                NavigationStack {
                    LoginView(mode: .first)
                }
            }
        }
        #if os(macOS)
        // A Mac window has no cover to present: the player is laid over everything in it,
        // and the window's toolbar is put away for as long as it is there.
        .overlay {
            if let session = app.player {
                PlayerScreen()
                    .environmentObject(app)
                    .id(session.id)
                    // The room the toolbar took is the player's while it is away.
                    .ignoresSafeArea(.container, edges: .top)
            }
        }
        .toolbar(app.player == nil ? .visible : .hidden, for: .windowToolbar)
        #else
        .fullScreenCover(item: $app.player) { _ in
            PlayerScreen()
                .environmentObject(app)
        }
        #endif
        .overlay(alignment: .bottom) {
            if let toast = app.toast {
                Text(toast)
                    .font(.subheadline)
                    .foregroundStyle(Theme.text)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(Theme.cardHigh, in: Capsule())
                    .overlay(Capsule().stroke(Theme.stroke))
                    .padding(.horizontal, 24)
                    .padding(.bottom, 24)
                    .transition(.opacity)
                    .accessibilityIdentifier("toast")
            }
        }
        .animation(.easeOut(duration: 0.2), value: app.toast)
    }
}
