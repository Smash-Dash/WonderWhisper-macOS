# QwenSpeech

The part of [speech-swift](https://github.com/soniqo/speech-swift) that runs Qwen3-ASR 0.6B, kept in
this repository because speech-swift asks for exactly `mlx-swift-lm` 3.31.4 and so holds the whole
app on MLX 0.31.

- **Source:** speech-swift v0.0.26, commit `f9af2f34d196eacca85d13fe508d8ed71919671f`
- **Licence:** Apache 2.0, copyright 2025 Ivan Digital. See [LICENSE](LICENSE).

## What was changed

Everything here is a file of that commit under its own path, with these changes:

- **Left out:** every target except `Qwen3ASR`, `AudioCommon` and `MLXCommon`, and in those the files
  the app does not use (Core ML variants, forced aligner, streaming, text preprocessing, audio
  input and output, Hindi catalogue, SentencePiece and others).
- **`Qwen3ASR.swift`:** removed batched transcription, its helpers and the three forwarding functions
  marked "Backward Compatibility".
- **`WeightLoading.swift` (Qwen3ASR):** removed the forced aligner and float decoder loaders.
- **`AudioPreprocessing.swift`:** removed `MelFeatures`, `extractFeaturesRaw` and `processRaw`.
- **`Qwen3ASR+Memory.swift`:** the class no longer names the `ModelMemoryManageable` protocol, whose
  file is left out.
- **`HuggingFaceDownloader.swift` and `HuggingFaceRepoManifest.swift`:** two log lines no longer show
  the model folder's path, which has the user's name in it.
- **`HuggingFaceDownloader.swift` and `HuggingFaceTransfer.swift`:** a download can ask for one
  commit of a repository (`revision`) instead of always the newest files.
- **`Package.swift`:** written new. It pins MLX to the commit of
  [mlx-swift#537](https://github.com/ml-explore/mlx-swift/pull/537), two changes after 0.33.1.
  0.33.1 itself runs MLX's debug-only checks in Release builds, which made Qwen speech 30% slower.

No line that runs during a transcription was changed. Check it with
`git diff --no-index <speech-swift at that commit>/Sources Packages/QwenSpeech/Sources`: apart from
files left out, it shows removed lines and the one changed `extension` line.

## Going back to the package

Once a speech-swift release accepts the MLX version the app uses, this folder can be deleted and the
package used again. Run the Qwen speech checks in `AGENTS.md` before and after.
