// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "InstallSDK",
    platforms: [.iOS(.v15), .macOS(.v14)],
    products: [
        .library(name: "InstallCore", targets: ["InstallCore"]),
        .library(name: "InstallSDK", targets: ["InstallSDK"]),
    ],
    targets: [
        .target(name: "InstallCore"),
        .target(name: "InstallSDK", dependencies: ["InstallCore"]),
        .testTarget(name: "InstallCoreTests", dependencies: ["InstallCore"]),
    ]
)
