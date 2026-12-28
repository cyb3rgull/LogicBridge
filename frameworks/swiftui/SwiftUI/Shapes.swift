// LogicBridge SwiftUI — Shapes.swift
// Animatable, Path, Shape and the built-in shapes; filling, stroking and clipping.
import Swift
import Foundation
import CoreFoundation
import CoreGraphics
import AppKit

// MARK: - Animatable (values are not interpolated yet: changes apply immediately)

public protocol VectorArithmetic: AdditiveArithmetic {
    mutating func scale(by rhs: Double)
    var magnitudeSquared: Double { get }
}
extension Float: VectorArithmetic {
    public mutating func scale(by rhs: Double) { self *= Float(rhs) }
    public var magnitudeSquared: Double { Double(self * self) }
}
extension Double: VectorArithmetic {
    public mutating func scale(by rhs: Double) { self *= rhs }
    public var magnitudeSquared: Double { self * self }
}
extension CGFloat: VectorArithmetic {
    public mutating func scale(by rhs: Double) { self *= CGFloat(rhs) }
    public var magnitudeSquared: Double { Double(self * self) }
}

@frozen
public struct EmptyAnimatableData: VectorArithmetic {
    @inlinable public init() {}
    @inlinable public static var zero: EmptyAnimatableData { EmptyAnimatableData() }
    @inlinable public static func += (lhs: inout EmptyAnimatableData, rhs: EmptyAnimatableData) {}
    @inlinable public static func -= (lhs: inout EmptyAnimatableData, rhs: EmptyAnimatableData) {}
    @inlinable public static func + (lhs: EmptyAnimatableData, rhs: EmptyAnimatableData) -> EmptyAnimatableData { .zero }
    @inlinable public static func - (lhs: EmptyAnimatableData, rhs: EmptyAnimatableData) -> EmptyAnimatableData { .zero }
    @inlinable public mutating func scale(by rhs: Double) {}
    @inlinable public var magnitudeSquared: Double { 0 }
    public static func == (a: EmptyAnimatableData, b: EmptyAnimatableData) -> Bool { true }
}

public protocol Animatable {
    associatedtype AnimatableData: VectorArithmetic
    var animatableData: AnimatableData { get set }
    static func _makeAnimatable(value: inout _GraphValue<Self>, inputs: _GraphInputs)
}
extension Animatable {
    public static func _makeAnimatable(value: inout _GraphValue<Self>, inputs: _GraphInputs) {}
}
extension Animatable where Self: VectorArithmetic {
    public var animatableData: Self {
        get { self }
        set { self = newValue }
    }
}
extension Animatable where AnimatableData == EmptyAnimatableData {
    public var animatableData: EmptyAnimatableData {
        @inlinable get { EmptyAnimatableData() }
        @inlinable set {}
    }
    public static func _makeAnimatable(value: inout _GraphValue<Self>, inputs: _GraphInputs) {}
}

// MARK: - Styles of filling and stroking

@frozen
public struct FillStyle: Equatable {
    public var isEOFilled: Bool
    public var isAntialiased: Bool
    @inlinable public init(eoFill: Bool = false, antialiased: Bool = true) {
        isEOFilled = eoFill
        isAntialiased = antialiased
    }
}

@frozen
public struct StrokeStyle: Equatable {
    public var lineWidth: CGFloat
    public var lineCap: CGLineCap
    public var lineJoin: CGLineJoin
    public var miterLimit: CGFloat
    public var dash: [CGFloat]
    public var dashPhase: CGFloat
    public init(lineWidth: CGFloat = 1, lineCap: CGLineCap = .butt, lineJoin: CGLineJoin = .miter, miterLimit: CGFloat = 10,
                dash: [CGFloat] = [CGFloat](), dashPhase: CGFloat = 0) {
        self.lineWidth = lineWidth
        self.lineCap = lineCap
        self.lineJoin = lineJoin
        self.miterLimit = miterLimit
        self.dash = dash
        self.dashPhase = dashPhase
    }
    public static func == (a: StrokeStyle, b: StrokeStyle) -> Bool {
        a.lineWidth == b.lineWidth && a.lineCap == b.lineCap && a.lineJoin == b.lineJoin && a.miterLimit == b.miterLimit &&
            a.dash == b.dash && a.dashPhase == b.dashPhase
    }
}

public enum RoundedCornerStyle: Hashable {
    case circular
    case continuous
}

// MARK: - Path

