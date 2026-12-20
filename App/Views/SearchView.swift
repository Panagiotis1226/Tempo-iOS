import SwiftUI
import TempoCore

/// Search across Live TV, Movies and Series at once.
struct SearchView: View {
    private static let shown = 30

    private struct Found: Equatable {
        var items: [Item] = []
        var total = 0
    }

    @EnvironmentObject private var app: AppModel
    @State private var query = ""
    @State private var results: [Found] = [Found(), Found(), Found()]
    @State private var searched = ""

    private var words: String { query.trimmingCharacters(in: .whitespaces) }
    private var nothing: Bool { results.allSatisfy { $0.items.isEmpty } }

    var body: some View {
        List {
            if words.count < 2 {
                EmptyNote(symbol: "magnifyingglass", title: "Search everything", text: "Type two letters or more of a channel, movie or series name.")
                    .listRowBackground(Color.clear)
            } else if nothing && searched == words {
                EmptyNote(symbol: "magnifyingglass", title: "Nothing found", text: "No channel, movie or series has \"\(words)\" in its name.")
                    .listRowBackground(Color.clear)
            } else {
                ForEach(Repo.all, id: \.self) { kind in
                    let found = results[kind]
                    if !found.items.isEmpty {
                        Section {
                            ForEach(Array(found.items.enumerated()), id: \.element.id) { index, item in
                                row(item, index, found.items)
                            }
                        } header: {
                            Text(heading(kind, found))
                        }
                    }
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .screenBackground()
        .navigationTitle("Search")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Channels, movies and series")
        .autocorrectionDisabled()
        .task(id: "\(words)|\(app.revision)") {
            guard words.count >= 2 else {
                results = [Found(), Found(), Found()]
                return
            }
            try? await Task.sleep(nanoseconds: 250_000_000)
            if Task.isCancelled { return }
            let db = app.repo.db
            let hide = app.repo.hideLocked
            let text = words
            let found: [Found] = await Task.detached {
                Repo.all.map { kind in
                    Found(items: db.search(kind, text, limit: Self.shown, hideLocked: hide), total: db.searchCount(kind, text, hideLocked: hide))
                }
            }.value
            if Task.isCancelled { return }
            results = found
            searched = text
        }
    }

    private func heading(_ kind: Int, _ found: Found) -> String {
        found.total > found.items.count
            ? "\(Kind.name(kind))  ·  first \(found.items.count) of \(found.total)"
            : "\(Kind.name(kind))  ·  \(found.total)"
    }

    @ViewBuilder private func row(_ item: Item, _ index: Int, _ list: [Item]) -> some View {
        if item.kind == Kind.live {
            Button {
                app.playChannels(list, at: index, label: "Search results", tag: "")
            } label: {
                ChannelLine(number: item.num, name: item.name, icon: item.icon)
            }
            .listRowBackground(Theme.background)
            .accessibilityIdentifier("found-\(item.kind)-\(item.id)")
        } else {
            NavigationLink(value: item.kind == Kind.movie ? Route.movie(item) : Route.series(item)) {
                HStack(spacing: 12) {
                    RemoteImage(address: item.icon, side: 72) {
                        Theme.card
                    }
                    .frame(width: 40, height: 60)
                    .clipShape(RoundedRectangle(cornerRadius: 5))
                    Text(item.name)
                        .font(.subheadline)
                        .foregroundStyle(Theme.text)
                        .lineLimit(2)
                }
            }
            .listRowBackground(Theme.background)
            .accessibilityIdentifier("found-\(item.kind)-\(item.id)")
        }
    }
}
