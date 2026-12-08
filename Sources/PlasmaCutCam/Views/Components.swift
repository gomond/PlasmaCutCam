import SwiftUI
import AppKit
import CAMCore

/// Numeric field storing millimetres (or mm/min) but showing the project's units.
struct LengthField: View {
    let title: String
    @Binding var mm: Double
    var units: Units
    var suffix: String? = nil
    var feed = false

    var body: some View {
        LabeledContent(title) {
            HStack(spacing: 4) {
                TextField("", value: Binding(get: { mm / units.factor }, set: { mm = $0 * units.factor }),
                          format: .number.precision(.fractionLength(0...(units == .mm ? 2 : 4))).grouping(.never))
                    .multilineTextAlignment(.trailing)
                    .frame(minWidth: 60, maxWidth: 90)
                Text(suffix ?? (feed ? units.feedLabel : units.label))
                    .foregroundStyle(.secondary)
                    .frame(width: 48, alignment: .leading)
            }
        }
    }
}

struct NumberField: View {
    let title: String
    @Binding var value: Double
    var suffix: String = ""
    var digits = 2

    var body: some View {
        LabeledContent(title) {
            HStack(spacing: 4) {
                TextField("", value: $value, format: .number.precision(.fractionLength(0...digits)).grouping(.never))
                    .multilineTextAlignment(.trailing)
                    .frame(minWidth: 60, maxWidth: 90)
                Text(suffix).foregroundStyle(.secondary).frame(width: 48, alignment: .leading)
            }
        }
    }
}

struct IntField: View {
    let title: String
    @Binding var value: Int
    var range: ClosedRange<Int> = 0...100000

    var body: some View {
        LabeledContent(title) {
            HStack(spacing: 4) {
                TextField("", value: $value, format: .number.grouping(.never))
                    .multilineTextAlignment(.trailing)
                    .frame(minWidth: 50, maxWidth: 70)
                Stepper("", value: $value, in: range).labelsHidden()
            }
        }
    }
}

/// Read-only, fast monospaced text view for G-code.
struct CodeTextView: NSViewRepresentable {
    var text: String

    func makeNSView(context: Context) -> NSScrollView {
        let sv = NSTextView.scrollableTextView()
        let tv = sv.documentView as! NSTextView
        tv.isEditable = false
        tv.isSelectable = true
        tv.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        tv.textContainerInset = NSSize(width: 6, height: 6)
        tv.isRichText = false
        return sv
    }

    func updateNSView(_ sv: NSScrollView, context: Context) {
        let tv = sv.documentView as! NSTextView
        if tv.string != text { tv.string = text }
    }
}

extension View {
    func sectionHeader() -> some View { self.font(.headline) }
}
