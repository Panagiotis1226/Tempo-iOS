import SwiftUI
import TempoCore

/// One section (Live TV, Movies or Series): its favourites, what was watched lately, and its
/// categories.
struct BrowseView: View {
    private struct Shelf: Equatable {
        var favourites = 0
        var recent = 0
        var catchup = 0
        var all = 0
        var categories: [TempoCore.Category] = []
        var locked: Set<String> = []
    }

    @EnvironmentObject private var app: AppModel
    let kind: Int

    @State private var shelf = Shelf()
    @State private var loaded = false
    @State private var query = ""
    @State private var editor = false
    @State private var pin: PinRequest?
    @State private var opened: ListSpec?

    private var name: String { Kind.name(kind) }
    private var everything: String {
        switch kind {
        case Kind.live: return "All channels"
        case Kind.movie: return "All movies"
        default: return "All series"
        }
    }

    var body: some View {
        Group {
            if !query.trimmingCharacters(in: .whitespaces).isEmpty {
                // Typing searches the whole section, not the names of its categories.
                ItemsList(spec: ListSpec(kind: kind, source: .all, title: name), query: query)
            } else {
                categories
            }
        }
        .screenBackground()
        .navigationTitle(name)
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: "Search \(name)")
        .autocorrectionDisabled()
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Menu {
                    Button {
                        app.refresh([kind], name)
                    } label: {
                        Label("Refresh \(name)", systemImage: "arrow.clockwise")
                    }
                    Button {
                        editor = true
                    } label: {
                        Label("Hide categories…", systemImage: "eye.slash")
                    }
                    if app.repo.hasPin {
                        if app.repo.unlocked {
                            Button {
                                app.repo.unlocked = false
                                app.show("Locked categories are hidden again")
                            } label: {
                                Label("Lock now", systemImage: "lock")
                            }
                        } else {
                            Button {
                                askPin {}
                            } label: {
                                Label("Unlock", systemImage: "lock.open")
                            }
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .accessibilityIdentifier("browseMenu")
            }
        }
        .sheet(isPresented: $editor) {
            CategoryEditor(kind: kind)
                .environmentObject(app)
        }
        .pinSheet($pin)
        .navigationDestination(isPresented: Binding(get: { opened != nil }, set: { if !$0 { opened = nil } })) {
            if let opened { ItemsView(spec: opened) }
        }
        .task(id: app.revision) { await load() }
    }

    private func load() async {
        let db = app.repo.db
        let hide = app.repo.hideLocked
        let kind = kind
        shelf = await Task.detached {
            Shelf(
                favourites: db.favCount(kind, hideLocked: hide), recent: db.recentCount(kind, hideLocked: hide),
                catchup: kind == Kind.live ? db.archiveCount(hideLocked: hide) : 0, all: db.count(kind, hideLocked: hide),
                categories: db.categories(kind), locked: db.lockedCategories(kind)
            )
        }.value
        loaded = true
    }

