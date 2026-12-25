import SwiftUI
import TempoCore

/// The first screen: the four sections, what was being watched, and the way to everything else.
struct HomeView: View {
    private struct Counts: Equatable {
        var live = 0
        var movies = 0
        var series = 0
        var catchup = 0
    }

    @EnvironmentObject private var app: AppModel
    @StateObject private var nav = Navigator()
    @State private var counts = Counts()
    @State private var recents: [Repo.Recent] = []
    @State private var users = false
    @State private var editing = false
    @State private var opening = false

    var body: some View {
        NavigationStack(path: $nav.path) {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    status
                    tiles
                    continueWatching
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 32)
                .frame(maxWidth: 900)
                .frame(maxWidth: .infinity)
            }
            .screenBackground()
            .navigationTitle("Tempo")
            .toolbar {
                ToolbarItem(placement: .leadingBar) {
                    Button {
                        users = true
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "person.crop.circle")
                            Text(app.account?.username ?? "")
                                .lineLimit(1)
                        }
                        .font(.subheadline)
                    }
                    .accessibilityIdentifier("users")
                }
                ToolbarItemGroup(placement: .trailingBar) {
                    NavigationLink(value: Route.search) {
                        Image(systemName: "magnifyingglass")
                    }
                    .accessibilityLabel("Search")
                    .accessibilityIdentifier("search")
                    NavigationLink(value: Route.settings) {
                        Image(systemName: "gearshape")
                    }
                    .accessibilityLabel("Settings")
                    .accessibilityIdentifier("settings")
                }
            }
            .tempoDestinations()
            .overlay {
                if opening {
                    ProgressView()
                        .controlSize(.large)
                        .padding(24)
                        .background(Theme.cardHigh, in: RoundedRectangle(cornerRadius: 14))
                }
            }
        }
        .environmentObject(nav)
        .sheet(isPresented: $users) {
            UsersView()
                .environmentObject(app)
        }
        .task(id: app.revision) { await load() }
    }

    private func load() async {
        let repo = app.repo
        let db = repo.db
        let hide = repo.hideLocked
        let found: (Counts, [Repo.Recent]) = await Task.detached {
            let counts = Counts(
                live: db.count(Kind.live, hideLocked: hide), movies: db.count(Kind.movie, hideLocked: hide),
                series: db.count(Kind.series, hideLocked: hide), catchup: db.archiveCount(hideLocked: hide)
            )
            return (counts, repo.continueWatching())
        }.value
        counts = found.0
        recents = found.1
        if recents.isEmpty { editing = false }
    }

    // MARK: - Status line

    private var statusText: String {
        switch app.sync {
        case .running(let done, let total, let now, _):
            return (now >= 0 ? "Updating \(Kind.name(now))… " : "Updating your library… ")
                + "\(done) of \(total) \(total == 1 ? "list" : "lists") done"
        case .failed(let why):
            return "Could not update: \(why)"
        case .idle:
            let at = app.repo.lastSync
            guard at > 0 else { return "" }
            let format = DateFormatter()
            format.dateStyle = .medium
            format.timeStyle = .none
            let day = format.string(from: Date(timeIntervalSince1970: Double(at) / 1000))
            return "Library updated \(day), \(app.repo.clock().string(from: Date(timeIntervalSince1970: Double(at) / 1000)))"
        }
    }

    private var failed: Bool {
        if case .failed = app.sync { return true }
        return false
    }

    @ViewBuilder private var status: some View {
        let text = statusText
        if !text.isEmpty {
            HStack(spacing: 8) {
                if app.sync.isRunning { ProgressView().controlSize(.small) }
                Text(text)
                    .font(.footnote)
                    .foregroundStyle(failed ? Theme.error : Theme.dim)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("status")
            }
        }
    }

    // MARK: - Sections

    private var tiles: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12)], spacing: 12) {
            tile("Live TV", "tv", Choices.count(counts.live, "channel", "channels"), .browse(Kind.live), "tileLive")
            tile("Movies", "film", Choices.count(counts.movies, "movie", "movies"), .browse(Kind.movie), "tileMovies")
            tile("Series", "rectangle.stack", Choices.count(counts.series, "series", "series"), .browse(Kind.series), "tileSeries")
            tile("Catch-up", "clock.arrow.circlepath", Choices.count(counts.catchup, "channel", "channels"), .catchup, "tileCatchup")
        }
    }

    private func tile(_ title: String, _ symbol: String, _ count: String, _ route: Route, _ id: String) -> some View {
        NavigationLink(value: route) {
            VStack(alignment: .leading, spacing: 10) {
                Image(systemName: symbol)
                    .font(.title2)
                    .foregroundStyle(Theme.accent)
                Spacer(minLength: 0)
                Text(title)
                    .font(.headline)
                    .foregroundStyle(Theme.text)
                Text(count)
                    .font(.footnote)
                    .foregroundStyle(Theme.dim)
            }
            .padding(14)
            .frame(maxWidth: .infinity, minHeight: 112, alignment: .leading)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Theme.stroke))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }

    // MARK: - Continue watching

    @ViewBuilder private var continueWatching: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Continue watching")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(Theme.text)
                Spacer()
                if !recents.isEmpty {
                    Button(editing ? "Done" : "Edit") { editing.toggle() }
                        .font(.subheadline)
                        .accessibilityIdentifier("recentEdit")
                }
            }
            if recents.isEmpty {
                Text("Movies you have started, series you are following and channels you watched lately appear here.")
                    .font(.subheadline)
                    .foregroundStyle(Theme.dim)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 12) {
                        ForEach(recents, id: \.item) { recent in
                            card(recent)
                        }
                    }
                    .padding(.horizontal, 16)
                }
                .padding(.horizontal, -16)
            }
        }
    }

    private func card(_ recent: Repo.Recent) -> some View {
        Button {
            if editing { remove(recent) } else { open(recent) }
        } label: {
            Group {
                if recent.item.kind == Kind.live {
                    VStack(alignment: .leading, spacing: 6) {
                        Logo(address: recent.item.icon, name: recent.item.name, side: 110)
                        Text(recent.item.name)
                            .font(.caption)
                            .foregroundStyle(Theme.text)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        Text(recent.tag)
                            .font(.caption2)
                            .foregroundStyle(Theme.dim)
                    }
                    .frame(width: 110, alignment: .leading)
                } else {
                    PosterTile(item: recent.item, width: 110, caption: recent.tag, percent: recent.percent)
                }
            }
            .overlay(alignment: .topLeading) {
                if editing {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title2)
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, Theme.live)
                        .padding(4)
                }
            }
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(role: .destructive) {
                remove(recent)
            } label: {
                Label("Remove from Continue watching", systemImage: "xmark")
            }
        }
        .accessibilityIdentifier("recent-\(recent.item.kind)-\(recent.item.id)")
    }

    private func remove(_ recent: Repo.Recent) {
        app.repo.removeFromContinueWatching(recent.item)
    }

    private func open(_ recent: Repo.Recent) {
        let item = recent.item
        switch item.kind {
        case Kind.live:
            let channels = recents.map(\.item).filter { $0.kind == Kind.live }
            let at = channels.firstIndex(of: item) ?? 0
            app.playChannels(channels, at: at, label: "Recently watched", tag: Playlist.recent)
        case Kind.movie:
            app.playMovie(item)
        default:
            resume(item)
        }
    }

    /// Carries on with the episode a series was left on. When there is nothing to carry on
    /// with, or the provider does not answer, the series page opens instead.
    private func resume(_ series: Item) {
        guard let account = app.repo.account, !opening else { return }
        opening = true
        Task {
            defer { opening = false }
            let last = app.repo.db.lastEpisode(series.id)
            if let detail = try? await app.repo.api.seriesDetail(account, series.id) {
                let episodes = detail.episodes
                let at = Playlist.resumeIndex(episodes, last)
                if at >= 0 {
                    app.playEpisodes(series, episodes, at: at)
                    return
                }
            }
            nav.open(.series(series))
        }
    }
}

