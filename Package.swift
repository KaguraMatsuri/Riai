// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Riai",
    defaultLocalization: "en",
    platforms: [.macOS(.v26)],
    targets: [
        .executableTarget(name: "Riai", resources: [.process("Resources")]),
        .testTarget(name: "RiaiTests", dependencies: ["Riai"])
    ]
)
