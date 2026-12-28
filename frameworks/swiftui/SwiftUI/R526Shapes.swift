// LogicBridge SwiftUI — R526Shapes.swift
// R526: shape, path, shape-style and gradient API that Logic Pro 13 imports and R505 did not export
// (r525 audit, swiftui-missing.txt). Stored layouts of the @frozen types follow Apple's interface because client
// code builds them inline (_ShapeIntersection, _GridCellSizeModifier & co. were checked against Logic's machine code).
import Swift
import Foundation
import CoreFoundation
import CoreGraphics
import AppKit

// MARK: - Animatable values

extension CGFloat: Animatable {}

@frozen
public struct AnimatablePair<First: VectorArithmetic, Second: VectorArithmetic>: VectorArithmetic {
    public var first: First
    public var second: Second
    @inlinable public init(_ first: First, _ second: Second) {
        self.first = first
        self.second = second
    }
    @inlinable public static var zero: AnimatablePair<First, Second> { AnimatablePair(First.zero, Second.zero) }
    @inlinable public static func += (lhs: inout AnimatablePair<First, Second>, rhs: AnimatablePair<First, Second>) {
        lhs.first += rhs.first
        lhs.second += rhs.second
    }
    @inlinable public static func -= (lhs: inout AnimatablePair<First, Second>, rhs: AnimatablePair<First, Second>) {
        lhs.first -= rhs.first
        lhs.second -= rhs.second
    }
    @inlinable public static func + (lhs: AnimatablePair<First, Second>, rhs: AnimatablePair<First, Second>) -> AnimatablePair<First, Second> {
        AnimatablePair(lhs.first + rhs.first, lhs.second + rhs.second)
    }
    @inlinable public static func - (lhs: AnimatablePair<First, Second>, rhs: AnimatablePair<First, Second>) -> AnimatablePair<First, Second> {
        AnimatablePair(lhs.first - rhs.first, lhs.second - rhs.second)
    }
    @inlinable public mutating func scale(by rhs: Double) {
        first.scale(by: rhs)
        second.scale(by: rhs)
    }
    @inlinable public var magnitudeSquared: Double { first.magnitudeSquared + second.magnitudeSquared }
    public static func == (a: AnimatablePair<First, Second>, b: AnimatablePair<First, Second>) -> Bool {
        a.first == b.first && a.second == b.second
    }
}

// MARK: - Default graph entry points of shapes and animatable views (no attribute graph here: see Core.swift)

extension Shape {
    public static func _makeView(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs { _ViewOutputs() }
    public static func _makeViewList(view: _GraphValue<Self>, inputs: _ViewListInputs) -> _ViewListOutputs { _ViewListOutputs() }
}
extension View where Self: Animatable {
    public static func _makeView(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs { _ViewOutputs() }
    public static func _makeViewList(view: _GraphValue<Self>, inputs: _ViewListInputs) -> _ViewListOutputs { _ViewListOutputs() }
}

extension Shape {
    /// The out-of-line copy of the SDK 15 `stroke(style:)` (an opaque `some Shape` over `_StrokedShape`).
    @_disfavoredOverload
    @inlinable public func stroke(style: StrokeStyle) -> some Shape { _StrokedShape(shape: self, style: style) }
}

// MARK: - Path helpers

extension Path {
    /// The outline that fills this path: a stroked path is replaced by the outline of its stroke.
    internal func _fillOutline() -> (elements: [Path.Element], nonZero: Bool) {
        if case .stroked = storage { return (Path(cgPath)._elements(), true) }
        return (_elements(), false)
    }
    internal init(_lbElements elements: [Path.Element]) {
        self.init()
        if !elements.isEmpty { storage = .path(PathBox(elements)) }
    }
    internal var _lbCurrentPoint: CGPoint? {
        var start: CGPoint?
        var current: CGPoint?
        for element in _elements() {
            switch element {
            case .move(let p): start = p; current = p
            case .line(let p), .quadCurve(let p, _), .curve(let p, _, _): current = p
            case .closeSubpath: current = start
            }
        }
        return current
    }
    internal func _lbMutable() -> CGMutablePath {
        CGPathCreateMutableCopy(Path(_lbElements: _elements()).cgPath) ?? CGMutablePath()
    }

    public mutating func addArc(tangent1End p1: CGPoint, tangent2End p2: CGPoint, radius: CGFloat,
                                transform: CGAffineTransform = CGAffineTransformIdentity) {
        // CGPathAddArcToPoint semantics: a line from the current point towards p1, then the arc tangent to both lines.
        guard _lbCurrentPoint != nil, radius.isFinite, radius >= 0 else { return }
        let p = _lbMutable()
        var t = transform
        CGPathAddArcToPoint(p, &t, p1.x, p1.y, p2.x, p2.y, radius)
        self = Path(p)
    }

    public mutating func addRoundedRect(in rect: CGRect, cornerSize: CGSize, style: RoundedCornerStyle = .continuous,
                                        transform: CGAffineTransform = CGAffineTransformIdentity) {
        var rounded = Path(roundedRect: rect, cornerSize: cornerSize, style: style)._elements()
        if !_lbIsIdentity(transform) { rounded = rounded.map { $0._applying(transform) } }
        storage = .path(PathBox(_elements() + rounded))
    }

