// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "EngineCheck",
    platforms: [.macOS(.v13), .iOS(.v17)],
    dependencies: [.package(name: "DosewaveEngine", path: "..")],
    targets: [
        .testTarget(name: "EngineCheckTests", dependencies: [.product(name: "Dosewave", package: "DosewaveEngine")],
                    path: "Tests")
    ]
)
