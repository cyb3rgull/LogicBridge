// LogicBridge SwiftUI — Damage.swift (R537)
// Which part of the picture a new tree changes. After each layout the tree is compared with the one drawn last: an
// element that draws the same at the same place needs no drawing, whatever was resolved again. What an element cannot
// tell counts as changed. LB_SWIFTUI_DAMAGE=0: the whole view is drawn after each change, as before.
import Foundation
import CoreGraphics
import AppKit

internal let _damageOn = ProcessInfo.processInfo.environment["LB_SWIFTUI_DAMAGE"] != "0"

/// Element coordinates to the hosting view's.
internal struct _Map: Equatable {
    var a: CGFloat = 1, b: CGFloat = 0, c: CGFloat = 0, d: CGFloat = 1, x: CGFloat = 0, y: CGFloat = 0
    func moved(_ p: CGPoint) -> _Map { _Map(a: a, b: b, c: c, d: d, x: a * p.x + c * p.y + x, y: b * p.x + d * p.y + y) }
    /// This map applied after another one.
    func after(_ m: _Map) -> _Map {
        _Map(a: a * m.a + c * m.b, b: b * m.a + d * m.b, c: a * m.c + c * m.d, d: b * m.c + d * m.d,
             x: a * m.x + c * m.y + x, y: b * m.x + d * m.y + y)
    }
    func box(_ r: CGRect) -> CGRect {
        if b == 0 && c == 0 && a > 0 && d > 0 { return _rect(a * r.origin.x + x, d * r.origin.y + y, a * r.size.width, d * r.size.height) }
        var x0 = CGFloat.infinity, y0 = CGFloat.infinity, x1 = -CGFloat.infinity, y1 = -CGFloat.infinity
        for (px, py) in [(r.origin.x, r.origin.y), (r._maxX, r.origin.y), (r.origin.x, r._maxY), (r._maxX, r._maxY)] {
            let qx = a * px + c * py + x, qy = b * px + d * py + y
            x0 = min(x0, qx); y0 = min(y0, qy); x1 = max(x1, qx); y1 = max(y1, qy)
        }
        return _rect(x0, y0, x1 - x0, y1 - y0)
    }
}

internal let _noInk = _rect(0, 0, 0, 0)
internal func _union(_ a: CGRect, _ b: CGRect) -> CGRect {
    if a.size.width <= 0 || a.size.height <= 0 { return b }
    if b.size.width <= 0 || b.size.height <= 0 { return a }
    let x = min(a.origin.x, b.origin.x), y = min(a.origin.y, b.origin.y)
    return _rect(x, y, max(a._maxX, b._maxX) - x, max(a._maxY, b._maxY) - y)
}
internal func _common(_ a: CGRect, _ b: CGRect) -> CGRect {
    let x = max(a.origin.x, b.origin.x), y = max(a.origin.y, b.origin.y)
    let w = min(a._maxX, b._maxX) - x, h = min(a._maxY, b._maxY) - y
    return w > 0 && h > 0 ? _rect(x, y, w, h) : _noInk
}
internal func _wider(_ r: CGRect, _ d: CGFloat) -> CGRect { _rect(r.origin.x - d, r.origin.y - d, r.size.width + 2 * d, r.size.height + 2 * d) }

/// An element as it was drawn: its place in the parent, its size, and how far its drawing and its children's reaches.
internal final class _Drawn {
    let element: _Element
    /// For the element of a node: its content then.
    let content: _Element?
    let frame: CGRect
    let clock: UInt
    let ink: CGRect
    let map: _Map
    let kids: [_Drawn]
    init(_ element: _Element, content: _Element?, frame: CGRect, clock: UInt, ink: CGRect, map: _Map, kids: [_Drawn]) {
        self.element = element; self.content = content; self.frame = frame; self.clock = clock; self.ink = ink; self.map = map; self.kids = kids
    }
    convenience init(_ d: _Drawn, at frame: CGRect) {
        self.init(d.element, content: d.content, frame: frame, clock: d.clock, ink: d.ink, map: d.map, kids: d.kids)
    }
}

internal struct _DamagePass {
    let clock: UInt
    var rects: [CGRect] = []
    var compared = 0, built = 0

    mutating func add(_ rect: CGRect) {
        guard rect.size.width > 0, rect.size.height > 0 else { return }
        // Neighbours and overlaps are one rectangle.
        for i in rects.indices {
            let both = _union(rects[i], rect)
            if both.size.width * both.size.height <= (rects[i].size.width * rects[i].size.height + rect.size.width * rect.size.height) * 1.3 { rects[i] = both; return }
        }
        rects.append(rect)
        if rects.count > 8 { rects = [rects.reduce(_noInk, _union)] }
    }

    mutating func record(_ e: _Element) -> _Drawn {
        built += 1
        return made(e, e.children.map { record($0) })
    }
    private func made(_ e: _Element, _ kids: [_Drawn]) -> _Drawn {
        var below = _noInk
        for kid in kids where kid.ink.size.width > 0 { below = _union(below, kid.map.moved(kid.frame.origin).box(kid.ink)) }
        return _Drawn(e, content: (e as? _NodeElement)?.inner, frame: e.frame, clock: clock, ink: e.ink(below), map: e.innerMap, kids: kids)
    }