@frozen
public struct Path: Equatable {
    public enum Element: Equatable {
        case move(to: CGPoint)
        case line(to: CGPoint)
        case quadCurve(to: CGPoint, control: CGPoint)
        case curve(to: CGPoint, control1: CGPoint, control2: CGPoint)
        case closeSubpath

        public static func == (a: Element, b: Element) -> Bool {
            func eq(_ p: CGPoint, _ q: CGPoint) -> Bool { p.x == q.x && p.y == q.y }
            switch (a, b) {
            case let (.move(p), .move(q)), let (.line(p), .line(q)): return eq(p, q)
            case let (.quadCurve(p, c), .quadCurve(q, d)): return eq(p, q) && eq(c, d)
            case let (.curve(p, c1, c2), .curve(q, d1, d2)): return eq(p, q) && eq(c1, d1) && eq(c2, d2)
            case (.closeSubpath, .closeSubpath): return true
            default: return false
            }
        }
    }

    @usableFromInline
    internal final class PathBox: Equatable {
        var elements: [Element] = []
        init() {}
        init(_ elements: [Element]) { self.elements = elements }
        @usableFromInline static func == (a: PathBox, b: PathBox) -> Bool { a === b || a.elements == b.elements }
    }

    @usableFromInline
    internal struct FixedRoundedRect { var rect: CGRect; var cornerSize: CGSize; var style: RoundedCornerStyle }
    @usableFromInline
    internal struct StrokedPath { var path: Path; var style: StrokeStyle }
    @usableFromInline
    internal struct TrimmedPath { var path: Path; var from: CGFloat; var to: CGFloat }

    @usableFromInline
    @frozen
    internal enum Storage {
        case empty
        case rect(CGRect)
        case ellipse(CGRect)
        indirect case roundedRect(FixedRoundedRect)
        indirect case stroked(StrokedPath)
        indirect case trimmed(TrimmedPath)
        case path(PathBox)
    }

    @usableFromInline internal var storage: Storage

    public init() { storage = .empty }
    public init(_ rect: CGRect) { storage = .rect(rect) }
    public init(roundedRect rect: CGRect, cornerSize: CGSize, style: RoundedCornerStyle = .circular) {
        storage = .roundedRect(FixedRoundedRect(rect: rect, cornerSize: cornerSize, style: style))
    }
    public init(roundedRect rect: CGRect, cornerRadius: CGFloat, style: RoundedCornerStyle = .circular) {
        self.init(roundedRect: rect, cornerSize: CGSize(width: cornerRadius, height: cornerRadius), style: style)
    }
    public init(ellipseIn rect: CGRect) { storage = .ellipse(rect) }
    public init(_ callback: (inout Path) -> ()) {
        var path = Path()
        callback(&path)
        self = path
    }

    public var isEmpty: Bool {
        switch storage {
        case .empty: return true
        case .path(let box): return box.elements.isEmpty
        default: return false
        }
    }

    public static func == (a: Path, b: Path) -> Bool { a._elements() == b._elements() }

    /// The plain outline (a stroked or trimmed path reports the outline it was made from).
    internal func _elements() -> [Element] {
        switch storage {
        case .empty: return []
        case .rect(let r):
            return [.move(to: r.origin), .line(to: CGPoint(x: r._maxX, y: r.origin.y)), .line(to: CGPoint(x: r._maxX, y: r._maxY)),
                    .line(to: CGPoint(x: r.origin.x, y: r._maxY)), .closeSubpath]
        case .ellipse(let r): return Path._ellipse(r)
        case .roundedRect(let rr): return Path._roundedRect(rr.rect, rr.cornerSize)
        case .stroked(let s): return s.path._elements()
        case .trimmed(let t): return Path._trim(t.path._elements(), from: t.from, to: t.to)
        case .path(let box): return box.elements
        }
    }

    private static let kappa: CGFloat = 0.5522847498

    private static func _ellipse(_ r: CGRect) -> [Element] {
        let cx = r.origin.x + r.size.width / 2, cy = r.origin.y + r.size.height / 2
        let rx = r.size.width / 2, ry = r.size.height / 2, ox = rx * kappa, oy = ry * kappa
        return [.move(to: CGPoint(x: cx + rx, y: cy)),
                .curve(to: CGPoint(x: cx, y: cy + ry), control1: CGPoint(x: cx + rx, y: cy + oy), control2: CGPoint(x: cx + ox, y: cy + ry)),
                .curve(to: CGPoint(x: cx - rx, y: cy), control1: CGPoint(x: cx - ox, y: cy + ry), control2: CGPoint(x: cx - rx, y: cy + oy)),
                .curve(to: CGPoint(x: cx, y: cy - ry), control1: CGPoint(x: cx - rx, y: cy - oy), control2: CGPoint(x: cx - ox, y: cy - ry)),
                .curve(to: CGPoint(x: cx + rx, y: cy), control1: CGPoint(x: cx + ox, y: cy - ry), control2: CGPoint(x: cx + rx, y: cy - oy)),
                .closeSubpath]
    }

