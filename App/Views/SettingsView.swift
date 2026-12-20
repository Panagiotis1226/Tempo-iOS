import SwiftUI
import TempoCore

struct SettingsView: View {
    @EnvironmentObject private var app: AppModel
    @State private var cacheBytes: Int64 = 0
    @State private var pin: PinRequest?
    @State private var confirmClear = false
    @State private var confirmRemove = false
    @State private var askAgent = false
    @State private var agent = ""

    private var repo: Repo { app.repo }

    /// A binding to a stored setting that redraws the screen as soon as it is changed.
    private func setting<T>(_ get: @escaping @autoclosure () -> T, _ set: @escaping (T) -> Void) -> Binding<T> {
        Binding(get: get, set: { value in
            set(value)
            app.touch()
        })
    }

    var body: some View {
        Form {
            library
            playback
            guide
            connection
            parental
            storage
            account
            about
        }
        .scrollContentBackground(.hidden)
        .screenBackground()
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
        .pinSheet($pin)
        .task(id: app.revision) {
            let images = app.images
            cacheBytes = await Task.detached { images.sizeOnDisk() }.value
        }
        .confirmationDialog("Clear the cache?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Clear cache", role: .destructive) {
                Task { await app.clearCache() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Stored channel logos and posters are deleted. They are fetched again when needed. Your users, lists, favourites, resume positions and settings are kept.")
        }
        .confirmationDialog("Remove \(app.account?.username ?? "")?", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("Remove", role: .destructive) { repo.logout() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Favourites, resume positions and locks for this user are deleted from this device.")
        }
        .alert("User-Agent", isPresented: $askAgent) {
            TextField("Player name", text: $agent)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("Save") {
                repo.userAgent = agent
                app.touch()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Type the name exactly as your provider gave it. Leave it empty to go back to Standard.")
        }
    }

    // MARK: - Library

    private func stamp(_ kind: Int) -> String {
        let at = repo.lastSync(kind)
        if case .running(_, _, let now, let queued) = app.sync {
            if now == kind { return "Downloading…" }
            if queued.contains(kind) { return "Waiting…" }
            if at == 0 { return "Updating…" }
        }
        if repo.lastSyncError(kind) != nil { return "Failed" }
        if at == 0 { return "Never updated" }
        let date = Date(timeIntervalSince1970: Double(at) / 1000)
        if Calendar.current.isDateInToday(date) { return "Updated " + repo.clock().string(from: date) }
        let format = DateFormatter()
        format.dateStyle = .medium
        return "Updated " + format.string(from: date)
    }

    private var overall: String {
        if case .running(let done, let total, _, _) = app.sync {
            return "\(done) of \(total) \(total == 1 ? "list" : "lists") done"
        }
        return ""
    }

    private var library: some View {
        Section {
            ForEach(Repo.all, id: \.self) { kind in
                Button {
                    app.refresh([kind], Kind.name(kind))
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        value("Refresh \(Kind.name(kind))", stamp(kind))
                        if let why = repo.lastSyncError(kind), !app.sync.isRunning {
                            Text("The last refresh failed: \(why).\(repo.lastSync(kind) > 0 ? " The list from before is still in use." : "") Tap to try again.")
                                .font(.caption)
                                .foregroundStyle(Theme.error)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .accessibilityIdentifier("refresh-\(kind)")
            }
            Button {
                app.refresh(Repo.all, "everything")
            } label: {
                value("Refresh everything", overall)
            }
            .accessibilityIdentifier("refreshAll")
            Toggle("Refresh when the app opens", isOn: setting(repo.autoRefresh) { repo.autoRefresh = $0 })
            if repo.autoRefresh {
                Picker("Refresh lists older than", selection: setting(repo.refreshHours) { repo.refreshHours = $0 }) {
                    ForEach(Choices.refreshHours, id: \.hours) { Text($0.label).tag($0.hours) }
                }
            }
            NavigationLink {
                HiddenCategories()
            } label: {
                let hidden = Repo.all.reduce(0) { $0 + repo.db.hiddenCount($1) }
                value("Hidden categories", hidden == 0 ? "None" : "\(hidden)", tappable: false)
            }
            .accessibilityIdentifier("hiddenCategories")
        } header: {
            Text("Library")
        } footer: {
            Text("Refresh everything downloads all three lists one after the other: Live TV, then Movies, then Series. Big movie and series lists can take a few minutes.")
        }
    }

    // MARK: - Playback

    private var playback: some View {
        Section {
            Picker("Live stream format", selection: setting(repo.liveFormat) { repo.liveFormat = $0 }) {
                Text("MPEG-TS").tag("ts")
                Text("HLS").tag("m3u8")
            }
            Picker("Buffer", selection: setting(repo.buffer) { repo.buffer = $0 }) {
                Text("Small  ·  fastest channel change").tag(Repo.bufferSmall)
                Text("Normal").tag(Repo.bufferNormal)
                Text("Large  ·  steadier on a weak connection").tag(Repo.bufferLarge)
            }
            Picker("Video decoder", selection: setting(repo.softwareVideo) { repo.softwareVideo = $0 }) {
                Text("Hardware").tag(false)
                Text("Software").tag(true)
            }
            Picker("Picture size", selection: setting(repo.picture) { repo.picture = $0 }) {
                ForEach([Repo.pictureFit, Repo.pictureStretch, Repo.pictureZoom], id: \.self) { Text(Choices.picture($0)).tag($0) }
            }
            Picker("Audio language", selection: setting(repo.audioLanguage) { repo.audioLanguage = $0 }) {
                Text("Provider's choice").tag("")
                ForEach(Choices.languages, id: \.code) { Text($0.name).tag($0.code) }
            }
            Picker("Subtitles", selection: setting(repo.subtitleLanguage) { repo.subtitleLanguage = $0 }) {
                Text("Off").tag("")
                ForEach(Choices.languages, id: \.code) { Text($0.name).tag($0.code) }
            }
            Picker("Video player", selection: setting(repo.externalPlayer) { repo.externalPlayer = $0 }) {
                Text("Built-in").tag(false)
                Text("VLC app").tag(true)
            }
            Toggle("Play the next episode", isOn: setting(repo.autoNext) { repo.autoNext = $0 })
        } header: {
            Text("Playback")
        } footer: {
            Text("MPEG-TS changes channel fastest and suits most providers; if a channel will not start in one format the player tries the other by itself. Choose the Software decoder only if the picture is black, green or broken up while the sound plays. Sound track, subtitles and picture size can also be changed while watching.")
        }
    }

    // MARK: - Guide and connection

    private var guide: some View {
        Section {
            Picker("Clock", selection: setting(repo.time24) { repo.time24 = $0 }) {
                Text("12-hour").tag(false)
                Text("24-hour").tag(true)
            }
            Picker("Guide time shift", selection: setting(repo.epgShift) { repo.epgShift = $0 }) {
                ForEach(Array(-12...12), id: \.self) { Text(($0 >= 0 ? "+" : "") + "\($0) h").tag($0) }
            }
        } header: {
            Text("Guide")
        } footer: {
            Text("If every programme in the guide is early or late by the same number of hours, correct it with the time shift.")
        }
    }

    private var connection: some View {
        Section {
            Picker("User-Agent", selection: Binding(
                get: { Choices.userAgents.contains { $0.value == repo.userAgent } ? repo.userAgent : "custom" },
                set: { picked in
                    if picked == "custom" {
                        agent = Choices.userAgents.contains { $0.value == repo.userAgent } ? "" : repo.userAgent
                        askAgent = true
                    } else {
                        repo.userAgent = picked
                        app.touch()
                    }
                }
            )) {
                ForEach(Choices.userAgents, id: \.value) { Text($0.name).tag($0.value) }
                Text(Choices.userAgent(repo.userAgent) == "Custom" ? "Custom  ·  \(repo.userAgent)" : "Custom…").tag("custom")
            }
            .accessibilityIdentifier("userAgent")
        } header: {
            Text("Connection")
        } footer: {
            Text("The player name this app gives your provider's server, for lists and for streams. Leave it on Standard unless your provider asks for a particular player or refuses to answer.")
        }
    }

    // MARK: - Parental control

    private var parental: some View {
        Section {
            if !repo.hasPin {
                Button("Set a PIN") {
                    pin = PinRequest(title: "Choose a PIN", hint: "Four to eight digits.") { typed in
                        repo.setPin(typed)
                        repo.unlocked = true
                        app.show("PIN saved")
                        return true
                    }
                }
                .accessibilityIdentifier("setPin")
            } else {
                if repo.unlocked {
                    Button {
                        repo.unlocked = false
                        app.show("Locked categories are hidden again")
                    } label: {
                        value("Lock now", "Unlocked")
                    }
                    .accessibilityIdentifier("lockNow")
                } else {
                    Button {
                        pin = PinRequest(title: "Enter the PIN") { typed in
                            guard repo.checkPin(typed) else { return false }
                            repo.unlocked = true
                            return true
                        }
                    } label: {
                        value("Unlock", "Locked")
                    }
                    .accessibilityIdentifier("unlock")
                }
                Button("Change the PIN") {
                    pin = PinRequest(title: "Current PIN") { old in
                        guard repo.checkPin(old) else { return false }
                        // The first prompt has to be gone before the second can come up.
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                            pin = PinRequest(title: "New PIN", hint: "Four to eight digits.") { new in
                                repo.setPin(new)
                                app.show("PIN changed")
                                return true
                            }
                        }
                        return true
                    }
                }
                Button("Remove the PIN", role: .destructive) {
                    pin = PinRequest(title: "Current PIN", hint: "Removing the PIN makes everything visible.") { old in
                        guard repo.checkPin(old) else { return false }
                        repo.setPin(nil)
                        app.show("PIN removed")
                        return true
                    }
                }
            }
        } header: {
            Text("Parental control")
        } footer: {
            Text("Touch and hold a category in Live TV, Movies or Series to lock it. Locked categories stay out of lists and search until the PIN is entered.")
        }
    }

    // MARK: - Storage, account, about

    private var storage: some View {
        Section {
            Button {
                confirmClear = true
            } label: {
                value("Clear cache", Choices.megabytes(cacheBytes))
            }
            .accessibilityIdentifier("clearCache")
            Picker("Clear cache automatically", selection: setting(repo.cacheClearDays) { repo.cacheClearDays = $0 }) {
                ForEach(Choices.cacheDays, id: \.days) { Text($0.label).tag($0.days) }
            }
            Picker("Clear cache when it passes", selection: setting(repo.cacheLimitMb) { repo.cacheLimitMb = $0 }) {
                ForEach(Choices.cacheMb, id: \.mb) { Text($0.label).tag($0.mb) }
            }
        } header: {
            Text("Storage")
        } footer: {
            Text("The cache holds channel logos and posters. It is checked when the app is opened.")
        }
    }

    @ViewBuilder private var account: some View {
        if let a = app.account {
            Section("Account") {
                value("Subscription", a.status.isEmpty ? "Unknown" : a.status, tappable: false)
                value("User", a.username, tappable: false)
                value("Server", a.server, tappable: false)
                value("Expires", expiry(a), tappable: false)
                value("Screens at once", a.maxConnections > 0 ? "\(a.maxConnections)" : "Not stated", tappable: false)
                NavigationLink("Edit this user") {
                    LoginView(mode: .edit)
                }
                .accessibilityIdentifier("editThisUser")
                Button("Remove this user", role: .destructive) { confirmRemove = true }
                    .accessibilityIdentifier("removeThisUser")
            }
        }
    }

    private func expiry(_ a: Account) -> String {
        guard a.expDate > 0 else { return "Never" }
        let format = DateFormatter()
        format.dateStyle = .medium
        return format.string(from: Date(timeIntervalSince1970: TimeInterval(a.expDate)))
    }

    private var about: some View {
        Section {
            let info = Bundle.main.infoDictionary
            value("Version", "\(info?["CFBundleShortVersionString"] as? String ?? "") (\(info?["CFBundleVersion"] as? String ?? ""))", tappable: false)
        } header: {
            Text("About")
        } footer: {
            Text("Tempo plays the lists your provider gives you. It comes with no channels of its own.")
        }
    }

    private func value(_ title: String, _ text: String, tappable: Bool = true) -> some View {
        HStack {
            Text(title)
                .foregroundStyle(Theme.text)
            Spacer(minLength: 12)
            Text(text)
                .foregroundStyle(Theme.dim)
                .multilineTextAlignment(.trailing)
        }
        .accessibilityElement(children: tappable ? .combine : .contain)
    }
}

/// Picks which section's categories to show or hide.
private struct HiddenCategories: View {
    @EnvironmentObject private var app: AppModel

    var body: some View {
        List {
            Section {
                ForEach(Repo.all, id: \.self) { kind in
                    NavigationLink {
                        CategoryEditor(kind: kind, pushed: true)
                    } label: {
                        let hidden = app.repo.db.hiddenCount(kind)
                        HStack {
                            Text(Kind.name(kind))
                            Spacer()
                            Text(hidden == 0 ? "None hidden" : "\(hidden) hidden")
                                .foregroundStyle(Theme.dim)
                        }
                    }
                    .accessibilityIdentifier("hidden-\(kind)")
                }
            } footer: {
                Text("Hidden categories are left out of the lists, of All and of search. The same choice is in each section's menu.")
            }
        }
        .scrollContentBackground(.hidden)
        .screenBackground()
        .navigationTitle("Hidden categories")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Every category of a section with a switch: on to show it, off to hide it.
struct CategoryEditor: View {
    @EnvironmentObject private var app: AppModel
    @Environment(\.dismiss) private var dismiss
    let kind: Int
    /// True when shown inside Settings rather than as a sheet of its own.
    var pushed = false

    @State private var all: [TempoCore.Category] = []
    @State private var hidden: Set<String> = []
    @State private var query = ""

    private var shown: [TempoCore.Category] {
        let words = query.trimmingCharacters(in: .whitespaces)
        return words.isEmpty ? all : all.filter { $0.name.localizedCaseInsensitiveContains(words) }
    }

    var body: some View {
        if pushed {
            content
        } else {
            NavigationStack {
                content
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { dismiss() }
                        }
                    }
            }
            .preferredColorScheme(.dark)
        }
    }

    private var content: some View {
        List {
            Section {
                ForEach(shown, id: \.id) { category in
                    Toggle(isOn: Binding(
                        get: { !hidden.contains(category.id) },
                        set: { on in
                            if on { hidden.remove(category.id) } else { hidden.insert(category.id) }
                            app.repo.db.setHidden(kind, category.id, !on)
                            app.touch()
                        }
                    )) {
                        HStack {
                            Text(category.name)
                                .foregroundStyle(Theme.text)
                            Spacer()
                            Text("\(category.count)")
                                .font(.footnote.monospacedDigit())
                                .foregroundStyle(Theme.faint)
                        }
                    }
                    .accessibilityIdentifier("show-\(category.id)")
                }
            } header: {
                Text("\(all.count - hidden.intersection(Set(all.map(\.id))).count) of \(all.count) shown")
            }
        }
        .scrollContentBackground(.hidden)
        .screenBackground()
        .navigationTitle("\(Kind.name(kind)) categories")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Find a category")
        .autocorrectionDisabled()
        .toolbar {
            ToolbarItem(placement: .bottomBar) {
                HStack {
                    Button("Show all") { setAll(hide: false) }
                        .accessibilityIdentifier("showAll")
                    Spacer()
                    Button("Hide all") { setAll(hide: true) }
                        .accessibilityIdentifier("hideAll")
                }
            }
        }
        .task {
            let db = app.repo.db
            let kind = kind
            let found = await Task.detached { (db.categories(kind, includeHidden: true), db.hiddenCategories(kind)) }.value
            all = found.0
            hidden = found.1
        }
    }

    /// Shows or hides everything listed: all categories, or the ones a search found.
    private func setAll(hide: Bool) {
        for category in shown {
            if hide { hidden.insert(category.id) } else { hidden.remove(category.id) }
        }
        app.repo.db.setHiddenAll(kind, Array(hidden))
        app.touch()
    }
}
