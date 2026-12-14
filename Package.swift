// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Kiln",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "Kiln", targets: ["Kiln"]),
        .executable(name: "KilnMCPKey", targets: ["KilnMCPKey"]),
        .executable(name: "TartRegistryRelay", targets: ["TartRegistryRelay"])
    ],
    targets: [
        .executableTarget(name: "Kiln"),
        .executableTarget(name: "TartRegistryRelay"),
        .executableTarget(name: "KilnMCPKey"),
        .testTarget(name: "KilnTests", dependencies: ["Kiln"])
    ]
)
