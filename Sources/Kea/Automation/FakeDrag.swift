#if DEBUG
import AppKit

/// A drag made up for tests: files held over a point of the window. No mouse is moved.
final class FakeDrag: NSObject, NSDraggingInfo {
    private let window: NSWindow
    private let board: NSPasteboard
    private let point: NSPoint
    private static var count = 9000
    private let number: Int

    init(window: NSWindow, board: NSPasteboard, point: NSPoint) {
        self.window = window
        self.board = board
        self.point = point
        Self.count += 1
        number = Self.count
    }

    var draggingDestinationWindow: NSWindow? { window }
    var draggingSourceOperationMask: NSDragOperation { [.copy, .link, .generic, .move] }
    var draggingLocation: NSPoint { point }
    var draggedImageLocation: NSPoint { point }
    var draggedImage: NSImage? { nil }
    var draggingPasteboard: NSPasteboard { board }
    var draggingSource: Any? { nil }
    var draggingSequenceNumber: Int { number }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions = [], for view: NSView?, classes: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:], using block: @escaping (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func resetSpringLoading() {}
}

/// AppKit catches an error thrown under an event and carries on without a word. A test copy writes
/// each one down as it is thrown, so the log says what went wrong.
enum DebugExceptions {
    static func watch() {
        _ = objc_setExceptionPreprocessor { thrown in
            if let error = thrown as? NSException {
                let lines = Thread.callStackSymbols.dropFirst(2).prefix(22).joined(separator: "\n")
                FileHandle.standardError.write(Data("ObjC exception: \(error.name.rawValue): \(error.reason ?? "-")\n\(lines)\n".utf8))
            }
            return thrown
        }
    }
}
#endif