    private static func _roundedRect(_ r: CGRect, _ corner: CGSize) -> [Element] {
        let rx = max(0, min(corner.width, r.size.width / 2)), ry = max(0, min(corner.height, r.size.height / 2))
        if rx == 0 || ry == 0 { return Path(r)._elements() }
        let x0 = r.origin.x, y0 = r.origin.y, x1 = r._maxX, y1 = r._maxY, ox = rx * (1 - kappa), oy = ry * (1 - kappa)
        return [.move(to: CGPoint(x: x0 + rx, y: y0)), .line(to: CGPoint(x: x1 - rx, y: y0)),
                .curve(to: CGPoint(x: x1, y: y0 + ry), control1: CGPoint(x: x1 - ox, y: y0), control2: CGPoint(x: x1, y: y0 + oy)),
                .line(to: CGPoint(x: x1, y: y1 - ry)),
                .curve(to: CGPoint(x: x1 - rx, y: y1), control1: CGPoint(x: x1, y: y1 - oy), control2: CGPoint(x: x1 - ox, y: y1)),
                .line(to: CGPoint(x: x0 + rx, y: y1)),
                .curve(to: CGPoint(x: x0, y: y1 - ry), control1: CGPoint(x: x0 + ox, y: y1), control2: CGPoint(x: x0, y: y1 - oy)),
                .line(to: CGPoint(x: x0, y: y0 + ry)),
                .curve(to: CGPoint(x: x0 + rx, y: y0), control1: CGPoint(x: x0, y: y0 + oy), control2: CGPoint(x: x0 + ox, y: y0)),
                .closeSubpath]
    }

    private mutating func _append(_ new: [Element]) {
        // In place while nobody else holds the outline: a curve drawn from hundreds of points would otherwise be copied at every point.
        if case .path(var box) = storage {
            storage = .empty
            if isKnownUniquelyReferenced(&box) { box.elements.append(contentsOf: new) } else { box = PathBox(box.elements + new) }
            storage = .path(box)
        } else { storage = .path(PathBox(_elements() + new)) }
    }

    public mutating func move(to p: CGPoint) { _append([.move(to: p)]) }
    public mutating func addLine(to p: CGPoint) { _append([.line(to: p)]) }
    public mutating func addQuadCurve(to p: CGPoint, control cp: CGPoint) { _append([.quadCurve(to: p, control: cp)]) }
    public mutating func addCurve(to p: CGPoint, control1 cp1: CGPoint, control2 cp2: CGPoint) { _append([.curve(to: p, control1: cp1, control2: cp2)]) }
    public mutating func closeSubpath() { _append([.closeSubpath]) }
    public mutating func addPath(_ path: Path) { _append(path._elements()) }

    public func strokedPath(_ style: StrokeStyle) -> Path {
        var result = Path()
        result.storage = .stroked(StrokedPath(path: self, style: style))
        return result
    }

    public var boundingRect: CGRect {
        var minX = CGFloat.infinity, minY = CGFloat.infinity, maxX = -CGFloat.infinity, maxY = -CGFloat.infinity
        func add(_ p: CGPoint) { minX = min(minX, p.x); minY = min(minY, p.y); maxX = max(maxX, p.x); maxY = max(maxY, p.y) }
        for element in _elements() {
            switch element {
            case .move(let p), .line(let p): add(p)
            case .quadCurve(let p, let c): add(p); add(c)
            case .curve(let p, let c1, let c2): add(p); add(c1); add(c2)
            case .closeSubpath: break
            }
        }
        return minX > maxX ? _rect(0, 0, 0, 0) : _rect(minX, minY, maxX - minX, maxY - minY)
    }

