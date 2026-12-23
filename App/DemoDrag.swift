#if DEBUG
import AppKit

/// A pretend drag, so drops can be tested without a mouse.
final class DemoDrag: NSObject, NSDraggingInfo {
    private static var count = 0
    private let mask: NSDragOperation
    let draggingDestinationWindow: NSWindow?
    let draggingPasteboard = NSPasteboard.withUniqueName()
    let draggingSequenceNumber: Int
    var draggingFormation = NSDraggingFormation.default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1

    init(_ files: [URL], _ mask: NSDragOperation, _ window: NSWindow) {
        self.mask = mask
        draggingDestinationWindow = window
        Self.count += 1
        draggingSequenceNumber = Self.count
        super.init()
        draggingPasteboard.writeObjects(files as [NSURL])
    }

    var draggingSourceOperationMask: NSDragOperation { mask }
    var draggingLocation = NSPoint.zero
    var draggedImageLocation: NSPoint { .zero }
    var draggedImage: NSImage? { nil }
    var draggingSource: Any? { nil }
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    func resetSpringLoading() {}
    func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions = [], for view: NSView?, classes: [AnyClass],
                                searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
                                using block: @escaping (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
}
#endif
