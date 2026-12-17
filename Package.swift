// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Kiln",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "Kiln", targets: ["Kiln"]),
        .executable(name: "KilnMCPKey", targets: ["KilnMCPKey"]),
        .executable(name: "KilnRegistryRelay", targets: ["KilnRegistryRelay"])
    ],
    targets: [
        .executableTarget(name: "Kiln"),
        .executableTarget(name: "KilnRegistryRelay"),
        .executableTarget(name: "KilnMCPKey"),
        .testTarget(name: "KilnTests", dependencies: ["Kiln"])
    ]
)
