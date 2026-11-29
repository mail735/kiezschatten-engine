import Foundation
import Testing
import KiezschattenKit

@Suite("Waldflächen (Ergänzung zum Prototyp)")
struct WoodlandTests {
    @Test func ringsAreAssembledFromParts() {
        let rings = OsmData.assembleRings([[1, 2, 3], [5, 4, 3], [5, 6, 1]])
        #expect(rings.count == 1)
        #expect(rings[0].first == rings[0].last && rings[0].count == 7)
        #expect(OsmData.assembleRings([[1, 2], [3, 4]]).isEmpty) // nicht schließbar
    }

    @Test func relationWoodWithClearingShades() {
        // Wald 100 × 100 m als Relation aus zwei Hälften, Lichtung in der Mitte
        let proj = LocalProjection(origin: Coordinate(lat: 48.15, lon: 11.59))
        func node(_ id: Int64, _ x: Double, _ y: Double) -> OverpassElement {
            let c = proj.unproject(Vec2(x, y))
            return OverpassElement(type: "node", id: id, lat: c.lat, lon: c.lon)
        }
        let els: [OverpassElement] = [
            node(1, 0, 0), node(2, 100, 0), node(3, 100, 100), node(4, 0, 100),
            node(5, 40, 40), node(6, 60, 40), node(7, 60, 60), node(8, 40, 60),
            OverpassElement(type: "way", id: 10, nodes: [1, 2, 3]),
            OverpassElement(type: "way", id: 11, nodes: [3, 4, 1]),
            OverpassElement(type: "way", id: 12, nodes: [5, 6, 7, 8, 5]),
            OverpassElement(type: "relation", id: 99, tags: ["type": "multipolygon", "natural": "wood"], members: [
                .init(type: "way", ref: 10, role: "outer"), .init(type: "way", ref: 11, role: "outer"),
                .init(type: "way", ref: 12, role: "inner"),
            ]),
        ]
        let data = OsmData.parse(els, projection: proj)
        #expect(data.woodlands.count == 1)
        let caster = ShadowCaster(index: BuildingIndex(buildings: []), trees: [], woodlands: data.woodlands)
        let f = caster.frame(for: SunPosition(azimuth: 180, elevation: 50))
        var stamps: [UInt32] = []
        #expect(caster.shade(at: Vec2(20, 20), frame: f, stamps: &stamps, stamp: 1) == ShadowCaster.treeShadeFactor)
        #expect(caster.shade(at: Vec2(50, 50), frame: f, stamps: &stamps, stamp: 2) == 0) // Lichtung
        #expect(caster.shade(at: Vec2(150, 50), frame: f, stamps: &stamps, stamp: 3) == 0)
    }
}
