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
        // Hummingbird uses it too: it tells the open lines of shared Nests when the server goes down.
        .package(url: "https://github.com/swift-server/swift-service-lifecycle.git", from: "2.6.0"),
    ],
    targets: [
        // On a Mac, SQLite comes with the system.
        .systemLibrary(name: "CSQLite", pkgConfig: "sqlite3", providers: [.apt(["libsqlite3-dev"])]),
        .target(name: "KeaSync", dependencies: [
            .product(name: "Hummingbird", package: "hummingbird"),
            .product(name: "Crypto", package: "swift-crypto"),
            .product(name: "ServiceLifecycle", package: "swift-service-lifecycle"),
            .target(name: "CSQLite", condition: .when(platforms: [.linux])),
        ], resources: [
            // The page behind the link of a shared Nest. It is built into the program.
            .embedInCode("Page/nest.html"), .embedInCode("Page/nest.js"), .embedInCode("Page/nest.css"), .embedInCode("Page/icon.png"),
        ]),
        .executableTarget(name: "kea-sync", dependencies: ["KeaSync"]),
        .testTarget(name: "KeaSyncTests", dependencies: ["KeaSync", .product(name: "HummingbirdTesting", package: "hummingbird")]),
    ]
)
