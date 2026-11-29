import Foundation

// MARK: FR8-S – „Nur sichere Querungen“
//
// Befund: Die App kannte keine Ampeln, Zebrastreifen und
// kein crossing=no, erfand an großen Straßen ohne Gehweg-Angabe Gehwege auf beiden Seiten und ließ an
// jedem OSM-Knoten queren (z. B. De-Gasperi-Bogen, 34 m neben der Ampel). Gezeichnete Querungswege
// kosteten 0 m, freie Querungen pauschal 25 m – bei großem α billig, daher Zickzack-Routen.
//
// Regeln (nur bei `CrossingRules.safe`, Standard):
// 1. Große Straße (`SafeCrossing.isMajor`): ohne Gehweg-Angabe an trunk/motorway keine Gehwege, an
//    Einbahn-Hälften nur die äußere (rechte) Seite, sonst geschätzte Gehwege, aber Queren nur an
//    Ampel, Zebrastreifen/markiertem Überweg oder höhenfrei (Brücke/Tunnel: keine gemeinsamen Knoten).
// 2. Querungs-Art aus Knoten- und Weg-Tags (`CrossingClass`), Ampel/Zebra auch bis 15 m entfernt.
//    crossing=no und Querungen über Leitplanken/Betonwände gibt es nicht. Unsichere Querungen über große
//    Straßen bleiben nur als Notlösung mit 1000 m Strafe (findet sonst gar keinen Weg, z. B. Insel).
// 3. Jeder Seitenwechsel kostet zusätzlich 20 m × (1 + α): bei α = 6 lohnt sich ein Wechsel erst, wenn er
//    mehr als ca. 23 m Sonne spart (bisher 25 m fest, bei α = 6 schon ab ca. 4 m).
// 4. `SideChangeAnalysis` sagt, warum gewechselt wird (Schatten/Sonne, Gehweg endet, Abbiegen).
//
// `CrossingRules.legacy` baut den Graphen exakt wie bis FR7 (Gegenprobe Hamburg / Python-Prototyp).

/// Regelwerk für Gehweg-Seiten und Querungen beim Graph-Aufbau.
public enum CrossingRules: String, Sendable, CaseIterable {
    /// Verhalten bis Fix-Runde 7 (Python-Prototyp): Gehwege ohne Tag beidseits, Querung an jedem Knoten, 25 m.
    case legacy
    /// FR8-S: nur sichere Querungen über große Straßen, Strafe je Querungs-Art, wächst mit α.
    case safe
}

extension SidewalkGraph {
    /// Regelwerk für `build`, wenn keines übergeben wird. Für Tests/Gegenproben umschaltbar:
    /// `SidewalkGraph.$rulesOverride.withValue(.legacy) { … }` (gilt nicht in `Task.detached`).
    @TaskLocal public static var rulesOverride: CrossingRules? = nil
    public static var currentRules: CrossingRules { rulesOverride ?? .safe }
}

/// Art einer Querung (nach Sicherheit sortiert: kleiner = sicherer).
public enum CrossingClass: UInt8, Sendable, Codable, Comparable {
    case none = 0
    /// Ampel (highway=traffic_signals, crossing=traffic_signals, crossing:signals=yes).
    case signals
    /// Zebrastreifen (crossing=zebra, crossing_ref=zebra, crossing:markings=zebra).
    case zebra
    /// Markierter Überweg ohne Ampel (crossing=marked/uncontrolled). In Deutschland ist das ein
    /// Fußgängerüberweg (StVO § 26), darum an großen Straßen erlaubt.
    case marked
    /// Ohne Markierung (crossing=unmarked/informal, Querung ohne Angabe, freies Queren am Knoten).
    case plain
    /// Große Straße ohne sichere Stelle: nur Notlösung.
    case unsafe

    public static func < (a: CrossingClass, b: CrossingClass) -> Bool { a.rawValue < b.rawValue }

    /// Darf eine große Straße hier gequert werden?
    public var isSafeForMajorRoad: Bool { self == .signals || self == .zebra || self == .marked }

    /// Meter-Äquivalent einer vollen Querung bei α = 0.
    public var penalty: Double {
        switch self {
        case .none: return 0
        case .signals: return 20   // Wartezeit
        case .zebra: return 10
        case .marked: return 15
        case .plain: return 25     // wie bisher pauschal
        case .unsafe: return SafeCrossing.unsafePenalty
        }
    }

