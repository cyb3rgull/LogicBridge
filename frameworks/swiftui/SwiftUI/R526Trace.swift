// LogicBridge SwiftUI — R526Trace.swift
// R532 diagnostic: opt-in layout trace of hosting views. Off unless LB_SWIFTUI_LAYOUT_TRACE is set; when unset the
// only cost is one Bool test per layout pass and per stack measurement.
//   LB_SWIFTUI_LAYOUT_TRACE=1        on, at most 20000 lines in total (any other number: that many lines)
//   LB_SWIFTUI_LAYOUT_TRACE_TEXT=1   also print the characters of each Text (default: only its length)
// Output lines on stderr, all prefixed "LB_LAYOUT":
//   LB_LAYOUT BEGIN host=<root view type> size=WxH dump=<n>           one per changed layout of a hosting view
//   LB_LAYOUT <indent><element> x,y wxh [offer=..] [details]         one per element (depth-first, max depth 48)
//   LB_LAYOUT END host=... lines=<n> [cut]
// Details: stacks (axis, spacing, cross alignment, children), Text (natural/ideal size, assigned size, line limit,
// truncated = natural width > assigned width), List (rows, content height, scroll offset), list rows (insets,
// selected, background), AppKit views shown by representables (class, frame; tables: rowHeight, intercellSpacing,
// numberOfRows). `offer` is the main-axis length the enclosing stack last offered the element.
//   LB_LAYOUT NOTE geometry-action value=<v> previous=<v>   each value delivered to onGeometryChange/_GeometryActionModifier
// A dump is written only when it differs from the previous dump of the same hosting view; at most 1500 lines each.
import Foundation
import CoreGraphics
import AppKit

internal enum _LayoutTrace {
    static let enabled: Bool = ProcessInfo.processInfo.environment["LB_SWIFTUI_LAYOUT_TRACE"] != nil
    static let showText: Bool = ProcessInfo.processInfo.environment["LB_SWIFTUI_LAYOUT_TRACE_TEXT"] == "1"
    static var budget: Int = {
        let value = ProcessInfo.processInfo.environment["LB_SWIFTUI_LAYOUT_TRACE"] ?? ""
        if let n = Int(value), n > 1 { return n }
        return 20000
    }()
    static var offers: [ObjectIdentifier: CGFloat] = [:]
    static var lastDump: [ObjectIdentifier: Int] = [:]
    static var dumps = 0

    static func record(offer: CGFloat, for element: _Element) { offers[ObjectIdentifier(element)] = offer }

    /// One free-form line (geometry-action values): `LB_LAYOUT NOTE ...`, counted against the budget.
    static func note(_ text: @autoclosure () -> String) {
        guard budget > 0 else { return }
        budget -= 1
        let line = text()
        _stderr("LB_LAYOUT NOTE " + (line.count > 200 ? String(line.prefix(200)) + "…" : line) + "\n")
    }

    private static func f(_ v: CGFloat) -> String {
        if !v.isFinite { return v > 0 ? "inf" : "-inf" }
        let r = (v * 10).rounded() / 10
        return r == r.rounded() ? String(Int(r)) : String(Double(r))
    }
    private static func rect(_ r: CGRect) -> String { "\(f(r.origin.x)),\(f(r.origin.y)) \(f(r.size.width))x\(f(r.size.height))" }

