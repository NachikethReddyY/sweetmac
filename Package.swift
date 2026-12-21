// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "Sweetmac",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "Sweetmac"),
        .testTarget(name: "SweetmacTests", dependencies: ["Sweetmac"])
    ]
)
