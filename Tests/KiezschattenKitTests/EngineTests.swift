import Foundation
import Testing
import KiezschattenKit

private func berlin(_ y: Int, _ mo: Int, _ d: Int, _ h: Int, _ mi: Int = 0) -> Date {
    var c = DateComponents()
    c.year = y; c.month = mo; c.day = d; c.hour = h; c.minute = mi
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(identifier: "Europe/Berlin")!
    return cal.date(from: c)!
}

@Suite("Sonnenstand")
struct SunTests {
    @Test func hamburgMidsummerNoon() {
        let s = SunPosition.at(berlin(2026, 6, 21, 13, 25), lat: 53.55, lon: 10.0)
        #expect(s.azimuth > 175 && s.azimuth < 185)
        #expect(s.elevation > 58 && s.elevation < 61) // 90 − 53,55 + 23,44 ≈ 59,9
    }

    @Test func afternoonWestAndNightNegative() {
        let s = SunPosition.at(berlin(2026, 7, 15, 17), lat: 53.55, lon: 10.0)
        #expect(s.azimuth > 230 && s.azimuth < 280 && s.elevation > 20)
        #expect(SunPosition.at(berlin(2026, 7, 15, 1), lat: 53.55, lon: 10.0).elevation < 0)
    }

    @Test func munichWinterNoonIsLow() {
        let s = SunPosition.at(berlin(2026, 12, 21, 12, 15), lat: 48.137, lon: 11.575)
        #expect(s.elevation > 17 && s.elevation < 20) // 90 − 48,14 − 23,44 ≈ 18,4
        #expect(abs(s.azimuth - 180) < 5)
    }

    @Test func shadowPointsAwayFromSun() {
        let v = SunPosition(azimuth: 180, elevation: 45).shadowVector(height: 10)!
        #expect(abs(v.x) < 1e-9 && abs(v.y - 10) < 1e-9) // Sonne im Süden → Schatten 10 m nach Norden
        #expect(SunPosition(azimuth: 90, elevation: -3).shadowVector(height: 10) == nil)
        let capped = SunPosition(azimuth: 270, elevation: 1).shadowLength(height: 30)!
        #expect(capped == 300)
    }
}

@Suite("Geometrie")
struct GeometryTests {
    @Test func properCrossNeedsInteriorHit() {
        // Verbindung quer über eine Achse
        #expect(Geometry.properCross(Vec2(0, -5), Vec2(0, 5), Vec2(-10, 0), Vec2(10, 0)))
        // Schnitt am Ende der Verbindung (≤ 0,3 m) zählt nicht
        #expect(!Geometry.properCross(Vec2(0, -5), Vec2(0, 0.2), Vec2(-10, 0), Vec2(10, 0)))
        // kein Schnitt
        #expect(!Geometry.properCross(Vec2(0, 1), Vec2(0, 5), Vec2(-10, 0), Vec2(10, 0)))
    }

    @Test func pointInPolygonAndSegmentHit() {
        let sq = [Vec2(0, 0), Vec2(10, 0), Vec2(10, 10), Vec2(0, 10)]
        #expect(Geometry.pointInPolygon(Vec2(5, 5), sq))
        #expect(!Geometry.pointInPolygon(Vec2(15, 5), sq))
        #expect(Geometry.segmentHitsPolygon(Vec2(-5, 5), Vec2(1, 5), sq))
        #expect(!Geometry.segmentHitsPolygon(Vec2(-5, 5), Vec2(-1, 5), sq))
        #expect(Geometry.area(sq) == 100)
    }

    @Test func projectionRoundTripAndScale() {
        let p = LocalProjection(origin: Coordinate(lat: 48.137, lon: 11.575))
        let c = Coordinate(lat: 48.15, lon: 11.59)
        let back = p.unproject(p.project(c))
        #expect(abs(back.lat - c.lat) < 1e-12 && abs(back.lon - c.lon) < 1e-12)
        // 0,01° Breite ≈ 1112 m
        #expect(abs(p.project(Coordinate(lat: 48.147, lon: 11.575)).y - 1112) < 3)
    }

    @Test func osmNumbers() {
        #expect(OsmData.number("12 m") == 12)
        #expect(OsmData.number("7,5") == 7.5)
        #expect(OsmData.number("3;4") == 3)
        #expect(OsmData.number("hoch") == nil)
        #expect(OsmData.buildingHeight(["building": "yes", "building:levels": "5"]) == 17.5)
        #expect(OsmData.buildingHeight(["building": "garage"]) == 3)
        #expect(OsmData.buildingHeight(["building": "yes"]) == 13)
        #expect(OsmData.buildingHeight(["building": "yes", "height": "21.5"]) == 21.5)
    }
}

