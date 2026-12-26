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
    @State private var found: [SearchGroup]?
    @State private var playing: Item?
    @State private var retry = 0

    private struct Search: Equatable { var term: String; var retry: Int }
    private var term: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }
    /// Dès deux lettres, on cherche dans tout le catalogue (sauf dans les favoris, qu'on filtre sur place)
    private var searching: Bool { !showFavorites && term.count >= 2 }
    private struct Query: Equatable { var universe: Universe?; var folder: Category?; var retry: Int }
    private var folders: [Category] { library.folders(section, universe) }
    private var shown: [Item] {
        guard showFavorites else { return items }
        let base = library.favorites[section] ?? []
        return term.isEmpty ? base : base.filter { $0.name.localizedStandardContains(term) }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 8) {
                if !searching {
                    chips
                    if !showFavorites, let folder { folderMenu(folder) }
                }
                Group { if searching { results } else { content } }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(Color.bg)
            .navigationTitle(section.rawValue)
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $search, prompt: showFavorites ? "Dans tes favoris" : section == .live ? "Toutes les chaînes" : "Tous les films et séries")
            .autocorrectionDisabled()
            .navigationDestination(for: Item.self) { i in
                if i.id.hasPrefix("series/") { EpisodesView(series: i) } else { MovieView(movie: i) }
            }
        }
        .task(id: Query(universe: universe, folder: folder, retry: retry)) { await load() }
        .task(id: Search(term: searching ? term : "", retry: retry)) {
            guard searching else { found = nil; return }
            try? await Task.sleep(for: .milliseconds(300))   // on attend la fin de la frappe
            if Task.isCancelled { return }
            let r = await library.search(term, from: section)
            if !Task.isCancelled { found = r }
        }
        .fullScreenCover(item: $playing) { PlayerScreen(item: $0) }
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

    @ViewBuilder private var results: some View {
        if let found {
            if found.allSatisfy({ $0.items.isEmpty }) {
                if let e = found.first(where: { $0.error != nil })?.error {
                    ContentUnavailableView {
                        Label("Recherche impossible", systemImage: "wifi.exclamationmark")
                    } description: { Text(e) } actions: { Button("Réessayer") { self.found = nil; retry += 1 }.buttonStyle(.borderedProminent) }
                } else { ContentUnavailableView("Aucun résultat", systemImage: "magnifyingglass", description: Text("Rien dans tout le catalogue pour « \(term) ».")) }
            } else if section == .live {
                channelList(found.flatMap(\.items))
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        ForEach(found) { g in
                            if !g.items.isEmpty || g.error != nil {
                                Text("\(g.section.rawValue) (\(g.items.count))").font(.headline).padding(.horizontal).accessibilityAddTraits(.isHeader)
                                if let e = g.error { Text(e).font(.subheadline).foregroundStyle(.secondary).padding(.horizontal) }
                                posters(g.items, g.section)
                            }
                        }
                    }.padding(.top, 6)
                }.scrollDismissesKeyboard(.immediately)
            }
        } else { ProgressView("Recherche dans tout le catalogue…") }
    }

    private func channelList(_ l: [Item]) -> some View {
        List(l) { i in open(i, .live) { ChannelRow(item: i, favorite: library.isFavorite(i, .live)) }.listRowBackground(Color.bg) }.listStyle(.plain)
    }

    private func posters(_ l: [Item], _ s: Section) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 105), spacing: 12, alignment: .top)], spacing: 14) {
            ForEach(l) { i in open(i, s) { Poster(item: i, favorite: library.isFavorite(i, s)) } }
        }.padding(.horizontal)
    }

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
            channelList(shown)
        } else {
            ScrollView { posters(shown, section) }
        }
    }

    @ViewBuilder private func open<V: View>(_ i: Item, _ section: Section, @ViewBuilder label: () -> V) -> some View {
        Group {
            if section != .live { NavigationLink(value: i, label: label) } else { Button { playing = i } label: { label() } }
        }
        .buttonStyle(.plain)
        .contextMenu {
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
    var body: some View {
        HStack(spacing: 12) {
            Artwork(url: item.image, icon: "tv").frame(width: 60, height: 40)
            Text(item.name).lineLimit(2)
            Spacer()
            if favorite { Image(systemName: "star.fill").foregroundStyle(Color.accentTV) }
        }.contentShape(Rectangle())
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

/// Affiche, année, durée, genre, note, résumé et acteurs.
struct DetailsHeader: View {
    let item: Item, details: Details?
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 14) {
                Color.panel.frame(width: 120, height: 180)
                    .overlay { Artwork(url: item.image, icon: "film", fill: true) }
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 8) {
                    Text(item.name).font(.title3.bold())
                    if let r = details?.rating {
                        Label("\(r) / 10", systemImage: "star.fill").foregroundStyle(Color.accentTV).font(.subheadline.bold())
                    }
                    if let l = details?.line, !l.isEmpty { Text(l).font(.subheadline).foregroundStyle(.secondary) }
                }
            }
            if let s = details?.summary {
                Text(s).lineLimit(expanded ? nil : 5)
                    .onTapGesture { expanded.toggle() }
                    .accessibilityHint(expanded ? "Réduire" : "Afficher tout le résumé")
            } else if details != nil {
                Text("Ton fournisseur ne donne pas de résumé pour ce titre.").foregroundStyle(.secondary)
            } else { ProgressView() }
            if let d = details?.director { credit("Réalisation", d) }
            if let c = details?.cast { credit("Avec", c) }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func credit(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.subheadline).lineLimit(3)
        }
    }
}

