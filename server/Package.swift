// swift-tools-version: 6.1
// The Kea sync server. It is a package of its own, so the Kea app itself stays without outside packages.
import PackageDescription

let package = Package(
    name: "kea-sync",
    platforms: [.macOS(.v15)],
    products: [.executable(name: "kea-sync", targets: ["kea-sync"])],
    dependencies: [
        .package(url: "https://github.com/hummingbird-project/hummingbird.git", from: "2.29.0"),
        .package(url: "https://github.com/apple/swift-crypto.git", from: "3.0.0"),
    ],
    targets: [
        // On a Mac, SQLite comes with the system.
        .systemLibrary(name: "CSQLite", pkgConfig: "sqlite3", providers: [.apt(["libsqlite3-dev"])]),
        .target(name: "KeaSync", dependencies: [
            .product(name: "Hummingbird", package: "hummingbird"),
            .product(name: "Crypto", package: "swift-crypto"),
            .target(name: "CSQLite", condition: .when(platforms: [.linux])),
        ]),
        .executableTarget(name: "kea-sync", dependencies: ["KeaSync"]),
        .testTarget(name: "KeaSyncTests", dependencies: ["KeaSync", .product(name: "HummingbirdTesting", package: "hummingbird")]),
    ]
)
