import Foundation

/// Art einer Kante im Gehweg-Graphen.
public enum EdgeKind: UInt8, Sendable {
    /// Versetzter Gehweg neben einer Fahrbahn.
    case sidewalk
    /// Fußweg, Platz, Treppe … (Mittellinie).
    case path
    /// Verbindung am Knoten-Hub (evtl. Straßenquerung).
    case link
}

public enum SidewalkSide: UInt8, Sendable {
    case none, left, right
}

/// Jede Kante ist eine gerade Strecke von `a` nach `b`.
public struct GraphEdge: Sendable {
    public var u: Int32
    public var v: Int32
    public var a: Vec2
    public var b: Vec2
    public var length: Double
    public var kind: EdgeKind
    /// 0 = keine Querung, 0,5 = Fußweg mündet auf Fahrbahn, 1 = Straßenquerung.
    public var crossing: Double
    public var side: SidewalkSide
    public var name: String
    /// Überdacht (Arkade, Unterführung): immer Schatten. (Fix-Runde 1, Befund 13)
    public var roofed: Bool = false
    /// Querung einer einmündenden Seitenstraße, ohne die Straßenseite zu wechseln. (Befund 5)
    public var mouth: Bool = false
    /// FR8-S: Strafe in Metern bei α = 0. −1 = alte Regel (`Router.crossingPenalty` × `crossing`).
    public var penalty: Double = -1
    /// FR8-S: Kante gehört zu einem Seitenwechsel (Querung, an der man entlanggeht bzw. über eine Hauptstraße).
    public var sideChange: Bool { changeShare > 0 }
    /// FR8-S: Anteil dieser Kante an einem Seitenwechsel (1 = ganzer Wechsel, 0,5 = halbe Querung, Querungsweg:
    /// Längenanteil). Jeder Wechsel kostet zusätzlich `SafeCrossing.sideChangeCost × (1 + α)`.
    public var changeShare: Double = 0
    /// FR8-S: Art der Querung (Ampel, Zebra, …), `.none` ohne Querung.
    public var crossClass: CrossingClass = .none
    // MARK: FR8-L – Treppen, Aufzug, Steigung (nur bei `CrossingRules.safe` gesetzt, siehe StepFree.swift)
    /// Stufen-Art des Wegs.
    public var stepKind: StepKind = .none
    /// Anteil dieser Kante an ihrer Treppe/ihrem Aufzug (Länge), verteilt die Strafe je Treppe.
    public var stepShare: Double = 0
    /// Betrag der Steigung in Prozent (0 = eben/unbekannt).
    public var incline: Double = 0
    /// Stufenzahl der Treppe (0 = unbekannt).
    public var stepCount: UInt16 = 0
    /// MARK: FR9 Brücke – Fuß-/Radweg auf einer Brücke (`bridge=*` außer `no`). Nur für Ansagen, nicht fürs Routing.
    public var bridge: Bool = false

    /// FR8-S: Strafe beim Gewicht α (Meter-Äquivalent).
    @inline(__always) public func crossingCost(alpha: Double) -> Double {
        if penalty < 0 { return Router.crossingPenalty * crossing }
        return penalty + changeShare * SafeCrossing.sideChangeCost * (1 + alpha)
    }
}

/// Gehweg-Graph (Port von network.py): Fahrbahnen werden zu linkem und rechtem Gehweg
/// versetzt, Fußwege bleiben Mittellinie. Knoten-Hubs an jedem OSM-Knoten verbinden alle
/// Gehweg-Enden; kreuzt die Verbindung eine Fahrbahn, ist sie eine Querung.
public struct SidewalkGraph: Sendable {
    public private(set) var nodes: [Vec2]
    public private(set) var edges: [GraphEdge]
    /// CSR-Nachbarschaft: Kanten von Knoten n stehen in adjEdges[adjStart[n]..<adjStart[n+1]].
    public private(set) var adjStart: [Int32]
    public private(set) var adjEdges: [Int32]
    /// Fahrbahn-Richtung an Achsen-Knoten (sonst null): erkennt, ob ein Fußweg die Straße quert.
    public internal(set) var roadDir: [Vec2] = []
    /// FR8-S: Regelwerk, mit dem der Graph gebaut wurde.
    public internal(set) var rules: CrossingRules = .legacy

    public var nodeCount: Int { nodes.count }
    public var edgeCount: Int { edges.count }

