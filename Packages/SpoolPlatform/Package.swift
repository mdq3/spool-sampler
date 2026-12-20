// swift-tools-version: 6.0
import PackageDescription

/// The platform edges of the app: everything that differs between iOS and macOS lives here, so the app's own sources
/// need no `#if os` and no UIKit / AppKit. Each file that is for one platform only is inside `#if os(...)`, in that
/// platform's folder.
let package = Package(
    name: "SpoolPlatform",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [
        .library(name: "AudioHost", targets: ["AudioHost"]),
        .library(name: "PlatformUI", targets: ["PlatformUI"]),
    ],
    dependencies: [
        .package(path: "../SamplerCore"),
    ],
    targets: [
        /// Runs the DSP core on the device's audio hardware: the audio session or devices, the I/O callbacks, the mic.
        .target(
            name: "AudioHost",
            dependencies: [.product(name: "SamplerCore", package: "SamplerCore")]
        ),
        /// Small SwiftUI pieces built on UIKit / AppKit: colours, images, gesture recognizers, system links.
        .target(name: "PlatformUI"),
        .testTarget(name: "AudioHostTests", dependencies: ["AudioHost"]),
    ]
)
