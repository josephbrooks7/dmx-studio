// swift-tools-version:5.7
import PackageDescription

let package = Package(
    name: "DMXStudio",
    platforms: [.macOS(.v12)],   // macOS Monterey and newer
    targets: [
        .executableTarget(name: "DMXStudio", dependencies: ["HairCore"], path: "Sources/DMXStudio"),
        // the hair builder as plain Swift (also builds on Linux) and its test tool for fast hair renders
        .target(name: "HairCore", path: "Sources/HairCore"),
        .executableTarget(name: "hairtest", dependencies: ["HairCore"], path: "Sources/HairTest"),
        // "Install DMX Studio": the small installer that downloads the full app
        .executableTarget(name: "DMXInstaller", path: "Sources/DMXInstaller")
    ]
)
