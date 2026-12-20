import SwiftUI
import TempoCore

/// The channel list over the picture: the list being watched, or any other category, without
/// leaving the channel that is on.
struct ChannelPanel: View {
    private struct Choice: Identifiable {
        let id: String
        let name: String
        let count: Int
    }

    @ObservedObject var model: PlayerModel
    let close: () -> Void

    @State private var choosing = false
    @State private var groups: [Choice] = []
    /// A list other than the one being watched, while it is being looked through.
    @State private var other: (list: [Item], label: String, tag: String)?
    @State private var loading = false

    private var playlist: Playlist { model.playlist }
    private var heading: String {
        if choosing { return "Categories" }
        if let other { return other.label }
        return playlist.label.isEmpty ? "Channels" : playlist.label
    }

    var body: some View {
        GeometryReader { space in
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    header
                    Divider().overlay(Theme.stroke)
                    if choosing {
                        categories
                    } else if loading {
                        Spacer()
                        ProgressView().tint(.white)
                        Spacer()
                    } else {
                        channels
                    }
                }
                .frame(width: min(360, space.size.width * 0.86))
                .background(Theme.panel.opacity(0.96).ignoresSafeArea())
                Color.black.opacity(0.35)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture(perform: close)
            }
        }
        .gesture(DragGesture(minimumDistance: 40).onEnded { drag in
            if drag.translation.width < -40 { close() }
        })
    }

    private var header: some View {
        HStack(spacing: 8) {
            Button {
                choosing.toggle()
                if choosing && groups.isEmpty { loadGroups() }
            } label: {
                HStack(spacing: 6) {
                    Text(heading)
                        .font(.headline)
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                    Image(systemName: choosing ? "chevron.up" : "chevron.down")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(Theme.dim)
                }
            }
            .accessibilityIdentifier("panelCategories")
            Spacer()
            Button(action: close) {
                Image(systemName: "xmark")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.dim)
                    .frame(width: 40, height: 40)
            }
            .accessibilityLabel("Close the channel list")
        }
        .padding(.leading, 16)
        .padding(.trailing, 6)
        .padding(.vertical, 6)
    }

    // MARK: - Channels

    private var channels: some View {
        let count = other?.list.count ?? playlist.size
        let playing = model.entry?.streamId
        return ScrollViewReader { proxy in
            List {
                ForEach(0..<count, id: \.self) { i in
                    let row = entry(i)
                    Button {
                        pick(i)
                    } label: {
                        ChannelLine(number: row.number, name: row.name, icon: row.icon, on: row.id == playing)
                    }
                    .listRowBackground(row.id == playing ? Theme.cardHigh : Color.clear)
                    .listRowSeparatorTint(Theme.stroke)
                    .id(i)
                }
                if count == 0 {
                    Text("Nothing here.")
                        .font(.subheadline)
                        .foregroundStyle(Theme.dim)
                        .listRowBackground(Color.clear)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .onAppear {
                if other == nil { proxy.scrollTo(playlist.index, anchor: .center) }
            }
        }
        // A different list is a different table: start it from the top.
        .id("\(other?.tag ?? playlist.tag)-\(count)")
    }

    private func entry(_ i: Int) -> (id: Int, number: Int, name: String, icon: String) {
        if let other {
            let item = other.list[i]
            return (item.id, item.num, item.name, item.icon)
        }
        let e = playlist.entry(i)
        return (e.streamId, e.number, e.title, e.icon)
    }

    private func pick(_ i: Int) {
        if let other {
            model.watch(other.list, at: i, label: other.label, tag: other.tag)
        } else {
            model.tune(i, delay: 0)
        }
        close()
    }

    // MARK: - Categories

    private var categories: some View {
        List(groups) { group in
            Button {
                open(group)
            } label: {
                HStack {
                    Text(group.name)
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                    Spacer()
                    Text("\(group.count)")
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(Theme.faint)
                }
            }
            .listRowBackground(group.id == (other?.tag ?? playlist.tag) ? Theme.cardHigh : Color.clear)
            .listRowSeparatorTint(Theme.stroke)
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
    }

    private func loadGroups() {
        let repo = model.repo
        let db = repo.db
        let hide = repo.hideLocked
        Task {
            let found: [Choice] = await Task.detached {
                let locked = hide ? db.lockedCategories(Kind.live) : []
                var out = [
                    Choice(id: Playlist.favourites, name: "Favourites", count: db.favCount(Kind.live, hideLocked: hide)),
                    Choice(id: Playlist.recent, name: "Recently watched", count: db.recentCount(Kind.live, hideLocked: hide)),
                    Choice(id: Playlist.all, name: "All channels", count: db.count(Kind.live, hideLocked: hide)),
                ].filter { $0.count > 0 }
                out += db.categories(Kind.live).filter { !locked.contains($0.id) }
                    .map { Choice(id: Playlist.category($0.id), name: $0.name, count: $0.count) }
                return out
            }.value
            groups = found
        }
    }

    private func open(_ group: Choice) {
        choosing = false
        if group.id == playlist.tag {
            other = nil      // the list already being watched
            return
        }
        let repo = model.repo
        let db = repo.db
        let hide = repo.hideLocked
        let sort = repo.sort(Kind.live)
        loading = true
        Task {
            let list: [Item] = await Task.detached {
                switch group.id {
                case Playlist.favourites: return db.items(Kind.live, favOnly: true, sort: sort, hideLocked: hide)
                case Playlist.recent: return db.items(Kind.live, recentOnly: true, hideLocked: hide)
                case Playlist.all: return db.items(Kind.live, sort: sort, hideLocked: hide)
                default: return db.items(Kind.live, cat: String(group.id.dropFirst(4)), sort: sort)
                }
            }.value
            other = (list, group.name, group.id)
            loading = false
        }
    }
}

/// One channel in a list: number, logo, name.
struct ChannelLine: View {
    let number: Int
    let name: String
    let icon: String
    var on = false

    var body: some View {
        HStack(spacing: 12) {
            if number > 0 {
                Text("\(number)")
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(Theme.faint)
                    .frame(width: 40, alignment: .trailing)
            }
            Logo(address: icon, name: name, side: 36)
            Text(name)
                .font(.subheadline)
                .foregroundStyle(on ? Theme.accent : Theme.text)
                .lineLimit(2)
            Spacer(minLength: 0)
            if on {
                Image(systemName: "play.fill")
                    .font(.caption)
                    .foregroundStyle(Theme.accent)
            }
        }
        .contentShape(Rectangle())
    }
}
