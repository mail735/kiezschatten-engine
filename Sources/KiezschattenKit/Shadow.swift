import Foundation

/// Gleichmäßiges Raster als räumlicher Index (flache Arrays, schnell und Sendable).
public struct GridIndex: Sendable {
    public let bounds: Rect
    public let cell: Double
    public let nx: Int
    public let ny: Int
    let cellStart: [Int32]
    let items: [Int32]

    /// `boxes[i]` ist das Hüllrechteck von Objekt i.
    public init(boxes: [Rect], cell: Double = 32) {
        self.cell = cell
        var b = Rect(minX: .infinity, minY: .infinity, maxX: -.infinity, maxY: -.infinity)
        for r in boxes {
            b.minX = min(b.minX, r.minX); b.minY = min(b.minY, r.minY)
            b.maxX = max(b.maxX, r.maxX); b.maxY = max(b.maxY, r.maxY)
        }
        if boxes.isEmpty { b = Rect(minX: 0, minY: 0, maxX: 1, maxY: 1) }
        bounds = b
        let nx = max(1, Int(((b.maxX - b.minX) / cell).rounded(.up)) + 1)
        let ny = max(1, Int(((b.maxY - b.minY) / cell).rounded(.up)) + 1)
        self.nx = nx
        self.ny = ny
        var counts = [Int32](repeating: 0, count: nx * ny + 1)
        @inline(__always) func range(_ r: Rect) -> (Int, Int, Int, Int) {
            let x0 = max(0, min(nx - 1, Int((r.minX - b.minX) / cell)))
            let x1 = max(0, min(nx - 1, Int((r.maxX - b.minX) / cell)))
            let y0 = max(0, min(ny - 1, Int((r.minY - b.minY) / cell)))
            let y1 = max(0, min(ny - 1, Int((r.maxY - b.minY) / cell)))
            return (x0, x1, y0, y1)
        }
        for r in boxes {
            let (x0, x1, y0, y1) = range(r)
            for y in y0...y1 { for x in x0...x1 { counts[y * nx + x + 1] += 1 } }
        }
        for i in 0..<(nx * ny) { counts[i + 1] += counts[i] }
        var fill = counts
        var list = [Int32](repeating: 0, count: Int(counts[nx * ny]))
        for (k, r) in boxes.enumerated() {
            let (x0, x1, y0, y1) = range(r)
            for y in y0...y1 {
                for x in x0...x1 {
                    let c = y * nx + x
                    list[Int(fill[c])] = Int32(k)
                    fill[c] += 1
                }
            }
        }
        cellStart = counts
        items = list
    }

    @inline(__always) func cellIndex(_ p: Vec2) -> (Int, Int)? {
        let cx = Int(((p.x - bounds.minX) / cell).rounded(.down))
        let cy = Int(((p.y - bounds.minY) / cell).rounded(.down))
        guard cx >= 0, cy >= 0, cx < nx, cy < ny else { return nil }
        return (cx, cy)
    }

    /// Ruft `body` für alle Objekte der Zelle von p auf; `true` bricht ab.
    @inline(__always) func forEach(at p: Vec2, _ body: (Int) -> Bool) -> Bool {
        guard let (cx, cy) = cellIndex(p) else { return false }
        return forEach(cell: cx, cy, body)
    }

    @inline(__always) func forEach(cell cx: Int, _ cy: Int, _ body: (Int) -> Bool) -> Bool {
        let c = cy * nx + cx
        var i = Int(cellStart[c])
        let end = Int(cellStart[c + 1])
        while i < end {
            if body(Int(items[i])) { return true }
            i += 1
        }
        return false
    }

