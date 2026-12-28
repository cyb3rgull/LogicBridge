// LogicBridge SwiftUI — Geometry.swift
// UnitPoint, coordinate spaces, anchors, GeometryReader.
import Swift
import Foundation
import CoreFoundation
import CoreGraphics
import AppKit

@frozen
public struct UnitPoint: Hashable {
    public var x: CGFloat
    public var y: CGFloat
    @inlinable public init() { x = 0; y = 0 }
    @inlinable public init(x: CGFloat, y: CGFloat) { self.x = x; self.y = y }
    public static let zero = UnitPoint(x: 0, y: 0)
    public static let center = UnitPoint(x: 0.5, y: 0.5)
    public static let leading = UnitPoint(x: 0, y: 0.5)
    public static let trailing = UnitPoint(x: 1, y: 0.5)
    public static let top = UnitPoint(x: 0.5, y: 0)
    public static let bottom = UnitPoint(x: 0.5, y: 1)
    public static let topLeading = UnitPoint(x: 0, y: 0)
    public static let topTrailing = UnitPoint(x: 1, y: 0)
    public static let bottomLeading = UnitPoint(x: 0, y: 1)
    public static let bottomTrailing = UnitPoint(x: 1, y: 1)
}

@frozen
public enum VerticalEdge: Int8, CaseIterable, Codable {
    case top
    case bottom
    @frozen
    public struct Set: OptionSet {
        public typealias Element = VerticalEdge.Set
        public let rawValue: Int8
        public init(rawValue: Int8) { self.rawValue = rawValue }
        public static let top = Set(rawValue: 1 << 0)
        public static let bottom = Set(rawValue: 1 << 1)
        public static let all: Set = [.top, .bottom]
        public init(_ e: VerticalEdge) { self.init(rawValue: 1 << e.rawValue) }
    }
}

@frozen
public enum HorizontalEdge: Int8, CaseIterable, Codable {
    case leading
    case trailing
    @frozen
    public struct Set: OptionSet {
        public typealias Element = HorizontalEdge.Set
        public let rawValue: Int8
        public init(rawValue: Int8) { self.rawValue = rawValue }
        public static let leading = Set(rawValue: 1 << 0)
        public static let trailing = Set(rawValue: 1 << 1)
        public static let all: Set = [.leading, .trailing]
        public init(_ e: HorizontalEdge) { self.init(rawValue: 1 << e.rawValue) }
    }
}

public enum CoordinateSpace {
    case global
    case local
    case named(AnyHashable)
}

// MARK: - Anchors

@usableFromInline
internal class AnchorBoxBase<Value> {
    func value(in rect: CGRect) -> Value { fatalError("SwiftUI (LogicBridge): abstract anchor") }
}

internal final class _BoundsAnchorBox: AnchorBoxBase<CGRect> {
    override func value(in rect: CGRect) -> CGRect { rect }
}

internal final class _RectAnchorBox: AnchorBoxBase<CGRect> {
    let rect: CGRect
    init(_ rect: CGRect) { self.rect = rect }
    override func value(in bounds: CGRect) -> CGRect { rect }
}

@frozen
public struct Anchor<Value> {
    fileprivate let box: AnchorBoxBase<Value>
    @frozen
    public struct Source {
        internal var box: AnchorBoxBase<Value>
        internal init(box: AnchorBoxBase<Value>) { self.box = box }
    }
}

extension Anchor.Source where Value == CGRect {
    public static func rect(_ r: CGRect) -> Anchor<CGRect>.Source { Anchor<CGRect>.Source(box: _RectAnchorBox(r)) }
    public static var bounds: Anchor<CGRect>.Source { Anchor<CGRect>.Source(box: _BoundsAnchorBox()) }
}

public enum PopoverAttachmentAnchor {
    case rect(Anchor<CGRect>.Source)
    case point(UnitPoint)
}

// MARK: - GeometryReader

public struct GeometryProxy {
    internal var _origin: CGPoint
    internal var _size: CGSize
    internal var _spaces: _Spaces = [:]
    public subscript<T>(_ anchor: Anchor<T>) -> T {
        if let source = anchor.box as? _LocatedAnchor<T> { return source.resolve(relativeTo: _origin) }
        return anchor.box.value(in: _rect(0, 0, _size.width, _size.height))
    }
    public var size: CGSize { _size }
    public var safeAreaInsets: EdgeInsets { EdgeInsets() }
    public func frame(in coordinateSpace: CoordinateSpace) -> CGRect {
        let base = _spaceOrigin(coordinateSpace, local: _origin, spaces: _spaces)
        return _rect(_origin.x - base.x, _origin.y - base.y, _size.width, _size.height)
    }
}

