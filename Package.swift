// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "honeybait",
    platforms: [.macOS("26.0")],
    products: [
        .library(name: "HoneybaitCore", targets: ["HoneybaitCore"]),
        .executable(name: "honeybait", targets: ["HoneybaitApp"]),
        .library(name: "HoneybaitUI", targets: ["HoneybaitUI"]),
        .executable(name: "honeybaitrun", targets: ["HoneybaitRun"])
    ],
    targets: [
        .systemLibrary(name: "CSQLite"),
        .target(name: "CFileSafety"),
        .target(name: "HoneybaitCore", dependencies: ["CSQLite", "CFileSafety"]),
        .testTarget(name: "HoneybaitCoreTests", dependencies: ["HoneybaitCore"]),
        .target(name: "CNativeES", linkerSettings: [.linkedLibrary("EndpointSecurity"), .linkedLibrary("bsm")]),
        .target(name: "HoneybaitIPC", dependencies: ["HoneybaitCore"],
                linkerSettings: [.linkedFramework("Security")]),
        .target(name: "HoneybaitMonitor", dependencies: ["HoneybaitCore", "HoneybaitIPC", "CNativeES"],
                linkerSettings: [.linkedFramework("SystemConfiguration")]),
        .executableTarget(name: "HoneybaitRun"),
        .target(name: "HoneybaitUI", dependencies: ["HoneybaitIPC", "HoneybaitCore"]),
        .executableTarget(name: "HoneybaitApp", dependencies: ["HoneybaitUI", "HoneybaitMonitor"])
    ],
    swiftLanguageModes: [.v6]
)