    static func dump(host: _Host, root: _Element, size: CGSize, name: String) {
        guard budget > 0 else { return }
        var lines: [String] = []
        var cut = false
        func visit(_ e: _Element, _ depth: Int) {
            guard depth < 96 else { return }
            if lines.count >= 1500 { cut = true; return }
            var line = String(repeating: " ", count: depth) + String(describing: type(of: e)) + " " + rect(e.frame)
            if let offer = offers[ObjectIdentifier(e)] { line += " offer=" + f(offer) }
            if e.layoutPriority != 0 { line += " prio=\(e.layoutPriority)" }
            line += details(e)
            lines.append(line)
            if let platform = e as? _PlatformElement { appKit(platform.view, depth + 1, &lines) }
            for child in e.children { visit(child, depth + 1) }
        }
        visit(root, 0)
        offers.removeAll(keepingCapacity: true)
        var hasher = Hasher()
        hasher.combine(size.width); hasher.combine(size.height)
        for line in lines { hasher.combine(line) }
        let key = ObjectIdentifier(host), hash = hasher.finalize()
        if lastDump[key] == hash { return }
        lastDump[key] = hash
        dumps += 1
        _stderr("LB_LAYOUT BEGIN host=\(name) size=\(f(size.width))x\(f(size.height)) dump=\(dumps)\n")
        var written = 0
        for line in lines {
            guard budget > 0 else { cut = true; break }
            _stderr("LB_LAYOUT " + line + "\n")
            budget -= 1
            written += 1
        }
        _stderr("LB_LAYOUT END host=\(name) lines=\(written)\(cut ? " cut" : "")\n")
    }

    private static func details(_ e: _Element) -> String {
        if let node = (e as? _NodeElement)?.node { return " \("\(type(of: node))".prefix(400))" }
        if let s = e as? _StackElement {
            return " axis=\(s.axis == .horizontal ? "H" : "V") spacing=\(s.spacing.map { f($0) } ?? "default") cross=\(f(s.crossAlignment)) n=\(s.items.count)"
        }
        if let t = e as? _TextElement {
            let natural = t.sizeThatFits(.unspecified)
            let assigned = t.frame.size
            var out = " text chars=\(t.string.length) natural=\(f(natural.width))x\(f(natural.height)) limit=\(t.limit.map(String.init) ?? "none")"
            if natural.width > assigned.width + 0.5 { out += " TRUNCATED(by \(f(natural.width - assigned.width)))" }
            if natural.height > assigned.height + 0.5 { out += " CLIPPED_H" }
            if showText {
                let s = t.string.string
                out += " \"" + (s.count > 48 ? String(s.prefix(48)) + "…" : s).replacingOccurrences(of: "\n", with: "\\n") + "\""
            }
            return out
        }
        if let l = e as? _ListElement {
            return " list rows=\(l.rows.count) content=\(f(l.contentHeight)) offset=\(f(l.slot.offset))"
        }
        if let r = e as? _ListRowElement {
            return " row insets=\(f(r.insets.top)),\(f(r.insets.leading)),\(f(r.insets.bottom)),\(f(r.insets.trailing)) selected=\(r.selected) background=\(r.background != nil)"
        }
        if let g = e as? _GridLayoutElement { return " grid rows=\(g.rows.count)" }
        if e is _HiddenElement { return " HIDDEN(occupies layout, not drawn)" }
        if e is _ScrollElement { return " scroll" }
        return ""
    }

    private static func appKit(_ view: NSView, _ depth: Int, _ lines: inout [String]) {
        guard depth < 48, lines.count < 1500 else { return }
        var line = String(repeating: " ", count: depth) + "NSView:" + String(describing: type(of: view)) + " " + rect(view.frame)
        func number(_ key: String) -> String? {
            guard view.responds(to: NSSelectorFromString(key)) else { return nil }
            return (view.value(forKey: key) as? NSNumber).map { f(CGFloat($0.doubleValue)) }
        }
        if let h = number("rowHeight") { line += " rowHeight=" + h }
        if let n = number("numberOfRows") { line += " rows=" + n }
        if view.responds(to: NSSelectorFromString("intercellSpacing")), let v = view.value(forKey: "intercellSpacing") as? NSValue {
            let s = v.sizeValue
            line += " intercell=\(f(s.width))x\(f(s.height))"
        }
        if let a = number("usesAutomaticRowHeights") { line += " autoRowHeights=" + a }
        if let s = number("style") { line += " style=" + s }
        lines.append(line)
        if depth < 12 { for sub in view.subviews.prefix(24) { appKit(sub, depth + 1, &lines) } }
    }
}
