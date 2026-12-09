// swift-tools-version:5.9
//
// SlowScan: a native macOS SSTV transceiver with Hamlib rig control.
//
// Targets
//   SSTVCore        Portable SSTV engine (modes, encoder, decoder, DSP, WAV/PNG I/O).
//                   Foundation only, so it builds and tests on macOS and Linux.
//   HamlibControl   rigctld network client and rigctld process manager.
//   sstvcli         Command-line encoder/decoder/self-test built on SSTVCore.
//   SlowScan        The SwiftUI macOS application (macOS only).
//
import PackageDescription

var products: [Product] = [
    .library(name: "SSTVCore", targets: ["SSTVCore"]),
    .library(name: "HamlibControl", targets: ["HamlibControl"]),
    .executable(name: "sstvcli", targets: ["sstvcli"]),
]

var targets: [Target] = [
    // The DSP is optimised even in Debug builds so the app stays real-time when run from Xcode.
    .target(name: "SSTVCore", path: "Sources/SSTVCore",
            swiftSettings: [.unsafeFlags(["-O"], .when(configuration: .debug))]),
    .target(name: "HamlibControl", path: "Sources/HamlibControl"),
    .executableTarget(name: "sstvcli", dependencies: ["SSTVCore"], path: "Sources/sstvcli"),
    .testTarget(name: "SSTVCoreTests", dependencies: ["SSTVCore"], path: "Tests/SSTVCoreTests"),
    .testTarget(name: "HamlibControlTests", dependencies: ["HamlibControl"], path: "Tests/HamlibControlTests"),
]

#if os(macOS)
products.append(.executable(name: "SlowScan", targets: ["SlowScan"]))
targets.append(
    .executableTarget(
        name: "SlowScan",
        dependencies: ["SSTVCore", "HamlibControl"],
        path: "Sources/SlowScan"
    )
)
#endif

let package = Package(
    name: "SlowScan",
    platforms: [.macOS(.v14)],
    products: products,
    targets: targets
)