    /// Wort für Hinweise/Ansagen (die Oberfläche liegt in der App).
    public var label: String {
        switch self {
        case .none: return ""
        case .signals: return String(localized: "an der Ampel") // MARK: FR8-LOC
        case .zebra: return String(localized: "am Zebrastreifen")
        case .marked: return String(localized: "am Überweg")
        case .plain: return String(localized: "wo es sicher ist")
        case .unsafe: return String(localized: "keine sichere Querung bekannt")
        }
    }
}

public enum SafeCrossing {
    /// Zusätzliche Strafe (m) je Seitenwechsel, wächst mit α (× (1 + α)): Bei α = 6 lohnt sich ein Wechsel erst,
    /// wenn er mehr als ca. 23 m Sonne (bzw. Schatten) spart, zusätzlich zur Querungs-Strafe (bisher: ab ca. 4 m).
    /// Abgewogen an R1–R8 (Bericht fr8_S): 0 m → 81 Wechsel / 57,6 % Schatten, 15 m → 63 / 55,3 %,
    /// 30 m → 50 / 53,5 % (vorher 84 / 57,8 %).
    public static let sideChangeCost = 20.0
    /// Fußweg-Querungen auch kleiner Straßen zählen als Seitenwechsel (sonst nur ab tertiary). Die App-Hinweise
    /// zählen Querungen von Straßen, an denen man entlanggeht, ebenfalls als Wechsel – darum alle.
    public static let allPathCrossingsAreChanges = true
    /// Strafe (m) für das Queren einer großen Straße ohne Ampel/Zebra – nur Notlösung.
    public static let unsafePenalty = 1000.0
    /// Ampel/Zebra in dieser Entfernung (m) zählt für einen Knoten ohne eigene Angabe.
    public static let nearbyRadius = 15.0

    /// Straßenarten, die im sicheren Modus gar nicht in den Graphen kommen (Konzept D2).
    static let excludedSafe: Set<String> = ["bus_stop", "rest_area", "services", "platform;bus_stop", "virtual_rail",
                                            "emergency_bay", "busway"]
    static let trunkLike: Set<String> = ["motorway", "motorway_link", "trunk", "trunk_link"]
    static let majorClasses: Set<String> = ["motorway", "motorway_link", "trunk", "trunk_link", "primary", "primary_link"]
    static let bridgeMajor: Set<String> = ["secondary", "secondary_link", "tertiary"]
    static let mainClasses: Set<String> = ["motorway", "motorway_link", "trunk", "trunk_link", "primary", "primary_link",
                                           "secondary", "secondary_link", "tertiary", "tertiary_link"]

    /// Leitplanken/Betonwände, die eine Querung sperren.
    public static func isBarrier(_ tags: [String: String]) -> Bool {
        ["guard_rail", "jersey_barrier"].contains(tags["barrier"] ?? "")
    }

    /// Große Straße (Konzept C): primary/trunk/motorway(_link), ≥ 4 Spuren, Einbahn mit ≥ 3 Spuren,
    /// dual_carriageway, > 50 km/h oder Brücke ab secondary.
    public static func isMajor(_ tags: [String: String]) -> Bool {
        let hw = tags["highway"] ?? ""
        if majorClasses.contains(hw) { return true }
        let lanes = OsmData.number(tags["lanes"]) ?? 0
        let oneway = ["yes", "1", "-1"].contains(tags["oneway"] ?? "")
        if lanes >= 4 || (oneway && lanes >= 3) { return true }
        if tags["dual_carriageway"] == "yes" { return true }
        if let s = OsmData.number(tags["maxspeed"]), s > 50 { return true }
        if let b = tags["bridge"], b != "no", bridgeMajor.contains(hw) { return true }
        return false
    }

    /// Gibt es eine Gehweg-Angabe am Weg?
    static func hasSidewalkTag(_ tags: [String: String]) -> Bool {
        tags["sidewalk"] != nil || tags["sidewalk:both"] != nil || tags["sidewalk:left"] != nil || tags["sidewalk:right"] != nil
    }

    /// Gehweg-Seiten im sicheren Modus: wie bisher, aber an großen Straßen ohne Angabe nicht erfunden.
    public static func sides(_ tags: [String: String], major: Bool) -> [(SidewalkSide, Double)] {
        guard major, !hasSidewalkTag(tags) else { return SidewalkGraph.sides(tags) }
        let hw = tags["highway"] ?? ""
        if trunkLike.contains(hw) { return [] }
        if tags["oneway"] == "yes" || tags["oneway"] == "1" || tags["dual_carriageway"] == "yes" { return [(.right, -1)] }
        if tags["oneway"] == "-1" { return [(.left, 1)] }
        return SidewalkGraph.sides(tags)
    }

