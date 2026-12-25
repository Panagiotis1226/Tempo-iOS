import SwiftUI
import TempoCore

#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// The picture, with controls that come up on a tap, or on the Mac when the pointer moves,
/// and go away by themselves.
struct PlayerScreen: View {
    @EnvironmentObject private var app: AppModel

    var body: some View {
        PlayerView(app: app)
    }
}

private struct PlayerView: View {
    @Environment(\.scenePhase) private var phase
    @StateObject private var model: PlayerModel

    @State private var controls = true
    @State private var hiding: Task<Void, Never>?
    @State private var panel = false
    @State private var options = false
    @State private var askNumber = false
    @State private var typed = ""
    /// Where the thumb is while the position bar is being dragged.
    @State private var scrub: Double?
    @State private var dragging = false
    @State private var settling: Task<Void, Never>?
    /// When the controls were last asked for, so that a moving pointer does not ask again
    /// for every point it crosses.
    @State private var shownAt = Date.distantPast

    init(app: AppModel) {
        _model = StateObject(wrappedValue: PlayerModel(app: app))
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VideoSurface(engine: model.engine)
                .ignoresSafeArea()
            Color.clear
                .contentShape(Rectangle())
                .ignoresSafeArea()
                #if os(macOS)
                .onTapGesture(count: 2) { Platform.toggleFullScreen() }
                .onTapGesture { controls ? hide() : show() }
                .onContinuousHover { phase in
                    if case .active = phase, !controls || Date().timeIntervalSince(shownAt) > 1 { show() }
                }
                #else
                .onTapGesture { controls ? hide() : show() }
                .gesture(DragGesture(minimumDistance: 60).onEnded(swiped))
                #endif
                .accessibilityIdentifier("playerSurface")

            if model.loading && model.message == nil {
                ProgressView()
                    .controlSize(.large)
                    .tint(.white)
                    .allowsHitTesting(false)
            }
            if let message = model.message { problem(message) }
            if controls && !panel { controlLayer.transition(.opacity) }
            if let note = model.note { remark(note) }
            if panel {
                ChannelPanel(model: model) { panel = false }
                    .transition(.move(edge: .leading))
            }
            #if os(macOS)
            keys
            #endif
        }
        .animation(.easeOut(duration: 0.18), value: controls)
        .animation(.easeOut(duration: 0.2), value: panel)
        .statusBarGone(!controls)
        .persistentSystemOverlays(controls ? .automatic : .hidden)
        .onAppear {
            model.start()
            show()
        }
        .onDisappear { model.close() }
        .onChange(of: phase) { now in
            if now == .background { model.enteringBackground() }
        }
        .onChange(of: model.playing) { _ in show() }
        .sheet(isPresented: $options) {
            PlayerOptions(model: model)
        }
        .alert("Go to channel", isPresented: $askNumber) {
            TextField("Channel number", text: $typed)
                .fieldKind(.digits)
            Button("Go") {
                if let n = Int(typed.trimmingCharacters(in: .whitespaces)) { model.jump(toNumber: n) }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    // MARK: - Showing and hiding

    private func show() {
        controls = true
        shownAt = Date()
        hiding?.cancel()
        // The UI tests start the app with "-controlsStay YES": a test takes seconds over each
        // step and cannot count on finding a button that leaves by itself.
        if UserDefaults.standard.bool(forKey: "controlsStay") { return }
        hiding = Task {
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            // Controls stay up while paused or while something is wrong: that is when they are needed.
            if !Task.isCancelled, model.playing, model.message == nil, scrub == nil {
                controls = false
                #if os(macOS)
                if !panel && !options && !askNumber { Platform.hidePointerUntilMoved() }
                #endif
            }
        }
    }

    private func hide() {
        hiding?.cancel()
        controls = false
    }

    #if os(macOS)
    /// The keyboard: space to pause, the arrows to move through a movie or between
    /// channels, F for the whole screen, Escape to leave. Buttons nobody sees are how a
    /// key reaches a view on every system this runs on.
    private var keys: some View {
        Group {
            Button("Close") {
                if panel { panel = false } else { model.close() }
            }
            .keyboardShortcut(.cancelAction)
            Group {
                Button("Play or pause") {
                    model.togglePlay()
                    show()
                }
                .keyboardShortcut(.space, modifiers: [])
                Button("Full screen") { Platform.toggleFullScreen() }
                    .keyboardShortcut("f", modifiers: [])
                Button("Back or channel list") { arrow(dx: -1, dy: 0) }
                    .keyboardShortcut(.leftArrow, modifiers: [])
                Button("Forward") { arrow(dx: 1, dy: 0) }
                    .keyboardShortcut(.rightArrow, modifiers: [])
                Button("Next channel") { arrow(dx: 0, dy: 1) }
                    .keyboardShortcut(.upArrow, modifiers: [])
                Button("Previous channel") { arrow(dx: 0, dy: -1) }
                    .keyboardShortcut(.downArrow, modifiers: [])
            }
            // With the channel list up, every key but Escape belongs to the list.
            .disabled(panel)
        }
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }

    private func arrow(dx: Int, dy: Int) {
        if model.isLive {
            if dy != 0, model.canZap { model.zap(dy) }      // up for the next channel, as on a remote
            if dx < 0 { panel = true }
        } else if dx != 0, model.seekable {
            model.skip(dx > 0 ? 30 : -10)
        }
        show()
    }
    #endif

    private func swiped(_ drag: DragGesture.Value) {
        let (dx, dy) = (drag.translation.width, drag.translation.height)
        if model.isLive {
            if abs(dy) > abs(dx) {
                model.zap(dy < 0 ? 1 : -1)      // up for the next channel, as on a remote
                show()
            } else if dx > 0 {
                panel = true
            }
        } else if abs(dx) > abs(dy) {
            model.skip(dx > 0 ? 30 : -10)
            show()
        }
    }

    // MARK: - Layers

    private var controlLayer: some View {
        VStack(spacing: 0) {
            topBar
                .padding(.horizontal, 12)
                .padding(.top, 8)
                .padding(.bottom, 28)
                .background(LinearGradient(colors: [.black.opacity(0.8), .clear], startPoint: .top, endPoint: .bottom).ignoresSafeArea())
            Spacer(minLength: 0)
            if model.message == nil { transport }
            Spacer(minLength: 0)
            Group {
                if model.isLive { LiveBanner(model: model) } else { positionBar }
            }
            .padding(.horizontal, 16)
            .padding(.top, 28)
            .padding(.bottom, 10)
            .background(LinearGradient(colors: [.clear, .black.opacity(0.85)], startPoint: .top, endPoint: .bottom).ignoresSafeArea())
        }
    }

    private var topBar: some View {
        HStack(spacing: 4) {
            icon("chevron.down", "Close") { model.close() }
                .accessibilityIdentifier("playerClose")
            VStack(alignment: .leading, spacing: 2) {
                Text(model.entry?.title ?? "")
                    .font(.headline)
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .accessibilityIdentifier("playerTitle")
                if let subtitle = model.entry?.subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.75))
                        .lineLimit(1)
                        .accessibilityIdentifier("playerSubtitle")
                }
            }
            Spacer(minLength: 8)
            if model.isLive {
                icon("list.bullet", "Channels") {
                    panel = true
                    show()
                }
                .accessibilityIdentifier("playerChannels")
                icon("arrow.uturn.backward", "Last channel") {
                    model.lastChannel()
                    show()
                }
                icon("number", "Go to channel number") {
                    typed = ""
                    askNumber = true
                }
            }
            icon("slider.horizontal.3", "Sound, subtitles and picture") { options = true }
                .accessibilityIdentifier("playerOptions")
        }
    }

    private var transport: some View {
        HStack(spacing: 28) {
            if model.isLive {
                if model.canZap { round("chevron.backward", "Previous channel", 22) { model.zap(-1) } }
            } else {
                if model.hasPrevious { round("backward.end.fill", "Previous episode", 20) { model.previousEpisode() } }
                if model.seekable { round("gobackward.10", "Back 10 seconds", 24) { model.skip(-10) } }
            }
            round(model.playing ? "pause.fill" : "play.fill", model.playing ? "Pause" : "Play", 34) { model.togglePlay() }
                .accessibilityIdentifier("playerPlayPause")
            if model.isLive {
                if model.canZap { round("chevron.forward", "Next channel", 22) { model.zap(1) } }
            } else {
                if model.seekable { round("goforward.30", "Forward 30 seconds", 24) { model.skip(30) } }
                if model.hasNext {
                    round("forward.end.fill", "Next episode", 20) { model.nextEpisode() }
                        .accessibilityIdentifier("playerNext")
                }
            }
        }
    }

    private var positionBar: some View {
        let length = Double(max(model.duration, 1))
        let at = scrub ?? Double(min(model.position, model.duration))
        return VStack(spacing: 2) {
            Slider(
                value: Binding(get: { at }, set: { scrubbed(to: $0) }), in: 0...length,
                onEditingChanged: { held in
                    dragging = held
                    settleScrub()
                    show()
                }
            )
            .tint(Theme.accent)
            .disabled(!model.seekable)
            .accessibilityIdentifier("playerPosition")
            HStack {
                Text(Choices.duration(Int64(at)))
                    .accessibilityIdentifier("playerElapsed")
                Spacer()
                Text(model.duration > 0 ? Choices.duration(model.duration) : "")
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.white.opacity(0.8))
        }
    }

    // The slider does not promise an order. It can hand over its last value after saying
    // the drag has ended, and VoiceOver changes the value with no drag at all. So nothing
    // here waits for "ended" alone: the movie goes to wherever the bar has come to rest,
    // shortly after the last change, and the bar is then given back to the player.
    private func scrubbed(to value: Double) {
        // A value that is where the movie already is, with no finger down, is the slider
        // echoing the player rather than somebody moving it.
        if scrub == nil, !dragging, abs(value - Double(model.position)) < 500 { return }
        scrub = value
        settleScrub()
    }

    private func settleScrub() {
        settling?.cancel()
        // While a finger is down a pause in the drag is not yet a decision; allow it longer.
        let wait: UInt64 = dragging ? 1_200_000_000 : 250_000_000
        settling = Task {
            try? await Task.sleep(nanoseconds: wait)
            guard !Task.isCancelled, let target = scrub else { return }
            model.seek(to: Int64(target))
            scrub = nil
        }
    }

    private func problem(_ text: String) -> some View {
        VStack(spacing: 14) {
            Text(text)
                .font(.subheadline)
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .accessibilityIdentifier("playerMessage")
            if model.canRetry {
                HStack(spacing: 12) {
                    Button("Try again") { model.retry() }
                        .buttonStyle(.borderedProminent)
                    if let entry = model.entry {
                        Button("Open in VLC") { model.app.openElsewhere(entry) }
                            .buttonStyle(.bordered)
                    }
                }
            } else {
                ProgressView().tint(.white)
            }
        }
        .padding(20)
        .frame(maxWidth: 380)
        .background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 14))
        .padding(24)
    }

    private func remark(_ text: String) -> some View {
        VStack {
            Text(text)
                .font(.subheadline)
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(.black.opacity(0.75), in: Capsule())
                .padding(.top, 64)
                .accessibilityIdentifier("playerNote")
            Spacer()
        }
        .allowsHitTesting(false)
    }

    private func icon(_ name: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(label)
    }

    private func round(_ name: String, _ label: String, _ size: CGFloat, _ action: @escaping () -> Void) -> some View {
        Button {
            action()
            show()
        } label: {
            Image(systemName: name)
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: size * 2.1, height: size * 2.1)
                .background(.black.opacity(0.45), in: Circle())
        }
        .accessibilityLabel(label)
    }
}

