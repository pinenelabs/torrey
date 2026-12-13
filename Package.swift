// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Torrey",
    platforms: [.macOS("26.0"), .iOS("26.0")],
    products: [
        .library(name: "Torrey", targets: ["Torrey"]),
        .library(name: "TorreyEditor", targets: ["TorreyEditor"]),
        .library(name: "TorreySyntax", targets: ["TorreySyntax"])
    ],
    dependencies: [
        .package(url: "https://github.com/swiftlang/swift-markdown.git", .upToNextMinor(from: "0.9.0"))
    ],
    targets: [
        .target(name: "TorreySyntax", dependencies: [.product(name: "Markdown", package: "swift-markdown")]),
        .target(name: "Torrey", dependencies: ["TorreySyntax"]),
        .target(name: "TorreyEditor", dependencies: ["Torrey"]),
        .testTarget(name: "TorreyEditorTests", dependencies: ["TorreyEditor"]),
        .testTarget(name: "TorreyTests", dependencies: ["Torrey", "TorreySyntax"])
    ],
    swiftLanguageModes: [.v6]
)