    // MARK: Parameter wie im Prototyp

    /// halbe Fahrbahnbreite in Metern je Straßenklasse
    static let halfWidth: [String: Double] = [
        "primary": 7.0, "primary_link": 5.0, "secondary": 6.0, "secondary_link": 4.5,
        "tertiary": 5.0, "tertiary_link": 4.0, "residential": 4.0, "unclassified": 4.0,
        "trunk": 8.0,
    ]
    static let centerline: Set<String> = ["footway", "pedestrian", "path", "steps", "living_street", "cycleway",
                                          "service", "track", "bridleway"]
    /// Mitte des Gehwegs hinter dem Bordstein
    public static let sidewalkOffset = 1.5
    static let exclude: Set<String> = ["motorway", "motorway_link", "construction", "proposed", "raceway",
                                       "bus_guideway", "corridor", "platform", "elevator", "escape"]
    static let maxLinkLength = 40.0

    static func halfWidth(_ tags: [String: String]) -> Double {
        let fallback = halfWidth[tags["highway"] ?? ""] ?? 4.0
        if let width = tags["width"], !width.isEmpty {
            let s = width.replacingOccurrences(of: "m", with: "").replacingOccurrences(of: ",", with: ".")
                .trimmingCharacters(in: .whitespaces)
            return Double(s).map { $0 / 2 } ?? fallback
        }
        if let lanes = tags["lanes"], !lanes.isEmpty {
            let s = String(lanes.split(separator: ";", omittingEmptySubsequences: false).first ?? "")
                .trimmingCharacters(in: .whitespaces)
            return Double(s).map { $0 * 3.25 / 2 } ?? fallback
        }
        return fallback
    }

    /// Seiten mit Gehweg: (links?, Vorzeichen des Versatzes).
    public static func sides(_ tags: [String: String]) -> [(SidewalkSide, Double)] {
        // Befund 20: sidewalk:left/right, wenn kein sidewalk-Tag da ist
        if tags["sidewalk"] == nil, tags["sidewalk:left"] != nil || tags["sidewalk:right"] != nil {
            var out: [(SidewalkSide, Double)] = []
            if tags["sidewalk:left"] == "yes" { out.append((.left, 1)) }
            if tags["sidewalk:right"] == "yes" { out.append((.right, -1)) }
            return out
        }
        // N-L4: Autotunnel ohne Gehweg-Tag haben keinen Gehweg (sonst gälten sie als „immer schattig“)
        if tags["sidewalk"] == nil, tags["sidewalk:both"] == nil,
           let tunnel = tags["tunnel"], !["no", "building_passage"].contains(tunnel) { return [] }
        let sw = tags["sidewalk"] ?? tags["sidewalk:both"] ?? "both"
        switch sw {
        case "no", "none", "separate": return []
        case "left": return [(.left, 1)]
        case "right": return [(.right, -1)]
        default: return [(.left, 1), (.right, -1)]
        }
    }

    /// Befund 20: foot=yes erlaubt private Wege, access=no sperrt, indoor=no heißt „draußen“.
    public static func isExcluded(_ tags: [String: String]) -> Bool {
        let hw = tags["highway"] ?? ""
        let footOK = ["yes", "designated", "permissive"].contains(tags["foot"] ?? "")
        return exclude.contains(hw) || ["no", "private"].contains(tags["foot"] ?? "")
            || (!footOK && ["private", "no"].contains(tags["access"] ?? ""))
            || (tags["indoor"].map { $0 != "no" } ?? false)
            || (tags["tunnel"] == "building_passage" && hw == "corridor")
    }

    /// Befund 13: Arkaden (covered) und Unterführungen (tunnel) sind immer schattig.
    public static func isRoofed(_ tags: [String: String]) -> Bool {
        ["yes", "arcade"].contains(tags["covered"] ?? "") || ["yes", "building_passage", "culvert"].contains(tags["tunnel"] ?? "")
    }

    /// Liegt q (vom Knoten p aus) auf der Seite `left` der Richtung d?
    @inline(__always) static func intoSide(_ p: Vec2, _ q: Vec2, _ d: Vec2, left: Bool) -> Bool {
        let cr = d.cross(q - p)
        return left ? cr > 1e-9 : cr < -1e-9
    }

