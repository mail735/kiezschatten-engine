import Foundation

/// Ein Element der Overpass-JSON-Antwort.
public struct OverpassElement: Sendable, Codable, Hashable {
    public var type: String
    public var id: Int64
    public var lat: Double?
    public var lon: Double?
    public var tags: [String: String]?
    public var nodes: [Int64]?
    public var members: [Member]?

    public struct Member: Sendable, Codable, Hashable {
        public var type: String
        public var ref: Int64
        public var role: String
        public init(type: String, ref: Int64, role: String) { self.type = type; self.ref = ref; self.role = role }
    }

    public init(type: String, id: Int64, lat: Double? = nil, lon: Double? = nil,
                tags: [String: String]? = nil, nodes: [Int64]? = nil, members: [Member]? = nil) {
        self.type = type; self.id = id; self.lat = lat; self.lon = lon; self.tags = tags; self.nodes = nodes
        self.members = members
    }
}

public struct OverpassResponse: Sendable, Codable {
    public var elements: [OverpassElement]
    public init(elements: [OverpassElement]) { self.elements = elements }

    public static func decode(_ data: Data) throws -> OverpassResponse {
        try JSONDecoder().decode(OverpassResponse.self, from: data)
    }
}

public struct Building: Sendable {
    public var id: Int64
    /// Offener Ring (ohne doppelten Schlusspunkt), Meter.
    public var ring: [Vec2]
    public var bbox: Rect
    public var height: Double

    public init(id: Int64, ring: [Vec2], height: Double) {
        var r = ring
        if r.count > 1, r.first == r.last { r.removeLast() }
        self.id = id
        self.ring = r
        self.bbox = Rect(points: r)
        self.height = height
    }
}

public struct Tree: Sendable {
    public var position: Vec2
    public var height: Double
    public var crownRadius: Double
    /// FR8-L: Anteil immergrüner Krone (0 = Laubbaum, 1 = Nadelbaum/immergrün, 0,5 = gemischt).
    public var evergreen: Double
    public init(position: Vec2, height: Double, crownRadius: Double, evergreen: Double = 0) {
        self.position = position; self.height = height; self.crownRadius = crownRadius; self.evergreen = evergreen
    }
}

/// Wald- oder Gehölzfläche (natural=wood, landuse=forest): Punkte darin gelten als
/// Baumschatten (Faktor 0,7). Ergänzung gegenüber dem Python-Prototyp.
public struct Woodland: Sendable {
    public var outers: [[Vec2]]
    public var inners: [[Vec2]]
    public var bbox: Rect
    /// FR8-L: Anteil immergrüner Bäume (leaf_type/leaf_cycle), 0 = Laubwald oder ohne Angabe.
    public var evergreen: Double

    public init(outers: [[Vec2]], inners: [[Vec2]] = [], evergreen: Double = 0) {
        self.outers = outers
        self.inners = inners
        self.evergreen = evergreen
        bbox = Rect(points: outers.flatMap { $0 })
    }

    public func contains(_ p: Vec2) -> Bool {
        guard bbox.contains(p) else { return false }
        guard outers.contains(where: { Geometry.pointInPolygon(p, $0) }) else { return false }
        return !inners.contains(where: { Geometry.pointInPolygon(p, $0) })
    }
}

public struct Way: Sendable {
    public var id: Int64
    public var nodes: [Int64]
    public var tags: [String: String]
    public init(id: Int64, nodes: [Int64], tags: [String: String]) {
        self.id = id; self.nodes = nodes; self.tags = tags
    }
}

/// Aufbereitete OSM-Daten in Metern (Port von osm.py).
public struct OsmData: Sendable {
    public var nodes: [Int64: Vec2]
    public var buildings: [Building]
    public var trees: [Tree]
    public var highways: [Way]
    public var woodlands: [Woodland]
    /// FR8-S: Tags von Ampel- und Querungs-Knoten (highway=traffic_signals/crossing, crossing=*).
    public var crossingNodes: [Int64: [String: String]]
    /// FR8-S: Leitplanken/Betonwände (barrier=guard_rail/jersey_barrier) als Linien – dort wird nicht gequert.
    public var barriers: [[Vec2]]

    public init(nodes: [Int64: Vec2], buildings: [Building], trees: [Tree], highways: [Way], woodlands: [Woodland] = [],
                crossingNodes: [Int64: [String: String]] = [:], barriers: [[Vec2]] = []) {
        self.nodes = nodes; self.buildings = buildings; self.trees = trees; self.highways = highways
        self.woodlands = woodlands; self.crossingNodes = crossingNodes; self.barriers = barriers
    }

    static func isWood(_ tags: [String: String]) -> Bool {
        tags["natural"] == "wood" || tags["landuse"] == "forest"
    }

    /// Fügt offene Teilstücke (Knotenlisten) zu geschlossenen Ringen zusammen.
    public static func assembleRings(_ parts: [[Int64]]) -> [[Int64]] {
        var open = parts.filter { $0.count >= 2 }
        var rings: [[Int64]] = []
        while !open.isEmpty {
            var ring = open.removeFirst()
            var progress = true
            while ring.first != ring.last && progress {
                progress = false
                for (i, part) in open.enumerated() {
                    if part.first == ring.last { ring += part.dropFirst() }
                    else if part.last == ring.last { ring += part.reversed().dropFirst() }
                    else if part.last == ring.first { ring = part + ring.dropFirst() }
                    else if part.first == ring.first { ring = part.reversed() + ring.dropFirst() }
                    else { continue }
                    open.remove(at: i)
                    progress = true
                    break
                }
            }
            if ring.count >= 4 && ring.first == ring.last { rings.append(ring) }
        }
        return rings
    }

