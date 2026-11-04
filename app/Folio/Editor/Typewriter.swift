import FolioKit
import Foundation

#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// 打字机：聚焦高亮用 TextKit 2 的「绘制属性」把焦点以外的字调暗——只影响画出来的样子，不动文字和它的样式。
extension NSTextLayoutManager {
    func folioTextRange(_ r: NSRange) -> NSTextRange? {
        guard let tcm = textContentManager,
              let start = tcm.location(tcm.documentRange.location, offsetBy: r.location),
              let end = tcm.location(start, offsetBy: r.length) else { return nil }
        return NSTextRange(location: start, end: end)
    }

    /// 光标所在的那一行（排版后的一行，不是一段）。
    func folioVisualLine(at location: Int) -> NSRange? {
        guard let tcm = textContentManager,
              let loc = tcm.location(tcm.documentRange.location, offsetBy: location),
              let fragment = textLayoutFragment(for: loc) else { return nil }
        let paraStart = tcm.offset(from: tcm.documentRange.location, to: fragment.rangeInElement.location)
        let inPara = location - paraStart
        for line in fragment.textLineFragments {
            let r = line.characterRange
            if inPara >= r.location && inPara < NSMaxRange(r) || inPara == NSMaxRange(r) && line === fragment.textLineFragments.last {
                return NSRange(location: paraStart + r.location, length: r.length)
            }
        }
        return nil
    }

    /// 聚焦高亮：焦点以外调暗。返回这次的焦点范围，下次传回来（previous），只重排变化的那几段。
    @discardableResult
    func folioApplyFocus(text: String, caret: Int, mode: EditorSettings.Highlight, dim: PlatformColor, previous: NSRange?) -> NSRange? {
        let length = (text as NSString).length
        removeRenderingAttribute(.foregroundColor, for: documentRange)
        var focus: NSRange?
        if mode != .off {
            let f: NSRange = switch mode {
            case .paragraph, .off: FocusRange.paragraph(in: text, at: caret)
            case .sentence: FocusRange.sentence(in: text, at: caret)
            case .line: folioVisualLine(at: caret) ?? FocusRange.paragraph(in: text, at: caret)
            }
            for r in [NSRange(location: 0, length: f.location),
                      NSRange(location: NSMaxRange(f), length: length - NSMaxRange(f))] where r.length > 0 {
                if let tr = folioTextRange(r) { addRenderingAttribute(.foregroundColor, value: dim, for: tr) }
            }
            focus = f
        }
        // 绘制属性改了，排好的版面不会自己重画（iOS 实测）：把新旧焦点所在的段作废重排；开关聚焦时整篇作废（只有可见部分会真的重排）
        let changed: [NSRange]
        if (previous == nil) != (focus == nil) {
            changed = [NSRange(location: 0, length: length)]
        } else {
            changed = [previous, focus].compactMap { $0 }.map { FocusRange.paragraph(in: text, at: min($0.location, length)) }
        }
        for r in changed {
            if let tr = folioTextRange(NSRange(location: r.location, length: min(r.length, length - r.location))) { invalidateLayout(for: tr) }
        }
        textViewportLayoutController.layoutViewport()
        return focus
    }
}

extension EditorSettings.FixedScrolling {
    /// 光标所在行停在可见高度的几分之几处。
    var fraction: CGFloat? {
        switch self {
        case .off: nil
        case .top: 0.25
        case .middle: 0.5
        case .bottom: 0.75
        }
    }
}

extension NSTextLayoutManager {
    /// AI 改过的地方的淡底：也是绘制属性，不动文字和样式。previous 是上次画的那几段（一起作废重排）。
    func folioApplyTint(_ ranges: [NSRange], color: PlatformColor, previous: [NSRange], length: Int) {
        guard !ranges.isEmpty || !previous.isEmpty else { return }
        removeRenderingAttribute(.backgroundColor, for: documentRange)
        for r in ranges where r.length > 0 && NSMaxRange(r) <= length {
            if let tr = folioTextRange(r) { addRenderingAttribute(.backgroundColor, value: color, for: tr) }
        }
        for r in previous + ranges {
            let clamped = NSRange(location: min(r.location, length), length: min(r.length, length - min(r.location, length)))
            if let tr = folioTextRange(clamped) { invalidateLayout(for: tr) }
        }
        textViewportLayoutController.layoutViewport()
    }
}
