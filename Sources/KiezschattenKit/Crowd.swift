import Foundation

/// Eine „Ist es hier schattig?“-Antwort, nur lokal gespeichert.
public struct CrowdReport: Sendable, Codable, Hashable, Identifiable {
    public var id: UUID
    public var coordinate: Coordinate
    public var date: Date
    public var shady: Bool

    public init(id: UUID = UUID(), coordinate: Coordinate, date: Date, shady: Bool) {
        self.id = id; self.coordinate = coordinate; self.date = date; self.shady = shady
    }
}

/// Korrigiert den Modell-Schatten der nächstgelegenen Kante mit Crowd-Antworten
/// zur ähnlichen Tageszeit (± 60 Minuten).
public enum CrowdCorrection {
    public static let timeWindowMinutes = 60.0
    public static let maxDistance = 20.0
    public static let maxAgeDays = 365.0
    /// Gewicht einer Antwort; n Antworten: 1 − 0,2ⁿ.
    public static let keepModelPerReport = 0.2

    static func minuteOfDay(_ d: Date, _ tz: TimeZone) -> Double {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        let c = cal.dateComponents([.hour, .minute], from: d)
        return Double((c.hour ?? 0) * 60 + (c.minute ?? 0))
    }

    /// Befund 11: Sonnenstand statt Uhrzeit vergleichen (Jahreszeit, Zeitumstellung).
    /// Ähnlich = Azimut ± 20°, Höhe ± 10°, beide Male Sonne über dem Horizont.
    public static func isSimilarSun(_ a: Date, _ b: Date, at c: Coordinate) -> Bool {
        let sa = SunPosition.at(a, lat: c.lat, lon: c.lon), sb = SunPosition.at(b, lat: c.lat, lon: c.lon)
        guard sa.isUp, sb.isUp else { return false }
        let dAz = abs((sa.azimuth - sb.azimuth + 540).truncatingRemainder(dividingBy: 360) - 180)
        return dAz <= 20 && abs(sa.elevation - sb.elevation) <= 10
    }

    public static func isSimilarTime(_ a: Date, _ b: Date, timeZone: TimeZone) -> Bool {
        let d = abs(minuteOfDay(a, timeZone) - minuteOfDay(b, timeZone))
        return min(d, 1440 - d) <= timeWindowMinutes
    }

    /// Gibt die Zahl der korrigierten Kanten zurück.
    @discardableResult
    public static func apply(_ reports: [CrowdReport], to shade: inout [Double], graph: SidewalkGraph,
                             projection: LocalProjection, at date: Date, timeZone: TimeZone, sunIsUp: Bool) -> Int {
        guard sunIsUp, !reports.isEmpty else { return 0 }
        var byEdge: [Int: [Bool]] = [:]
        for r in reports {
            guard abs(date.timeIntervalSince(r.date)) <= maxAgeDays * 86400 else { continue }
            guard isSimilarSun(r.date, date, at: r.coordinate) else { continue }
            let p = projection.project(r.coordinate)
            guard let e = graph.nearestEdge(to: p, maxDistance: maxDistance) else { continue }
            byEdge[e, default: []].append(r.shady)
        }
        for (e, answers) in byEdge {
            let obs = Double(answers.filter { $0 }.count) / Double(answers.count)
            // Befund 11d: ein Tipp gilt für ca. 50 m; bei längeren Kanten anteilig
            let reach = min(1, 50 / max(1, graph.edges[e].length))
            let w = (1 - pow(keepModelPerReport, Double(answers.count))) * reach
            shade[e] = (1 - w) * shade[e] + w * obs
        }
        return byEdge.count
    }
}

/// Speichert Crowd-Antworten als JSON-Datei im Programmordner des Geräts.
public actor CrowdStore {
    private let url: URL
    private var cache: [CrowdReport]?

    public init(directory: URL? = nil) {
        let dir = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        url = dir.appendingPathComponent("crowd-tipps.json")
    }

    public func all() -> [CrowdReport] {
        if let cache { return cache }
        let list = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode([CrowdReport].self, from: $0) } ?? []
        // Befund 27: Tipps älter als ein Jahr verwerfen
        let fresh = list.filter { Date().timeIntervalSince($0.date) <= CrowdCorrection.maxAgeDays * 86400 }
        cache = fresh
        return fresh
    }

    public func add(_ r: CrowdReport) throws {
        var list = all()
        list.append(r)
        cache = list
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        #if os(iOS)
        try JSONEncoder().encode(list).write(to: url, options: [.atomic, .completeFileProtection])
        #else
        try JSONEncoder().encode(list).write(to: url, options: .atomic)
        #endif
    }

    public func removeAll() throws {
        cache = []
        try? FileManager.default.removeItem(at: url)
    }
}