    // Boolean operations on the filled regions (curves are flattened; the result is a polygon outline).
    public func intersection(_ other: Path, eoFill: Bool = false) -> Path { _PathBoolean.run(self, other, eoFill) { $0 && $1 } }
    public func union(_ other: Path, eoFill: Bool = false) -> Path { _PathBoolean.run(self, other, eoFill) { $0 || $1 } }
    public func subtracting(_ other: Path, eoFill: Bool = false) -> Path { _PathBoolean.run(self, other, eoFill) { $0 && !$1 } }
    public func symmetricDifference(_ other: Path, eoFill: Bool = false) -> Path { _PathBoolean.run(self, other, eoFill) { $0 != $1 } }
}

internal func _lbIsIdentity(_ t: CGAffineTransform) -> Bool {
    t.a == 1 && t.b == 0 && t.c == 0 && t.d == 1 && t.tx == 0 && t.ty == 0
}
internal func _lbApply(_ p: CGPoint, _ t: CGAffineTransform) -> CGPoint {
    CGPoint(x: t.a * p.x + t.c * p.y + t.tx, y: t.b * p.x + t.d * p.y + t.ty)
}
extension Path.Element {
    internal func _applying(_ t: CGAffineTransform) -> Path.Element {
        switch self {
        case .move(let p): return .move(to: _lbApply(p, t))
        case .line(let p): return .line(to: _lbApply(p, t))
        case .quadCurve(let p, let c): return .quadCurve(to: _lbApply(p, t), control: _lbApply(c, t))
        case .curve(let p, let c1, let c2): return .curve(to: _lbApply(p, t), control1: _lbApply(c1, t), control2: _lbApply(c2, t))
        case .closeSubpath: return .closeSubpath
        }
    }
}
internal func _lbTransformed(_ path: Path, _ t: CGAffineTransform) -> Path {
    if _lbIsIdentity(t) { return path }
    if case .stroked = path.storage {
        // Keep the stroke: transform its outline (exact for the uniform transforms shapes use).
        return Path(_lbElements: path._fillOutline().elements.map { $0._applying(t) })
    }
    return Path(_lbElements: path._elements().map { $0._applying(t) })
}

/// Region boolean operations by edge classification: all edges of both outlines are split at their mutual
/// intersections; an edge piece is kept where the result region lies on exactly one side of it, oriented so the
/// region is on its left. Pieces are chained into closed loops; the loops fill correctly with either fill rule.
internal enum _PathBoolean {
    struct Edge { var a: CGPoint; var b: CGPoint }

    static func polygons(_ elements: [Path.Element]) -> [[CGPoint]] {
        var result: [[CGPoint]] = []
        var current: [CGPoint] = []
        var last = _zeroPoint
        func flush() { if current.count >= 3 { result.append(current) }; current = [] }
        for element in elements {
            switch element {
            case .move(let p): flush(); current = [p]; last = p
            case .line(let p): if current.isEmpty { current = [last] }; current.append(p); last = p
            case .quadCurve(let p, let c):
                if current.isEmpty { current = [last] }
                let p0 = last
                for i in 1...12 {
                    let t = CGFloat(i) / 12, u = 1 - t
                    current.append(CGPoint(x: u * u * p0.x + 2 * u * t * c.x + t * t * p.x, y: u * u * p0.y + 2 * u * t * c.y + t * t * p.y))
                }
                last = p
            case .curve(let p, let c1, let c2):
                if current.isEmpty { current = [last] }
                let p0 = last
                for i in 1...16 {
                    let t = CGFloat(i) / 16, u = 1 - t
                    let a = u * u * u, b = 3 * u * u * t, c = 3 * u * t * t, d = t * t * t
                    current.append(CGPoint(x: a * p0.x + b * c1.x + c * c2.x + d * p.x, y: a * p0.y + b * c1.y + c * c2.y + d * p.y))
                }
                last = p
            case .closeSubpath:
                if let first = current.first { last = first }
                flush()
            }
        }
        flush()
        return result
    }

    static func winding(_ polys: [[CGPoint]], _ p: CGPoint) -> Int {
        var w = 0
        for poly in polys {
            var j = poly.count - 1
            for i in 0..<poly.count {
                let a = poly[j], b = poly[i]
                if a.y <= p.y {
                    if b.y > p.y && (b.x - a.x) * (p.y - a.y) - (p.x - a.x) * (b.y - a.y) > 0 { w += 1 }
                } else if b.y <= p.y && (b.x - a.x) * (p.y - a.y) - (p.x - a.x) * (b.y - a.y) < 0 {
                    w -= 1
                }
                j = i
            }
        }
        return w
    }

