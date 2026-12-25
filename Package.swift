// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "CastDock",
    defaultLocalization: "en",
    platforms: [
        .macOS(.v14),
    ],
    products: [
        .executable(name: "CastDock", targets: ["CastDock"]),
        .library(name: "CastDockCore", targets: ["CastDockCore"]),
        .library(name: "CastDockUI", targets: ["CastDockUI"]),
    ],
    targets: [
        .target(
            name: "CastDockCore",
            path: "Sources/CastDockCore"
        ),
        .target(
            name: "CastDockUI",
            dependencies: ["CastDockCore"],
            path: "Sources/CastDockUI"
        ),
        .executableTarget(
            name: "CastDock",
            dependencies: [
                "CastDockCore",
                "CastDockUI",
            ],
            path: "Sources/CastDock",
            exclude: ["Info.plist"],
            resources: [
                .copy("Resources/AppIcon.icns"),
            ],
            linkerSettings: [
                .unsafeFlags([
                    "-Xlinker", "-sectcreate",
                    "-Xlinker", "__TEXT",
                    "-Xlinker", "__info_plist",
                    "-Xlinker", "Sources/CastDock/Info.plist",
                ], .when(platforms: [.macOS])),
            ]
        ),
        .testTarget(
            name: "CastDockTests",
            dependencies: [
                "CastDockCore",
                "CastDockUI",
            ],
            path: "Tests/CastDockTests"
        ),
    ]
)
