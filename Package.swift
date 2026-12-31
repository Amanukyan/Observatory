// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Observatory",
    platforms: [.macOS(.v26)],
    targets: [
        .target(name: "ObservatoryCore"),
        .executableTarget(name: "Observatory", dependencies: ["ObservatoryCore"]),
        .executableTarget(name: "observe", dependencies: ["ObservatoryCore"]),
        .testTarget(name: "ObservatoryCoreTests", dependencies: ["ObservatoryCore"]),
    ],
    swiftLanguageModes: [.v6]
)
