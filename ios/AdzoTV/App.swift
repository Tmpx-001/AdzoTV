import SwiftUI

extension Color {
    static let bg = Color(red: 0.055, green: 0.067, blue: 0.086)
    static let panel = Color(red: 0.11, green: 0.13, blue: 0.16)
    static let accentTV = Color(red: 0.96, green: 0.647, blue: 0.14)
}

@main struct AdzoTVApp: App {
    @StateObject private var library = Library()
    var body: some Scene {
        WindowGroup { RootView().environmentObject(library).tint(.accentTV).preferredColorScheme(.dark) }
    }
}

struct RootView: View {
    @EnvironmentObject var library: Library
    var body: some View {
        if library.playlist.isEmpty { SetupView(firstTime: true) } else {
            TabView {
                ForEach(Section.allCases) { s in
                    SectionView(section: s).id("\(s.rawValue)\(library.generation)")
                        .tabItem { Label(s.rawValue, systemImage: s.icon) }
                }
                SetupView(firstTime: false).tabItem { Label("Réglages", systemImage: "gearshape") }
            }
        }
    }
}

struct SetupView: View {
    let firstTime: Bool
    @EnvironmentObject var library: Library
    @State private var text = ""
    @State private var saved = false
    private var clean: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            Form {
                SwiftUI.Section {
                    TextField("http://…/get.php?username=…", text: $text, axis: .vertical)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button(firstTime ? "Charger la playlist" : "Enregistrer") { library.playlist = clean; saved = true }
                        .disabled(!clean.lowercased().hasPrefix("http") || URL(string: clean) == nil)
                } header: { Text("Adresse de ta playlist M3U") } footer: {
                    Text("Les films et séries demandent un lien du type get.php?username=…&password=…")
                }
                if !firstTime {
                    Button("Actualiser le catalogue") { library.reset(); saved = true }
                }
                if saved { Text("C'est fait, retourne dans Live, Séries ou Films.").foregroundStyle(.secondary) }
            }
            .navigationTitle(firstTime ? "ADZO TV" : "Réglages")
        }
        .onAppear { text = library.playlist; saved = false }
    }
}

struct SectionView: View {
    let section: Section
    @EnvironmentObject var library: Library
    @State private var universe: Universe?
    @State private var showFavorites = false
    @State private var folder: Category?
    @State private var items: [Item] = []
    @State private var loading = true
    @State private var error: String?
    @State private var search = ""
    @State private var playing: Item?
    @State private var retry = 0
    @State private var guide: Item?

