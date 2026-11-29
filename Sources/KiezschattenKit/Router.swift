import Foundation

/// Was die Route bevorzugen soll.
public enum RoutePreference: String, Sendable, Codable, CaseIterable {
    case shade
    case sun
}

/// Ergebnis einer Route auf dem Graphen.
public struct GraphRoute: Sendable {
    public var nodes: [Int32]
    public var edges: [Int32]
    public var length: Double
    /// Meter in der Sonne (Länge × (1 − Schatten)).
    public var sunMeters: Double
    public var crossings: Double
    public var alpha: Double

    public var shadePercent: Double { length > 0 ? 100 * (1 - sunMeters / length) : 0 }
    public var sunPercent: Double { 100 - shadePercent }

    /// FR7-R: öffentlich, damit Tests Kandidaten für `Router.choose` bauen können.
    public init(nodes: [Int32], edges: [Int32], length: Double, sunMeters: Double, crossings: Double, alpha: Double) {
        self.nodes = nodes; self.edges = edges; self.length = length; self.sunMeters = sunMeters
        self.crossings = crossings; self.alpha = alpha
    }
}

/// Binärer Min-Heap für Dijkstra.
struct MinHeap {
    private var keys: [Double] = []
    private var vals: [Int32] = []
    var isEmpty: Bool { keys.isEmpty }

    mutating func push(_ k: Double, _ v: Int32) {
        keys.append(k); vals.append(v)
        var i = keys.count - 1
        while i > 0 {
            let p = (i - 1) / 2
            if keys[p] <= keys[i] { break }
            keys.swapAt(p, i); vals.swapAt(p, i)
            i = p
        }
    }

    mutating func pop() -> (Double, Int32)? {
        guard let k0 = keys.first else { return nil }
        let v0 = vals[0]
        let lastK = keys.removeLast(), lastV = vals.removeLast()
        if !keys.isEmpty {
            keys[0] = lastK; vals[0] = lastV
            var i = 0
            let n = keys.count
            while true {
                let l = 2 * i + 1, r = l + 1
                var m = i
                if l < n && keys[l] < keys[m] { m = l }
                if r < n && keys[r] < keys[m] { m = r }
                if m == i { break }
                keys.swapAt(m, i); vals.swapAt(m, i)
                i = m
            }
        }
        return (k0, v0)
    }
}

/// Routing auf dem Gehweg-Graphen mit Sonnen-Strafe α (Port von route.py).
public struct Router: Sendable {
    /// Meter-Äquivalent für eine Straßenquerung (Warten, Risiko).
    public static let crossingPenalty = 25.0
    public static let alphas: [Double] = [6, 4, 3, 2, 1.5, 1, 0.5]

    public let graph: SidewalkGraph
    public let shade: [Double]
    /// MARK: FR8-L – Mobilitäts-Profil (Treppen, Aufzüge, steile Wege).
    public var profile: MobilityProfile

    public init(graph: SidewalkGraph, shade: [Double], profile: MobilityProfile = .standard) {
        self.graph = graph
        self.shade = shade
        self.profile = profile
    }

    @inline(__always) func weight(_ e: Int, alpha: Double, prefer: RoutePreference) -> Double {
        let edge = graph.edges[e]
        let s = shade[e]
        let exposure = prefer == .shade ? 1 - s : s
        // MARK: FR8-S – Strafe je Querungs-Art, Seitenwechsel wachsen mit α (alte Graphen: 25 m × crossing)
        // MARK: FR8-L – dazu Treppen/Aufzug/Steigung je Profil (0 bei normalen Kanten)
        return edge.length * (1 + alpha * exposure) + edge.crossingCost(alpha: alpha) + edge.mobilityCost(profile)
    }