    /// Querungs-Art aus Tags eines Knotens oder Querungswegs; nil = keine Angabe.
    /// `.unsafe` wird hier nie geliefert; `forbidden` = crossing=no.
    public static func classify(_ tags: [String: String]) -> (cls: CrossingClass, forbidden: Bool)? {
        let crossing = tags["crossing"]
        if crossing == "no" { return (.plain, true) }
        if tags["highway"] == "traffic_signals" || ["traffic_signals", "pelican", "toucan", "puffin", "pegasus"].contains(crossing ?? "")
            || tags["crossing:signals"] == "yes" || tags["crossing_ref"].map({ ["pelican", "toucan", "puffin"].contains($0) }) == true {
            return (.signals, false)
        }
        if crossing == "zebra" || tags["crossing_ref"] == "zebra" || tags["crossing:markings"] == "zebra" {
            return (.zebra, false)
        }
        if crossing == "marked" || crossing == "uncontrolled"
            || (tags["crossing:markings"].map { !["no", "unmarked"].contains($0) } ?? false) {
            return (.marked, false)
        }
        if crossing != nil || tags["highway"] == "crossing" || tags["footway"] == "crossing" {
            return (.plain, false)
        }
        return nil
    }

    /// Knoten-Tags, die für Querungen zählen (Packer, Overpass): Ampel, Querung, Bordstein.
    public static func isCrossingNode(_ tags: [String: String]) -> Bool {
        ["traffic_signals", "crossing"].contains(tags["highway"] ?? "") || tags["crossing"] != nil
            || tags["crossing:signals"] != nil || tags["crossing:markings"] != nil
    }

    /// Tags, die der Packer an Knoten zusätzlich behält.
    public static let packNodeTags: Set<String> = ["highway", "crossing", "crossing:signals", "crossing:markings",
                                                   "crossing_ref", "traffic_signals", "kerb", "button_operated"]
    /// Tags, die der Packer an Wegen zusätzlich behält.
    public static let packWayTags: Set<String> = ["footway", "crossing", "crossing:signals", "crossing:markings",
                                                  "crossing_ref", "bridge", "layer", "oneway", "dual_carriageway",
                                                  "maxspeed", "informal", "barrier"]
}

// MARK: Grund und Art eines Seitenwechsels (nur Daten; die Oberfläche liegt in der App)

public enum SideChangeReason: String, Sendable, Codable {
    /// Wechsel nur wegen Schatten bzw. Sonne – die bisherige Seite ginge weiter.
    case preference
    /// Der Gehweg auf dieser Seite endet (oder fehlt in den Daten) – der Wechsel ist nötig.
    case sidewalkEnds
    /// Die Route biegt ab bzw. das Ziel liegt drüben.
    case turn
}

/// Ein Seitenwechsel auf einer Route.
public struct SideChangeNote: Sendable, Hashable {
    /// Index der ersten Querungs-Kante in `GraphRoute.edges`.
    public var edgeIndex: Int
    /// Meter ab Start bis zur Querung.
    public var distanceAlong: Double
    public var reason: SideChangeReason
    public var crossingClass: CrossingClass
    /// Querung einer großen Straße ohne Ampel/Zebra (Notlösung): Hinweis „Hier kenne ich keine sichere Querung“.
    public var isUnsafe: Bool { crossingClass == .unsafe }
}

public enum SideChangeAnalysis {
    /// Alle Seitenwechsel einer Route mit Grund und Querungs-Art.
    public static func notes(_ g: SidewalkGraph, route r: GraphRoute) -> [SideChangeNote] {
        var out: [SideChangeNote] = []
        var along = 0.0
        var i = 0
        let n = r.edges.count
        var acc: [Double] = [0]
        for e in r.edges { acc.append(acc.last! + g.edges[Int(e)].length) }
        while i < n {
            let e = g.edges[Int(r.edges[i])]
            var end = -1
            if e.kind == .link, e.crossing >= 1, !e.mouth {
                end = i
            } else if e.kind == .link, e.crossing == 0.5, i + 1 < n,
                      g.edges[Int(r.edges[i + 1])].kind == .link, g.edges[Int(r.edges[i + 1])].crossing == 0.5 {
                end = i + 1
            } else if e.sideChange {
                var k = i
                while k + 1 < n, g.edges[Int(r.edges[k + 1])].sideChange, g.edges[Int(r.edges[k + 1])].kind == e.kind { k += 1 }
                end = k
            }
            if end >= 0, e.kind == .path, !walksAlong(g, route: r, span: i...end) {
                i = end + 1   // Fußweg quert eine Straße, an der man nicht entlanggeht (wie Einmündung)
                continue
            }
            if end >= 0 {
                var cls = CrossingClass.none
                for k in i...end { cls = max(cls, g.edges[Int(r.edges[k])].crossClass) }
                if cls == .none { cls = .plain }
                along = acc[i]
                out.append(SideChangeNote(edgeIndex: i, distanceAlong: along,
                                          reason: reason(g, route: r, span: i...end), crossingClass: cls))
                i = end + 1
            } else {
                i += 1
            }
        }
        return out
    }

