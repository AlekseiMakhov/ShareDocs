// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "ShareKit",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "ShareCore", targets: ["ShareCore"]),
        .library(name: "ShareTransfer", targets: ["ShareTransfer"]),
    ],
    targets: [
        .target(name: "ShareCore"),
        .target(name: "ShareNet", dependencies: ["ShareCore"]),
        .target(name: "ShareTransfer", dependencies: ["ShareCore", "ShareNet"]),
        .testTarget(name: "ShareCoreTests", dependencies: ["ShareCore"]),
        .testTarget(name: "ShareNetTests", dependencies: ["ShareNet"]),
        .testTarget(name: "ShareTransferTests", dependencies: ["ShareTransfer"]),
    ],
    swiftLanguageModes: [.v6]
)