/// The users signed in on this device: switch, add, edit, remove.
struct UsersView: View {
    @EnvironmentObject private var app: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var removing: Account?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(app.accounts, id: \.id) { account in
                        row(account)
                    }
                } footer: {
                    Text("Each user keeps its own lists, favourites, resume positions and locks.")
                        .wholeNote()
                }
                Section {
                    NavigationLink {
                        LoginView(mode: .add)
                    } label: {
                        Label("Add a user", systemImage: "plus")
                    }
                    .accessibilityIdentifier("addUser")
                    if app.account != nil {
                        NavigationLink {
                            LoginView(mode: .edit)
                        } label: {
                            Label("Edit \(app.account?.username ?? "this user")", systemImage: "pencil")
                        }
                        .accessibilityIdentifier("editUser")
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .screenBackground()
            .navigationTitle("Users")
            .inlineTitle()
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .confirmationDialog(
                "Remove \(removing?.username ?? "")?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                titleVisibility: .visible
            ) {
                Button("Remove", role: .destructive) {
                    if let id = removing?.id { app.repo.remove(id) }
                    removing = nil
                }
                Button("Cancel", role: .cancel) { removing = nil }
            } message: {
                Text("Favourites, resume positions and locks for this user are deleted from this device.")
            }
        }
        .sheetSize(width: 480, height: 560)
        .preferredColorScheme(.dark)
    }

    private func row(_ account: Account) -> some View {
        let current = account.id == app.account?.id
        return HStack(spacing: 12) {
            Button {
                if !current {
                    app.repo.switchTo(account.id)
                    app.becameActive()
                }
                dismiss()
            } label: {
                HStack(spacing: 12) {
                    Text(Choices.initials(account.username))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(current ? .black : Theme.text)
                        .frame(width: 38, height: 38)
                        .background(current ? Theme.accent : Theme.cardHigh, in: Circle())
                    VStack(alignment: .leading, spacing: 2) {
                        Text(account.username)
                            .foregroundStyle(Theme.text)
                        Text(account.server)
                            .font(.caption)
                            .foregroundStyle(Theme.dim)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    if current {
                        Text("Signed in")
                            .font(.caption)
                            .foregroundStyle(Theme.accent)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Button {
                removing = account
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(Theme.dim)
                    .frame(width: 32, height: 32)
                    .background(Theme.cardHigh, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Remove \(account.username)")
            .accessibilityIdentifier("removeUser-\(account.username)")
        }
    }
}