    private var categories: some View {
        List {
            if loaded && shelf.all == 0 && shelf.categories.isEmpty {
                EmptyNote(
                    symbol: "tray", title: app.sync.isRunning ? "Still downloading" : "Nothing here yet",
                    text: app.sync.isRunning
                        ? "This list is on its way from your provider."
                        : "Your provider sent no \(name.lowercased()). Use the menu at the top to refresh."
                )
                .listRowBackground(Color.clear)
            } else {
                Section {
                    if shelf.favourites > 0 { fixed("Favourites", "star.fill", shelf.favourites, .favourites) }
                    if shelf.recent > 0 { fixed("Recently watched", "clock", shelf.recent, .recent) }
                    if shelf.catchup > 0 { fixed("Catch-up", "clock.arrow.circlepath", shelf.catchup, .catchup) }
                    fixed(everything, "square.grid.2x2", shelf.all, .all)
                }
                Section("Categories") {
                    ForEach(shelf.categories, id: \.id) { category in
                        row(category)
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
    }

    private func fixed(_ title: String, _ symbol: String, _ count: Int, _ source: ListSpec.Source) -> some View {
        NavigationLink(value: Route.list(ListSpec(kind: kind, source: source, title: title))) {
            line(title, symbol, count, locked: false)
        }
        .listRowBackground(Theme.card)
    }

    private func row(_ category: TempoCore.Category) -> some View {
        let locked = shelf.locked.contains(category.id)
        let spec = ListSpec(kind: kind, source: .category(category.id), title: category.name)
        return Button {
            if locked && app.repo.hideLocked {
                askPin { opened = spec }
            } else {
                opened = spec
            }
        } label: {
            HStack {
                line(category.name, nil, category.count, locked: locked)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Theme.faint)
            }
        }
        .listRowBackground(Theme.card)
        .contextMenu {
            Button {
                setLocked(category, !locked)
            } label: {
                Label(locked ? "Remove the lock" : "Lock with the PIN", systemImage: locked ? "lock.open" : "lock")
            }
            Button {
                app.repo.db.setHidden(kind, category.id, true)
                app.touch()
                app.show("\(category.name) is hidden. Bring it back from the menu: Hide categories.")
            } label: {
                Label("Hide this category", systemImage: "eye.slash")
            }
        }
        .accessibilityIdentifier("category-\(category.id)")
    }

    private func line(_ title: String, _ symbol: String?, _ count: Int, locked: Bool) -> some View {
        HStack(spacing: 12) {
            if let symbol {
                Image(systemName: symbol)
                    .foregroundStyle(Theme.accent)
                    .frame(width: 24)
            }
            Text(title)
                .foregroundStyle(Theme.text)
                .lineLimit(2)
            if locked {
                Image(systemName: "lock.fill")
                    .font(.caption)
                    .foregroundStyle(Theme.gold)
            }
            Spacer(minLength: 8)
            Text(count.formatted(.number.grouping(.automatic)))
                .font(.footnote.monospacedDigit())
                .foregroundStyle(Theme.faint)
        }
    }

    // MARK: - Parental lock

    private func askPin(then: @escaping () -> Void) {
        pin = PinRequest(title: "Enter the PIN", hint: "Locked categories show until the app is closed.") { typed in
            guard app.repo.checkPin(typed) else { return false }
            app.repo.unlocked = true
            then()
            return true
        }
    }

    private func setLocked(_ category: TempoCore.Category, _ on: Bool) {
        let change = {
            app.repo.db.setLocked(kind, category.id, on)
            app.touch()
            app.show(on ? "\(category.name) is locked" : "\(category.name) is no longer locked")
        }
        if !app.repo.hasPin {
            pin = PinRequest(title: "Choose a PIN", hint: "Four to eight digits. It is asked for before locked categories are shown.") { typed in
                app.repo.setPin(typed)
                app.repo.unlocked = true
                change()
                return true
            }
        } else if !app.repo.unlocked {
            askPin(then: change)
        } else {
            change()
        }
    }
}

/// A list on its own screen: a category, the favourites, catch-up and so on.
struct ItemsView: View {
    @EnvironmentObject private var app: AppModel
    let spec: ListSpec
    @State private var query = ""

    var body: some View {
        ItemsList(spec: spec, query: query)
            .screenBackground()
            .navigationTitle(spec.title)
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, prompt: "Search in \(spec.title)")
            .autocorrectionDisabled()
    }
}

/// The rows of a list, fetched a page at a time so a 50,000-channel list opens at once.
struct ItemsList: View {
    private static let page = 300

    @EnvironmentObject private var app: AppModel
    let spec: ListSpec
    let query: String

    @State private var items: [Item] = []
    @State private var complete = false
    @State private var loaded = false
    @State private var busy = false
    @State private var sort = Db.sortDefault
    @State private var starting = false
    @State private var guide: Item?

    private var sortable: Bool { spec.source != .recent }
    private var words: String { query.trimmingCharacters(in: .whitespaces) }

    var body: some View {
        Group {
            if loaded && items.isEmpty {
                ScrollView {
                    EmptyNote(
                        symbol: words.isEmpty ? "tray" : "magnifyingglass",
                        title: words.isEmpty ? "Nothing here" : "Nothing found",
                        text: words.isEmpty ? "" : "No name in this list has \"\(words)\" in it."
                    )
                }
            } else if spec.kind == Kind.live {
                channelList
            } else {
                posterGrid
            }
        }
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                if sortable {
                    Menu {
                        Picker("Sort", selection: Binding(get: { sort }, set: { setSort($0) })) {
                            ForEach(Choices.sortNames.indices, id: \.self) { i in
                                Text(Choices.sortNames[i]).tag(i)
                            }
                        }
                    } label: {
                        Image(systemName: "arrow.up.arrow.down")
                    }
                    .accessibilityLabel("Sort")
                    .accessibilityIdentifier("sort")
                }
            }
        }
        .overlay {
            if starting { ProgressView().controlSize(.large) }
        }
        .navigationDestination(isPresented: Binding(get: { guide != nil }, set: { if !$0 { guide = nil } })) {
            if let guide { GuideView(channel: guide) }
        }
        .onAppear { sort = app.repo.sort(spec.kind) }
        .task(id: Reload(revision: app.revision, words: words, sort: sort)) {
            // Wait for a pause in the typing before searching a long list.
            if !words.isEmpty { try? await Task.sleep(nanoseconds: 250_000_000) }
            if Task.isCancelled { return }
            await reload()
        }
    }

