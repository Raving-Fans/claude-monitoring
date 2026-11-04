import Foundation

struct Config: Codable {
    var hotkey: String = "ctrl+alt+space"
    var notify: Bool = true
    var notifySound: Bool = false
    var showBackground: Bool = true     // Routinen und Cron-Laeufe als eigene Gruppe zeigen (grosses Deck)
    var theme: String = "auto"          // auto, light, dark
    var width: Int = 600                // grosses Deck
    var mini: Bool = true               // dauerhaftes Mini-Widget oben rechts
    var miniWidth: Int = 280
    var miniAnchor: [Double]? = nil     // unten rechts in Bildschirmkoordinaten, gespeichert nach dem Verschieben
    var miniCollapsed: Bool = false
    var menuBarIcon: Bool = false
    var unreadMaxDays: Int = 7          // ungelesene Chats der Claude-App bis zu so viele Tage alt zeigen
    var promo: Bool = true              // Hinweis-Kachel von Raving Fans (nur oeffentliche Version, siehe CMPromo)
    var promoNextAt: Double? = nil
    var promoShownAt: Double? = nil

    init() {}

    /// Fehlende Felder bekommen ihren Standardwert, damit alte config.json-Dateien weiter gehen.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        hotkey = try c.decodeIfPresent(String.self, forKey: .hotkey) ?? hotkey
        notify = try c.decodeIfPresent(Bool.self, forKey: .notify) ?? notify
        notifySound = try c.decodeIfPresent(Bool.self, forKey: .notifySound) ?? notifySound
        showBackground = try c.decodeIfPresent(Bool.self, forKey: .showBackground) ?? showBackground
        theme = try c.decodeIfPresent(String.self, forKey: .theme) ?? theme
        width = try c.decodeIfPresent(Int.self, forKey: .width) ?? width
        mini = try c.decodeIfPresent(Bool.self, forKey: .mini) ?? mini
        miniWidth = try c.decodeIfPresent(Int.self, forKey: .miniWidth) ?? miniWidth
        miniAnchor = try c.decodeIfPresent([Double].self, forKey: .miniAnchor)
        miniCollapsed = try c.decodeIfPresent(Bool.self, forKey: .miniCollapsed) ?? miniCollapsed
        menuBarIcon = try c.decodeIfPresent(Bool.self, forKey: .menuBarIcon) ?? menuBarIcon
        unreadMaxDays = try c.decodeIfPresent(Int.self, forKey: .unreadMaxDays) ?? unreadMaxDays
        promo = try c.decodeIfPresent(Bool.self, forKey: .promo) ?? promo
        promoNextAt = try c.decodeIfPresent(Double.self, forKey: .promoNextAt)
        promoShownAt = try c.decodeIfPresent(Double.self, forKey: .promoShownAt)
    }

    static func load(from url: URL) -> Config {
        guard let data = try? Data(contentsOf: url) else {
            let c = Config()
            c.save(to: url)
            return c
        }
        return (try? JSONDecoder().decode(Config.self, from: data)) ?? Config()
    }

    func save(to url: URL) {
        if let d = try? JSONEncoder.pretty.encode(self) { try? d.write(to: url, options: .atomic) }
    }
}

extension JSONEncoder {
    static var pretty: JSONEncoder { let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]; return e }
}
