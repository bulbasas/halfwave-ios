// swift-tools-version: 5.9
import PackageDescription

// SwiftPM requires each target's sources to live inside its package.
let package = Package(
    name: "DosewaveEngine",
    platforms: [.macOS(.v13), .iOS(.v17)],
    products: [.library(name: "Dosewave", targets: ["Dosewave"])],
    targets: [.target(name: "Dosewave", path: "Dosewave",
                      exclude: ["App", "Health", "Notifications", "Resources/Assets.xcassets", "UI", "InfoPlist.xcstrings", "PrivacyInfo.xcprivacy"],
                      sources: ["Engine", "Presentation"], resources: [.copy("Resources/effect-guide.json"),
                        .copy("Resources/ingredients.json"), .copy("Resources/products.sample.json"),
                        .copy("Resources/publication.lock.json")],
                      swiftSettings: [.define("ENGINE_CHECK")])]
)
