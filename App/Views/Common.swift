import SwiftUI
import TempoCore

/// Where a tap can lead from Home, a list or search.
enum Route: Hashable {
    case browse(Int)
    case catchup
    case list(ListSpec)
    case movie(Item)
    case series(Item)
    case guide(Item)
    case search
    case settings
    case settingsSection(SettingsSection)
}

/// The screens stacked on top of Home. Every push goes through here: a stack that mixes this
/// list with screens presented some other way loses its place.
@MainActor
final class Navigator: ObservableObject {
    @Published var path: [Route] = []

    func open(_ route: Route) {
        path.append(route)
    }
}

/// One list of channels, movies or series: a category, the favourites, and so on.
struct ListSpec: Hashable {
    enum Source: Hashable {
        case all, favourites, recent, catchup
        case category(String)
    }

    let kind: Int
    let source: Source
    let title: String

    /// The name the player knows this list by, for marking it in the channel list over the picture.
    var tag: String {
        switch source {
        case .all: return Playlist.all
        case .favourites: return Playlist.favourites
        case .recent: return Playlist.recent
        case .category(let id): return Playlist.category(id)
        case .catchup: return ""
        }
    }
}

extension View {
    /// The screens every list and Home can lead to.
    func tempoDestinations() -> some View {
        navigationDestination(for: Route.self) { route in
            switch route {
            case .browse(let kind): BrowseView(kind: kind)
            case .catchup: ItemsView(spec: ListSpec(kind: Kind.live, source: .catchup, title: "Catch-up"))
            case .list(let spec): ItemsView(spec: spec)
            case .movie(let item): MovieView(item: item)
            case .series(let item): SeriesView(item: item)
            case .guide(let item): GuideView(channel: item)
            case .search: SearchView()
            case .settings: SettingsView()
            case .settingsSection(let section): SettingsPage(section: section)
            }
        }
    }

    func screenBackground() -> some View {
        background(Theme.background.ignoresSafeArea())
    }
}

/// A channel logo, or the channel's initials when it has none.
struct Logo: View {
    let address: String
    let name: String
    let side: CGFloat

    var body: some View {
        RemoteImage(address: address, side: side, fill: false) {
            Text(Choices.initials(name))
                .font(.system(size: side * 0.36, weight: .semibold))
                .foregroundStyle(Theme.dim)
        }
        .frame(width: side, height: side)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: side * 0.2))
        .clipShape(RoundedRectangle(cornerRadius: side * 0.2))
    }
}

/// A movie or series poster with its name under it. Without a width it fills the column it is in.
struct PosterTile: View {
    let item: Item
    var width: CGFloat?
    var caption: String?
    var percent: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Color.clear
                .aspectRatio(2 / 3, contentMode: .fit)
                .overlay {
                    RemoteImage(address: item.icon, side: (width ?? 130) * 1.5) {
                        ZStack {
                            Theme.card
                            Text(item.name)
                                .font(.caption)
                                .foregroundStyle(Theme.dim)
                                .multilineTextAlignment(.center)
                                .padding(6)
                        }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(alignment: .topTrailing) {
                    if item.fav {
                        Image(systemName: "star.fill")
                            .font(.caption2)
                            .foregroundStyle(Theme.gold)
                            .padding(5)
                            .background(.black.opacity(0.6), in: Circle())
                            .padding(4)
                    }
                }
                .overlay(alignment: .bottom) {
                    if let percent {
                        ProgressView(value: Double(percent), total: 100)
                            .tint(Theme.accent)
                            .padding(.horizontal, 6)
                            .padding(.bottom, 6)
                    }
                }
            // In a grid two lines are always kept for the name, so a row of posters lines up.
            Text(item.name)
                .font(.caption)
                .foregroundStyle(Theme.text)
                .lineLimit(2, reservesSpace: width == nil)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let caption {
                Text(caption)
                    .font(.caption2)
                    .foregroundStyle(Theme.dim)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(width: width)
    }
}

/// Something to say when a list is empty.
struct EmptyNote: View {
    let symbol: String
    let title: String
    var text = ""

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 34))
                .foregroundStyle(Theme.faint)
            Text(title)
                .font(.headline)
                .foregroundStyle(Theme.text)
            if !text.isEmpty {
                Text(text)
                    .font(.subheadline)
                    .foregroundStyle(Theme.dim)
                    .multilineTextAlignment(.center)
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity)
    }
}

/// Asks for the parental PIN. Digits only, four to eight of them.
struct PinPrompt: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    var hint = ""
    /// Return false to say the PIN was wrong and keep the prompt open.
    let done: (String) -> Bool

    @State private var pin = ""
    @State private var wrong = false
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                if !hint.isEmpty {
                    Text(hint)
                        .font(.subheadline)
                        .foregroundStyle(Theme.dim)
                        .multilineTextAlignment(.center)
                }
                SecureField("PIN", text: $pin)
                    .keyboardType(.numberPad)
                    .textContentType(.oneTimeCode)
                    .multilineTextAlignment(.center)
                    .font(.title2.monospacedDigit())
                    .padding(12)
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(wrong ? Theme.error : Theme.stroke))
                    .focused($focused)
                    .accessibilityIdentifier("pinField")
                    .onChange(of: pin) { now in
                        let digits = String(now.filter(\.isNumber).prefix(8))
                        if digits != now { pin = digits }
                        // Emptying the field after a wrong PIN arrives here too, and must
                        // not take the message away before it has been read.
                        if !digits.isEmpty { wrong = false }
                    }
                if wrong {
                    Text("Wrong PIN")
                        .font(.footnote)
                        .foregroundStyle(Theme.error)
                }
                Button {
                    if done(pin) {
                        dismiss()
                    } else {
                        wrong = true
                        pin = ""
                    }
                } label: {
                    Text("OK")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .foregroundStyle(.black)
                        .background(pin.count >= 4 ? Theme.accent : Theme.accent.opacity(0.4), in: RoundedRectangle(cornerRadius: 10))
                }
                .disabled(pin.count < 4)
                .accessibilityIdentifier("pinOK")
                Spacer()
            }
            .padding(20)
            .screenBackground()
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .onAppear { focused = true }
        }
        .presentationDetents([.medium])
        .preferredColorScheme(.dark)
    }
}

/// What a PIN prompt is for; a sheet is shown while one is set.
struct PinRequest: Identifiable {
    let id = UUID()
    let title: String
    var hint = ""
    let done: (String) -> Bool
}

extension View {
    func pinSheet(_ request: Binding<PinRequest?>) -> some View {
        sheet(item: request) { r in
            PinPrompt(title: r.title, hint: r.hint, done: r.done)
        }
    }
}

/// A star that adds to or takes from the favourites.
struct FavouriteButton: View {
    @EnvironmentObject private var app: AppModel
    let item: Item
    @State private var on: Bool

    init(item: Item) {
        self.item = item
        _on = State(initialValue: item.fav)
    }

    var body: some View {
        Button {
            on.toggle()
            app.repo.db.setFav(item.kind, item.id, on)
            app.touch()
        } label: {
            Image(systemName: on ? "star.fill" : "star")
                .foregroundStyle(on ? Theme.gold : Theme.dim)
        }
        .accessibilityLabel(on ? "Remove from favourites" : "Add to favourites")
        .accessibilityIdentifier("favourite")
    }
}

extension AppModel {
    /// Flips the star on a channel, movie or series.
    func toggleFavourite(_ item: Item) {
        repo.db.setFav(item.kind, item.id, !item.fav)
        touch()
    }
}
