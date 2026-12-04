// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "Hashbrown",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "HashbrownCore", targets: ["HashbrownCore"])
    ],
    targets: [
        .target(name: "HashbrownCore", path: "Sources/HashbrownCore"),
        // The command-line tool; scripts/build.sh also puts it inside the app.
        .executableTarget(name: "hashbrown", dependencies: ["HashbrownCore"], path: "Sources/HashbrownCLI"),
        .testTarget(
            name: "HashbrownCoreTests",
            dependencies: ["HashbrownCore"],
            path: "Tests/HashbrownCoreTests",
            exclude: ["Fixtures"]
        )
    ]
)
