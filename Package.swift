// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "G305",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "G305Kit", targets: ["G305Kit"]),
        .executable(name: "g305ctl", targets: ["g305ctl"]),
    ],
    targets: [
        .target(name: "G305Kit"),
        .executableTarget(name: "g305ctl", dependencies: ["G305Kit"]),
        .testTarget(name: "G305KitTests", dependencies: ["G305Kit"]),
    ]
)
