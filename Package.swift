// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Kea",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "KeaCore", targets: ["KeaCore"]),
        .executable(name: "Kea", targets: ["Kea"]),
        .executable(name: "kea-cli", targets: ["kea-cli"]),
        .executable(name: "KeaPasswords", targets: ["KeaPasswords"]),
    ],
    targets: [
        // Shared core: plugin host, looks, tools, MCP, Claude client, safety rules.
        // No AppKit or SwiftUI here, so iPad and iPhone can use the same code later.
        .target(name: "KeaCore", path: "Sources/KeaCore"),
        .executableTarget(name: "Kea", dependencies: ["KeaCore"], path: "Sources/Kea"),
        .executableTarget(name: "kea-cli", dependencies: ["KeaCore"], path: "Sources/kea-cli"),
        // The password extension inside Kea.app (PlugIns/KeaPasswords.appex): what lets Apple Passwords hand its
        // passwords and passkeys to Kea. An extension starts at the system's own entry point, not at a main().
        .executableTarget(name: "KeaPasswords", path: "Sources/KeaPasswords",
                          swiftSettings: [.unsafeFlags(["-application-extension"])],
                          linkerSettings: [.unsafeFlags(["-Xlinker", "-e", "-Xlinker", "_NSExtensionMain", "-Xlinker", "-application_extension"])]),
        .testTarget(name: "KeaCoreTests", dependencies: ["KeaCore"], path: "Tests/KeaCoreTests"),
    ],
    swiftLanguageModes: [.v5]
)
