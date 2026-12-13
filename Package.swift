// swift-tools-version: 6.2
import PackageDescription
import Foundation

let vendorLib = Context.packageDirectory + "/Vendor/lib"   // contiene espacio: UN solo elemento de array

// Swift Testing macro plugin: with Command Line Tools only, SwiftPM sometimes fails to find it on incremental
// builds ("plugin for module 'TestingMacros' not found"). Passing the path explicitly is harmless and fixes it.
let testingPlugins = "/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing"
let testSwiftSettings: [SwiftSetting] = FileManager.default.fileExists(atPath: testingPlugins)
    ? [.unsafeFlags(["-plugin-path", testingPlugins])] : []

let package = Package(
    name: "Nimbo", defaultLocalization: "es",
    platforms: [.macOS("27.0")],
    products: [.executable(name: "Nimbo", targets: ["NimboApp"])],
    targets: [
        .target(name: "CCurlShim", linkerSettings: [.linkedLibrary("curl")]),
        .target(name: "CLibSSH2", linkerSettings: [
            .unsafeFlags(["-L", vendorLib]),
            .linkedLibrary("ssh2"), .linkedLibrary("ssl"), .linkedLibrary("crypto"), .linkedLibrary("z"),
        ]),
        .target(name: "NimboCore", dependencies: ["CCurlShim", "CLibSSH2"],
                resources: [.process("Resources")]),
        .executableTarget(name: "NimboApp", dependencies: ["NimboCore"],
            resources: [.process("Resources")],
            swiftSettings: [.defaultIsolation(MainActor.self),
                            .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
                            .enableUpcomingFeature("InferIsolatedConformances")]),
        .testTarget(name: "NimboCoreTests", dependencies: ["NimboCore"], swiftSettings: testSwiftSettings),
    ]
)
