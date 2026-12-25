import Foundation

/// Un « univers » = un bouton de la rangée du haut (Netflix, Marvel, Sport…). Mêmes règles que Universe.kt (Android).
/// Pour les sagas, `titles` cherche aussi titre par titre dans tout le catalogue.
struct Universe: Identifiable, Hashable {
    let name: String
    private let categoryRegex: NSRegularExpression
    private let titleRegex: NSRegularExpression?
    var id: String { name }
    var searchesTitles: Bool { titleRegex != nil }

    init(_ name: String, _ categories: String, _ titles: String? = nil) {
        self.name = name
        categoryRegex = try! NSRegularExpression(pattern: "\\b(?:\(categories))\\b")
        titleRegex = titles.map { try! NSRegularExpression(pattern: "\\b(?:\($0))\\b") }
    }

    func matches(category: String) -> Bool { Self.found(categoryRegex, Self.normalize(category)) }
    /// `normalized` : titre déjà passé par `normalize`
    func matches(title normalized: String) -> Bool { titleRegex.map { Self.found($0, normalized) } ?? false }

    private static func found(_ r: NSRegularExpression, _ s: String) -> Bool {
        r.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
    }

    /// MAJUSCULES, sans accents ni ponctuation
    static func normalize(_ s: String) -> String {
        var out = "", space = false
        for u in s.decomposedStringWithCompatibilityMapping.uppercased().unicodeScalars {
            if u.properties.generalCategory == .nonspacingMark { continue }
            if ("A"..."Z").contains(u) || ("0"..."9").contains(u) {
                if space && !out.isEmpty { out += " " }
                space = false
                out.unicodeScalars.append(u)
            } else { space = true }
        }
        return out
    }

    static let vod: [Universe] = [
        Universe("Nouveautés", #"NOUVEAUX?|NOUVEAUTES?|NOUVELLES?|RECENTS?|RECEMMENT|DERNIERS?|NEW|LATEST"#),
        Universe("Netflix", #"NETFLIX|NFLX"#),
        Universe("Disney+", #"DISNEY|DISNEYPLUS|PIXAR"#),
        Universe("Marvel", #"MARVEL|MCU|AVENGERS"#, #"MARVEL|MARVELS|AVENGERS|IRON ?MAN|SPIDER ?MAN|CAPTAIN AMERICA|THOR|BLACK PANTHER|BLACK WIDOW|(?:DOCTOR|DR) STRANGE|GARDIENS DE LA GALAXIE|GUARDIANS OF THE GALAXY|ANT ?MAN|X MEN|WOLVERINE|DEADPOOL|VENOM|MORBIUS|ETERNALS|LES ETERNELS|SHANG CHI|(?:SHE )?HULK(?! HOGAN)|FANTASTIC (?:FOUR|4)|(?:4|QUATRE) FANTASTIQUES|LOKI|WANDAVISION|HAWKEYE|MOON KNIGHT|DAREDEVIL|PUNISHER|JESSICA JONES|LUKE CAGE|IRON FIST|AGENTS (?:OF|DU) (?:THE )?S ?H ?I ?E ?L ?D|THUNDERBOLTS"#),
        Universe("DC", #"DC|DC COMICS"#, #"BATMAN|SUPERMAN|WONDER WOMAN|AQUAMAN|JUSTICE LEAGUE|SUICIDE SQUAD|SHAZAM|JOKER|BLACK ADAM|THE FLASH|PEACEMAKER|GOTHAM|SUPERGIRL|HARLEY QUINN|THE DARK KNIGHT|MAN OF STEEL|SMALLVILLE"#),
        Universe("Star Wars", #"STAR WARS"#, #"STAR WARS|MANDALORIAN|ANDOR|AHSOKA|BOBA FETT|OBI WAN(?: KENOBI)?|SKYWALKER"#),
        Universe("Harry Potter", #"HARRY POTTER"#, #"HARRY POTTER|ANIMAUX FANTASTIQUES|FANTASTIC BEASTS"#),
        Universe("Prime Video", #"PRIME|AMAZON"#),
        Universe("Apple TV+", #"APPLE"#),
        Universe("HBO Max", #"HBO|MAX|HBOMAX"#),
        Universe("Paramount+", #"PARAMOUNT"#),
        Universe("Canal+", #"CANAL|CANALPLUS|OCS"#),
        Universe("Animés", #"(?<!DESSIN )(?<!DESSINS )ANIMES?|MANGAS?|CRUNCHYROLL|ADN"#),
        Universe("Enfants", #"ENFANTS?|KIDS?|JEUNESSE|ANIMATIONS?|DESSINS? ANIMES?|FAMILLE|FAMILIAL"#),
        Universe("Documentaires", #"DOCS?|DOCU|DOCUMENTAIRES?|DOCUMENTARY|DOCUMENTARIES"#),
    ]

    static let live: [Universe] = [
        Universe("France", #"FR|FRANCE|FRENCH|FRANCAIS|FRANCAISES?|TNT"#),
        Universe("Sport", #"SPORTS?|FOOT|FOOTBALL|BEIN|LIGUE|EUROSPORT|DAZN|UFC|NBA|TENNIS|RUGBY"#),
        Universe("Canal+", #"CANAL|CANALPLUS"#),
        Universe("Cinéma", #"CINEMAS?|CINE|MOVIES?|FILMS?|OCS"#),
        Universe("Infos", #"INFOS?|NEWS|ACTUALITES?"#),
        Universe("Enfants", #"ENFANTS?|KIDS?|JEUNESSE|DISNEY|DESSINS? ANIMES?"#),
        Universe("Documentaires", #"DOCS?|DOCU|DOCUMENTAIRES?|DOCUMENTARY|DECOUVERTE"#),
        Universe("Musique", #"MUSIQUES?|MUSIC|RADIOS?"#),
    ]
}
