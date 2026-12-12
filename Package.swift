// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Aster",
    platforms: [.macOS(.v15)],
    targets: [
        .executableTarget(name: "Aster"),
        .testTarget(name: "AsterTests", dependencies: ["Aster"])
    ]
)
