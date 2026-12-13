// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "TartStudio",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "TartStudio", targets: ["TartStudio"]),
        .executable(name: "TartRegistryRelay", targets: ["TartRegistryRelay"])
    ],
    targets: [
        .executableTarget(name: "TartStudio"),
        .executableTarget(name: "TartRegistryRelay"),
        .testTarget(name: "TartStudioTests", dependencies: ["TartStudio"])
    ]
)
