import Foundation

// A small declarative form layer for the sidebars. A panel is a function returning `[FormRow]`; the
// platform's form host (Win32 on Windows, GTK on Linux) creates the controls, updates them in place when the rows are rebuilt, and lays them
// out top to bottom in a scrolling panel. Rows are rebuilt (through `Tracker`) whenever the model
// properties the panel read change.

struct FormButton {
    var title: String
    var enabled = true
    /// Shown pushed in (tool palette, toggles).
    var checked: Bool? = nil
    var tip: String? = nil
    var action: () -> Void

    init(_ title: String, enabled: Bool = true, checked: Bool? = nil, tip: String? = nil, action: @escaping () -> Void) {
        self.title = title; self.enabled = enabled; self.checked = checked; self.tip = tip; self.action = action
    }
}

struct FormListItem {
    var title: String
    var subtitle: String = ""
    var checked: Bool? = nil
}

enum NoteStyle { case caption, normal, warning, success }

enum FormRowKind {
    case header(String)
    case note(String, NoteStyle)
    case value(String, String, warn: Bool)
    case number(String, value: Double, digits: Int, suffix: String, enabled: Bool, set: (Double) -> Void, button: FormButton?)
    case text(String, value: String, multiline: Bool, placeholder: String, set: (String) -> Void, button: FormButton?)
    case picker(String, options: [String], selected: Int?, set: (Int) -> Void)
    case toggle(String, Bool, enabled: Bool, set: (Bool) -> Void)
    case buttons([FormButton], columns: Int, alignRight: Bool)
    case list([FormListItem], selected: Int?, select: (Int) -> Void, check: ((Int, Bool) -> Void)?)
    case gap
}

struct FormRow {
    var key: String
    var kind: FormRowKind
    var indent = 0

    static func header(_ t: String) -> FormRow { FormRow(key: "h:" + t, kind: .header(t)) }
    static func note(_ t: String, _ s: NoteStyle = .caption, key: String? = nil) -> FormRow { FormRow(key: key ?? "n:" + t.prefix(40), kind: .note(t, s)) }
    static func value(_ label: String, _ v: String, warn: Bool = false) -> FormRow { FormRow(key: "v:" + label, kind: .value(label, v, warn: warn)) }
    static func number(_ label: String, _ v: Double, digits: Int = 2, suffix: String = "", enabled: Bool = true, key: String? = nil,
                       button: FormButton? = nil, set: @escaping (Double) -> Void) -> FormRow {
        FormRow(key: key ?? "num:" + label, kind: .number(label, value: v, digits: digits, suffix: suffix, enabled: enabled, set: set, button: button))
    }
    static func text(_ label: String, _ v: String, multiline: Bool = false, placeholder: String = "", key: String? = nil,
                     button: FormButton? = nil, set: @escaping (String) -> Void) -> FormRow {
        FormRow(key: key ?? "txt:" + label, kind: .text(label, value: v, multiline: multiline, placeholder: placeholder, set: set, button: button))
    }
    static func picker(_ label: String, _ options: [String], _ sel: Int?, key: String? = nil, set: @escaping (Int) -> Void) -> FormRow {
        FormRow(key: key ?? "pick:" + label, kind: .picker(label, options: options, selected: sel, set: set))
    }
    static func toggle(_ label: String, _ on: Bool, enabled: Bool = true, key: String? = nil, set: @escaping (Bool) -> Void) -> FormRow {
        FormRow(key: key ?? "tog:" + label, kind: .toggle(label, on, enabled: enabled, set: set))
    }
    static func buttons(_ b: [FormButton], columns: Int = 0, right: Bool = false, key: String) -> FormRow {
        FormRow(key: "btn:" + key, kind: .buttons(b, columns: columns, alignRight: right))
    }
    static func list(_ items: [FormListItem], selected: Int?, key: String, select: @escaping (Int) -> Void, check: ((Int, Bool) -> Void)? = nil) -> FormRow {
        FormRow(key: "list:" + key, kind: .list(items, selected: selected, select: select, check: check))
    }
    static var gap: FormRow { FormRow(key: "gap:\(UUID())", kind: .gap) }

    func indented(_ n: Int = 1) -> FormRow { var r = self; r.indent = n; return r }

    /// Rows with the same key and shape keep their controls.
    var shape: String {
        switch kind {
        case .header: return "h"
        case .note: return "n"
        case .value: return "v"
        case .number(_, _, _, _, _, _, let b): return "num\(b?.title ?? "-")"
        case .text(_, _, let m, _, _, let b): return "txt\(m)\(b?.title ?? "-")"
        case .picker: return "pick"
        case .toggle: return "tog"
        case .buttons(let b, let c, let r): return "btn\(b.count)/\(c)/\(r)"
        case .list(_, _, _, let c): return "list\(c != nil)"
        case .gap: return "gap"
        }
    }
}

