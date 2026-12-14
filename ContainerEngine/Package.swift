// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "TartContainers",
    platforms: [.macOS(.v26)],
    dependencies: [
        .package(url: "https://github.com/apple/containerization.git", exact: "0.60.0")
    ],
    targets: [
        .executableTarget(name: "TartContainers", dependencies: [
            .product(name: "Containerization", package: "containerization"),
            .product(name: "ContainerizationExtras", package: "containerization"),
            .product(name: "ContainerizationOS", package: "containerization"),
            .product(name: "ContainerizationOCI", package: "containerization")
        ])
    ],
    swiftLanguageModes: [.v5]
)
