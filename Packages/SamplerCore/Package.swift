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
            path: "Sources/SamplerCore",
            exclude: ["ThirdParty/README.md", "ThirdParty/LICENSE-signalsmith-stretch.txt",
                      "ThirdParty/signalsmith-linear/LICENSE.txt"],
            cxxSettings: [.define("SIGNALSMITH_USE_ACCELERATE")],
            linkerSettings: [.linkedFramework("Accelerate")]
        ),
        .testTarget(
            name: "SamplerCoreTests",
            dependencies: ["SamplerCore"],
            path: "Tests/SamplerCoreTests"
        ),
    ],
    cxxLanguageStandard: .cxx20
)
