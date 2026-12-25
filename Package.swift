// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SimPilot",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "simpilot", targets: ["simpilot"])],
    targets: [
        .executableTarget(name: "simpilot"),
        .testTarget(name: "SimPilotTests", dependencies: ["simpilot"]),
    ]
)
