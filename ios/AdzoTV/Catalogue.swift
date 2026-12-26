import Foundation

enum Section: String, CaseIterable, Codable, Identifiable {
    case live = "Live", series = "Séries", movies = "Films"
    var id: String { rawValue }
    var icon: String { switch self { case .live: "tv"; case .series: "rectangle.stack"; case .movies: "film" } }
    var universes: [Universe] { self == .live ? Universe.live : Universe.vod }
}

struct Category: Identifiable, Hashable {
    let id: String, name: String
}

/// Une chaîne, un film, une série ou un épisode.
struct Item: Identifiable, Hashable, Codable {
    var id: String            // « live/12 », « series/34 »… ou l'adresse pour une playlist simple
    var name: String
    var image: String?
    var category: String
    /// Adresse du flux (nil pour une série : il faut d'abord choisir l'épisode)
    var url: URL?
    /// Variante HLS du direct, lisible par le lecteur d'Apple (et donc par AirPlay)
    var hls: URL?
    var isLive: Bool
}

struct Account: Equatable {
    let base: String, user: String, pass: String

    /// Déduit le compte d'un lien http://serveur:8080/get.php?username=…&password=…
    init?(playlist: String) {
        guard var c = URLComponents(string: playlist), c.path.hasSuffix("get.php"),
              let u = c.queryItems?.first(where: { $0.name == "username" })?.value,
              let p = c.queryItems?.first(where: { $0.name == "password" })?.value else { return nil }
        c.path = String(c.path.dropLast("/get.php".count)); c.query = nil
        guard let b = c.string else { return nil }
        (base, user, pass) = (b, u, p)
    }

    func api(_ action: String, _ params: [String: String] = [:]) -> URL {
        var c = URLComponents(string: base + "/player_api.php")!
        c.queryItems = [.init(name: "username", value: user), .init(name: "password", value: pass), .init(name: "action", value: action)]
            + params.map { .init(name: $0.key, value: $0.value) }
        // « + » reste tel quel dans URLComponents alors que les serveurs le lisent comme un espace
        c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return c.url!
    }

    func stream(_ kind: String, _ id: String, _ ext: String) -> URL? {
        let safe = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))
        let parts = [user, pass, "\(id).\(ext)"].map { $0.addingPercentEncoding(withAllowedCharacters: safe) ?? $0 }
        return URL(string: "\(base)/\(kind)/\(parts.joined(separator: "/"))")
    }
}

/// Les serveurs renvoient les nombres tantôt en texte, tantôt en nombre, tantôt null.
struct Loose: Decodable {
    let value: String?
    init(from d: Decoder) throws {
        let c = try d.singleValueContainer()
        if let s = try? c.decode(String.self) { value = s.isEmpty ? nil : s }
        else if let i = try? c.decode(Int.self) { value = String(i) }
        else if let x = try? c.decode(Double.self) { value = String(x) }
        else { value = nil }
    }
}

enum Network {
    static let userAgent = "VLC/3.0.20 LibVLC/3.0.20"

    static func data(_ url: URL) async throws -> Data {
        var r = URLRequest(url: url, timeoutInterval: 60)
        r.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        let (d, resp) = try await URLSession.shared.data(for: r)
        if let code = (resp as? HTTPURLResponse)?.statusCode, !(200..<300).contains(code) {
            throw NSError(domain: "ADZO TV", code: code, userInfo: [NSLocalizedDescriptionKey: "Le serveur a répondu : erreur \(code)"])
        }
        return d
    }
}

/// Fiche d'un film ou d'une série. Tout est facultatif : chaque fournisseur remplit ce qu'il veut.
struct Details: Decodable, Equatable {
    var summary: String?, genre: String?, year: String?, duration: String?, rating: String?, cast: String?, director: String?

