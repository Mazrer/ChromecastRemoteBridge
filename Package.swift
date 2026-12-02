// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "ChromecastRemoteBridge",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(
            name: "ChromecastRemoteBridge",
            targets: ["ChromecastRemoteBridge"]
        )
    ],
    targets: [
        .executableTarget(
            name: "ChromecastRemoteBridge",
            path: "Sources/ChromecastRemoteBridge"
        ),
        .testTarget(
            name: "ChromecastRemoteBridgeTests",
            dependencies: ["ChromecastRemoteBridge"]
        )
    ]
)