    private enum NodeKey: Hashable {
        case center(Int64)
        case side(way: Int64, seg: Int32, left: Bool, end: Bool)
        var isCenter: Bool { if case .center = self { return true } else { return false } }
    }

    private struct PairKey: Hashable {
        let lo: Int32, hi: Int32
        init(_ a: Int32, _ b: Int32) { lo = min(a, b); hi = max(a, b) }
    }

    /// Baut den Graphen und behält nur die größte zusammenhängende Komponente.
    public static func build(_ data: OsmData, buildingIndex: BuildingIndex? = nil,
                             rules: CrossingRules = SidewalkGraph.currentRules) -> SidewalkGraph {
        let index = buildingIndex ?? BuildingIndex(buildings: data.buildings)
        let safe = rules == .safe
        var nodePos: [Vec2] = []
        var nodeIsCenter: [Bool] = []
        var nodeWay: [Int64] = []
        var nodeLeft: [Bool] = []
        var nodeDir: [Vec2] = []
        var nodeLen: [Double] = []
        var nodeIsEnd: [Bool] = []
        var keyIndex: [NodeKey: Int32] = [:]
        var edges: [GraphEdge] = []
        var edgeIndex: [PairKey: Int] = [:]
        var endsAt: [Int64: [Int32]] = [:]
        var endsOrder: [Int64] = []
        var motorSegs: [Int64: [(way: Int64, a: Vec2, b: Vec2, major: Bool, main: Bool)]] = [:]
        let P = data.nodes
        // FR8-S: Nachbarn der Fußweg-Knoten (für „quert der Fußweg die Fahrbahn?“) und Querungswege
        var centerNbrs: [Int32: [Vec2]] = [:]
        var crossingWays: [(tags: [String: String], edges: [Int], nodes: [Int64])] = []

        func node(_ key: NodeKey, _ p: Vec2, dir: Vec2 = .zero, len: Double = 0) -> Int32 {
            if let i = keyIndex[key] { return i }
            let i = Int32(nodePos.count)
            keyIndex[key] = i
            nodePos.append(p)
            nodeIsCenter.append(key.isCenter)
            if case let .side(way, _, left, end) = key {
                nodeWay.append(way); nodeLeft.append(left); nodeIsEnd.append(end)
            } else {
                nodeWay.append(0); nodeLeft.append(false); nodeIsEnd.append(false)
            }
            nodeDir.append(dir)
            nodeLen.append(len)
            return i
        }
        func registerEnd(_ osm: Int64, _ n: Int32) {
            if endsAt[osm] == nil {
                endsAt[osm] = [n]
                endsOrder.append(osm)
            } else if !endsAt[osm]!.contains(n) {
                endsAt[osm]!.append(n)
            }
        }
        @discardableResult func addEdge(_ e: GraphEdge, overwrite: Bool) -> Int {
            let k = PairKey(e.u, e.v)
            if let i = edgeIndex[k] {
                if overwrite { edges[i] = e }
                return i
            }
            edgeIndex[k] = edges.count
            edges.append(e)
            return edges.count - 1
        }

        for way in data.highways {
            let tags = way.tags
            let hw = tags["highway"] ?? ""
            // MARK: FR8-L – Aufzug-Wege sind (mit Wartezeit) begehbar, statt ausgeschlossen
            let elevatorWay = safe && hw == "elevator" && !isExcluded(tags.merging(["highway": "footway"]) { $1 })
            if isExcluded(tags) && !elevatorWay { continue }
            // FR8-S: Bushaltestellen-Wege u. ä. sind keine Straßen mit Gehweg; crossing=no-Querungswege gibt es nicht
            if safe, SafeCrossing.excludedSafe.contains(hw) || (tags["footway"] == "crossing" && tags["crossing"] == "no") { continue }
            let motor = !centerline.contains(hw) && !elevatorWay
            let name = tags["name"] ?? hw
            // MARK: FR8-L – Stufen-Art, Steigung und Weglänge (verteilt die Strafe je Treppe/Aufzug)
            let stepKind: StepKind = safe ? StepFree.classify(tags) : .none
            let incline = safe ? StepFree.incline(tags) : 0
            let stepCount = UInt16(min(StepFree.stepCount(tags) ?? 0, Int(UInt16.max)))
            var wayLen = 0.0
            if stepKind != .none {
                for i in 0..<max(0, way.nodes.count - 1) {
                    if let pa = P[way.nodes[i]], let pb = P[way.nodes[i + 1]] { wayLen += pa.distance(to: pb) }
                }
            }
            let d = halfWidth(tags) + sidewalkOffset
            let major = safe && motor && SafeCrossing.isMajor(tags)
            // FR8-S: Hauptstraße (ab tertiary): Fußweg-Querungen darüber zählen als Seitenwechsel (Strafe wächst mit α)
            let main = major || SafeCrossing.mainClasses.contains(hw)
            let sides = safe ? SafeCrossing.sides(tags, major: major) : sides(tags)
            let roofed = isRoofed(tags)
            guard way.nodes.count >= 2 else { continue } // Befund 22
            let isCrossingWay = safe && !motor && (tags["footway"] == "crossing" || tags["cycleway"] == "crossing"
                                                    || tags["path"] == "crossing")
            let onBridge = !motor && (tags["bridge"].map { $0 != "no" } ?? false) // MARK: FR9 Brücke
            var crossingEdges: [Int] = []
            for i in 0..<(way.nodes.count - 1) {
                let a = way.nodes[i], b = way.nodes[i + 1]
                guard let pa = P[a], let pb = P[b] else { continue }
                let len = pa.distance(to: pb)
                if len < 0.5 { continue }
                if !motor {
                    let mid = (pa + pb) * 0.5
                    if index.containsInTallBuilding(mid) { continue } // Innenraum-Gang oder Passage ohne Himmel
                    let na = node(.center(a), pa), nb = node(.center(b), pb)
                    let ei = addEdge(GraphEdge(u: na, v: nb, a: pa, b: pb, length: len, kind: .path, crossing: 0,
                                               side: .none, name: name, roofed: roofed), overwrite: true)
                    if onBridge { edges[ei].bridge = true } // MARK: FR9 Brücke
                    if stepKind != .none || incline > 0 { // MARK: FR8-L
                        edges[ei].stepKind = stepKind
                        edges[ei].stepShare = wayLen > 0 ? len / wayLen : 1
                        edges[ei].incline = incline
                        edges[ei].stepCount = stepCount
                    }
                    registerEnd(a, na)
                    registerEnd(b, nb)
                    if safe {
                        centerNbrs[na, default: []].append(pb)
                        centerNbrs[nb, default: []].append(pa)
                        if isCrossingWay { crossingEdges.append(ei) }
                    }
                    continue
                }
                motorSegs[a, default: []].append((way.id, pa, pb, major, main))
                motorSegs[b, default: []].append((way.id, pa, pb, major, main))
                let dir = (pb - pa) * (1 / len)
                let leftNormal = Vec2(-dir.y, dir.x)
                for (side, sign) in sides {
                    let off = leftNormal * (sign * d)
                    let oa = pa + off, ob = pb + off
                    let isLeft = side == .left
                    let na = node(.side(way: way.id, seg: Int32(i), left: isLeft, end: false), oa, dir: dir, len: len)
                    let nb = node(.side(way: way.id, seg: Int32(i), left: isLeft, end: true), ob, dir: dir, len: len)
                    let si = addEdge(GraphEdge(u: na, v: nb, a: oa, b: ob, length: len, kind: .sidewalk, crossing: 0,
                                               side: side, name: name, roofed: roofed), overwrite: true)
                    if incline > 0 { edges[si].incline = incline } // MARK: FR8-L Steigung der Straße
                    registerEnd(a, na)
                    registerEnd(b, nb)
                }
            }
            if isCrossingWay, !crossingEdges.isEmpty { crossingWays.append((tags, crossingEdges, way.nodes)) }
        }

        // FR8-S: Ampeln/Zebrastreifen für die Umkreis-Suche, Leitplanken als Raster
        var safeNodes = PointGrid<CrossingClass>(cell: 25)
        var barrierGrid = PointGrid<(Vec2, Vec2)>(cell: 50)
        if safe {
            for (id, t) in data.crossingNodes {
                guard let p = P[id], let c = SafeCrossing.classify(t), !c.forbidden, c.cls.isSafeForMajorRoad else { continue }
                safeNodes.insert(p, c.cls)
            }
            for line in data.barriers {
                for k in 0..<(line.count - 1) {
                    let a = line[k], b = line[k + 1]
                    let steps = max(1, Int((a.distance(to: b) / 25).rounded(.up)))
                    for s in 0...steps { barrierGrid.insert(a + (b - a) * (Double(s) / Double(steps)), (a, b)) }
                }
            }
        }
        /// Querungs-Art am OSM-Knoten: eigene Tags, sonst Ampel/Zebra im Umkreis, sonst ohne Angabe.
        func classAt(_ osm: Int64) -> (cls: CrossingClass, forbidden: Bool) {
            if let t = data.crossingNodes[osm], let c = SafeCrossing.classify(t) { return c }
            if let p = P[osm] {
                var best: CrossingClass? = nil
                for (q, c) in safeNodes.near(p, radius: SafeCrossing.nearbyRadius) where q.distance(to: p) <= SafeCrossing.nearbyRadius {
                    best = min(best ?? c, c)
                }
                if let best { return (best, false) }
            }
            return (.plain, false)
        }
        // FR8-S: Achsen großer Straßen als Raster – erkennt Querungen, deren Knoten nicht auf der großen Straße liegt
        var majorGrid = PointGrid<(Vec2, Vec2)>(cell: 25)
        if safe {
            for list in motorSegs.values {
                for seg in list where seg.major {
                    let steps = max(1, Int((seg.a.distance(to: seg.b) / 20).rounded(.up)))
                    for k in 0...steps { majorGrid.insert(seg.a + (seg.b - seg.a) * (Double(k) / Double(steps)), (seg.a, seg.b)) }
                }
            }
        }
        /// Liegen alle `from`-Punkte auf der einen und `to` auf der anderen Seite einer großen Straße nahe `hub`?
        func crossesMajorNear(_ hub: Vec2, from: [Vec2], to: Vec2) -> Bool {
            var seen = Set<[Double]>()
            for (_, seg) in majorGrid.near(hub, radius: 25) {
                guard seen.insert([seg.0.x, seg.0.y, seg.1.x, seg.1.y]).inserted else { continue }
                let dd = seg.1 - seg.0
                let l = dd.length
                guard l > 1e-9 else { continue }
                let dir = dd * (1 / l)
                let t = (hub - seg.0).dot(dir)
                guard t >= -2, t <= l + 2, abs(dir.cross(hub - seg.0)) <= 12 else { continue }
                // Seiten relativ zur Geraden der Strecke. Fußweg-Nachbarn nur bis 10 m vom Knoten (Richtung zählt),
                // das Ziel der Verbindung muss neben der Strecke liegen (nicht hinter ihrem Ende).
                func side(_ p: Vec2) -> Double? {
                    let c = dir.cross(p - seg.0)
                    return abs(c) > 0.3 ? c : nil
                }
                let tt = (to - seg.0).dot(dir)
                guard tt >= -5, tt <= l + 5, let st = side(to) else { continue }
                if from.allSatisfy({ q in
                    let d = q - hub
                    let dl = d.length
                    let qq = dl > 10 ? hub + d * (10 / dl) : q
                    return side(qq).map { $0 * st < 0 } ?? false
                }) { return true }
            }
            return false
        }
        func crossesBarrier(_ a: Vec2, _ b: Vec2) -> Bool {
            let mid = (a + b) * 0.5
            let r = a.distance(to: b) / 2 + 50
            for (_, seg) in barrierGrid.near(mid, radius: r) where Geometry.properCross(a, b, seg.0, seg.1, eps: 0.05) {
                return true
            }
            return false
        }

        /// Gehweg-Ende 1 m (höchstens halbe Länge) nach innen entlang des eigenen Stücks.
        func rep(_ n: Int32) -> Vec2 {
            let i = Int(n)
            let k = min(1.0, nodeLen[i] / 2) * (nodeIsEnd[i] ? -1 : 1)
            return nodePos[i] + nodeDir[i] * k
        }
        /// FR8-S: wie `rep`, aber bis 8 m weit (erkennt, auf welcher Seite einer großen Straße der Gehweg liegt).
        func repFar(_ n: Int32) -> Vec2 {
            let i = Int(n)
            if nodeIsCenter[i] { return nodePos[i] }
            let k = min(8.0, nodeLen[i]) * (nodeIsEnd[i] ? -1 : 1)
            return nodePos[i] + nodeDir[i] * k
        }

        for osm in endsOrder {
            let items = endsAt[osm]!
            let segs = motorSegs[osm] ?? []
            if items.count < 2 { continue }
            for i in 0..<items.count {
                for j in (i + 1)..<items.count {
                    let u = items[i], v = items[j]
                    let pu = nodePos[Int(u)], pv = nodePos[Int(v)]
                    let len = pu.distance(to: pv)
                    if len > maxLinkLength { continue }
                    var crossing: Double
                    var mouth = false
                    var penalty = -1.0, share = 0.0, cls = CrossingClass.none
                    if nodeIsCenter[Int(u)] || nodeIsCenter[Int(v)] {
                        // Weg endet auf der Fahrbahnachse: halbe Querung je Anschluss
                        crossing = segs.isEmpty ? 0 : 0.5
                        if safe, crossing > 0 {
                            // FR8-S: Liegt der Gehweg drüben (alle Fußweg-Nachbarn auf der anderen Seite der Fahrbahn)?
                            let (c, s) = nodeIsCenter[Int(u)] ? (u, v) : (v, u)
                            let pc = nodePos[Int(c)], ps = rep(s)
                            let nbrs = centerNbrs[c] ?? []
                            var crossedMajor = false, crosses = false
                            for seg in segs {
                                let dd = seg.b - seg.a
                                let l = dd.length
                                guard l > 1e-9 else { continue }
                                let dir = dd * (1 / l)
                                let s2 = dir.cross(ps - pc)
                                guard abs(s2) > 0.5, !nbrs.isEmpty,
                                      nbrs.allSatisfy({ let s1 = dir.cross($0 - pc); return abs(s1) > 0.5 && s1 * s2 < 0 }) else { continue }
                                crosses = true
                                crossedMajor = crossedMajor || seg.major
                            }
                            // Große Straße knapp neben dem Knoten (Einmündung, getrennte Fahrbahnen)?
                            if !nbrs.isEmpty, crossesMajorNear(pc, from: nbrs, to: repFar(s)) { crosses = true; crossedMajor = true }
                            if crosses {
                                let at = classAt(osm)
                                if at.forbidden { continue }
                                if crossesBarrier(pc, ps) { continue }
                                cls = crossedMajor && !at.cls.isSafeForMajorRoad ? .unsafe : at.cls
                                penalty = cls.penalty * crossing
                                share = crossing
                            } else {
                                penalty = Router.crossingPenalty * crossing
                            }
                        }
                    } else {
                        // Befund 5: Querung mit leicht nach innen gezogenen Enden prüfen (1 m entlang des
                        // eigenen Gehweg-Stücks). So zählt auch die Verbindung der Länge 0 über die
                        // Einmündung einer Seitenstraße als Querung.
                        let ru = rep(u), rv = rep(v)
                        var crossedWays: [Int64] = []
                        if ru.distance(to: rv) > 1e-9 {
                            for seg in segs where Geometry.properCross(ru, rv, seg.a, seg.b) { crossedWays.append(seg.way) }
                        }
                        crossing = crossedWays.isEmpty ? 0 : 1
                        mouth = !crossedWays.isEmpty
                            && crossedWays.allSatisfy { $0 != nodeWay[Int(u)] && $0 != nodeWay[Int(v)] }
                        if safe, crossing == 0, ru.distance(to: rv) > 1e-9, let hub = P[osm], crossesMajorNear(hub, from: [repFar(u)], to: repFar(v)) {
                            crossing = 1 // FR8-S: quert eine große Straße, deren Achse knapp neben dem Knoten liegt
                        }
                        if safe {
                            if crossing > 0 {
                                // FR8-S: Art der Querung; große Straßen nur an Ampel/Zebra/Überweg
                                let at = classAt(osm)
                                if at.forbidden { continue }
                                if crossesBarrier(ru, rv) { continue }
                                let crossedMajor = segs.contains { seg in crossedWays.contains(seg.way) && seg.major }
                                    || (P[osm].map { crossesMajorNear($0, from: [repFar(u)], to: repFar(v)) } ?? false)
                                cls = crossedMajor && !at.cls.isSafeForMajorRoad ? .unsafe : at.cls
                                penalty = cls.penalty * crossing
                                share = mouth ? 0 : 1
                            } else {
                                penalty = 0
                            }
                        }
                    }
                    var link = GraphEdge(u: u, v: v, a: pu, b: pv, length: len, kind: .link, crossing: crossing,
                                         side: .none, name: mouth ? "Einmündung" : (crossing > 0 ? "Querung" : ""),
                                         mouth: mouth)
                    link.penalty = penalty
                    link.changeShare = share
                    link.crossClass = cls
                    addEdge(link, overwrite: false)
                }
            }
        }
        if safe {
            // FR8-S: Gezeichnete Querungswege (footway=crossing) – Strafe ihrer Art, verteilt nach Länge
            var inCrossingWay = Set<Int>()
            for cw in crossingWays {
                var c = SafeCrossing.classify(cw.tags) ?? (.plain, false)
                if c.cls == .plain, cw.tags["crossing"] == nil {
                    // keine Angabe am Weg: Knoten des Querungswegs (Querungs-Knoten auf der Fahrbahn) fragen
                    for id in cw.nodes {
                        let at = classAt(id)
                        if at.forbidden { c = at; break }
                        if at.cls < c.cls { c = at }
                    }
                }
                let crossedMajor = cw.nodes.contains { id in motorSegs[id]?.contains(where: \.major) ?? false }
                let crossedMain = cw.nodes.contains { id in motorSegs[id]?.contains(where: \.main) ?? false }
                let cls: CrossingClass = c.forbidden || (crossedMajor && !c.cls.isSafeForMajorRoad) ? .unsafe : c.cls
                let total = cw.edges.reduce(0.0) { $0 + edges[$1].length }
                for ei in cw.edges {
                    edges[ei].penalty = cls.penalty * (total > 0 ? edges[ei].length / total : 1 / Double(cw.edges.count))
                    edges[ei].changeShare = (crossedMain || SafeCrossing.allPathCrossingsAreChanges) ? (total > 0 ? edges[ei].length / total : 1 / Double(cw.edges.count)) : 0
                    edges[ei].crossClass = cls
                    inCrossingWay.insert(ei)
                }
            }
            // FR8-S: Fußwege (ohne Querungs-Tag) treffen sich an einem Fahrbahn-Knoten von beiden Seiten der Fahrbahn
            // (durchgehender Weg oder zwei Wege, die auf der Achse enden): halbe Strafe je Fußweg-Kante am Knoten.
            var pathEdgesAt: [Int32: [Int]] = [:]
            for (ei, e) in edges.enumerated() where e.kind == .path && !inCrossingWay.contains(ei) {
                pathEdgesAt[e.u, default: []].append(ei)
                pathEdgesAt[e.v, default: []].append(ei)
            }
            var marks: [Int: (cls: CrossingClass, main: Bool)] = [:]
            for (key, nb) in keyIndex {
                guard case let .center(b) = key, let segs = motorSegs[b], let list = pathEdgesAt[nb], list.count >= 2 else { continue }
                let pb = nodePos[Int(nb)]
                var crossed: Set<Int> = []
                var crossedMajor = false, crossedMain = false
                for seg in segs {
                    let dd = seg.b - seg.a
                    let l = dd.length
                    guard l > 1e-9 else { continue }
                    let dir = dd * (1 / l)
                    var left: [Int] = [], right: [Int] = []
                    for ei in list {
                        let e = edges[ei]
                        let other = e.u == nb ? e.b : e.a
                        let sd = dir.cross(other - pb)
                        if sd > 0.5 { left.append(ei) } else if sd < -0.5 { right.append(ei) }
                    }
                    guard !left.isEmpty, !right.isEmpty else { continue }
                    crossed.formUnion(left); crossed.formUnion(right)
                    crossedMajor = crossedMajor || seg.major
                    crossedMain = crossedMain || seg.main
                }
                guard !crossed.isEmpty else { continue }
                let at = classAt(b)
                let cls: CrossingClass = at.forbidden || (crossedMajor && !at.cls.isSafeForMajorRoad) ? .unsafe : at.cls
                for ei in crossed {
                    let old = marks[ei]
                    marks[ei] = (max(old?.cls ?? .none, cls), (old?.main ?? false) || crossedMain)
                }
            }
            for (ei, m) in marks {
                edges[ei].penalty = m.cls.penalty * 0.5
                edges[ei].changeShare = (m.main || SafeCrossing.allPathCrossingsAreChanges) ? 0.5 : 0
                edges[ei].crossClass = m.cls
            }
        }
        // Richtung der Fahrbahn an Achsen-Knoten (für die Erkennung von Fußweg-Querungen)
        var roadDir = [Vec2](repeating: .zero, count: nodePos.count)
        for (key, idx) in keyIndex {
            if case let .center(osm) = key, let seg = motorSegs[osm]?.first {
                let d = seg.b - seg.a
                let l = d.length
                if l > 0 { roadDir[Int(idx)] = d * (1 / l) }
            }
        }
        var g = largestComponent(nodes: nodePos, edges: edges, roadDir: roadDir)
        g.rules = rules
        return g
    }

