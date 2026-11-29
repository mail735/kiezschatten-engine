import Foundation

/// Geografische Koordinate in Grad (WGS84).
public struct Coordinate: Sendable, Hashable, Codable {
    public var lat: Double
    public var lon: Double
    public init(lat: Double, lon: Double) {
        self.lat = lat
        self.lon = lon
    }
}

/// Punkt bzw. Vektor in Metern (x = Ost, y = Nord).
public struct Vec2: Sendable, Hashable {
    public var x: Double
    public var y: Double
    public init(_ x: Double, _ y: Double) {
        self.x = x
        self.y = y
    }

    public static let zero = Vec2(0, 0)
    @inline(__always) public static func + (a: Vec2, b: Vec2) -> Vec2 { Vec2(a.x + b.x, a.y + b.y) }
    @inline(__always) public static func - (a: Vec2, b: Vec2) -> Vec2 { Vec2(a.x - b.x, a.y - b.y) }
    @inline(__always) public static func * (a: Vec2, s: Double) -> Vec2 { Vec2(a.x * s, a.y * s) }
    @inline(__always) public func dot(_ o: Vec2) -> Double { x * o.x + y * o.y }
    @inline(__always) public func cross(_ o: Vec2) -> Double { x * o.y - y * o.x }
    @inline(__always) public var length: Double { (x * x + y * y).squareRoot() }
    @inline(__always) public func distance(to o: Vec2) -> Double { (self - o).length }
}

/// Achsenparalleles Rechteck in Metern.
public struct Rect: Sendable, Hashable {
    public var minX, minY, maxX, maxY: Double
    public init(minX: Double, minY: Double, maxX: Double, maxY: Double) {
        self.minX = minX; self.minY = minY; self.maxX = maxX; self.maxY = maxY
    }
    public init(points: [Vec2]) {
        var r = Rect(minX: .infinity, minY: .infinity, maxX: -.infinity, maxY: -.infinity)
        for p in points {
            r.minX = min(r.minX, p.x); r.maxX = max(r.maxX, p.x)
            r.minY = min(r.minY, p.y); r.maxY = max(r.maxY, p.y)
        }
        self = r
    }
    @inline(__always) public func intersects(_ o: Rect) -> Bool {
        minX <= o.maxX && o.minX <= maxX && minY <= o.maxY && o.minY <= maxY
    }
    @inline(__always) public func contains(_ p: Vec2) -> Bool {
        p.x >= minX && p.x <= maxX && p.y >= minY && p.y <= maxY
    }
    public func expanded(by d: Double) -> Rect {
        Rect(minX: minX - d, minY: minY - d, maxX: maxX + d, maxY: maxY + d)
    }
    public var width: Double { maxX - minX }
    public var height: Double { maxY - minY }
}

/// Geografisches Rechteck (Süd, West, Nord, Ost).
public struct GeoBox: Sendable, Hashable, Codable {
    public var south, west, north, east: Double
    public init(south: Double, west: Double, north: Double, east: Double) {
        self.south = south; self.west = west; self.north = north; self.east = east
    }
    public var center: Coordinate { Coordinate(lat: (south + north) / 2, lon: (west + east) / 2) }
    public func contains(_ c: Coordinate) -> Bool {
        c.lat >= south && c.lat <= north && c.lon >= west && c.lon <= east
    }
    public func contains(_ b: GeoBox) -> Bool {
        b.south >= south && b.north <= north && b.west >= west && b.east <= east
    }

    /// Rechteck um zwei Punkte mit Puffer in Metern.
    public static func around(_ a: Coordinate, _ b: Coordinate, bufferMeters: Double) -> GeoBox {
        let midLat = (a.lat + b.lat) / 2
        let dLat = bufferMeters / LocalProjection.metersPerDegreeLat(at: midLat)
        let dLon = bufferMeters / LocalProjection.metersPerDegreeLon(at: midLat)
        return GeoBox(south: min(a.lat, b.lat) - dLat, west: min(a.lon, b.lon) - dLon,
                      north: max(a.lat, b.lat) + dLat, east: max(a.lon, b.lon) + dLon)
    }

    /// Breite (Ost-West) und Höhe (Nord-Süd) in Metern.
    public var sizeMeters: (width: Double, height: Double) {
        let mid = (south + north) / 2
        return ((east - west) * LocalProjection.metersPerDegreeLon(at: mid),
                (north - south) * LocalProjection.metersPerDegreeLat(at: mid))
    }
}

/// Lokale äquirektanguläre Projektion um einen Mittelpunkt (WGS84-Krümmungsradien).
/// Auf wenigen Kilometern ist der Längenfehler kleiner als 0,1 %.
public struct LocalProjection: Sendable {
    public let origin: Coordinate
    public let mLat: Double
    public let mLon: Double

    public init(origin: Coordinate) {
        self.origin = origin
        mLat = LocalProjection.metersPerDegreeLat(at: origin.lat)
        mLon = LocalProjection.metersPerDegreeLon(at: origin.lat)
    }

    static let a = 6_378_137.0
    static let e2 = 0.006_694_379_990_14

    public static func metersPerDegreeLat(at lat: Double) -> Double {
        let s = sin(lat * .pi / 180)
        let m = a * (1 - e2) / pow(1 - e2 * s * s, 1.5)
        return m * .pi / 180
    }

    public static func metersPerDegreeLon(at lat: Double) -> Double {
        let phi = lat * .pi / 180
        let s = sin(phi)
        let n = a / (1 - e2 * s * s).squareRoot()
        return n * cos(phi) * .pi / 180
    }