    enum K: String, CodingKey {
        case plot, description, genre, releasedate, releaseDate, release_date, duration, rating, cast, actors, director
    }
    init() {}
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: K.self)
        func first(_ keys: K...) -> String? {
            for k in keys {
                if let v = (try? c.decode(Loose.self, forKey: k))?.value?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !v.isEmpty, v.lowercased() != "null", v != "N/A" { return v }
            }
            return nil
        }
        summary = first(.plot, .description)
        genre = first(.genre)
        // « 2008-04-30 », « 30/04/2008 »… : on ne garde que l'année
        year = first(.releasedate, .releaseDate, .release_date)?.split { !$0.isNumber }.map(String.init).first { $0.count == 4 }
        // « 02:06:00 » -> « 2 h 06 » ; les autres formes sont laissées telles quelles
        duration = first(.duration).flatMap { t in
            let p = t.split(separator: ":").compactMap { Int($0) }
            guard p.count == 3 else { return t }
            if p[0] == 0 { return p[1] == 0 ? nil : "\(p[1]) min" }
            return "\(p[0]) h " + (p[1] < 10 ? "0" : "") + "\(p[1])"
        }
        rating = first(.rating).flatMap { Double($0.replacingOccurrences(of: ",", with: ".")) }.flatMap { $0 > 0 && $0 <= 10 ? String(format: "%.1f", $0) : nil }
        cast = first(.cast, .actors)
        director = first(.director)
    }

    /// « 2008 · 2 h 06 · Action »
    var line: String { [year, duration, genre].compactMap { $0 }.joined(separator: " · ") }
}

struct Xtream {
    let account: Account

    private struct RawCategory: Decodable { let category_id: Loose?; let category_name: Loose? }
    private struct RawItem: Decodable {
        let stream_id: Loose?, series_id: Loose?, name: Loose?, stream_icon: Loose?, cover: Loose?
        let container_extension: Loose?, category_id: Loose?
    }
    private struct RawEpisode: Decodable {
        struct Info: Decodable { let movie_image: Loose? }
        let id: Loose?, title: Loose?, container_extension: Loose?, season: Loose?, episode_num: Loose?
        let info: Info?
        enum K: String, CodingKey { case id, title, container_extension, season, episode_num, info }
        init(from d: Decoder) throws {
            let c = try d.container(keyedBy: K.self)
            id = try? c.decode(Loose.self, forKey: .id); title = try? c.decode(Loose.self, forKey: .title)
            container_extension = try? c.decode(Loose.self, forKey: .container_extension)
            season = try? c.decode(Loose.self, forKey: .season); episode_num = try? c.decode(Loose.self, forKey: .episode_num)
            info = try? c.decode(Info.self, forKey: .info)   // parfois [] au lieu d'un objet
        }
    }
    /// { "1": [...], "2": [...] } ou parfois un tableau de tableaux
    private struct RawSeries: Decodable {
        let episodes: [RawEpisode], info: Details?
        enum K: CodingKey { case episodes, info }
        init(from d: Decoder) throws {
            let c = try d.container(keyedBy: K.self)
            info = try? c.decode(Details.self, forKey: .info)   // parfois [] au lieu d'un objet
            if let m = try? c.decode([String: [RawEpisode]].self, forKey: .episodes) { episodes = m.values.flatMap { $0 } }
            else if let a = try? c.decode([[RawEpisode]].self, forKey: .episodes) { episodes = a.flatMap { $0 } }
            else { episodes = [] }
        }
    }

    func categories(_ s: Section) async throws -> [Category] {
        let action = [.live: "get_live_categories", .series: "get_series_categories", .movies: "get_vod_categories"][s]!
        return try JSONDecoder().decode([RawCategory].self, from: await Network.data(account.api(action)))
            .compactMap { c in c.category_id?.value.map { Category(id: $0, name: c.category_name?.value ?? "Sans nom") } }
    }