    private struct Reload: Equatable {
        let revision: Int
        let words: String
        let sort: Int
    }

    private func setSort(_ value: Int) {
        sort = value
        app.repo.setSort(spec.kind, value)
    }

    // MARK: - Reading the library

    private func fetch(limit: Int, offset: Int) async -> [Item] {
        let db = app.repo.db
        let hide = app.repo.hideLocked
        let (spec, sort, words) = (spec, sort, words)
        return await Task.detached {
            let query = words.isEmpty ? nil : words
            switch spec.source {
            case .all:
                return db.items(spec.kind, query: query, limit: limit, offset: offset, sort: sort, hideLocked: hide)
            case .favourites:
                return db.items(spec.kind, favOnly: true, query: query, limit: limit, offset: offset, sort: sort, hideLocked: hide)
            case .recent:
                return db.items(spec.kind, query: query, limit: limit, offset: offset, recentOnly: true, hideLocked: hide)
            case .catchup:
                return db.items(spec.kind, query: query, limit: limit, offset: offset, archiveOnly: true, sort: sort, hideLocked: hide)
            case .category(let id):
                return db.items(spec.kind, cat: id, query: query, limit: limit, offset: offset, sort: sort)
            }
        }.value
    }

    /// Reads the list again, as far as it had been scrolled.
    private func reload() async {
        let wanted = max(items.count, Self.page)
        let found = await fetch(limit: wanted, offset: 0)
        if Task.isCancelled { return }
        items = found
        complete = found.count < wanted
        loaded = true
    }

    private func more() {
        guard !complete, !busy else { return }
        busy = true
        Task {
            let found = await fetch(limit: Self.page, offset: items.count)
            items += found
            complete = found.count < Self.page
            busy = false
        }
    }

    // MARK: - Channels

    private var channelList: some View {
        List {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                HStack(spacing: 2) {
                    Button {
                        open(item, at: index)
                    } label: {
                        ChannelLine(number: item.num, name: item.name, icon: item.icon)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("channel-\(item.id)")
                    Button {
                        guide = item
                    } label: {
                        Image(systemName: item.archive > 0 ? "clock.arrow.circlepath" : "calendar")
                            .foregroundStyle(Theme.dim)
                            .frame(width: 36, height: 36)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(item.archive > 0 ? "Guide and catch-up" : "Guide")
                    .accessibilityIdentifier("guide-\(item.id)")
                    FavouriteButton(item: item)
                        .buttonStyle(.plain)
                        .frame(width: 36, height: 36)
                        .id("\(item.id)-\(item.fav)")
                }
                .listRowBackground(Theme.background)
                .listRowSeparatorTint(Theme.stroke)
                .contextMenu {
                    Button {
                        guide = item
                    } label: {
                        Label(item.archive > 0 ? "Guide and catch-up" : "Guide", systemImage: "calendar")
                    }
                    Button {
                        app.toggleFavourite(item)
                    } label: {
                        Label(item.fav ? "Remove from favourites" : "Add to favourites", systemImage: item.fav ? "star.slash" : "star")
                    }
                }
                .onAppear {
                    if index >= items.count - 40 { more() }
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
    }

    /// A channel plays, with the list it was picked from to change channel in. In Catch-up the
    /// guide opens instead: that is where the recordings are.
    private func open(_ item: Item, at index: Int) {
        if spec.source == .catchup {
            guide = item
            return
        }
        if complete {
            app.playChannels(items, at: index, label: listLabel, tag: listTag)
            return
        }
        guard !starting else { return }
        starting = true
        Task {
            // Only part of the list is on screen; the player gets all of it.
            let all = await fetch(limit: -1, offset: 0)
            starting = false
            let at = all.indices.contains(index) && all[index].id == item.id ? index : (all.firstIndex { $0.id == item.id } ?? 0)
            app.playChannels(all.isEmpty ? [item] : all, at: at, label: listLabel, tag: listTag)
        }
    }

    private var listLabel: String { words.isEmpty ? spec.title : "Search results" }
    private var listTag: String { words.isEmpty ? spec.tag : "" }

    // MARK: - Movies and series

    private var posterGrid: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 12, alignment: .top)], spacing: 16) {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    NavigationLink(value: item.kind == Kind.movie ? Route.movie(item) : Route.series(item)) {
                        PosterTile(item: item)
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button {
                            app.toggleFavourite(item)
                        } label: {
                            Label(item.fav ? "Remove from favourites" : "Add to favourites", systemImage: item.fav ? "star.slash" : "star")
                        }
                    }
                    .onAppear {
                        if index >= items.count - 30 { more() }
                    }
                    .accessibilityIdentifier("title-\(item.id)")
                }
            }
            .padding(16)
        }
    }
}
