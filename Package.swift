// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "TartLibrary",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "TartLibrary", targets: ["TartLibrary"]),
        .executable(name: "TartRegistryRelay", targets: ["TartRegistryRelay"])
    ],
    targets: [
        .executableTarget(name: "TartLibrary"),
        .executableTarget(name: "TartRegistryRelay"),
        .testTarget(name: "TartLibraryTests", dependencies: ["TartLibrary"])
    ]
)