    private struct Query: Equatable { var universe: Universe?; var folder: Category?; var retry: Int }
    private var folders: [Category] { library.folders(section, universe) }
    private var shown: [Item] {
        let base = showFavorites ? library.favorites[section] ?? [] : items
        return search.isEmpty ? base : base.filter { $0.name.localizedStandardContains(search) }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 8) {
                chips
                if !showFavorites, let folder { folderMenu(folder) }
                content.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(Color.bg)
            .navigationTitle(section.rawValue)
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $search, prompt: "Rechercher ici")
            .navigationDestination(for: Item.self) { EpisodesView(series: $0) }
        }
        .task(id: Query(universe: universe, folder: folder, retry: retry)) { await load() }
        .fullScreenCover(item: $playing) { PlayerScreen(item: $0, xtream: library.xtream) }
        .sheet(item: $guide) { GuideSheet(item: $0, xtream: library.xtream).presentationDetents([.medium, .large]) }
    }

    private var chips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chip("Tout", selected: universe == nil && !showFavorites) { pick(nil) }
                chip("★ Favoris", selected: showFavorites) { showFavorites = true; search = "" }
                ForEach(library.universes(section)) { u in chip(u.name, selected: universe == u && !showFavorites) { pick(u) } }
            }.padding(.horizontal)
        }.padding(.top, 6)
    }

    private func chip(_ name: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(name).font(.subheadline.weight(.semibold)).padding(.horizontal, 14).frame(minHeight: 44)
                .background(selected ? Color.accentTV : .panel, in: Capsule()).foregroundStyle(selected ? .black : .white)
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func folderMenu(_ current: Category) -> some View {
        Menu {
            ForEach(folders) { f in Button(f.name) { folder = f } }
        } label: {
            HStack { Text(current.name).lineLimit(1); Spacer(); Image(systemName: "chevron.up.chevron.down") }
                .padding(.horizontal, 14).frame(minHeight: 44).background(Color.panel, in: RoundedRectangle(cornerRadius: 10))
        }.padding(.horizontal).accessibilityIdentifier("dossier")
    }

    private func pick(_ u: Universe?) { showFavorites = false; search = ""; items = []; universe = u; folder = library.folders(section, u).first }

    @ViewBuilder private var content: some View {
        if loading && !showFavorites {
            ProgressView(folder?.id == "@saga" ? "Recherche dans tout le catalogue…" : "Chargement…")
        } else if let error, !showFavorites {
            ContentUnavailableView {
                Label("Chargement impossible", systemImage: "wifi.exclamationmark")
            } description: { Text(error) } actions: { Button("Réessayer") { retry += 1 }.buttonStyle(.borderedProminent) }
        } else if shown.isEmpty {
            ContentUnavailableView(showFavorites ? "Aucun favori" : "Rien à afficher", systemImage: section.icon,
                description: Text(showFavorites ? "Appuie longuement sur un titre pour l'ajouter."
                    : section != .live && library.xtream == nil ? "Les films et séries demandent un lien get.php?username=…&password=…" : ""))
        } else if section == .live {
            List(shown) { i in open(i) { ChannelRow(item: i, favorite: library.isFavorite(i, section), xtream: library.xtream) }.listRowBackground(Color.bg) }.listStyle(.plain)
        } else {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 105), spacing: 12, alignment: .top)], spacing: 14) {
                    ForEach(shown) { i in open(i) { Poster(item: i, favorite: library.isFavorite(i, section)) } }
                }.padding(.horizontal)
            }
        }
    }

    @ViewBuilder private func open<V: View>(_ i: Item, @ViewBuilder label: () -> V) -> some View {
        Group {
            if section == .series { NavigationLink(value: i, label: label) } else { Button { playing = i } label: { label() } }
        }
        .buttonStyle(.plain)
        .contextMenu {
            if section == .live, library.xtream != nil { Button { guide = i } label: { Label("Voir les programmes", systemImage: "calendar") } }
            Button { library.toggleFavorite(i, section) } label: {
                library.isFavorite(i, section) ? Label("Retirer des favoris", systemImage: "star.slash") : Label("Ajouter aux favoris", systemImage: "star")
            }
        }
    }

    private func load() async {
        loading = true; error = nil
        do {
            try await library.loadCategories(section)
            if folder == nil { folder = folders.first }
            guard let folder else { items = []; loading = false; return }
            let r = try await library.items(section, folder, universe)
            if Task.isCancelled { return }
            items = r
        } catch {
            if Task.isCancelled { return }
            items = []; self.error = error.localizedDescription
        }
        loading = false
    }
}

struct ChannelRow: View {
    let item: Item, favorite: Bool
    var xtream: Xtream?
    @State private var programmes: [Programme] = []
    @State private var now = Date()

    var body: some View {
        HStack(spacing: 12) {
            Artwork(url: item.image, icon: "tv").frame(width: 60, height: 40)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.name).lineLimit(2)
                if let p = programmes.first(where: { $0.stop > now }) {
                    if p.start <= now {
                        Text(p.title).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        ProgressView(value: p.progress(at: now)).accessibilityHidden(true)
                    } else {
                        Text("\(p.start.formatted(date: .omitted, time: .shortened))  \(p.title)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
            Spacer()
            if favorite { Image(systemName: "star.fill").foregroundStyle(Color.accentTV) }
        }
        .contentShape(Rectangle())
        .task(id: item.id) {
            guard xtream != nil, item.isLive else { return }
            // On ne demande pas le guide des chaînes qui défilent vite
            try? await Task.sleep(for: .milliseconds(300))
            while !Task.isCancelled {
                let list = await Guide.programmes(item, xtream)
                if Task.isCancelled { return }
                programmes = list; now = Date()
                try? await Task.sleep(for: .seconds(60))
            }
        }
    }
}

struct GuideSheet: View {
    let item: Item, xtream: Xtream?
    @Environment(\.dismiss) private var dismiss
    @State private var programmes: [Programme]?

    var body: some View {
        NavigationStack {
            Group {
                if let programmes {
                    if programmes.isEmpty {
                        ContentUnavailableView("Pas de guide", systemImage: "calendar", description: Text("Ton fournisseur ne donne pas de programme pour cette chaîne."))
                    } else {
                        List(programmes) { p in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(p.hours).font(.caption.monospacedDigit()).foregroundStyle(p.start <= Date() ? Color.accentTV : .secondary)
                                Text(p.title).font(.headline)
                                if !p.summary.isEmpty { Text(p.summary).font(.subheadline).foregroundStyle(.secondary) }
                            }
                        }
                    }
                } else { ProgressView("Chargement…") }
            }
            .navigationTitle(item.name).navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Fermer") { dismiss() } }
        }
        .task { programmes = await Guide.programmes(item, xtream) }
    }
}

/// Sous la vidéo : maintenant, ensuite, et le résumé.
struct NowNext: View {
    let item: Item, xtream: Xtream?
    @Environment(\.verticalSizeClass) private var height
    @State private var programmes: [Programme] = []
    @State private var now = Date()

