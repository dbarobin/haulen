// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "HaulenKit",
    defaultLocalization: "en",
    platforms: [.macOS(.v14)],
    products: [.library(name: "HaulenKit", targets: ["HaulenCore", "HaulenEngine", "HaulenUI"])],
    targets: [
        // Models and rules. No processes and no network.
        .target(name: "HaulenCore"),
        // aria2c, yt-dlp, ffmpeg and everything else that talks to the system.
        .target(name: "HaulenEngine", dependencies: ["HaulenCore"]),
        .target(name: "HaulenUI", dependencies: ["HaulenCore", "HaulenEngine"]),
        .testTarget(name: "HaulenCoreTests", dependencies: ["HaulenCore"]),
        .testTarget(name: "HaulenEngineTests", dependencies: ["HaulenEngine"]),
        .testTarget(name: "HaulenUITests", dependencies: ["HaulenUI"]),
    ],
    swiftLanguageModes: [.v6]
)