    /// Behält nur die größte zusammenhängende Komponente (nach Knotenzahl) und nummeriert neu.
    static func largestComponent(nodes: [Vec2], edges: [GraphEdge], roadDir: [Vec2] = []) -> SidewalkGraph {
        var parent = Array(0..<Int32(nodes.count))
        func find(_ x: Int32) -> Int32 {
            var x = x
            while parent[Int(x)] != x {
                parent[Int(x)] = parent[Int(parent[Int(x)])]
                x = parent[Int(x)]
            }
            return x
        }
        for e in edges {
            let ru = find(e.u), rv = find(e.v)
            if ru != rv { parent[Int(ru)] = rv }
        }
        var size: [Int32: Int] = [:]
        for n in 0..<Int32(nodes.count) { size[find(n), default: 0] += 1 }
        guard let best = size.max(by: { $0.value < $1.value })?.key else {
            return SidewalkGraph(nodes: [], edges: [])
        }
        var remap = [Int32](repeating: -1, count: nodes.count)
        var newNodes: [Vec2] = []
        var newRoadDir: [Vec2] = []
        for n in 0..<Int32(nodes.count) where find(n) == best {
            remap[Int(n)] = Int32(newNodes.count)
            newNodes.append(nodes[Int(n)])
            newRoadDir.append(Int(n) < roadDir.count ? roadDir[Int(n)] : .zero)
        }
        var newEdges: [GraphEdge] = []
        newEdges.reserveCapacity(edges.count)
        for var e in edges where remap[Int(e.u)] >= 0 {
            e.u = remap[Int(e.u)]
            e.v = remap[Int(e.v)]
            newEdges.append(e)
        }
        var g = SidewalkGraph(nodes: newNodes, edges: newEdges)
        g.roadDir = newRoadDir
        return g
    }

