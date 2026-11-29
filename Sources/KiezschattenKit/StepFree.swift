import Foundation

// MARK: FR8-L – Treppen, Aufzüge, Steigung und das Profil „ohne Stufen“
//
// Befund: highway=steps war ein normaler Fußweg. Mit den sicheren
// Querungen (FR8-S) sind Unter- und Überführungen die billigste Querung – oft über Treppen. Für Rollstuhl,
// Rollator und Kinderwagen ist das eine Sackgasse oder Sturzgefahr.
//
// Graph (nur bei `CrossingRules.safe`; `.legacy` bleibt exakt wie vorher):
// - highway=steps → `StepKind.steps`, mit ramp:wheelchair=yes / wheelchair=yes → `.stepsWheelchair`,
//   mit ramp=yes / ramp:stroller=yes (Schiene, Art unklar) → `.stepsRamp`. Rolltreppen (conveying=*) sind Treppen.
// - highway=elevator als Weg wird (statt ausgeschlossen) eine Kante `.elevator` (Wartezeit).
// - wheelchair=no an anderen Wegen → `.noWheelchair`.
// - incline=…% → `GraphEdge.incline` (Betrag in Prozent; up/down ohne Zahl = unbekannt).
//
// Kosten (Meter-Äquivalent je ganzer Treppe/Aufzug, auf die Kanten nach Länge verteilt):
//
// | Art               | Standard | ohne Stufen |
// |-------------------|----------|-------------|
// | Treppe            | 15 m     | 2000 m (Notlösung, nie ganz gesperrt – sonst Inseln ohne Weg) |
// | Treppe + Schiene  | 15 m     | 400 m       |
// | Treppe + Rampe ♿ | 15 m     | 30 m        |
// | Aufzug            | 30 m     | 30 m        |
// | wheelchair=no     | 0        | 400 m       |
// | Steigung ≥ 6 %    | 0        | + 1 × Länge |
// | Steigung ≥ 12 %   | 0        | + 4 × Länge |
//
// Standard 15 m je Treppe: Treppen kosten Kraft und Zeit (Valhalla rechnet für Fußgänger 30 s je Treppe,
// das wären ca. 40 m). 15 m kippt nur fast gleich lange Wege zugunsten des stufenlosen, ändert sonst nichts.
// 6 %: Höchstwert für Rampen nach DIN 18040-1; 12 %: kaum noch mit Rollstuhl/Rollator zu schaffen.

/// Wer ist unterwegs? Steuert, wie Treppen und steile Wege kosten.
public enum MobilityProfile: String, Sendable, Codable, CaseIterable {
    /// Wie bisher (Treppen mit kleiner Zusatzstrafe).
    case standard
    /// „Ohne Stufen“: Rollstuhl, Rollator, Kinderwagen. Treppen nur als Notlösung.
    case stepFree
}

/// Art einer Kante in Bezug auf Stufen.
public enum StepKind: UInt8, Sendable, Codable {
    case none = 0
    /// Treppe (auch Rolltreppe), ohne stufenlose Rampe.
    case steps
    /// Treppe mit Rampe/Schiene, ob Rollstuhl geht, ist unklar (ramp=yes, ramp:stroller=yes).
    case stepsRamp
    /// Treppe mit Rollstuhl-Rampe (ramp:wheelchair=yes, wheelchair=yes).
    case stepsWheelchair
    /// Aufzug (highway=elevator als Weg).
    case elevator
    /// Weg ausdrücklich nicht für Rollstühle (wheelchair=no).
    case noWheelchair

    /// Ist das eine Treppe (für Ansage und Zählung)?
    public var isStairs: Bool { self == .steps || self == .stepsRamp || self == .stepsWheelchair }

    /// Meter-Äquivalent je ganzer Treppe/Aufzug im Standard-Profil.
    public var standardPenalty: Double {
        switch self {
        case .steps, .stepsRamp, .stepsWheelchair: return StepFree.standardStepPenalty
        case .elevator: return StepFree.elevatorPenalty
        case .none, .noWheelchair: return 0
        }
    }

