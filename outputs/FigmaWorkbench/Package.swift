// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "FigmaWorkbench",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "FigmaWorkbenchCore", targets: ["FigmaWorkbenchCore"]),
        .executable(name: "FigmaWorkbench", targets: ["FigmaWorkbench"])
    ],
    targets: [
        .target(name: "FigmaWorkbenchCore"),
        .executableTarget(name: "FigmaWorkbench", dependencies: ["FigmaWorkbenchCore"]),
        .testTarget(name: "FigmaWorkbenchCoreTests", dependencies: ["FigmaWorkbenchCore"]),
        .testTarget(name: "FigmaWorkbenchAppTests", dependencies: ["FigmaWorkbench", "FigmaWorkbenchCore"])
    ],
    swiftLanguageModes: [.v5]
)
