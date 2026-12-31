import CTinyASR
import Foundation
import Testing
@testable import WonderWhisper

/// The linked C library itself, as far as it goes without a model: its version, and that missing
/// and damaged files give an error. `TinyASRModelE2ETests` runs it with real packs.
struct TinyASRModelsTests {
  @Test func theLinkedLibraryIsTheVersionTheAppWasWrittenFor() {
    #expect(tinyasr_version() == 10)
  }

  @Test func theLibraryTakesNoModelForAnAnswer() {
    #expect(tinyasr_use_gcd(nil) >= 1)
    #expect(tinyasr_lang_count(nil) == 0)
    tinyasr_free(nil)
    tinyasr_session_free(nil)
    tinyasr_file_free(nil)
  }

  private func loadError(_ store: TinyASRModelStore) -> TinyASRError? {
    do {
      _ = try TinyASRModels(pack: .english, store: store)
      return nil
    } catch { return error as? TinyASRError }
  }

  @Test func missingFilesAreAnError() throws {
    guard case .loadFailed(let reason)? = loadError(TinyASRFixture.store()) else {
      Issue.record("no load error")
      return
    }
    #expect(!reason.isEmpty)
  }

  /// Right names and sizes, but no model in them; many at once, as the library may be used.
  @Test func damagedFilesAreAnErrorOnEveryThread() async throws {
    let store = TinyASRFixture.store()
    defer { try? FileManager.default.removeItem(at: store.directory) }
    try TinyASRFixture.fill(TinyASRPack.english.files, in: store)
    #expect(store.isInstalled(.english))
    let failures = await withTaskGroup(of: Bool.self) { group in
      for _ in 0..<8 {
        group.addTask {
          (try? await TinyASRWork().run { try TinyASRModels(pack: .english, store: store) }) == nil
        }
      }
      return await group.reduce(0) { $0 + ($1 ? 1 : 0) }
    }
    #expect(failures == 8)
  }
}