    public init(nodes: [Vec2], edges: [GraphEdge]) {
        self.nodes = nodes
        self.edges = edges
        var degree = [Int32](repeating: 0, count: nodes.count + 1)
        for e in edges {
            degree[Int(e.u)] += 1
            degree[Int(e.v)] += 1
        }
        var start = [Int32](repeating: 0, count: nodes.count + 1)
        for i in 0..<nodes.count { start[i + 1] = start[i] + degree[i] }
        var fill = start
        var adj = [Int32](repeating: 0, count: edges.count * 2)
        for (k, e) in edges.enumerated() {
            adj[Int(fill[Int(e.u)])] = Int32(k); fill[Int(e.u)] += 1
            adj[Int(fill[Int(e.v)])] = Int32(k); fill[Int(e.v)] += 1
        }
        adjStart = start
        adjEdges = adj
    }

    /// Nächster Knoten zu einem Punkt (wie `Snapper.nearest`).
    public func nearestNode(to p: Vec2) -> Int32? {
        var best: Int32? = nil
        var bestD = Double.infinity
        for (i, q) in nodes.enumerated() {
            let dx = q.x - p.x, dy = q.y - p.y
            let d = dx * dx + dy * dy
            if d < bestD { bestD = d; best = Int32(i) }
        }
        return best
    }

    /// Nächste Kante (ohne Verbindungen, falls möglich) zu einem Punkt innerhalb `maxDistance`.
    public func nearestEdge(to p: Vec2, maxDistance: Double) -> Int? {
        var best: Int? = nil
        var bestD = maxDistance
        for (i, e) in edges.enumerated() {
            if p.x < min(e.a.x, e.b.x) - bestD || p.x > max(e.a.x, e.b.x) + bestD { continue }
            if p.y < min(e.a.y, e.b.y) - bestD || p.y > max(e.a.y, e.b.y) + bestD { continue }
            var d = Geometry.distance(p, toSegment: e.a, e.b)
            if e.kind == .link { d += 3 } // echte Gehwege bevorzugen
            if d < bestD { bestD = d; best = i }
        }
        return best
    }
}
