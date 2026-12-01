// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Example",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "Example", targets: ["Example"])],
    dependencies: [.package(path: "../robin")],
    targets: [
        .executableTarget(
            name: "Example",
            dependencies: [.product(name: "Robin", package: "Robin")]
        )
    ],
    swiftLanguageModes: [.v6]
)