@frozen
public struct GeometryReader<Content: View>: View {
    public var content: (GeometryProxy) -> Content
    @inlinable public init(@ViewBuilder content: @escaping (GeometryProxy) -> Content) { self.content = content }
    public typealias Body = Never
    public var body: Never { _primitiveBody(Self.self) }
}

/// Remembers the size a geometry reader had, so its content can be resolved together with the rest of the tree.
internal final class _GeometrySlot {
    var origin = CGPoint(x: 0, y: 0)
    var size = _zeroSize
    /// Whether the reader has had a place. Its content is asked for from then on: a program may divide by the size it is told (Logic's Mastering Assistant).
    var placed = false
}

internal final class _GeometryElement: _Element {
    private var items: [_Element]
    /// The node of the content (nil outside a pass: then `items` are its elements).
    private let node: _BlockNode?
    let slot: _GeometrySlot
    let rebuild: () -> [_Element]
    let host: _Host
    init(items: [_Element], node: _BlockNode?, slot: _GeometrySlot, host: _Host, rebuild: @escaping () -> [_Element]) {
        self.items = items; self.node = node; self.slot = slot; self.host = host; self.rebuild = rebuild
    }
    override var children: [_Element] { node?.shown ?? items }
    override func guide(_ key: AlignmentKey, in size: CGSize) -> CGFloat? { nil }
    override func positionPlatformViews(_ origin: CGPoint, _ host: _Host) {
        if slot.origin != origin {
            slot.origin = origin
            if let node = node { host.invalidate(node.path) } else { host.invalidate() }
        }
        super.positionPlatformViews(origin, host)
    }
    override func sizeThatFits(_ p: _Proposal) -> CGSize { CGSize(width: p.width ?? 10, height: p.height ?? 10) }
    override func place(in rect: CGRect) {
        frame = rect
        if (rect.size.width != slot.size.width || rect.size.height != slot.size.height) && !(rect.size.width == 0 && rect.size.height == 0) {
            // The content was resolved for another size: resolve it for this one now; state is kept by path.
            slot.size = rect.size
            slot.placed = true
            if let node = node { _ = host.evaluate(node) } else { items = rebuild() }
        }
        for item in children {
            let s = item.sizeThatFits(_Proposal(rect.size))
            item.place(in: _rect(0, 0, s.width, s.height))
        }
    }
}

extension GeometryReader: _PrimitiveView {
    func _resolve(_ ctx: _Context) -> [_Element] {
        let slot: _GeometrySlot = ctx.host.slot(ctx.path) { _GeometrySlot() }
        let content = self.content
        var inner = ctx.child(0)
        let build: () -> [_Element] = {
            slot.placed ? _resolveView(content(GeometryProxy(_origin: slot.origin, _size: slot.size, _spaces: inner.env[_SpacesKey.self])), inner) : []
        }
        if let node = ctx.host.block(ctx, make: { _ in build() }) {
            return [_GeometryElement(items: [], node: node, slot: slot, host: ctx.host, rebuild: build)]
        }
        return [_GeometryElement(items: build(), node: nil, slot: slot, host: ctx.host, rebuild: build)]
    }
}

private final class _AnchorSlot {
    weak var reader: _AnyPreferenceReader?
    var frame = _rect(0, 0, 0, 0)
}
private final class _AnchorElement: _WrapperElement {
    let slot: _AnchorSlot
    init(_ child: _Element, _ slot: _AnchorSlot) {
        self.slot = slot
        super.init(child)
        traits = child.traits
        layoutPriority = child.layoutPriority
    }
    override func positionPlatformViews(_ origin: CGPoint, _ host: _Host) {
        let placed = CGRect(origin: origin, size: frame.size)
        if slot.frame != placed { slot.frame = placed; slot.reader?.changed() }
        super.positionPlatformViews(origin, host)
    }
}
private final class _LocatedAnchor<T>: AnchorBoxBase<T> {
    let source: AnchorBoxBase<T>
    let slot: _AnchorSlot
    init(_ source: AnchorBoxBase<T>, _ slot: _AnchorSlot) {
        self.source = source
        self.slot = slot
    }
    func resolve(relativeTo origin: CGPoint) -> T {
        let frame = slot.frame
        let local = source.value(in: _rect(0, 0, frame.size.width, frame.size.height))
        if var r = local as? CGRect {
            r.origin.x += frame.origin.x - origin.x
            r.origin.y += frame.origin.y - origin.y
            return r as! T
        }
        _unsupported("anchor conversion for \(T.self)")
        return local
    }
    override func value(in rect: CGRect) -> T { resolve(relativeTo: rect.origin) }
}
extension Anchor: Equatable where Value: Equatable {
    public static func == (lhs: Self, rhs: Self) -> Bool {
        if lhs.box === rhs.box { return true }
        let zero = _rect(0, 0, 0, 0)
        return lhs.box.value(in: zero) == rhs.box.value(in: zero)
    }
}
@frozen
public struct _AnchorWritingModifier<A, K: PreferenceKey>: ViewModifier {
    public var source: Anchor<A>.Source
    public var transform: (Anchor<A>) -> K.Value
    public typealias Body = Never
}
extension _AnchorWritingModifier: _PrimitiveModifier {
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        let nodes = content(ctx)
        guard let reader = ctx.env[_PreferenceReader<K>.self] else { return nodes }
        return nodes.enumerated().map { index, node in
            let slot: _AnchorSlot = ctx.host.slot(ctx.path.appending(index)) { _AnchorSlot() }
            slot.reader = reader
            reader.append(transform(Anchor(box: _LocatedAnchor(source.box, slot))))
            return _AnchorElement(node, slot)
        }
    }
}

