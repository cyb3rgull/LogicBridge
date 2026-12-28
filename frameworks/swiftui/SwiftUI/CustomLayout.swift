// LogicBridge SwiftUI — CustomLayout.swift
// The Layout protocol: client code sizes and places the subviews itself. `layout { ... }` builds a
// _VariadicView.Tree with a _LayoutRoot, which this module resolves into an element that asks the client's layout.
import Swift
import Foundation
import CoreFoundation
import CoreGraphics
import AppKit

extension ProposedViewSize {
    public static var zero: ProposedViewSize { ProposedViewSize(width: 0, height: 0) }
    public static var unspecified: ProposedViewSize { ProposedViewSize(width: nil, height: nil) }
    public static var infinity: ProposedViewSize { ProposedViewSize(width: .infinity, height: .infinity) }
    public init(_ size: CGSize) { self.init(width: size.width, height: size.height) }
}

public struct LayoutProperties {
    public var stackOrientation: Axis?
    public init() { stackOrientation = nil }
}

public struct ViewSpacing {
    internal var horizontal: CGFloat
    internal var vertical: CGFloat
    public static let zero = ViewSpacing(horizontal: 0, vertical: 0)
    public init() { horizontal = 8; vertical = 8 }
    internal init(horizontal: CGFloat, vertical: CGFloat) { self.horizontal = horizontal; self.vertical = vertical }
    public mutating func formUnion(_ other: ViewSpacing, edges: Edge.Set = .all) {
        horizontal = max(horizontal, other.horizontal)
        vertical = max(vertical, other.vertical)
    }
    public func union(_ other: ViewSpacing, edges: Edge.Set = .all) -> ViewSpacing {
        var copy = self
        copy.formUnion(other, edges: edges)
        return copy
    }
    public func distance(to next: ViewSpacing, along axis: Axis) -> CGFloat {
        axis == .horizontal ? max(horizontal, next.horizontal) : max(vertical, next.vertical)
    }
}

/// A subview as the client's layout sees it: it can be measured and placed.
public struct LayoutSubview: Equatable {
    internal let element: _Element
    internal let index: Int
    internal init(element: _Element, index: Int) { self.element = element; self.index = index }

    public func sizeThatFits(_ proposal: ProposedViewSize) -> CGSize {
        element.sizeThatFits(_Proposal(width: proposal.width, height: proposal.height))
    }
    public func dimensions(in proposal: ProposedViewSize) -> ViewDimensions {
        ViewDimensions(sizeThatFits(proposal), element)
    }
    public var priority: Double { element.layoutPriority }
    public var spacing: ViewSpacing {
        let s = element.preferredSpacing ?? 8
        return ViewSpacing(horizontal: s, vertical: s)
    }
    public func place(at position: CGPoint, anchor: UnitPoint = .topLeading, proposal: ProposedViewSize) {
        let size = sizeThatFits(proposal)
        let origin = CGPoint(x: position.x - size.width * anchor.x, y: position.y - size.height * anchor.y)
        _LayoutPlacement.current?.placed.insert(index)
        element.place(in: _rect(origin.x, origin.y, size.width, size.height))
    }
    public static func == (lhs: LayoutSubview, rhs: LayoutSubview) -> Bool { lhs.element === rhs.element }
}

public struct LayoutSubviews: Equatable, RandomAccessCollection {
    public typealias SubSequence = LayoutSubviews
    public typealias Element = LayoutSubview
    public typealias Index = Int
    public typealias Indices = Range<Int>
    internal var storage: [LayoutSubview]
    internal var range: Range<Int>
    internal init(_ elements: [_Element]) {
        storage = elements.enumerated().map { LayoutSubview(element: $1, index: $0) }
        range = 0..<storage.count
    }
    internal init(storage: [LayoutSubview], range: Range<Int>) { self.storage = storage; self.range = range }
    public var startIndex: Int { range.lowerBound }
    public var endIndex: Int { range.upperBound }
    public var indices: Range<Int> { range }
    public subscript(index: Int) -> LayoutSubview { storage[index] }
    public subscript(bounds: Range<Int>) -> LayoutSubviews { LayoutSubviews(storage: storage, range: bounds) }
    public static func == (lhs: LayoutSubviews, rhs: LayoutSubviews) -> Bool {
        lhs.range == rhs.range && lhs.storage.count == rhs.storage.count
            && zip(lhs.storage[lhs.range], rhs.storage[rhs.range]).allSatisfy { $0 == $1 }
    }
}

