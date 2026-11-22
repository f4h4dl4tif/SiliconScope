// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "SiliconScope",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "SiliconScopeCore", targets: ["SiliconScopeCore"]),
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.0.0"),
    ],
    targets: [
        // Tiny, dependency-free, app-extension-safe: shared between the app and the widget.
        .target(
            name: "SiliconScopeShared",
            path: "Sources/SiliconScopeShared",
            swiftSettings: [.unsafeFlags(["-application-extension"])]
        ),
        // C bridge for the AppleSMC user client (system power sensor; temperatures/fans later).
        .target(
            name: "SMCBridge",
            path: "Sources/SMCBridge",
            linkerSettings: [.linkedFramework("IOKit")]
        ),
        // Samplers + history store. Reusable by a future CLI / Prometheus exporter.
        .target(
            name: "SiliconScopeCore",
            dependencies: [
                "SiliconScopeShared",
                "SMCBridge",
                .product(name: "GRDB", package: "GRDB.swift"),
            ],
            path: "Sources/SiliconScopeCore"
        ),
        .executableTarget(
            name: "SiliconScope",
            dependencies: ["SiliconScopeCore", "SiliconScopeShared"],
            path: "Sources/SiliconScope"
        ),
        // Packaged into SiliconScope.app/Contents/PlugIns/SiliconScopeWidget.appex by build.sh
        .executableTarget(
            name: "SiliconScopeWidget",
            dependencies: ["SiliconScopeShared"],
            path: "Sources/SiliconScopeWidget",
            swiftSettings: [.unsafeFlags(["-application-extension"])],
            linkerSettings: [.unsafeFlags(["-Xlinker", "-application_extension",
                                            // Xcode adds this for app extensions; without it the widget traps on launch.
                                            "-Xlinker", "-e", "-Xlinker", "_NSExtensionMain"])]
        ),
    ]
)