    public static let defaultBuildingHeight = 13.0 // typisches Altbau-Haus mit 4 Geschossen
    static let lowBuildings: Set<String> = ["garage", "garages", "shed", "carport", "hut", "kiosk", "roof"]

    /// Zahl aus einem OSM-Wert wie "12 m", "3;4" oder "7,5" (wie `_num` im Prototyp).
    public static func number(_ value: String?) -> Double? {
        guard let value else { return nil }
        let first = value.split(separator: ";", omittingEmptySubsequences: false).first.map(String.init) ?? value
        let cleaned = first.replacingOccurrences(of: "m", with: "")
            .replacingOccurrences(of: ",", with: ".")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let d = Double(cleaned), d.isFinite else { return nil }
        return d
    }

    public static func buildingHeight(_ tags: [String: String]) -> Double {
        // Befund 19: unplausible Werte (negativ, > 250 m, > 60 Geschosse) verwerfen
        for key in ["height", "building:height"] {
            if let h = number(tags[key]), h >= 2, h <= 250 { return h }
        }
        if let levels = number(tags["building:levels"]), levels >= 1, levels <= 60 {
            return levels * 3.2 + 1.5
        }
        if let b = tags["building"], lowBuildings.contains(b) { return 3.0 }
        return defaultBuildingHeight
    }

    /// Wandelt Overpass-Elemente in metrische Geometrie um.
    /// `crop`: nur Objekte behalten, die dieses Rechteck berühren (nil = alles).
    public static func parse(_ elements: [OverpassElement], projection: LocalProjection, crop: Rect? = nil) -> OsmData {
        var nodes: [Int64: Vec2] = [:]
        nodes.reserveCapacity(elements.count)
        var trees: [Tree] = []
        var buildings: [Building] = []
        var highways: [Way] = []
        var crossingNodes: [Int64: [String: String]] = [:]
        var barriers: [[Vec2]] = []
        for el in elements where el.type == "node" {
            guard let lat = el.lat, let lon = el.lon else { continue }
            let p = projection.project(lat: lat, lon: lon)
            nodes[el.id] = p
            if let tags = el.tags, SafeCrossing.isCrossingNode(tags) { crossingNodes[el.id] = tags } // FR8-S
            if let tags = el.tags, tags["natural"] == "tree" {
                if let crop, !crop.contains(p) { continue }
                let h = nonZero(number(tags["height"])) ?? 9.0
                let d = nonZero(number(tags["diameter_crown"])) ?? 6.0
                trees.append(Tree(position: p, height: h, crownRadius: d / 2, evergreen: Foliage.evergreenShare(tags))) // FR8-L
            }
        }
        var seenWays = Set<Int64>()
        var wayNodes: [Int64: [Int64]] = [:]
        var woodlands: [Woodland] = []
        func ring(_ ids: [Int64]) -> [Vec2] { ids.compactMap { nodes[$0] } }
        for el in elements where el.type == "way" {
            if let n = el.nodes, !n.isEmpty { wayNodes[el.id] = n }
            guard seenWays.insert(el.id).inserted else { continue }
            let tags = el.tags ?? [:]
            if tags["highway"] == nil, SafeCrossing.isBarrier(tags) { // FR8-S
                let line = (el.nodes ?? []).compactMap { nodes[$0] }
                if line.count >= 2 { barriers.append(line) }
                continue
            }
            if tags["building"] == nil, tags["highway"] == nil, isWood(tags) {
                let ids = el.nodes ?? []
                if ids.count >= 4, ids.first == ids.last {
                    let w = Woodland(outers: [ring(ids)], evergreen: Foliage.evergreenShare(tags)) // FR8-L
                    if Geometry.area(w.outers[0]) > 20, crop.map({ $0.intersects(w.bbox) }) ?? true { woodlands.append(w) }
                }
                continue
            }
            let ids = (el.nodes ?? []).filter { nodes[$0] != nil }
            if tags["building"] != nil, ids.count >= 4, ids.first == ids.last {
                let ring = ids.map { nodes[$0]! }
                let b = Building(id: el.id, ring: ring, height: buildingHeight(tags))
                guard b.ring.count >= 3, Geometry.area(b.ring) > 4 else { continue }
                if let crop, !crop.intersects(b.bbox) { continue }
                buildings.append(b)
            } else if tags["highway"] != nil, ids.count >= 2 {
                if let crop, !ids.contains(where: { crop.contains(nodes[$0]!) }) { continue }
                highways.append(Way(id: el.id, nodes: ids, tags: tags))
            }
        }
        var seenRelations = Set<Int64>()
        for el in elements where el.type == "relation" {
            guard seenRelations.insert(el.id).inserted, let tags = el.tags, isWood(tags),
                  let members = el.members else { continue }
            let outerParts = members.filter { $0.type == "way" && $0.role != "inner" }.compactMap { wayNodes[$0.ref] }
            let innerParts = members.filter { $0.type == "way" && $0.role == "inner" }.compactMap { wayNodes[$0.ref] }
            let outers = assembleRings(outerParts).map(ring).filter { $0.count >= 4 }
            guard !outers.isEmpty else { continue }
            let w = Woodland(outers: outers, inners: assembleRings(innerParts).map(ring).filter { $0.count >= 4 },
                             evergreen: Foliage.evergreenShare(tags)) // FR8-L
            if crop.map({ $0.intersects(w.bbox) }) ?? true { woodlands.append(w) }
        }
        return OsmData(nodes: nodes, buildings: buildings, trees: trees, highways: highways, woodlands: woodlands,
                       crossingNodes: crossingNodes, barriers: barriers)
    }

    @inline(__always) static func nonZero(_ d: Double?) -> Double? {
        guard let d, d != 0 else { return nil }
        return d
    }
}
