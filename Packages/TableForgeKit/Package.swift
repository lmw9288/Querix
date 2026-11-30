// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "TableForgeKit",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "TableForgeCore", targets: ["TableForgeCore"]),
        .library(name: "DriverSQLite", targets: ["DriverSQLite"]),
        .library(name: "SecurityStore", targets: ["SecurityStore"])
    ],
    targets: [
        .target(
            name: "TableForgeCore",
            dependencies: []
        ),
        .target(
            name: "DriverSQLite",
            dependencies: ["TableForgeCore"]
        ),
        .target(
            name: "SecurityStore",
            dependencies: ["TableForgeCore"]
        ),
        .testTarget(
            name: "TableForgeCoreTests",
            dependencies: ["TableForgeCore"]
        ),
        .testTarget(
            name: "DriverSQLiteTests",
            dependencies: ["DriverSQLite", "TableForgeCore"]
        ),
        .testTarget(
            name: "SecurityStoreTests",
            dependencies: ["SecurityStore", "TableForgeCore"]
        )
    ]
)