    /// Geht man vor oder nach der Querung an der gequerten Straße entlang (Querung quer zur Gehrichtung)?
    static func walksAlong(_ g: SidewalkGraph, route r: GraphRoute, span: ClosedRange<Int>) -> Bool {
        let a = g.nodes[Int(r.nodes[span.lowerBound])], b = g.nodes[Int(r.nodes[span.upperBound + 1])]
        let d = b - a
        let l = d.length
        guard l > 1e-9 else { return false }
        let cross = d * (1 / l)
        var j = span.lowerBound - 1
        while j >= 0, g.edges[Int(r.edges[j])].kind == .link || g.edges[Int(r.edges[j])].sideChange { j -= 1 }
        var k = span.upperBound + 1
        while k < r.edges.count, g.edges[Int(r.edges[k])].kind == .link || g.edges[Int(r.edges[k])].sideChange { k += 1 }
        let lim = cos(45 * Double.pi / 180)
        if j >= 0, abs(direction(g, r, j).dot(cross)) < lim { return true }
        if k < r.edges.count, abs(direction(g, r, k).dot(cross)) < lim { return true }
        return false
    }

    /// Zahl der Seitenwechsel (wie `notes(…).count`).
    public static func count(_ g: SidewalkGraph, route r: GraphRoute) -> Int { notes(g, route: r).count }

    /// Warum wird an Kante `i` (Beginn einer Querung) gewechselt?
    public static func reason(_ g: SidewalkGraph, route r: GraphRoute, at i: Int) -> SideChangeReason {
        reason(g, route: r, span: i...i)
    }

    static func direction(_ g: SidewalkGraph, _ r: GraphRoute, _ k: Int) -> Vec2 {
        let a = g.nodes[Int(r.nodes[k])], b = g.nodes[Int(r.nodes[k + 1])]
        let d = b - a
        let l = d.length
        return l > 1e-9 ? d * (1 / l) : .zero
    }

    static func reason(_ g: SidewalkGraph, route r: GraphRoute, span: ClosedRange<Int>) -> SideChangeReason {
        // Gehrichtung davor/danach: nächste Kante, die kein Hub-Verbinder und keine Querung ist
        var j = span.lowerBound - 1
        while j >= 0, g.edges[Int(r.edges[j])].kind == .link || g.edges[Int(r.edges[j])].sideChange { j -= 1 }
        var k = span.upperBound + 1
        while k < r.edges.count, g.edges[Int(r.edges[k])].kind == .link || g.edges[Int(r.edges[k])].sideChange { k += 1 }
        guard j >= 0, k < r.edges.count else { return .turn }
        let din = direction(g, r, j), dout = direction(g, r, k)
        if din == .zero || dout == .zero || din.dot(dout) < cos(50 * Double.pi / 180) { return .turn }
        // Geht die bisherige Seite geradeaus weiter (ohne Querung)?
        let hub = r.nodes[j + 1]
        let from = r.edges[j]
        func continues(at node: Int32, skip: Int32, depth: Int) -> Bool {
            let lo = Int(g.adjStart[Int(node)]), hi = Int(g.adjStart[Int(node) + 1])
            for a in lo..<hi {
                let ei = g.adjEdges[a]
                if ei == skip { continue }
                let e = g.edges[Int(ei)]
                let other = e.u == node ? e.v : e.u
                if e.kind == .link {
                    guard depth > 0, e.crossing == 0 || e.mouth, e.crossClass < .unsafe else { continue }
                    if continues(at: other, skip: ei, depth: depth - 1) { return true }
                } else if !e.sideChange {
                    let d = g.nodes[Int(other)] - g.nodes[Int(node)]
                    let l = d.length
                    if l > 1e-9, (d * (1 / l)).dot(din) > cos(40 * Double.pi / 180) { return true }
                }
            }
            return false
        }
        return continues(at: hub, skip: from, depth: 1) ? .preference : .sidewalkEnds
    }