    static func run(_ lhs: Path, _ rhs: Path, _ eoFill: Bool, _ keep: (Bool, Bool) -> Bool) -> Path {
        let (ea, nzA) = lhs._fillOutline(), (eb, nzB) = rhs._fillOutline()
        let a = polygons(ea), b = polygons(eb)
        let eoA = eoFill && !nzA, eoB = eoFill && !nzB
        func inside(_ polys: [[CGPoint]], _ eo: Bool, _ p: CGPoint) -> Bool {
            let w = winding(polys, p)
            return eo ? w & 1 != 0 : w != 0
        }
        var edges: [Edge] = []
        for poly in a + b {
            for i in 0..<poly.count {
                let p = poly[i], q = poly[(i + 1) % poly.count]
                if p.x != q.x || p.y != q.y { edges.append(Edge(a: p, b: q)) }
            }
        }
        if edges.isEmpty { return Path() }
        if edges.count > 6000 {
            _unsupported("path boolean operation on more than 6000 edges (the first path is returned)")
            return lhs
        }
        var minX = CGFloat.infinity, minY = CGFloat.infinity, maxX = -CGFloat.infinity, maxY = -CGFloat.infinity
        for e in edges { for p in [e.a, e.b] { minX = min(minX, p.x); minY = min(minY, p.y); maxX = max(maxX, p.x); maxY = max(maxY, p.y) } }
        guard minX.isFinite, minY.isFinite, maxX.isFinite, maxY.isFinite else {
            _unsupported("path boolean operation on a path with non-finite coordinates (an empty path is returned)")
            return Path()
        }
        let scale = max(maxX - minX, maxY - minY, 1)
        let eps = scale * 1e-9
        // Split every edge at its intersections with all others.
        var params = [[CGFloat]](repeating: [], count: edges.count)
        for i in 0..<edges.count {
            let e = edges[i]
            let ex0 = min(e.a.x, e.b.x), ex1 = max(e.a.x, e.b.x), ey0 = min(e.a.y, e.b.y), ey1 = max(e.a.y, e.b.y)
            for j in (i + 1)..<max(edges.count, i + 1) where j < edges.count {
                let f = edges[j]
                if max(f.a.x, f.b.x) < ex0 - eps || min(f.a.x, f.b.x) > ex1 + eps || max(f.a.y, f.b.y) < ey0 - eps || min(f.a.y, f.b.y) > ey1 + eps { continue }
                let r = CGPoint(x: e.b.x - e.a.x, y: e.b.y - e.a.y), s = CGPoint(x: f.b.x - f.a.x, y: f.b.y - f.a.y)
                let den = r.x * s.y - r.y * s.x
                let qp = CGPoint(x: f.a.x - e.a.x, y: f.a.y - e.a.y)
                if abs(den) <= 1e-12 * (r.x * r.x + r.y * r.y + s.x * s.x + s.y * s.y) {
                    // Parallel: split collinear overlaps at the other edge's end points.
                    if abs(qp.x * r.y - qp.y * r.x) > eps * scale { continue }
                    let rr = r.x * r.x + r.y * r.y, ss = s.x * s.x + s.y * s.y
                    if rr > 0 {
                        for p in [f.a, f.b] {
                            let t = ((p.x - e.a.x) * r.x + (p.y - e.a.y) * r.y) / rr
                            if t > 1e-9 && t < 1 - 1e-9 { params[i].append(t) }
                        }
                    }
                    if ss > 0 {
                        for p in [e.a, e.b] {
                            let u = ((p.x - f.a.x) * s.x + (p.y - f.a.y) * s.y) / ss
                            if u > 1e-9 && u < 1 - 1e-9 { params[j].append(u) }
                        }
                    }
                    continue
                }
                let t = (qp.x * s.y - qp.y * s.x) / den
                let u = (qp.x * r.y - qp.y * r.x) / den
                if t < -1e-9 || t > 1 + 1e-9 || u < -1e-9 || u > 1 + 1e-9 { continue }
                if t > 1e-9 && t < 1 - 1e-9 { params[i].append(t) }
                if u > 1e-9 && u < 1 - 1e-9 { params[j].append(u) }
            }
        }
        func key(_ p: CGPoint) -> SIMD2<Int64> {
            let q = scale * 1e-7
            return SIMD2(Int64(((p.x - minX) / q).rounded()), Int64(((p.y - minY) / q).rounded()))
        }
        var kept: [Edge] = []
        var seen = Set<[Int64]>()
        let delta = scale * 1e-6
        for (i, e) in edges.enumerated() {
            let ts = [0] + params[i].sorted() + [1]
            for k in 0..<(ts.count - 1) {
                let t0 = ts[k], t1 = ts[k + 1]
                if t1 - t0 < 1e-12 { continue }
                let p = CGPoint(x: e.a.x + (e.b.x - e.a.x) * t0, y: e.a.y + (e.b.y - e.a.y) * t0)
                let q = CGPoint(x: e.a.x + (e.b.x - e.a.x) * t1, y: e.a.y + (e.b.y - e.a.y) * t1)
                let dx = q.x - p.x, dy = q.y - p.y, len = (dx * dx + dy * dy).squareRoot()
                if len <= eps { continue }
                let m = CGPoint(x: (p.x + q.x) / 2, y: (p.y + q.y) / 2)
                let nx = -dy / len * delta, ny = dx / len * delta
                let left = CGPoint(x: m.x + nx, y: m.y + ny), right = CGPoint(x: m.x - nx, y: m.y - ny)
                let inLeft = keep(inside(a, eoA, left), inside(b, eoB, left))
                let inRight = keep(inside(a, eoA, right), inside(b, eoB, right))
                if inLeft == inRight { continue }
                let edge = inLeft ? Edge(a: p, b: q) : Edge(a: q, b: p)
                let ka = key(edge.a), kb = key(edge.b)
                if ka == kb { continue }
                if !seen.insert([ka.x, ka.y, kb.x, kb.y]).inserted { continue }
                kept.append(edge)
            }
        }
        // Chain the kept pieces into closed loops.
        var outgoing: [SIMD2<Int64>: [Int]] = [:]
        for (i, e) in kept.enumerated() { outgoing[key(e.a), default: []].append(i) }
        var used = [Bool](repeating: false, count: kept.count)
        var out: [Path.Element] = []
        for start in 0..<kept.count where !used[start] {
            used[start] = true
            var loop = [kept[start].a, kept[start].b]
            let origin = key(kept[start].a)
            var tip = key(kept[start].b)
            var guardCount = 0
            while tip != origin && guardCount < kept.count {
                guardCount += 1
                guard let next = outgoing[tip]?.first(where: { !used[$0] }) else { break }
                used[next] = true
                loop.append(kept[next].b)
                tip = key(kept[next].b)
            }
            if loop.count < 3 { continue }
            out.append(.move(to: loop[0]))
            for p in loop.dropFirst().dropLast() { out.append(.line(to: p)) }
            if tip != origin { out.append(.line(to: loop[loop.count - 1])) }
            out.append(.closeSubpath)
        }
        return Path(_lbElements: out)
    }
}

// MARK: - Transformed shapes

@frozen
public struct OffsetShape<Content: Shape>: Shape {
    public var shape: Content
    public var offset: CGSize
    @inlinable public init(shape: Content, offset: CGSize) {
        self.shape = shape
        self.offset = offset
    }
    public func path(in rect: CGRect) -> Path {
        _lbTransformed(shape.path(in: rect), CGAffineTransformMakeTranslation(offset.width, offset.height))
    }
    public static var role: ShapeRole { Content.role }
    public var layoutDirectionBehavior: LayoutDirectionBehavior { shape.layoutDirectionBehavior }
    public typealias AnimatableData = AnimatablePair<Content.AnimatableData, AnimatablePair<CGFloat, CGFloat>>
    public var animatableData: AnimatableData {
        get { AnimatablePair(shape.animatableData, AnimatablePair(offset.width, offset.height)) }
        set {
            shape.animatableData = newValue.first
            offset = CGSize(width: newValue.second.first, height: newValue.second.second)
        }
    }
    public typealias Body = _ShapeView<OffsetShape<Content>, ForegroundStyle>
}
extension OffsetShape: InsettableShape where Content: InsettableShape {
    public func inset(by amount: CGFloat) -> OffsetShape<Content.InsetShape> { OffsetShape<Content.InsetShape>(shape: shape.inset(by: amount), offset: offset) }
}

@frozen
public struct ScaledShape<Content: Shape>: Shape {
    public var shape: Content
    public var scale: CGSize
    public var anchor: UnitPoint
    @inlinable public init(shape: Content, scale: CGSize, anchor: UnitPoint = .center) {
        self.shape = shape
        self.scale = scale
        self.anchor = anchor
    }
    public func path(in rect: CGRect) -> Path {
        let px = rect.origin.x + rect.size.width * anchor.x, py = rect.origin.y + rect.size.height * anchor.y
        var t = CGAffineTransformMakeTranslation(px, py)
        t = CGAffineTransformScale(t, scale.width, scale.height)
        t = CGAffineTransformTranslate(t, -px, -py)
        return _lbTransformed(shape.path(in: rect), t)
    }
    public static var role: ShapeRole { Content.role }
    public var layoutDirectionBehavior: LayoutDirectionBehavior { shape.layoutDirectionBehavior }
    public typealias AnimatableData = AnimatablePair<Content.AnimatableData, AnimatablePair<AnimatablePair<CGFloat, CGFloat>, AnimatablePair<CGFloat, CGFloat>>>
    public var animatableData: AnimatableData {
        get { AnimatablePair(shape.animatableData, AnimatablePair(AnimatablePair(scale.width, scale.height), AnimatablePair(anchor.x, anchor.y))) }
        set {
            shape.animatableData = newValue.first
            scale = CGSize(width: newValue.second.first.first, height: newValue.second.first.second)
            anchor = UnitPoint(x: newValue.second.second.first, y: newValue.second.second.second)
        }
    }
    public typealias Body = _ShapeView<ScaledShape<Content>, ForegroundStyle>
}

@frozen
public struct RotatedShape<Content: Shape>: Shape {
    public var shape: Content
    public var angle: Angle
    public var anchor: UnitPoint
    @inlinable public init(shape: Content, angle: Angle, anchor: UnitPoint = .center) {
        self.shape = shape
        self.angle = angle
        self.anchor = anchor
    }
    public func path(in rect: CGRect) -> Path {
        let px = rect.origin.x + rect.size.width * anchor.x, py = rect.origin.y + rect.size.height * anchor.y
        var t = CGAffineTransformMakeTranslation(px, py)
        t = CGAffineTransformRotate(t, CGFloat(angle.radians))
        t = CGAffineTransformTranslate(t, -px, -py)
        return _lbTransformed(shape.path(in: rect), t)
    }
    public static var role: ShapeRole { Content.role }
    public var layoutDirectionBehavior: LayoutDirectionBehavior { shape.layoutDirectionBehavior }
    public typealias AnimatableData = AnimatablePair<Content.AnimatableData, AnimatablePair<Double, AnimatablePair<CGFloat, CGFloat>>>
    public var animatableData: AnimatableData {
        get { AnimatablePair(shape.animatableData, AnimatablePair(angle.radians, AnimatablePair(anchor.x, anchor.y))) }
        set {
            shape.animatableData = newValue.first
            angle = Angle(radians: newValue.second.first)
            anchor = UnitPoint(x: newValue.second.second.first, y: newValue.second.second.second)
        }
    }
    public typealias Body = _ShapeView<RotatedShape<Content>, ForegroundStyle>
}
extension RotatedShape: InsettableShape where Content: InsettableShape {
    public func inset(by amount: CGFloat) -> RotatedShape<Content.InsetShape> { RotatedShape<Content.InsetShape>(shape: shape.inset(by: amount), angle: angle, anchor: anchor) }
}

@frozen
public struct TransformedShape<Content: Shape>: Shape {
    public var shape: Content
    public var transform: CGAffineTransform
    @inlinable public init(shape: Content, transform: CGAffineTransform) {
        self.shape = shape
        self.transform = transform
    }
    public func path(in rect: CGRect) -> Path { _lbTransformed(shape.path(in: rect), transform) }
    public static var role: ShapeRole { Content.role }
    public var layoutDirectionBehavior: LayoutDirectionBehavior { shape.layoutDirectionBehavior }
    public typealias AnimatableData = Content.AnimatableData
    public var animatableData: AnimatableData {
        get { shape.animatableData }
        set { shape.animatableData = newValue }
    }
    public typealias Body = _ShapeView<TransformedShape<Content>, ForegroundStyle>
}

extension Shape {
    @inlinable public func offset(_ offset: CGSize) -> OffsetShape<Self> { OffsetShape(shape: self, offset: offset) }
    @inlinable public func offset(_ offset: CGPoint) -> OffsetShape<Self> { OffsetShape(shape: self, offset: CGSize(width: offset.x, height: offset.y)) }
    @inlinable public func offset(x: CGFloat = 0, y: CGFloat = 0) -> OffsetShape<Self> { OffsetShape(shape: self, offset: CGSize(width: x, height: y)) }
    @inlinable public func scale(x: CGFloat = 1, y: CGFloat = 1, anchor: UnitPoint = .center) -> ScaledShape<Self> {
        ScaledShape(shape: self, scale: CGSize(width: x, height: y), anchor: anchor)
    }
    @inlinable public func scale(_ scale: CGFloat, anchor: UnitPoint = .center) -> ScaledShape<Self> { self.scale(x: scale, y: scale, anchor: anchor) }
    @inlinable public func rotation(_ angle: Angle, anchor: UnitPoint = .center) -> RotatedShape<Self> { RotatedShape(shape: self, angle: angle, anchor: anchor) }
    @inlinable public func transform(_ transform: CGAffineTransform) -> TransformedShape<Self> { TransformedShape(shape: self, transform: transform) }
}

// MARK: - Shape set operations

@frozen
public struct _ShapeIntersection<A: Shape, B: Shape>: Shape {
    public var lhs: A
    public var rhs: B
    public var eoFill: Bool
    @inlinable public init(lhs: A, rhs: B, eoFill: Bool = false) {
        self.lhs = lhs
        self.rhs = rhs
        self.eoFill = eoFill
    }
    public func path(in rect: CGRect) -> Path { lhs.path(in: rect).intersection(rhs.path(in: rect), eoFill: eoFill) }
    public typealias AnimatableData = EmptyAnimatableData
    public typealias Body = _ShapeView<_ShapeIntersection<A, B>, ForegroundStyle>
}
extension Shape {
    @inlinable public func intersection<T: Shape>(_ other: T, eoFill: Bool = false) -> some Shape {
        _ShapeIntersection(lhs: self, rhs: other, eoFill: eoFill)
    }
}

// MARK: - AnyShape

@usableFromInline
internal class _AnyShapeBoxBase {
    func path(in rect: CGRect) -> Path { Path() }
    func sizeThatFits(_ proposal: ProposedViewSize) -> CGSize { proposal.replacingUnspecifiedDimensions() }
    var role: ShapeRole { .fill }
    func isSame(as other: _AnyShapeBoxBase) -> Bool { self === other }
}
extension AnyShape: _Comparable {
    static func _same(_ a: UnsafeRawPointer, _ b: UnsafeRawPointer) -> Bool {
        a.assumingMemoryBound(to: AnyShape.self).pointee.storage.isSame(as: b.assumingMemoryBound(to: AnyShape.self).pointee.storage)
    }
}
internal final class _AnyShapeBox<S: Shape>: _AnyShapeBoxBase {
    override func isSame(as other: _AnyShapeBoxBase) -> Bool { (other as? _AnyShapeBox<S>).map { _Same.value(shape, $0.shape) } ?? false }
    let shape: S
    init(_ shape: S) { self.shape = shape }
    override func path(in rect: CGRect) -> Path { shape.path(in: rect) }
    override func sizeThatFits(_ proposal: ProposedViewSize) -> CGSize { shape.sizeThatFits(proposal) }
    override var role: ShapeRole { S.role }
}

@frozen
public struct AnyShape: Shape {
    @usableFromInline internal var storage: _AnyShapeBoxBase
    public init<S: Shape>(_ shape: S) {
        if let any = shape as? AnyShape { storage = any.storage } else { storage = _AnyShapeBox(shape) }
    }
    public func path(in rect: CGRect) -> Path { storage.path(in: rect) }
    public func sizeThatFits(_ proposal: ProposedViewSize) -> CGSize { storage.sizeThatFits(proposal) }
    public typealias AnimatableData = EmptyAnimatableData
    public typealias Body = _ShapeView<AnyShape, ForegroundStyle>
}

// MARK: - Rounded rectangular shapes

/// The corner geometry a rounded rectangular shape reports for a size.
public struct RoundedRectangularShapeCorners: Equatable {
    internal var topLeading: CGFloat
    internal var topTrailing: CGFloat
    internal var bottomLeading: CGFloat
    internal var bottomTrailing: CGFloat
    internal var style: RoundedCornerStyle
    internal init(radius: CGFloat, style: RoundedCornerStyle) {
        topLeading = radius; topTrailing = radius; bottomLeading = radius; bottomTrailing = radius
        self.style = style
    }
}
extension RoundedRectangularShape {
    public func corners(in size: CGSize?) -> RoundedRectangularShapeCorners? { nil }
}
extension RoundedRectangle {
    public func corners(in size: CGSize?) -> RoundedRectangularShapeCorners? {
        var radius = cornerSize.width
        if let size = size { radius = min(radius, size.width / 2, size.height / 2) }
        return RoundedRectangularShapeCorners(radius: max(0, radius), style: style)
    }
}
extension Capsule {
    public func corners(in size: CGSize?) -> RoundedRectangularShapeCorners? {
        guard let size = size else { return nil }
        return RoundedRectangularShapeCorners(radius: min(size.width, size.height) / 2, style: style)
    }
}
extension Circle: RoundedRectangularShape {
    public func corners(in size: CGSize?) -> RoundedRectangularShapeCorners? {
        guard let size = size else { return nil }
        return RoundedRectangularShapeCorners(radius: min(size.width, size.height) / 2, style: .circular)
    }
}
extension Rectangle: RoundedRectangularShape {
    public func corners(in size: CGSize?) -> RoundedRectangularShapeCorners? { RoundedRectangularShapeCorners(radius: 0, style: .circular) }
}

// MARK: - Shape styles

@frozen
public struct _OpacityShapeStyle<Style: ShapeStyle>: ShapeStyle {
    public var style: Style
    public var opacity: Float
    @inlinable public init(style: Style, opacity: Float) {
        self.style = style
        self.opacity = opacity
    }
    public func _apply(to shape: inout _ShapeStyle_Shape) {
        style._apply(to: &shape)
        guard var result = shape.result else { return }
        let factor = CGFloat(max(0, min(1, opacity)))
        let faded = result.withOpacity(factor)
        if let gradient = result.gradient {
            result = faded
            result.gradient = gradient.withOpacity(factor)
            result.blend = shape.result?.blend ?? 0
        } else {
            let shadows = result.shadows, blend = result.blend, material = result.materialWhite, glass = result.glassBlurPoints
            result = faded
            result.shadows = shadows
            result.blend = blend
            result.materialWhite = material
            result.glassBlurPoints = glass
        }
        shape.result = result
    }
}
extension ShapeStyle {
    @_disfavoredOverload
    @inlinable public func opacity(_ opacity: Double) -> some ShapeStyle { _OpacityShapeStyle(style: self, opacity: Float(opacity)) }
}

@frozen
public struct _ImplicitShapeStyle: ShapeStyle {
    @inlinable internal init() {}
    public func _apply(to shape: inout _ShapeStyle_Shape) { ForegroundStyle()._apply(to: &shape) }
}

extension HierarchicalShapeStyle {
    public static var quinary: HierarchicalShapeStyle { HierarchicalShapeStyle(id: 4) }
}
/// `.secondary` and friends as implicit members where a ShapeStyle is expected (Apple: static members on
/// `ShapeStyle where Self == HierarchicalShapeStyle`, emitted into clients).
extension ShapeStyle where Self == HierarchicalShapeStyle {
    @_alwaysEmitIntoClient public static var primary: HierarchicalShapeStyle { HierarchicalShapeStyle(id: 0) }
    @_alwaysEmitIntoClient public static var secondary: HierarchicalShapeStyle { HierarchicalShapeStyle(id: 1) }
    @_alwaysEmitIntoClient public static var tertiary: HierarchicalShapeStyle { HierarchicalShapeStyle(id: 2) }
    @_alwaysEmitIntoClient public static var quaternary: HierarchicalShapeStyle { HierarchicalShapeStyle(id: 3) }
    @_alwaysEmitIntoClient public static var quinary: HierarchicalShapeStyle { HierarchicalShapeStyle(id: 4) }
}

/// A lower hierarchy level of another style (`style.secondary` and so on).
@frozen
public struct HierarchicalShapeStyleModifier<Base: ShapeStyle>: ShapeStyle {
    @usableFromInline internal var base: Base
    @usableFromInline internal var level: Int
    @inlinable internal init(base: Base, level: Int) {
        self.base = base
        self.level = level
    }
    public func _apply(to shape: inout _ShapeStyle_Shape) {
        base._apply(to: &shape)
        let opacity: [CGFloat] = [1, 0.5, 0.25, 0.18, 0.1]
        if let result = shape.result { shape.result = result.withOpacity(opacity[max(0, min(level, 4))]) }
    }
}
extension ShapeStyle {
    @inlinable public var secondary: some ShapeStyle { HierarchicalShapeStyleModifier(base: self, level: 1) }
    @inlinable public var tertiary: some ShapeStyle { HierarchicalShapeStyleModifier(base: self, level: 2) }
    @inlinable public var quaternary: some ShapeStyle { HierarchicalShapeStyleModifier(base: self, level: 3) }
    @inlinable public var quinary: some ShapeStyle { HierarchicalShapeStyleModifier(base: self, level: 4) }
}

// MARK: - Colours

extension Color {
    public init(cgColor: CGColor) { self.init(cgColor) }

