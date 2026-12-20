import AVFoundation
import SwiftUI
import TempoCore

@main
struct TempoApp: App {
    @StateObject private var app = AppModel()
    @Environment(\.scenePhase) private var phase

    init() {
        // Sound plays with the ring switch on silent, as people expect of a video app.
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(app)
                .preferredColorScheme(.dark)
                .tint(Theme.accent)
                .onChange(of: phase) { now in
                    if now == .active { app.becameActive() }
                }
        }
    }
}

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
        .fullScreenCover(item: $app.player) { _ in
            PlayerScreen()
                .environmentObject(app)
        }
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
