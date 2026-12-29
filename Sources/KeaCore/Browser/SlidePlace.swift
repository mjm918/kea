import CoreGraphics

/// Where a view is on its way from one place in the window to another, told by its size alone.
///
/// While a side panel slides, a page's place and size change together. The size is known at once, the place only
/// after the window has laid itself out, a frame later. Both move in step, so the size tells how far along it is.
public enum SlidePlace {
    /// The place that goes with `size` on the way from `from` to `to`.
    public static func now(from: CGRect, to: CGRect, size: CGSize) -> CGRect {
        let wide = to.width - from.width, tall = to.height - from.height
        let way: CGFloat
        if abs(wide) >= abs(tall), abs(wide) > 0.5 {
            way = (size.width - from.width) / wide
        } else if abs(tall) > 0.5 {
            way = (size.height - from.height) / tall
        } else {
            way = 1
        }
        return CGRect(x: from.minX + (to.minX - from.minX) * way, y: from.minY + (to.minY - from.minY) * way,
                      width: size.width, height: size.height)
    }

    /// The frame, inside a view at `now`, that keeps something at `held` in the window. Places are measured from the
    /// window's top left; the frame from the view's bottom left, as AppKit does.
    public static func frame(holding held: CGRect, in now: CGRect) -> CGRect {
        let left = covering(held.minX - now.minX, length: held.width, room: now.width)
        let top = covering(held.minY - now.minY, length: held.height, room: now.height)
        return CGRect(x: left, y: now.height - top - held.height, width: held.width, height: held.height)
    }

    /// Bare at one end and cut off at the other: it slides along until one of the two is gone. Else it stays.
    static func covering(_ start: CGFloat, length: CGFloat, room: CGFloat) -> CGFloat {
        let over = start + length - room
        if start > 0, over > 0 { return start - min(start, over) }
        if start < 0, over < 0 { return start + min(-start, -over) }
        return start
    }
}
