// swift-tools-version: 6.0
import PackageDescription

var products: [Product] = [.library(name: "HoneybaitCore", targets: ["HoneybaitCore"])]
var targets: [Target] = [
    .systemLibrary(name: "CSQLite", pkgConfig: "sqlite3", providers: [.apt(["libsqlite3-dev"])]),
    .target(name: "CFileSafety"),
    .target(name: "HoneybaitCore", dependencies: ["CSQLite", "CFileSafety"]),
    .testTarget(name: "HoneybaitCoreTests", dependencies: ["HoneybaitCore"])
]
#if os(macOS)
products += [.executable(name: "honeybait", targets: ["HoneybaitApp"]),
             .library(name: "HoneybaitUI", targets: ["HoneybaitUI"]),
             .executable(name: "honeybaitrun", targets: ["HoneybaitRun"])]
targets += [
    .target(name: "CNativeES", linkerSettings: [.linkedLibrary("EndpointSecurity"), .linkedLibrary("bsm")]),
    .target(name: "HoneybaitIPC", dependencies: ["HoneybaitCore"],
            linkerSettings: [.linkedFramework("Security")]),
    .target(name: "HoneybaitMonitor", dependencies: ["HoneybaitCore", "HoneybaitIPC", "CNativeES"],
            linkerSettings: [.linkedFramework("SystemConfiguration")]),
    .executableTarget(name: "HoneybaitRun"),
    .target(name: "HoneybaitUI", dependencies: ["HoneybaitIPC", "HoneybaitCore"]),
    .executableTarget(name: "HoneybaitApp", dependencies: ["HoneybaitUI", "HoneybaitMonitor"])
]
#endif
let package = Package(name: "honeybait", platforms: [.macOS("26.0")], products: products,
                      targets: targets, swiftLanguageModes: [.v6])
