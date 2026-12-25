import SwiftUI
import TempoCore

/// The channel tapped in a Live TV list, playing in a small picture before it is opened in
/// full. It is a stream like any other, so there is only ever one: showing another channel
/// replaces it, and it is let go of before the full-screen player starts.
@MainActor
final class PreviewModel: ObservableObject {
    /// Seconds a channel may take to show a picture before the preview gives up on it.
    private static let startLimit: UInt64 = 20

    @Published private(set) var channel: Item?
    @Published private(set) var playing = false
    /// Why there is no picture, once that is settled.
    @Published private(set) var problem: String?
    @Published private(set) var engine: PlayerEngine?

    private var repo: Repo?
    private var format = "ts"
    private var firstFormat = "ts"
    private var triedAgain = false
    private var playedOk = false
    private var limit: Task<Void, Never>?

    func show(_ item: Item, repo: Repo) {
        guard item.id != channel?.id else { return }
        self.repo = repo
        channel = item
        triedAgain = false
        playedOk = false
        firstFormat = repo.formatFor(item.id)
        format = firstFormat
        if engine == nil {
            // Made when first needed: most lists are opened without anything being previewed.
            let made = PlayerEngine()
            made.onState = { [weak self] state in self?.handle(state) }
            engine = made
        }
        load()
    }

    /// Lets go of the stream and the picture.
    func close() {
        limit?.cancel()
        limit = nil
        engine?.shutDown()
        engine = nil
        channel = nil
        playing = false
        problem = nil
    }

    private func load() {
        guard let repo, let account = repo.account, let item = channel, let engine else { return }
        playing = false
        problem = nil
        var options = [
            ":network-caching=\(Choices.bufferMs(repo.buffer, live: true))",
            ":http-user-agent=\(repo.userAgent)",
            ":http-reconnect",
            ":sub-language=none",
        ]
        if repo.softwareVideo { options.append(":codec=avcodec,all") }
        if !repo.audioLanguage.isEmpty { options.append(":audio-language=\(repo.audioLanguage)") }
        playerLog.info("preview \(item.id) \(self.format, privacy: .public)")
        limit?.cancel()
        guard engine.open(XtreamApi.liveUrl(account, item.id, format), options: options) else {
            problem = "No preview for this channel"
            return
        }
        limit = Task { [weak self] in
            try? await Task.sleep(nanoseconds: Self.startLimit * 1_000_000_000)
            if !Task.isCancelled { self?.failed() }
        }
    }

    private func handle(_ state: PlayerEngine.State) {
        switch state {
        case .playing:
            playing = true
            problem = nil
            limit?.cancel()
            if !playedOk, let item = channel {
                playedOk = true
                // The full-screen player then starts in the format that worked here.
                repo?.reportFormat(item.id, format: format, firstChoice: firstFormat)
            }
        case .failed, .stopped:
            failed()
        case .idle, .opening, .paused, .stopping:
            break
        }
    }

    /// One more try, in the other format when this one never played; then it is left alone.
    /// The full-screen player is the place for patient retrying.
    private func failed() {
        limit?.cancel()
        guard channel != nil else { return }
        playing = false
        if triedAgain {
            engine?.stop()
            problem = "No preview for this channel"
            return
        }
        triedAgain = true
        if !playedOk { format = format == "ts" ? "m3u8" : "ts" }
        load()
    }
}

/// The small picture, with the channel's name and how to open it in full.
struct PreviewPane: View {
    @ObservedObject var preview: PreviewModel
    let open: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            picture
            if let channel = preview.channel {
                VStack(alignment: .leading, spacing: 2) {
                    Text(channel.name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                        .accessibilityIdentifier("previewName")
                    Text("\(Platform.tap) the picture to watch full screen")
                        .font(.caption)
                        .foregroundStyle(Theme.faint)
                }
            }
        }
    }

    private var picture: some View {
        ZStack {
            Color.black
            if let engine = preview.engine {
                VideoSurface(engine: engine)
                    // A preview closed and started again has a new engine, and needs a new host.
                    .id(ObjectIdentifier(engine))
                    .allowsHitTesting(false)
            }
            if preview.channel == nil {
                Text("\(Platform.tap) a channel to see it here")
                    .font(.footnote)
                    .foregroundStyle(Theme.faint)
                    .multilineTextAlignment(.center)
                    .padding(12)
            } else if let problem = preview.problem {
                Text(problem)
                    .font(.footnote)
                    .foregroundStyle(Theme.dim)
                    .multilineTextAlignment(.center)
                    .padding(12)
                    .accessibilityIdentifier("previewProblem")
            } else if !preview.playing {
                ProgressView()
            }
        }
        .aspectRatio(16 / 9, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.stroke))
        .overlay {
            if preview.channel != nil {
                Button(action: open) {
                    Color.clear.contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Watch full screen")
                .accessibilityIdentifier("previewOpen")
            }
        }
        .overlay(alignment: .topTrailing) {
            if preview.channel != nil {
                Button {
                    preview.close()
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(7)
                        .background(.black.opacity(0.6), in: Circle())
                        .padding(6)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close the preview")
                .accessibilityIdentifier("previewClose")
            }
        }
    }
}
