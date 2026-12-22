// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Rondelle",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(
            name: "Rondelle",
            path: "Sources/Rondelle"
        ),
        .testTarget(
            name: "RondelleTests",
            dependencies: ["Rondelle"],
            path: "Tests/RondelleTests"
        )
    ]
)
