// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SamplerCore",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [
        .library(name: "SamplerCore", targets: ["SamplerCore"]),
    ],
    targets: [
        .target(
            name: "SamplerCore",
            path: "Sources/SamplerCore"
        ),
        .testTarget(
            name: "SamplerCoreTests",
            dependencies: ["SamplerCore"],
            path: "Tests/SamplerCoreTests"
        ),
    ],
    cxxLanguageStandard: .cxx20
)