    /// Läuft alle Zellen ab, die die Strecke [p, p + dir·length] berührt (Amanatides-Woo).
    func traverse(from p: Vec2, dir: Vec2, length: Double, _ body: (Int) -> Bool) -> Bool {
        // Strecke auf das Raster zuschneiden (Liang-Barsky)
        var t0 = 0.0, t1 = length
        let gb = Rect(minX: bounds.minX, minY: bounds.minY,
                      maxX: bounds.minX + Double(nx) * cell, maxY: bounds.minY + Double(ny) * cell)
        for (pd, q0, lo, hi) in [(dir.x, p.x, gb.minX, gb.maxX), (dir.y, p.y, gb.minY, gb.maxY)] {
            if abs(pd) < 1e-15 {
                if q0 < lo || q0 > hi { return false }
            } else {
                var ta = (lo - q0) / pd, tb = (hi - q0) / pd
                if ta > tb { swap(&ta, &tb) }
                t0 = max(t0, ta); t1 = min(t1, tb)
                if t0 > t1 { return false }
            }
        }
        let start = p + dir * (t0 + 1e-9)
        var cx = max(0, min(nx - 1, Int(((start.x - bounds.minX) / cell).rounded(.down))))
        var cy = max(0, min(ny - 1, Int(((start.y - bounds.minY) / cell).rounded(.down))))
        let stepX = dir.x > 0 ? 1 : -1
        let stepY = dir.y > 0 ? 1 : -1
        let nextBX = bounds.minX + Double(cx + (stepX > 0 ? 1 : 0)) * cell
        let nextBY = bounds.minY + Double(cy + (stepY > 0 ? 1 : 0)) * cell
        var tMaxX = abs(dir.x) < 1e-15 ? Double.infinity : t0 + (nextBX - start.x) / dir.x
        var tMaxY = abs(dir.y) < 1e-15 ? Double.infinity : t0 + (nextBY - start.y) / dir.y
        let tDeltaX = abs(dir.x) < 1e-15 ? Double.infinity : cell / abs(dir.x)
        let tDeltaY = abs(dir.y) < 1e-15 ? Double.infinity : cell / abs(dir.y)
        while true {
            if forEach(cell: cx, cy, body) { return true }
            if tMaxX < tMaxY {
                if tMaxX > t1 { return false }
                cx += stepX; tMaxX += tDeltaX
            } else {
                if tMaxY > t1 { return false }
                cy += stepY; tMaxY += tDeltaY
            }
            if cx < 0 || cy < 0 || cx >= nx || cy >= ny { return false }
        }
    }
}

/// Raster-Index der Gebäude.
public struct BuildingIndex: Sendable {
    public let buildings: [Building]
    public let grid: GridIndex
    public let maxHeight: Double

    public init(buildings: [Building]) {
        self.buildings = buildings
        grid = GridIndex(boxes: buildings.map(\.bbox))
        maxHeight = buildings.map(\.height).max() ?? 0
    }

    /// Liegt p in einem Gebäude über 3,5 m (für Wege ohne Himmel)?
    public func containsInTallBuilding(_ p: Vec2) -> Bool {
        grid.forEach(at: p) { i in
            let b = buildings[i]
            return b.height > 3.5 && b.bbox.contains(p) && Geometry.pointInPolygon(p, b.ring)
        }
    }
}

/// Schattentest ohne Polygon-Bibliothek. Ein Punkt p liegt im Schatten eines Gebäudes der
/// Höhe h, wenn die Strecke von p Richtung Sonne mit Länge min(h / tan(Höhe), 300 m) den
/// Grundriss trifft – das ist genau die Fläche „Grundriss verschoben entlang des
/// Schattenvektors“ des Prototyps. Bäume: Kreis-Krone (Radius r), Schatten wie im Prototyp
/// als konvexe Hülle zweier Kreise bei 45 % und 90 % der Baumhöhe (= Kapsel), Faktor 0,7.
public struct ShadowCaster: Sendable {
    public static let treeShadeFactor = 0.7
    public static let maxShadowLength = 300.0
    public static let sampleSpacing = 4.0

    public let index: BuildingIndex
    public let trees: [Tree]
    public let woodlands: [Woodland]
    let woodGrid: GridIndex

    public init(index: BuildingIndex, trees: [Tree], woodlands: [Woodland] = []) {
        self.index = index
        self.trees = trees
        self.woodlands = woodlands
        woodGrid = GridIndex(boxes: woodlands.map(\.bbox), cell: 64)
    }

    /// Vorberechneter Zustand für einen Sonnenstand.
    public struct Frame: Sendable {
        let sun: SunPosition
        let u: Vec2
        let lengths: [Double]
        let maxLength: Double
        /// (Mitte unten, Mitte oben, Kronenradius, Schattenwert) – FR8-L: Schattenwert nach Laub.
        let capsules: [(Vec2, Vec2, Double, Double)]
        let treeGrid: GridIndex
        /// FR8-L: Schattenwert je Waldfläche.
        let woodShade: [Double]
        /// FR8-L: Laub-Anteil 0…1 (1 = volle Krone) dieses Zeitpunkts.
        public let leaf: Double
    }

