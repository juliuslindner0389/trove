// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "FileCore",
    platforms: [.macOS(.v15)],
    products: [.library(name: "FileCore", targets: ["FileCore"])],
    targets: [
        .target(name: "FileCore"),
        .executableTarget(name: "indexbench", dependencies: ["FileCore"]),
        .testTarget(name: "FileCoreTests", dependencies: ["FileCore"]),
    ],
    swiftLanguageModes: [.v5]
)