    internal func _bezier() -> NSBezierPath {
        let bezier = NSBezierPath()
        var current = _zeroPoint
        for element in _elements() {
            switch element {
            case .move(let p): bezier.move(to: p); current = p
            case .line(let p): bezier.line(to: p); current = p
            case .quadCurve(let p, let c):
                let c1 = CGPoint(x: current.x + (c.x - current.x) * 2 / 3, y: current.y + (c.y - current.y) * 2 / 3)
                let c2 = CGPoint(x: p.x + (c.x - p.x) * 2 / 3, y: p.y + (c.y - p.y) * 2 / 3)
                bezier.curve(to: p, controlPoint1: c1, controlPoint2: c2); current = p
            case .curve(let p, let c1, let c2): bezier.curve(to: p, controlPoint1: c1, controlPoint2: c2); current = p
            case .closeSubpath: bezier.close()
            }
        }
        return bezier
    }

    /// Everything the path covers when it is drawn; a stroke with its corners.
    internal var _reaches: CGRect {
        if case .stroked(let stroked) = storage {
            let pointed = max(stroked.style.lineJoin == .miter ? max(1, stroked.style.miterLimit) : 1, stroked.style.lineCap == .square ? 1.5 : 1)
            return _wider(stroked.path.boundingRect, max(1, stroked.style.lineWidth) * 0.5 * pointed)
        }
        return boundingRect
    }

    internal var _isStroked: Bool { if case .stroked = storage { return true }; return false }

    /// Fills the path, or strokes it if it is a stroked path, with the colour set by the caller.
    internal func _paint(_ color: NSColor) {
        if case .stroked(let stroked) = storage {
            let bezier = stroked.path._bezier()
            bezier.lineWidth = stroked.style.lineWidth
            // R565: caps and joins too (round ends of rings, the glow under Beat Breaker's curve). Both frameworks count them the same way.
            bezier.setValue(Int(stroked.style.lineCap.rawValue), forKey: "lineCapStyle")
            bezier.setValue(Int(stroked.style.lineJoin.rawValue), forKey: "lineJoinStyle")
            bezier.setValue(Double(stroked.style.miterLimit), forKey: "miterLimit")
            if !stroked.style.dash.isEmpty {
                stroked.style.dash.withUnsafeBufferPointer { bezier.setLineDash($0.baseAddress, count: $0.count, phase: stroked.style.dashPhase) }
            }
            color.setStroke()
            bezier.stroke()
        } else {
            color.setFill()
            _bezier().fill()
        }
    }
}

// MARK: - Shape

@frozen
public struct ProposedViewSize: Equatable {
    public var width: CGFloat?
    public var height: CGFloat?
    @inlinable public init(width: CGFloat?, height: CGFloat?) {
        self.width = width
        self.height = height
    }
    @inlinable public func replacingUnspecifiedDimensions(by size: CGSize = CGSize(width: 10, height: 10)) -> CGSize {
        CGSize(width: width ?? size.width, height: height ?? size.height)
    }
}

public enum ShapeRole {
    case fill
    case stroke
    case separator
}

public enum LayoutDirectionBehavior: Hashable {
    case fixed
    case mirrors
}

public protocol Shape: Animatable, View {
    func path(in rect: CGRect) -> Path
    static var role: ShapeRole { get }
    var layoutDirectionBehavior: LayoutDirectionBehavior { get }
    func sizeThatFits(_ proposal: ProposedViewSize) -> CGSize
}
extension Shape {
    public static var role: ShapeRole { .fill }
    public var layoutDirectionBehavior: LayoutDirectionBehavior { .fixed }
    public func sizeThatFits(_ proposal: ProposedViewSize) -> CGSize { proposal.replacingUnspecifiedDimensions() }
    public var body: _ShapeView<Self, ForegroundStyle> { _ShapeView(shape: self, style: ForegroundStyle()) }
}