    /// Une catégorie, ou tout le catalogue si `category` est nil.
    func items(_ s: Section, category: String?) async throws -> [Item] {
        let action = [.live: "get_live_streams", .series: "get_series", .movies: "get_vod_streams"][s]!
        let data = try await Network.data(account.api(action, category.map { ["category_id": $0] } ?? [:]))
        let raw = (try? JSONDecoder().decode([RawItem].self, from: data)) ?? []
        return raw.compactMap { r in
            let cat = r.category_id?.value ?? category ?? "", name = r.name?.value ?? "Sans titre"
            switch s {
            case .live:
                guard let id = r.stream_id?.value else { return nil }
                return Item(id: "live/\(id)", name: name, image: r.stream_icon?.value, category: cat,
                            url: account.stream("live", id, "ts"), hls: account.stream("live", id, "m3u8"), isLive: true)
            case .movies:
                guard let id = r.stream_id?.value else { return nil }
                return Item(id: "movie/\(id)", name: name, image: r.stream_icon?.value, category: cat,
                            url: account.stream("movie", id, r.container_extension?.value ?? "mp4"), isLive: false)
            case .series:
                guard let id = r.series_id?.value else { return nil }
                return Item(id: "series/\(id)", name: name, image: r.cover?.value, category: cat, isLive: false)
            }
        }
    }

    private struct RawMovie: Decodable {
        let info: Details?
        enum K: CodingKey { case info }
        init(from d: Decoder) throws { info = try? d.container(keyedBy: K.self).decode(Details.self, forKey: .info) }
    }

    static func decodeMovie(_ data: Data) -> Details { (try? JSONDecoder().decode(RawMovie.self, from: data))?.info ?? Details() }

    func movieDetails(_ movie: Item) async throws -> Details {
        Self.decodeMovie(try await Network.data(account.api("get_vod_info", ["vod_id": String(movie.id.dropFirst("movie/".count))])))
    }

    /// Fiche et épisodes : le serveur donne les deux en une seule fois.
    func series(_ series: Item) async throws -> (details: Details, seasons: [(season: Int, episodes: [Item])]) {
        let id = String(series.id.dropFirst("series/".count))
        let raw = try JSONDecoder().decode(RawSeries.self, from: await Network.data(account.api("get_series_info", ["series_id": id])))
        let num = { (l: Loose?) in Int(l?.value ?? "") ?? 0 }
        let bySeason = Dictionary(grouping: raw.episodes) { num($0.season) }
        let seasons: [(season: Int, episodes: [Item])] = bySeason.keys.sorted().map { s in
            (s, bySeason[s]!.sorted { num($0.episode_num) < num($1.episode_num) }.compactMap { e in
                guard let eid = e.id?.value else { return nil }
                let n = num(e.episode_num)
                return Item(id: "episode/\(eid)", name: "\(n). \(e.title?.value ?? "Épisode \(n)")", image: e.info?.movie_image?.value ?? series.image,
                            category: series.name, url: account.stream("series", eid, e.container_extension?.value ?? "mp4"), isLive: false)
            })
        }
        return (raw.info ?? Details(), seasons)
    }
}

/// Playlist M3U simple (sans compte Xtream) : TV en direct uniquement.
enum M3U {
    private static let attr = try! NSRegularExpression(pattern: #"([\w-]+)="([^"]*)""#)

    static func parse(_ text: String) -> [Item] {
        var out: [Item] = [], name: String?, attrs: [String: String] = [:], seen = Set<String>()
        text.enumerateLines { raw, _ in
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.uppercased().hasPrefix("#EXTINF") {
                attrs = [:]
                for m in attr.matches(in: line, range: NSRange(line.startIndex..., in: line)) {
                    attrs[String(line[Range(m.range(at: 1), in: line)!]).lowercased()] = String(line[Range(m.range(at: 2), in: line)!])
                }
                // Le nom suit la dernière virgule hors guillemets
                var quoted = false, comma: String.Index?
                for i in line.indices { if line[i] == "\"" { quoted.toggle() } else if line[i] == ",", !quoted { comma = i } }
                name = comma.map { line[line.index(after: $0)...].trimmingCharacters(in: .whitespaces) }
            } else if !line.isEmpty, !line.hasPrefix("#") {
                defer { name = nil; attrs = [:] }
                guard !line.contains("/movie/"), !line.contains("/series/"), let url = URL(string: line), seen.insert(line).inserted else { return }
                let isHLS = url.pathExtension.lowercased() == "m3u8"
                out.append(Item(id: line, name: name ?? url.lastPathComponent, image: attrs["tvg-logo"],
                                category: attrs["group-title"].flatMap { $0.isEmpty ? nil : $0 } ?? "Sans catégorie",
                                url: url, hls: isHLS ? url : nil, isLive: true))
            }
        }
        return out
    }
}

/// Tous les titres d'une section, déjà normalisés pour chercher vite.
struct CatalogIndex: Sendable {
    struct Entry: Sendable { let item: Item, name: String, compact: String }
    let entries: [Entry]

