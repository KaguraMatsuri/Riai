// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Aster",
    defaultLocalization: "en",
    platforms: [.macOS(.v15)],
    targets: [
        .executableTarget(name: "Aster", resources: [.process("Resources")]),
        .testTarget(name: "AsterTests", dependencies: ["Aster"])
    ]
)