internal final class _ShapeElement<S: Shape>: _Element {
    let shape: S
    let color: NSColorBox?
    init(shape: S, color: NSColorBox?) { self.shape = shape; self.color = color }
    private var last: (size: CGSize, path: Path, ink: CGRect)?
    /// The path for the size now, and how far it draws.
    private var outline: (size: CGSize, path: Path, ink: CGRect) {
        if let last = last, last.size.width == frame.size.width, last.size.height == frame.size.height { return last }
        let path = shape.path(in: _rect(0, 0, frame.size.width, frame.size.height))
        let made = (size: frame.size, path: path, ink: _wider(path._reaches, 1 + (color?._reach ?? 0)))
        last = made
        return made
    }
    override func paintsLike(_ other: _Element) -> Bool {
        guard let o = other as? _ShapeElement<S> else { return false }
        if color == nil && o.color == nil { return true }
        guard let c = color, let d = o.color else { return false }
        return _Same.value(shape, o.shape) && c._paintsLike(d)
    }
    override func differs(from other: _Element) -> String {
        guard let o = other as? _ShapeElement<S> else { return "" }
        return _Same.value(shape, o.shape) ? "colour" : _Same.difference(shape, o.shape)
    }
    override func ink(_ below: CGRect) -> CGRect { color == nil ? _noInk : outline.ink }
    override func sizeThatFits(_ p: _Proposal) -> CGSize { shape.sizeThatFits(ProposedViewSize(width: p.width, height: p.height)) }
    override var paints: Bool { true }
    override func draw(_ dc: _DrawContext) { color?.blended { paint(dc) } }
    private func paint(_ dc: _DrawContext) {
        guard let color = color else { return }
        let bounds = _rect(0, 0, frame.size.width, frame.size.height)
        let outline = self.outline
        guard dc.shows(outline.ink) else { return }
        let path = outline.path
        for shadow in color.shadows where !shadow.style.isInner { shadow.draw(path, dc) }
        defer {
            for shadow in color.shadows where shadow.style.isInner { shadow.draw(path, dc) }
        }
        if (color.gradient != nil || color.materialWhite != nil), !path._isStroked {
            NSGraphicsContext.saveGraphicsState()
            path._bezier().addClip()
            color.fill(bounds, dc)
            NSGraphicsContext.restoreGraphicsState()
            return
        }
        path._paint(color.nsColor(dc))
    }
}

@frozen
public struct _ShapeView<Content: Shape, Style: ShapeStyle>: View {
    public var shape: Content
    public var style: Style
    public var fillStyle: FillStyle
    public init(shape: Content, style: Style, fillStyle: FillStyle = FillStyle()) {
        self.shape = shape
        self.style = style
        self.fillStyle = fillStyle
    }
    public typealias Body = Never
    public var body: Never { _primitiveBody(Self.self) }
}
extension _ShapeView: _PrimitiveView {
    func _resolve(_ ctx: _Context) -> [_Element] { [_ShapeElement(shape: shape, color: _resolveStyle(style, ctx.env))] }
}

@frozen
public struct _StrokedShape<S: Shape>: Shape {
    public var shape: S
    public var style: StrokeStyle
    @inlinable public init(shape: S, style: StrokeStyle) {
        self.shape = shape
        self.style = style
    }
    public func path(in rect: CGRect) -> Path { shape.path(in: rect).strokedPath(style) }
    public static var role: ShapeRole { .stroke }
    public typealias AnimatableData = EmptyAnimatableData
    public typealias Body = _ShapeView<Self, ForegroundStyle>
}

extension Shape {
    @inlinable public func fill<S: ShapeStyle>(_ content: S, style: FillStyle = FillStyle()) -> _ShapeView<Self, S> {
        _ShapeView(shape: self, style: content, fillStyle: style)
    }
    @inlinable public func fill(style: FillStyle = FillStyle()) -> _ShapeView<Self, ForegroundStyle> {
        _ShapeView(shape: self, style: ForegroundStyle(), fillStyle: style)
    }
    @inlinable public func stroke(style: StrokeStyle) -> _StrokedShape<Self> { _StrokedShape(shape: self, style: style) }
    @inlinable public func stroke(lineWidth: CGFloat = 1) -> _StrokedShape<Self> { stroke(style: StrokeStyle(lineWidth: lineWidth)) }
    @inlinable public func stroke<S: ShapeStyle>(_ content: S, style: StrokeStyle) -> _ShapeView<_StrokedShape<Self>, S> {
        stroke(style: style).fill(content)
    }
    @inlinable public func stroke<S: ShapeStyle>(_ content: S, lineWidth: CGFloat = 1) -> _ShapeView<_StrokedShape<Self>, S> {
        stroke(content, style: StrokeStyle(lineWidth: lineWidth))
    }
}

// MARK: - Built-in shapes

@frozen
public struct Rectangle: Shape {
    @inlinable public init() {}
    public func path(in rect: CGRect) -> Path { Path(rect) }
    public typealias AnimatableData = EmptyAnimatableData
    public typealias Body = _ShapeView<Rectangle, ForegroundStyle>
}

