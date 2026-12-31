# TinyASR

[TinyASR](https://github.com/dkaraush/tinyasr), Telegram's speech recognition library in Rust, prebuilt
for the app. The checked-in library means that building the app, CI and `Scripts/release.sh` need
no Rust and download nothing for it.

- **Source:** commit `c2e03f26442ab2e4b9e14c3919a85eede2f86d84` (library version 10). Upstream has no
  tags. Nothing in it was changed.
- **Licence:** Apache 2.0. See [LICENSE](LICENSE). Upstream has no NOTICE file. The library uses no
  other code than Rust's standard library (MIT or Apache 2.0).
- **Built with:** Rust 1.101.0, macOS 15.0 and later, Apple Silicon only, like the app.
- **`libtinyasr.a` SHA-256:** `7aa6cc2795f60043a1ee7e005e157b05cc78015f026f3a64bfe4e7c489ce1530`

`Scripts/build-tinyasr.sh --verify` builds it again from that commit and compares: the result is the
same to the byte. Without `--verify` it replaces the library.

## What is here

- **`libtinyasr.xcframework`:** the static library. It shows the 26 `tinyasr_*` functions of the
  header and nothing else, because FluidAudio brings a Rust library of its own and two Rust runtimes
  under the same names don't link. It also has no unwind handler: an app can hold three, and C++,
  Objective-C and FluidAudio's library take them.
- **`CTinyASR`:** the upstream header as it is, and `tinyasr_use_gcd`, which has the library share
  its work out over Grand Central Dispatch, one task for each performance core.

## Models

They are not here. The app downloads them from
[TelegramMessenger/TinyASR](https://huggingface.co/TelegramMessenger/TinyASR) at one commit and
checks each file's SHA-256 (`WonderWhisper/TinyASR/TinyASRPack.swift`). Apache 2.0; the speech
detector (Silero VAD) is MIT. Upstream's language detector (`tinylid`) is not used.
