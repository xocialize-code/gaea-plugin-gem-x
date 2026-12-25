// swift-tools-version: 6.2
import PackageDescription

// gaea-plugin-gem-x: NVIDIA's GEM-X (NVlabs/GEM-X) as a Gaea plugin on MES Motion 0.1's motion.capture: a video of one
// person to a VRM Animation clip. One worker executable built on GaeaPluginKit over mlx-gemx-swift's MLXGEMX package,
// packaged as a signed .gaeaplugin by scripts/build-plugin.sh. AB-P-0022, step 8.
//
// GAEA_PLUGIN_KIT_PATH and GEMX_SWIFT_PATH point at local checkouts while you work on them. Both are needed for now:
// GaeaPluginKit 0.17.0, mlx-engine-swift 0.88.0 and mlx-gemx-swift aren't released (README, Versions).
let kitPath = Context.environment["GAEA_PLUGIN_KIT_PATH"]
let gemxPath = Context.environment["GEMX_SWIFT_PATH"]

let package = Package(
    name: "gaea-plugin-gem-x",
    platforms: [.macOS(.v26)], // mlx-engine-swift's MLXToolKit requires macOS 26
    dependencies: [
        kitPath.map { .package(path: $0) }
            ?? .package(url: "https://github.com/xocialize-code/gaea-plugin-kit.git", from: "0.17.0"),
        gemxPath.map { .package(path: $0) }
            ?? .package(url: "https://github.com/xocialize/mlx-gemx-swift.git", exact: "0.1.0"),
        // mlx-engine-swift 0.88.0 (contract 1.72.0, the first with motionCapture), which Gaea decodes from 1.18.0. Pinned
        // exactly: a later 0.x could add fields to the worker's memory report that GPP v1's closed schema doesn't carry.
        .package(url: "https://github.com/xocialize/mlx-engine-swift.git", exact: "0.88.0"),
        // The fleet's mlx-swift fork (AB-D-0264). A root line naming ml-explore's URL would win and drop the patch.
        .package(url: "https://github.com/xocialize/mlx-swift", exact: "0.33.2"),
    ],
    targets: [
        .target(
            name: "GEMXPlugin",
            dependencies: [
                .product(name: "GaeaPluginKit", package: "gaea-plugin-kit"),
                .product(name: "MLXGEMX", package: "mlx-gemx-swift"),
                .product(name: "MLXToolKit", package: "mlx-engine-swift"),
            ]
        ),
        .executableTarget(
            name: "gaea-gem-x-worker",
            dependencies: ["GEMXPlugin", .product(name: "GaeaPluginKit", package: "gaea-plugin-kit")]
        ),
        // gem-x-inproc is not part of the plugin: it runs the same package and request in-process through MLXServeEngine, as
        // the reference a run through Gaea is compared against.
        .executableTarget(
            name: "gem-x-inproc",
            dependencies: [
                "GEMXPlugin",
                .product(name: "GaeaProtocol", package: "gaea-plugin-kit"),
                .product(name: "GaeaPluginKit", package: "gaea-plugin-kit"),
                .product(name: "MLXGEMX", package: "mlx-gemx-swift"),
                .product(name: "MLXToolKit", package: "mlx-engine-swift"),
                .product(name: "MLXServeCore", package: "mlx-engine-swift"),
            ]
        ),
        .testTarget(
            name: "GEMXPluginTests",
            dependencies: [
                "GEMXPlugin",
                .product(name: "GaeaProtocol", package: "gaea-plugin-kit"),
                .product(name: "GaeaPluginKit", package: "gaea-plugin-kit"),
                .product(name: "MLXGEMX", package: "mlx-gemx-swift"),
                .product(name: "MLXToolKit", package: "mlx-engine-swift"),
            ]
        ),
    ]
)
