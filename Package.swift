// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "FileOrganizer",
    defaultLocalization: "ar",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "FOCore", targets: ["FOCore"]),
        .executable(name: "FileOrganizer", targets: ["FileOrganizer"]),
        .executable(name: "fo", targets: ["fo"]),
    ],
    targets: [
        .target(name: "FOCore"),
        .executableTarget(name: "FileOrganizer", dependencies: ["FOCore"]),
        .executableTarget(name: "fo", dependencies: ["FOCore"]),
        .testTarget(name: "FOCoreTests", dependencies: ["FOCore"]),
    ]
)
