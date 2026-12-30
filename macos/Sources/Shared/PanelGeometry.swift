import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// Accessibility uses a top-left origin relative to the menu-bar display.
/// AppKit uses a bottom-left origin. Both APIs report points, including on Retina.
enum PanelGeometry {
    static func fromAccessibility(_ rect: CGRect, primaryTop: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: primaryTop - rect.maxY, width: rect.width, height: rect.height)
    }

    static func destination(for dialog: CGRect, screens: [CGRect]) -> CGRect? {
        func area(_ frame: CGRect) -> CGFloat {
            let hit = frame.intersection(dialog)
            return hit.isNull ? 0 : hit.width * hit.height
        }
        guard let best = screens.max(by: { area($0) < area($1) }), area(best) > 0 else {
            return nil
        }
        return best
    }

    /// The file rows must be *inside* the live chooser for a stationary
    /// mouse gesture. Stay clear of its sidebar, toolbar and native buttons.
    static func insetList(dialog: CGRect, visible: CGRect, fileCount: Int) -> CGRect? {
        guard dialog.width >= 478, dialog.height >= 362, !visible.isEmpty else { return nil }
        let interior = CGRect(x: dialog.minX + 184, y: dialog.minY + 72,
                              width: dialog.width - 202, height: dialog.height - 130)
        let area = interior.intersection(visible.insetBy(dx: 6, dy: 6))
        guard area.width >= 276, area.height >= 232 else { return nil }
        let width = min(326, area.width.rounded(.down))
        let height = min(area.height.rounded(.down), 174 + 48 * CGFloat(min(10, max(2, fileCount))))
        return CGRect(x: area.maxX - width, y: area.maxY - height, width: width, height: height)
    }

    static func matchesWindow(_ bounds: CGRect, expected: CGRect) -> Bool {
        guard !bounds.isEmpty, !expected.isEmpty else { return false }
        return abs(bounds.minX - expected.minX) <= 1 && abs(bounds.minY - expected.minY) <= 1
            && abs(bounds.maxX - expected.maxX) <= 1 && abs(bounds.maxY - expected.maxY) <= 1
    }

    static func place(
        dialog: CGRect, visible: CGRect, folded: Bool,
        button: CGRect?, fileCount: Int
    ) -> CGRect {
        let space = visible.insetBy(dx: 6, dy: 6)
        func fit(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect {
            let w = min(width, space.width)
            let h = min(height, space.height)
            let left = min(max(space.minX, x), space.maxX - w)
            let bottom = min(max(space.minY, y), space.maxY - h)
            return CGRect(x: left.rounded(), y: bottom.rounded(), width: w, height: h)
        }
        if folded {
            // Do not cover the panel's native file type, Cancel or Open controls.
            let w: CGFloat = 108
            let h: CGFloat = 32
            let y = (button?.midY ?? dialog.minY + 28) - h / 2
            if dialog.maxX + w + 6 <= space.maxX {
                return fit(dialog.maxX + 6, y, w, h)
            }
            if dialog.minX - w - 6 >= space.minX {
                return fit(dialog.minX - w - 6, y, w, h)
            }
            if dialog.minY - h - 6 >= space.minY {
                return fit(dialog.midX - w / 2, dialog.minY - h - 6, w, h)
            }
            // A maximized sheet may occupy the entire display. Stay clear of
            // the controls in the lower right in this last-resort placement.
            return fit(dialog.midX - w / 2, dialog.maxY + 6, w, h)
        }
        let width: CGFloat = 326
        let height = min(space.height, 174 + 48 * CGFloat(min(10, max(3, fileCount))))
        let rightSpace = space.maxX - dialog.maxX
        let leftSpace = dialog.minX - space.minX
        let right = rightSpace >= width + 8 || (leftSpace < width + 8 && rightSpace > leftSpace)
        let x = right ? dialog.maxX + 8 : dialog.minX - width - 8
        return fit(x, dialog.maxY - height, width, height)
    }
}
