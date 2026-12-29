import AppKit
import Foundation
import Testing
@testable import WonderWhisper

/// Each test has a private named pasteboard; the general pasteboard is never touched.
struct BorrowedClipboardTests {
  private static func withClipboard(_ body: (NSPasteboard, BorrowedClipboard) -> Void) {
    let pb = NSPasteboard(name: NSPasteboard.Name("wonderwhisper.tests.\(UUID().uuidString)"))
    defer { pb.releaseGlobally() }
    copy("the user's own copy", to: pb)
    body(pb, BorrowedClipboard())
  }

  private static func copy(_ text: String, to pb: NSPasteboard) {
    pb.clearContents()
    pb.setString(text, forType: .string)
  }

  /// What a paste does with the clipboard.
  private static func paste(_ text: String, on pb: NSPasteboard, _ clipboard: BorrowedClipboard) -> Int {
    let snapshot = clipboard.original(on: pb) ?? PasteboardSnapshot(from: pb)
    copy(text, to: pb)
    return clipboard.borrow(snapshot, for: text, on: pb)
  }

  @Test func onePasteGivesTheClipboardBack() {
    Self.withClipboard { pb, clipboard in
      let paste = Self.paste("first dictation", on: pb, clipboard)
      clipboard.giveBack(paste, to: pb)
      #expect(pb.string(forType: .string) == "the user's own copy")
      #expect(clipboard.original(on: pb) == nil)
    }
  }

  @Test func aSecondPasteBeforeTheFirstGaveItBackStillReturnsTheUsersCopy() {
    Self.withClipboard { pb, clipboard in
      let first = Self.paste("first dictation", on: pb, clipboard)
      let second = Self.paste("second dictation", on: pb, clipboard)
      clipboard.giveBack(first, to: pb)
      #expect(pb.string(forType: .string) == "second dictation")
      clipboard.giveBack(second, to: pb)
      #expect(pb.string(forType: .string) == "the user's own copy")
    }
  }

  /// Paste Last after an unconfirmed paste: the first one's time is up while the second still
  /// needs the same text on the clipboard.
  @Test func theSameTextPastedAgainKeepsTheClipboardUntilItsOwnTimeIsUp() {
    Self.withClipboard { pb, clipboard in
      let first = Self.paste("a dictation", on: pb, clipboard)
      let second = Self.paste("a dictation", on: pb, clipboard)
      clipboard.giveBack(first, to: pb)
      #expect(pb.string(forType: .string) == "a dictation")
      clipboard.giveBack(second, to: pb)
      #expect(pb.string(forType: .string) == "the user's own copy")
    }
  }

  @Test func somethingCopiedMeanwhileIsNeverReplaced() {
    Self.withClipboard { pb, clipboard in
      let first = Self.paste("first dictation", on: pb, clipboard)
      Self.copy("copied since", to: pb)
      #expect(clipboard.original(on: pb) == nil)
      clipboard.giveBack(first, to: pb)
      #expect(pb.string(forType: .string) == "copied since")
    }
  }
}