    /// Dijkstra mit Binär-Heap. nil, wenn kein Weg existiert.
    public func path(from s: Int32, to t: Int32, alpha: Double, prefer: RoutePreference) -> GraphRoute? {
        let n = graph.nodeCount
        guard Int(s) < n, Int(t) < n else { return nil }
        var dist = [Double](repeating: .infinity, count: n)
        var prevEdge = [Int32](repeating: -1, count: n)
        var done = [Bool](repeating: false, count: n)
        var heap = MinHeap()
        dist[Int(s)] = 0
        heap.push(0, s)
        while let (d, u) = heap.pop() {
            let ui = Int(u)
            if done[ui] { continue }
            done[ui] = true
            if u == t { break }
            let lo = Int(graph.adjStart[ui]), hi = Int(graph.adjStart[ui + 1])
            var k = lo
            while k < hi {
                let e = Int(graph.adjEdges[k])
                k += 1
                let edge = graph.edges[e]
                let v = edge.u == u ? edge.v : edge.u
                let vi = Int(v)
                if done[vi] { continue }
                let nd = d + weight(e, alpha: alpha, prefer: prefer)
                if nd < dist[vi] {
                    dist[vi] = nd
                    prevEdge[vi] = Int32(e)
                    heap.push(nd, v)
                }
            }
        }
        guard dist[Int(t)].isFinite else { return nil }
        var nodes: [Int32] = [t]
        var edges: [Int32] = []
        var cur = t
        while cur != s {
            let e = prevEdge[Int(cur)]
            edges.append(e)
            let edge = graph.edges[Int(e)]
            cur = edge.u == cur ? edge.v : edge.u
            nodes.append(cur)
        }
        nodes.reverse()
        edges.reverse()
        return evaluate(nodes: nodes, edges: edges, alpha: alpha)
    }

    public func evaluate(nodes: [Int32], edges: [Int32], alpha: Double) -> GraphRoute {
        var length = 0.0, sun = 0.0, cross = 0.0
        for e in edges {
            let edge = graph.edges[Int(e)]
            length += edge.length
            sun += edge.length * (1 - shade[Int(e)])
            cross += edge.crossing
        }
        return GraphRoute(nodes: nodes, edges: edges, length: length, sunMeters: sun, crossings: cross, alpha: alpha)
    }

    public func shortest(from s: Int32, to t: Int32) -> GraphRoute? {
        path(from: s, to: t, alpha: 0, prefer: .shade)
    }

    /// Kühlste (bzw. sonnigste) Route mit höchstens `maxDetour` Umweg (0,25 = +25 %).
    /// `alphaScale` (0…1) dämpft α, z. B. bei starker Bewölkung.
    public func preferred(from s: Int32, to t: Int32, maxDetour: Double, prefer: RoutePreference,
                          alphaScale: Double = 1) -> (shortest: GraphRoute, preferred: GraphRoute)? {
        try? preferred(from: s, to: t, maxDetour: maxDetour, prefer: prefer, alphaScale: alphaScale, checkCancel: {})
    }

    /// Wie oben, prüft aber vor jedem α den Abbruch (Befund 6).
    /// FR7-R: rechnet alle α-Stufen und wählt mit `choose` (meister Schatten bzw. meiste Sonne
    /// innerhalb der Umweg-Grenze) statt die erste Stufe zu nehmen, die die Grenze einhält.
    public func preferred(from s: Int32, to t: Int32, maxDetour: Double, prefer: RoutePreference,
                          alphaScale: Double,
                          checkCancel: () throws -> Void) throws -> (shortest: GraphRoute, preferred: GraphRoute)? {
        guard let base = shortest(from: s, to: t) else { return nil }
        if alphaScale <= 0.02 { return (base, base) }
        var candidates: [GraphRoute] = []
        for a in Self.alphas {
            try checkCancel()
            if let r = path(from: s, to: t, alpha: a * alphaScale, prefer: prefer) { candidates.append(r) }
        }
        return (base, Self.choose(base: base, candidates: candidates, maxDetour: maxDetour, prefer: prefer))
    }