    /// `date`: Zeitpunkt für das Laub (FR8-L). nil = volle Krone (Verhalten bis FR8, z. B. Gegenprobe Hamburg).
    public func frame(for sun: SunPosition, date: Date? = nil) -> Frame {
        let u = sun.towardsSun
        let lengths = index.buildings.map { sun.shadowLength(height: $0.height, maxLength: Self.maxShadowLength) ?? 0 }
        let maxL = lengths.max() ?? 0
        let leaf = date.map { Foliage.leafFraction($0) } ?? 1
        var caps: [(Vec2, Vec2, Double, Double)] = []
        var boxes: [Rect] = []
        caps.reserveCapacity(trees.count)
        for t in trees {
            guard let low = sun.shadowVector(height: t.height * 0.45, maxLength: Self.maxShadowLength),
                  let high = sun.shadowVector(height: t.height * 0.9, maxLength: Self.maxShadowLength) else { continue }
            let c1 = t.position + low, c2 = t.position + high
            caps.append((c1, c2, t.crownRadius, Foliage.treeShade(leaf: leaf, evergreen: t.evergreen)))
            boxes.append(Rect(points: [c1, c2]).expanded(by: t.crownRadius))
        }
        return Frame(sun: sun, u: u, lengths: lengths, maxLength: maxL, capsules: caps,
                     treeGrid: GridIndex(boxes: boxes, cell: 24),
                     woodShade: woodlands.map { Foliage.woodShade(leaf: leaf, evergreen: $0.evergreen) }, leaf: leaf)
    }

    /// Schattenwert eines Punktes: 1 = Gebäudeschatten, bis 0,7 = Baumschatten (FR8-L: nach Laub), 0 = Sonne.
    public func shade(at p: Vec2, frame f: Frame, stamps: inout [UInt32], stamp: UInt32) -> Double {
        if !f.sun.isUp { return 1 }
        let hitBuilding = index.grid.traverse(from: p, dir: f.u, length: f.maxLength) { i in
            if stamps[i] == stamp { return false }
            stamps[i] = stamp
            let l = f.lengths[i]
            let b = index.buildings[i]
            let q = p + f.u * l
            let segBox = Rect(minX: min(p.x, q.x), minY: min(p.y, q.y), maxX: max(p.x, q.x), maxY: max(p.y, q.y))
            guard segBox.intersects(b.bbox) else { return false }
            return Geometry.segmentHitsPolygon(p, q, b.ring)
        }
        if hitBuilding { return 1 }
        // FR8-L: stärkster Baumschatten am Punkt (Nadelbaum im Winter schlägt kahlen Laubbaum)
        var best = 0.0
        _ = f.treeGrid.forEach(at: p) { i in
            let (c1, c2, r, v) = f.capsules[i]
            if v > best, Geometry.distance(p, toSegment: c1, c2) <= r { best = v }
            return best >= Self.treeShadeFactor
        }
        if best >= Self.treeShadeFactor { return best }
        if !woodlands.isEmpty {
            _ = woodGrid.forEach(at: p) { i in
                if f.woodShade[i] > best, woodlands[i].contains(p) { best = f.woodShade[i] }
                return best >= Self.treeShadeFactor
            }
        }
        return best
    }

    /// Schattenanteil 0…1 einer Strecke (Abtastung alle ~4 m, Mittelpunkte der Teilstücke).
    public func shadeFraction(_ a: Vec2, _ b: Vec2, frame f: Frame, stamps: inout [UInt32], stamp: inout UInt32) -> Double {
        if !f.sun.isUp { return 1 }
        let len = a.distance(to: b)
        let n = max(1, Int((len / Self.sampleSpacing).rounded(.up)))
        var sum = 0.0
        for k in 0..<n {
            let t = (Double(k) + 0.5) / Double(n)
            stamp &+= 1
            if stamp == 0 { // Überlauf: Stempel zurücksetzen
                for i in stamps.indices { stamps[i] = 0 }
                stamp = 1
            }
            sum += shade(at: a + (b - a) * t, frame: f, stamps: &stamps, stamp: stamp)
        }
        return sum / Double(n)
    }

    /// Schattenanteil jeder Kante des Graphen. Parallel auf allen Kernen.
    /// `date` (FR8-L): Zeitpunkt für das Laub; nil = volle Krone.
    public func edgeShade(_ graph: SidewalkGraph, sun: SunPosition, date: Date? = nil) -> [Double] {
        let count = graph.edges.count
        if !sun.isUp { return [Double](repeating: 1, count: count) }
        let f = frame(for: sun, date: date)
        var result = [Double](repeating: 0, count: count)
        let chunks = max(1, min(count / 256, ProcessInfo.processInfo.activeProcessorCount * 4))
        let buildingCount = index.buildings.count
        result.withUnsafeMutableBufferPointer { buf in
            nonisolated(unsafe) let out = buf
            DispatchQueue.concurrentPerform(iterations: chunks) { c in
                let lo = count * c / chunks, hi = count * (c + 1) / chunks
                var stamps = [UInt32](repeating: 0, count: buildingCount)
                var stamp: UInt32 = 0
                for i in lo..<hi {
                    let e = graph.edges[i]
                    out[i] = e.roofed ? 1 : shadeFraction(e.a, e.b, frame: f, stamps: &stamps, stamp: &stamp)
                }
            }
        }
        return result
    }
}