    /// Querungen großer Straßen ohne sichere Stelle (Notlösung) auf der Route.
    public static func unsafeCrossings(_ g: SidewalkGraph, route r: GraphRoute) -> Int {
        notes(g, route: r).filter(\.isUnsafe).count
            + r.edges.filter { let e = g.edges[Int($0)]; return e.crossClass == .unsafe && e.mouth }.count
    }
}

/// Raster für schnelle Nachbarschafts-Suche (Ampeln, Leitplanken).
struct PointGrid<T> {
    let cell: Double
    var cells: [Int64: [(Vec2, T)]] = [:]
    init(cell: Double) { self.cell = cell }
    @inline(__always) func key(_ x: Int, _ y: Int) -> Int64 { Int64(x) << 32 ^ Int64(UInt32(bitPattern: Int32(truncatingIfNeeded: y))) }
    mutating func insert(_ p: Vec2, _ v: T) {
        cells[key(Int((p.x / cell).rounded(.down)), Int((p.y / cell).rounded(.down))), default: []].append((p, v))
    }
    func near(_ p: Vec2, radius: Double) -> [(Vec2, T)] {
        let x0 = Int(((p.x - radius) / cell).rounded(.down)), x1 = Int(((p.x + radius) / cell).rounded(.down))
        let y0 = Int(((p.y - radius) / cell).rounded(.down)), y1 = Int(((p.y + radius) / cell).rounded(.down))
        var out: [(Vec2, T)] = []
        for x in x0...x1 { for y in y0...y1 { if let c = cells[key(x, y)] { out.append(contentsOf: c) } } }
        return out
    }
}

// MARK: FR8-S/I – Texte zu Querungsart und Grund eines Seitenwechsels (Hinweis im HUD, Zusatz zur Ansage)
// Ganze Sätze (kein Zusammensetzen von Satzteilen), damit sie sich übersetzen lassen. Nie „Jetzt queren“.
public enum SideChangeText {
    /// Satz zur Querungsstelle; nil, wenn die Art unbekannt oder ohne Besonderheit ist.
    public static func crossing(_ c: CrossingClass) -> String? {
        switch c {
        case .signals: return String(localized: "An der Ampel queren.")
        case .zebra: return String(localized: "Am Zebrastreifen queren.")
        case .marked: return String(localized: "Am Überweg queren.")
        case .unsafe: return unsafeHint
        case .plain, .none: return nil
        }
    }

    /// Warum gewechselt wird; nil ohne bekannten Grund.
    public static func reason(_ r: SideChangeReason?, preference: RoutePreference) -> String? {
        switch r {
        case .preference:
            return preference == .sun ? String(localized: "Drüben ist mehr Sonne.") : String(localized: "Drüben ist mehr Schatten.")
        case .sidewalkEnds: return String(localized: "Der Gehweg endet hier.")
        case .turn: return String(localized: "Dein Weg geht auf der anderen Seite weiter.")
        case nil: return nil
        }
    }

    // Öffentliche Kopie: `detail(_ m: RouteMarker, …)` entfernt (RouteMarker gehört zur App-Darstellung).

    /// Hinweis, wenn eine große Straße ohne bekannte sichere Stelle gequert wird.
    public static var unsafeHint: String {
        String(localized: "Hier ist keine sichere Querung bekannt. Bitte quere nur, wo es erlaubt ist.")
    }

    /// Sicherheits-Hinweis (Einführung, Hilfe), nach R3 1.4.
    public static var safetyNote: String {
        String(localized: "Achte selbst auf den Verkehr. Die App schlägt vor, auf welcher Straßenseite du gehst. Ob und wo du querst, entscheidest du. Quere nur an Ampeln, Zebrastreifen oder dort, wo es sicher und erlaubt ist. Die Karten stammen von OpenStreetMap und können veraltet sein.")
    }

    /// Überschrift der Einführungsseite zum Sicherheits-Hinweis.
    public static var safetyTitle: String { String(localized: "Du entscheidest vor Ort") }

    /// Einmal bei der ersten Navigation (unten im Blatt).
    public static var firstNavigationNote: String {
        String(localized: "Vor jedem Straßenwechsel gibt dir dein iPhone Bescheid. Das ist ein Hinweis, kein Kommando. Achte selbst auf den Verkehr.")
    }

    /// Hilfe: Baustellen und fehlende Querungen.
    public static var detourNote: String {
        String(localized: "Bei Baustellen, Sperrungen oder wenn eine Querung fehlt: Bleib auf deiner Seite. Die Route passt sich an.")
    }
}