    init(_ items: [Item]) {
        var seen = Set<String>()   // un même film peut être rangé dans plusieurs dossiers
        entries = items.compactMap { i in
            guard seen.insert(i.id).inserted else { return nil }
            let n = Universe.normalize(i.name)
            return Entry(item: i, name: n, compact: n.replacingOccurrences(of: " ", with: ""))
        }
    }

    /// Tous les mots, dans n'importe quel ordre, sans tenir compte des accents ; « spiderman » trouve « Spider-Man ».
    /// Les titres qui contiennent l'expression exacte passent devant.
    func find(_ text: String) -> [Item] {
        let q = Universe.normalize(text)
        // Alphabet non latin : la normalisation ne laisse rien
        if q.isEmpty { return entries.filter { $0.item.name.localizedStandardContains(text) }.map(\.item) }
        let words = q.split(separator: " ").map(String.init), compact = words.joined()
        var exact: [Item] = [], others: [Item] = []
        for e in entries {
            if " \(e.name) ".contains(" \(q) ") { exact.append(e.item) }
            else if words.allSatisfy({ e.name.contains($0) }) || (compact.count >= 4 && e.compact.contains(compact)) { others.append(e.item) }
        }
        return exact + others
    }
}

/// Résultats d'une recherche dans une section (`error` si son catalogue n'a pas pu être chargé).
struct SearchGroup: Identifiable {
    let section: Section, items: [Item], error: String?
    var id: String { section.rawValue }
}

/// Données d'une section : catégories, contenu chargé à la demande, titres des sagas.
@MainActor final class Library: ObservableObject {
    @Published var playlist: String { didSet { UserDefaults.standard.set(playlist, forKey: "url"); reset() } }
    @Published private(set) var categories: [Section: [Category]] = [:]
    @Published private(set) var favorites: [Section: [Item]] = [:]
    /// Change à chaque rechargement : les écrans repartent de zéro
    @Published private(set) var generation = 0

    static let all = Category(id: "@all", name: "Toutes les chaînes")
    private var cache: [String: [Item]] = [:]
    private var live: [Item] = []
    private var catalogs: [Section: Task<CatalogIndex, Error>] = [:]

    init() {
        playlist = UserDefaults.standard.string(forKey: "url") ?? ""
        if let d = UserDefaults.standard.data(forKey: "favorites") {
            favorites = (try? JSONDecoder().decode([Section: [Item]].self, from: d)) ?? [:]
        }
    }

    var xtream: Xtream? { Account(playlist: playlist).map(Xtream.init) }

    func reset() { categories = [:]; cache = [:]; live = []; catalogs.values.forEach { $0.cancel() }; catalogs = [:]; generation += 1 }

    func loadCategories(_ s: Section) async throws {
        guard categories[s] == nil else { return }
        let gen = generation
        if let x = xtream {
            async let cats = x.categories(s)
            let channels = s == .live ? try await x.items(.live, category: nil) : []
            let c = try await cats
            guard gen == generation else { return }
            if s == .live { live = channels }
            categories[s] = c
        } else if s == .live, let url = URL(string: playlist) {
            let data = try await Network.data(url)
            let items = await Task.detached { M3U.parse(String(decoding: data, as: UTF8.self)) }.value
            guard gen == generation else { return }
            live = items
            var seen = Set<String>()
            categories[s] = items.compactMap { seen.insert($0.category).inserted ? Category(id: $0.category, name: $0.category) : nil }
        } else { categories[s] = [] }
    }

