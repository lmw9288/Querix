// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "QuerixKit",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "QuerixCore", targets: ["QuerixCore"]),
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
            name: "QuerixCore",
            dependencies: []
        ),
        .target(
            name: "ForgeLogBridge",
            dependencies: [
                "QuerixCore",
                .product(name: "NIOSSL", package: "swift-nio-ssl"),
                .product(name: "Logging", package: "swift-log")
            ]
        ),
        .target(
            name: "DriverSQLite",
            dependencies: ["QuerixCore"]
        ),
        .target(
            name: "DriverPostgres",
            dependencies: [
                "QuerixCore",
                "ForgeLogBridge",
                .product(name: "PostgresNIO", package: "postgres-nio"),
                .product(name: "NIOSSL", package: "swift-nio-ssl"),
                .product(name: "Logging", package: "swift-log")
            ]
        ),
        .target(
            name: "DriverMySQL",
            dependencies: [
                "QuerixCore",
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
                "QuerixCore",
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
                "QuerixCore",
                "ForgeLogBridge"
            ]
        ),
        .target(
            name: "DriverClickHouse",
            dependencies: [
                "QuerixCore",
                "ForgeLogBridge"
            ]
        ),
        .target(
            name: "DriverMongoDB",
            dependencies: [
                "QuerixCore",
                "ForgeLogBridge",
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
                .product(name: "NIOSSL", package: "swift-nio-ssl")
            ]
        ),
        .target(
            name: "SecurityStore",
            dependencies: ["QuerixCore"]
        ),
        .target(
            name: "AIAssistant",
            dependencies: ["QuerixCore"]
        ),
        .testTarget(
            name: "QuerixCoreTests",
            dependencies: ["QuerixCore"]
        ),
        .testTarget(
            name: "DriverSQLiteTests",
            dependencies: ["DriverSQLite", "QuerixCore"]
        ),
        .testTarget(
            name: "DriverPostgresTests",
            dependencies: ["DriverPostgres", "QuerixCore"]
        ),
        .testTarget(
            name: "DriverMySQLTests",
            dependencies: ["DriverMySQL", "QuerixCore"]
        ),
        .testTarget(
            name: "SecurityStoreTests",
            dependencies: ["SecurityStore", "QuerixCore"]
        ),
        .testTarget(
            name: "AIAssistantTests",
            dependencies: ["AIAssistant", "QuerixCore"]
        )
    ]
)
