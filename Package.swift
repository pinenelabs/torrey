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
        .package(url: "https://github.com/swiftlang/swift-markdown.git", .upToNextMinor(from: "0.9.0")),
        .package(url: "https://github.com/swiftlang/swift-cmark.git", .upToNextMinor(from: "0.9.0"))
    ],
    targets: [
        .target(name: "TorreySyntax", dependencies: [
            .product(name: "Markdown", package: "swift-markdown"),
            // Keep the parser version constraint in the dependency graph when a host resolves Torrey.
            .product(name: "cmark-gfm", package: "swift-cmark")
        ]),
        .target(name: "Torrey", dependencies: ["TorreySyntax"]),
        .target(name: "TorreyEditor", dependencies: ["Torrey", "TorreySyntax"]),
        .testTarget(name: "TorreyEditorTests", dependencies: ["TorreyEditor", "Torrey", "TorreySyntax"]),
        .testTarget(name: "TorreyTests", dependencies: ["Torrey", "TorreySyntax"])
    ],
    swiftLanguageModes: [.v6]
)