    /// Univers réellement présents chez le fournisseur
    func universes(_ s: Section) -> [Universe] {
        let cats = categories[s] ?? []
        return s.universes.filter { u in (u.searchesTitles && xtream != nil) || cats.contains { u.matches(category: $0.name) } }
    }

    func folders(_ s: Section, _ u: Universe?) -> [Category] {
        let cats = categories[s] ?? []
        let kept = u.map { u in cats.filter { u.matches(category: $0.name) } } ?? cats
        if s == .live { return kept.isEmpty ? [] : [Self.all] + kept }
        if let u, u.searchesTitles { return [Category(id: "@saga", name: "Tout \(u.name)")] + kept }
        return kept
    }

    /// Le catalogue entier d'une section, téléchargé une seule fois même si l'on continue à taper.
    private func catalog(_ s: Section) async throws -> CatalogIndex {
        if s == .live { try await loadCategories(.live) }
        let task: Task<CatalogIndex, Error>
        if let t = catalogs[s] { task = t } else {
            let x = xtream, channels = live
            task = Task.detached {
                if s == .live { return CatalogIndex(channels) }
                let all = try await x?.items(s, category: nil) ?? []
                if all.isEmpty {
                    throw NSError(domain: "ADZO TV", code: 0, userInfo: [NSLocalizedDescriptionKey: "Ton fournisseur n'a pas envoyé son catalogue complet."])
                }
                return CatalogIndex(all)
            }
            catalogs[s] = task
        }
        let gen = generation
        do { return try await task.value } catch {
            if gen == generation { catalogs[s] = nil }   // on pourra réessayer
            throw error
        }
    }

    /// Cherche partout, quel que soit le dossier affiché. Films et séries sont cherchés ensemble, la section ouverte en premier.
    func search(_ text: String, from s: Section) async -> [SearchGroup] {
        let sections: [Section] = s == .live ? [.live] : s == .movies ? [.movies, .series] : [.series, .movies]
        var groups: [SearchGroup] = []
        for s in sections {
            do {
                let index = try await catalog(s)
                if Task.isCancelled { return [] }
                groups.append(SearchGroup(section: s, items: await Task.detached { index.find(text) }.value, error: nil))
            } catch { groups.append(SearchGroup(section: s, items: [], error: error.localizedDescription)) }
        }
        return groups
    }

    func items(_ s: Section, _ folder: Category, _ u: Universe?) async throws -> [Item] {
        if s == .live {
            if folder == Self.all {
                guard u != nil else { return live }
                let ids = Set(folders(s, u).map(\.id)); return live.filter { ids.contains($0.category) }
            }
            return live.filter { $0.category == folder.id }
        }
        guard let x = xtream else { return [] }
        let gen = generation, saga = folder.id == "@saga"
        let key = "\(s.rawValue)/\(saga ? "@" + (u?.name ?? "") : folder.id)"
        if let c = cache[key] { return c }
        if saga {
            // Un seul passage sur tout le catalogue remplit toutes les sagas d'un coup
            let index = try await catalog(s)
            let found = await Task.detached { () -> [String: [Item]] in
                let sagas = Universe.vod.filter(\.searchesTitles)
                var r: [String: [Item]] = [:]
                for e in index.entries { for g in sagas where g.matches(title: e.name) { r[g.name, default: []].append(e.item) } }
                return r
            }.value
            guard gen == generation else { return [] }
            for g in Universe.vod where g.searchesTitles { cache["\(s.rawValue)/@\(g.name)"] = found[g.name] ?? [] }
            return cache[key] ?? []
        }
        let r = try await x.items(s, category: folder.id)
        if gen == generation { cache[key] = r }
        return r
    }

    func isFavorite(_ i: Item, _ s: Section) -> Bool { favorites[s]?.contains { $0.id == i.id } ?? false }
    func toggleFavorite(_ i: Item, _ s: Section) {
        var l = favorites[s] ?? []
        if let n = l.firstIndex(where: { $0.id == i.id }) { l.remove(at: n) } else { l.append(i) }
        favorites[s] = l
        UserDefaults.standard.set(try? JSONEncoder().encode(favorites), forKey: "favorites")
    }
}
