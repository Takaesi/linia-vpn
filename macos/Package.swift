// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "Linia",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Linia", targets: ["Linia"]),
        .executable(name: "LiniaTunnel", targets: ["LiniaTunnel"])
    ],
    targets: [
        .target(name: "LiniaKit"),
        .executableTarget(name: "Linia", dependencies: ["LiniaKit"]),
        .executableTarget(name: "LiniaTunnel", dependencies: ["LiniaKit"]),
        .executableTarget(name: "LiniaCheck", dependencies: ["LiniaKit"], path: "Tests")
    ]
)
