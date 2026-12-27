import AppKit

/// Text dragged from another app and let go over a view, without a mouse.
@MainActor
final class ScriptedDrop: NSObject, @preconcurrency NSDraggingInfo {
  let draggingPasteboard: NSPasteboard
  let draggingLocation: NSPoint
  let draggingDestinationWindow: NSWindow?

  init(_ pasteboard: NSPasteboard, at location: NSPoint, in window: NSWindow) {
    draggingPasteboard = pasteboard
    draggingLocation = location
    draggingDestinationWindow = window
  }

  let draggingSourceOperationMask: NSDragOperation = .copy
  var draggedImageLocation: NSPoint { draggingLocation }
  let draggedImage: NSImage? = nil
  let draggingSource: Any? = nil
  let draggingSequenceNumber = 1
  var draggingFormation = NSDraggingFormation.default
  var animatesToDestination = false
  var numberOfValidItemsForDrop = 1
  let springLoadingHighlight = NSSpringLoadingHighlight.none

  func slideDraggedImage(to screenPoint: NSPoint) {}
  func resetSpringLoading() {}
  func enumerateDraggingItems(
    options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass],
    searchOptions: [NSPasteboard.ReadingOptionKey: Any],
    using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
  ) {}
}
