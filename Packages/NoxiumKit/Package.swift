// swift-tools-version: 6.0
import PackageDescription

// VaultCrypto, VaultStore and VaultMedia are an snapshot of the iPhone app's shared
// package: see PROVENANCE.md before touching them. MacCore is this app's own code.
let package = Package(
    name: "NoxiumKit",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "VaultCrypto", targets: ["VaultCrypto"]),
        .library(name: "VaultStore", targets: ["VaultStore"]),
        .library(name: "VaultMedia", targets: ["VaultMedia"]),
        .library(name: "MacCore", targets: ["MacCore"]),
    ],
    // Exact versions, the same as the iPhone app uses, so a release never picks up a new one unnoticed.
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift", exact: "7.11.1"),
        .package(url: "https://github.com/jedisct1/swift-sodium", exact: "0.11.0"),
    ],
    targets: [
        .target(
            name: "VaultCrypto",
            dependencies: [.product(name: "Sodium", package: "swift-sodium")],
            resources: [.copy("Resources/bip39-english.txt"), .copy("Resources/LICENSE-bip39.txt")]
        ),
        .target(
            name: "VaultStore",
            dependencies: ["VaultCrypto", .product(name: "GRDB", package: "GRDB.swift")]
        ),
        .target(name: "VaultMedia", dependencies: ["VaultStore", "VaultCrypto"]),
        .target(name: "MacCore", dependencies: ["VaultStore", "VaultCrypto", .product(name: "GRDB", package: "GRDB.swift")]),
        .testTarget(name: "VaultCryptoTests", dependencies: ["VaultCrypto"]),
        .testTarget(
            name: "VaultStoreTests",
            dependencies: ["VaultStore", "VaultCrypto", .product(name: "GRDB", package: "GRDB.swift")],
            resources: [.copy("Fixtures")]
        ),
        .testTarget(name: "VaultMediaTests", dependencies: ["VaultMedia", "VaultStore", "VaultCrypto"]),
        .testTarget(name: "MacCoreTests", dependencies: ["MacCore", "VaultStore", "VaultCrypto"]),
    ],
    swiftLanguageModes: [.v5]
)
