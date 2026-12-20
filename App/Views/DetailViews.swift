import SwiftUI
import TempoCore

/// A movie: what it is about, and the button that plays it.
struct MovieView: View {
    @EnvironmentObject private var app: AppModel
    let item: Item

    @State private var detail: MovieDetail?
    @State private var failed: String?
    @State private var seen: (pos: Int64, dur: Int64)?

    private var resumable: Bool {
        guard let seen else { return false }
        return seen.pos > 10_000 && (seen.dur <= 0 || seen.pos < seen.dur - 20_000)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .top, spacing: 16) {
                    PosterTileImage(address: detail?.image.isEmpty == false ? detail!.image : item.icon, width: 120)
                    VStack(alignment: .leading, spacing: 8) {
                        Text(item.name)
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(Theme.text)
                            .fixedSize(horizontal: false, vertical: true)
                        facts
                    }
                }
                buttons
                if let detail {
                    if !detail.plot.isEmpty {
                        Text(detail.plot)
                            .font(.subheadline)
                            .foregroundStyle(Theme.text)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("plot")
                    }
                    credit("Director", detail.director)
                    credit("Cast", detail.cast)
                } else if let failed {
                    Text("Details could not be fetched: \(failed). The movie can still be played.")
                        .font(.footnote)
                        .foregroundStyle(Theme.dim)
                } else {
                    ProgressView()
                }
            }
            .padding(16)
            .frame(maxWidth: 700, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .screenBackground()
        .navigationTitle("Movie")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                FavouriteButton(item: item)
            }
        }
        .task {
            guard detail == nil, let account = app.repo.account else { return }
            do {
                detail = try await app.repo.api.movieDetail(account, item.id)
            } catch {
                failed = (error as? XtreamError)?.message ?? error.localizedDescription
            }
        }
        .task(id: app.revision) {
            seen = app.repo.db.progress("m\(item.id)")
        }
    }

    @ViewBuilder private var facts: some View {
        let d = detail
        let rating = (d?.rating.isEmpty == false ? d!.rating : item.rating)
        let parts = [d?.releaseDate.prefix(4).description ?? "", d?.duration ?? "", d?.genre ?? ""].filter { !$0.isEmpty }
        if !rating.isEmpty, rating != "0" {
            Label(rating, systemImage: "star.fill")
                .font(.footnote)
                .foregroundStyle(Theme.gold)
        }
        if !parts.isEmpty {
            Text(parts.joined(separator: "  ·  "))
                .font(.footnote)
                .foregroundStyle(Theme.dim)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var buttons: some View {
        VStack(spacing: 10) {
            Button {
                app.playMovie(item)
            } label: {
                Label(resumable ? "Resume from \(Choices.duration(seen?.pos ?? 0))" : "Play", systemImage: "play.fill")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 13)
                    .foregroundStyle(.black)
                    .background(Theme.accent, in: RoundedRectangle(cornerRadius: 12))
            }
            .accessibilityIdentifier("play")
            if resumable {
                Button {
                    app.repo.db.clearProgress("m\(item.id)")
                    app.playMovie(item)
                } label: {
                    Text("Start from the beginning")
                        .font(.subheadline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .foregroundStyle(Theme.text)
                        .background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.stroke))
                }
                .accessibilityIdentifier("restart")
            }
        }
    }

    @ViewBuilder private func credit(_ title: String, _ text: String) -> some View {
        if !text.isEmpty {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.caption)
                    .foregroundStyle(Theme.faint)
                Text(text)
                    .font(.footnote)
                    .foregroundStyle(Theme.dim)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// A poster on its own, for the top of a movie or series page.
struct PosterTileImage: View {
    let address: String
    let width: CGFloat

    var body: some View {
        RemoteImage(address: address, side: width * 1.5) {
            ZStack {
                Theme.card
                Image(systemName: "film")
                    .font(.title)
                    .foregroundStyle(Theme.faint)
            }
        }
        .frame(width: width, height: width * 1.5)
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }
}

/// A series: its seasons and episodes, and where it was left.
struct SeriesView: View {
    @EnvironmentObject private var app: AppModel
    let item: Item

    @State private var detail: SeriesDetail?
    @State private var failed: String?
    @State private var season = 0
    @State private var last: LastEpisode?
    @State private var progress: [String: Int] = [:]
    @State private var chosen = false

    private var episodes: [Episode] { detail?.episodes ?? [] }
    private var resumeAt: Int { Playlist.resumeIndex(episodes, last) }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .top, spacing: 16) {
                    PosterTileImage(address: detail?.cover.isEmpty == false ? detail!.cover : item.icon, width: 110)
                    VStack(alignment: .leading, spacing: 8) {
                        Text(item.name)
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(Theme.text)
                            .fixedSize(horizontal: false, vertical: true)
                        if let genre = detail?.genre, !genre.isEmpty {
                            Text(genre)
                                .font(.footnote)
                                .foregroundStyle(Theme.dim)
                        }
                        if let detail {
                            Text(Choices.count(detail.seasons.count, "season", "seasons") + "  ·  " + Choices.count(episodes.count, "episode", "episodes"))
                                .font(.footnote)
                                .foregroundStyle(Theme.dim)
                        }
                    }
                }
                if let detail {
                    if resumeAt >= 0 { continueButton(episodes[resumeAt]) }
                    if !detail.plot.isEmpty {
                        Text(detail.plot)
                            .font(.subheadline)
                            .foregroundStyle(Theme.text)
                            .lineLimit(6)
                    }
                    if detail.seasons.isEmpty {
                        EmptyNote(symbol: "rectangle.stack", title: "No episodes", text: "The provider lists this series without any episodes.")
                    } else {
                        seasonPicker(detail)
                        ForEach(detail.seasons.first { $0.number == season }?.episodes ?? [], id: \.id) { episode in
                            row(episode)
                        }
                    }
                } else if let failed {
                    EmptyNote(symbol: "wifi.exclamationmark", title: "The episodes could not be fetched", text: failed)
                    Button("Try again") {
                        self.failed = nil
                        Task { await load() }
                    }
                    .frame(maxWidth: .infinity)
                } else {
                    ProgressView().frame(maxWidth: .infinity)
                }
            }
            .padding(16)
            .frame(maxWidth: 700, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .screenBackground()
        .navigationTitle("Series")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                FavouriteButton(item: item)
            }
        }
        .task { await load() }
        .task(id: app.revision) { readProgress() }
    }

    private func load() async {
        guard detail == nil, let account = app.repo.account else { return }
        do {
            let found = try await app.repo.api.seriesDetail(account, item.id)
            detail = found
            readProgress()
        } catch {
            failed = (error as? XtreamError)?.message ?? error.localizedDescription
        }
    }

    /// Where each episode was left, and which season to show: the one being watched.
    private func readProgress() {
        let db = app.repo.db
        last = db.lastEpisode(item.id)
        var found: [String: Int] = [:]
        for episode in episodes {
            if let seen = db.progress("e\(episode.id)"), seen.dur > 0 {
                found[episode.id] = min(max(Int(seen.pos * 100 / seen.dur), 1), 99)
            }
        }
        progress = found
        guard let detail, !chosen else { return }
        let at = resumeAt
        season = at >= 0 ? episodes[at].season : (detail.seasons.first?.number ?? 0)
    }

    private func continueButton(_ episode: Episode) -> some View {
        Button {
            app.playEpisodes(item, episodes, at: resumeAt)
        } label: {
            Label("Continue  ·  S\(episode.season) E\(episode.num)", systemImage: "play.fill")
                .font(.headline)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 13)
                .foregroundStyle(.black)
                .background(Theme.accent, in: RoundedRectangle(cornerRadius: 12))
        }
        .accessibilityIdentifier("continue")
    }

    private func seasonPicker(_ detail: SeriesDetail) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(detail.seasons, id: \.number) { entry in
                    Button {
                        season = entry.number
                        chosen = true
                    } label: {
                        Text("Season \(entry.number)")
                            .font(.subheadline.weight(.medium))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .foregroundStyle(season == entry.number ? .black : Theme.text)
                            .background(season == entry.number ? Theme.accent : Theme.card, in: Capsule())
                            .overlay(Capsule().stroke(season == entry.number ? .clear : Theme.stroke))
                    }
                    .accessibilityIdentifier("season-\(entry.number)")
                }
            }
            .padding(.horizontal, 16)
        }
        .padding(.horizontal, -16)
    }

    private func row(_ episode: Episode) -> some View {
        let index = episodes.firstIndex(of: episode) ?? 0
        let next = index == resumeAt
        return Button {
            app.playEpisodes(item, episodes, at: index)
        } label: {
            HStack(alignment: .top, spacing: 12) {
                RemoteImage(address: episode.image, side: 120) {
                    ZStack {
                        Theme.card
                        Image(systemName: "play.fill").foregroundStyle(Theme.faint)
                    }
                }
                .frame(width: 112, height: 63)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(alignment: .bottom) {
                    if let percent = progress[episode.id] {
                        ProgressView(value: Double(percent), total: 100)
                            .tint(Theme.accent)
                            .padding(4)
                    }
                }
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text("\(episode.num). " + (episode.title.isEmpty ? "Episode \(episode.num)" : episode.title))
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(Theme.text)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                    if next {
                        Text("Continue")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Theme.accent, in: Capsule())
                    }
                    if !episode.duration.isEmpty {
                        Text(episode.duration)
                            .font(.caption)
                            .foregroundStyle(Theme.faint)
                    }
                    if !episode.plot.isEmpty {
                        Text(episode.plot)
                            .font(.caption)
                            .foregroundStyle(Theme.dim)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("episode-\(episode.id)")
    }
}

/// One channel's programmes, past and coming, with the recordings the provider keeps.
struct GuideView: View {
    @EnvironmentObject private var app: AppModel
    let channel: Item

    @State private var listings: [Epg] = []
    @State private var loaded = false
    @State private var failed: String?

    private var now: Int64 { Int64(Date().timeIntervalSince1970) }

    var body: some View {
        ScrollViewReader { proxy in
            List {
                Section {
                    Button {
                        app.playChannels([channel], at: 0, label: "", tag: "")
                    } label: {
                        HStack(spacing: 12) {
                            Logo(address: channel.icon, name: channel.name, side: 44)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(channel.name)
                                    .foregroundStyle(Theme.text)
                                Text(channel.archive > 0 ? "Keeps \(Choices.count(channel.archive, "day", "days")) of catch-up" : "Watch live")
                                    .font(.caption)
                                    .foregroundStyle(Theme.dim)
                            }
                            Spacer()
                            Label("Live", systemImage: "play.fill")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Theme.accent)
                        }
                    }
                    .listRowBackground(Theme.card)
                    .accessibilityIdentifier("watchLive")
                }
                if !loaded {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .listRowBackground(Color.clear)
                } else if listings.isEmpty {
                    EmptyNote(
                        symbol: "calendar.badge.exclamationmark", title: "No guide for this channel",
                        text: failed ?? "The provider sends no programme times for it."
                    )
                    .listRowBackground(Color.clear)
                } else {
                    ForEach(days, id: \.day) { group in
                        Section(group.day) {
                            ForEach(group.programmes, id: \.start) { programme in
                                row(programme).id(programme.start)
                            }
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .task {
                await load()
                if let current = listings.last(where: { $0.start <= now }) {
                    proxy.scrollTo(current.start, anchor: .center)
                }
            }
        }
        .screenBackground()
        .navigationTitle("Guide")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func load() async {
        guard !loaded else { return }
        do {
            listings = try await app.repo.epgTable(channel.id)
        } catch {
            failed = (error as? XtreamError)?.message ?? error.localizedDescription
        }
        // Some panels only answer the short question.
        if listings.isEmpty { listings = await app.repo.epg(channel.id) }
        loaded = true
    }

    private var days: [(day: String, programmes: [Epg])] {
        let format = DateFormatter()
        format.dateFormat = "EEEE d MMMM"
        var out: [(day: String, programmes: [Epg])] = []
        for programme in listings {
            let day = format.string(from: Date(timeIntervalSince1970: TimeInterval(programme.start)))
            if out.last?.day == day {
                out[out.count - 1].programmes.append(programme)
            } else {
                out.append((day, [programme]))
            }
        }
        return out
    }

    private func row(_ programme: Epg) -> some View {
        let clock = app.repo.clock()
        let onNow = programme.start <= now && now < programme.end
        let past = programme.end <= now
        // A programme can be replayed when the panel says it kept it, or when it is over and
        // falls inside the days the channel keeps.
        let kept = past && (programme.archived || (channel.archive > 0 && now - programme.start < Int64(channel.archive) * 86_400))
        return Button {
            if onNow {
                app.playChannels([channel], at: 0, label: "", tag: "")
            } else if kept {
                app.playCatchup(channel, programme)
            } else if past {
                app.show("The provider does not keep a recording of this programme.")
            } else {
                app.show("This programme has not started yet.")
            }
        } label: {
            HStack(alignment: .top, spacing: 12) {
                Text(clock.string(from: Date(timeIntervalSince1970: TimeInterval(programme.start))))
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(onNow ? Theme.accent : Theme.dim)
                    .frame(width: 72, alignment: .leading)
                VStack(alignment: .leading, spacing: 3) {
                    Text(programme.title)
                        .font(.subheadline.weight(onNow ? .semibold : .regular))
                        .foregroundStyle(past && !kept ? Theme.faint : Theme.text)
                        .multilineTextAlignment(.leading)
                    if onNow {
                        Text("On now")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(Theme.live)
                    }
                    if !programme.description.isEmpty {
                        Text(programme.description)
                            .font(.caption)
                            .foregroundStyle(Theme.dim)
                            .lineLimit(3)
                            .multilineTextAlignment(.leading)
                    }
                }
                Spacer(minLength: 0)
                if kept {
                    Image(systemName: "play.circle")
                        .foregroundStyle(Theme.accent)
                        .accessibilityLabel("Replay")
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowBackground(onNow ? Theme.cardHigh : Theme.background)
        .accessibilityIdentifier(kept ? "replay-\(programme.start)" : "programme-\(programme.start)")
    }
}
