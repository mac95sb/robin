// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Robin",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "Robin", targets: ["Robin"]),
        .plugin(name: "RobinContentPlugin", targets: ["RobinContentPlugin"]),
    ],
    dependencies: [
        .package(url: "https://github.com/swiftlang/swift-docc-plugin.git", from: "1.5.0"),
        .package(url: "https://github.com/apple/swift-crypto.git", from: "4.5.0"),
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.101.0"),
        .package(url: "https://github.com/apple/swift-nio-ssl.git", from: "2.37.0"),
        .package(url: "https://github.com/swiftlang/swift-syntax.git", exact: "604.0.0"),
        .package(url: "https://github.com/jpsim/Yams.git", from: "6.2.2"),
        .package(url: "https://github.com/stephencelis/SQLite.swift.git", from: "0.17.0"),
    ],
    targets: [
        .target(name: "Robin", dependencies: [
            .product(name: "SQLite", package: "SQLite.swift"),
            .product(name: "Crypto", package: "swift-crypto"),
            .product(name: "NIOCore", package: "swift-nio"),
            .product(name: "NIOPosix", package: "swift-nio"),
            .product(name: "NIOSSL", package: "swift-nio-ssl"),
            .product(name: "Yams", package: "Yams"),
        ]),
        .executableTarget(name: "RobinBuildTool", dependencies: [
            .product(name: "Crypto", package: "swift-crypto"),
            .product(name: "SwiftParser", package: "swift-syntax"),
            .product(name: "SwiftSyntax", package: "swift-syntax"),
            .product(name: "Yams", package: "Yams"),
        ]),
        .plugin(name: "RobinContentPlugin", capability: .buildTool(), dependencies: ["RobinBuildTool"]),
        .testTarget(name: "RobinTests", dependencies: [
            "Robin",
            .product(name: "SQLite", package: "SQLite.swift"),
            .product(name: "NIOCore", package: "swift-nio"),
            .product(name: "NIOPosix", package: "swift-nio"),
            .product(name: "NIOSSL", package: "swift-nio-ssl"),
        ], resources: [.copy("Fixtures")]),
    ],
    swiftLanguageModes: [.v6]
)