    // MARK: FR7-R – Wahl der Route unter allen α-Stufen

    /// Liegen zwei Routen beim Schatten- (bzw. Sonnen-)Anteil höchstens so viele Prozentpunkte
    /// auseinander, gilt die kürzere als besser.
    public static let shareTolerance = 2.0

    /// Wählt unter dem kürzesten Weg und allen Kandidaten, die höchstens `maxDetour` Umweg haben:
    /// 1. den größten Anteil Schatten (Modus Schatten) bzw. Sonne (Modus Sonne) bestimmen,
    /// 2. unter allen Routen, die davon höchstens `tolerance` Punkte entfernt sind, die kürzeste nehmen
    ///    (bei gleicher Länge die mit mehr Anteil).
    /// Der kürzeste Weg ist immer Kandidat; das Ergebnis hält die Umweg-Grenze also immer ein.
    public static func choose(base: GraphRoute, candidates: [GraphRoute], maxDetour: Double,
                              prefer: RoutePreference, tolerance: Double = shareTolerance) -> GraphRoute {
        let limit = base.length * (1 + maxDetour)
        let valid = [base] + candidates.filter { $0.length <= limit }
        func share(_ r: GraphRoute) -> Double { prefer == .shade ? r.shadePercent : r.sunPercent }
        let best = valid.map(share).max() ?? share(base)
        var pick = base
        var found = false
        for r in valid where share(r) >= best - tolerance - 1e-9 {
            if !found || r.length < pick.length - 1e-6
                || (abs(r.length - pick.length) <= 1e-6 && share(r) > share(pick)) {
                pick = r
                found = true
            }
        }
        return pick
    }
}

// MARK: FR8-C – Route über ein Zwischenziel (zwei Teilrouten verketten)

extension GraphRoute {
    /// Hängt `next` an (Ende dieser Route = Anfang von `next`). nil, wenn die Enden nicht passen.
    /// α der verketteten Route = α der längeren Teilroute (nur zur Anzeige/Diagnose).
    public func joined(with next: GraphRoute) -> GraphRoute? {
        guard let last = nodes.last, let first = next.nodes.first, last == first else { return nil }
        return GraphRoute(nodes: nodes + next.nodes.dropFirst(), edges: edges + next.edges,
                          length: length + next.length, sunMeters: sunMeters + next.sunMeters,
                          crossings: crossings + next.crossings,
                          alpha: length >= next.length ? alpha : next.alpha)
    }
}

extension Router {
    /// Kürzeste und bevorzugte Route von `s` über `via` nach `t`. Jede Teilroute wird für sich mit
    /// `preferred` gewählt (Umweg-Grenze je Teilstück); danach verkettet. nil, wenn ein Teil fehlt.
    public func preferred(from s: Int32, via v: Int32, to t: Int32, maxDetour: Double, prefer: RoutePreference,
                          alphaScale: Double = 1,
                          checkCancel: () throws -> Void = {}) throws -> (shortest: GraphRoute, preferred: GraphRoute)? {
        guard let a = try preferred(from: s, to: v, maxDetour: maxDetour, prefer: prefer, alphaScale: alphaScale,
                                    checkCancel: checkCancel),
              let b = try preferred(from: v, to: t, maxDetour: maxDetour, prefer: prefer, alphaScale: alphaScale,
                                    checkCancel: checkCancel),
              let short = a.shortest.joined(with: b.shortest),
              let pref = a.preferred.joined(with: b.preferred) else { return nil }
        return (short, pref)
    }

    /// Umweg in Metern durch das Zwischenziel: kürzester Weg über `via` minus kürzester direkter Weg.
    public func detour(from s: Int32, via v: Int32, to t: Int32) -> Double? {
        guard let direct = shortest(from: s, to: t), let a = shortest(from: s, to: v),
              let b = shortest(from: v, to: t) else { return nil }
        return max(0, a.length + b.length - direct.length)
    }
}
