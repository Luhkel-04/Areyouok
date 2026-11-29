// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "AreyouokCore",
    platforms: [.iOS(.v17), .watchOS(.v10), .macOS(.v13)],
    products: [.library(name: "AreyouokCore", targets: ["AreyouokCore"])],
    targets: [
        .target(name: "AreyouokCore"),
        .testTarget(name: "AreyouokCoreTests", dependencies: ["AreyouokCore"])
    ]
)