/// The channel, what is on now and what comes after it.
private struct LiveBanner: View {
    @ObservedObject var model: PlayerModel

    var body: some View {
        let clock = model.clock
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("LIVE")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Theme.live, in: RoundedRectangle(cornerRadius: 4))
                if let number = model.entry?.number, number > 0 {
                    Text("\(number)")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.75))
                }
                if !model.playlist.label.isEmpty {
                    Text(model.playlist.label)
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.6))
                        .lineLimit(1)
                }
            }
            if let now = model.guide?.current {
                Text(now.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .accessibilityIdentifier("playerNow")
                HStack(spacing: 8) {
                    Text("\(clock.string(from: date(now.start))) – \(clock.string(from: date(now.end)))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.75))
                    ProgressView(value: fraction(now))
                        .tint(Theme.accent)
                        .frame(maxWidth: 180)
                }
            } else if model.guide != nil {
                Text("No guide for this channel")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.6))
            }
            if let next = model.guide?.next, !next.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(next, id: \.start) { programme in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text(clock.string(from: date(programme.start)))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.white.opacity(0.6))
                                .frame(width: 66, alignment: .leading)
                            Text(programme.title)
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.85))
                                .lineLimit(1)
                        }
                    }
                }
                .accessibilityIdentifier("playerComingUp")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear { model.refreshGuide() }
    }

    private func date(_ seconds: Int64) -> Date {
        Date(timeIntervalSince1970: TimeInterval(seconds))
    }

    private func fraction(_ programme: Epg) -> Double {
        let length = Double(max(programme.end - programme.start, 1))
        return min(max((Date().timeIntervalSince1970 - Double(programme.start)) / length, 0), 1)
    }
}

