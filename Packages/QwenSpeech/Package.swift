// swift-tools-version: 5.10
import PackageDescription

// The Qwen speech part of speech-swift, kept here so the app can use a newer MLX. See README.md.
let package = Package(
  name: "QwenSpeech",
  platforms: [.macOS("15.0")],
  products: [
    .library(name: "Qwen3ASR", targets: ["Qwen3ASR"]),
    .library(name: "AudioCommon", targets: ["AudioCommon"])
  ],
  dependencies: [
    // 0.33.1 plus mlx-swift#537. Without it MLX's debug-only checks run in Release builds too, and
    // Qwen speech takes 30% longer. Use the next release that has it.
    .package(
      url: "https://github.com/ml-explore/mlx-swift",
      revision: "5062160f61fc7e5d9e0612ad507f3b412085200b"),
    .package(url: "https://github.com/huggingface/swift-transformers", exact: "1.3.4")
  ],
  targets: [
    .target(
      name: "AudioCommon",
      dependencies: [.product(name: "Hub", package: "swift-transformers")]
    ),
    .target(
      name: "MLXCommon",
      dependencies: [
        "AudioCommon",
        .product(name: "MLX", package: "mlx-swift"),
        .product(name: "MLXNN", package: "mlx-swift"),
        .product(name: "MLXFast", package: "mlx-swift")
      ]
    ),
    .target(
      name: "Qwen3ASR",
      dependencies: [
        "AudioCommon",
        "MLXCommon",
        .product(name: "MLX", package: "mlx-swift"),
        .product(name: "MLXNN", package: "mlx-swift"),
        .product(name: "MLXFast", package: "mlx-swift")
      ]
    )
  ]
)