    var body: some View {
        let list = programmes.filter { $0.stop > now }
        VStack(alignment: .leading, spacing: 6) {
            // En paysage, toute la place va à l'image
            if height != .compact, let first = list.first {
                let current = first.start <= now ? first : nil
                if let p = current {
                    Text("Maintenant · \(p.hours)").font(.caption).foregroundStyle(Color.accentTV)
                    Text(p.title).font(.headline)
                    ProgressView(value: p.progress(at: now)).accessibilityHidden(true)
                    if !p.summary.isEmpty { Text(p.summary).font(.subheadline).foregroundStyle(.secondary).lineLimit(4) }
                }
                if let next = current == nil ? first : list.dropFirst().first {
                    Text("Ensuite · \(next.start.formatted(date: .omitted, time: .shortened))  \(next.title)").font(.subheadline)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal).padding(.vertical, 8)
        .task {
            while !Task.isCancelled {
                programmes = await Guide.programmes(item, xtream); now = Date()
                try? await Task.sleep(for: .seconds(60))
            }
        }
    }
}

struct Poster: View {
    let item: Item, favorite: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Color.panel.aspectRatio(2 / 3, contentMode: .fit)
                .overlay { Artwork(url: item.image, icon: "film", fill: true) }
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(alignment: .topTrailing) {
                    if favorite { Image(systemName: "star.fill").foregroundStyle(Color.accentTV).padding(6).background(.black.opacity(0.6), in: Circle()).padding(4) }
                }
            Text(item.name).font(.caption).lineLimit(2, reservesSpace: true).multilineTextAlignment(.leading)
        }.contentShape(Rectangle())
    }
}

struct Artwork: View {
    let url: String?, icon: String
    var fill = false
    var body: some View {
        AsyncImage(url: url.flatMap(URL.init(string:))) { phase in
            if let i = phase.image { i.resizable().aspectRatio(contentMode: fill ? .fill : .fit) }
            else { Image(systemName: icon).foregroundStyle(.secondary) }
        }
    }
}

struct EpisodesView: View {
    let series: Item
    @EnvironmentObject var library: Library
    @State private var seasons: [(season: Int, episodes: [Item])] = []
    @State private var state = "Chargement…"
    @State private var playing: Item?

    var body: some View {
        List {
            if seasons.isEmpty { Text(state).foregroundStyle(.secondary) }
            ForEach(seasons, id: \.season) { s in
                SwiftUI.Section("Saison \(s.season)") {
                    ForEach(s.episodes) { e in Button { playing = e } label: { ChannelRow(item: e, favorite: false) }.buttonStyle(.plain) }
                }
            }
        }
        .navigationTitle(series.name)
        .task {
            guard seasons.isEmpty else { return }
            do { seasons = try await library.xtream?.episodes(series) ?? []; if seasons.isEmpty { state = "Aucun épisode" } }
            catch { state = "Épisodes indisponibles : \(error.localizedDescription)" }
        }
        .fullScreenCover(item: $playing) { PlayerScreen(item: $0, xtream: nil) }
    }
}
