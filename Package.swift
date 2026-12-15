// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Tabora",
    defaultLocalization: "ja",
    platforms: [.macOS(.v13)],
    products: [.executable(name: "Tabora", targets: ["Tabora"]),
               .executable(name: "TaboraInstaller", targets: ["TaboraInstaller"])],
    targets: [
        .executableTarget(
            name: "Tabora",
            dependencies: ["TaboraSkyLightBridge", "TaboraInstallKit"],
            resources: [
                .process("Resources")
            ],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("QuartzCore"),
                .linkedFramework("Carbon"),
                .linkedFramework("ServiceManagement")
            ]
        ),
        .target(
            name: "TaboraSkyLightBridge",
            publicHeadersPath: "include",
            linkerSettings: [
                .linkedFramework("ApplicationServices"),
                .linkedFramework("Foundation")
            ]
        ),
        .target(name: "TaboraInstallKit"),
        .executableTarget(name: "TaboraInstaller", dependencies: ["TaboraInstallKit"]),
        .testTarget(
            name: "TaboraTests",
            dependencies: ["Tabora", "TaboraInstallKit"]
        )
    ]
)
