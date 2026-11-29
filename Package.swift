// swift-tools-version: 6.2
// Rechen-Kern: Sonnenstand, OSM-Aufbereitung, Gehweg-Graph, Schatten, Routing. Nur Foundation.
// Tests auf dem Mac: `swift test -c release`.
import PackageDescription

let package = Package(
    name: "KiezschattenKit",
    platforms: [.iOS(.v26), .macOS(.v15)],
    products: [
        .library(name: "KiezschattenKit", targets: ["KiezschattenKit"]),
    ],
    targets: [
        .target(name: "KiezschattenKit"),
        .testTarget(name: "KiezschattenKitTests", dependencies: ["KiezschattenKit"]),
    ],
    swiftLanguageModes: [.v6]
)
