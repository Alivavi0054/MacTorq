// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MacTorq",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "MacTorqCore", targets: ["MacTorqCore"]),
        .executable(name: "MacTorq", targets: ["MacTorqApp"]),
        .executable(name: "mactorqctl", targets: ["mactorqctl"]),
        .executable(name: "mactorq-selftest", targets: ["MacTorqSelfTest"]),
    ],
    targets: [
        .target(
            name: "MacTorqCore",
            path: "Sources/MacTorqCore",
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("CoreFoundation"),
            ]
        ),
        .executableTarget(
            name: "MacTorqApp",
            dependencies: ["MacTorqCore"],
            path: "Sources/MacTorqApp",
            exclude: ["Resources"]
        ),
        .executableTarget(
            name: "mactorqctl",
            dependencies: ["MacTorqCore"],
            path: "Sources/mactorqctl"
        ),
        // Self-contained test runner. Command Line Tools ship without the XCTest and
        // swift-testing macro plugins, so the suite is an executable that runs everywhere:
        //   swift run mactorq-selftest
        .executableTarget(
            name: "MacTorqSelfTest",
            dependencies: ["MacTorqCore"],
            path: "Sources/MacTorqSelfTest",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
