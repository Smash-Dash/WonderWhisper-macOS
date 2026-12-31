// swift-tools-version: 5.10
import PackageDescription

// Telegram's TinyASR speech library, prebuilt from a pinned commit. See README.md.
let package = Package(
  name: "TinyASR",
  platforms: [.macOS("15.0")],
  products: [.library(name: "CTinyASR", targets: ["CTinyASR"])],
  targets: [
    .target(name: "CTinyASR", dependencies: ["libtinyasr"]),
    .binaryTarget(name: "libtinyasr", path: "libtinyasr.xcframework")
  ]
)