    /// A colour resolved to linear sRGB components (Apple's layout: four Floats).
    @frozen
    public struct Resolved: Hashable, ShapeStyle {
        public var linearRed: Float
        public var linearGreen: Float
        public var linearBlue: Float
        public var opacity: Float
        public init(colorSpace: Color.RGBColorSpace = .sRGB, red: Float, green: Float, blue: Float, opacity: Float = 1) {
            func linear(_ c: Float) -> Float {
                if colorSpace == .sRGBLinear { return c }
                let v = abs(c), l = v <= 0.04045 ? v / 12.92 : powf((v + 0.055) / 1.055, 2.4)
                return c < 0 ? -l : l
            }
            linearRed = linear(red); linearGreen = linear(green); linearBlue = linear(blue); self.opacity = opacity
        }
        public var red: Float { Color.Resolved._gamma(linearRed) }
        public var green: Float { Color.Resolved._gamma(linearGreen) }
        public var blue: Float { Color.Resolved._gamma(linearBlue) }
        internal static func _gamma(_ c: Float) -> Float {
            let v = abs(c), g = v <= 0.0031308 ? v * 12.92 : 1.055 * powf(v, 1 / 2.4) - 0.055
            return c < 0 ? -g : g
        }
        public var cgColor: CGColor { CGColor(srgbRed: CGFloat(red), green: CGFloat(green), blue: CGFloat(blue), alpha: CGFloat(opacity)) }
        public func _apply(to shape: inout _ShapeStyle_Shape) {
            shape.result = NSColorBox(r: CGFloat(red), g: CGFloat(green), b: CGFloat(blue), a: CGFloat(opacity))
        }
    }