/// Sound track, subtitles, picture size, decoder and what the stream is made of.
private struct PlayerOptions: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var model: PlayerModel
    /// Changed to read the tracks again after one is picked.
    @State private var picked = 0

    var body: some View {
        NavigationStack {
            // Tracks turn up a moment after a stream starts, so the lists are read every second.
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                list
            }
            .navigationTitle("Playback")
            .inlineTitle()
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .sheetSize(width: 440, height: 560)
        .preferredColorScheme(.dark)
    }

    private var list: some View {
        let audio = model.engine.audioTracks
        let subtitles = model.engine.subtitleTracks
        return List {
            Section("Subtitles") {
                row("Off", !subtitles.contains { $0.selected }) { model.selectSubtitles(nil) }
                ForEach(subtitles) { track in
                    row(track.name, track.selected) { model.selectSubtitles(track.id) }
                }
                if subtitles.isEmpty {
                    Text("This stream has no subtitles.")
                        .font(.footnote)
                        .foregroundStyle(Theme.dim)
                }
            }
            if audio.count > 1 {
                Section("Sound track") {
                    ForEach(audio) { track in
                        row(track.name, track.selected) { model.selectAudio(track.id) }
                    }
                }
            }
            Section("Picture size") {
                ForEach([Repo.pictureFit, Repo.pictureStretch, Repo.pictureZoom], id: \.self) { mode in
                    row(Choices.picture(mode), model.picture == mode) { model.setPicture(mode) }
                }
            }
            Section {
                row("Hardware", !model.software) { model.setSoftware(false) }
                row("Software", model.software) { model.setSoftware(true) }
            } header: {
                Text("Video decoder")
            } footer: {
                Text("Choose Software only if the picture is black, green or broken up while the sound plays.")
                    .wholeNote()
            }
            Section("Stream details") {
                // Named by their labels: numbered, they would share names with the picture
                // sizes above, and a Mac's list then draws those rows here a second time.
                ForEach(model.details(), id: \.0) { label, value in
                    HStack {
                        Text(label).foregroundStyle(Theme.dim)
                        Spacer()
                        Text(value).multilineTextAlignment(.trailing)
                    }
                    .font(.subheadline)
                }
            }
        }
        // Reading `picked` here is what makes a tap on a track show its tick at once.
        .accessibilityValue("\(picked)")
    }

    private func row(_ title: String, _ on: Bool, _ action: @escaping () -> Void) -> some View {
        Button {
            action()
            picked += 1
        } label: {
            HStack {
                Text(title).foregroundStyle(Theme.text)
                Spacer()
                if on { Image(systemName: "checkmark").foregroundStyle(Theme.accent) }
            }
        }
    }
}

