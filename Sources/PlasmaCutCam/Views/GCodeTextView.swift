import SwiftUI
import AppKit
import CAMCore

/// Read-only G-code with syntax colours and line numbers.
struct GCodeTextView: NSViewRepresentable {
    var text: String

    final class Coordinator {
        var shown: String?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let sv = NSScrollView()
        sv.hasVerticalScroller = true
        sv.autohidesScrollers = true
        sv.borderType = .noBorder
        sv.drawsBackground = true

        // TextKit 1, because the line-number ruler reads line positions from the layout manager.
        let tv = NSTextView(usingTextLayoutManager: false)
        tv.isEditable = false
        tv.isSelectable = true
        tv.isRichText = false
        tv.allowsUndo = false
        tv.textContainerInset = NSSize(width: 4, height: 6)
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.minSize = .zero
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        tv.textContainer?.widthTracksTextView = true
        tv.textContainer?.containerSize = NSSize(width: sv.contentSize.width, height: .greatestFiniteMagnitude)
        tv.font = GCodeStyle.font
        tv.textColor = .labelColor
        sv.documentView = tv

        let ruler = LineNumberRuler(textView: tv)
        sv.verticalRulerView = ruler
        sv.hasVerticalRuler = true
        sv.rulersVisible = true
        return sv
    }

    func updateNSView(_ sv: NSScrollView, context: Context) {
        guard context.coordinator.shown != text, let tv = sv.documentView as? NSTextView,
              let storage = tv.textStorage else { return }
        context.coordinator.shown = text
        storage.beginEditing()
        storage.setAttributedString(GCodeStyle.highlighted(text))
        storage.endEditing()
        (sv.verticalRulerView as? LineNumberRuler)?.textChanged()
    }
}

/// The colours of the G-code view. System colours, so they suit light and dark mode.
enum GCodeStyle {
    static let font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
    static let bold = NSFont.monospacedSystemFont(ofSize: 11, weight: .bold)

    static func attributes(_ kind: GCodeSyntax.Kind) -> [NSAttributedString.Key: Any] {
        switch kind {
        case .comment: return [.foregroundColor: NSColor.secondaryLabelColor]
        case .rapid: return [.foregroundColor: NSColor.systemBlue]
        case .torch: return [.foregroundColor: NSColor.systemRed, .font: bold]
        case .thc: return [.foregroundColor: NSColor.systemPurple]
        case .setup: return [.foregroundColor: NSColor.systemOrange]
        case .z: return [.foregroundColor: NSColor.systemTeal]
        case .lineNumber: return [.foregroundColor: NSColor.tertiaryLabelColor]
        }
    }

    static func highlighted(_ text: String) -> NSAttributedString {
        let s = NSMutableAttributedString(string: text, attributes: [.font: font, .foregroundColor: NSColor.labelColor])
        let length = s.length
        for t in GCodeSyntax.tokens(in: text) where t.location + t.length <= length {
            s.addAttributes(attributes(t.kind), range: NSRange(location: t.location, length: t.length))
        }
        return s
    }
}

/// Line numbers down the left of the G-code: every line of the file counts, comments included.
final class LineNumberRuler: NSRulerView {
    private weak var textView: NSTextView?
    /// UTF-16 offset where each line starts.
    private var lineStarts: [Int] = [0]
    private let numberFont = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular)

    init(textView: NSTextView) {
        self.textView = textView
        super.init(scrollView: textView.enclosingScrollView, orientation: .verticalRuler)
        clientView = textView
        ruleThickness = 32
        NotificationCenter.default.addObserver(self, selector: #selector(redraw), name: NSView.frameDidChangeNotification, object: textView)
    }

    required init(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    @objc private func redraw() { needsDisplay = true }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        if let clip = scrollView?.contentView {
            clip.postsBoundsChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(redraw), name: NSView.boundsDidChangeNotification, object: clip)
        }
    }

    func textChanged() {
        guard let tv = textView else { return }
        let s = tv.string.utf16
        var starts = [0]
        starts.reserveCapacity(1024)
        var i = 0
        for c in s {
            i += 1
            if c == 10 { starts.append(i) }
        }
        if starts.count > 1, starts.last == s.count { starts.removeLast() }   // no number for the empty line after the last newline
        lineStarts = starts
        let digits = max(3, String(starts.count).count)
        let width = ceil(("8" as NSString).size(withAttributes: [.font: numberFont]).width * CGFloat(digits)) + 12
        if abs(width - ruleThickness) > 0.5 { ruleThickness = width }
        needsDisplay = true
    }

    override func drawHashMarksAndLabels(in rect: NSRect) {
        guard let tv = textView, let lm = tv.layoutManager, let tc = tv.textContainer else { return }
        NSColor.textBackgroundColor.setFill()
        bounds.fill()
        NSColor.separatorColor.setFill()
        NSRect(x: bounds.maxX - 1, y: rect.minY, width: 1, height: rect.height).fill()

        let length = (tv.string as NSString).length
        guard length > 0 else { return }
        let visible = tv.visibleRect
        let glyphs = lm.glyphRange(forBoundingRect: visible, in: tc)
        let chars = lm.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        let attrs: [NSAttributedString.Key: Any] = [.font: numberFont, .foregroundColor: NSColor.tertiaryLabelColor]
        let origin = convert(NSPoint.zero, from: tv)
        let inset = tv.textContainerInset.height

        // first line at or before the top of the visible text
        var lo = 0, hi = lineStarts.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if lineStarts[mid] <= chars.location { lo = mid } else { hi = mid - 1 }
        }
        var line = lo
        while line < lineStarts.count, lineStarts[line] <= NSMaxRange(chars), lineStarts[line] < length {
            let glyph = lm.glyphIndexForCharacter(at: lineStarts[line])
            let fragment = lm.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            let label = String(line + 1) as NSString
            let size = label.size(withAttributes: attrs)
            let y = origin.y + inset + fragment.minY + (fragment.height - size.height) / 2
            label.draw(at: NSPoint(x: bounds.maxX - 6 - size.width, y: y), withAttributes: attrs)
            line += 1
        }
    }
}
