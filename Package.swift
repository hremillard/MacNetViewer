// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "MacNetViewer",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "MacNetViewer", targets: ["MacNetViewer"])],
    targets: [
        .target(name: "TrafficCore"),
        .executableTarget(
            name: "MacNetViewer",
            dependencies: ["TrafficCore"],
            resources: [.copy("../../Resources/AppIcon.icns")]
        ),
        .testTarget(name: "TrafficCoreTests", dependencies: ["TrafficCore"])
    ]
)
