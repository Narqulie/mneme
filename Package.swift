// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Mneme",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "Mneme", targets: ["MnemeApp"]),
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift", from: "7.6.0"),
    ],
    targets: [
        .target(name: "MnemeCore", dependencies: [.product(name: "GRDB", package: "GRDB.swift")]),
        .executableTarget(name: "MnemeApp", dependencies: ["MnemeCore"]),
        .testTarget(name: "MnemeCoreTests", dependencies: ["MnemeCore"]),
    ]
)