    /// `was`, `now`: the maps of the parent's inside then and now. `reach`: how much wider an effect around this draws a change.
    mutating func compare(_ old: _Drawn, _ e: _Element, _ was: _Map, _ now: _Map, reach: CGFloat) -> _Drawn {
        compared += 1
        let oldMap = was.moved(old.frame.origin), newMap = now.moved(e.frame.origin)
        let sameSize = old.frame.size.width == e.frame.size.width && old.frame.size.height == e.frame.size.height
        let sameKind = type(of: old.element) == type(of: e)
        if let node = e as? _NodeElement, old.element === e, sameSize, (node.node?.changedAt ?? .max) <= old.clock {
            // Nothing below was resolved again and it was placed in the same size: only its place can be another one.
            if oldMap == newMap { return old }
            add(_wider(oldMap.box(old.ink), reach)); add(_wider(newMap.box(old.ink), reach))
            return _Drawn(old, at: e.frame)
        }
        let kids = e.children
        // An element that draws by itself has to be the same at the same place; one that only holds others may have moved.
        // An even surface (or a cut along its edges) in another size changes along its right and lower edge only.
        let grown = !sameSize && e.isEven && oldMap == newMap && sameKind && e.paintsLike(old.element)
        if sameKind, kids.count == old.kids.count, !e.paints || (sameSize && oldMap == newMap && e.paintsLike(old.element)) || grown {
            let inner = e.innerMap
            if grown {
                let a = old.frame.size, b = e.frame.size, w = max(a.width, b.width), h = max(a.height, b.height)
                if a.width != b.width { let x = min(a.width, b.width) - 2; add(_wider(newMap.box(_rect(x, -1, w - x + 1, h + 2)), reach)) }
                if a.height != b.height { let y = min(a.height, b.height) - 2; add(_wider(newMap.box(_rect(-1, y, w + 2, h - y + 1)), reach)) }
            }
            if e.paints || inner == old.map {
                let far = reach + e.reach
                let oldInside = oldMap.after(old.map), newInside = newMap.after(inner)
                var records: [_Drawn] = []
                records.reserveCapacity(kids.count)
                for (kid, before) in zip(kids, old.kids) { records.append(compare(before, kid, oldInside, newInside, reach: far)) }
                return made(e, records)
            }
        }
        if _traceDamage {
            _stderr("LB_UI_CHANGED \(String("\(type(of: e))".prefix(70))) \(sameKind ? "" : "was \(String("\(type(of: old.element))".prefix(50)))") size=\(sameSize) place=\(oldMap == newMap) kids=\(old.kids.count)/\(kids.count) \(Int(newMap.x)),\(Int(newMap.y)) \(Int(e.frame.size.width))x\(Int(e.frame.size.height)) \(sameKind ? e.differs(from: old.element) : "")\n")
        }
        let new = record(e)
        add(_wider(oldMap.box(old.ink), reach)); add(_wider(newMap.box(new.ink), reach))
        return new
    }
}

extension _Host {
    /// Compares the placed tree with the drawn one. Nil: everything is to be drawn.
    func damage() -> [CGRect]? {
        guard let root = root else { drawn = nil; return nil }
        var pass = _DamagePass(clock: clock)
        guard _damageOn, let old = drawn else { drawn = _damageOn ? pass.record(root) : nil; return nil }
        drawn = pass.compare(old, root, _Map(), _Map(), reach: 0)
        if _traceDamage { _stderr("LB_UI_DAMAGE \(ObjectIdentifier(self)) compared=\(pass.compared) built=\(pass.built) \(pass.rects.map { "\(Int($0.origin.x)),\(Int($0.origin.y)) \(Int($0.size.width))x\(Int($0.size.height))" }.joined(separator: " | "))\n") }
        return pass.rects
    }
}
private let _traceDamage = ProcessInfo.processInfo.environment["LB_TRACE_SWIFTUI_DAMAGE"] != nil

extension _DrawContext {
    /// Whether anything of this rectangle (in the coordinates drawn in now) is to be drawn.
    func shows(_ rect: CGRect) -> Bool {
        guard let context = currentCanvasPort()?.takeUnretainedValue() else { return true }
        let clip = CGContextGetClipBoundingBox(context)
        return rect.origin.x < clip._maxX && clip.origin.x < rect._maxX && rect.origin.y < clip._maxY && clip.origin.y < rect._maxY
    }
}

// MARK: - What elements say

extension NSColorBox {
    func _paintsLike(_ o: NSColorBox) -> Bool {
        blend == o.blend && materialWhite == nil && o.materialWhite == nil && glassBlurPoints == nil && o.glassBlurPoints == nil
            && (color === o.color || color.isEqual(o.color)) && shadows.isEmpty && o.shadows.isEmpty
            && (gradient === o.gradient || _sameGradient(gradient, o.gradient))
    }
    private func _sameGradient(_ a: _GradientPaint?, _ b: _GradientPaint?) -> Bool {
        guard let a = a, let b = b, a.radial == nil, b.radial == nil, a.conic == nil, b.conic == nil else { return false }
        return a.locations == b.locations && a.start == b.start && a.end == b.end && a.colors.count == b.colors.count
            && zip(a.colors, b.colors).allSatisfy { $0 === $1 || $0.isEqual($1) }
    }
    /// How far shadows reach around the shape.
    var _reach: CGFloat { shadows.reduce(0) { max($0, max(64, 3 * $1.style.radius) + abs($1.style.x) + abs($1.style.y)) } }
}
