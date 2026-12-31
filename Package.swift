// swift-tools-version: 6.2
import PackageDescription

// FridayCore has no Apple-only code, so it builds and tests on Linux too.
// The app itself (speech, voice, windows) is Mac only.
var products: [Product] = [.library(name: "FridayCore", targets: ["FridayCore"])]
var dependencies: [Package.Dependency] = []
var targets: [Target] = [
    .target(name: "FridayCore"),
    .testTarget(name: "FridayCoreTests", dependencies: ["FridayCore"]),
]

#if os(macOS)
products.append(.executable(name: "Friday", targets: ["Friday"]))
dependencies.append(.package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.18.8"))
targets.append(
    .executableTarget(
        name: "Friday",
        dependencies: ["FridayCore", .product(name: "FluidAudio", package: "FluidAudio")],
        swiftSettings: [.swiftLanguageMode(.v5)]
    )
)
#endif

let package = Package(
    name: "Friday",
    platforms: [.macOS("26.0")],
    products: products,
    dependencies: dependencies,
    targets: targets
)