// MARK: FR8-L – Laub nach Jahreszeit
//
// Befund: Jeder Baum warf das ganze Jahr 70 % Schatten. Im Winter
// (Store-Start Dezember) sind Münchens Straßenbäume aber kahl – der Sonne-Modus mied gerade die sonnigen Alleen.
//
// Laub-Anteil L(Tag) für München, stückweise linear (Tag im Jahr, Zeitzone Europe/Berlin):
// - bis 5. April: kahl (L = 0). Blattentfaltung Rosskastanie/Ahorn/Linde ab Mitte April,
//   Stieleiche (DWD-Leitphase „Vollfrühling“) Ende April.
// - 5. April → 15. Mai: L steigt 0 → 1 (Krone ab Mitte Mai dicht).
// - 1. Oktober → 14. November: L fällt 1 → 0. Blattverfärbung ab Anfang/Mitte Oktober,
//   Blattfall Stieleiche (DWD-Leitphase „Winter“) im Mittel am 7. November; Linde/Ahorn/Kastanie früher.
// - danach kahl.
// Schattenwert eines Laubbaums: kahl 0,25 … volle Krone 0,7 (bisheriger Wert). Kahle Kronen lassen nach
// Messungen an Einzelbäumen (Heisler 1986, J. Climate Appl. Meteor. 25) etwa 50–80 % des Sonnenlichts
// durch; 0,25 liegt bewusst am unteren Rand, weil die Krone als volle Kapsel gerechnet wird.
// Laubwald kahl 0,35 (viele Stämme und Äste hintereinander). Nadel-/immergrüne Bäume (leaf_type=needleleaved,
// leaf_cycle=evergreen) ganzjährig 0,7; gemischt (leaf_type=mixed, semi_*) zur Hälfte.

public enum Foliage {
    /// Schattenwert eines kahlen Laubbaums.
    public static let bareTreeShade = 0.25
    /// Schattenwert eines kahlen Laubwalds.
    public static let bareWoodShade = 0.35
    /// Tag im Jahr: Laubaustrieb beginnt (5. April), Krone voll (15. Mai), Laubfall beginnt (1. Oktober),
    /// kahl (14. November). In Schaltjahren verschiebt sich das um einen Tag – unerheblich.
    public static let budBreakDay = 95.0, fullLeafDay = 135.0, fallStartDay = 274.0, bareDay = 318.0
    /// Tags, die Packer und Overpass-Daten für das Laub behalten.
    public static let packTags: Set<String> = ["leaf_type", "leaf_cycle"]

    static let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/Berlin") ?? .current
        return c
    }()

    /// Laub-Anteil 0 (kahl) … 1 (volle Krone) an einem Tag im Jahr (1 = 1. Januar).
    public static func leafFraction(dayOfYear d: Double) -> Double {
        if d <= budBreakDay || d >= bareDay { return 0 }
        if d < fullLeafDay { return (d - budBreakDay) / (fullLeafDay - budBreakDay) }
        if d <= fallStartDay { return 1 }
        return (bareDay - d) / (bareDay - fallStartDay)
    }

    /// Laub-Anteil zum Zeitpunkt (Tag im Jahr in München).
    public static func leafFraction(_ date: Date) -> Double {
        leafFraction(dayOfYear: Double(calendar.ordinality(of: .day, in: .year, for: date) ?? 180))
    }

    /// Schattenwert eines Einzelbaums bei Laub-Anteil `leaf` und immergrünem Anteil `evergreen`.
    @inline(__always) public static func treeShade(leaf: Double, evergreen: Double) -> Double {
        let deciduous = bareTreeShade + (ShadowCaster.treeShadeFactor - bareTreeShade) * leaf
        return evergreen * ShadowCaster.treeShadeFactor + (1 - evergreen) * deciduous
    }

    /// Schattenwert einer Waldfläche.
    @inline(__always) public static func woodShade(leaf: Double, evergreen: Double) -> Double {
        let deciduous = bareWoodShade + (ShadowCaster.treeShadeFactor - bareWoodShade) * leaf
        return evergreen * ShadowCaster.treeShadeFactor + (1 - evergreen) * deciduous
    }

    /// Immergrüner Anteil aus OSM-Tags: leaf_cycle hat Vorrang (Lärche: needleleaved + deciduous = Laub),
    /// sonst leaf_type. Ohne Angabe: Laubbaum (in Münchens Straßen der Normalfall).
    public static func evergreenShare(_ tags: [String: String]) -> Double {
        switch tags["leaf_cycle"] {
        case "evergreen": return 1
        case "deciduous": return 0
        case "semi_evergreen", "semi_deciduous", "mixed": return 0.5
        default: break
        }
        switch tags["leaf_type"] {
        case "needleleaved": return 1
        case "mixed": return 0.5
        default: return 0
        }
    }
}