@frozen
public struct RoundedRectangle: Shape {
    public var cornerSize: CGSize
    public var style: RoundedCornerStyle
    @inlinable public init(cornerSize: CGSize, style: RoundedCornerStyle = .circular) {
        self.cornerSize = cornerSize
        self.style = style
    }
    @inlinable public init(cornerRadius: CGFloat, style: RoundedCornerStyle = .circular) {
        let cornerSize = CGSize(width: cornerRadius, height: cornerRadius)
        self.init(cornerSize: cornerSize, style: style)
    }
    public func path(in rect: CGRect) -> Path { Path(roundedRect: rect, cornerSize: cornerSize, style: style) }
    public typealias AnimatableData = EmptyAnimatableData
    public typealias Body = _ShapeView<RoundedRectangle, ForegroundStyle>
}

@frozen
public struct Capsule: Shape {
    public var style: RoundedCornerStyle
    @inlinable public init(style: RoundedCornerStyle = .circular) { self.style = style }
    public func path(in rect: CGRect) -> Path {
        let radius = min(rect.size.width, rect.size.height) / 2
        return Path(roundedRect: rect, cornerRadius: radius, style: style)
    }
    public typealias AnimatableData = EmptyAnimatableData
    public typealias Body = _ShapeView<Capsule, ForegroundStyle>
}

@frozen
public struct Ellipse: Shape {
    @inlinable public init() {}
    public func path(in rect: CGRect) -> Path { Path(ellipseIn: rect) }
    public typealias AnimatableData = EmptyAnimatableData
    public typealias Body = _ShapeView<Ellipse, ForegroundStyle>
}

@frozen
public struct Circle: Shape {
    @inlinable public init() {}
    public func path(in rect: CGRect) -> Path {
        let side = min(rect.size.width, rect.size.height)
        return Path(ellipseIn: _rect(rect.origin.x + (rect.size.width - side) / 2, rect.origin.y + (rect.size.height - side) / 2, side, side))
    }
    public func sizeThatFits(_ proposal: ProposedViewSize) -> CGSize {
        let size = proposal.replacingUnspecifiedDimensions()
        let side = min(size.width, size.height)
        return CGSize(width: side, height: side)
    }
    public typealias AnimatableData = EmptyAnimatableData
    public typealias Body = _ShapeView<Circle, ForegroundStyle>
}

// MARK: - Clipping

internal final class _ClipElement<S: Shape>: _WrapperElement {
    let shape: S
    init(_ child: _Element, shape: S) { self.shape = shape; super.init(child) }
    override func paintsLike(_ other: _Element) -> Bool { (other as? _ClipElement<S>).map { _Same.value(shape, $0.shape) } ?? false }
    override var isEven: Bool { S.self == Rectangle.self }
    override func ink(_ below: CGRect) -> CGRect {
        _common(below, _wider(S.self == Rectangle.self ? _rect(0, 0, frame.size.width, frame.size.height)
                                                       : shape.path(in: _rect(0, 0, frame.size.width, frame.size.height))._reaches, 1))
    }
    override var paints: Bool { true }
    override func draw(_ dc: _DrawContext) {
        if S.self == Rectangle.self, !dc.shows(_rect(0, 0, frame.size.width, frame.size.height)) { return }
        NSGraphicsContext.saveGraphicsState()
        shape.path(in: _rect(0, 0, frame.size.width, frame.size.height))._bezier().addClip()
        super.draw(dc)
        NSGraphicsContext.restoreGraphicsState()
    }
    override func hit(_ point: CGPoint) -> _InteractiveElement? {
        _rect(0, 0, frame.size.width, frame.size.height)._contains(point) ? super.hit(point) : nil
    }
}

@frozen
public struct _ClipEffect<ClipShape: Shape>: ViewModifier {
    public var shape: ClipShape
    public var style: FillStyle
    @inlinable public init(shape: ClipShape, style: FillStyle = FillStyle()) {
        self.shape = shape
        self.style = style
    }
    public typealias Body = Never
}
extension _ClipEffect: _PrimitiveModifier {
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        content(ctx).map { _ClipElement($0, shape: shape) }
    }
}

extension View {
    @inlinable public func clipShape<S: Shape>(_ shape: S, style: FillStyle = FillStyle()) -> some View {
        modifier(_ClipEffect(shape: shape, style: style))
    }
    @inlinable public func clipped(antialiased: Bool = false) -> some View {
        clipShape(Rectangle(), style: FillStyle(antialiased: antialiased))
    }
    @inlinable public func cornerRadius(_ radius: CGFloat, antialiased: Bool = true) -> ModifiedContent<Self, _ClipEffect<RoundedRectangle>> {
        modifier(_ClipEffect(shape: RoundedRectangle(cornerRadius: radius), style: FillStyle(antialiased: antialiased)))
    }
}
