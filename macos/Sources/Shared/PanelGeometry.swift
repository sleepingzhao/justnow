import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// Accessibility uses a top-left origin relative to the menu-bar display.
/// AppKit uses a bottom-left origin. Both APIs report points, including on Retina.
enum PanelGeometry {
    static let listWidth: CGFloat = 326
    static let minListWidth: CGFloat = 248
    static let minListHeight: CGFloat = 232

    private static func listHeight(available: CGFloat, count: Int, minimumRows: Int) -> CGFloat {
        // Header + clipboard + section label + footer take 174 pt.
        // Leave the next row entirely in the scroll view, not half visible.
        let rows = min(10, max(minimumRows, count))
        let fit = ((available - 174) / 48).rounded(.down)
        return min(available, max(minListHeight, 174 + 48 * min(fit, CGFloat(rows))))
    }

    enum SelectionArea: String, CaseIterable {
        case outside, icons, rows, needsSpace
    }

    // The icon centres are 36–39 pt from the left of the companion.
    // Leave the scroll bar and resize border outside the press targets.
    static let iconOverlap: CGFloat = 68
    static let iconPressWidth: CGFloat = 56

    struct Layout {
        let frame: CGRect
        let selection: SelectionArea
        let choices: [SelectionArea]
    }

    static func layout(dialog: CGRect, visible: CGRect, folded: Bool, button: CGRect?,
                       fileCount: Int, needsDrop: Bool, preferred: SelectionArea) -> Layout {
        if needsDrop, !folded {
            let edge = edgeList(dialog: dialog, visible: visible, fileCount: fileCount)
            let inset = insetList(dialog: dialog, visible: visible, fileCount: fileCount)
            if let edge {
                if let inset, preferred == .rows {
                    return Layout(frame: inset, selection: .rows, choices: [.icons, .rows])
                }
                return Layout(frame: edge, selection: .icons, choices: inset == nil ? [.icons] : [.icons, .rows])
            }
            if let inset { return Layout(frame: inset, selection: .rows, choices: [.rows]) }
            // A clipped or very short chooser cannot receive a stationary
            // drop. Resume automatically when enough file area is visible.
            let badge = place(dialog: dialog, visible: visible, folded: true,
                              button: button, fileCount: fileCount, badgeWidth: 160)
            return Layout(frame: badge, selection: .needsSpace, choices: [])
        }
        return Layout(frame: place(dialog: dialog, visible: visible, folded: folded,
                                   button: button, fileCount: fileCount), selection: .outside, choices: [])
    }

    // Keep the same clickable column as the chooser moves. Narrow the
    // labels, then slide the list inward instead of switching to drag-only
    // or mirroring the press onto the chooser's sidebar.
    private static func edgeList(dialog: CGRect, visible: CGRect, fileCount: Int) -> CGRect? {
        let space = visible.insetBy(dx: 6, dy: 6)
        let edge = dialog.maxX.rounded(.down) - iconOverlap
        let width = min(listWidth, max(minListWidth, space.maxX - edge))
        let x = min(edge, space.maxX - width)
        let top = min(space.maxY, dialog.maxY - 58).rounded(.down)
        let bottom = max(space.minY, dialog.minY + 72).rounded(.up)
        guard x >= max(space.minX, dialog.minX + 184),
              top - bottom >= minListHeight else { return nil }
        let height = listHeight(available: top - bottom, count: fileCount, minimumRows: 2)
        return CGRect(x: x, y: top - height, width: width, height: height)
    }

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
        guard area.width >= 276, area.height >= minListHeight else { return nil }
        let width = min(listWidth, area.width.rounded(.down))
        let height = listHeight(available: area.height.rounded(.down), count: fileCount, minimumRows: 2)
        return CGRect(x: area.maxX - width, y: area.maxY - height, width: width, height: height)
    }

    static func matchesWindow(_ bounds: CGRect, expected: CGRect) -> Bool {
        guard !bounds.isEmpty, !expected.isEmpty else { return false }
        return abs(bounds.minX - expected.minX) <= 1 && abs(bounds.minY - expected.minY) <= 1
            && abs(bounds.maxX - expected.maxX) <= 1 && abs(bounds.maxY - expected.maxY) <= 1
    }

    /// Stay on the chooser's display and outside its bounds. Prefer a
    /// narrower right column to moving a full-width list to the left.
    static func outsideList(dialog: CGRect, visible: CGRect, fileCount: Int) -> CGRect? {
        let space = visible.insetBy(dx: 6, dy: 6)
        guard space.width >= minListWidth, space.height >= minListHeight,
              space.intersects(dialog) else { return nil }
        let height = listHeight(available: space.height, count: fileCount, minimumRows: 3)
        let top = min(space.maxY, max(dialog.maxY.rounded(.down), space.minY + height))
        let right = dialog.maxX.rounded(.up) + 8
        let left = dialog.minX.rounded(.down) - 8
        if space.maxX - right >= minListWidth {
            return CGRect(x: right, y: top - height,
                          width: min(listWidth, space.maxX - right), height: height)
        }
        if left - space.minX >= minListWidth {
            let width = min(listWidth, left - space.minX)
            return CGRect(x: left - width, y: top - height, width: width, height: height)
        }
        // A wide, short chooser may still leave usable space below or above.
        let width = min(space.width, listWidth)
        let x = min(space.maxX - width, max(space.minX, dialog.maxX - width))
        let bottom = dialog.minY.rounded(.down) - 8
        if bottom - space.minY >= minListHeight {
            let h = listHeight(available: bottom - space.minY, count: fileCount, minimumRows: 3)
            return CGRect(x: x, y: bottom - h, width: width, height: h)
        }
        let above = dialog.maxY.rounded(.up) + 8
        if space.maxY - above >= minListHeight {
            let h = listHeight(available: space.maxY - above, count: fileCount, minimumRows: 3)
            return CGRect(x: x, y: above, width: width, height: h)
        }
        return nil
    }

    static func place(
        dialog: CGRect, visible: CGRect, folded: Bool,
        button: CGRect?, fileCount: Int, badgeWidth: CGFloat = 108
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
            let w = badgeWidth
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
        if let frame = outsideList(dialog: dialog, visible: visible, fileCount: fileCount) {
            return frame
        }
        // No exterior space. Leave the sidebar and the native controls
        // usable even for a chooser that can submit by accessibility.
        if let interior = insetList(dialog: dialog, visible: visible, fileCount: fileCount) {
            return interior
        }
        let width = listWidth
        let height = listHeight(available: space.height, count: fileCount, minimumRows: 3)
        let rightSpace = space.maxX - dialog.maxX
        let leftSpace = dialog.minX - space.minX
        let right = rightSpace >= leftSpace
        let x = right ? dialog.maxX + 8 : dialog.minX - width - 8
        return fit(x, dialog.maxY - height, width, height)
    }
}