struct MovieView: View {
    let movie: Item
    @EnvironmentObject var library: Library
    @State private var details: Details?
    @State private var playing: Item?

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                // Le bouton n'attend pas la fiche : on peut lancer le film tout de suite
                Button { playing = movie } label: { Label("Regarder", systemImage: "play.fill").font(.headline).frame(maxWidth: .infinity, minHeight: 34) }
                    .buttonStyle(.borderedProminent).foregroundStyle(.black)
                DetailsHeader(item: movie, details: details)
            }.padding()
        }
        .background(Color.bg)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { FavoriteButton(item: movie, section: .movies) }
        .task { if details == nil { details = (try? await library.xtream?.movieDetails(movie)) ?? Details() } }
        .fullScreenCover(item: $playing) { PlayerScreen(item: $0) }
    }
}

struct FavoriteButton: View {
    let item: Item, section: Section
    @EnvironmentObject var library: Library
    var body: some View {
        let on = library.isFavorite(item, section)
        Button { library.toggleFavorite(item, section) } label: { Image(systemName: on ? "star.fill" : "star") }
            .accessibilityLabel(on ? "Retirer des favoris" : "Ajouter aux favoris")
    }
}

struct EpisodesView: View {
    let series: Item
    @EnvironmentObject var library: Library
    @State private var seasons: [(season: Int, episodes: [Item])] = []
    @State private var details: Details?
    @State private var state = "Chargement…"
    @State private var playing: Item?

    var body: some View {
        List {
            DetailsHeader(item: series, details: details).listRowBackground(Color.clear).listRowInsets(EdgeInsets(top: 14, leading: 16, bottom: 14, trailing: 16))
            if seasons.isEmpty { Text(state).foregroundStyle(.secondary) }
            ForEach(seasons, id: \.season) { s in
                SwiftUI.Section("Saison \(s.season)") {
                    ForEach(s.episodes) { e in Button { playing = e } label: { ChannelRow(item: e, favorite: false) }.buttonStyle(.plain) }
                }
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { FavoriteButton(item: series, section: .series) }
        .task {
            guard seasons.isEmpty else { return }
            do {
                let r = try await library.xtream?.series(series)
                details = r?.details ?? Details(); seasons = r?.seasons ?? []
                if seasons.isEmpty { state = "Aucun épisode" }
            } catch { details = Details(); state = "Épisodes indisponibles : \(error.localizedDescription)" }
        }
        .fullScreenCover(item: $playing) { PlayerScreen(item: $0) }
    }
}