    /// Meter-Äquivalent im Profil „ohne Stufen“.
    public var stepFreePenalty: Double {
        switch self {
        case .none: return 0
        case .steps: return StepFree.blockedPenalty
        case .stepsRamp, .noWheelchair: return StepFree.unclearPenalty
        case .stepsWheelchair: return 30
        case .elevator: return StepFree.elevatorPenalty
        }
    }

    /// Geht das im Profil „ohne Stufen“ (ohne Notlösung)?
    public var isStepFree: Bool { self == .none || self == .stepsWheelchair || self == .elevator }
}

public enum StepFree {
    public static let standardStepPenalty = 15.0
    public static let elevatorPenalty = 30.0
    public static let blockedPenalty = 2000.0
    public static let unclearPenalty = 400.0
    /// Steigung in Prozent: ab hier kostet sie im Profil „ohne Stufen“ extra.
    public static let moderateIncline = 6.0
    public static let steepIncline = 12.0

    /// Tags, die der Packer an Wegen zusätzlich behält.
    public static let packWayTags: Set<String> = ["incline", "step_count", "ramp", "ramp:wheelchair", "ramp:stroller",
                                                  "wheelchair", "conveying"]

    /// Stufen-Art eines Wegs aus seinen Tags.
    public static func classify(_ tags: [String: String]) -> StepKind {
        let hw = tags["highway"] ?? ""
        if hw == "elevator" { return .elevator }
        if hw == "steps" {
            if tags["ramp:wheelchair"] == "yes" || tags["wheelchair"] == "yes" { return .stepsWheelchair }
            if tags["ramp"] == "yes" || tags["ramp:stroller"] == "yes" { return .stepsRamp }
            return .steps
        }
        if tags["wheelchair"] == "no" { return .noWheelchair }
        return .none
    }

    /// Betrag der Steigung in Prozent (0 = eben oder unbekannt). „steep“ zählt als 12 %, „very_steep“ als 20 %.
    public static func incline(_ tags: [String: String]) -> Double {
        guard let raw = tags["incline"]?.trimmingCharacters(in: .whitespaces).lowercased(), !raw.isEmpty else { return 0 }
        switch raw {
        case "steep": return steepIncline
        case "very_steep": return 20
        case "up", "down", "yes", "no", "0": return 0
        default: break
        }
        if raw.hasSuffix("°") {
            guard let deg = Double(raw.dropLast().replacingOccurrences(of: ",", with: ".")) else { return 0 }
            return abs(tan(deg * .pi / 180) * 100)
        }
        let s = raw.replacingOccurrences(of: "%", with: "").replacingOccurrences(of: ",", with: ".")
            .trimmingCharacters(in: .whitespaces)
        guard let v = Double(s), v.isFinite else { return 0 }
        return min(abs(v), 100)
    }

    /// Stufenzahl (step_count), nil ohne Angabe.
    public static func stepCount(_ tags: [String: String]) -> Int? {
        guard let s = tags["step_count"], let n = Int(s.trimmingCharacters(in: .whitespaces)), n > 0, n < 2000 else { return nil }
        return n
    }

    /// Hat dieser Weg etwas, das für Stufen/Steigung zählt?
    static func isRelevant(_ kind: StepKind, incline: Double) -> Bool { kind != .none || incline > 0 }
}

extension GraphEdge {
    /// MARK: FR8-L – Zusatzkosten für Treppe, Aufzug, Steigung im Profil (0 bei normalen Kanten).
    @inline(__always) public func mobilityCost(_ profile: MobilityProfile) -> Double {
        if stepKind == .none && incline < StepFree.moderateIncline { return 0 }
        switch profile {
        case .standard:
            return stepKind.standardPenalty * stepShare
        case .stepFree:
            var c = stepKind.stepFreePenalty * stepShare
            if incline >= StepFree.steepIncline { c += 4 * length }
            else if incline >= StepFree.moderateIncline { c += length }
            return c
        }
    }
}

// MARK: Treppen entlang einer Route (Daten für Ansage und Hinweis; die Oberfläche liegt in der App)

