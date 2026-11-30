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
        .library(name: "DriverPostgres", targets: ["DriverPostgres"]),
        .library(name: "DriverMySQL", targets: ["DriverMySQL"]),
        .library(name: "DriverRedis", targets: ["DriverRedis"]),
        .library(name: "DriverDuckDB", targets: ["DriverDuckDB"]),
        .library(name: "DriverClickHouse", targets: ["DriverClickHouse"]),
        .library(name: "DriverMongoDB", targets: ["DriverMongoDB"]),
        .library(name: "SecurityStore", targets: ["SecurityStore"]),
        .library(name: "AIAssistant", targets: ["AIAssistant"])
    ],
    dependencies: [
        .package(url: "https://github.com/vapor/postgres-nio.git", from: "1.30.0"),
        .package(url: "https://github.com/vapor/mysql-nio.git", from: "1.9.0"),
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.65.0"),
        .package(url: "https://github.com/apple/swift-nio-ssl.git", from: "2.26.0"),
        .package(url: "https://github.com/apple/swift-log.git", from: "1.5.0")
    ],
    targets: [
        .target(
            name: "TableForgeCore",
            dependencies: []
        ),
        .target(
            name: "ForgeLogBridge",
            dependencies: [
                "TableForgeCore",
                .product(name: "NIOSSL", package: "swift-nio-ssl"),
                .product(name: "Logging", package: "swift-log")
            ]
        ),
        .target(
            name: "DriverSQLite",
            dependencies: ["TableForgeCore"]
        ),
        .target(
            name: "DriverPostgres",
            dependencies: [
                "TableForgeCore",
                "ForgeLogBridge",
                .product(name: "PostgresNIO", package: "postgres-nio"),
                .product(name: "NIOSSL", package: "swift-nio-ssl"),
                .product(name: "Logging", package: "swift-log")
            ]
        ),
        .target(
            name: "DriverMySQL",
            dependencies: [
                "TableForgeCore",
                "ForgeLogBridge",
                .product(name: "MySQLNIO", package: "mysql-nio"),
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
                .product(name: "NIOSSL", package: "swift-nio-ssl"),
                .product(name: "Logging", package: "swift-log")
            ]
        ),
        .target(
            name: "DriverRedis",
            dependencies: [
                "TableForgeCore",
                "ForgeLogBridge",
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
                .product(name: "NIOSSL", package: "swift-nio-ssl"),
                .product(name: "Logging", package: "swift-log")
            ]
        ),
        .target(
            name: "DriverDuckDB",
            dependencies: [
                "TableForgeCore",
                "ForgeLogBridge"
            ]
        ),
        .target(
            name: "DriverClickHouse",
            dependencies: [
                "TableForgeCore",
                "ForgeLogBridge"
            ]
        ),
        .target(
            name: "DriverMongoDB",
            dependencies: [
                "TableForgeCore",
                "ForgeLogBridge",
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
                .product(name: "NIOSSL", package: "swift-nio-ssl")
            ]
        ),
        .target(
            name: "SecurityStore",
            dependencies: ["TableForgeCore"]
        ),
        .target(
            name: "AIAssistant",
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
            name: "DriverPostgresTests",
            dependencies: ["DriverPostgres", "TableForgeCore"]
        ),
        .testTarget(
            name: "DriverMySQLTests",
            dependencies: ["DriverMySQL", "TableForgeCore"]
        ),
        .testTarget(
            name: "SecurityStoreTests",
            dependencies: ["SecurityStore", "TableForgeCore"]
        ),
        .testTarget(
            name: "AIAssistantTests",
            dependencies: ["AIAssistant", "TableForgeCore"]
        )
    ]
)