    @inline(__always) public func project(_ c: Coordinate) -> Vec2 {
        Vec2((c.lon - origin.lon) * mLon, (c.lat - origin.lat) * mLat)
    }

    @inline(__always) public func project(lat: Double, lon: Double) -> Vec2 {
        Vec2((lon - origin.lon) * mLon, (lat - origin.lat) * mLat)
    }

    @inline(__always) public func unproject(_ p: Vec2) -> Coordinate {
        Coordinate(lat: origin.lat + p.y / mLat, lon: origin.lon + p.x / mLon)
    }
}

/// Kleine Geometrie-Helfer ohne Polygon-Bibliothek.
public enum Geometry {
    /// Gerade/ungerade-Regel. `ring` darf geschlossen (erster = letzter Punkt) sein.
    public static func pointInPolygon(_ p: Vec2, _ ring: [Vec2]) -> Bool {
        var inside = false
        var j = ring.count - 1
        for i in 0..<ring.count {
            let a = ring[i], b = ring[j]
            if (a.y > p.y) != (b.y > p.y) {
                let xCross = (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x
                if p.x < xCross { inside.toggle() }
            }
            j = i
        }
        return inside
    }

    /// Schneiden sich die Strecken [p1,p2] und [q1,q2] (Berührung zählt)?
    @inline(__always)
    public static func segmentsIntersect(_ p1: Vec2, _ p2: Vec2, _ q1: Vec2, _ q2: Vec2) -> Bool {
        let d1 = orient(q1, q2, p1), d2 = orient(q1, q2, p2)
        let d3 = orient(p1, p2, q1), d4 = orient(p1, p2, q2)
        if ((d1 > 0 && d2 < 0) || (d1 < 0 && d2 > 0)) && ((d3 > 0 && d4 < 0) || (d3 < 0 && d4 > 0)) {
            return true
        }
        if d1 == 0 && onSegment(q1, q2, p1) { return true }
        if d2 == 0 && onSegment(q1, q2, p2) { return true }
        if d3 == 0 && onSegment(p1, p2, q1) { return true }
        if d4 == 0 && onSegment(p1, p2, q2) { return true }
        return false
    }

    @inline(__always) static func orient(_ a: Vec2, _ b: Vec2, _ c: Vec2) -> Double {
        (b - a).cross(c - a)
    }

    @inline(__always) static func onSegment(_ a: Vec2, _ b: Vec2, _ p: Vec2) -> Bool {
        min(a.x, b.x) <= p.x && p.x <= max(a.x, b.x) && min(a.y, b.y) <= p.y && p.y <= max(a.y, b.y)
    }

    /// Trifft die Strecke [p,q] das Polygon (Rand oder Inneres)?
    public static func segmentHitsPolygon(_ p: Vec2, _ q: Vec2, _ ring: [Vec2]) -> Bool {
        if pointInPolygon(p, ring) { return true }
        var j = ring.count - 1
        for i in 0..<ring.count {
            if segmentsIntersect(p, q, ring[j], ring[i]) { return true }
            j = i
        }
        return false
    }

    /// Abstand eines Punktes zur Strecke [a,b].
    @inline(__always)
    public static func distance(_ p: Vec2, toSegment a: Vec2, _ b: Vec2) -> Double {
        let ab = b - a
        let l2 = ab.dot(ab)
        if l2 == 0 { return p.distance(to: a) }
        let t = max(0, min(1, (p - a).dot(ab) / l2))
        return p.distance(to: a + ab * t)
    }

    /// Fußpunkt-Parameter t ∈ [0,1] des Lots von p auf [a,b].
    @inline(__always)
    public static func projectionParameter(_ p: Vec2, onSegment a: Vec2, _ b: Vec2) -> Double {
        let ab = b - a
        let l2 = ab.dot(ab)
        if l2 == 0 { return 0 }
        return max(0, min(1, (p - a).dot(ab) / l2))
    }

    /// Fläche eines Rings (Shoelace, Betrag).
    public static func area(_ ring: [Vec2]) -> Double {
        guard ring.count >= 3 else { return 0 }
        var s = 0.0
        var j = ring.count - 1
        for i in 0..<ring.count {
            s += ring[j].cross(ring[i])
            j = i
        }
        return abs(s) / 2
    }

    /// Echte Querung wie `_proper_cross` im Prototyp: Die Verbindung [a,b] schneidet die
    /// Fahrbahn-Strecke [s1,s2], und der Schnitt liegt mehr als `eps` von beiden Enden entfernt.
    public static func properCross(_ a: Vec2, _ b: Vec2, _ s1: Vec2, _ s2: Vec2, eps: Double = 0.3) -> Bool {
        let r = b - a, s = s2 - s1
        let len = r.length
        guard len > 0 else { return false }
        let denom = r.cross(s)
        let qp = s1 - a
        if abs(denom) < 1e-12 {
            // parallel: nur bei kollinearer Überlappung gibt es einen Schnitt
            if abs(qp.cross(r)) > 1e-9 * max(1, len) { return false }
            let rr = r.dot(r)
            var t0 = qp.dot(r) / rr
            var t1 = (s2 - a).dot(r) / rr
            if t0 > t1 { swap(&t0, &t1) }
            let lo = max(0, t0), hi = min(1, t1)
            if lo > hi { return false }
            return lo * len > eps && (1 - hi) * len > eps
        }
        let t = qp.cross(s) / denom
        let u = qp.cross(r) / denom
        let tol = 1e-9
        guard t >= -tol, t <= 1 + tol, u >= -tol, u <= 1 + tol else { return false }
        let tc = max(0, min(1, t))
        return tc * len > eps && (1 - tc) * len > eps
    }
}
