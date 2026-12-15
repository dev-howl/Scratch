// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "ScratchCore",
    platforms: [.macOS(.v14)],
    products: [.library(name: "ScratchCore", targets: ["ScratchCore"])],
    targets: [
        .target(name: "ScratchCore"),
        .testTarget(name: "ScratchCoreTests", dependencies: ["ScratchCore"]),
    ]
)
