import Foundation

struct Destination: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    /// `user@host`, or empty for a local folder.
    var host: String
    var startPath: String

    init(name: String, host: String = "", startPath: String = "/") {
        self.name = name
        self.host = host
        self.startPath = startPath
    }

    var startComponents: [String] { startPath.split(separator: "/").map(String.init) }

    private enum CodingKeys: String, CodingKey { case id, name, host, startPath, target }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        if let h = try c.decodeIfPresent(String.self, forKey: .host) {
            host = h
            startPath = try c.decodeIfPresent(String.self, forKey: .startPath) ?? "/"
        } else {
            // Old single "target" field.
            let t = (try c.decodeIfPresent(String.self, forKey: .target) ?? "").trimmingCharacters(in: .whitespaces)
            if let colon = t.firstIndex(of: ":"), !t[..<colon].contains("/") {
                host = String(t[..<colon])
                let p = String(t[t.index(after: colon)...])
                startPath = p.hasPrefix("/") ? p : "/"
            } else if t.hasPrefix("/") {
                host = ""
                startPath = t
            } else {
                host = t
                startPath = "/"
            }
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(host, forKey: .host)
        try c.encode(startPath, forKey: .startPath)
    }
}

final class Prefs: ObservableObject {
    static let shared = Prefs()
    private let d = UserDefaults.standard

    @Published var destinations: [Destination] {
        didSet { d.set(try? JSONEncoder().encode(destinations), forKey: "destinations") }
    }
    @Published var deleteByDefault: Bool {
        didSet { d.set(deleteByDefault, forKey: "deleteByDefault") }
    }
    @Published var permanentDelete: Bool {
        didSet { d.set(permanentDelete, forKey: "permanentDelete") }
    }
    @Published var extraArgs: String {
        didSet { d.set(extraArgs, forKey: "extraArgs") }
    }
    /// Open the popup at the last used folder instead of the start folder.
    @Published var openAtLastFolder: Bool {
        didSet { d.set(openAtLastFolder, forKey: "openAtLastFolder") }
    }
    @Published var checkForUpdates: Bool {
        didSet { d.set(checkForUpdates, forKey: "checkForUpdates") }
    }
    @Published var shortcut: Shortcut? {
        didSet { d.set(shortcut.flatMap { try? JSONEncoder().encode($0) } ?? Data(), forKey: "shortcut") }
    }

    var lastDestination: UUID? {
        get { d.string(forKey: "lastDestination").flatMap(UUID.init) }
        set { d.set(newValue?.uuidString, forKey: "lastDestination") }
    }

    func lastPath(for dest: Destination) -> [String]? {
        d.dictionary(forKey: "lastPaths2")?[dest.id.uuidString] as? [String]
    }
    func initialPath(for dest: Destination) -> [String] {
        (openAtLastFolder ? lastPath(for: dest) : nil) ?? dest.startComponents
    }

    func setLastPath(_ path: [String], for dest: Destination) {
        var all = d.dictionary(forKey: "lastPaths2") ?? [:]
        all[dest.id.uuidString] = path
        d.set(all, forKey: "lastPaths2")
    }

    var extraArgsList: [String] {
        extraArgs.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    private init() {
        Self.migrateFromNASDrop(d)
        if let data = d.data(forKey: "destinations"),
           let list = try? JSONDecoder().decode([Destination].self, from: data) {
            destinations = list
        } else {
            destinations = []
        }
        deleteByDefault = d.bool(forKey: "deleteByDefault")
        permanentDelete = d.bool(forKey: "permanentDelete")
        extraArgs = d.string(forKey: "extraArgs") ?? "--exclude=.DS_Store"
        openAtLastFolder = d.object(forKey: "openAtLastFolder") as? Bool ?? true
        checkForUpdates = d.object(forKey: "checkForUpdates") as? Bool ?? true
        if let data = d.data(forKey: "shortcut") {
            shortcut = data.isEmpty ? nil : try? JSONDecoder().decode(Shortcut.self, from: data)
        } else {
            shortcut = .defaultSend
        }
    }

    /// One-time import of settings from NASDrop, the old name.
    private static func migrateFromNASDrop(_ d: UserDefaults) {
        guard !d.bool(forKey: "migratedFromNASDrop") else { return }
        d.set(true, forKey: "migratedFromNASDrop")
        guard d.object(forKey: "destinations") == nil,
              let old = UserDefaults(suiteName: "com.tmate.nasdrop") else { return }
        for key in ["destinations", "deleteByDefault", "permanentDelete", "extraArgs", "lastDestination", "lastPaths2"] {
            if let v = old.object(forKey: key) { d.set(v, forKey: key) }
        }
        // Old shortcut: a JSON string, or false if removed.
        switch old.object(forKey: "KeyboardShortcuts_sendSelection") {
        case let json as String:
            if let obj = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Int],
               let code = obj["carbonKeyCode"], let mods = obj["carbonModifiers"],
               let data = try? JSONEncoder().encode(Shortcut(keyCode: UInt32(code), modifiers: UInt32(mods))) {
                d.set(data, forKey: "shortcut")
            }
        case let enabled as Bool where !enabled:
            d.set(Data(), forKey: "shortcut")
        default:
            break
        }
    }
}
