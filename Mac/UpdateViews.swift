import SwiftUI
import TempoCore

/// Puts the update sheet on the window and looks for a newer build once the app is up.
struct UpdateOffer: ViewModifier {
    @ObservedObject private var updater = Updater.shared

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $updater.showing) {
                UpdateSheet(updater: updater)
            }
            .task { await updater.checkAtLaunch() }
    }
}

/// The row in Settings for asking by hand.
struct MacUpdateRow: View {
    @ObservedObject private var updater = Updater.shared

    var body: some View {
        Button("Check for updates") {
            Task { await updater.check(asked: true) }
        }
        .accessibilityIdentifier("checkForUpdates")
    }
}

/// One sheet for everything an update goes through: the offer, the download, the outcome.
struct UpdateSheet: View {
    @ObservedObject var updater: Updater

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title)
                .font(.title3.weight(.semibold))
                .foregroundStyle(Theme.text)
                .accessibilityIdentifier("updateTitle")
            if !text.isEmpty {
                Text(text)
                    .font(.callout)
                    .foregroundStyle(Theme.dim)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("updateText")
            }
            extra
            HStack(spacing: 10) {
                Spacer()
                buttons
            }
            .padding(.top, 4)
        }
        .padding(24)
        .frame(width: 460, alignment: .leading)
        .background(Theme.background)
        .preferredColorScheme(.dark)
        .interactiveDismissDisabled(updater.busy)
    }

    private var mine: String {
        updater.build.map { "build \($0)" } ?? "a build without a number"
    }

    private var title: String {
        switch updater.phase {
        case .idle, .newest, .offer(.none): return "Tempo is up to date"
        case .checking: return "Looking for a newer version"
        case .handBuilt: return "This copy has no build number"
        case .offer(.install): return "A new version of Tempo is ready"
        case .offer(.fetch): return "A newer build of Tempo is on GitHub"
        case .downloading(let release): return "Downloading build \(release.build)"
        case .installing: return "Putting the new version in place"
        case .failed: return "The update did not go through"
        }
    }

    private var text: String {
        switch updater.phase {
        case .idle, .newest, .offer(.none):
            return "You have \(mine), and there is nothing newer."
        case .checking, .downloading:
            return ""
        case .handBuilt:
            return "It was built on a Mac rather than by GitHub, so there is nothing to compare it with. The builds GitHub makes find their own updates."
        case .offer(.install(let release)):
            let size = release.size > 0 ? ", \(ByteCountFormatter.string(fromByteCount: Int64(release.size), countStyle: .file))" : ""
            return "Build \(release.build)\(size). You have \(mine). Tempo downloads it, puts it in its own place and opens again."
        case .offer(.fetch(let build)):
            return "Build \(build.number) passed its checks; you have \(mine). It has not been published as a release, so Tempo cannot install it by itself. On its page, sign in to GitHub, download Tempo-mac-unsigned and put the app in place of this one."
        case .installing:
            return "Tempo closes and opens again in a moment."
        case .failed(let why, _):
            return why
        }
    }

    @ViewBuilder private var extra: some View {
        switch updater.phase {
        case .checking, .installing:
            ProgressView()
                .controlSize(.small)
        case .downloading:
            if let progress = updater.progress {
                ProgressView(progress)
                    .tint(Theme.accent)
            }
        case .offer(.install(let release)) where !release.notes.isEmpty:
            // What the release says about itself, in a box that scrolls if it runs long.
            ScrollView {
                Text(release.notes)
                    .font(.callout)
                    .foregroundStyle(Theme.text)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
            .frame(maxHeight: 150)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 10))
        default:
            EmptyView()
        }
    }

    @ViewBuilder private var buttons: some View {
        switch updater.phase {
        case .offer(.install(let release)):
            later
            main("Update now", "updateNow") { updater.install(release) }
        case .offer(.fetch(let build)):
            later
            main("Open its page", "updateOpenPage") { updater.open(build.page) }
        case .downloading:
            Button("Cancel") { updater.cancel() }
                .buttonStyle(.bordered)
                .keyboardShortcut(.cancelAction)
        case .installing:
            EmptyView()
        case .failed(_, let page):
            Button("Open the download page") { updater.open(page) }
                .buttonStyle(.bordered)
            main("Close", "updateClose") { updater.close() }
        case .checking:
            Button("Cancel") { updater.close() }
                .buttonStyle(.bordered)
                .keyboardShortcut(.cancelAction)
        case .idle, .newest, .handBuilt, .offer(.none):
            main("OK", "updateClose") { updater.close() }
        }
    }

    private var later: some View {
        Button("Later") { updater.close() }
            .buttonStyle(.bordered)
            .keyboardShortcut(.cancelAction)
            .accessibilityIdentifier("updateLater")
    }

    private func main(_ title: String, _ id: String, _ action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
            .accessibilityIdentifier(id)
    }
}
