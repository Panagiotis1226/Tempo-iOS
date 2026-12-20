// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "TempoCore",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [
        .library(name: "TempoCore", targets: ["TempoCore"]),
    ],
    targets: [
        // Apple platforms ship SQLite as a module; Linux, where the tests also run, does not.
        .systemLibrary(name: "CSQLite", providers: [.apt(["libsqlite3-dev"])]),
        .target(
            name: "TempoCore",
            dependencies: [.target(name: "CSQLite", condition: .when(platforms: [.linux]))]
        ),
        .testTarget(name: "TempoCoreTests", dependencies: ["TempoCore"]),
    ]
)
