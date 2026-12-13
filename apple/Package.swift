// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "NotizenSync",
    platforms: [
        .macOS(.v14),
        .iOS(.v17)
    ],
    products: [
        .library(name: "NotizenCore", targets: ["NotizenCore"]),
        .executable(name: "NotizenSyncMac", targets: ["NotizenSyncApp"])
    ],
    targets: [
        .target(
            name: "NotizenCore",
            path: "Sources/NotizenCore",
            linkerSettings: [
                .linkedLibrary("sqlite3")
            ]
        ),
        .executableTarget(
            name: "NotizenSyncApp",
            dependencies: ["NotizenCore"],
            path: "Sources/NotizenSyncApp"
        ),
        .testTarget(
            name: "NotizenCoreTests",
            dependencies: ["NotizenCore"],
            path: "Tests/NotizenCoreTests"
        )
    ]
)
