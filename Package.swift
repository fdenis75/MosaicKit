// swift-tools-version: 6.2
// The swift-tools-version declares the minimum version of Swift required to build this package.

import PackageDescription

let package = Package(
    name: "MosaicKit",
    platforms: [.macOS(.v26), .iOS(.v26), .macCatalyst(.v26)],
    products: [
        .library(
            name: "MosaicKit",
            targets: ["MosaicKit"]
        ),
        // Opt-in WebP support: libwebp is compiled only for clients that link
        // this product, which then call `MosaicKitWebP.register()` at startup.
        .library(
            name: "MosaicKitWebP",
            targets: ["MosaicKitWebP"]
        )
    ],
    dependencies: [
        .package(url: "https://github.com/samsonjs/SJSAssetExportSession.git", .upToNextMajor(from: "0.4.0")),
        .package(url: "https://github.com/SDWebImage/libwebp-Xcode.git", from: "1.6.0")
    ],
    targets: [
        .target(
            name: "MosaicKit",
            dependencies: [
                .product(name: "SJSAssetExportSession", package: "SJSAssetExportSession")
            ],
            path: "Sources",
            resources: [
                .process("Shaders")
            ]
        ),
        .target(
            name: "MosaicKitWebP",
            dependencies: [
                "MosaicKit",
                .product(name: "libwebp", package: "libwebp-Xcode")
            ],
            path: "SourcesWebP"
        ),
        .testTarget(
            name: "MosaicKitTests",
            dependencies: ["MosaicKit", "MosaicKitWebP"],
            path: "Tests/MosaicKitTests",
            resources: [
                .process("embeddedAsset")
            ]
        )
    ]
)
