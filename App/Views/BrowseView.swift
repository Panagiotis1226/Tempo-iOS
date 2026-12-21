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
    @EnvironmentObject private var nav: Navigator
    let kind: Int

    @State private var shelf = Shelf()
    @State private var loaded = false
    @State private var query = ""
    @State private var editor = false
    @State private var pin: PinRequest?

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
        let spec = ListSpec(kind: kind, source: source, title: title)
        return NavigationLink(value: Route.list(spec)) {
            line(title, symbol, count, locked: false)
        }
        .listRowBackground(Theme.card)
        .accessibilityIdentifier("list-\(spec.tag.isEmpty ? "catchup" : spec.tag)")
    }

    private func row(_ category: TempoCore.Category) -> some View {
        let locked = shelf.locked.contains(category.id)
        let spec = ListSpec(kind: kind, source: .category(category.id), title: category.name)
        return Button {
            if locked && app.repo.hideLocked {
                askPin { nav.open(.list(spec)) }
            } else {
                nav.open(.list(spec))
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
    @EnvironmentObject private var nav: Navigator
    let spec: ListSpec
    let query: String

    @State private var items: [Item] = []
    @State private var complete = false
    @State private var loaded = false
    @State private var busy = false
    @State private var sort = Db.sortDefault
    @State private var starting = false
    @State private var handingOver = false
    // Selecting several: a tap ticks instead of opening, and the ticked ones change together.
    @State private var selecting = false
    @State private var picked: Set<Int> = []
    @StateObject private var preview = PreviewModel()
    @Environment(\.scenePhase) private var phase

    private var sortable: Bool { spec.source != .recent }
    private var words: String { query.trimmingCharacters(in: .whitespaces) }
    /// In Catch-up a tap opens the guide, so there is nothing to preview there.
    private var previews: Bool { spec.kind == Kind.live && spec.source != .catchup && app.repo.livePreview }

    var body: some View {
        Group {
            if spec.kind == Kind.live {
                channels
            } else if loaded && items.isEmpty {
                nothing
            } else {
                posterGrid
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                if selecting {
                    Button("Done") { endSelecting() }
                        .accessibilityIdentifier("selectDone")
                } else {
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
                    Button {
                        startSelecting()
                    } label: {
                        Image(systemName: "checkmark.circle")
                    }
                    .accessibilityLabel("Select several")
                    .accessibilityIdentifier("select")
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if selecting { selectionBar }
        }
        .overlay {
            if starting || handingOver { ProgressView().controlSize(.large) }
        }
        .onAppear { sort = app.repo.sort(spec.kind) }
        // The preview is a stream: it must not outlast the list, play unseen behind another
        // screen, or still be open when the full-screen player asks for one of its own.
        .onDisappear { preview.close() }
        .onChange(of: phase) { now in
            if now != .active { preview.close() }
        }
        .onChange(of: app.player?.id) { now in
            if now != nil { preview.close() }
        }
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

    private var nothing: some View {
        ScrollView {
            EmptyNote(
                symbol: words.isEmpty ? "tray" : "magnifyingglass",
                title: words.isEmpty ? "Nothing here" : "Nothing found",
                text: words.isEmpty ? "" : "No name in this list has \"\(words)\" in it."
            )
        }
    }

    // MARK: - Channels

    /// The list, with the preview beside it where the screen is wide and above it, once a
    /// channel has been tapped, where it is not.
    @ViewBuilder private var channels: some View {
        if previews {
            GeometryReader { geo in
                if geo.size.width > geo.size.height || geo.size.width >= 700 {
                    HStack(alignment: .top, spacing: 0) {
                        channelRows
                        PreviewPane(preview: preview, open: watchPreviewed)
                            .frame(width: min(360, geo.size.width * 0.45))
                            .padding(.horizontal, 12)
                            .padding(.top, 8)
                    }
                } else {
                    VStack(spacing: 0) {
                        if preview.channel != nil {
                            PreviewPane(preview: preview, open: watchPreviewed)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 8)
                        }
                        channelRows
                    }
                }
            }
        } else {
            channelRows
        }
    }

    @ViewBuilder private var channelRows: some View {
        if loaded && items.isEmpty {
            nothing
        } else {
            channelList
        }
    }

    private var channelList: some View {
        List {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                Group {
                    if selecting {
                        Button {
                            toggle(item)
                        } label: {
                            HStack(spacing: 10) {
                                tick(item)
                                ChannelLine(number: item.num, name: item.name, icon: item.icon)
                                if item.fav {
                                    Image(systemName: "star.fill")
                                        .font(.footnote)
                                        .foregroundStyle(Theme.gold)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("channel-\(item.id)")
                        .accessibilityValue(picked.contains(item.id) ? "Selected" : "Not selected")
                    } else {
                        channelRow(item, at: index)
                    }
                }
                .listRowBackground(Theme.background)
                .listRowSeparatorTint(Theme.stroke)
                .contextMenu {
                    if !selecting {
                        Button {
                            nav.open(.guide(item))
                        } label: {
                            Label(item.archive > 0 ? "Guide and catch-up" : "Guide", systemImage: "calendar")
                        }
                        Button {
                            app.toggleFavourite(item)
                        } label: {
                            Label(item.fav ? "Remove from favourites" : "Add to favourites", systemImage: item.fav ? "star.slash" : "star")
                        }
                        Button {
                            startSelecting(with: item)
                        } label: {
                            Label("Select several", systemImage: "checkmark.circle")
                        }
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

    private func channelRow(_ item: Item, at index: Int) -> some View {
        HStack(spacing: 2) {
            Button {
                tapped(item, at: index)
            } label: {
                ChannelLine(number: item.num, name: item.name, icon: item.icon, on: preview.channel?.id == item.id)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("channel-\(item.id)")
            Button {
                nav.open(.guide(item))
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
    }

    /// With the preview on, the first tap shows a channel in the small picture and a tap on
    /// the channel already there opens it in full.
    private func tapped(_ item: Item, at index: Int) {
        guard !handingOver else { return }
        if previews && preview.channel?.id != item.id {
            preview.show(item, repo: app.repo)
        } else {
            watch(item, at: index)
        }
    }

    private func watchPreviewed() {
        guard !handingOver, let item = preview.channel else { return }
        guard let index = items.firstIndex(where: { $0.id == item.id }) else {
            // A search typed since has taken it off the list: it plays on its own.
            preview.close()
            app.playChannels([item], at: 0, label: item.name, tag: "")
            return
        }
        watch(item, at: index)
    }

    private func watch(_ item: Item, at index: Int) {
        guard preview.channel != nil else {
            open(item, at: index)
            return
        }
        preview.close()
        handingOver = true
        Task {
            // The preview's connection takes a moment to close, and a provider that allows
            // one stream refuses the player's if it arrives first.
            try? await Task.sleep(nanoseconds: 300_000_000)
            handingOver = false
            open(item, at: index)
        }
    }

    /// A channel plays, with the list it was picked from to change channel in. In Catch-up the
    /// guide opens instead: that is where the recordings are.
    private func open(_ item: Item, at index: Int) {
        if spec.source == .catchup {
            nav.open(.guide(item))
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
                    Group {
                        if selecting {
                            Button {
                                toggle(item)
                            } label: {
                                PosterTile(item: item)
                                    .overlay(alignment: .topLeading) {
                                        tick(item)
                                            .padding(3)
                                            .background(.black.opacity(0.6), in: Circle())
                                            .padding(4)
                                    }
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("title-\(item.id)")
                            .accessibilityValue(picked.contains(item.id) ? "Selected" : "Not selected")
                        } else {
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
                                Button {
                                    startSelecting(with: item)
                                } label: {
                                    Label("Select several", systemImage: "checkmark.circle")
                                }
                            }
                            .accessibilityIdentifier("title-\(item.id)")
                        }
                    }
                    .onAppear {
                        if index >= items.count - 30 { more() }
                    }
                }
            }
            .padding(16)
        }
    }

    // MARK: - Selecting several

    private func startSelecting(with item: Item? = nil) {
        picked = []
        if let item { picked.insert(item.id) }
        selecting = true
    }

    private func endSelecting() {
        selecting = false
        picked = []
    }

    private func toggle(_ item: Item) {
        if picked.contains(item.id) {
            picked.remove(item.id)
        } else {
            picked.insert(item.id)
        }
    }

    private func tick(_ item: Item) -> some View {
        let on = picked.contains(item.id)
        return Image(systemName: on ? "checkmark.circle.fill" : "circle")
            .font(.title3)
            .foregroundStyle(on ? Theme.accent : Theme.faint)
    }

    /// What is ticked, and what to do with it. A search does not untick anything, so several
    /// searches can feed one selection; the count says how many there are in all.
    private var selectionBar: some View {
        HStack(spacing: 16) {
            Text("\(picked.count) selected")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Theme.accent)
                .accessibilityIdentifier("pickedCount")
            Spacer(minLength: 4)
            Button("All") { pickAll() }
                .accessibilityLabel("Select all in this list")
                .accessibilityIdentifier("selectAll")
            Button {
                setPicked(true)
            } label: {
                Label("Add", systemImage: "star.fill")
            }
            .disabled(picked.isEmpty)
            .accessibilityLabel("Add to favourites")
            .accessibilityIdentifier("addPicked")
            Button {
                setPicked(false)
            } label: {
                Label("Remove", systemImage: "star.slash")
            }
            .disabled(picked.isEmpty)
            .accessibilityLabel("Remove from favourites")
            .accessibilityIdentifier("removePicked")
        }
        .labelStyle(.titleAndIcon)
        .font(.subheadline)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(Theme.cardHigh)
        .overlay(alignment: .top) {
            Theme.stroke.frame(height: 1)
        }
    }

    /// Ticks the whole list, including the part of a long one not scrolled to yet.
    private func pickAll() {
        if complete {
            picked.formUnion(items.map { $0.id })
            return
        }
        Task {
            let all = await fetch(limit: -1, offset: 0)
            if selecting { picked.formUnion(all.map { $0.id }) }
        }
    }

    private func setPicked(_ on: Bool) {
        let ids = Array(picked)
        guard !ids.isEmpty else { return }
        let db = app.repo.db
        let kind = spec.kind
        Task {
            await Task.detached { db.setFavs(kind, ids, on) }.value
            endSelecting()
            app.touch()
            app.show(on ? "\(ids.count) added to favourites" : "\(ids.count) removed from favourites")
        }
    }
}