/// Testszene wie im Python-Prototyp: Ost-West-Straße, Haus (20 m) direkt südlich.
private func streetScene(houseHeight: Double = 20, trees: [Tree] = []) -> OsmData {
    let nodes: [Int64: Vec2] = [1: Vec2(0, 0), 2: Vec2(100, 0)]
    let house = Building(id: 1, ring: [Vec2(0, -30), Vec2(100, -30), Vec2(100, -8), Vec2(0, -8)], height: houseHeight)
    let way = Way(id: 10, nodes: [1, 2], tags: ["highway": "residential"])
    return OsmData(nodes: nodes, buildings: [house], trees: trees, highways: [way])
}

private func sideShade(_ data: OsmData, _ sun: SunPosition) -> (left: Double, right: Double, graph: SidewalkGraph, shade: [Double]) {
    let index = BuildingIndex(buildings: data.buildings)
    let g = SidewalkGraph.build(data, buildingIndex: index)
    let shade = ShadowCaster(index: index, trees: data.trees).edgeShade(g, sun: sun)
    var l = -1.0, r = -1.0
    for (i, e) in g.edges.enumerated() where e.kind == .sidewalk {
        if e.side == .left { l = shade[i] } else { r = shade[i] }
    }
    return (l, r, g, shade)
}

@Suite("Gehweg-Graph und Schatten")
struct SceneTests {
    @Test func sidewalkOffsets() {
        let g = SidewalkGraph.build(streetScene())
        let walks = g.edges.filter { $0.kind == .sidewalk }
        #expect(walks.count == 2)
        // residential: halbe Breite 4 m + 1,5 m Gehweg-Mitte = 5,5 m
        let left = walks.first { $0.side == .left }!, right = walks.first { $0.side == .right }!
        #expect(abs(left.a.y - 5.5) < 1e-9 && abs(left.b.y - 5.5) < 1e-9)
        #expect(abs(right.a.y + 5.5) < 1e-9)
        #expect(abs(left.length - 100) < 1e-9)
    }

    @Test func widthAndLanesAndSidewalkTags() {
        let nodes: [Int64: Vec2] = [1: Vec2(0, 0), 2: Vec2(50, 0)]
        let wide = OsmData(nodes: nodes, buildings: [], trees: [],
                           highways: [Way(id: 1, nodes: [1, 2], tags: ["highway": "primary", "width": "12 m"])])
        let w = SidewalkGraph.build(wide).edges.first { $0.side == .left }!
        #expect(abs(w.a.y - 7.5) < 1e-9) // 12/2 + 1,5
        let oneSide = OsmData(nodes: nodes, buildings: [], trees: [],
                              highways: [Way(id: 1, nodes: [1, 2], tags: ["highway": "residential", "sidewalk": "right"])])
        let g = SidewalkGraph.build(oneSide)
        #expect(g.edges.filter { $0.kind == .sidewalk }.map(\.side) == [.right])
    }

    @Test func crossingDetectedBetweenSides() {
        let g = SidewalkGraph.build(streetScene())
        let links = g.edges.filter { $0.kind == .link }
        #expect(links.count == 2)
        #expect(links.allSatisfy { $0.crossing == 1 })
    }

    @Test func footwayJoiningRoadIsHalfCrossing() {
        let nodes: [Int64: Vec2] = [1: Vec2(0, 0), 2: Vec2(100, 0), 3: Vec2(0, 40)]
        let data = OsmData(nodes: nodes, buildings: [], trees: [], highways: [
            Way(id: 1, nodes: [1, 2], tags: ["highway": "residential"]),
            Way(id: 2, nodes: [1, 3], tags: ["highway": "footway"]),
        ])
        let g = SidewalkGraph.build(data)
        let footLinks = g.edges.filter { $0.kind == .link && $0.crossing == 0.5 }
        #expect(footLinks.count == 2) // Fußweg-Ende → linker und rechter Gehweg
    }

    @Test func excludedAndIndoorWays() {
        let nodes: [Int64: Vec2] = [1: Vec2(0, 0), 2: Vec2(30, 0)]
        let data = OsmData(nodes: nodes, buildings: [], trees: [], highways: [
            Way(id: 1, nodes: [1, 2], tags: ["highway": "corridor"]),
            Way(id: 2, nodes: [1, 2], tags: ["highway": "footway", "indoor": "yes"]),
            Way(id: 3, nodes: [1, 2], tags: ["highway": "platform"]),
        ])
        #expect(SidewalkGraph.build(data).edgeCount == 0)
        // Fußweg mitten durch ein hohes Gebäude fällt weg
        let house = Building(id: 9, ring: [Vec2(-5, -5), Vec2(35, -5), Vec2(35, 5), Vec2(-5, 5)], height: 15)
        let passage = OsmData(nodes: nodes, buildings: [house], trees: [],
                              highways: [Way(id: 4, nodes: [1, 2], tags: ["highway": "footway"])])
        #expect(SidewalkGraph.build(passage).edgeCount == 0)
    }

