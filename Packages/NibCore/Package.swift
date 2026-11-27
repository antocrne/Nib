// swift-tools-version: 6.0
//
// NibCore — moteur de copie indépendant de toute interface.
// L'app SwiftUI en dépend aujourd'hui ; une cible `nib` (ligne de commande, V3)
// et une extension Finder (V2) pourront s'y brancher sans toucher au moteur.

import PackageDescription

let package = Package(
    name: "NibCore",
    defaultLocalization: "en",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "NibCore", targets: ["NibCore"]),
    ],
    targets: [
        .target(
            name: "NibCore",
            resources: [.process("Resources")]
        ),
        .testTarget(
            name: "NibCoreTests",
            dependencies: ["NibCore"]
        ),
    ]
)