/// Eine Treppe (oder ein Aufzug, steiles Stück) auf der Route.
public struct RouteStairs: Sendable, Hashable {
    /// Meter ab Start.
    public var distanceAlong: Double
    public var coordinate: Coordinate
    public var kind: StepKind
    /// Stufenzahl, falls bekannt.
    public var stepCount: Int?
    /// Länge des Stücks in Metern.
    public var length: Double

    public init(distanceAlong: Double, coordinate: Coordinate, kind: StepKind, stepCount: Int?, length: Double) {
        self.distanceAlong = distanceAlong; self.coordinate = coordinate; self.kind = kind
        self.stepCount = stepCount; self.length = length
    }
}

/// Auswertung einer Route nach Stufen.
public struct StepReport: Sendable, Equatable {
    /// Alle Treppen (auch mit Rampe) und Aufzüge in Reihenfolge.
    public var items: [RouteStairs]
    /// Treppen ohne sichere Rampe – im Profil „ohne Stufen“ eine Warnung wert.
    public var blockingStairs: Int
    /// Meter mit Steigung ≥ 6 %.
    public var steepMeters: Double

    public var stairs: Int { items.filter { $0.kind.isStairs }.count }
    public var isStepFree: Bool { blockingStairs == 0 }

    public static func == (a: StepReport, b: StepReport) -> Bool {
        a.items == b.items && a.blockingStairs == b.blockingStairs && a.steepMeters == b.steepMeters
    }
}

extension StepReport {
    /// Fasst die Kanten einer Graph-Route zusammen (zusammenhängende Kanten gleicher Art = ein Eintrag).
    public static func of(_ route: GraphRoute, graph: SidewalkGraph, projection: LocalProjection) -> StepReport {
        var items: [RouteStairs] = []
        var steep = 0.0
        var along = 0.0
        var lastKind: StepKind = .none
        for e in route.edges {
            let edge = graph.edges[Int(e)]
            if edge.incline >= StepFree.moderateIncline { steep += edge.length }
            let k = edge.stepKind
            if k != .none, k != .noWheelchair {
                if k == lastKind, var last = items.popLast() {
                    last.length += edge.length
                    items.append(last)
                } else {
                    items.append(RouteStairs(distanceAlong: along, coordinate: projection.unproject(edge.a), kind: k,
                                             stepCount: edge.stepCount > 0 ? Int(edge.stepCount) : nil, length: edge.length))
                }
            }
            lastKind = k
            along += edge.length
        }
        let blocking = items.filter { $0.kind == .steps || $0.kind == .stepsRamp }.count
        return StepReport(items: items, blockingStairs: blocking, steepMeters: steep)
    }
}

// Öffentliche Kopie: Erweiterung `PreparedArea.steps(along:)` entfernt (gehört zur App-Planung, Planner.swift).

/// Texte (einfaches Deutsch) für Hinweis und Ansage. Vorschläge für die App.
public enum StepText {
    /// Kurzer Ansage-Teil, z. B. „über die Treppe (24 Stufen)“.
    public static func cue(_ s: RouteStairs) -> String {
        switch s.kind {
        case .elevator: return String(localized: "mit dem Aufzug") // MARK: FR8-LOC
        case .stepsWheelchair: return String(localized: "über die Rampe neben der Treppe")
        case .steps, .stepsRamp:
            if let n = s.stepCount { return String(localized: "über die Treppe (\(n) Stufen)") }
            return String(localized: "über die Treppe")
        case .none, .noWheelchair: return ""
        }
    }

    /// Hinweis unter der Route im Profil „ohne Stufen“, nil wenn alles stufenlos ist.
    public static func warning(_ r: StepReport) -> String? {
        guard r.blockingStairs > 0 else { return nil }
        return r.blockingStairs == 1
            ? String(localized: "Auf diesem Weg gibt es eine Treppe ohne sichere Rampe. Einen stufenlosen Weg haben wir nicht gefunden.")
            : String(localized: "Auf diesem Weg gibt es \(r.blockingStairs) Treppen ohne sichere Rampe. Einen stufenlosen Weg haben wir nicht gefunden.")
    }
}
