// swift-tools-version: 6.0
import PackageDescription

var products: [Product] = [.library(name: "honeybaitcore", targets: ["honeybaitcore"])]
var targets: [Target] = [
    .systemLibrary(name: "CSQLite", pkgConfig: "sqlite3", providers: [.apt(["libsqlite3-dev"])]),
    .target(name: "CFileSafety"),
    .target(name: "honeybaitcore", dependencies: ["CSQLite", "CFileSafety"]),
    .testTarget(name: "honeybaitcoretests", dependencies: ["honeybaitcore"])
]
#if os(macOS)
products += [.executable(name: "honeybait", targets: ["honeybaitapp"]),
             .library(name: "honeybaitui", targets: ["honeybaitui"]),
             .executable(name: "honeybaitrun", targets: ["honeybaitrun"])]
targets += [
    .target(name: "CNativeES", linkerSettings: [.linkedLibrary("EndpointSecurity"), .linkedLibrary("bsm")]),
    .target(name: "honeybaitipc", dependencies: ["honeybaitcore"],
            linkerSettings: [.linkedFramework("Security")]),
    .target(name: "honeybaitmonitor", dependencies: ["honeybaitcore", "honeybaitipc", "CNativeES"],
            linkerSettings: [.linkedFramework("SystemConfiguration")]),
    .executableTarget(name: "honeybaitrun"),
    .target(name: "honeybaitui", dependencies: ["honeybaitipc", "honeybaitcore"]),
    .executableTarget(name: "honeybaitapp", dependencies: ["honeybaitui", "honeybaitmonitor"])
]
#endif
let package = Package(name: "honeybait", platforms: [.macOS("26.0")], products: products,
                      targets: targets, swiftLanguageModes: [.v6])