#if os(macOS)
/// Hosts the engine's view and tells it when the window changes size.
struct VideoSurface: NSViewRepresentable {
    let engine: PlayerEngine

    func makeNSView(context: Context) -> Host {
        Host(engine: engine)
    }

    func updateNSView(_ view: Host, context: Context) {}

    final class Host: NSView {
        private let engine: PlayerEngine

        init(engine: PlayerEngine) {
            self.engine = engine
            super.init(frame: .zero)
            wantsLayer = true
            layer?.backgroundColor = NSColor.black.cgColor
            addSubview(engine.surface)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("not used")
        }

        override func layout() {
            super.layout()
            engine.surface.frame = bounds
            engine.surfaceResized()
        }

        // Clicks are for the controls drawn over the picture, not for the picture.
        override func hitTest(_ point: NSPoint) -> NSView? {
            nil
        }
    }
}
#else
/// Hosts the engine's view and tells it when the screen turns.
struct VideoSurface: UIViewRepresentable {
    let engine: PlayerEngine

    func makeUIView(context: Context) -> Host {
        Host(engine: engine)
    }

    func updateUIView(_ view: Host, context: Context) {}

    final class Host: UIView {
        private let engine: PlayerEngine

        init(engine: PlayerEngine) {
            self.engine = engine
            super.init(frame: .zero)
            backgroundColor = .black
            addSubview(engine.surface)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("not used")
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            engine.surface.frame = bounds
            engine.surfaceResized()
        }
    }
}
#endif