// Named spaces follow placement, including offsets introduced by a scroll container.
internal final class _SpaceOrigin: Equatable {
    var point = _zeroPoint
    static func == (a: _SpaceOrigin, b: _SpaceOrigin) -> Bool { a === b }
}
internal typealias _Spaces = [AnyHashable: _SpaceOrigin]
internal enum _SpacesKey: EnvironmentKey { static var defaultValue: _Spaces { [:] } }

internal func _spaceOrigin(_ space: CoordinateSpace, local: CGPoint, spaces: _Spaces) -> CGPoint {
    switch space {
    case .local: return local
    case .global: return _zeroPoint
    case .named(let key): return spaces[key]?.point ?? local
    }
}

internal final class _NamedSpaceElement: _WrapperElement {
    let source: _SpaceOrigin
    init(_ child: _Element, source: _SpaceOrigin) { self.source = source; super.init(child) }
    override func positionPlatformViews(_ origin: CGPoint, _ host: _Host) {
        if source.point != origin { source.point = origin; host.invalidate() }
        super.positionPlatformViews(origin, host)
    }
}

internal final class _LastMeasurement<T: Equatable> {
    private var last: T?
    func publish(_ value: T, _ host: _Host, _ action: @escaping (T, T) -> Void) {
        if let prior = last, prior == value { return }
        let old = last ?? value
        if _LayoutTrace.enabled { _LayoutTrace.note("geometry-action value=\(value) previous=\(last.map { "\($0)" } ?? "none")") }
        last = value
        host.afterPlacement.append { action(old, value) }
    }
}

internal final class _MeasureElement<T: Equatable>: _WrapperElement {
    let report: (CGPoint, CGSize, _Host) -> Void
    init(_ child: _Element, report: @escaping (CGPoint, CGSize, _Host) -> Void) {
        self.report = report
        super.init(child)
    }
    override func positionPlatformViews(_ origin: CGPoint, _ host: _Host) {
        super.positionPlatformViews(origin, host)
        report(origin, frame.size, host)
    }
}

internal struct _MeasureModifier<T: Equatable>: ViewModifier, _PrimitiveModifier {
    typealias Body = Never
    let transform: (GeometryProxy) -> T
    let action: (T, T) -> Void
    func _resolve(content: @escaping (_Context) -> [_Element], _ ctx: _Context) -> [_Element] {
        let last = ctx.host.slot(ctx.path.appending(-721)) { _LastMeasurement<T>() }
        let spaces = ctx.env[_SpacesKey.self]
        return _together(content(ctx)) { child in _MeasureElement<T>(child) { origin, size, host in
            last.publish(transform(GeometryProxy(_origin: origin, _size: size, _spaces: spaces)), host, action)
        } }
    }
}

internal func _installScrollSpace(_ ctx: inout _Context, _ axes: Axis.Set) -> _SpaceOrigin {
    let source = ctx.host.slot(ctx.path.appending(-725)) { _SpaceOrigin() }
    var spaces = ctx.env[_SpacesKey.self]
    spaces[_ScrollSpaceName.viewport] = source
    if axes.contains(.horizontal) { spaces[_ScrollSpaceName.horizontal] = source }
    if axes.contains(.vertical) { spaces[_ScrollSpaceName.vertical] = source }
    ctx.env[_SpacesKey.self] = spaces
    return source
}