    @Test func longShadowCoversBothSides() {
        let s = sideShade(streetScene(), SunPosition(azimuth: 180, elevation: 30)) // ca. 35 m nach Norden
        #expect(s.right > 0.95) // Süd-Gehweg
        #expect(s.left > 0.95)  // Nord-Gehweg im langen Schatten
    }

    @Test func lowHouseShadesOnlyNearSide() {
        let s = sideShade(streetScene(houseHeight: 4), SunPosition(azimuth: 180, elevation: 40)) // ca. 4,8 m
        #expect(s.right > 0.95 && s.left < 0.05)
    }

    @Test func sunFromNorthLeavesStreetSunny() {
        let s = sideShade(streetScene(), SunPosition(azimuth: 0, elevation: 30))
        #expect(s.right < 0.05 && s.left < 0.05)
    }

    @Test func nightIsFullShade() {
        let s = sideShade(streetScene(), SunPosition(azimuth: 0, elevation: -5))
        #expect(s.right == 1 && s.left == 1)
    }

    @Test func treeShadeFactor() {
        // Baum 10 m nördlich des Nord-Gehwegs; Sonne im Norden → Schatten fällt auf den Gehweg
        let tree = Tree(position: Vec2(50, 12), height: 9, crownRadius: 3)
        let data = streetScene(houseHeight: 4, trees: [tree])
        let index = BuildingIndex(buildings: data.buildings)
        let caster = ShadowCaster(index: index, trees: data.trees)
        let sun = SunPosition(azimuth: 0, elevation: 45)
        let f = caster.frame(for: sun)
        var stamps = [UInt32](repeating: 0, count: data.buildings.count)
        // Kapsel von (50, 12 − 4,05) bis (50, 12 − 8,1), Radius 3 → deckt (50, 5,5)
        #expect(caster.shade(at: Vec2(50, 5.5), frame: f, stamps: &stamps, stamp: 1) == ShadowCaster.treeShadeFactor)
        #expect(caster.shade(at: Vec2(20, 5.5), frame: f, stamps: &stamps, stamp: 2) == 0)
        // Punkt im Gebäude ist immer Schatten
        #expect(caster.shade(at: Vec2(50, -20), frame: f, stamps: &stamps, stamp: 3) == 1)
    }

    @Test func coolRoutePrefersShadedSide() {
        let s = sideShade(streetScene(houseHeight: 4), SunPosition(azimuth: 180, elevation: 40))
        let router = Router(graph: s.graph, shade: s.shade)
        let a = s.graph.nearestNode(to: Vec2(0, 6))!, b = s.graph.nearestNode(to: Vec2(100, 6))!
        let (short, cool) = router.preferred(from: a, to: b, maxDetour: 0.5, prefer: .shade)!
        #expect(short.shadePercent < 5)
        #expect(cool.shadePercent > 80 && cool.crossings == 2)
        // Sonnen-Modus bleibt auf der sonnigen Seite
        let (_, sunny) = router.preferred(from: a, to: b, maxDetour: 0.5, prefer: .sun)!
        #expect(sunny.shadePercent < 5)
        // Zu wenig Umweg erlaubt → kürzeste Route
        let (_, tight) = router.preferred(from: a, to: b, maxDetour: 0.1, prefer: .shade)!
        #expect(tight.length == short.length)
        // Bewölkt: α gedämpft auf 0 → kürzeste Route
        let (_, cloudy) = router.preferred(from: a, to: b, maxDetour: 0.5, prefer: .shade, alphaScale: 0)!
        #expect(cloudy.length == short.length)
    }

    @Test func crowdCorrectionAtSimilarTime() {
        let s = sideShade(streetScene(houseHeight: 4), SunPosition(azimuth: 180, elevation: 40))
        var shade = s.shade
        let proj = LocalProjection(origin: Coordinate(lat: 48, lon: 11))
        let leftIdx = s.graph.edges.firstIndex { $0.side == .left }!
        let at = berlin(2026, 7, 15, 15)
        let report = CrowdReport(coordinate: proj.unproject(Vec2(50, 6)), date: berlin(2026, 7, 10, 15, 30), shady: true)
        let tz = TimeZone(identifier: "Europe/Berlin")!
        let n = CrowdCorrection.apply([report], to: &shade, graph: s.graph, projection: proj, at: at, timeZone: tz, sunIsUp: true)
        #expect(n == 1)
        // 100-m-Kante: ein Tipp wirkt auf ca. 50 m → halbes Gewicht (0,8 × 0,5)
        #expect(shade[leftIdx] > 0.35)
        // andere Tageszeit (morgens) → keine Korrektur
        var shade2 = s.shade
        let morning = CrowdReport(coordinate: proj.unproject(Vec2(50, 6)), date: berlin(2026, 7, 10, 9), shady: true)
        #expect(CrowdCorrection.apply([morning], to: &shade2, graph: s.graph, projection: proj, at: at, timeZone: tz, sunIsUp: true) == 0)
    }
}