public protocol Layout: Animatable {
    static var layoutProperties: LayoutProperties { get }
    associatedtype Cache = Void
    typealias Subviews = LayoutSubviews
    func makeCache(subviews: Subviews) -> Cache
    func updateCache(_ cache: inout Cache, subviews: Subviews)
    func spacing(subviews: Subviews, cache: inout Cache) -> ViewSpacing
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache)
    func explicitAlignment(of guide: HorizontalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGFloat?
    func explicitAlignment(of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGFloat?
    static func _makeLayoutView(root: _GraphValue<Self>, inputs: _ViewInputs, body: (_Graph, _ViewInputs) -> _ViewListOutputs) -> _ViewOutputs
}

extension Layout {
    public static func _makeLayoutView(root: _GraphValue<Self>, inputs: _ViewInputs, body: (_Graph, _ViewInputs) -> _ViewListOutputs) -> _ViewOutputs {
        _ViewOutputs()
    }
    public static var layoutProperties: LayoutProperties { LayoutProperties() }
    public func updateCache(_ cache: inout Cache, subviews: Subviews) { cache = makeCache(subviews: subviews) }
    public func spacing(subviews: Subviews, cache: inout Cache) -> ViewSpacing {
        var result = ViewSpacing.zero
        for subview in subviews { result.formUnion(subview.spacing) }
        return result
    }
    public func explicitAlignment(of guide: HorizontalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGFloat? { nil }
    public func explicitAlignment(of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGFloat? { nil }
    @_alwaysEmitIntoClient
    public func callAsFunction<V: View>(@ViewBuilder _ content: () -> V) -> some View {
        _VariadicView.Tree(_LayoutRoot(self)) { content() }
    }
}
extension Layout where Cache == () {
    public func makeCache(subviews: Subviews) -> Cache { () }
}

public struct _VariadicView_Children: RandomAccessCollection, View, _PrimitiveView {
    public struct Element: Identifiable, View, _PrimitiveView {
        internal let node: _Element
        public let id: AnyHashable
        public subscript<K: _ViewTraitKey>(_ key: K.Type) -> K.Value {
            node.traits[ObjectIdentifier(key)] as? K.Value ?? K.defaultValue
        }
        public var body: Never { _primitiveBody(Self.self) }
        internal func _resolve(_ ctx: _Context) -> [_Element] { [node] }
    }
    private let items: [Element]
    internal init(_ nodes: [_Element]) {
        items = nodes.enumerated().map { index, node in
            Element(node: node, id: node.traits[_idTraitID] as? AnyHashable ?? AnyHashable(index))
        }
    }
    public var startIndex: Int { items.startIndex }
    public var endIndex: Int { items.endIndex }
    public subscript(index: Int) -> Element { items[index] }
    public var body: Never { _primitiveBody(Self.self) }
    internal func _resolve(_ ctx: _Context) -> [_Element] { items.map { $0.node } }
}

public protocol _VariadicView_ViewRoot: _VariadicView_Root {
    associatedtype Body: View
    @ViewBuilder func body(children: _VariadicView_Children) -> Body
    static func _makeView(root: _GraphValue<Self>, inputs: _ViewInputs, body: (_Graph, _ViewInputs) -> _ViewListOutputs) -> _ViewOutputs
    static func _makeViewList(root: _GraphValue<Self>, inputs: _ViewListInputs, body: @escaping (_Graph, _ViewListInputs) -> _ViewListOutputs) -> _ViewListOutputs
    static func _viewListCount(inputs: _ViewListCountInputs, body: (_ViewListCountInputs) -> Int?) -> Int?
}
public protocol _VariadicView_MultiViewRoot: _VariadicView_ViewRoot {}
extension _VariadicView_ViewRoot {
    public static func _makeViewList(root: _GraphValue<Self>, inputs: _ViewListInputs, body: @escaping (_Graph, _ViewListInputs) -> _ViewListOutputs) -> _ViewListOutputs {
        body(_Graph(), inputs)
    }
}
extension _VariadicView_MultiViewRoot {
    public static func _makeView(root: _GraphValue<Self>, inputs: _ViewInputs, body: (_Graph, _ViewInputs) -> _ViewListOutputs) -> _ViewOutputs {
        _unsupported("variadic graph rendering outside the element resolver")
        _ = body(_Graph(), inputs)
        return _ViewOutputs()
    }
    public static func _viewListCount(inputs: _ViewListCountInputs, body: (_ViewListCountInputs) -> Int?) -> Int? { nil }
}
extension _LayoutRoot {
    public typealias Body = Never
    public func body(children: _VariadicView_Children) -> Never { _primitiveBody(Self.self) }
    public static func _makeView(root: _GraphValue<Self>, inputs: _ViewInputs, body: (_Graph, _ViewInputs) -> _ViewListOutputs) -> _ViewOutputs {
        _unsupported("layout graph rendering outside the element resolver")
        _ = body(_Graph(), inputs)
        return _ViewOutputs()
    }
    public static func _viewListCount(inputs: _ViewListCountInputs, body: (_ViewListCountInputs) -> Int?) -> Int? { 1 }
}
extension _VariadicView {
    public typealias ViewRoot = _VariadicView_ViewRoot
    public typealias Children = _VariadicView_Children
    public typealias MultiViewRoot = _VariadicView_MultiViewRoot
}

@frozen
public struct _LayoutRoot<L: Layout>: _VariadicView_ViewRoot {
    @usableFromInline internal var layout: L
    @inlinable public init(_ layout: L) { self.layout = layout }
}

/// Roots that this module knows how to lay out.
internal protocol _ResolvableViewRoot {
    func _element(children: [_Element]) -> _Element
}
extension _LayoutRoot: _ResolvableViewRoot {
    func _element(children: [_Element]) -> _Element { _CustomLayoutElement(children: children, layout: layout) }
}

extension _VariadicView.Tree: View where Root: _VariadicView_ViewRoot, Content: View {
    public typealias Body = Never
    public var body: Never { _primitiveBody(Self.self) }
}
extension _VariadicView.Tree: _PrimitiveView where Root: _VariadicView_ViewRoot, Content: View {
    func _resolve(_ ctx: _Context) -> [_Element] {
        var inner = ctx.child(0)
        inner.stackAxis = nil
        let children = _resolveView(content, inner)
        guard let resolvable = root as? _ResolvableViewRoot else {
            return _resolveView(root.body(children: _VariadicView_Children(children)), ctx.child(1))
        }
        return [resolvable._element(children: children)]
    }
}

/// Which subviews a client's placeSubviews placed; the others are put out of sight, as SwiftUI does.
internal final class _LayoutPlacement {
    static var current: _LayoutPlacement?
    var placed = Set<Int>()
}

internal final class _CustomLayoutElement<L: Layout>: _Element {
    let items: [_Element]
    let layout: L
    init(children: [_Element], layout: L) { self.items = children; self.layout = layout }
    override var children: [_Element] { items }
    override func sizeThatFits(_ p: _Proposal) -> CGSize {
        let subviews = LayoutSubviews(items)
        var cache = layout.makeCache(subviews: subviews)
        return layout.sizeThatFits(proposal: ProposedViewSize(width: p.width, height: p.height), subviews: subviews, cache: &cache)
    }
    override func place(in rect: CGRect) {
        frame = rect
        let subviews = LayoutSubviews(items)
        var cache = layout.makeCache(subviews: subviews)
        let placement = _LayoutPlacement()
        let outer = _LayoutPlacement.current
        _LayoutPlacement.current = placement
        layout.placeSubviews(in: _rect(0, 0, rect.size.width, rect.size.height),
                             proposal: ProposedViewSize(width: rect.size.width, height: rect.size.height),
                             subviews: subviews, cache: &cache)
        _LayoutPlacement.current = outer
        for (index, item) in items.enumerated() where !placement.placed.contains(index) {
            // Unplaced subviews are centred in the bounds at their ideal size, as SwiftUI places them.
            let s = item.sizeThatFits(.unspecified)
            item.place(in: _rect((rect.size.width - s.width) / 2, (rect.size.height - s.height) / 2, s.width, s.height))
        }
    }
}

@frozen
public struct _SizeFittingRoot: _VariadicView_Root {
    public var axes: Axis.Set
}

@frozen
public struct ViewThatFits<Content: View>: View {
    @usableFromInline internal var tree: _VariadicView.Tree<_SizeFittingRoot, Content>
    public init(in axes: Axis.Set = [.horizontal, .vertical], @ViewBuilder content: () -> Content) {
        tree = .init(_SizeFittingRoot(axes: axes), content: content)
    }
    public var body: Never { _primitiveBody(Self.self) }
}
extension ViewThatFits: _PrimitiveView {
    func _resolve(_ ctx: _Context) -> [_Element] {
        var inner = ctx.child(0)
        inner.stackAxis = nil
        return [_FittingElement(_resolveView(tree.content, inner), axes: tree.root.axes)]
    }
}

private final class _FittingElement: _Element {
    let choices: [_Element]
    let axes: Axis.Set
    var active: _Element?
    init(_ choices: [_Element], axes: Axis.Set) {
        self.choices = choices
        self.axes = axes
    }
    override var children: [_Element] { active.map { [$0] } ?? [] }
    private func select(_ p: _Proposal) -> _Element? {
        let horizontal = axes.contains(.horizontal), vertical = axes.contains(.vertical)
        let ideal = _Proposal(width: horizontal ? nil : p.width, height: vertical ? nil : p.height)
        for choice in choices.dropLast() {
            let size = choice.sizeThatFits(ideal)
            if horizontal, let width = p.width, size.width > width { continue }
            if vertical, let height = p.height, size.height > height { continue }
            return choice
        }
        return choices.last
    }
    override func sizeThatFits(_ proposal: _Proposal) -> CGSize {
        select(proposal)?.sizeThatFits(proposal) ?? _zeroSize
    }
    override func place(in rect: CGRect) {
        frame = rect
        let p = _Proposal(rect.size)
        active = select(p)
        if let item = active {
            item.place(in: Alignment.center._place(item.sizeThatFits(p), in: rect.size))
        }
    }
}
