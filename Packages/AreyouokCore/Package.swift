// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "AreyouokCore",
    defaultLocalization: "zh-Hans",
    platforms: [.iOS(.v17), .watchOS(.v10), .macOS(.v13)],
    products: [.library(name: "AreyouokCore", targets: ["AreyouokCore"])],
    targets: [
        .target(name: "AreyouokCore", resources: [.process("Resources")]),
        .testTarget(name: "AreyouokCoreTests", dependencies: ["AreyouokCore"])
    ]
)