    public init(_ resolved: Color.Resolved) {
        self.init(box: _RGBColorBox(Double(resolved.red), Double(resolved.green), Double(resolved.blue), Double(resolved.opacity)))
    }

    /// A colour that resolves another style (a style whose resolved form is a colour) where it is used.
    public init<T: Hashable & ShapeStyle>(_ color: T) where T.Resolved == Color.Resolved {
        if let plain = color as? Color { self = plain; return }
        self.init(box: _StyleColorBox(color))
    }

    public func resolve(in environment: EnvironmentValues) -> Color.Resolved {
        // Dynamic and catalog colours are resolved in the appearance of the environment's colour scheme.
        var c = NSColor.black
        _AppearanceScope.run(dark: environment._colorScheme == .dark) {
            c = self.provider.resolve(environment).color.usingColorSpaceName("NSCalibratedRGBColorSpace") ?? NSColor.black
        }
        return Color.Resolved(red: Float(c.redComponent), green: Float(c.greenComponent), blue: Float(c.blueComponent), opacity: Float(c.alphaComponent))
    }
}

internal final class _StyleColorBox<T: Hashable & ShapeStyle>: AnyColorBox {
    let style: T
    init(_ style: T) { self.style = style }
    override func resolve(_ env: EnvironmentValues) -> NSColorBox {
        var shape = _ShapeStyle_Shape(environment: env, result: nil)
        style._apply(to: &shape)
        return shape.result ?? NSColorBox(NSColor.clear)
    }
    override func isEqual(to other: AnyColorBox) -> Bool { (other as? _StyleColorBox<T>)?.style == style }
    override func hash(into hasher: inout Hasher) { hasher.combine(style) }
}

extension Font {
    public static func custom(_ name: String, size: CGFloat, relativeTo textStyle: Font.TextStyle) -> Font {
        Font(box: _NamedFontBox(name: name, size: size))
    }
    public static func custom(_ name: String, fixedSize: CGFloat) -> Font {
        Font(box: _NamedFontBox(name: name, size: fixedSize))
    }
}

// MARK: - Radial gradients

extension _GradientPaint {
    func withOpacity(_ factor: CGFloat) -> _GradientPaint {
        let paint = _GradientPaint(colors: colors.map { $0.withAlphaComponent($0.alphaComponent * factor) }, locations: locations, start: start, end: end)
        paint.radial = radial
        paint.conic = conic
        return paint
    }
}

@frozen
public struct RadialGradient: ShapeStyle, View {
    internal var gradient: Gradient
    internal var center: UnitPoint
    internal var startRadius: CGFloat
    internal var endRadius: CGFloat
    public init(gradient: Gradient, center: UnitPoint, startRadius: CGFloat, endRadius: CGFloat) {
        self.gradient = gradient
        self.center = center
        self.startRadius = startRadius
        self.endRadius = endRadius
    }
    public init(colors: [Color], center: UnitPoint, startRadius: CGFloat, endRadius: CGFloat) {
        self.init(gradient: Gradient(colors: colors), center: center, startRadius: startRadius, endRadius: endRadius)
    }
    public init(stops: [Gradient.Stop], center: UnitPoint, startRadius: CGFloat, endRadius: CGFloat) {
        self.init(gradient: Gradient(stops: stops), center: center, startRadius: startRadius, endRadius: endRadius)
    }
    internal func _paint(_ env: EnvironmentValues) -> NSColorBox {
        let colors = gradient.stops.map { $0.color.provider.resolve(env).color }
        var box = NSColorBox(colors.first ?? NSColor.clear)
        let paint = _GradientPaint(colors: colors, locations: gradient.stops.map { $0.location }, start: center, end: center)
        paint.radial = _RadialSpec(center: center, start: startRadius, end: endRadius, fractional: false)
        box.gradient = paint
        return box
    }
    public func _apply(to shape: inout _ShapeStyle_Shape) { shape.result = _paint(shape.environment) }
    public typealias Body = Never
    public var body: Never { _primitiveBody(Self.self) }
}
extension RadialGradient: _PrimitiveView {
    func _resolve(_ ctx: _Context) -> [_Element] { [_FillElement(_paint(ctx.env))] }
}

@frozen
public struct EllipticalGradient: ShapeStyle, View {
    internal var gradient: Gradient
    internal var center: UnitPoint
    internal var startRadiusFraction: CGFloat
    internal var endRadiusFraction: CGFloat
    public init(gradient: Gradient, center: UnitPoint = .center, startRadiusFraction: CGFloat = 0, endRadiusFraction: CGFloat = 0.5) {
        self.gradient = gradient
        self.center = center
        self.startRadiusFraction = startRadiusFraction
        self.endRadiusFraction = endRadiusFraction
    }
    public init(colors: [Color], center: UnitPoint = .center, startRadiusFraction: CGFloat = 0, endRadiusFraction: CGFloat = 0.5) {
        self.init(gradient: Gradient(colors: colors), center: center, startRadiusFraction: startRadiusFraction, endRadiusFraction: endRadiusFraction)
    }
    public init(stops: [Gradient.Stop], center: UnitPoint = .center, startRadiusFraction: CGFloat = 0, endRadiusFraction: CGFloat = 0.5) {
        self.init(gradient: Gradient(stops: stops), center: center, startRadiusFraction: startRadiusFraction, endRadiusFraction: endRadiusFraction)
    }
    internal func _paint(_ env: EnvironmentValues) -> NSColorBox {
        let colors = gradient.stops.map { $0.color.provider.resolve(env).color }
        var box = NSColorBox(colors.first ?? NSColor.clear)
        let paint = _GradientPaint(colors: colors, locations: gradient.stops.map { $0.location }, start: center, end: center)
        paint.radial = _RadialSpec(center: center, start: startRadiusFraction, end: endRadiusFraction, fractional: true)
        box.gradient = paint
        return box
    }
    public func _apply(to shape: inout _ShapeStyle_Shape) { shape.result = _paint(shape.environment) }
    public typealias Body = Never
    public var body: Never { _primitiveBody(Self.self) }
}
extension EllipticalGradient: _PrimitiveView {
    func _resolve(_ ctx: _Context) -> [_Element] { [_FillElement(_paint(ctx.env))] }
}
