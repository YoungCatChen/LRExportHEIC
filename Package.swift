// swift-tools-version:5.10

import PackageDescription

let package = Package(
  name: "LRExportHEIC",
  platforms: [.macOS("15.0")],
  products: [
    .executable(name: "ConvertToHeic", targets: ["ConvertToHeic"]),
    .executable(name: "hdr-image-tool", targets: ["HDRImageTool"]),
  ],
  dependencies: [
    .package(
      url: "https://github.com/apple/swift-argument-parser.git",
      from: "1.5.0"
    )
  ],
  targets: [
    .executableTarget(
      name: "ConvertToHeic",
      dependencies: [
        "HEIFEncoding",
        .product(name: "ArgumentParser", package: "swift-argument-parser"),
      ],
      path: "ConvertToHeic"
    ),
    .executableTarget(
      name: "HDRImageTool",
      dependencies: ["HEIFEncoding"],
      path: "Tools/HDRImageTool"
    ),
    .target(
      name: "HEIFEncoding",
      path: "HEIFEncoding"
    ),
    .testTarget(
      name: "ConvertToHeicTests",
      dependencies: [
        "ConvertToHeic",
        "HEIFEncoding",
        .product(name: "ArgumentParser", package: "swift-argument-parser"),
      ],
      path: "ConvertToHeicTests"
    ),
  ]
)
